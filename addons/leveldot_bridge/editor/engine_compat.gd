@tool
extends RefCounted
## What the bridge needs from the engine that is not in every supported Godot (4.4 and every later
## 4.x): one place that looks for the feature instead of the version, so a script that
## calls an API Godot 4.4 lacks does not fail to parse (a parse error takes the whole plugin
## down). A missing feature degrades to the closest thing 4.4 has. Newer Godot only gets a direct
## call here; add a method to this file when a new API is wanted that 4.4 does not have.


## Gives the resource file `path` the UID `uid` (ResourceSaver.set_uid, Godot 4.5+). Without it the
## UID is written where Godot reads it from: a text resource's (.tres / .tscn) first line, a binary
## one's (.res / .scn) header; the binary result is read back with ResourceLoader.get_resource_uid.
## Returns an Error.
static func set_resource_uid(path: String, uid: int) -> int:
	if ClassDB.class_has_method(&"ResourceSaver", &"set_uid"):
		return ResourceSaver.call(&"set_uid", path, uid)
	if not path.get_extension().to_lower() in ["tres", "tscn"]:
		return _set_binary_uid(path, uid)
	var text := FileAccess.get_file_as_string(path)
	var line_end := text.find("\n")
	if line_end < 0 or not text.begins_with("["):
		return ERR_FILE_CORRUPT
	var header := text.substr(0, line_end)
	var wanted := 'uid="%s"' % ResourceUID.id_to_text(uid)
	var found := RegEx.create_from_string('uid="[^"]*"').search(header)
	if found != null:
		header = header.substr(0, found.get_start()) + wanted + header.substr(found.get_end())
	else:
		var close := header.rfind("]")
		if close < 0:
			return ERR_FILE_CORRUPT
		header = header.substr(0, close) + " " + wanted + header.substr(close)
	# written beside it and moved over it, so a failed write never leaves a cut-off resource
	var temp := path + ".uid-tmp"
	var file := FileAccess.open(temp, FileAccess.WRITE)
	if file == null:
		return FileAccess.get_open_error()
	file.store_string(header + text.substr(line_end))
	var written := file.get_error()
	file.close()
	if written != OK:
		DirAccess.remove_absolute(ProjectSettings.globalize_path(temp))
		return written
	return DirAccess.rename_absolute(ProjectSettings.globalize_path(temp), ProjectSettings.globalize_path(path))


## A binary resource's header: "RSRC", five 32-bit numbers (byte order flag, real size, engine and
## format versions), the class name (a 32-bit length with its end byte, then the characters), a
## 64-bit import offset, 32-bit format flags and the 64-bit UID. Only the common little-endian,
## uncompressed Godot 4 file whose flags say it has a UID slot (FORMAT_FLAG_UIDS) is patched, and
## only after the whole header was read and checked; anything else is ERR_UNAVAILABLE without a
## byte written, and so is a result that does not read back.
const _FLAG_UIDS := 2

static func _set_binary_uid(path: String, uid: int) -> int:
	var file := FileAccess.open(path, FileAccess.READ_WRITE)
	if file == null:
		return FileAccess.get_open_error()
	if file.get_length() < 64 or file.get_buffer(4).get_string_from_ascii() != "RSRC" or file.get_32() != 0:
		return ERR_UNAVAILABLE
	file.get_32()  # real size
	var major := file.get_32()
	file.get_32()  # minor
	var format := file.get_32()
	var class_length := file.get_32()
	if major != 4 or format < 3 or class_length < 1 or class_length > 256:
		return ERR_UNAVAILABLE
	file.seek(file.get_position() + class_length + 8)
	var flags := file.get_32()
	var slot := file.get_position()
	if flags & _FLAG_UIDS == 0 or slot + 8 > file.get_length() or file.get_error() != OK:
		return ERR_UNAVAILABLE
	file.store_64(uid)
	file.close()
	return OK if ResourceLoader.get_resource_uid(path) == uid else ERR_UNAVAILABLE


## The open scenes with changes that were not saved (EditorInterface.get_unsaved_scenes, Godot
## 4.5+). Godot 4.4 has no such call, so the scene tabs are read: a changed scene's tab title ends
## with "(*)". When the tabs cannot be matched with the open scenes every open scene counts as
## unsaved: the caller then leaves them alone, which costs a reload but never a change.
static func unsaved_scenes() -> PackedStringArray:
	if EditorInterface.has_method(&"get_unsaved_scenes"):
		return EditorInterface.call(&"get_unsaved_scenes")
	var open := EditorInterface.get_open_scenes()
	var base := EditorInterface.get_base_control()
	if base == null:
		return open  # no editor window to read (headless): every open scene counts as unsaved
	var bars := base.find_children("*", "EditorSceneTabs", true, false)
	if bars.size() == 1:
		var tabs := bars[0].find_children("*", "TabBar", true, false)
		if tabs.size() == 1:
			var titles := PackedStringArray()
			for i in (tabs[0] as TabBar).tab_count:
				titles.append((tabs[0] as TabBar).get_tab_title(i))
			return _unsaved_from_titles(open, titles)
	return open


## Godot 4.4 uses the basename for unambiguous tabs. Duplicates use disambiguated
## titles, so only an exact, unique clean title proves a scene can be reloaded.
static func _unsaved_from_titles(open: PackedStringArray, titles: PackedStringArray) -> PackedStringArray:
	var counts := {}
	for path: String in open:
		var title := path.get_file().get_basename()
		counts[title] = int(counts.get(title, 0)) + 1
	var out := PackedStringArray()
	for path: String in open:
		var title := path.get_file().get_basename()
		if title.is_empty() or title.ends_with("(*)") or counts[title] != 1 or titles.count(title) != 1 or title + "(*)" in titles:
			out.append(path)
	return out


## EditorFileSystem.is_importing(): Godot 4.4 lacks it (only is_scanning), so there the file system
## counts as not importing; a refresh that meets an unfinished import says so (X402) and tries again.
static func is_importing(fs: Object) -> bool:
	return fs != null and fs.has_method(&"is_importing") and bool(fs.call(&"is_importing"))


## A TriangleMesh of `faces` (three points per triangle) for picking in a gizmo. Godot 4.4 does not
## script TriangleMesh at all (create_from_faces came later), so there the same triangles go
## through a throwaway ArrayMesh and Mesh.generate_triangle_mesh().
static func triangle_mesh(faces: PackedVector3Array) -> TriangleMesh:
	if ClassDB.class_has_method(&"TriangleMesh", &"create_from_faces"):
		var pick := TriangleMesh.new()
		pick.call(&"create_from_faces", faces)
		return pick
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = faces if faces.size() >= 3 else PackedVector3Array([Vector3.ZERO, Vector3.ZERO, Vector3.ZERO])
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	return mesh.generate_triangle_mesh()
