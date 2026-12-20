@tool
extends RefCounted
## Refresh state records, plain-language error formatting, and the return-channel status file
## (.godot/leveldot_bridge/refresh_status.json) read by Leveldot Editor.
## No EditorInterface dependency: usable from auto_refresh.gd, leveldot_model.gd, screen_*.gd
## and headless tests. Works on Godot 4.4 and every later 4.x.

const STATUS_FILE := "res://.godot/leveldot_bridge/refresh_status.json"
const STATUS_SCHEMA_VERSION := 1

const STATE_NOTICED := "noticed"
const STATE_WAITING := "waiting"
const STATE_REFRESHING := "refreshing"
const STATE_OK := "ok"
const STATE_WARNINGS := "warnings"
const STATE_FAILED := "failed"
const STATE_SKIPPED := "skipped"

const SKIP_AUTO_OFF := "auto_off"
const SKIP_UP_TO_DATE := "up_to_date"

const ACTIVE_STATES := [STATE_NOTICED, STATE_WAITING, STATE_REFRESHING]


## Display name of the level in `dir` (from level.json project_name, else folder name).
static func level_name(dir: String) -> String:
	var level_path := dir.path_join("level.json")
	if FileAccess.file_exists(level_path):
		var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(level_path))
		if parsed is Dictionary:
			var project_name := str(parsed.get("project_name", "")).strip_edges()
			if project_name != "":
				return project_name
	var folder := dir.trim_suffix("/").get_file()
	return folder if folder != "" else "res://"


## "14:03:12" today, "12 Nov 14:03:12" on another day, "" for <= 0.
## `now_unix` < 0 uses the current system clock.
static func time_text(unix: int, include_seconds := true, now_unix := -1) -> String:
	if unix <= 0:
		return ""
	var bias := int(Time.get_time_zone_from_system().bias) * 60
	var then := Time.get_datetime_dict_from_unix_time(unix + bias)
	var current := int(Time.get_unix_time_from_system()) if now_unix < 0 else now_unix
	var now := Time.get_datetime_dict_from_unix_time(current + bias)
	var clock := ("%02d:%02d:%02d" % [then.hour, then.minute, then.second]) if include_seconds else ("%02d:%02d" % [then.hour, then.minute])
	if then.year == now.year and then.month == now.month and then.day == now.day:
		return clock
	var months := ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
	return "%d %s %s" % [then.day, months[then.month - 1], clock]


## Human-readable duration from milliseconds: "<0.1 s", "0.8 s", "12 s", or "" when <= 0.
static func duration_text(duration_ms: int) -> String:
	if duration_ms <= 0:
		return ""
	if duration_ms < 100:
		return "<0.1 s"
	if duration_ms < 10000:
		return "%.1f s" % (float(duration_ms) / 1000.0)
	return "%d s" % roundi(float(duration_ms) / 1000.0)


## Extracts a 4-character diagnostic code (e.g. "X402", "A201", "E301") from the start or end.
static func extract_code(raw: String) -> String:
	var text := raw.strip_edges()
	if text.length() >= 5 and text[4] == " ":
		var head := text.substr(0, 4)
		if _is_code(head):
			return head
	if text.ends_with("]") and text.length() >= 6:
		var open := text.rfind("[")
		if open >= 0:
			var tail := text.substr(open + 1, text.length() - open - 2)
			if _is_code(tail):
				return tail
	return ""


static func _is_code(token: String) -> bool:
	if token.length() != 4:
		return false
	var first := token.unicode_at(0)
	if first < 65 or first > 90:
		return false
	for i in range(1, 4):
		var c := token.unicode_at(i)
		if c < 48 or c > 57:
			return false
	return true


