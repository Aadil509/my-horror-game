@tool
extends RefCounted
## Shared by the exporter and Bridge. The hidden directory is published whole before
## any destination changes. Its journal survives both a swap and an interrupted recovery.

const ARTIFACTS := ["world.glb", "level.json", "export_manifest.json"]
const DIRECTORY := ".leveldot-export"
const JOURNAL := "journal.json"
const LOCK := ".leveldot-export-lock"
const BUSY := "An export is in progress. Wait a moment and try again."


static func pending(dir: String) -> bool:
	return DirAccess.dir_exists_absolute(ProjectSettings.globalize_path(dir).path_join(DIRECTORY))


static func in_progress(dir: String) -> bool:
	return pending(dir) or locked(dir)


static func locked(dir: String, lock_name := LOCK) -> bool:
	return DirAccess.dir_exists_absolute(ProjectSettings.globalize_path(dir).path_join(lock_name))


## Locks currently held by this process: "<lock folder>/<owner>" -> the marker's open handle.
static var _held := {}

## A marker younger than this (seconds) is never judged dead: its owner closes it for the instant
## between publishing the lock and opening it again, and a contender must not take it then.
## A crashed owner's lock is free again after this long.
static var stale_grace := 2.0


## Publish a populated lock directory by rename. On Windows this fails if another
## process won the rename. The owner keeps its marker file open while it holds the lock and an
## open file cannot be deleted on Windows: a marker that can be deleted belongs to a dead owner
## (a crash), whatever process id a stranger has by now. No process id is asked, no process is
## started (the old check, OS.is_process_running, does not know foreign processes on Windows, and
## a process id can be reused after a crash). Elsewhere the process id decides, as before.
static func acquire(dir: String, lock_name := LOCK) -> String:
	var lock := dir.path_join(lock_name)
	var parent := DirAccess.open(dir)
	if parent == null or parent.is_link(lock_name) or FileAccess.file_exists(lock):
		return ""
	var owner := "%d-%s" % [OS.get_process_id(), Crypto.new().generate_random_bytes(8).hex_encode()]
	var candidate := lock + "-" + owner
	if DirAccess.make_dir_absolute(candidate) != OK:
		return ""
	var marker := FileAccess.open(candidate.path_join(owner), FileAccess.WRITE)
	if marker == null:
		DirAccess.remove_absolute(candidate)
		return ""
	marker.close()
	for attempt in range(2):
		if DirAccess.rename_absolute(candidate, lock) == OK:
			var held := FileAccess.open(lock.path_join(owner), FileAccess.READ)
			if held == null:
				# a stranger judged the marker stale in the instant before it was opened: not ours
				DirAccess.remove_absolute(lock.path_join(owner))
				DirAccess.remove_absolute(lock)
				return ""
			_held[lock + "/" + owner] = held
			return owner
		# DirAccess.open, not get_files_at: the owner may release the lock between the failed rename
		# and this look, and get_files_at prints an engine ERROR for the folder that has just gone.
		var held_dir := DirAccess.open(lock)
		if held_dir == null:
			continue  # released in between: try the rename again
		var current := held_dir.get_files()
		if current.size() == 1:
			var pid := current[0].get_slice("-", 0)
			var tag := current[0].get_slice("-", 1)
			if not pid.is_valid_int() or int(pid) <= 0 or tag.length() != 16 or not tag.is_valid_hex_number():
				break
			if OS.get_name() == "Windows":
				var age := Time.get_unix_time_from_system() - FileAccess.get_modified_time(lock.path_join(current[0]))
				if age >= -stale_grace and age < stale_grace:
					break  # just published: its owner is about to open it (a time far ahead is a clock that moved: not fresh)
				if DirAccess.remove_absolute(lock.path_join(current[0])) != OK:
					break  # still open: its owner is alive
			elif OS.is_process_running(int(pid)):
				break
			else:
				DirAccess.remove_absolute(lock.path_join(current[0]))
		# Removing a directory with the next owner's marker will fail.
		DirAccess.remove_absolute(lock)
	DirAccess.remove_absolute(candidate.path_join(owner))
	DirAccess.remove_absolute(candidate)
	return ""


static func release(dir: String, owner: String, lock_name := LOCK) -> void:
	var lock := dir.path_join(lock_name)
	var held: Variant = _held.get(lock + "/" + owner)
	if held is FileAccess:
		held.close()
	_held.erase(lock + "/" + owner)
	if DirAccess.remove_absolute(lock.path_join(owner)) == OK:
		DirAccess.remove_absolute(lock)


