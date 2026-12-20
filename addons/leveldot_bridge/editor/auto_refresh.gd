@tool
extends Node
## Automatic refresh. Whenever Godot's file system changes (it scans when the editor gets
## focus after an export from the level editor) or finishes importing, every Leveldot export in the
## project whose export_manifest.json differs from the one refreshed last is refreshed: once
## world.glb is imported, generated_world.tscn is rebuilt and the game's after-refresh script
## runs. The result is a toast in the editor, not a dialog. The Tools menu items stay for doing
## it by hand; Project Settings > Leveldot Bridge > Refresh > Automatic turns this off.
## Headless editors (--import, CI) are left alone: scripts there run refresh_cli.gd themselves.

const LevelBuilder := preload("res://addons/leveldot_bridge/editor/level_builder.gd")
const EntityTypesExport := preload("res://addons/leveldot_bridge/editor/entity_types_export.gd")
const LevelRegistry := preload("res://addons/leveldot_bridge/editor/level_registry.gd")
const EngineCompat := preload("res://addons/leveldot_bridge/editor/engine_compat.gd")
const Layout := preload("res://addons/leveldot_bridge/runtime/leveldot_layout.gd")
const RefreshStatus := preload("res://addons/leveldot_bridge/editor/refresh_status.gd")
const AUTOMATIC_SETTING := "leveldot_bridge/refresh/automatic"
const SECTION := "leveldot_bridge"
## res:// export folder -> SHA-256 of the export_manifest.json refreshed last (in the
## project's editor metadata, not in a file of the game).
const DONE_KEY := "refreshed_exports"
## res:// export folder -> {"sha": String, "missing": Array} for remembered permanent failures,
## so missing generated outputs do not loop and a missing E301 scene triggers a retry when created.
const FAILED_KEY := "failed_exports"
## res:// export folder -> {"time" (unix), "ok", "objects", "text", "state", "level_name",
## "manifest_sha", "duration_ms", "warnings", "message", "skip_reason"}: how its last refresh
## went, so the Leveldot screen and toolbar status can show it after the toast is gone.
const RESULTS_KEY := "refresh_results"
const BUNDLE_FILES := ["export_manifest.json", "level.json", "world.glb"]

## A refresh was reported (toast or dialog) and recorded under RESULTS_KEY.
signal reported(dir: String)
## Any refresh state transition (noticed / waiting / refreshing / ok / warnings / failed / skipped).
signal status_changed(dir: String, record: Dictionary)
## The entity types file was written, or could not be.
signal types_reported

var _queued := false
## Godot reimports an export's files one after another (textures, then world.glb), and the file
## system signals can arrive while that is still going on. An export that looks incomplete
## (X402 / A201) or a busy file system is therefore retried until GIVE_UP_MSEC passes with no
## import progress; any import progress or active scan/import restarts the deadline.
const RETRY_SECONDS := 1.0
const GIVE_UP_MSEC := 10000
## A held export/refresh lock (or antivirus handle) keeps retrying, but is reported once after this
## long so a genuinely hung lock never stays silent forever.
const LOCK_REPORT_MSEC := 60000
## Lightweight poll so exports arriving while Godot is unfocused (or on a second monitor) trigger
## a file-system scan without waiting for window focus-in (ADR-335).
const POLL_SECONDS := 1.0
## How long Godot must stay idle with an import behind its file before the bridge imports it again.
const STALE_GRACE_MSEC := 2000
var _retry: Timer
var _poll: Timer
## "<dir> <manifest sha>" -> {"deadline_ms": int, "pending": PackedStringArray}
var _waits := {}
## "<dir> <manifest sha>" -> first-seen msec for a held retryable lock (reported once after LOCK_REPORT_MSEC)
var _retryable_since := {}
var _retryable_reported := {}
## A restored GLB may need reimporting even when its old manifest was handled before.
var _restored_waiting := {}
## The entity types problem reported last, so a broken entity scene is reported once, not on
## every file-system change.
var _types_problem := ""
## The level list problem reported last (said once, like the entity types problem).
var _levels_problem := ""
## "<dir> <manifest sha>" while LevelBuilder.refresh runs; still set on the next pass when a
## script error stopped it, so that export is reported once and not run again until it changes.
var _running := ""
## True while fs.reimport_files() is pumping the editor loop inside refresh().
var _in_reimport := false
## Godot's own reimport window (ADR-340): msec of resources_reimporting, -1 after resources_reimported.
## In between, Godot holds the nodes of every open scene that instances a reimported file and
## reloads them at the end; Godot 4.7.1 says neither is_importing() nor is_scanning() there, and
## its editor loop runs (progress dialog), so a refresh that reloaded an open scene in that window
## left Godot with freed nodes: `current_packed_scene.is_null()` and a crash (live walk 3a/3b).
var _godot_reimporting_since := -1
## A missed resources_reimported never blocks refreshes for good.
const REIMPORT_WINDOW_MAX_MSEC := 60000
## Open scenes to reload once Godot is idle again: path -> true.
var _reload_queue := {}
var _reload_hooked := false
## export folder -> {"sha": String, "waiting_imports": bool} of an export whose imports never
## finished within GIVE_UP_MSEC: reported once per session (never persisted), retried when imports
## finish or the manifest changes.
var _gave_up := {}
## Poll state: dir -> {"mtime": int, "sha": String, "has_scene": bool}
var _poll_state := {}
## Known export folders from the last _sync() pass.
var _known_exports := PackedStringArray()
## Missing E301 paths already noticed appearing on disk (triggers one scan per appearance).
var _seen_missing := {}
## Optional test seams (null / invalid in the editor, so production calls EditorInterface directly).
var _test_fs: Object = null
var _test_settings: Object = null
var _test_now_msec: Callable = Callable()
var _test_refresh: Callable = Callable()
var _test_report: Callable = Callable()
var _test_pending: Callable = Callable()
var _test_retry_starts := 0
var _test_queue_calls := 0
## export folder -> manifest SHA-256 already announced once while automatic refresh is off.
var _auto_off_announced := {}
## export folder -> [manifest mtime, manifest sha] cache so _report_auto_off hashes only on change.
var _manifest_mtimes := {}
## export folder -> "<state> <sha>" last progress state emitted (prevents redundant writes on retry ticks).
var _active_state := {}
## export folder -> manifest SHA-256 first noticed in _sync.
var _noticed_sha := {}
## hash of the last refresh_status.json exports map written.
var _last_status_hash := 0


