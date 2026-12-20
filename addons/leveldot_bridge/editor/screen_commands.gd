@tool
extends RefCounted
## Every command of the Leveldot screen, once: the right-click menus of the level and
## type lists, the top row's page commands and Project > Tools > Leveldot are built from this table, so a command has one name, one icon and one reason for being off.
## What a command does and when it can run is the screen's (leveldot_screen.gd: command_state / run).

const ALL := {
	"level.refresh": {"label": "Refresh", "icon": "Reload", "tip": "Rebuild the selected level's generated scene from its export now."},
	"level.refresh_all": {"label": "Refresh All", "icon": "Reload", "tip": "Rebuild the generated scene of every level from its export."},
	"level.open_scene": {"label": "Open Generated Scene", "icon": "PackedScene", "tip": "Open the selected level's generated_world.tscn in the 3D editor. It is rebuilt on every refresh."},
	"level.game_scene": {"label": "Create Game Scene…", "icon": "Add", "tip": "Make a scene of your own that shows the level (the generated scene as its child \"World\"). Your nodes go there and survive every refresh."},
	"level.open_editor": {"label": "Open in Level Editor", "icon": "ExternalLink", "tip": "Open the level's project in the level editor, the program that exported it (Leveldot > Settings > Level editor program)."},
	"level.show_file": {"label": "Show in FileSystem", "icon": "Filesystem", "tip": "Select the level's export folder in the FileSystem dock."},
	"level.copy_path": {"label": "Copy Folder Path", "icon": "ActionCopy", "tip": "Copy the export folder's res:// path."},
	"level.find": {"label": "Refresh from a level.json…", "icon": "Load", "tip": "Refresh an export by picking its level.json (for an export that is not listed)."},
	"level.refresh_last": {"label": "Refresh Last Level", "icon": "Reload", "tip": "Refresh the level refreshed last in this project, without picking it."},
	"entity.new": {"label": "New Entity…", "icon": "Add", "tip": "Make a new entity type: a script that extends LeveldotEntity and a scene that runs it."},
	"entity.new_effect": {"label": "New Effect…", "icon": "GPUParticles3D", "tip": "Make a particle effect of your own: an entity type with a GPUParticles3D you shape in Godot."},
	"entity.open_scene": {"label": "Open Scene", "icon": "PackedScene", "tip": "Open the selected type's scene in the 3D editor: what the game shows for the entity."},
	"entity.open_script": {"label": "Open Script", "icon": "Script", "tip": "Open the selected type's script. A signal is something it announces, a public function something it performs, an @export variable a property."},
	"entity.add_property": {"label": "Add Property…", "icon": "Add", "tip": "Add an @export var to the selected type's script: a property set per entity in the level. Shows the lines before it writes them."},
	"entity.add_input": {"label": "Add to Performs…", "icon": "Add", "tip": "Add a public func to the selected type's script: something a connection can make it do. Shows the lines before it writes them."},
	"entity.add_output": {"label": "Add to Announces…", "icon": "Add", "tip": "Add a signal to the selected type's script: something it tells the level. Shows the lines before it writes them."},
	"entity.show_file": {"label": "Show in FileSystem", "icon": "Filesystem", "tip": "Select the type's scene in the FileSystem dock (rename, move or delete it there)."},
	"entity.copy_id": {"label": "Copy Type Id", "icon": "ActionCopy", "tip": "Copy the selected type's id (game.lamp)."},
	"entity.write_types": {"label": "Write Types File", "icon": "Save", "tip": "Write the entity types file now (the bridge also does it whenever an entity scene or script is saved)."},
	"bridge.reload": {"label": "Reload Project Files", "icon": "Reload", "tip": "Look at the project's files again."},
	"bridge.automatic": {"label": "Refresh Automatically", "icon": "", "check": true, "tip": "Coming back to Godot after an export rebuilds the level by itself."},
	"bridge.log_events": {"label": "Log Events While the Game Runs", "icon": "", "check": true, "tip": "Every connection that is delivered is printed to the Output panel while the game runs."},
	"bridge.open": {"label": "Open Leveldot Screen", "icon": "", "tip": "Show the Leveldot screen (beside 2D / 3D at the top of the editor)."},
	"page.levels": {"label": "Levels", "icon": "", "tip": "The levels exported into this project."},
	"page.entities": {"label": "Entities", "icon": "", "tip": "The game's entity types as the level editor sees them."},
	"page.settings": {"label": "Settings", "icon": "Tools", "tip": "The bridge's settings for this project."},
}

## Right-click on a row of a list. "-" is a separator.
const CONTEXT := {
	"level": ["level.refresh", "-", "level.open_scene", "level.game_scene", "level.open_editor", "-", "level.show_file", "level.copy_path"],
	"type": ["entity.open_scene", "entity.open_script", "-", "entity.add_property", "entity.add_input", "entity.add_output", "-", "entity.show_file", "entity.copy_id"],
}

## Project > Tools > Leveldot.
const TOOLS := ["bridge.open", "-", "level.find", "level.refresh_last", "level.refresh_all", "-", "entity.write_types", "entity.new", "entity.new_effect", "-", "page.settings"]


static func label_of(id: String) -> String:
	return str(ALL.get(id, {}).get("label", id))


## Fills `menu` with `ids`. `state` is a Callable(id) -> {"off": "" or why, "checked": bool};
## the menu remembers the ids (an item's id is its index in `ids`), read back with id_at().
static func fill(menu: PopupMenu, ids: Array, state: Callable, with_icons := true) -> void:
	menu.clear()
	menu.set_meta("commands", ids)
	for i in ids.size():
		var id: String = ids[i]
		if id == "-":
			menu.add_separator("", i)
			continue
		var info: Dictionary = ALL[id]
		var now: Dictionary = state.call(id)
		if info.get("check", false):
			menu.add_check_item(info.label, i)
			menu.set_item_checked(menu.get_item_index(i), now.get("checked", false) == true)
		elif with_icons and str(info.icon) != "":
			var picture := _icon(str(info.icon))
			if picture != null:
				menu.add_icon_item(picture, info.label, i)
			else:
				menu.add_item(info.label, i)
		else:
			menu.add_item(info.label, i)
		var at := menu.get_item_index(i)
		var off := str(now.get("off", ""))
		menu.set_item_disabled(at, off != "")
		menu.set_item_tooltip(at, off if off != "" else str(info.tip))


static func id_at(menu: PopupMenu, item_id: int) -> String:
	var ids: Array = menu.get_meta("commands", [])
	return str(ids[item_id]) if item_id >= 0 and item_id < ids.size() else ""


static func _icon(name: String) -> Texture2D:
	var theme := EditorInterface.get_editor_theme()
	return theme.get_icon(name, "EditorIcons") if theme.has_icon(name, "EditorIcons") else null
