@tool
extends RefCounted
## Invisible slopes in front of steps: Godot's CharacterBody3D has no step-up, so
## move_and_slide() stops a 0.4 m capsule at any step higher than about 0.12 m (its round
## bottom meets the edge steeper than 45°): stairs drawn in the level editor, a turned
## flight, a spiral, the threshold of a room standing on the floor. The level's static
## collider of each object therefore gets, beside its exact triangles (Leveldot_Shape), a shape
## Leveldot_Steps with a slope in front of every step it has, so the same character walks up as
## on a ramp; what is drawn does not change.
##
## A step: an edge of a flat, upward-facing face (a tread) with a vertical face hanging
## from it, facing away from the tread, that drops at most `max_step` (Project Settings >
## Leveldot Bridge > Physics > Step slopes) onto a floor in front of it: a walkable face of the
## level at the vertical face's foot, of the same object (the step below) or of any other
## static object (the floor a room or a flight of stairs stands on). A vertical face hanging
## higher than that (a spiral's side, a landing's edge, a wall) or over no floor (a slab in
## the air, a window sill, a ledge) gets nothing. The slope runs from the step's edge down
## to that floor and never past its end: over the whole tread in front when it is the same
## object's (stairs become one even ramp through their nosings, at most SLOPE_LOW gentle),
## else SLOPE degrees steep; steeper (up to 45°) when the floor is shorter, none when even
## 45° would reach past it. Works on the triangles the bridge builds the colliders from, so
## it follows whatever the level editor's mesh is (straight, turned, cut, by hand); no
## record in the export.
const SETTING := "leveldot_bridge/physics/step_slopes"
## Steps up to this high get a slope; 0 = the colliders are exactly the meshes.
const DEFAULT_MAX_STEP := 0.3
## The slope in front of a step that stands on whatever is under the object.
const SLOPE := 30.0
## Over a tread of the same object the slope ends where the tread does, but is never longer
## than this gentle (a deep landing in front of one step).
const SLOPE_LOW := 20.0
const EPS := 0.001
## A tread's normal is at most ~5.7° from up; a riser's at most ~1.1° from level.
const FLAT := 0.995
const UPRIGHT := 0.02
## The shortest step that gets a slope (a crease of a millimetre or two is not a step).
const MIN_STEP := 0.02
## A face holds a slope up when it is walkable (at most 45° from level: Godot's default
## floor_max_angle) and within this of the step's foot (an object sunk a little into the
## floor, or standing a little above it).
const WALKABLE := 0.7071
const SUPPORT_REACH := 0.02
## The floor in front of a step is looked for every PROBE along the slope's run (a crack
## narrower than this in it is stepped over), its end found to under a millimetre.
const PROBE := 0.025


## The project's setting, 0 when off or not a number.
static func max_step() -> float:
	var value: Variant = ProjectSettings.get_setting(SETTING, DEFAULT_MAX_STEP)
	if not (value is float or value is int) or not is_finite(float(value)):
		return DEFAULT_MAX_STEP
	return maxf(float(value), 0.0)


## Project Settings > Leveldot Bridge > Physics > Step slopes.
static func register_settings() -> void:
	if not ProjectSettings.has_setting(SETTING):
		ProjectSettings.set_setting(SETTING, DEFAULT_MAX_STEP)
	ProjectSettings.set_initial_value(SETTING, DEFAULT_MAX_STEP)
	ProjectSettings.set_as_basic(SETTING, true)
	ProjectSettings.add_property_info({"name": SETTING, "type": TYPE_FLOAT, "hint": PROPERTY_HINT_RANGE, "hint_string": "0,2,0.01,or_greater,suffix:m"})


## "" or why `text` cannot be the setting's value.
static func problem(text: String) -> String:
	if not text.is_valid_float() or not is_finite(float(text)) or float(text) < 0.0:
		return "A height in metres, 0 or more (0: no slopes)."
	return ""