## Removes a work folder (a refresh's stage folder, an export's temp folder) only when it holds
## nothing but files named in `names`: no folder, no link, no other file. False, and nothing removed,
## otherwise (or when it cannot be removed).
static func remove_work_folder(folder: String, names: Array) -> bool:
	var parent := DirAccess.open(folder.get_base_dir())
	var access := DirAccess.open(folder)
	if parent == null or access == null or parent.is_link(folder.get_file()) or not DirAccess.get_directories_at(folder).is_empty():
		return false
	for file in DirAccess.get_files_at(folder):
		if not file in names or access.is_link(file):
			return false
	for file in DirAccess.get_files_at(folder):
		if DirAccess.remove_absolute(folder.path_join(file)) != OK:
			return false
	return DirAccess.remove_absolute(folder) == OK


static func staged_name(path: String) -> String:
	return path if path in ARTIFACTS else "asset-" + path.sha256_text()


static func _backup(path: String) -> String:
	return "backup-" + path.sha256_text()


## The caller holds the lock. A missing old file is null. An existing file whose
## bytes are locked has an empty hash and can still be preserved by the backup move.
## `expected`: {path: the hash the export saw for that file when it decided to replace it, or null
## for "absent"}; a file that is different now (changed by someone else since) stops the export.
static func prepare(dir: String, staging: String, paths: Array, expected := {}) -> Dictionary:
	var transaction := dir.path_join(DIRECTORY)
	if FileAccess.file_exists(transaction) or DirAccess.dir_exists_absolute(transaction):
		return {"error": "The export could not start: an item named .leveldot-export is already in the export folder (an interrupted export may have left it). Close programs using the folder and export again; if it keeps happening, move that item somewhere else.", "unsafe": true}
	var entries := []
	for path: String in paths:
		var target := dir.path_join(path)
		if not _safe_target(dir, path) or DirAccess.dir_exists_absolute(target):
			return {"error": "The export was stopped: %s cannot be written there. It may be a folder, a link or a name Leveldot does not write. Move it out of the export folder, or export to a different folder." % path, "unsafe": true}
		var after := FileAccess.get_sha256(staging.path_join(staged_name(path)))
		if not _digest(after):
			return {"error": "The export could not read its own work file %s. Check free disk space and export again." % path}
		var before: Variant = FileAccess.get_sha256(target) if FileAccess.file_exists(target) else null
		if expected.has(path) and expected[path] != before:
			return {"error": "The export was stopped: %s changed after the export looked at it. Nothing was replaced; export again." % path, "unsafe": true}
		entries.append({"path": path, "before": before, "after": after})
	if not _valid(dir, entries) or not _manifest_matches(FileAccess.get_file_as_string(staging.path_join(ARTIFACTS[2])), entries):
		return {"error": "The export files were not written correctly. Export again; if it keeps happening, check free disk space."}
	var journal := FileAccess.open(staging.path_join(JOURNAL), FileAccess.WRITE)
	if journal == null:
		return {"error": "The export could not update the export folder. Close any program using the export folder and export again."}
	var text := JSON.stringify({"version": 1, "files": entries}) + "\n"
	journal.store_string(text)
	journal.flush()
	var error := journal.get_error()
	journal.close()
	if error != OK or FileAccess.get_file_as_string(staging.path_join(JOURNAL)) != text:
		return {"error": "The export could not update the export folder. Close any program using the export folder and export again."}
	if not rename_with_retry(staging, transaction):
		return {"error": "The export could not update the export folder. Close any program using the export folder and export again."}
	return {"error": "", "files": entries}


static func swap(dir: String, entry: Dictionary) -> String:
	var transaction := dir.path_join(DIRECTORY)
	var path: String = entry.path
	var target := dir.path_join(path)
	if entry.before is String and entry.before != "" and entry.before == entry.after:
		return ""  # byte for byte what is there: it stays, with its time, so nothing re-imports (finish() drops the staged copy)
	if DirAccess.make_dir_recursive_absolute(target.get_base_dir()) != OK:
		return "cannot create the folder for %s" % path
	# the hash that allowed the replacement is looked at again right before it happens
	if entry.before == null and FileAccess.file_exists(target):
		return "%s appeared after the export looked at it" % path
	if entry.before is String and entry.before != "" and FileAccess.file_exists(target) and FileAccess.get_sha256(target) != entry.before:
		return "%s changed after the export looked at it" % path
	if entry.before != null and DirAccess.rename_absolute(target, transaction.path_join(_backup(path))) != OK:
		return "cannot back up %s" % path
	if DirAccess.rename_absolute(transaction.path_join(staged_name(path)), target) != OK:
		return "cannot move %s into place" % path
	return ""


