extends Node
## The meeting point between a level's logic and game code: the node
## "Leveldot_Signals" under the generated world (present when the level has at least
## one signal or flag).
##
##   var signals := world.get_node("Leveldot_Signals")
##   signals.connect("coin_collected", _on_coin)       # one level signal
##   signals.coin_collected.connect(_on_coin)          # the same, shorter
##   signals.raised.connect(func(signal_name): ...)    # every level signal
##   signals.raise("Coin collected")                   # as if a reaction had raised it
##   if signals.get_flag("Alarm armed"): ...
##   signals.set_flag("Alarm armed", false)
##
## For every level signal this node has a Godot signal without arguments,
## named by `name_to_identifier` ("Coin collected" -> coin_collected). It is
## emitted, together with `raised(signal_name)`, whenever the level raises the
## signal: by a reaction of the level or by `raise`. The Godot signals exist
## as soon as the scene is instantiated, so they can be connected before the
## world enters the tree; `raise`, `set_flag` and the live flag values need
## the running level (after this node's `_ready`).
##
## Signals and flags are addressed by the name they have in the level editor
## (exactly, else ignoring capital letters); a signal also by its identifier.
## Nothing here evaluates text: names are looked up, never executed.

## Emitted for every level signal that is raised, with its level name.
signal raised(signal_name: String)
## Emitted when a flag gets another value (by a reaction or by `set_flag`).
signal flag_changed(flag_name: String, value: bool)

## Identifiers a level signal cannot take because this node already uses them
## (next to every signal, method and property of Node itself).
const OWN_MEMBERS := ["raised", "flag_changed", "raise", "has_level_signal", "has_flag", "get_flag", "set_flag",
	"signal_names", "flag_names", "identifier_of", "level_signals", "level_flags", "name_to_identifier", "identifiers", "script"]

## The level's signals, [{"id", "name"}] in the order of the level. Written by
## the bridge into generated_world.tscn; not meant to be changed.
@export var level_signals: Array = []:
	set(value):
		level_signals = value
		_declare()
## The level's flags, [{"id", "name", "initial"}]. Written by the bridge.
@export var level_flags: Array = []

var _ids := {}  # identifier -> signal id
var _identifiers := {}  # signal id -> identifier
var _index: Node


## The Godot identifier of one level signal name, ignoring the other signals:
##  1. the name in lower case;
##  2. every run of characters that are not letters or digits becomes one "_"
##     (letters and digits of any alphabet stay);
##  3. "_" at the start and the end is removed;
##  4. an empty result is "level_signal"; a result that cannot start an
##     identifier (it begins with a digit) gets the prefix "signal_";
##  5. a result that a Node or this script already uses for a signal, method
##     or property ("ready", "name", "raise", "raised", ...) gets the suffix
##     "_signal".
## "Coin collected" -> "coin_collected", "Door #2: opened!" -> "door_2_opened",
## "3rd coin" -> "signal_3rd_coin", "Ready" -> "ready_signal", "!!!" -> "level_signal".
## Words written together are not split: "CoinCollected" -> "coincollected".
static func name_to_identifier(name: String) -> String:
	var out := ""
	var gap := false
	for character in name.to_lower():
		if character != "_" and ("_" + character).is_valid_unicode_identifier():
			if gap and out != "":
				out += "_"
			out += character
			gap = false
		else:
			gap = true
	if out == "":
		out = "level_signal"
	if not out.is_valid_unicode_identifier():
		out = "signal_" + out
	if out in OWN_MEMBERS or ClassDB.class_has_signal(&"Node", out) or ClassDB.class_has_method(&"Node", out):
		return out + "_signal"
	for property in ClassDB.class_get_property_list(&"Node"):
		if property.name == out:
			return out + "_signal"
	return out


## The identifiers of a whole list of names, in list order. Two names with
## the same identifier collide: the first keeps it, each later one gets
## "_2", "_3", ... (the first number that is still free), so
## ["Coin collected", "coin-collected", "COIN COLLECTED"] ->
## ["coin_collected", "coin_collected_2", "coin_collected_3"].
static func identifiers(names: Array) -> PackedStringArray:
	var result := PackedStringArray()
	var taken := {}
	for name in names:
		var base := name_to_identifier(str(name))
		var identifier := base
		var number := 2
		while taken.has(identifier):
			identifier = "%s_%d" % [base, number]
			number += 1
		taken[identifier] = true
		result.append(identifier)
	return result