## The level's walkable faces, which hold a slope up: every upward face (at most 45° from
## level) of `objects`, each [triangles, mirrored] as `build` takes them, in one index by
## cells across and up. An object's index in `objects` is its `owner` for `build`.
static func supports(objects: Array) -> Dictionary:
	var tris := PackedVector3Array()
	var owners := PackedInt32Array()
	var bounds := AABB()
	var first := true
	for i in objects.size():
		var triangles: PackedVector3Array = objects[i][0]
		var mirrored: bool = objects[i][1]
		for t in triangles.size() / 3:
			var a := triangles[t * 3]
			var n := (triangles[t * 3 + 2] - a).cross(triangles[t * 3 + 1] - a)
			if mirrored:
				n = -n
			if n.length_squared() <= 1e-16 or n.normalized().y < WALKABLE:
				continue
			for k in 3:
				var p := triangles[t * 3 + k]
				tris.append(p)
				bounds = AABB(p, Vector3.ZERO) if first else bounds.expand(p)
				first = false
			owners.append(i)
	var cell := maxf(0.5, maxf(bounds.size.x, bounds.size.z) / 128.0)
	var cell_y := maxf(0.5, bounds.size.y / 64.0)
	var all := PackedInt32Array()
	all.resize(owners.size())
	for t in owners.size():
		all[t] = t
	return {"tris": tris, "owners": owners, "cell": cell, "cell_y": cell_y,
		"grid": _grid(tris, all, cell, cell_y, SUPPORT_REACH)}


## The slopes for one object: triangles (three corners each) in the same space as
## `triangles` (the collider's corners, the object's transform already applied). `mirrored`:
## that transform turned the winding over (the faces' outsides are then the other way).
## `support`: the level's walkable faces (`supports`), this object's among them as `owner`;
## left empty, the object's own faces only (an object on its own, in the air).
static func build(triangles: PackedVector3Array, step_max: float, mirrored := false, support := {}, owner := 0) -> PackedVector3Array:
	var out := PackedVector3Array()
	var count := triangles.size() / 3
	if step_max < MIN_STEP or count == 0:
		return out
	if support.is_empty():
		support = supports([[triangles, mirrored]])
		owner = 0
	var normals := PackedVector3Array()
	normals.resize(count)
	var bounds := AABB(triangles[0], Vector3.ZERO)
	var treads := PackedInt32Array()
	var risers := PackedInt32Array()
	for t in count:
		var a := triangles[t * 3]
		var n := (triangles[t * 3 + 2] - a).cross(triangles[t * 3 + 1] - a)
		if mirrored:
			n = -n
		n = n.normalized() if n.length_squared() > 1e-16 else Vector3.ZERO
		normals[t] = n
		for k in 3:
			bounds = bounds.expand(triangles[t * 3 + k])
		if n.y > FLAT:
			treads.append(t)
		elif n != Vector3.ZERO and absf(n.y) < UPRIGHT:
			risers.append(t)
	if treads.is_empty() or risers.is_empty():
		return out
	var cell := maxf(0.5, maxf(bounds.size.x, bounds.size.z) / 128.0)
	# risers by height too: a top edge looks only at the faces within a step below it
	# (stacked shelves or floors in one mesh would each rescan every layer)
	var cell_y := maxf(maxf(step_max, 0.25), bounds.size.y / 256.0)
	var riser_grid := _grid(triangles, risers, cell, cell_y, EPS)
	var slope_far := 1.0 / tan(deg_to_rad(SLOPE))
	var slope_low := 1.0 / tan(deg_to_rad(SLOPE_LOW))
	# the treads' outline: an edge of one tread triangle only (shared ones are inside a tread)
	var edges := {}
	var ends := {}
	for t in treads:
		for k in 3:
			var a := triangles[t * 3 + k]
			var b := triangles[t * 3 + (k + 1) % 3]
			var key := _edge_key(a, b)
			edges[key] = -1 if edges.has(key) else t
			ends[key] = [a, b]
	for key: Array in edges:
		var t: int = edges[key]
		if t < 0:
			continue
		var a: Vector3 = ends[key][0]
		var b: Vector3 = ends[key][1]
		if absf(a.y - b.y) > EPS:
			continue
		var along := Vector3(b.x - a.x, 0.0, b.z - a.z)
		if along.length() < MIN_STEP:
			continue
		along = along.normalized()
		var mid := (a + b) * 0.5
		var inside := (triangles[t * 3] + triangles[t * 3 + 1] + triangles[t * 3 + 2]) / 3.0 - mid
		var out_dir := Vector3(-along.z, 0.0, along.x)
		if out_dir.dot(inside) > 0.0:
			out_dir = -out_dir
		var foot := _foot(triangles, normals, riser_grid, cell, cell_y, a, b, mid, along, out_dir, mid.y - step_max - EPS)
		var drop := mid.y - foot
		if drop < MIN_STEP or drop > step_max + EPS:
			continue
		# a floor in front of the step's whole width at its foot: a tread of this object (the
		# step below: the slope may run gentler, through the nosings) or any walkable face of
		# the level; none and it hangs over the air (a slab, a sill, a ledge): no slope
		var own := _supported(support, mid + out_dir * 0.01, foot, owner, EPS)
		var length := _support_depth(support, a, b, foot, out_dir, drop * (slope_low if own else slope_far))
		if length <= 0.0:
			continue
		if length < drop - EPS:
			continue  # the floor is shallower than the step is high: steeper than 45°
		var a_low := Vector3(a.x, foot, a.z)
		var b_low := Vector3(b.x, foot, b.z)
		var a_far := a_low + out_dir * length
		var b_far := b_low + out_dir * length
		out.append_array(PackedVector3Array([a, b, b_far, a, b_far, a_far, a, a_far, a_low, b, b_low, b_far]))
	return out


