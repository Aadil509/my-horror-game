@tool
extends Node3D
## Optional minimal game adapter interface. Dispatch is added separately in M5.
signal output_emitted(output_name: StringName, payload: Variant)
func get_entity_id() -> String:
	return str(get_meta("leveldot_entity_id", ""))
func get_world_index() -> Node:
	var node := get_parent()
	while node != null:
		var index := node.get_node_or_null("LeveldotIndex")
		if index != null: return index
		node = node.get_parent()
	return null
func emit_output(output_name: StringName, payload: Variant = null, context: Dictionary = {}) -> void:
	set_meta("leveldot_output_context", context.duplicate(true))
	output_emitted.emit(output_name, payload)
	remove_meta("leveldot_output_context")
func invoke_input(_input_name: StringName, _payload: Variant = null, _context: Dictionary = {}) -> bool:
	return false
