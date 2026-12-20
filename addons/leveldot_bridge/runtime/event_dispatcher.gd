extends RefCounted
const DebugTrace := preload("event_trace.gd")
var debug_trace := DebugTrace.new()
signal diagnostic_raised(message: String)
## A level signal was raised. `event` is the delivered queue entry of the
## record that raised it, or {} when game code did (`raise_signal`).
signal signal_raised(signal_id: String, event: Dictionary)
## A "log" record was delivered; "{count}" is already filled in.
signal log_requested(message: String, event: Dictionary)
## A flag got another value. `event` is the delivered queue entry of the
## record that changed it, or {} when game code did (`set_flag`).
signal flag_changed(flag_id: String, value: bool, event: Dictionary)
## A "level" record was delivered (export 3.3): `destination` is its
## {"level_id", "level_name", "start_id", "start_name"}. Emitted after
## `level_delivery` was asked.
signal level_requested(destination: Dictionary, event: Dictionary)
## Carries out a "level" record: called with (destination, event), returns true
## when the level change was started. WorldIndex sets it to LeveldotLevels.go_to.
var level_delivery: Callable
## Pure ephemeral scheduler; WorldIndex supplies typed game delivery.
##
## A record (export 3.1: a "reaction") has a trigger, an optional condition
## and one action. Triggers: an entity output (`emit_output`), a level signal
## (`raise_signal` or a record that raises it), the level start (once, on the
## first `tick`) and an interval on this clock. Actions: an entity input
## (`deliver`), raising a signal, a log line, changing a flag, going to a level.
## When the trigger of a record occurs:
##   1. not `enabled`                                    -> nothing
##   2. `only_if` present and the flag has another value -> nothing, not counted
##   3. `counts[id]` goes up by one
##   4. `counts[id] % every_count != 0`                  -> nothing
##   5. the action is queued for `delay_seconds` later; `max_fires` limits how
##      often it is delivered (checked when queueing and again when delivering).
## Nothing here evaluates an expression; "{count}" in a log message is the
## only substitution.
var max_events_per_tick := 256
var max_queue := 4096
var max_chain_depth := 64
var max_visits_per_input := 4
var links := {}
var queue: Array = []
var fires := {}
## Record id -> how many times its trigger has occurred (steps 1-3 above).
var counts := {}
## Level signals: id -> name. Flags: id -> current value.
var signals := {}
var flags := {}
var trace: Array = []
var diagnostics: Array[String] = []
var dropped: Array = []
var clock := 0.0
var _sequence := 0
var _chain := 0
var _active: Dictionary = {}
var deliver: Callable
var _queue_sorted := true
var _overloaded_ticks := 0
var _started := false
var _start_ids: Array = []
var _interval_ids: Array = []
var _interval_due := {}  # record id -> clock time of its next occurrence
var _raising: Array = []  # signal ids being raised by game code right now

## `level_signals` is [{"id", "name"}], `level_flags` [{"id", "name", "initial"}]
## (the LeveldotIndex metadata `leveldot_signals` / `leveldot_flags`).
func configure(records: Array, delivery: Callable, level_signals: Array = [], level_flags: Array = []) -> void:
	debug_trace.reset()
	links.clear()
	queue.clear()
	fires.clear()
	counts.clear()
	signals.clear()
	flags.clear()
	trace.clear()
	diagnostics.clear()
	dropped.clear()
	clock = 0
	_sequence = 0
	_chain = 0
	_active = {}
	_queue_sorted = true
	_overloaded_ticks = 0
	_started = false
	_start_ids.clear()
	_interval_ids.clear()
	_interval_due.clear()
	_raising.clear()
	deliver = delivery
	for record in records:
		links[record.id] = record.duplicate(true)
		match record.get("source_kind", "output"):
			"start": _start_ids.append(record.id)
			"interval":
				_interval_ids.append(record.id)
				_interval_due[record.id] = float(record.get("interval_seconds", 1.0))
	_start_ids.sort()
	_interval_ids.sort()
	for item in level_signals:
		if item is Dictionary: signals[item.get("id", "")] = str(item.get("name", ""))
	for item in level_flags:
		if item is Dictionary: flags[item.get("id", "")] = item.get("initial") == true

func emit_output(source: String, output: String, payload: Variant = null, context: Dictionary = {}) -> void:
	_occur("output", {"source_entity_id": source, "source_output": output}, payload, context)

## Raises a level signal as game code: the records it triggers are queued and
## `signal_raised` is emitted at once. False for an unknown signal id.
func raise_signal(signal_id: String, context: Dictionary = {}) -> bool:
	if not signals.has(signal_id):
		report("EVENT_SIGNAL_UNKNOWN: " + signal_id)
		return false
	if _raising.count(signal_id) >= maxi(1, max_visits_per_input):
		report("EVENT_LOOP_LIMIT: a signal handler raises its own signal")
		return false
	_raising.append(signal_id)
	signal_raised.emit(signal_id, {})
	_raising.pop_back()
	_occur("signal", {"source_signal_id": signal_id}, null, context)
	return true