## Where the vertical face hanging from the edge a–b (facing `out_dir`) ends below its
## middle; the edge's own height when nothing hangs from it. Stops once below `lowest`
## (too high a step either way).
static func _foot(triangles: PackedVector3Array, normals: PackedVector3Array, grid: Dictionary, cell: float, cell_y: float,
		a: Vector3, b: Vector3, mid: Vector3, along: Vector3, out_dir: Vector3, lowest: float) -> float:
	var spans: Array[Vector2] = []
	var flat := _cell_of(mid, cell)
	var seen := {}
	for j in range(floori(lowest / cell_y), floori((mid.y + EPS) / cell_y) + 1):
		for t: int in grid.get(Vector3i(flat.x, j, flat.y), []):
			if seen.has(t):
				continue
			seen[t] = true
			var n := normals[t]
			var p0 := triangles[t * 3]
			if n.dot(out_dir) < 0.9 or absf(n.dot(a - p0)) > EPS or absf(n.dot(b - p0)) > EPS:
				continue
			# the vertical line through the middle of the edge, in this triangle
			var lo := INF
			var hi := -INF
			for k in 3:
				var p := triangles[t * 3 + k]
				var q := triangles[t * 3 + (k + 1) % 3]
				var sp := along.dot(p - mid)
				var sq := along.dot(q - mid)
				if absf(sp) <= EPS:
					lo = minf(lo, p.y)
					hi = maxf(hi, p.y)
				if (sp < -EPS and sq > EPS) or (sp > EPS and sq < -EPS):
					var y := lerpf(p.y, q.y, sp / (sp - sq))
					lo = minf(lo, y)
					hi = maxf(hi, y)
			if lo < hi:
				spans.append(Vector2(lo, hi))
	var foot := mid.y
	var moved := true
	while moved and foot >= lowest:
		moved = false
		for s in spans:
			if s.y >= foot - EPS and s.x < foot - EPS:
				foot = s.x
				moved = true
	return foot