## Turns a raw bridge error (which may start with a code like "X402 ...") into plain language
## with the next step clear and the code in brackets at the end: "... [X402]".
static func format_error(raw: String) -> String:
	var text := raw.strip_edges()
	if text == "":
		return ""
	if text.ends_with("]") and text.length() >= 6:
		var open := text.rfind("[")
		if open >= 0 and _is_code(text.substr(open + 1, text.length() - open - 2)):
			return text
	var code := ""
	var body := text
	if text.length() >= 5 and text[4] == " " and _is_code(text.substr(0, 4)):
		code = text.substr(0, 4)
		body = text.substr(5).strip_edges()
	if code == "":
		return text
	var lower := body.to_lower()
	if code == "A201" and lower.contains(".gdignore"):
		return "Export to a folder Godot imports (this folder is hidden by .gdignore), then refresh. %s [%s]" % [_sentence(body), code]
	if code == "A201" and (lower.contains("not imported") or lower.contains("no imported scene") or lower.contains("changed after godot imported")):
		return "Let Godot finish importing, then press Refresh on the Leveldot screen (%s). [%s]" % [body.trim_suffix("."), code]
	if code == "E301" and lower.contains("entity scene"):
		return "Create or restore the missing entity scene on the Leveldot screen, then refresh (%s). [%s]" % [body.trim_suffix("."), code]
	if code == "X403":
		return "Move or rename the scene that Leveldot did not write, then refresh (%s). [%s]" % [body.trim_suffix("."), code]
	if code == "X402" and lower.contains("export_schema_version"):
		return "Export again from Leveldot (it updates the Bridge to match), then refresh. [%s]" % code
	if code == "X401" and lower.contains("script error"):
		return "Check the Output panel for the script error, export again from Leveldot, and update Leveldot Bridge if it repeats. [%s]" % code
	var clean := _sentence(body)
	var has_step := lower.contains("export") or lower.contains("refresh") or lower.contains("reimport") or lower.contains("create") or lower.contains("move") or lower.contains("update")
	if not has_step:
		match code:
			"X402", "P001", "P002", "E302", "E303":
				clean += " Export again from Leveldot, then refresh."
			"X401":
				clean += " Check file permissions or locks on the folder, then refresh."
			"A201":
				clean += " Let Godot finish importing or export again, then refresh."
			"E301":
				clean += " Create or restore the missing scene, then refresh."
	return "%s [%s]" % [clean, code]


static func _sentence(text: String) -> String:
	var s := text.strip_edges()
	if s == "":
		return ""
	var first_word := s.get_slice(" ", 0)
	if not first_word.contains(".") and not first_word.contains("/"):
		s = s.substr(0, 1).to_upper() + s.substr(1)  # a file name or path keeps its spelling
	if not s.ends_with(".") and not s.ends_with("!") and not s.ends_with("?"):
		s += "."
	return s


## Plain-language failure message when automatic refresh timed out waiting for Godot imports.
static func format_timeout(name: String, raw_errors: PackedStringArray) -> String:
	var code := "A201"
	for e: String in raw_errors:
		var found := extract_code(e)
		if found != "":
			code = found
			break
	return "Timed out waiting for Godot to finish importing %s. Let Godot finish importing (or right-click world.glb → Reimport), then press Refresh on the Leveldot screen. [%s]" % [name, code]


## Builds a normalized refresh record extending RESULTS_KEY (keeping time, ok, objects, text).
static func make_record(dir: String, state: String, extra := {}, now_unix := -1) -> Dictionary:
	var when := int(extra.get("time", int(Time.get_unix_time_from_system()) if now_unix < 0 else now_unix))
	var name := str(extra.get("level_name", "")).strip_edges()
	if name == "":
		name = level_name(dir)
	var warnings: Array = []
	for w: Variant in extra.get("warnings", []):
		warnings.append(str(w))
	var msg := str(extra.get("message", ""))
	var full := str(extra.get("text", msg))
	return {
		"time": when,
		"ok": state != STATE_FAILED,
		"state": state,
		"level_name": name,
		"manifest_sha": str(extra.get("manifest_sha", "")),
		"objects": int(extra.get("objects", 0)),
		"duration_ms": int(extra.get("duration_ms", 0)),
		"warnings": warnings,
		"message": msg,
		"text": full,
		"skip_reason": str(extra.get("skip_reason", "")),
	}


## Builds a progress record ("noticed", "waiting", "refreshing").
static func build_progress(dir: String, state: String, manifest_sha := "", now_unix := -1, name_override := "") -> Dictionary:
	return with_progress({}, dir, state, manifest_sha, now_unix, name_override)