func get_flag(flag_id: String) -> bool:
	return flags.get(flag_id, false) == true

## Sets a flag as game code. False for an unknown flag id.
func set_flag(flag_id: String, value: bool) -> bool:
	return _write_flag(flag_id, value, {})

func _write_flag(flag_id: String, value: bool, event: Dictionary) -> bool:
	if not flags.has(flag_id):
		report("EVENT_FLAG_UNKNOWN: " + flag_id)
		return false
	if flags[flag_id] != value:
		flags[flag_id] = value
		flag_changed.emit(flag_id, value, event)
	return true

## One occurrence of a trigger. `origin` holds the source fields of the queue
## entries it makes; `only_id` restricts it to one record (an interval).
func _occur(kind: String, origin: Dictionary, payload: Variant, context: Dictionary, only_id: String = "") -> void:
	var inherited := (context if not context.is_empty() else _active).duplicate(true)
	if not inherited.get("chain_id") is int or inherited.chain_id < 1:
		_chain += 1
		inherited.chain_id = _chain
		# a context that names a depth but no chain keeps that depth: a loop cannot restart its count
		inherited.depth = maxi(0, int(inherited.get("depth", 0))) if inherited.get("depth") is int else 0
	else:
		_chain = maxi(_chain, inherited.chain_id)
	var depth := int(inherited.get("depth", 0)) + 1
	var source: Variant = origin.get("source_entity_id")
	var output: Variant = origin.get("source_output")
	var emitted := {"source_entity_id": source, "source_output": output, "context": inherited}
	if kind != "output":
		emitted["source_kind"] = kind
		emitted["source_signal_id"] = origin.get("source_signal_id")
	debug_trace.record("emitted", clock, emitted)
	var ordered: Array = [only_id] if only_id != "" else links.keys()
	ordered.sort()
	for id in ordered:
		var link: Dictionary = links.get(id, {})
		if link.is_empty() or not link.enabled or link.get("source_kind", "output") != kind: continue
		match kind:
			"output":
				if link.get("source_entity_id") != source or link.get("source_output") != output: continue
			"signal":
				if link.get("source_signal_id") != origin.get("source_signal_id"): continue
			"interval":
				if id != only_id: continue
		var condition: Variant = link.get("only_if")
		if condition is Dictionary and get_flag(str(condition.get("flag_id", ""))) != (condition.get("value") == true): continue
		counts[id] = int(counts.get(id, 0)) + 1
		if counts[id] % maxi(1, int(link.get("every_count", 1))) != 0: continue
		if link.max_fires != null and int(fires.get(id, 0)) >= int(link.max_fires): continue
		if depth > max_chain_depth:
			report("EVENT_LOOP_LIMIT: maximum chain depth exceeded")
			break
		if queue.size() >= max_queue:
			report("EVENT_QUEUE_LIMIT: queue capacity reached")
			break
		var value: Variant = null
		match link.payload.mode:
			"forward": value = payload
			"constant": value = link.payload.value
		if value is Array or value is Dictionary: value = value.duplicate(true)
		_sequence += 1
		var next_context := inherited.duplicate(true)
		next_context.depth = depth
		var due := clock + float(link.delay_seconds)
		if not is_finite(due):
			report("EVENT_TIME_INVALID: due time overflow")
			continue
		var entry := {"due_time": due, "sequence": _sequence, "connection_id": id, "source_entity_id": source, "source_output": output, "target_entity_id": link.get("target_entity_id"), "target_input": link.get("target_input"), "payload": value, "context": next_context}
		if kind != "output":
			entry["source_kind"] = kind
			entry["source_signal_id"] = origin.get("source_signal_id")
		var target_kind: String = link.get("target_kind", "input")
		if target_kind != "input":
			entry["target_kind"] = target_kind
			entry["target_signal_id"] = link.get("target_signal_id")
			entry["target_flag_id"] = link.get("target_flag_id")
			entry["flag_op"] = link.get("flag_op")
			entry["message"] = link.get("message")
			entry["count"] = counts[id]
			if target_kind == "level":
				var destination: Variant = link.get("target_level")
				entry["target_level"] = destination.duplicate(true) if destination is Dictionary else null
		queue.append(entry)
		debug_trace.record("scheduled", clock, queue[-1])
		_queue_sorted = false

