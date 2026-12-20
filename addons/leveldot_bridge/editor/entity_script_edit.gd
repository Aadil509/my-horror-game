@tool
extends RefCounted
## Leveldot screen > Entities > a type's sheet > Add Property / Add to Performs / Add to Announces
## Adds one member to the script of an existing entity type, the way it would be typed
## by hand, so the type export reads it as a new property / input / output.
##
## plan() never writes. It places the lines only when it understands the script well enough:
## no multi-line strings, every top-level statement closed, and the script with the new lines
## compiles (in memory) and shows the new member exactly as asked; the script as it is must
## compile too. Otherwise `placed` is false, `unsafe` says why, and `lines` are the lines to
## paste by hand. Where they go:
##   a signal       under the script's last signal, else above its first variable / function
##   an @export var under its last @export var, else under its last signal, else above the first
##                  variable / function
##   a func         at the end of the script
## The writing itself is the Leveldot screen's (through Godot's Script editor when the script is open
## there, else with Godot's undo, leveldot_screen.gd add_member); write() is the file part of it.
## Compiling a script in memory loads it as the type export already does (static initialisers
## of the game's script run); no node is made and no instance runs.

const Entity := preload("../runtime/leveldot_entity.gd")
const Scaffold := preload("entity_scaffold.gd")

const KINDS := ["property", "input", "output"]
const BOM := [0xEF, 0xBB, 0xBF]
## Test hook: when set, called instead of ResourceSaver.save(script, path) -> Error, to
## make a save fail midway.
static var save_for_test := Callable()
## What each kind is called on the sheet.
const KIND_WORDS := {"property": "property", "input": "Performs", "output": "Announces"}


## request: {"kind": KINDS, "name", "type" (Scaffold.PROPERTY_TYPES, or PORT_TYPES with "" = no
## value), "default" (text, properties only), "description" (optional, becomes a ## line)}.
## Returns {"ok" (the request is valid), "errors": [String], "lines": PackedStringArray (what is
## added), "placed" (where is known and checked), "unsafe": "" or why it is not placed, "at" (the
## 0-based line the new lines start at in the new text), "text" (the new script, when placed),
## "after" (the 1-based line of the script they follow, 0 = at the top), "insert_at" and "block"
## (the 0-based line of the script as it is where `block`, the lines with the blank lines around
## them, goes in)}.
static func plan(source: String, request: Dictionary) -> Dictionary:
	var result := {"ok": false, "errors": [], "lines": PackedStringArray(), "placed": false, "unsafe": "", "at": -1, "text": "", "after": 0,
		"insert_at": -1, "block": PackedStringArray()}
	var kind := str(request.get("kind", ""))
	var name := str(request.get("name", "")).strip_edges()
	var type := str(request.get("type", ""))
	var errors: Array = result.errors
	if not kind in KINDS:
		errors.append("Unknown kind: %s." % kind)
		return result
	if name == "":
		errors.append("Give it a name.")
	else:
		var problem := Scaffold.name_problem(name)
		if problem != "":
			errors.append("\"%s\" %s" % [name, problem])
	var types: Array = Scaffold.PROPERTY_TYPES if kind == "property" else Scaffold.PORT_TYPES
	if not type in types:
		errors.append("The type %s is not supported here." % (type if type != "" else "(none)"))
	var literal := ""
	if kind == "property" and type in types:
		literal = Scaffold.default_literal(type, str(request.get("default", "")))
		if literal == "":
			errors.append("The default is not a %s: %s" % [type, Scaffold.default_hint(type)])
	var crlf := source.contains("\r\n")
	var text := source.replace("\r\n", "\n")
	var indent := _indent_unit(text)
	if errors.is_empty():
		result.lines = member_lines(kind, name, type, literal, str(request.get("description", "")), indent)
	if not errors.is_empty():
		return result
	result.ok = true
	# first what can be read from the text alone (nothing is compiled for a script it does not
	# understand), then the script as it is, compiled in memory: its members known
	var lines := text.split("\n")
	var parsed := statements(lines)
	if parsed.unsafe != "":
		result.unsafe = parsed.unsafe
		return result
	var original := compile(text)
	if original == null:
		result.unsafe = "the script does not compile when it is checked on its own (see the Output panel)"
		return result
	var taken := _members(original)
	if taken.has(name):
		errors.append("The script already has a %s named \"%s\"." % [taken[name], name])
		result.ok = false
		return result
	var where := _place(kind, parsed.items, lines)
	var added := PackedStringArray(where.before) + PackedStringArray(result.lines) + PackedStringArray(where.after)
	var new_lines := lines.duplicate()
	for i in added.size():
		new_lines.insert(int(where.at) + i, added[i])
	var new_text := "\n".join(new_lines)
	var check := verify(new_text, kind, name, type)
	if check != "":
		result.unsafe = check
		return result
	result.placed = true
	result.insert_at = int(where.at)
	result.block = added
	result.at = int(where.at) + (where.before as Array).size()
	result.after = result.at  # the 1-based number of the line above them is their 0-based index
	result.text = keeping_line_ends(source, int(where.at), added) if crlf else new_text
	return result