func _ready() -> void:
	if Engine.is_editor_hint():
		return
	var parent := get_parent()
	if parent != null:
		_index = parent.get_node_or_null("LeveldotIndex")
	if _index == null or not _index.has_method("_ensure_dispatcher"):
		push_warning("Leveldot_Signals needs the LeveldotIndex node of the generated world next to it.")
		_index = null
		return
	_index.call("_ensure_dispatcher")
	_index.dispatcher.signal_raised.connect(_on_signal_raised)
	_index.dispatcher.flag_changed.connect(_on_flag_changed)


## Raises a level signal as if a reaction of the level had: the level's
## reactions to it are triggered and the Godot signals are emitted. Give the
## level name ("Coin collected") or the identifier ("coin_collected").
## Returns false when the level has no such signal or is not running yet.
func raise(name_or_identifier: String) -> bool:
	var id := _signal_id(name_or_identifier)
	if id == "" or _index == null:
		return false
	return _index.dispatcher.raise_signal(id)


## True when the level has a signal with this name or identifier.
func has_level_signal(name: String) -> bool:
	return _signal_id(name) != ""


## The level names of all signals, in the order of the level.
func signal_names() -> PackedStringArray:
	var names := PackedStringArray()
	for item: Variant in level_signals:
		if item is Dictionary:
			names.append(str(item.get("name", "")))
	return names


## The Godot signal name of a level signal ("" when the level has none such).
func identifier_of(name: String) -> String:
	return _identifiers.get(_signal_id(name), "")


## True when the level has a flag with this name.
func has_flag(name: String) -> bool:
	return _flag_id(name) != ""


## The level names of all flags, in the order of the level.
func flag_names() -> PackedStringArray:
	var names := PackedStringArray()
	for item: Variant in level_flags:
		if item is Dictionary:
			names.append(str(item.get("name", "")))
	return names


## The current value of a flag; its starting value before the level runs;
## false for a name the level does not have.
func get_flag(name: String) -> bool:
	var id := _flag_id(name)
	if id == "":
		return false
	if _index != null:
		return _index.dispatcher.get_flag(id)
	for item: Variant in level_flags:
		if item is Dictionary and item.get("id") == id:
			return item.get("initial") == true
	return false


## Sets a flag. Reactions with an "only while" condition see the new value
## from their next trigger on. Returns false (and changes nothing) when the
## level has no such flag or is not running yet.
func set_flag(name: String, value: bool) -> bool:
	var id := _flag_id(name)
	if id == "" or _index == null:
		return false
	return _index.dispatcher.set_flag(id, value)


## `signals.coin_collected` for a level signal (a user signal is not a member
## GDScript finds by itself).
func _get(property: StringName) -> Variant:
	if _ids.has(String(property)):
		return Signal(self, property)
	return null


func _declare() -> void:
	_ids.clear()
	_identifiers.clear()
	var names := []
	var ids := []
	for item: Variant in level_signals:
		if item is Dictionary and item.get("id") is String:
			names.append(str(item.get("name", "")))
			ids.append(item.id)
	var list := identifiers(names)
	for i in ids.size():
		_ids[list[i]] = ids[i]
		_identifiers[ids[i]] = list[i]
		if not has_signal(list[i]):
			add_user_signal(list[i])


func _signal_id(name: String) -> String:
	var folded := ""
	for item: Variant in level_signals:
		if not item is Dictionary or not item.get("id") is String:
			continue
		if item.get("name") == name:
			return item.id
		if folded == "" and str(item.get("name", "")).to_lower() == name.to_lower():
			folded = item.id
	return _ids.get(name, folded)


func _flag_id(name: String) -> String:
	var folded := ""
	for item: Variant in level_flags:
		if not item is Dictionary or not item.get("id") is String:
			continue
		if item.get("name") == name:
			return item.id
		if folded == "" and str(item.get("name", "")).to_lower() == name.to_lower():
			folded = item.id
	return folded


func _name_of(list: Array, id: String) -> String:
	for item: Variant in list:
		if item is Dictionary and item.get("id") == id:
			return str(item.get("name", ""))
	return ""


func _on_signal_raised(signal_id: String, _event: Dictionary) -> void:
	if not _identifiers.has(signal_id):
		return
	emit_signal(_identifiers[signal_id])
	raised.emit(_name_of(level_signals, signal_id))


func _on_flag_changed(flag_id: String, value: bool, _event: Dictionary) -> void:
	var flag := _name_of(level_flags, flag_id)
	if flag != "":
		flag_changed.emit(flag, value)