## Overlays a transient progress state onto `prev` without erasing the last final result's
## text, warnings, objects, ok or duration_ms.
static func with_progress(prev: Dictionary, dir: String, state: String, manifest_sha := "", now_unix := -1, name_override := "") -> Dictionary:
	var name := name_override if name_override != "" else str(prev.get("level_name", "")).strip_edges()
	if name == "":
		name = level_name(dir)
	var when := int(Time.get_unix_time_from_system()) if now_unix < 0 else now_unix
	var msg := "Refreshing %s…" % name
	if state == STATE_NOTICED:
		msg = "New export of %s noticed; waiting for Godot…" % name
	elif state == STATE_WAITING:
		msg = "Waiting for Godot to finish importing %s…" % name
	var rec := prev.duplicate(true) if not prev.is_empty() else make_record(dir, state, {
		"level_name": name,
		"manifest_sha": manifest_sha,
		"message": msg,
		"text": msg,
	}, when)
	rec["level_name"] = name
	rec["active_state"] = state
	rec["active_message"] = msg
	rec["active_sha"] = manifest_sha
	rec["active_time"] = when
	return rec


## Effective state of a record: active_state if currently in progress, else its final state.
static func effective_state(record: Dictionary) -> String:
	var active := str(record.get("active_state", ""))
	if active in ACTIVE_STATES:
		return active
	return str(record.get("state", STATE_OK if record.get("ok", true) == true else STATE_FAILED))


## Clears stale active states left behind by a crash on plugin startup.
## If a record has a prior final outcome, restores it; if its only state was active,
## marks it failed with "Interrupted — refresh again." Returns true if anything changed.
static func clear_stale_active(results: Dictionary, now_unix := -1) -> bool:
	var changed := false
	var when := int(Time.get_unix_time_from_system()) if now_unix < 0 else now_unix
	for dir: String in results.keys():
		var rec: Variant = results[dir]
		if not rec is Dictionary:
			continue
		var d: Dictionary = rec
		var active := str(d.get("active_state", ""))
		var base_state := str(d.get("state", ""))
		if not (active in ACTIVE_STATES) and not (base_state in ACTIVE_STATES):
			continue
		changed = true
		d.erase("active_state")
		d.erase("active_message")
		d.erase("active_sha")
		d.erase("active_time")
		if base_state in ACTIVE_STATES or base_state == "":
			var name := str(d.get("level_name", "")).strip_edges()
			if name == "":
				name = level_name(dir)
			var msg := "Interrupted — refresh again."
			results[dir] = make_record(dir, STATE_FAILED, {
				"level_name": name,
				"manifest_sha": str(d.get("manifest_sha", "")),
				"message": msg,
				"text": "The previous refresh of %s was interrupted. Press Refresh on the Leveldot screen." % name,
			}, when)
	return changed


## Builds a skipped record (SKIP_AUTO_OFF or SKIP_UP_TO_DATE).
static func build_skipped(dir: String, reason: String, manifest_sha := "", now_unix := -1, name_override := "") -> Dictionary:
	var name := name_override if name_override != "" else level_name(dir)
	var msg := "Up to date (nothing changed since the last refresh)."
	if reason == SKIP_AUTO_OFF:
		msg = "Automatic refresh is off. Press Refresh on the Leveldot screen (or turn Auto refresh on)."
	return make_record(dir, STATE_SKIPPED, {
		"level_name": name,
		"manifest_sha": manifest_sha,
		"skip_reason": reason,
		"message": msg,
		"text": msg,
	}, now_unix)