## Configures headless test doubles without calling EditorInterface.
func set_test_env(fs: Object, settings: Object, now_msec := Callable(), refresh_fn := Callable(), report_fn := Callable(), pending_fn := Callable()) -> void:
	_test_fs = fs
	_test_settings = settings
	_test_now_msec = now_msec
	_test_refresh = refresh_fn
	_test_report = report_fn
	_test_pending = pending_fn


func _fs() -> Variant:
	return _test_fs if _test_fs != null else EditorInterface.get_resource_filesystem()


func _settings() -> Variant:
	return _test_settings if _test_settings != null else EditorInterface.get_editor_settings()


func _now() -> int:
	return int(_test_now_msec.call()) if _test_now_msec.is_valid() else Time.get_ticks_msec()


func _start_retry() -> void:
	if _test_fs != null:
		_test_retry_starts += 1
	if _retry != null:
		_retry.start()


func _pending_for(dir: String) -> PackedStringArray:
	if _test_pending.is_valid():
		return _test_pending.call(dir)
	return LevelBuilder.pending_imports(dir)


func _emit_report(r: Dictionary, dir: String, interactive: bool, duration_ms := 0, sha := "", timed_out := false) -> void:
	if _test_report.is_valid():
		_active_state.erase(dir)
		_test_report.call(r, dir, interactive)
		return
	_report(r, dir, interactive, duration_ms, sha, timed_out)


static func register_settings() -> void:
	if not ProjectSettings.has_setting(AUTOMATIC_SETTING):
		ProjectSettings.set_setting(AUTOMATIC_SETTING, true)
	ProjectSettings.set_initial_value(AUTOMATIC_SETTING, true)
	ProjectSettings.set_as_basic(AUTOMATIC_SETTING, true)
	ProjectSettings.add_property_info({"name": AUTOMATIC_SETTING, "type": TYPE_BOOL})
	var hook := LevelBuilder.AFTER_REFRESH_SETTING
	if not ProjectSettings.has_setting(hook):
		ProjectSettings.set_setting(hook, "")
	ProjectSettings.set_initial_value(hook, "")
	ProjectSettings.set_as_basic(hook, true)
	ProjectSettings.add_property_info({"name": hook, "type": TYPE_STRING, "hint": PROPERTY_HINT_FILE, "hint_string": "*.gd"})


func _ready() -> void:
	if DisplayServer.get_name() == "headless":
		return
	_recover_stale_states()
	_retry = Timer.new()
	_retry.one_shot = true
	_retry.wait_time = RETRY_SECONDS
	_retry.timeout.connect(_queue)
	add_child(_retry)
	_poll = Timer.new()
	_poll.one_shot = false
	_poll.wait_time = POLL_SECONDS
	_poll.timeout.connect(_poll_tick)
	add_child(_poll)
	_poll.start()
	var fs := EditorInterface.get_resource_filesystem()
	fs.filesystem_changed.connect(_queue)
	fs.resources_reimported.connect(func(_files: PackedStringArray) -> void: on_godot_reimported())
	if fs.has_signal(&"resources_reimporting"):
		fs.connect(&"resources_reimporting", func(_files: PackedStringArray) -> void: on_godot_reimporting())
	_queue()


func on_godot_reimporting() -> void:
	_godot_reimporting_since = _now()


func on_godot_reimported() -> void:
	_godot_reimporting_since = -1
	_queue()


## Godot is scanning, importing, or inside its own reimport window: no refresh, scan or scene
## reload may start now.
func godot_busy(fs: Variant = null) -> bool:
	var files: Variant = fs if fs != null else _fs()
	if _godot_reimporting_since >= 0 and _now() - _godot_reimporting_since < REIMPORT_WINDOW_MAX_MSEC:
		return true
	return files != null and (files.is_scanning() or EngineCompat.is_importing(files))


func _queue() -> void:
	if _test_fs != null:
		_test_queue_calls += 1
		return
	if _queued:
		return
	_queued = true
	if is_inside_tree():
		# process_frame (not call_deferred): refresh() may call fs.reimport_files(), which opens
		# an EditorProgress dialog that Godot forbids during message-queue flush.
		get_tree().process_frame.connect(_sync, CONNECT_ONE_SHOT)
	else:
		_sync.call_deferred()


func _poll_tick() -> void:
	poll_once()


static func _file_size(path: String) -> int:
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return -1
	var size := f.get_length()
	f.close()
	return size