## plan() for a script read by read_exact() (or the Script editor's text with the file's `unsafe`):
## a file whose bytes Godot would change on saving is never placed, its lines are to paste.
static func plan_source(source: Dictionary, request: Dictionary) -> Dictionary:
	var result := plan(str(source.get("text", "")), request)
	var why := str(source.get("unsafe", ""))
	if why != "" and result.ok and result.placed:
		result.merge({"placed": false, "unsafe": why, "text": "", "at": -1, "after": 0, "insert_at": -1, "block": PackedStringArray()}, true)
	return result


## The script file's text exactly as its bytes hold it: {"ok", "text", "bom" (it starts with a
## UTF-8 byte order mark, not part of "text"), "bytes", "why"}. ok is false when the bytes are not
## UTF-8 that reads back unchanged (Godot's text of it differs from the file, so writing it would
## change bytes that are not ours).
static func read_exact(path: String) -> Dictionary:
	var out := {"ok": false, "text": "", "bom": false, "bytes": PackedByteArray(), "why": ""}
	if not FileAccess.file_exists(path):
		out.why = "it does not exist"
		return out
	var bytes := FileAccess.get_file_as_bytes(path)
	out.bytes = bytes
	var body := bytes
	if bytes.size() >= 3 and bytes[0] == BOM[0] and bytes[1] == BOM[1] and bytes[2] == BOM[2]:
		out.bom = true
		body = bytes.slice(3)
	var text := body.get_string_from_utf8()
	if text.to_utf8_buffer() != body:
		out.text = text
		out.why = "it is not plain UTF-8 text (saving it from Godot would change some of its bytes)"
		return out
	out.ok = true
	out.text = text
	return out


## `source` with `block` inserted before its line `at` (0-based): only the new lines get Windows
## line ends, every other line keeps its own (a file that mixes them stays as it was).
static func keeping_line_ends(source: String, at: int, block: PackedStringArray) -> String:
	var raw := source.split("\n")
	var added := PackedStringArray()
	for line in block:
		added.append(line + "\r")
	if at >= raw.size():
		# after a last line that has no line end: it gets one, the last new line none
		raw[raw.size() - 1] += "\r"
		added[added.size() - 1] = added[added.size() - 1].trim_suffix("\r")
	for i in added.size():
		raw.insert(at + i, added[i])
	return "\n".join(raw)


## The lines of one member, as entity_scaffold.gd writes them.
static func member_lines(kind: String, name: String, type: String, literal: String, description: String, indent := "\t") -> PackedStringArray:
	var out := PackedStringArray()
	var doc := description.strip_edges().replace("\r", " ").replace("\n", " ")
	if doc != "":
		out.append("## " + doc)
	match kind:
		"property":
			out.append("@export var %s: %s = %s" % [name, type, literal])
		"output":
			out.append("signal %s" % name if type == "" else "signal %s(value: %s)" % [name, type])
		"input":
			if type == "":
				out.append("func %s() -> void:" % name)
				out.append(indent + "pass  # what performing it does")
			else:
				out.append("func %s(_value: %s) -> void:" % [name, type])
				out.append(indent + "pass  # what performing it does (rename _value to value when you use it)")
	return out


## "" when `text` compiles and has the member `name` of `kind` (and `type`) as the type export
## reads it; otherwise why not.
static func verify(text: String, kind: String, name: String, type: String) -> String:
	var script := compile(text)
	if script == null:
		return "the script would not compile with the new lines"
	var described := Entity.describe_script(script, false)
	var key: String = {"property": "properties", "input": "inputs", "output": "outputs"}[kind]
	var found: Dictionary = described[key]
	if not found.has(name):
		return "the type export would not see the new %s %s" % [KIND_WORDS[kind], name]
	if kind == "property" and str(found[name].get("type", "")).to_lower() != _export_type(type):
		return "the type export would read %s as a %s" % [name, str(found[name].get("type", ""))]
	return ""


## `text` compiled as a script of its own, without its class_name (the real script holds that
## name); null when it does not compile.
static func compile(text: String) -> GDScript:
	var script := GDScript.new()
	script.source_code = RegEx.create_from_string("(?m)^class_name\\s+[A-Za-z_][A-Za-z0-9_]*[ \\t]*").sub(text, "", true)
	return script if script.reload() == OK else null