## Builds the outcome record from LevelBuilder.refresh()'s dictionary.
static func build_outcome(dir: String, r: Dictionary, duration_ms := 0, manifest_sha := "", timed_out := false, now_unix := -1, name_override := "") -> Dictionary:
	var name := name_override if name_override != "" else level_name(dir)
	var raw_warnings: PackedStringArray = r.get("warnings", PackedStringArray())
	var raw_errors: PackedStringArray = r.get("errors", PackedStringArray())
	var warnings := []
	for w: String in raw_warnings:
		warnings.append(w)
	var objects := int(r.get("object_count", 0))
	var dur := duration_text(duration_ms)
	if r.get("ok", false) == true:
		var state := STATE_WARNINGS if not warnings.is_empty() else STATE_OK
		var summary := "Refreshed %d object%s%s." % [objects, "" if objects == 1 else "s", " in " + dur if dur != "" else ""]
		if state == STATE_WARNINGS:
			summary = "Refreshed %d object%s with %d warning%s%s." % [objects, "" if objects == 1 else "s", warnings.size(), "" if warnings.size() == 1 else "s", " in " + dur if dur != "" else ""]
		var text := "Level refreshed: %d object%s%s.\n%s" % [objects, "" if objects == 1 else "s", " (%s)" % dur if dur != "" else "", str(r.get("scene_path", ""))]
		if not warnings.is_empty():
			text += "\n\n" + "\n".join(raw_warnings)
		return make_record(dir, state, {
			"level_name": name,
			"manifest_sha": manifest_sha,
			"objects": objects,
			"duration_ms": duration_ms,
			"warnings": warnings,
			"message": summary,
			"text": text,
		}, now_unix)
	var formatted := PackedStringArray()
	if timed_out:
		formatted.append(format_timeout(name, raw_errors))
	else:
		for e: String in raw_errors:
			formatted.append(format_error(e))
	if formatted.is_empty():
		formatted.append("Could not refresh %s. Check the Output panel and export again from Leveldot." % name)
	var headline := "Refresh of %s failed:\n%s" % [name, "\n".join(formatted)]
	if not warnings.is_empty():
		headline += "\n\n" + "\n".join(raw_warnings)
	return make_record(dir, STATE_FAILED, {
		"level_name": name,
		"manifest_sha": manifest_sha,
		"objects": 0,
		"duration_ms": duration_ms,
		"warnings": warnings,
		"message": formatted[0],
		"text": headline,
	}, now_unix)


## Compact label for the Godot editor's persistent top-toolbar status control.
static func toolbar_text(record: Dictionary, now_unix := -1) -> String:
	if record.is_empty():
		return "Leveldot"
	var name := str(record.get("level_name", "")).strip_edges()
	if name == "":
		name = "Level"
	var state := effective_state(record)
	var when := time_text(int(record.get("time", 0)), true, now_unix)
	var dur := duration_text(int(record.get("duration_ms", 0)))
	match state:
		STATE_NOTICED:
			return "Noticed %s…" % name
		STATE_WAITING:
			return "Importing %s…" % name
		STATE_REFRESHING:
			return "Refreshing %s…" % name
		STATE_OK:
			var tail := when
			if dur != "":
				tail = ("%s · %s" % [when, dur]) if when != "" else dur
			return ("%s refreshed %s" % [name, tail]).strip_edges()
		STATE_WARNINGS:
			return ("%s refreshed (warnings) %s" % [name, when]).strip_edges()
		STATE_FAILED:
			return "%s: refresh failed" % name
		STATE_SKIPPED:
			if str(record.get("skip_reason", "")) == SKIP_AUTO_OFF:
				return "%s: auto refresh off" % name
			return ("%s up to date %s" % [name, when]).strip_edges()
	return "Leveldot"


## Tooltip for the persistent toolbar status control.
static func toolbar_tooltip(record: Dictionary, dir := "", now_unix := -1) -> String:
	if record.is_empty():
		return "Leveldot Bridge: no refresh yet.\nClick to open the Leveldot screen."
	var name := str(record.get("level_name", "Level"))
	var active := str(record.get("active_state", "")) in ACTIVE_STATES
	var when := time_text(int(record.get("active_time", record.get("time", 0))) if active else int(record.get("time", 0)), true, now_unix)
	var msg := str(record.get("active_message", "") if active else record.get("message", "")).strip_edges()
	var lines := PackedStringArray()
	lines.append("%s (%s)" % [name, when] if when != "" else name)
	if dir != "":
		lines.append(dir)
	if msg != "":
		lines.append(msg)
	var warnings: Array = record.get("warnings", [])
	if not active and not warnings.is_empty():
		for w: Variant in warnings:
			lines.append("Warning: " + str(w))
	lines.append("Click to open in the Leveldot screen.")
	return "\n".join(lines)


