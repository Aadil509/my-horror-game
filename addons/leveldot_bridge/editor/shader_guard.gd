@tool
extends RefCounted
## Which game files a level's shader binding may read (level.json `surface_shaders`): the shader, every
## `#include` it pulls in (recursively, re-resolved here: the editor's list is never trusted) and the
## textures of its uniforms. A path is `res://…` or, for an include, relative to the including file;
## it is normalised, stays inside the game and no folder or file on the way is a symbolic link or
## junction. Anything else is a reason (a refresh warning; the surface keeps its fallback material).
##
## `plain_path` is THE path rule: the editor's `ShaderUniforms.plain_path` is the same algorithm in the
## same order, the bundle validator calls this one, and the schema's patterns say the same
## (tests/fixtures/shader-path-cases.json and shader-uniform-cases.json hold all four to it).

const MAX_DEPTH := 8
const MAX_BYTES := 1024 * 1024
## The shader and its includes together.
const MAX_FILES := 256
const IMAGE_EXTENSIONS := ["png", "jpg", "jpeg", "webp"]
## \ : * ? " < > | as character codes
const FORBIDDEN_CODES := [92, 58, 42, 63, 34, 60, 62, 124]

static var _include := RegEx.create_from_string("(?m)^[ \\t]*#include\\s+\"([^\"\\n]*)\"[ \\t]*$")


## A text that starts with the case-sensitive `res://`, has something after it, no control character and
## none of \ : * ? " < > | , and whose "/"-separated parts are all non-empty and neither "." nor ".."
## (so it is already normalised and inside the game).
static func plain_path(path: Variant) -> bool:
	if not path is String or not (path as String).begins_with("res://"):
		return false
	var rest: String = (path as String).substr(6)
	if rest == "":
		return false
	for i in rest.length():
		var code := rest.unicode_at(i)
		if code < 32 or code in FORBIDDEN_CODES:
			return false
	for part in rest.split("/"):
		if part == "" or part == "." or part == "..":
			return false
	return true


## True when the last part of `path` has a non-empty name and one of `extensions` (compared in lower case).
static func has_extension(path: String, extensions: Array) -> bool:
	var file := path.get_file()
	var dot := file.rfind(".")
	return dot >= 1 and file.substr(dot + 1).to_lower() in extensions


static func is_shader_path(path: Variant) -> bool:
	return plain_path(path) and has_extension(path, ["gdshader"])


static func is_image_path(path: Variant) -> bool:
	return plain_path(path) and has_extension(path, IMAGE_EXTENSIONS)


## The res:// path an include (or a path) names, normalised; "" when it is not a res:// or relative path
## or leads outside the game.
static func resolve(wanted: String, base_res: String) -> String:
	var res := wanted
	if not wanted.begins_with("res://"):
		if base_res == "" or wanted == "" or wanted.begins_with("/"):
			return ""
		res = base_res.get_base_dir().path_join(wanted)
	var parts := PackedStringArray()
	for part in res.trim_prefix("res://").split("/"):
		if part == "..":
			if parts.is_empty():
				return ""
			parts.remove_at(parts.size() - 1)
		elif part != "." and part != "":
			parts.append(part)
	var clean := "res://" + "/".join(parts)
	return clean if not parts.is_empty() and plain_path(clean) else ""


## True when a folder or file of `res` is a symbolic link or junction.
static func has_link(res: String) -> bool:
	var current := ProjectSettings.globalize_path("res://").replace(String.chr(92), "/").simplify_path().trim_suffix("/")
	for part in res.trim_prefix("res://").split("/"):
		if part == "":
			continue
		var dir := DirAccess.open(current)
		if dir == null:
			return false
		if dir.is_link(part):
			return true
		current = current.path_join(part)
	return false


## "" when the file `res` may be read (it is a plain game path, no link on the way), else why not.
static func file_problem(res: String) -> String:
	if not plain_path(res):
		return "%s is not a plain res:// path of this game" % res
	if has_link(res):
		return "%s goes through a symbolic link or junction" % res
	return ""


## "" when the shader and everything it includes may be loaded, else why not.
static func shader_problem(path: String) -> String:
	var problem := file_problem(path)
	if problem != "":
		return problem
	return _problem(path, 0, [path], {"done": {}, "bytes": 0})


static func _problem(res: String, depth: int, stack: Array, state: Dictionary) -> String:
	if depth > MAX_DEPTH:
		return "the includes of %s nest too deep" % res
	if not FileAccess.file_exists(res):
		return "%s is not in this project" % res
	var file := FileAccess.open(res, FileAccess.READ)
	if file == null:
		return "%s cannot be read" % res
	state.bytes += file.get_length()
	state.done[res] = true
	if state.bytes > MAX_BYTES or state.done.size() > MAX_FILES:
		return "the shader and its includes are too large (more than %d bytes or %d files)" % [MAX_BYTES, MAX_FILES]
	for found: RegExMatch in _include.search_all(_strip_comments(file.get_as_text())):
		var wanted := found.get_string(1).strip_edges()
		var inner := resolve(wanted, res)
		if inner == "":
			return "the include %s of %s leaves the game or is not a res:// or relative path" % [wanted, res]
		if inner in stack:
			return "%s includes itself" % inner
		if state.done.has(inner):
			continue
		var problem := file_problem(inner)
		if problem == "":
			problem = _problem(inner, depth + 1, stack + [inner], state)
		if problem != "":
			return problem
	return ""


## The text without its comments (a `//` or `/*` inside a string is not one); CRLF and CR read as LF.
static func _strip_comments(raw: String) -> String:
	var source := raw.replace(String.chr(13) + String.chr(10), String.chr(10)).replace(String.chr(13), String.chr(10))
	var out := PackedStringArray()
	var i := 0
	var n := source.length()
	var start := 0
	var in_string := false
	while i < n:
		var c := source[i]
		var next := source[i + 1] if i + 1 < n else ""
		if in_string:
			if c == "\\":
				i += 1
			elif c == "\"" or c == "\n":
				in_string = false
			i += 1
		elif c == "\"":
			in_string = true
			i += 1
		elif c == "/" and next == "/":
			out.append(source.substr(start, i - start))
			while i < n and source[i] != "\n":
				i += 1
			start = i
		elif c == "/" and next == "*":
			out.append(source.substr(start, i - start))
			out.append(" ")
			i += 2
			while i < n and not (source[i] == "*" and i + 1 < n and source[i + 1] == "/"):
				i += 1
			i += 2
			start = mini(i, n)
		else:
			i += 1
	out.append(source.substr(start))
	return "".join(out)