## Cheap poll over known exports (and new folders under Layout.EXPORTS): checks modified times
## and sizes first and hashes export_manifest.json only when either changed. Triggers fs.scan()
## when an export changed, a generated scene disappeared, or a missing E301 entity scene appeared.
func poll_once(dirs_override: Variant = null) -> bool:
	if not bool(ProjectSettings.get_setting(AUTOMATIC_SETTING, true)):
		return false
	var fs: Variant = _fs()
	if fs == null or godot_busy(fs):
		return false
	var dirs: PackedStringArray = dirs_override if dirs_override is PackedStringArray else _poll_dirs()
	var needs_scan := false
	for dir: String in dirs:
		if LevelBuilder.ExportBundle.in_progress(dir):
			continue
		var manifest_path := dir.path_join(LevelBuilder.MANIFEST_FILE)
		if not FileAccess.file_exists(manifest_path):
			# a level deleted in Leveldot: the scan lets _sync drop its record and level list entry
			if _poll_state.erase(dir):
				needs_scan = true
			continue
		var mtime := FileAccess.get_modified_time(manifest_path)
		var size := _file_size(manifest_path)
		var has_scene := FileAccess.file_exists(dir.path_join(LevelBuilder.GENERATED_SCENE)) and FileAccess.file_exists(dir.path_join(LevelBuilder.COLLISION_SCENE))
		if not _poll_state.has(dir):
			var sha := FileAccess.get_sha256(manifest_path)
			_poll_state[dir] = {"mtime": mtime, "size": size, "sha": sha, "has_scene": has_scene}
			if not dir in _known_exports and dirs_override == null:
				needs_scan = true
			continue
		var prev: Dictionary = _poll_state[dir]
		if int(prev.mtime) != mtime or int(prev.get("size", -1)) != size:
			var sha := FileAccess.get_sha256(manifest_path)
			prev.mtime = mtime
			prev.size = size
			if sha != "" and sha != str(prev.sha):
				prev.sha = sha
				needs_scan = true
		if bool(prev.has_scene) and not has_scene:
			prev.has_scene = false
			needs_scan = true
		else:
			prev.has_scene = has_scene
	var failed := _get_failed(_settings())
	for dir: String in failed:
		var rec: Variant = failed[dir]
		if rec is Dictionary:
			for p: Variant in rec.get("missing", []):
				var path := str(p)
				if path != "" and FileAccess.file_exists(path) and not _seen_missing.has(path):
					_seen_missing[path] = true
					needs_scan = true
	if needs_scan:
		fs.scan()
		return true
	return false


func _poll_dirs() -> PackedStringArray:
	var dirs := PackedStringArray()
	var seen := {}
	for dir: String in _known_exports:
		seen[dir] = true
		dirs.append(dir)
	var root_abs := ProjectSettings.globalize_path(Layout.EXPORTS)
	if DirAccess.dir_exists_absolute(root_abs):
		for sub: String in DirAccess.get_directories_at(root_abs):
			if sub.begins_with(".") or sub.contains(".tmp-"):
				continue
			var dir := Layout.EXPORTS.path_join(sub)
			if not seen.has(dir) and FileAccess.file_exists(dir.path_join(LevelBuilder.MANIFEST_FILE)):
				seen[dir] = true
				dirs.append(dir)
	return dirs


func _wait_state(key: String, pending: PackedStringArray, now_ms: int) -> Dictionary:
	if not _waits.has(key):
		_waits[key] = {"deadline_ms": now_ms + GIVE_UP_MSEC, "pending": pending}
	else:
		var w: Dictionary = _waits[key]
		if w.pending != pending:
			w.deadline_ms = now_ms + GIVE_UP_MSEC
			w.pending = pending
	return _waits[key]


## Godot imported world.glb (or a prop's model) while the next save was still writing it (saves
## less than a second apart): its file system then counts the file as imported, and the newest
## one is never imported, so the level stayed on an older save until the next one (walk step 4,
## "A201 world.glb changed after Godot imported it"). When Godot has been idle for
## STALE_GRACE_MSEC and the import is still behind the file, the bridge imports those files
## itself, each file once per export; the refresh then follows from resources_reimported.
func _reimport_behind(wait: Dictionary, pending: PackedStringArray, now_ms: int) -> bool:
	var stale := PackedStringArray()
	var done: Dictionary = wait.get("reimported", {})
	for path: String in pending:
		if not done.has(path) and FileAccess.file_exists(path + ".import") and LevelBuilder.import_is_stale(path):
			stale.append(path)
	if stale.is_empty():
		wait.erase("idle_since")
		return false
	if not wait.has("idle_since"):
		wait["idle_since"] = now_ms
		return false
	if now_ms - int(wait.idle_since) < STALE_GRACE_MSEC:
		return false
	var fs: Variant = _fs()
	if fs == null or godot_busy(fs):
		return false
	_mark_reimported(wait, stale)
	wait.deadline_ms = now_ms + GIVE_UP_MSEC
	_in_reimport = true
	fs.reimport_files(stale)
	_in_reimport = false
	_start_retry()
	return true


## Godot's import of a file the refresh needs failed (it was being written by the next save) and
## Godot never imports it again by itself: the bridge imports it once per export.
func _reimport_failed(wait: Dictionary, path: String, now_ms: int) -> void:
	var fs: Variant = _fs()
	if path == "" or (wait.get("reimported", {}) as Dictionary).has(path) or fs == null or godot_busy(fs):
		return
	_mark_reimported(wait, PackedStringArray([path]))
	wait.deadline_ms = now_ms + GIVE_UP_MSEC
	_in_reimport = true
	fs.reimport_files(PackedStringArray([path]))
	_in_reimport = false