## "" when every entry's target is still what the export saw (`before`: absent, or this hash); else a
## message naming the first that is not. Called after prepare(), before the first swap(): nothing is
## moved when something changed in between.
static func verify_before(dir: String, entries: Array) -> String:
	for entry: Dictionary in entries:
		var target := dir.path_join(entry.path)
		if entry.before == null:
			if FileAccess.file_exists(target):
				return "%s appeared after the export looked at it" % entry.path
		elif entry.before is String and entry.before != "" and entry.before != entry.after:
			if not FileAccess.file_exists(target) or FileAccess.get_sha256(target) != entry.before:
				return "%s changed after the export looked at it" % entry.path
	return ""


## Keep the journal until every staged file and backup has been removed.
static func finish(dir: String, entries: Array) -> String:
	var transaction := dir.path_join(DIRECTORY)
	for entry: Dictionary in entries:
		for name: String in [staged_name(entry.path), _backup(entry.path)]:
			if not _remove_file(transaction.path_join(name)):
				return "Cannot remove export transaction file %s." % name
	if not _remove_file(transaction.path_join(JOURNAL)) or DirAccess.remove_absolute(transaction) != OK:
		return "Cannot remove the export journal in %s." % dir
	return ""


static func rollback(dir: String, entries: Array) -> String:
	var transaction := dir.path_join(DIRECTORY)
	# Check all sources before changing any file. A failed or interrupted rollback
	# can start again: an old file already restored is at its destination.
	for entry: Dictionary in entries:
		var target := dir.path_join(entry.path)
		var backup := transaction.path_join(_backup(entry.path))
		if DirAccess.dir_exists_absolute(target):
			return "Cannot restore %s over a folder." % entry.path
		# Only an entry that was swapped is verified: its backup exists. One that was never reached (an
		# earlier abort) is untouched and stays as it is, whatever it holds now.
		if FileAccess.file_exists(backup):
			if entry.before != null and entry.before != "" and FileAccess.get_sha256(backup) != entry.before:
				return "Cannot verify the previous export file %s." % entry.path
		elif entry.before != null and not FileAccess.file_exists(target):
			return "Cannot verify the previous export file %s." % entry.path
	var notes := PackedStringArray()
	for i in range(entries.size() - 1, -1, -1):
		var entry: Dictionary = entries[i]
		var target := dir.path_join(entry.path)
		var backup := transaction.path_join(_backup(entry.path))
		if FileAccess.file_exists(backup):
			if FileAccess.file_exists(target):
				# checked now, at the moment of the replacement: only the file this transaction wrote
				# (or the one it backed up, when the restore already ran) may be replaced
				var now := FileAccess.get_sha256(target)
				if now != entry.after and not (entry.before is String and entry.before != "" and now == entry.before):
					var beside := target + ".leveldot-previous"
					var n := 2
					while FileAccess.file_exists(beside):
						beside = "%s.leveldot-previous-%d" % [target, n]
						n += 1
					if DirAccess.rename_absolute(backup, beside) != OK:
						return "Cannot keep the previous export file %s beside %s, which changed after the export wrote it." % [entry.path, entry.path]
					notes.append("%s changed after the export wrote it, so it was left as it is; the previous export's copy is beside it as %s." % [entry.path, beside.get_file()])
					continue
			if not _remove_file(target) or DirAccess.rename_absolute(backup, target) != OK:
				return "Cannot restore the previous export file %s." % entry.path
		elif entry.before == null and FileAccess.file_exists(target) and FileAccess.get_sha256(target) == entry.after:
			if not _remove_file(target):  # a file this transaction created; one that is not that file was never ours
				return "Cannot remove the incomplete export file %s." % entry.path
	var error := finish(dir, entries)
	return error if error != "" else " ".join(notes)


static func recover(dir: String) -> Dictionary:
	dir = ProjectSettings.globalize_path(dir)
	if not in_progress(dir):
		return {"error": "", "recovered": false}
	var owner := acquire(dir)
	if owner == "":
		return {"error": BUSY, "recovered": false, "retryable": true}
	var result := recover_locked(dir)
	release(dir, owner)
	return result


