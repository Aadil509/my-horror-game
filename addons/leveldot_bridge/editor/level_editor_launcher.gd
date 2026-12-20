@tool
extends RefCounted
## Leveldot screen > Levels > Open in Level Editor: opens the level project an export came
## from in the level editor, the way back of the level editor's Open in Godot.
##
## The project: export_manifest.json "source" ({"project_path", "level_name"}), written by the
## level editor since this feature; project_path is relative to the export folder (absolute only
## across drives). resolve() mirrors how the level editor finds the project from an export folder; keep the two in step. A bundle without it is an export of an older level
## editor (or of a level never saved): the command is off and says so.
## The program: the editor setting PROGRAM_SETTING (this computer, every project), else the
## path the published level editor records each time it starts (RECORD under the level editor's
## user folder), else the user is asked for it once. No EditorInterface here: the screen and the
## checks use it.

const PROGRAM_SETTING := "leveldot_bridge/level_editor/program"
## The level editor's own record of where it is (ExportSource.EXE_RECORD in its user folder).
const RECORD := "Godot/app_userdata/Leveldot Editor/level_editor_exe.txt"


## The level project's folder, absolute, for the export in `bundle_dir` (res:// or absolute);
## "" when the manifest names none.
static func resolve(manifest: Dictionary, bundle_dir: String) -> String:
	var source: Variant = manifest.get("source")
	if not source is Dictionary or not source.get("project_path") is String:
		return ""
	var path := str(source.project_path).replace("\\", "/").strip_edges()
	if path == "":
		return ""
	if path.is_absolute_path():
		return path.simplify_path()
	return ProjectSettings.globalize_path(bundle_dir).replace("\\", "/").trim_suffix("/").path_join(path).simplify_path()


## "" when the level `info` (level_catalog.gd describe) can be opened in the level editor, else
## why not, in words for the user.
static func problem(info: Dictionary) -> String:
	if info.is_empty():
		return "Select a level on the Levels page first."
	var project := str(info.get("source", ""))
	if project == "":
		return "This export does not say where its level project is: it was made by an older level editor, from a level that was never saved, or from a project on another drive than the game (a shipped game would carry its full path). Export the level once more from the level editor (with the project on the game's drive); from then on this opens it."
	if not DirAccess.dir_exists_absolute(project):
		return "The level project %s is not there any more (moved or renamed?). Open it in the level editor yourself and export it again." % project
	return ""


## The level editor program to start: the setting, else the one the level editor recorded; ""
## when neither is a file that exists.
static func program(setting: String) -> String:
	var chosen := setting.strip_edges().replace("\\", "/")
	if chosen != "" and FileAccess.file_exists(chosen):
		return chosen
	return recorded()


## The folder that holds "Godot/app_userdata/...": %APPDATA% when set (a run with its own user
## data folder sets it), else Godot's own answer (OS.get_data_dir, Godot 4.4+); "" when neither is known.
static func roaming_folder() -> String:
	var appdata := OS.get_environment("APPDATA").replace("\\", "/")
	return appdata if appdata != "" else OS.get_data_dir().replace("\\", "/")


## Where the published level editor said it is the last time it started; "".
static func recorded() -> String:
	var appdata := roaming_folder()
	if appdata == "":
		return ""
	var record := appdata.path_join(RECORD)
	if FileAccess.file_exists(record):
		var exe := FileAccess.get_file_as_string(record).strip_edges()
		if exe != "" and FileAccess.file_exists(exe):
			return exe
	return ""


## The arguments that open `project` in the level editor (it opens a path given after --).
## With `level_id` (the export's source_project_id: a level's id) the level editor opens
## that level of the project.
static func arguments(project: String, level_id := "") -> PackedStringArray:
	var out := PackedStringArray(["--", command_line_path(project)])
	if level_id != "":
		out.append("--level=" + level_id)
	return out


## `path` as one command-line argument. Windows reads a backslash before the closing quote as an
## escaped quote, so `"D:\My Levels\"` reaches the program as `D:\My Levels" --level=…`: a path
## never ends in a separator here (a drive root gets a "." after it). Keep in step with
## GodotLauncher.command_line_path (the level editor's copy).
static func command_line_path(path: String) -> String:
	var text := path.replace("\\", "/")
	if OS.get_name() != "Windows":
		return path
	var trimmed := text.rstrip("/")
	if trimmed != text:
		text = trimmed + "/." if trimmed == "" or trimmed.ends_with(":") else trimmed
	return text.replace("/", "\\")


## The level editor's records of the projects it has open: one "<process id>.json" per window
## ({"pid", "project"}), beside RECORD.
const OPEN_DIR := "Godot/app_userdata/Leveldot Editor/open_projects"
## Part of a running program's name that makes a record believable (a crashed editor leaves one;
## its process id may belong to another program by now). The program chosen in the settings (a
## renamed exe, a source run) counts too.
const IMAGE_HINT := "leveldot"