## The files the bridge imported itself for this export (each only once): path -> true.
static func _mark_reimported(wait: Dictionary, paths: PackedStringArray) -> void:
	var done: Dictionary = wait.get("reimported", {})
	for path: String in paths:
		done[path] = true
	wait["reimported"] = done


func _extend_waits(now_ms: int) -> void:
	for key: String in _waits:
		_waits[key].deadline_ms = now_ms + GIVE_UP_MSEC
		_waits[key].erase("idle_since")  # Godot is busy: it may still import the newest file itself


func _handle_retryable(dir: String, key: String, sha: String, r: Dictionary, pending: PackedStringArray, now_ms: int) -> void:
	# Export/refresh lock held or file temporarily locked: keep retrying, never give up,
	# and report once if the lock stays stuck past LOCK_REPORT_MSEC.
	_waits[key] = {"deadline_ms": now_ms + GIVE_UP_MSEC, "pending": pending}
	if not _retryable_since.has(key):
		_retryable_since[key] = now_ms
	elif now_ms - int(_retryable_since[key]) >= LOCK_REPORT_MSEC and not _retryable_reported.has(key):
		_retryable_reported[key] = true
		_emit_report(r, dir, false, 0, sha)
	if not _retryable_reported.has(key):
		_set_state(dir, RefreshStatus.STATE_WAITING, sha)  # a reported stuck lock stays reported
	_start_retry()


func _sync() -> void:
	_queued = false
	if _in_reimport:
		_start_retry()
		return
	if not bool(ProjectSettings.get_setting(AUTOMATIC_SETTING, true)):
		_report_auto_off()
		return
	var fs: Variant = _fs()
	if fs == null:
		return
	var now_ms := _now()
	if godot_busy(fs):
		_extend_waits(now_ms)
		_start_retry()  # look again when Godot is done (its signals may already have passed)
		return
	if _test_fs == null:
		_update_entity_types()
	var exports := PackedStringArray()
	find_exports(fs.get_filesystem(), exports)
	_known_exports = exports
	var settings: Variant = _settings()
	prune_results(settings)
	for dir in exports:
		var manifest_path := dir.path_join(LevelBuilder.MANIFEST_FILE)
		var sha := FileAccess.get_sha256(manifest_path)
		var in_prog := LevelBuilder.ExportBundle.in_progress(dir)
		var pending := _pending_for(dir)
		if _gave_up.has(dir):
			var rec: Dictionary = _gave_up[dir]
			if str(rec.get("sha", "")) != sha:
				_gave_up.erase(dir)
			elif not in_prog and bool(rec.get("waiting_imports", false)) and pending.is_empty():
				_gave_up.erase(dir)
			else:
				continue
		if not is_changed(dir, settings):
			continue
		if _noticed_sha.get(dir, "") != sha:
			_noticed_sha[dir] = sha
			_set_state(dir, RefreshStatus.STATE_NOTICED, sha)
		var key := dir + " " + sha
		if _running == key:
			# the last refresh of this export never returned (a script error stopped it): report
			# it once and remember it, instead of running into the same error on every change
			_running = ""
			_waits.erase(key)
			_retryable_since.erase(key)
			_retryable_reported.erase(key)
			_remember(dir, sha, PackedStringArray(), settings)
			_emit_report({"ok": false, "errors": PackedStringArray(["X401 The refresh stopped with a script error (see the Output panel). Export the level again from the level editor; if it happens again, update the Leveldot Bridge."]), "warnings": PackedStringArray()}, dir, false, 0, sha)
			continue
		if not in_prog and not pending.is_empty():
			var wait := _wait_state(key, pending, now_ms)
			if _reimport_behind(wait, pending, now_ms):
				continue
			if now_ms < int(wait.deadline_ms):
				_set_state(dir, RefreshStatus.STATE_WAITING, sha)
				_start_retry()  # world.glb or assets are still being imported
				continue
			var r_timeout := refresh(dir, false, true)
			if not r_timeout.ok and r_timeout.get("retryable", false):
				_handle_retryable(dir, key, sha, r_timeout, pending, now_ms)
				continue
			_waits.erase(key)
			_retryable_since.erase(key)
			_retryable_reported.erase(key)
			if not r_timeout.ok and not_ready(r_timeout):
				_gave_up[dir] = {"sha": sha, "waiting_imports": true}
			continue
		var timed_out := _waits.has(key) and now_ms >= int(_waits[key].deadline_ms)
		var r := refresh(dir, false, timed_out)
		if r.get("rolled_back", false):
			_waits.erase(key)
			_retryable_since.erase(key)
			_retryable_reported.erase(key)
			if not r.ok and not_ready(r):
				if not timed_out:
					_set_state(dir, RefreshStatus.STATE_WAITING, sha)  # a timed-out failure was reported
				_retry.start() if _retry != null else _start_retry()
		elif not r.ok and r.get("retryable", false):
			_handle_retryable(dir, key, sha, r, pending, now_ms)
		elif not r.ok and not timed_out and not_ready(r):
			_reimport_failed(_wait_state(key, pending, now_ms), str(r.get("reimport", "")), now_ms)
			_set_state(dir, RefreshStatus.STATE_WAITING, sha)
			_start_retry()
		else:
			_waits.erase(key)
			_retryable_since.erase(key)
			_retryable_reported.erase(key)
			if not r.ok and not_ready(r):
				_gave_up[dir] = {"sha": sha, "waiting_imports": not in_prog and not pending.is_empty()}
	if _test_fs == null:
		update_level_list(exports)