## How far in front of the step (along `out_dir`, at most `longest`) a walkable face of the
## level lies at height `y` under the whole step: 0 when there is none just in front of it.
## Never past that floor's end (to a millimetre short of it): a slope reaching over the step
## below, or over the air, would leave a lip there that a capsule catches under (Godot
## Physics), or an invisible ledge.
static func _support_depth(support: Dictionary, a: Vector3, b: Vector3, y: float, out_dir: Vector3, longest: float) -> float:
	var depth := longest
	for f: float in [0.1, 0.5, 0.9]:
		var start := a.lerp(b, f)
		var reach := 0.0
		var x := 0.01
		while true:
			var at := minf(x, longest)
			if not _supported(support, start + out_dir * at, y):
				break
			reach = at
			if at >= longest:
				break
			x = at + PROBE
		if reach <= 0.0:
			return 0.0
		if reach < longest:
			# the end lies within a probe's step past reach: halve it down to under a millimetre
			var gap := minf(PROBE, longest - reach)
			while gap > 0.0008:
				gap *= 0.5
				if _supported(support, start + out_dir * (reach + gap), y):
					reach += gap
			reach = maxf(reach - 0.001, 0.0)
		depth = minf(depth, reach)
	return depth


## Whether a walkable face of the level (of `owner` only, when given) is under `p` (across)
## within `reach` of height `y`.
static func _supported(support: Dictionary, p: Vector3, y: float, owner := -1, reach := SUPPORT_REACH) -> bool:
	var tris: PackedVector3Array = support.tris
	var owners: PackedInt32Array = support.owners
	var cell: float = support.cell
	var key := Vector3i(floori(p.x / cell), floori(y / float(support.cell_y)), floori(p.z / cell))
	var at := Vector2(p.x, p.z)
	for t: int in support.grid.get(key, []):
		if owner >= 0 and owners[t] != owner:
			continue
		var a := tris[t * 3]
		var b := tris[t * 3 + 1]
		var c := tris[t * 3 + 2]
		var a2 := Vector2(a.x, a.z)
		var b2 := Vector2(b.x, b.z)
		var c2 := Vector2(c.x, c.z)
		var area := (b2 - a2).cross(c2 - a2)
		if absf(area) < 1e-12:
			continue
		# inside (its edges included: the shared edge of a floor's two triangles) and the
		# face's height there
		var u := (b2 - at).cross(c2 - at) / area
		var v := (c2 - at).cross(a2 - at) / area
		var w := 1.0 - u - v
		if u < -1e-6 or v < -1e-6 or w < -1e-6:
			continue
		if absf(a.y * u + b.y * v + c.y * w - y) <= reach:
			return true
	return false


## Triangles by the cells (x, height, z) their bounds cover, `pad` wider up and down.
static func _grid(triangles: PackedVector3Array, which: PackedInt32Array, cell: float, cell_y: float, pad: float) -> Dictionary:
	var grid := {}
	for t in which:
		var lo := Vector3(INF, INF, INF)
		var hi := Vector3(-INF, -INF, -INF)
		for k in 3:
			var p := triangles[t * 3 + k]
			lo = lo.min(p)
			hi = hi.max(p)
		for i in range(floori((lo.x - EPS) / cell), floori((hi.x + EPS) / cell) + 1):
			for j in range(floori((lo.y - pad) / cell_y), floori((hi.y + pad) / cell_y) + 1):
				for k in range(floori((lo.z - EPS) / cell), floori((hi.z + EPS) / cell) + 1):
					var key := Vector3i(i, j, k)
					if not grid.has(key):
						grid[key] = []
					(grid[key] as Array).append(t)  # an Array: a packed array in a Dictionary is a copy
	return grid


static func _cell_of(p: Vector3, cell: float) -> Vector2i:
	return Vector2i(floori(p.x / cell), floori(p.z / cell))


## An edge by its corners to the millimetre, the same either way round.
static func _edge_key(a: Vector3, b: Vector3) -> Array:
	var ka := Vector3i(roundi(a.x / EPS), roundi(a.y / EPS), roundi(a.z / EPS))
	var kb := Vector3i(roundi(b.x / EPS), roundi(b.y / EPS), roundi(b.z / EPS))
	return [ka, kb] if ka < kb else [kb, ka]