## Headline for Godot's EditorToaster toast.
static func toast_headline(record: Dictionary) -> String:
	var name := str(record.get("level_name", "Level"))
	var state := str(record.get("state", STATE_OK if record.get("ok", true) == true else STATE_FAILED))
	var objects := int(record.get("objects", 0))
	var dur := duration_text(int(record.get("duration_ms", 0)))
	match state:
		STATE_OK:
			return "Leveldot: %s refreshed (%d object%s%s)" % [name, objects, "" if objects == 1 else "s", ", " + dur if dur != "" else ""]
		STATE_WARNINGS:
			return "Leveldot: %s refreshed with warnings (%d object%s)" % [name, objects, "" if objects == 1 else "s"]
		STATE_FAILED:
			return "Leveldot: could not refresh %s" % name
		STATE_SKIPPED:
			if str(record.get("skip_reason", "")) == SKIP_AUTO_OFF:
				return "Leveldot: %s not refreshed (auto refresh off)" % name
			return "Leveldot: %s is up to date" % name
	return "Leveldot: %s" % name


## Picks the most recently updated entry from RESULTS_KEY: {"dir": String, "record": Dictionary} or {}.
static func latest_entry(results: Dictionary) -> Dictionary:
	var best_dir := ""
	var best_rec := {}
	var best_time := -1
	for dir: String in results:
		var rec: Variant = results[dir]
		if not rec is Dictionary:
			continue
		var t := maxi(int(rec.get("time", 0)), int(rec.get("active_time", 0)))
		if t > best_time:
			best_time = t
			best_dir = dir
			best_rec = rec
	return {} if best_dir == "" else {"dir": best_dir, "record": best_rec}


## Writes the return-channel JSON file under the game's .godot/leveldot_bridge/ folder.
## Returns OK or an Error code.
static func write_status_file(results: Dictionary, file_path := STATUS_FILE, now_unix := -1) -> int:
	var exports := {}
	for dir: String in results:
		var rec: Variant = results[dir]
		if not rec is Dictionary:
			continue
		var active := str(rec.get("active_state", "")) in ACTIVE_STATES
		exports[dir] = {
			"level_name": str(rec.get("level_name", level_name(dir))),
			"manifest_sha": str(rec.get("active_sha", "")) if active and str(rec.get("active_sha", "")) != "" else str(rec.get("manifest_sha", "")),
			"state": effective_state(rec),
			"time": int(rec.get("active_time", rec.get("time", 0))) if active else int(rec.get("time", 0)),
			"duration_ms": 0 if active else int(rec.get("duration_ms", 0)),
			"objects": int(rec.get("objects", 0)),
			"warnings": [] if active else rec.get("warnings", []),
			"message": str(rec.get("active_message", "")) if active else str(rec.get("message", "")),
			"skip_reason": "" if active else str(rec.get("skip_reason", "")),
		}
	var payload := {
		"schema_version": STATUS_SCHEMA_VERSION,
		"updated_at": int(Time.get_unix_time_from_system()) if now_unix < 0 else now_unix,
		"exports": exports,
	}
	var abs_path := ProjectSettings.globalize_path(file_path) if file_path.begins_with("res://") or file_path.begins_with("user://") else file_path
	var mk := DirAccess.make_dir_recursive_absolute(abs_path.get_base_dir())
	if mk != OK and mk != ERR_ALREADY_EXISTS:
		return mk
	var body := JSON.stringify(payload, "  ", true) + "\n"
	var tmp := abs_path + ".tmp"
	var file := FileAccess.open(tmp, FileAccess.WRITE)
	if file == null:
		return FileAccess.get_open_error()
	file.store_string(body)
	var err := file.get_error()
	file.close()
	if err != OK:
		DirAccess.remove_absolute(tmp)
		return err
	var moved := DirAccess.rename_absolute(tmp, abs_path)
	if moved == OK:
		return OK
	# Windows fallback if target is momentarily held by a reader
	DirAccess.remove_absolute(tmp)
	var direct := FileAccess.open(abs_path, FileAccess.WRITE)
	if direct == null:
		return moved
	direct.store_string(body)
	err = direct.get_error()
	direct.close()
	return err


## Reads the return-channel JSON file; returns {} if missing or unreadable.
static func read_status_file(file_path := STATUS_FILE) -> Dictionary:
	if not FileAccess.file_exists(file_path):
		return {}
	var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(file_path))
	return parsed if parsed is Dictionary else {}