static func recover_locked(dir: String) -> Dictionary:
	var transaction := dir.path_join(DIRECTORY)
	if not DirAccess.dir_exists_absolute(transaction):
		return {"error": "", "recovered": false}
	var parent := DirAccess.open(dir)
	if parent == null or parent.is_link(DIRECTORY):
		return {"error": "An interrupted export in %s could not be checked. Close any program using the export folder and export again." % dir, "recovered": false}
	var journal := transaction.path_join(JOURNAL)
	if not FileAccess.file_exists(journal) and DirAccess.remove_absolute(transaction) == OK:
		return {"error": "", "recovered": false} # interrupted at the last step of cleanup
	var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(journal))
	if not parsed is Dictionary or parsed.get("version") != 1 or not _valid(dir, parsed.get("files")):
		return {"error": "An interrupted export in %s could not be checked. Close any program using the export folder and export again." % dir, "recovered": false}
	var entries: Array = parsed.files
	var complete := true
	# A missing file proves the swap is incomplete. An unreadable file proves
	# nothing. Check all files before either discarding backups or rolling back.
	for entry: Dictionary in entries:
		var path := dir.path_join(entry.path)
		if not FileAccess.file_exists(path):
			complete = false
			continue
		var hash := _checked_hash(path)
		if hash.is_empty():
			return _unreadable(entry.path)
		if hash != entry.after:
			complete = false
	if complete:
		var text := FileAccess.get_file_as_string(dir.path_join(ARTIFACTS[2]))
		if text.sha256_text() != entries.back().after:
			return _unreadable(ARTIFACTS[2])
		complete = _manifest_matches(text, entries)
	var error := finish(dir, entries) if complete else rollback(dir, entries)
	return {"error": error, "recovered": error == "", "rolled_back": not complete and error == ""}


static func _unreadable(path: String) -> Dictionary:
	return {"error": "Cannot read %s while checking an interrupted export. Close what holds it open and try again." % path,
		"recovered": false, "retryable": true}


## FileAccess.get_sha256() can hash a prefix if a read fails after opening.
static func _checked_hash(path: String) -> String:
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		return ""
	var length := file.get_length()
	var hash := HashingContext.new()
	hash.start(HashingContext.HASH_SHA256)
	var remaining := length
	while remaining > 0:
		var size := mini(remaining, 64 * 1024)
		var buffer := file.get_buffer(size)
		if buffer.size() != size or file.get_error() != OK:
			return ""
		hash.update(buffer)
		remaining -= size
	if file.get_error() != OK or file.get_length() != length:
		return ""
	return hash.finish().hex_encode()


static func _manifest_matches(text: String, entries: Array) -> bool:
	var manifest: Variant = JSON.parse_string(text)
	if not manifest is Dictionary or not manifest.get("artifact_hashes") is Dictionary:
		return false
	for i in range(2):
		if manifest.artifact_hashes.get(ARTIFACTS[i]) != "sha256:" + entries[entries.size() - 3 + i].after:
			return false
	return true


static func _valid(dir: String, entries: Variant) -> bool:
	if not entries is Array or entries.size() < ARTIFACTS.size():
		return false
	var seen := {}
	for i in entries.size():
		var entry: Variant = entries[i]
		if not entry is Dictionary or not entry.has("before") or not _digest(entry.get("after")):
			return false
		if entry.before != null and entry.before != "" and not _digest(entry.before):
			return false
		var path: Variant = entry.get("path")
		if not path is String or not _safe_target(dir, path) or seen.has(path.to_lower()):
			return false
		var artifact: int = i - (entries.size() - ARTIFACTS.size())
		if (artifact >= 0 and path != ARTIFACTS[artifact]) or (artifact < 0 and path in ARTIFACTS):
			return false
		seen[path.to_lower()] = true
	return true


static func _safe_target(dir: String, path: String) -> bool:
	if path.contains("\\") or path.contains(":"):
		return false
	if not (path in ARTIFACTS or path.begins_with("models/") or path.begins_with("audio/") or (path.begins_with("leveldot_height_") and not path.contains("/")) or (path.begins_with("world_Leveldot_") and not path.contains("/"))):
		return false
	for part: String in path.split("/"):
		if part.is_empty() or part.ends_with(".") or part.ends_with(" "):
			return false
		var parent := DirAccess.open(dir)
		if parent != null and parent.is_link(part):
			return false
		dir = dir.path_join(part)
	return true


static func _digest(value: Variant) -> bool:
	return value is String and value.length() == 64 and value.is_valid_hex_number()


static func _remove_file(path: String) -> bool:
	return not DirAccess.dir_exists_absolute(path) and (not FileAccess.file_exists(path) or DirAccess.remove_absolute(path) == OK)


## On Windows a folder whose files were just written can be held for a moment (virus scanner,
## search indexer; a second or more under load) and renaming it then fails; short, growing waits
## for up to 5 s ride that out.
static func rename_with_retry(from: String, to: String) -> bool:
	var deadline := Time.get_ticks_msec() + 5000
	var wait := 10
	while true:
		if DirAccess.rename_absolute(from, to) == OK:
			return true
		if Time.get_ticks_msec() >= deadline:
			return false
		OS.delay_msec(wait)
		wait = mini(wait * 2, 250)
	return false
