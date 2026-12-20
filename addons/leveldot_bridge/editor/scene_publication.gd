@tool
extends RefCounted
## A per-level journal, used under the refresh lock. A complete swap is kept.
## An interrupted swap is restored from the verified previous files.

const Bundle := preload("export_bundle_transaction.gd")
const JOURNAL_DIR := ".leveldot-scene-publication"
const JOURNAL_FILE := "journal.json"
const WORLD := "generated_world.tscn"
const COLLISION := "generated_collision.scn"
const NAVIGATION := "generated_navigation.tres"
const FILES := [COLLISION, NAVIGATION, WORLD]


static func pending(dir: String) -> bool:
	var path := dir.path_join(JOURNAL_DIR)
	return FileAccess.file_exists(path) or DirAccess.dir_exists_absolute(path)


static func publish(dir: String, stage: String, names: Array[String], warnings := PackedStringArray()) -> String:
	var journal := dir.path_join(JOURNAL_DIR)
	var entries := []
	for name in names:
		var path := dir.path_join(name)
		if not _safe_path(dir, name) or DirAccess.dir_exists_absolute(path):
			return "X403 Cannot replace %s; move the existing folder or link out of the export." % path
		var before: Variant = _hash(path)
		var after := Bundle._checked_hash(stage.path_join(name))
		if before == "" or after == "":
			return "X401 Cannot verify the files for %s." % path
		entries.append({"name": name, "before": before, "after": after})
	if pending(dir) or not _write_journal(stage, entries) or not Bundle.rename_with_retry(stage, journal):
		return "X401 Cannot prepare generated scene publication in %s." % dir
	for entry: Dictionary in entries:
		var name: String = entry.name
		var path := dir.path_join(name)
		if _hash(path) != entry.before or (entry.before != null and not Bundle.rename_with_retry(path, _backup(journal, name))) \
				or not Bundle.rename_with_retry(journal.path_join(name), path) or _hash(path) != entry.after:
			var rollback := _rollback(dir, entries)
			var error := "X401 Cannot publish %s." % path
			return error if rollback == "" else error + " Rollback failed: " + rollback
	var cleanup := _finish(journal, entries)
	if cleanup != "":
		warnings.append("Generated files were published, but publication cleanup failed: " + cleanup)
	return ""


## Removes a stale journal directory when the caller has verified that the
## current files in `dir` are already valid bridge-owned outputs.
static func drop_journal(dir: String) -> String:
	var journal := dir.path_join(JOURNAL_DIR)
	if not _safe_path(dir, JOURNAL_DIR) or not DirAccess.dir_exists_absolute(journal):
		return "Cannot remove %s." % journal
	for file in DirAccess.get_files_at(journal):
		if not _safe_path(journal, file) or not _remove(journal.path_join(file)):
			return "Cannot remove %s." % journal.path_join(file)
	return "" if DirAccess.remove_absolute(ProjectSettings.globalize_path(journal)) == OK else "Cannot remove %s." % journal


static func recover(dir: String) -> String:
	var journal := dir.path_join(JOURNAL_DIR)
	if not _safe_path(dir, JOURNAL_DIR) or not DirAccess.dir_exists_absolute(journal):
		return "Cannot verify the generated scene publication at %s." % journal
	# A crash between unlinking the finished journal and removing its empty directory.
	if not FileAccess.file_exists(journal.path_join(JOURNAL_FILE)) and DirAccess.remove_absolute(journal) == OK:
		return ""
	var data: Variant = JSON.parse_string(FileAccess.get_file_as_string(journal.path_join(JOURNAL_FILE)))
	if not data is Dictionary or data.get("version") != 1 or not _valid(dir, data.get("files")):
		return "Cannot verify the generated scene publication journal in %s." % journal
	var entries: Array = data.files
	if entries.all(func(entry: Dictionary) -> bool: return _hash(dir.path_join(entry.name)) == entry.after):
		return _finish(journal, entries)
	return _rollback(dir, entries)


static func _rollback(dir: String, entries: Array) -> String:
	var journal := dir.path_join(JOURNAL_DIR)
	# Verify every source first. Refuse to replace or remove another writer's file.
	for entry: Dictionary in entries:
		var name: String = entry.name
		var path := dir.path_join(name)
		var backup := _backup(journal, name)
		var current: Variant = _hash(path)
		var old: Variant = _hash(backup)
		if not _safe_path(dir, name) or not _safe_path(journal, backup.get_file()) \
				or DirAccess.dir_exists_absolute(path) or DirAccess.dir_exists_absolute(backup) \
				or not current in [null, entry.before, entry.after] \
				or (old != null and old != entry.before) or (old == null and entry.before != null and current != entry.before):
			return "Cannot verify the previous or current file %s. The journal was kept." % path
	for i in range(entries.size() - 1, -1, -1):
		var entry: Dictionary = entries[i]
		var name: String = entry.name
		var path := dir.path_join(name)
		var backup := _backup(journal, name)
		if FileAccess.file_exists(backup):
			if not Bundle.rename_with_retry(backup, path):
				return "Cannot restore %s. The journal was kept." % path
		elif entry.before == null and not _remove(path):
			return "Cannot remove the incomplete %s. The journal was kept." % path
		if _hash(path) != entry.before:
			return "Cannot verify the restoration of %s. The journal was kept." % path
	return _finish(journal, entries)


static func _valid(dir: String, entries: Variant) -> bool:
	if not entries is Array or entries.size() < 2 or entries.size() > FILES.size():
		return false
	var names: Array[String] = []
	var journal := dir.path_join(JOURNAL_DIR)
	if not _safe_path(journal, JOURNAL_FILE):
		return false
	for entry: Variant in entries:
		if not entry is Dictionary or not entry.has("before") or not _digest(entry.get("after")):
			return false
		var name: Variant = entry.get("name")
		if not name is String or not name in FILES or not _safe_path(dir, name) \
				or not _safe_path(journal, name) or not _safe_path(journal, _backup(journal, name).get_file()) \
				or (entry.before != null and not _digest(entry.before)):
			return false
		names.append(name)
	return names == [COLLISION, WORLD] or names == FILES


static func _write_journal(stage: String, entries: Array) -> bool:
	var path := stage.path_join(JOURNAL_FILE)
	var file := FileAccess.open(path, FileAccess.WRITE)
	if file == null:
		return false
	var content := JSON.stringify({"version": 1, "files": entries})
	file.store_string(content)
	file.flush()
	var error := file.get_error()
	file.close()
	return error == OK and FileAccess.get_file_as_string(path) == content


static func _finish(journal: String, entries: Array) -> String:
	for entry: Dictionary in entries:
		var name: String = entry.name
		if not _remove(journal.path_join(name)) or not _remove(_backup(journal, name)):
			return "Cannot remove generated publication files in %s." % journal
	if not _remove(journal.path_join(JOURNAL_FILE)) or DirAccess.remove_absolute(journal) != OK:
		return "Cannot remove the generated publication journal in %s." % journal
	return ""


static func _backup(journal: String, name: String) -> String:
	return journal.path_join(name + ".previous")


static func _safe_path(dir: String, name: String) -> bool:
	var access := DirAccess.open(dir)
	return access != null and not access.is_link(name)


static func _hash(path: String) -> Variant:
	return Bundle._checked_hash(path) if FileAccess.file_exists(path) else null


static func _digest(value: Variant) -> bool:
	return value is String and value.length() == 64 and value.is_valid_hex_number()


static func _remove(path: String) -> bool:
	return not DirAccess.dir_exists_absolute(path) and (not FileAccess.file_exists(path) or DirAccess.remove_absolute(path) == OK)