## The top-level statements of a script: {"unsafe": "" or why it is not understood, "items":
## [{"kind" ("signal", "export", "var", "const", "func", "header", "other"), "first", "last"
## (0-based lines; a statement runs over its continued and indented lines, its leading
## annotation lines included), "doc" (the first line of the comments right above it)}]}.
static func statements(lines: PackedStringArray) -> Dictionary:
	var out := {"unsafe": "", "items": []}
	for i in lines.size():
		if lines[i].contains("\"\"\"") or lines[i].contains("'''"):
			out.unsafe = "line %d starts a multi-line string" % (i + 1)
			return out
	var i := 0
	var pending := -1  # the first line of annotations waiting for their declaration
	while i < lines.size():
		var line := lines[i]
		if line.strip_edges() == "" or line.begins_with("#"):
			i += 1
			continue
		if line[0] == " " or line[0] == "\t":
			out.unsafe = "line %d is indented outside of any declaration" % (i + 1)
			return out
		var first := i if pending < 0 else pending
		# the statement's own lines: brackets left open, a line ending in \
		var depth := 0
		var last := i
		while true:
			var scanned := _scan(lines[last])
			if scanned.unsafe:
				out.unsafe = "line %d has a string that is not closed" % (last + 1)
				return out
			depth += int(scanned.depth)
			if depth < 0:
				out.unsafe = "line %d closes a bracket that was not opened" % (last + 1)
				return out
			if depth == 0 and not str(scanned.code).ends_with("\\"):
				break
			last += 1
			if last >= lines.size():
				out.unsafe = "the statement on line %d is not closed" % (i + 1)
				return out
		var head := _code_of(lines.slice(i, last + 1))
		if _only_annotations(head):
			if pending < 0:
				pending = i
			i = last + 1
			continue
		# its body: the indented lines below it (blank lines and comments inside count, those
		# after it do not; Godot's Toggle Comment puts # at the start of an indented line)
		var j := last + 1
		while j < lines.size():
			var below := lines[j]
			if below.strip_edges() == "" or below.begins_with("#"):
				j += 1
				continue
			if below[0] == " " or below[0] == "\t":
				last = j
				j += 1
				continue
			break
		var whole := _code_of(lines.slice(first, i)) + " " + head if first < i else head
		var doc := first
		while doc > 0 and lines[doc - 1].begins_with("#"):
			doc -= 1
		out.items.append({"kind": _kind(whole), "first": first, "last": last, "doc": doc})
		pending = -1
		i = last + 1
	if pending >= 0:
		out.unsafe = "the annotation on line %d has no declaration under it" % (pending + 1)
	return out


## Writes `text` over the script at `path` when the file still holds `expected` (so a change made
## meanwhile is never overwritten), through the Script resource Godot has loaded, so an open scene
## and the Script editor see the new text. A byte order mark the file has is kept. A file Godot
## would not read back unchanged (read_exact) is not written. The file's old bytes are copied to
## the project's data folder first (never beside the script: the game would get a stray file);
## when the save fails or the file does not read back as written, they are put back (the copy is
## kept only when even that fails). "" or why nothing was written.
static func write(path: String, expected: String, text: String) -> String:
	var disk := read_exact(path)
	if not disk.ok:
		return "%s: %s; nothing was written." % [path, disk.why]
	if disk.text != expected:
		return "%s was changed since; nothing was written." % path
	var script := ResourceLoader.load(path, "Script") as Script
	if script == null:
		return "%s cannot be loaded." % path
	var old: PackedByteArray = disk.bytes
	var wanted := (PackedByteArray(BOM) if disk.bom else PackedByteArray()) + text.to_utf8_buffer()
	var backup := _backup_path(path)
	if not _store(backup, old):
		return "%s was not changed: a copy of it could not be written first (%s)." % [path, ProjectSettings.globalize_path(backup)]
	var previous := script.source_code
	# the Script resource is saved with the mark at its start, so the file keeps it
	script.source_code = (String.chr(0xFEFF) if disk.bom else "") + text
	var error: Error = save_for_test.call(script, path) if save_for_test.is_valid() else ResourceSaver.save(script, path)
	script.source_code = text
	if error == OK and FileAccess.get_file_as_bytes(path) == wanted:
		DirAccess.remove_absolute(backup)
		script.reload(true)
		return ""
	script.source_code = previous
	var why := error_string(error) if error != OK else "the file did not read back as written"
	if _store(path, old):
		DirAccess.remove_absolute(backup)
		return "%s could not be saved (%s); it was left as it was." % [path, why]
	return "%s could not be saved (%s) and its old text could not be put back: a copy of it is %s." % [path, why, ProjectSettings.globalize_path(backup)]