## Brings the game's level list up to date: a scene of the game that started or
## stopped showing a level changes which scene a Level Exit loads. A problem is said once.
func update_level_list(exports := PackedStringArray(), have_exports := true) -> Dictionary:
	var listed := LevelRegistry.update(exports, have_exports)
	var problem := str(listed.error)
	if listed.written:
		EditorInterface.get_resource_filesystem().update_file(listed.path)
		print("Leveldot Bridge: %d levels -> %s" % [listed.count, listed.path])
	if problem != "" and problem != _levels_problem:
		EditorInterface.get_editor_toaster().push_toast("Leveldot: level list not written", EditorToaster.SEVERITY_WARNING, problem)
	_levels_problem = problem
	return listed


## The refresh failed because the export was not completely there or imported yet.
static func not_ready(r: Dictionary) -> bool:
	for e: String in r.errors:
		if e.begins_with("X402") or e.begins_with("A201"):
			return true
	return false


## True while the Leveldot screen is in view (leveldot_screen.gd sets it): it shows a refresh or a written
## types file itself (lists, status bar), so a success needs no toast then; a failure or a
## warning is still a toast.
static var screen_in_view := false


## Writes the entity types file when the entities folder changed (a toast says so; a problem is
## said once). Returns what EntityTypesExport.update_if_changed() returned.
func update_entity_types() -> Dictionary:
	var r := EntityTypesExport.update_if_changed()
	_report_types(r)
	return r


func _update_entity_types() -> void:
	update_entity_types()


func _report_types(r: Dictionary) -> void:
	if r.is_empty():
		_types_problem = ""
		return
	types_reported.emit.call_deferred()
	if r.ok:
		_types_problem = ""
		EditorInterface.get_resource_filesystem().update_file(r.path)
		print("Leveldot Bridge: %d entity types -> %s" % [r.count, r.file])
		if not screen_in_view:
			EditorInterface.get_editor_toaster().push_toast("Leveldot: %d entity types written to %s" % [r.count, r.path], EditorToaster.SEVERITY_INFO, EntityTypesExport.summary(r))
		return
	var problem := EntityTypesExport.summary(r)
	if problem != _types_problem:
		_types_problem = problem
		EditorInterface.get_editor_toaster().push_toast("Leveldot: entity types not written", EditorToaster.SEVERITY_WARNING, problem)


## Complete and interrupted exports in folders Godot sees. The journal itself is hidden.
static func find_exports(folder: Object, out: PackedStringArray) -> void:
	if folder == null or str(folder.get_name()).contains(".tmp-"):
		return  # an export the level editor is still writing
	var found := 0
	for i in folder.get_file_count():
		if folder.get_file(i) in BUNDLE_FILES:
			found += 1
	var path: String = str(folder.get_path())
	if found == BUNDLE_FILES.size() or LevelBuilder.ExportBundle.in_progress(path):
		out.append(path.trim_suffix("/") if path != "res://" else "res://")
	for i in folder.get_subdir_count():
		find_exports(folder.get_subdir(i), out)


static func _get_failed(editor: Variant) -> Dictionary:
	if editor == null:
		return {}
	var raw: Variant = editor.get_project_metadata(SECTION, FAILED_KEY, {})
	return raw if raw is Dictionary else {}


## Extracts missing res:// entity scene paths named by E301 errors.
static func _missing_files_from_errors(errors: PackedStringArray) -> PackedStringArray:
	var out := PackedStringArray()
	var prefix := "E301 The entity scene "
	var marker := " for entity "
	for e: String in errors:
		if not e.begins_with(prefix):
			continue
		var at := e.find(marker, prefix.length())
		if at <= prefix.length():
			continue
		var path := e.substr(prefix.length(), at - prefix.length()).strip_edges()
		if path != "" and not path in out:
			out.append(path)
	return out


## The export changed since it was refreshed (or was never refreshed in this project),
## its generated outputs are missing after a previous success, or a file named as missing
## by a remembered E301 failure has appeared.
static func is_changed(dir: String, settings: Object = null) -> bool:
	if LevelBuilder.ExportBundle.in_progress(dir):
		return true
	var editor: Variant = settings if settings != null else EditorInterface.get_editor_settings()
	var done: Dictionary = editor.get_project_metadata(SECTION, DONE_KEY, {})
	var sha := FileAccess.get_sha256(dir.path_join(LevelBuilder.MANIFEST_FILE))
	if str(done.get(dir, "")) != sha:
		return true
	var failed := _get_failed(editor)
	var fail_rec: Variant = failed.get(dir)
	if fail_rec is Dictionary and str(fail_rec.get("sha", "")) == sha:
		for p: Variant in fail_rec.get("missing", []):
			var path := str(p)
			if path != "" and ResourceLoader.exists(path, "PackedScene"):
				return true
		return false
	return not FileAccess.file_exists(dir.path_join(LevelBuilder.GENERATED_SCENE)) or not FileAccess.file_exists(dir.path_join(LevelBuilder.COLLISION_SCENE))


## Godot has imported everything the refresh needs: world.glb, the props' models, the audio and
## the height images.
static func is_imported(dir: String) -> bool:
	return LevelBuilder.pending_imports(dir).is_empty()


