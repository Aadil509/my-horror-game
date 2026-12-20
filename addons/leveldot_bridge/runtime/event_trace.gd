extends RefCounted
## Optional metadata-only debug journal, separate from scheduler execution.
##
## An entry of a plain "entity output -> entity input" event has the fourteen
## fields of trace schema 1.0.0. An event whose trigger is not an entity
## output or whose action is not an entity input (export 3.1: a signal, the
## level start, an interval, a log line, a flag) gets five more, and a trace
## that holds any such entry is schema 1.1.0 (`is_extended`):
##   source_kind       "output" / "signal" / "start" / "interval"
##   source_signal_id  the signal that triggered it, else null
##   target_kind       "input" / "signal" / "log" / "flag" / "level" (export
##                     3.3; the destination is not recorded); null on "emitted"
##   target_signal_id  the signal it raises, else null
##   target_flag_id    the flag it changes, else null
## In such an entry `source_entity_id` / `source_output` are null unless the
## trigger is an entity output, and `target_entity_id` / `target_input` are
## null unless the action is an entity input. Log text is never recorded.
const MAX_EVENTS := 2048
const MAX_TEXT := 128
var enabled := false
var events: Array = []
var truncated_events := 0
var _ordinal := 0

func reset() -> void:
	events.clear()
	truncated_events = 0
	_ordinal = 0

func set_enabled(value: bool) -> void:
	enabled = value
	reset()

func record(kind: String, time: float, event: Dictionary, reason := "") -> Dictionary:
	if not enabled: return {}
	_ordinal += 1
	var context: Dictionary = event.get("context", {})
	var entry := {"index": _ordinal, "kind": kind, "time": time,
		"connection_id": event.get("connection_id"), "source_entity_id": event.get("source_entity_id"),
		"source_output": event.get("source_output"), "target_entity_id": event.get("target_entity_id"),
		"target_input": event.get("target_input"), "due_time": event.get("due_time"),
		"event_sequence": event.get("sequence"), "chain_id": context.get("chain_id", 0),
		"depth": context.get("depth", 0), "accepted": null, "reason": reason}
	if event.has("source_kind") or event.has("target_kind"):
		entry["source_kind"] = event.get("source_kind", "output")
		entry["source_signal_id"] = event.get("source_signal_id")
		entry["target_kind"] = null if kind == "emitted" else event.get("target_kind", "input")
		entry["target_signal_id"] = event.get("target_signal_id")
		entry["target_flag_id"] = event.get("target_flag_id")
	for key in ["source_output", "target_input", "reason"]:
		if entry[key] is String and entry[key].length() > MAX_TEXT:
			truncated_events += 1
			return {}
	events.append(entry)
	if events.size() > MAX_EVENTS:
		events.pop_front()
		truncated_events += 1
	return entry

func snapshot() -> Array:
	return events.duplicate(true)

## True when any recorded entry has the extra fields: the trace is then
## schema 1.1.0 instead of 1.0.0.
func is_extended() -> bool:
	for entry: Dictionary in events:
		if entry.has("source_kind"): return true
	return false