## Where write() keeps a script's old bytes while it saves (the project's data folder, .godot).
static func _backup_path(path: String) -> String:
	var data := ".godot" if ProjectSettings.get_setting("application/config/use_hidden_project_data_directory", true) else "godot"
	var folder := "res://".path_join(data).path_join("leveldot_bridge/script_backup")
	DirAccess.make_dir_recursive_absolute(folder)
	return folder.path_join(path.md5_text() + "_" + path.get_file())


## Writes `bytes` to `path` and reads them back; true when the file holds exactly them.
static func _store(path: String, bytes: PackedByteArray) -> bool:
	var file := FileAccess.open(path, FileAccess.WRITE)
	if file == null:
		return false
	var stored := file.store_buffer(bytes)
	file.close()
	return stored and FileAccess.get_file_as_bytes(path) == bytes


static func _place(kind: String, items: Array, lines: PackedStringArray) -> Dictionary:
	var last := {}
	var first_body := -1
	for item: Dictionary in items:
		last[item.kind] = item
		if first_body < 0 and item.kind in ["export", "var", "func", "other"]:
			first_body = int(item.doc)
	var end := lines.size()
	while end > 0 and lines[end - 1].strip_edges() == "":
		end -= 1
	match kind:
		"output":
			if last.has("signal"):
				return {"at": int(last.signal.last) + 1, "before": [], "after": []}
		"property":
			if last.has("export"):
				return {"at": int(last.export.last) + 1, "before": [], "after": []}
			if last.has("signal"):
				return {"at": int(last.signal.last) + 1, "before": [""], "after": []}
		"input":
			return {"at": end, "before": ["", ""] if end > 0 else [], "after": []}
	if first_body >= 0:
		return {"at": first_body, "before": [], "after": [""]}
	return {"at": end, "before": [""] if end > 0 else [], "after": []}


## A line's code without its comment: {"code", "depth" (brackets opened minus closed), "unsafe"
## (a string left open)}.
static func _scan(line: String) -> Dictionary:
	var depth := 0
	var quote := ""
	var code := line
	var i := 0
	while i < line.length():
		var c := line[i]
		if quote != "":
			if c == "\\":
				i += 2
				continue
			if c == quote:
				quote = ""
		elif c == "\"" or c == "'":
			quote = c
		elif c == "#":
			code = line.substr(0, i)
			break
		elif c in ["(", "[", "{"]:
			depth += 1
		elif c in [")", "]", "}"]:
			depth -= 1
		i += 1
	return {"code": code.strip_edges(false, true), "depth": depth, "unsafe": quote != ""}


static func _code_of(lines: PackedStringArray) -> String:
	var parts := PackedStringArray()
	for line in lines:
		parts.append(str(_scan(line).code).strip_edges())
	return " ".join(parts)


static func _only_annotations(code: String) -> bool:
	return RegEx.create_from_string("^(@[A-Za-z_][A-Za-z0-9_]*(\\([^()]*\\))?\\s*)+$").search(code.strip_edges()) != null


static func _kind(code: String) -> String:
	var annotations := RegEx.create_from_string("^(@[A-Za-z_][A-Za-z0-9_]*(\\([^()]*\\))?\\s*)+").search(code)
	var rest := code.substr(annotations.get_end()) if annotations != null else code
	var exported := annotations != null and annotations.get_string().contains("@export")
	if rest.begins_with("signal "):
		return "signal"
	if rest.begins_with("var ") or rest.begins_with("static var "):
		return "export" if exported else "var"
	if rest.begins_with("const "):
		return "const"
	if rest.begins_with("func ") or rest.begins_with("static func "):
		return "func"
	if rest.begins_with("extends") or rest.begins_with("class_name") or rest == "":
		return "header"
	return "other"


## What the script already has: {name: "property" / "function" / "signal" / "constant"}, its
## bases included.
static func _members(script: Script) -> Dictionary:
	var out := {}
	for info in script.get_script_property_list():
		out[str(info.name)] = "variable"
	for info in script.get_script_method_list():
		out[str(info.name)] = "function"
	for info in script.get_script_signal_list():
		out[str(info.name)] = "signal"
	for key in script.get_script_constant_map():
		out[str(key)] = "constant"
	return out


## The tab or spaces the script indents with (a tab when it does not say).
static func _indent_unit(text: String) -> String:
	for line in text.split("\n"):
		if line.begins_with("\t"):
			return "\t"
		if line.begins_with(" ") and line.strip_edges() != "":
			var count := line.length() - line.lstrip(" ").length()
			return " ".repeat(count)
	return "\t"


## The type word the type export writes for a property of `type`.
static func _export_type(type: String) -> String:
	return {"bool": "bool", "int": "int", "float": "float", "String": "string", "Vector3": "vector3", "Color": "color"}.get(type, type.to_lower())