## Refreshes one export and says how it went: a dialog when the user asked (`interactive`),
## otherwise a toast. Permanent failures are remembered once per export (with any missing E301
## scene paths so creating them retries automatically); not-ready / retryable failures are never
## persisted into refreshed_exports. Remembers the manifest SHA actually built, never a newer
## export that landed while the build or after-refresh hook was running.
func refresh(dir: String, interactive: bool, remember_failure := true) -> Dictionary:
	var manifest_path := dir.path_join(LevelBuilder.MANIFEST_FILE)
	var initial_sha := FileAccess.get_sha256(manifest_path)
	var started_ms := Time.get_ticks_msec()
	_running = dir + " " + initial_sha
	# A retry while Godot is still importing keeps saying "importing"; a stuck lock that was
	# already reported as a failure is not turned back into progress.
	if not _retryable_reported.has(_running) and _active_state.get(dir, "") != RefreshStatus.STATE_WAITING + " " + initial_sha:
		_set_state(dir, RefreshStatus.STATE_REFRESHING, initial_sha)
	var r: Dictionary = _test_refresh.call(dir) if _test_refresh.is_valid() else LevelBuilder.refresh(dir)
	var fs: Variant = _fs()
	# world.glb imported before the bridge gave meshes their lightmap size: import it
	# again (the post-import plugin runs now) and refresh once more
	var stale_glb := str(r.get("lightmap_reimport", ""))
	if r.ok and stale_glb != "" and fs != null and not godot_busy(fs):
		# reimport_files pumps the editor loop and may fire filesystem signals re-entrantly:
		# clear _running and guard _sync so it never mistakes this for an aborted script error.
		_running = ""
		_in_reimport = true
		fs.reimport_files(PackedStringArray([stale_glb]))
		_in_reimport = false
		initial_sha = FileAccess.get_sha256(manifest_path)
		_running = dir + " " + initial_sha
		r = _test_refresh.call(dir) if _test_refresh.is_valid() else LevelBuilder.refresh(dir)
	_running = ""
	var duration_ms := maxi(1, Time.get_ticks_msec() - started_ms)
	var settings: Variant = _settings()
	if r.get("rolled_back", false):
		if fs != null:
			fs.scan.call_deferred()
		if not r.ok and not_ready(r):
			_restored_waiting[dir] = true
			_forget(dir, settings)
	if not r.ok and not interactive and r.get("retryable", false):
		return r
	if not r.ok and not remember_failure and not interactive and not_ready(r):
		return r
	var built_sha := str(r.get("manifest_sha", ""))
	if built_sha == "":
		built_sha = initial_sha
	if _should_remember(r, _restored_waiting.has(dir)):
		_restored_waiting.erase(dir)
		var missing: Variant = null if r.ok else _missing_files_from_errors(r.get("errors", PackedStringArray()))
		_remember(dir, built_sha, missing, settings)
		if r.ok:
			_gave_up.erase(dir)
			var current_sha := FileAccess.get_sha256(manifest_path)
			if current_sha != "" and current_sha != built_sha:
				_queue()
	if r.ok:
		if fs != null:
			# the colliders first: the world scene instances them
			fs.update_file(r.scene_path.get_base_dir().path_join(LevelBuilder.COLLISION_SCENE))
			fs.update_file(r.scene_path)
			if FileAccess.file_exists(LevelRegistry.list_path()):
				fs.update_file(LevelRegistry.list_path())  # the refresh keeps the level list current
		var stale := queue_reloads(r.scene_path)
		if not stale.is_empty():
			r.warnings.append("%s still show%s the previous level: %s unsaved changes. Save, then Scene > Reload Saved Scene." % [
				", ".join(stale), "s" if stale.size() == 1 else "", "it has" if stale.size() == 1 else "they have"])
	# "Timed out waiting for imports" only while Godot still has files of the export to import;
	# a mismatched or incomplete bundle that stayed broken says its own cause and next step.
	var timed_out: bool = not r.ok and remember_failure and not interactive and not_ready(r) and not _pending_for(dir).is_empty()
	_emit_report(r, dir, interactive, duration_ms, built_sha, timed_out)
	return r


static func _should_remember(r: Dictionary, _restored_waiting := false) -> bool:
	return r.ok or (not r.get("retryable", false) and not not_ready(r))


static func _forget(dir: String, settings: Object = null) -> void:
	var editor: Variant = settings if settings != null else EditorInterface.get_editor_settings()
	var done: Dictionary = editor.get_project_metadata(SECTION, DONE_KEY, {})
	if done.erase(dir):
		editor.set_project_metadata(SECTION, DONE_KEY, done)
	var failed := _get_failed(editor)
	if failed.erase(dir):
		editor.set_project_metadata(SECTION, FAILED_KEY, failed)


## Records `sha` (or the export's current manifest when empty) as handled. When `failed_missing`
## is a PackedStringArray (a permanent failure), records it under FAILED_KEY so missing generated
## scenes do not loop while missing E301 scenes still trigger a retry once created.
static func _remember(dir: String, sha := "", failed_missing: Variant = null, settings: Object = null) -> void:
	var editor: Variant = settings if settings != null else EditorInterface.get_editor_settings()
	var done: Dictionary = editor.get_project_metadata(SECTION, DONE_KEY, {})
	var recorded := sha if sha != "" else FileAccess.get_sha256(dir.path_join(LevelBuilder.MANIFEST_FILE))
	done[dir] = recorded
	editor.set_project_metadata(SECTION, DONE_KEY, done)
	var failed := _get_failed(editor)
	if failed_missing is PackedStringArray:
		failed[dir] = {"sha": recorded, "missing": Array(failed_missing)}
		editor.set_project_metadata(SECTION, FAILED_KEY, failed)
	elif failed.erase(dir):
		editor.set_project_metadata(SECTION, FAILED_KEY, failed)