func tick(delta: float) -> int:
	if not is_finite(delta) or delta < 0 or not is_finite(clock + delta):
		report("EVENT_TIME_INVALID: expected finite nonnegative delta")
		return 0
	clock += delta
	if not _started:
		_started = true
		if not _start_ids.is_empty() and not links.is_empty(): _occur("start", {}, null, {})
	# Intervals run on this clock (game time: pause and time scale apply). Each
	# occurs at most once per tick; periods missed by a long frame are skipped,
	# never caught up in a burst.
	for id in _interval_ids:
		if not links.has(id) or clock + 0.000000001 < _interval_due[id]: continue
		var period := maxf(0.000001, float(links[id].get("interval_seconds", 1.0)))
		var due: float = _interval_due[id] + period
		_interval_due[id] = due if due > clock else clock + period
		_occur("interval", {}, null, {}, id)
	var count := 0
	var processed := 0
	while not queue.is_empty() and processed < maxi(1, max_events_per_tick):
		_sort_queue()
		if queue[0].due_time > clock + 0.000000001: break
		var event: Dictionary = queue.pop_front()
		processed += 1
		var link: Dictionary = links.get(event.connection_id, {})
		if link.is_empty() or not link.enabled:
			_drop(event, "removed" if link.is_empty() else "disabled")
			continue
		if link.max_fires != null and int(fires.get(link.id, 0)) >= int(link.max_fires):
			_drop(event, "max_fires")
			continue
		# An entity input and a level signal are nodes of the causal path; a
		# log line, a flag change or a level change ends it and needs no visit count.
		var target_kind: String = event.get("target_kind", "input")
		var signature := ""
		match target_kind:
			"input": signature = event.target_entity_id + "::" + event.target_input
			"signal": signature = "signal::" + str(event.target_signal_id)
		if signature != "":
			var visited: Array = event.context.get("visited_inputs", []).duplicate()
			var visits := visited.count(signature)
			if visits > 0: report("EVENT_CYCLE: an event reached the same entity input again while handling its own effects; links form a loop. The loop stops at the visit limit; remove or break the loop in the level's links")
			if visits >= maxi(1, max_visits_per_input):
				report("EVENT_LOOP_LIMIT: an event kept re-triggering the same entity input and was stopped; check the level's links for a loop")
				_drop(event, "visit_limit")
				continue
			visited.append(signature)
			event.context.visited_inputs = visited
		count += 1
		fires[link.id] = int(fires.get(link.id, 0)) + 1
		_active = event.context
		var debug_entry := debug_trace.record("delivered", clock, event)
		var accepted := _perform(event, target_kind)
		_active = {}
		if not debug_entry.is_empty(): debug_entry.accepted = accepted
		var entry := event.duplicate(true)
		entry.accepted = accepted
		entry.dispatched_at = clock
		trace.append(entry)
		if trace.size() > 512: trace.pop_front()
	_sort_queue()
	if not queue.is_empty() and queue[0].due_time <= clock + 0.000000001:
		_overloaded_ticks += 1
		report("EVENT_BUDGET_LIMIT: due work deferred to the next tick")
		if _overloaded_ticks >= 8: report("EVENT_BUDGET_SUSTAINED: the level has had more events waiting than it can handle each frame for several frames in a row; look for links that trigger many other links, or raise the event limits")
	else: _overloaded_ticks = 0
	return count

## Carries out one delivered action; true when it was accepted.
func _perform(event: Dictionary, target_kind: String) -> bool:
	match target_kind:
		"signal":
			var signal_id := str(event.target_signal_id)
			if not signals.has(signal_id):
				report("EVENT_SIGNAL_UNKNOWN: " + signal_id)
				return false
			signal_raised.emit(signal_id, event)
			_occur("signal", {"source_signal_id": signal_id}, null, event.context)
			return true
		"log":
			log_requested.emit(str(event.message).replace("{count}", str(event.get("count", 0))), event)
			return true
		"flag":
			var flag_id := str(event.target_flag_id)
			var value := true
			match event.flag_op:
				"off": value = false
				"toggle": value = not get_flag(flag_id)
			return _write_flag(flag_id, value, event)
		"level":
			var destination: Variant = event.get("target_level")
			if not destination is Dictionary:
				report("EVENT_LEVEL_INVALID: a record that goes to a level names none")
				return false
			var started := level_delivery.is_valid() and bool(level_delivery.call(destination.duplicate(true), event))
			level_requested.emit(destination.duplicate(true), event)
			return started
	return deliver.is_valid() and bool(deliver.call(event))

func _sort_queue() -> void:
	if _queue_sorted: return
	queue.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return a.due_time < b.due_time or a.due_time == b.due_time and a.sequence < b.sequence)
	_queue_sorted = true
func _drop(event: Dictionary, reason: String) -> void:
	debug_trace.record("dropped", clock, event, reason)
	var entry := event.duplicate(true)
	entry.reason = reason
	entry.dropped_at = clock
	dropped.append(entry)
	if dropped.size() > 128: dropped.pop_front()

func set_enabled(id: String, enabled: bool) -> void:
	if links.has(id): links[id].enabled = enabled
func cancel_pending() -> void:
	if debug_trace.enabled:
		for event in queue: debug_trace.record("dropped", clock, event, "world_unload")
	queue.clear()
	links.clear()
	_start_ids.clear()
	_interval_ids.clear()
	_interval_due.clear()
	_active = {}
	_queue_sorted = true
	deliver = Callable()
	level_delivery = Callable()
func remove_link(id: String) -> void:
	links.erase(id)
func report(message: String) -> void:
	if not message in diagnostics:
		diagnostics.append(message)
		if diagnostics.size() > 128: diagnostics.pop_front()
		diagnostic_raised.emit(message)