## `path` as compared between the two programs: forward slashes, no project.json, no trailing slash,
## lower case on Windows.
static func comparable(path: String) -> String:
	var at := path.replace("\\", "/").simplify_path()
	if at.get_file().to_lower() == "project.json":
		at = at.get_base_dir()
	at = at.trim_suffix("/")
	return at.to_lower() if OS.get_name() == "Windows" else at


static func records_folder() -> String:
	var appdata := roaming_folder()
	return appdata.path_join(OPEN_DIR) if appdata != "" else ""


## The process id of a running level editor window that has `project` open, else 0. `exe`: the
## level editor program in use (its file name is also accepted as the running program's name).
## Records of processes that no longer run are removed. `records_dir` and `images` (process id ->
## program name; the running processes by default, listed once) are what tests replace.
static func running_instance(project: String, records_dir := "", exe := "", images := {}) -> int:
	if records_dir == "":
		records_dir = records_folder()
	var dir := DirAccess.open(records_dir) if records_dir != "" else null
	if dir == null:
		return 0
	if images.is_empty():
		images = process_images()
		if images.is_empty():
			return 0  # the platform cannot say: nothing is believed, nothing is removed
	var hints := [IMAGE_HINT]
	if exe != "":
		hints.append(exe.replace("\\", "/").get_file().to_lower())
	var wanted := comparable(project)
	var found := 0
	for file: String in dir.get_files():
		if file.get_extension() != "json":
			continue
		var parser := JSON.new()  # parse(), not parse_string(): a record being written is no error
		var record: Variant = parser.data if parser.parse(FileAccess.get_file_as_string(records_dir.path_join(file))) == OK else null
		if not record is Dictionary:
			continue  # being written, or not ours
		var pid := int(record.get("pid", 0))
		if pid <= 0 or not images.has(pid):
			dir.remove(file)  # a crashed editor's record
			continue
		if found != 0 or comparable(str(record.get("project", ""))) != wanted:
			continue
		var image := str(images[pid]).to_lower()
		for hint: String in hints:
			if image.contains(hint):
				found = pid
	return found


## The running processes, process id -> program name; {} when the platform cannot say. One call
## per click (tasklist runs on Godot's UI thread).
static func process_images() -> Dictionary:
	var images := {}
	if OS.get_name() != "Windows":
		return images
	var output := []
	if OS.execute("tasklist.exe", PackedStringArray(["/NH", "/FO", "CSV"]), output) != 0:
		return images
	for row: String in "\n".join(output).split("\n", false):
		var fields := row.strip_edges().split("\",\"")
		if fields.size() >= 2 and fields[1].is_valid_int():
			images[fields[1].to_int()] = fields[0].trim_prefix("\"")
	return images


## Brings the running window `pid` forward and asks it to open `level_id` of `project` ("" = just
## come forward). The request is a file of its own, written whole and then renamed, so the window
## never reads half of it and a second request never replaces an unread one (OpenInstance.poll_request
## takes the newest of them); the focus call is PowerShell's.
static func bring_forward(pid: int, records_dir := "", level_id := "", focus := true, project := "") -> void:
	if records_dir == "":
		records_dir = records_folder()
	DirAccess.make_dir_recursive_absolute(records_dir)
	var stamp := "%d-%020d-%d" % [pid, int(Time.get_unix_time_from_system() * 1000.0), randi() % 100000]
	var temp := records_dir.path_join(stamp + ".tmp")
	var file := FileAccess.open(temp, FileAccess.WRITE)
	if file != null:
		file.store_string(JSON.stringify({"project": project, "level_id": level_id}))
		file.close()
		DirAccess.rename_absolute(temp, records_dir.path_join(stamp + ".request"))
	if focus and OS.get_name() == "Windows":
		var script := "(New-Object -ComObject WScript.Shell).AppActivate(%d) | Out-Null" % pid
		OS.create_process("powershell.exe", PackedStringArray(["-NoProfile", "-NonInteractive", "-WindowStyle", "Hidden", "-EncodedCommand", Marshalls.raw_to_base64(script.to_utf16_buffer())]))


## Starts `exe` on `project` (at the level `level_id`); the new process id, or -1. A level
## editor window that already has the project open is brought forward instead (and asked for the
## level): two windows on one project overwrite each other's saves and exports. Its process id.
static func launch(exe: String, project: String, level_id := "") -> int:
	var running := running_instance(project, "", exe)
	if running > 0:
		bring_forward(running, "", level_id, true, project)
		return running
	return OS.create_process(exe, arguments(project, level_id))