## Open scenes keep showing the previous level after a refresh (the editor does not reload an
## instanced scene that changed on disk). Queues the generated scene and every open scene that
## uses it for one reload once Godot is idle (flush_reloads), unless that scene has unsaved changes;
## returns the ones left as they were.
func queue_reloads(scene_path: String) -> PackedStringArray:
	if _test_fs != null:
		return PackedStringArray()
	var found := open_scenes_using(scene_path)
	for open: String in found.reload:
		_reload_queue[open] = true
	if not _reload_queue.is_empty() and not _reload_hooked and is_inside_tree():
		_reload_hooked = true
		get_tree().process_frame.connect(flush_reloads, CONNECT_ONE_SHOT)
	return found.stale


## Reloads the queued open scenes, each once, when Godot is out of its scan / import / reimport
## window and no bridge import is pumping the loop; otherwise tries again next frame. A scene that
## got unsaved changes meanwhile is left alone with a warning.
func flush_reloads() -> void:
	_reload_hooked = false
	if _reload_queue.is_empty():
		return
	if _in_reimport or godot_busy():
		if is_inside_tree():
			_reload_hooked = true
			get_tree().process_frame.connect(flush_reloads, CONNECT_ONE_SHOT)
		return
	var unsaved := EngineCompat.unsaved_scenes()
	var open := EditorInterface.get_open_scenes()
	for path: String in _reload_queue.keys():
		if not path in open:
			continue
		if path in unsaved:
			push_warning("Leveldot Bridge: %s still shows the previous level: it has unsaved changes. Save, then Scene > Reload Saved Scene." % path.trim_prefix("res://"))
		else:
			EditorInterface.reload_scene_from_path(path)
	_reload_queue.clear()


## The open scenes that show `scene_path` (or its colliders), directly or through other scenes:
## {"reload": the saved ones, "stale": the ones with unsaved changes (shown without res://)}.
static func open_scenes_using(scene_path: String) -> Dictionary:
	var unsaved := EngineCompat.unsaved_scenes()
	var stale := PackedStringArray()
	var reload := PackedStringArray()
	var colliders := scene_path.get_base_dir().path_join(LevelBuilder.COLLISION_SCENE)
	var targets := {scene_path: true, colliders: true}
	for path: String in [scene_path, colliders]:
		var uid := LevelBuilder.scene_uid(path)
		if uid != ResourceUID.INVALID_ID:
			targets[ResourceUID.id_to_text(uid)] = true
	var dependencies := {}
	for open: String in EditorInterface.get_open_scenes():
		if not _uses_refreshed_scene(open, targets, dependencies):
			continue
		if open in unsaved:
			stale.append(open.trim_prefix("res://"))
		else:
			reload.append(open)
	return {"reload": reload, "stale": stale}


static func _uses_refreshed_scene(path: String, targets: Dictionary, dependencies: Dictionary) -> bool:
	var visited := {}
	var pending: Array[String] = [path]
	while not pending.is_empty():
		var next: String = pending.pop_back()
		if targets.has(next):
			return true
		if not next.begins_with("res://") or visited.has(next):
			continue
		visited[next] = true
		if not dependencies.has(next):
			dependencies[next] = ResourceLoader.get_dependencies(next)
		for dependency: String in dependencies[next]:
			if targets.has(dependency.get_slice("::", 0)):
				return true
			pending.append(LevelRegistry.dependency_path(dependency))
	return false


## Clears any active (noticed/waiting/refreshing) states persisted from a previous crashed session.
func _recover_stale_states() -> void:
	var store := EditorInterface.get_editor_settings()
	var results: Dictionary = store.get_project_metadata(SECTION, RESULTS_KEY, {})
	if RefreshStatus.clear_stale_active(results):
		store.set_project_metadata(SECTION, RESULTS_KEY, results)
		_write_status_if_changed(results)


## Manifest SHA-256 cached by file mtime so repeated scans hash only when the file changed.
func _manifest_sha(dir: String) -> String:
	var manifest := dir.path_join(LevelBuilder.MANIFEST_FILE)
	var mtime := FileAccess.get_modified_time(manifest)
	if mtime > 0 and _manifest_mtimes.has(dir) and int(_manifest_mtimes[dir][0]) == mtime:
		return str(_manifest_mtimes[dir][1])
	var sha := FileAccess.get_sha256(manifest)
	if mtime > 0 and sha != "":
		_manifest_mtimes[dir] = [mtime, sha]
	return sha


## Records a transient progress state ("noticed", "waiting", "refreshing") for `dir`.
## Skips redundant writes when state + sha are unchanged, preserves previous final result fields,
## and updates only the toolbar / status file (does not trigger full Leveldot screen reloads).
func _set_state(dir: String, state: String, sha := "") -> void:
	var manifest_sha := sha if sha != "" else _manifest_sha(dir)
	var state_key := state + " " + manifest_sha
	if _active_state.get(dir, "") == state_key:
		return
	_active_state[dir] = state_key
	var store: Variant = _settings()
	var results: Dictionary = store.get_project_metadata(SECTION, RESULTS_KEY, {})
	var prev: Dictionary = results.get(dir, {}) if results.get(dir, {}) is Dictionary else {}
	var record := RefreshStatus.with_progress(prev, dir, state, manifest_sha)
	results[dir] = record
	store.set_project_metadata(SECTION, RESULTS_KEY, results)
	_write_status_if_changed(results)
	status_changed.emit.call_deferred(dir, record)


## Records a skipped refresh ("auto_off" or "up_to_date") and toasts once per export when auto refresh is off.
func _report_skipped(dir: String, reason: String, sha := "") -> void:
	var manifest_sha := sha if sha != "" else _manifest_sha(dir)
	_active_state.erase(dir)
	var record := RefreshStatus.build_skipped(dir, reason, manifest_sha)
	_record_entry(dir, record)
	if reason == RefreshStatus.SKIP_AUTO_OFF and _auto_off_announced.get(dir, "") != manifest_sha:
		_auto_off_announced[dir] = manifest_sha
		EditorInterface.get_editor_toaster().push_toast(
			RefreshStatus.toast_headline(record),
			EditorToaster.SEVERITY_WARNING,
			record.text)


## When automatic refresh is turned off, report changed exports once instead of staying silent.
func _report_auto_off() -> void:
	var fs := EditorInterface.get_resource_filesystem()
	if fs == null or fs.is_scanning() or fs.get_filesystem() == null:
		return
	var done: Dictionary = EditorInterface.get_editor_settings().get_project_metadata(SECTION, DONE_KEY, {})
	var exports := PackedStringArray()
	find_exports(fs.get_filesystem(), exports)
	for dir in exports:
		var sha := _manifest_sha(dir)
		if str(done.get(dir, "")) == sha and not LevelBuilder.ExportBundle.in_progress(dir):
			continue
		if _auto_off_announced.get(dir, "") != sha:
			_report_skipped(dir, RefreshStatus.SKIP_AUTO_OFF, sha)


## Most recently updated refresh record in RESULTS_KEY: {"dir", "record"} or {}.
func latest_record() -> Dictionary:
	var store := EditorInterface.get_editor_settings()
	var results: Dictionary = store.get_project_metadata(SECTION, RESULTS_KEY, {})
	return RefreshStatus.latest_entry(results)


func _report(r: Dictionary, dir: String, interactive: bool, duration_ms := 0, manifest_sha := "", timed_out := false) -> void:
	var warnings: PackedStringArray = r.get("warnings", PackedStringArray())
	for e in r.errors:
		push_error("Leveldot Bridge: " + e)
	for w in warnings:
		push_warning("Leveldot Bridge: " + w)
	var sha := manifest_sha if manifest_sha != "" else _manifest_sha(dir)
	var record := RefreshStatus.build_outcome(dir, r, duration_ms, sha, timed_out)
	if r.ok:
		print("Leveldot Bridge: %d objects -> %s (%s)" % [r.object_count, r.scene_path, RefreshStatus.duration_text(duration_ms)])
	_auto_off_announced.erase(dir)
	_active_state.erase(dir)
	_record_entry(dir, record)
	if interactive:
		var d := AcceptDialog.new()
		d.title = "Leveldot Bridge"
		d.dialog_text = record.text
		d.confirmed.connect(d.queue_free)
		d.canceled.connect(d.queue_free)
		EditorInterface.get_base_control().add_child(d)
		d.popup_centered()
		return
	var severity := EditorToaster.SEVERITY_INFO
	if record.state == RefreshStatus.STATE_FAILED:
		severity = EditorToaster.SEVERITY_ERROR
	elif record.state == RefreshStatus.STATE_WARNINGS:
		severity = EditorToaster.SEVERITY_WARNING
	EditorInterface.get_editor_toaster().push_toast(RefreshStatus.toast_headline(record), severity, record.text)


## Keeps how the refresh of `dir` went, writes the return-channel status file, and notifies listeners.
func _record_entry(dir: String, record: Dictionary) -> void:
	var store := EditorInterface.get_editor_settings()
	var results: Dictionary = store.get_project_metadata(SECTION, RESULTS_KEY, {})
	results[dir] = record
	_drop_gone(results)
	store.set_project_metadata(SECTION, RESULTS_KEY, results)
	_write_status_if_changed(results)
	status_changed.emit.call_deferred(dir, record)
	reported.emit.call_deferred(dir)


## Removes the records of exports that were deleted or moved; true when one went.
static func _drop_gone(results: Dictionary) -> bool:
	var dropped := false
	for known: String in results.keys():
		if not FileAccess.file_exists(known.path_join(LevelBuilder.MANIFEST_FILE)):
			results.erase(known)
			dropped = true
	return dropped


## A level deleted in the level editor takes its record with it: the toolbar (and the status file
## Leveldot reads) then show the latest remaining refresh, or nothing when none is left.
func prune_results(settings: Variant = null) -> bool:
	var store: Variant = settings if settings != null else _settings()
	var results: Dictionary = store.get_project_metadata(SECTION, RESULTS_KEY, {})
	if not _drop_gone(results):
		return false
	store.set_project_metadata(SECTION, RESULTS_KEY, results)
	_write_status_if_changed(results)
	var latest := RefreshStatus.latest_entry(results)
	# at once (not deferred): _sync runs on a frame of its own, and the toolbar only repaints
	status_changed.emit(str(latest.get("dir", "")), latest.get("record", {}))
	return true


func _write_status_if_changed(results: Dictionary) -> void:
	if _test_fs != null:
		return  # headless test doubles: no file under the test project's .godot folder
	var h := hash(results)
	if h == _last_status_hash:
		return
	_last_status_hash = h
	RefreshStatus.write_status_file(results)
