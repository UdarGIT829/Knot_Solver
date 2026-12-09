class_name RopeSim
extends RefCounted
## Position-based (XPBD, small-steps) rope simulation.
## Ropes are chains of particles joined by slightly stretchy distance
## constraints. Particles collide with each other (self-contact) with
## Coulomb-style friction, which is what lets a knot grip itself.
## Tension in each segment is the constraint force it carries (lambda / h^2).

# --- tunables -------------------------------------------------------------
var radius := 0.05            # rope radius (m)
var spacing := 0.04            # particle spacing along the rope (m)
var particle_mass := 0.05      # kg (heavier = stiffer solve, less false stretch)
var stiffness_ea := 1500.0    # axial stiffness EA (N); strain = T / EA
var mu_static := 0.6          # rope-on-rope friction
var mu_kinetic := 0.6           # = static: this setting reproduces the capstan equation (see tests)
var bend_stiffness := 0.0     # 0..~0.05 bending resistance per substep (0 = perfectly floppy rope)
var contact_relax := 0.5      # 0..1 fraction of overlap resolved per substep (softer = no false tension spikes)
var substeps := 16
var damping := 0.97           # per substep velocity damping (heavy: quasi-static pulling)
var max_move_frac := 0.25     # max move per substep, as a fraction of radius (prevents pass-through)
var gravity := Vector3.ZERO
var floor_enabled := false
var floor_y := -2.0
var posts: Array = []          # post centres (Vector2 in xy); posts run along z
var post_radius := 0.25
var post_friction := 0.3
## Sliding pins (rings): a fixed point the rope must pass through but can slide
## along, like a smooth eyelet. {id, c: Vector3, a: int (segment start bead), active}
## A ring lets go once the rope's end has slid all the way through it.
var rings: Array = []
var next_ring_id := 0
## How far the rope can wander inside a ring before the ring pushes back (the
## hole is wider than the rope). Without this play the rings carried the
## squeeze that a tight knot's strands should put on each other, so a tight
## knot lost its grip and slid out.
var ring_play := 0.05

# --- state ----------------------------------------------------------------
var pos := PackedVector3Array()
var prev := PackedVector3Array()
var vel := PackedVector3Array()
var inv_mass := PackedFloat32Array()
var force := PackedVector3Array()      # external force per particle (N)
var rope_id := PackedInt32Array()
var ropes: Array = []                  # [{start, count}]

var seg_a := PackedInt32Array()
var seg_b := PackedInt32Array()
var seg_rest := PackedFloat32Array()
var seg_tension := PackedFloat32Array()   # smoothed, N

var pair_a := PackedInt32Array()
var pair_b := PackedInt32Array()
var contact_count := 0

var grab_index := -1
var grab_target := Vector3.ZERO
var grab_stiffness := 0.25
## A hand (pin drag, mirrored end, grab) can't pull harder than this. Position-
## controlled pulling has no natural limit, and past roughly 700 N the solver
## lets a tight knot squeeze through itself, so we stop well short of that
## (250 N: normal tightening needs up to ~240 N, and 3x margin below 700 N).
var hold_max_tension := 250.0
var hold_limited := false      # true if the limit kicked in during the last step / move
var step_count := 0
var rope_max := PackedFloat32Array()   # highest tension in each rope (updated every step)
var last_limited_step := -1000 # step when the limit last kicked in (for warnings)
var last_limited_index := -1   # which held point it stopped

var _skip := 3

func clear() -> void:
	pos.clear(); prev.clear(); vel.clear(); inv_mass.clear(); force.clear()
	rope_id.clear(); ropes.clear()
	seg_a.clear(); seg_b.clear(); seg_rest.clear(); seg_tension.clear()
	pair_a.clear(); pair_b.clear()
	grab_index = -1

## Adds a rope following `path` (resampled to `spacing`). Returns rope index.
func add_rope(path: PackedVector3Array) -> int:
	return add_rope_points(resample(path, spacing))

## Adds a rope from points already spaced at `spacing`.
func add_rope_points(pts: PackedVector3Array) -> int:
	var start := pos.size()
	var id := ropes.size()
	for i in pts.size():
		pos.append(pts[i]); prev.append(pts[i]); vel.append(Vector3.ZERO)
		inv_mass.append(1.0 / particle_mass); force.append(Vector3.ZERO)
		rope_id.append(id)
		if i > 0:
			seg_a.append(start + i - 1); seg_b.append(start + i)
			seg_rest.append(pts[i].distance_to(pts[i - 1]))
			seg_tension.append(0.0)
	ropes.append({"start": start, "count": pts.size()})
	_skip = int(ceil(2.0 * radius / spacing)) + 1
	return id

func rope_end(id: int, which_end: int) -> int:
	var r: Dictionary = ropes[id]
	return r.start if which_end == 0 else r.start + r.count - 1

static func resample(path: PackedVector3Array, step: float) -> PackedVector3Array:
	var out := PackedVector3Array()
	if path.size() < 2:
		return path
	out.append(path[0])
	var carry := 0.0
	for i in range(1, path.size()):
		var a := path[i - 1]
		var b := path[i]
		var seg_len := a.distance_to(b)
		var t := step - carry
		while t <= seg_len:
			out.append(a.lerp(b, t / seg_len))
			t += step
		carry = seg_len - (t - step)
	if out[out.size() - 1].distance_to(path[path.size() - 1]) > step * 0.5:
		out.append(path[path.size() - 1])
	return out

# --- simulation -----------------------------------------------------------
## Compiled solver (native/src/rope_solver.cpp): same math, much faster. Used
## when the extension is loaded; otherwise the GDScript below runs. The two
## give bit-identical results (see the fingerprint tests).
var use_native := true
static var _native: RefCounted = null
static var _native_checked := false

static func native_available() -> bool:
	if not _native_checked:
		_native_checked = true
		if ClassDB.class_exists(&"RopeSolverNative"):
			_native = ClassDB.instantiate(&"RopeSolverNative")
	return _native != null

func step(dt: float) -> void:
	if use_native and native_available():
		_native.step(self, dt)
		return
	_step_gdscript(dt)

func _step_gdscript(dt: float) -> void:
	hold_limited = false
	step_count += 1
	_build_contact_pairs()
	var h := dt / substeps
	var n := pos.size()
	var ns := seg_a.size()
	var alpha := (spacing / stiffness_ea) / (h * h)   # compliance / h^2
	var force_acc := PackedFloat32Array(); force_acc.resize(ns)
	for s in substeps:
		# predict
		for i in n:
			var w := inv_mass[i]
			if w == 0.0:
				prev[i] = pos[i]
				continue
			vel[i] += (gravity + force[i] * w) * h
			var mv := vel[i] * h
			var lim := radius * max_move_frac
			if mv.length_squared() > lim * lim:
				mv = mv.normalized() * lim
				vel[i] = mv / h
			prev[i] = pos[i]
			pos[i] += mv
		# mouse grab: soft positional spring
		if grab_index >= 0:
			pos[grab_index] = limited_move(grab_index, pos[grab_index].lerp(grab_target, grab_stiffness))
		# distance constraints, alternating sweep direction so neither end is favoured
		var forward := (s % 2) == 0
		for k in ns:
			var c := k if forward else ns - 1 - k
			var ia := seg_a[c]; var ib := seg_b[c]
			var wa := inv_mass[ia]; var wb := inv_mass[ib]
			var wsum := wa + wb
			if wsum == 0.0:
				continue
			var d := pos[ib] - pos[ia]
			var l := d.length()
			if l < 1e-9:
				continue
			var cval := l - seg_rest[c]
			var dl := -cval / (wsum + alpha)
			var corr := d / l * dl
			pos[ia] -= corr * wa
			pos[ib] += corr * wb
			force_acc[c] += -dl
		# Bending resistance. Momentum-conserving: the middle bead moves toward
		# the line through its neighbours and the neighbours move back by half
		# as much. (Moving only the middle bead would shrink every loop, i.e.
		# make knots tighten themselves. That was a bug in an earlier version.)
		if bend_stiffness > 0.0:
			for r in ropes:
				var st: int = r.start
				var cnt: int = r.count
				for i in range(st + 1, st + cnt - 1):
					var w0 := inv_mass[i - 1]; var w1 := inv_mass[i]; var w2 := inv_mass[i + 1]
					var wsum := w1 + 0.25 * (w0 + w2)
					if wsum == 0.0:
						continue
					var dlt := ((pos[i - 1] + pos[i + 1]) * 0.5 - pos[i]) * bend_stiffness / wsum
					pos[i] += dlt * w1
					pos[i - 1] -= dlt * (0.5 * w0)
					pos[i + 1] -= dlt * (0.5 * w2)
		if not rings.is_empty():
			_solve_rings()
		# self contact with friction
		_solve_contacts()
		if floor_enabled or not posts.is_empty():
			_solve_environment()
		# velocities
		for i in n:
			if inv_mass[i] == 0.0:
				vel[i] = Vector3.ZERO
				continue
			vel[i] = (pos[i] - prev[i]) / h * damping
	# Tension = constraint force = lambda / h^2, averaged over substeps.
	# (Compressive values clamp to 0: a rope can't push.)
	for c in ns:
		var t := maxf(0.0, force_acc[c] / (substeps * h * h))
		seg_tension[c] = lerpf(seg_tension[c], t, 0.15)
	rope_max.resize(ropes.size())
	rope_max.fill(0.0)
	for c in ns:
		var r := rope_id[seg_a[c]]
		rope_max[r] = maxf(rope_max[r], seg_tension[c])

func _build_contact_pairs() -> void:
	pair_a.clear(); pair_b.clear()
	var reach := 2.0 * radius + 0.04
	var cell := reach
	var grid := {}
	var n := pos.size()
	for i in n:
		var p := pos[i]
		var key := Vector3i(floori(p.x / cell), floori(p.y / cell), floori(p.z / cell))
		if grid.has(key):
			grid[key].append(i)
		else:
			grid[key] = [i]
	var reach2 := reach * reach
	for i in n:
		var p := pos[i]
		var cx := floori(p.x / cell); var cy := floori(p.y / cell); var cz := floori(p.z / cell)
		for dx in range(-1, 2):
			for dy in range(-1, 2):
				for dz in range(-1, 2):
					var key := Vector3i(cx + dx, cy + dy, cz + dz)
					if not grid.has(key):
						continue
					for j in grid[key]:
						if j <= i:
							continue
						if rope_id[i] == rope_id[j] and j - i <= _skip:
							continue
						if p.distance_squared_to(pos[j]) < reach2:
							pair_a.append(i); pair_b.append(j)

func _solve_contacts() -> void:
	var min_d := 2.0 * radius
	contact_count = 0
	for k in pair_a.size():
		var i := pair_a[k]; var j := pair_b[k]
		var d := pos[i] - pos[j]
		var l := d.length()
		if l >= min_d or l < 1e-9:
			continue
		var wi := inv_mass[i]; var wj := inv_mass[j]
		var wsum := wi + wj
		if wsum == 0.0:
			continue
		contact_count += 1
		var nrm := d / l
		var pen := (min_d - l) * contact_relax
		pos[i] += nrm * (pen * wi / wsum)
		pos[j] -= nrm * (pen * wj / wsum)
		# friction: cancel tangential relative motion this substep
		var rel := (pos[i] - prev[i]) - (pos[j] - prev[j])
		var tang := rel - nrm * rel.dot(nrm)
		var lt := tang.length()
		if lt < 1e-12:
			continue
		var corr := tang
		if lt > mu_static * pen:
			corr = tang * minf(mu_kinetic * pen / lt, 1.0)
		pos[i] -= corr * (wi / wsum)
		pos[j] += corr * (wj / wsum)

func _solve_environment() -> void:
	var n := pos.size()
	var reach := post_radius + radius
	for i in n:
		if inv_mass[i] == 0.0:
			continue
		if floor_enabled and pos[i].y < floor_y + radius:
			var pen := floor_y + radius - pos[i].y
			pos[i].y = floor_y + radius
			var dx := pos[i] - prev[i]
			dx.y = 0.0
			var l := dx.length()
			if l > 1e-12:
				pos[i] -= dx if l < mu_static * pen else dx * minf(mu_kinetic * pen / l, 1.0)
		for c in posts:
			var cv: Vector2 = c
			var d := Vector2(pos[i].x - cv.x, pos[i].y - cv.y)
			var l2 := d.length()
			if l2 >= reach or l2 < 1e-9:
				continue
			var nrm := d / l2
			var pen2 := reach - l2
			pos[i].x += nrm.x * pen2
			pos[i].y += nrm.y * pen2
			# friction against the static post
			var rel := pos[i] - prev[i]
			var n3 := Vector3(nrm.x, nrm.y, 0.0)
			var tang := rel - n3 * rel.dot(n3)
			var lt := tang.length()
			if lt > 1e-12:
				pos[i] -= tang if lt < post_friction * pen2 else tang * minf(post_friction * (mu_kinetic / maxf(mu_static, 1e-6)) * pen2 / lt, 1.0)

# --- sliding pins ------------------------------------------------------------
## Add a ring at point c, threaded on the rope segment nearest to it.
func add_ring(c: Vector3) -> int:
	var best := INF
	var ba := -1
	for k in seg_a.size():
		var q := Geometry3D.get_closest_point_to_segment(c, pos[seg_a[k]], pos[seg_b[k]])
		var d := q.distance_squared_to(c)
		if d < best:
			best = d; ba = seg_a[k]
	if ba < 0:
		return -1
	var id := next_ring_id
	next_ring_id += 1
	rings.append({"id": id, "c": c, "a": ba, "active": true})
	return id

func remove_ring(id: int) -> void:
	for k in rings.size():
		if rings[k].id == id:
			rings.remove_at(k)
			return

func ring_index(id: int) -> int:
	for k in rings.size():
		if rings[k].id == id:
			return k
	return -1

func _solve_rings() -> void:
	for ring in rings:
		if not ring.active:
			continue
		var c: Vector3 = ring.c
		var a0: int = ring.a
		var r := rope_id[a0]
		var start: int = ropes[r].start
		var last: int = start + ropes[r].count - 1
		# the rope slides, so look a few segments either side for the closest one
		var best := INF
		var bk := -1
		var bt := 0.0
		for k in range(maxi(start, a0 - 3), mini(last - 1, a0 + 3) + 1):
			var p0 := pos[k]
			var p1 := pos[k + 1]
			var ab := p1 - p0
			var t := clampf((c - p0).dot(ab) / maxf(ab.length_squared(), 1e-12), 0.0, 1.0)
			var d := (p0 + ab * t).distance_squared_to(c)
			if d < best:
				best = d; bk = k; bt = t
		ring.a = bk
		# the end has slid out through the ring: it lets go
		if (bk == start and bt <= 0.0) or (bk == last - 1 and bt >= 1.0):
			if best > radius * radius * 0.25:
				ring.active = false
				continue
		var wa := inv_mass[bk]
		var wb := inv_mass[bk + 1]
		var denom := wa * (1.0 - bt) * (1.0 - bt) + wb * bt * bt
		if denom <= 0.0:
			continue
		var corr := c - (pos[bk] + (pos[bk + 1] - pos[bk]) * bt)
		var off := corr.length()
		if off <= ring_play:
			continue
		corr *= (off - ring_play) / off      # only push the rope back to the edge of the hole
		# A smooth ring only stops sideways motion: drop the part of the
		# correction along the rope, so beads can run through it. (Correcting
		# along the rope too made every bead that reached the ring stick there.)
		var tan := _rope_tangent(bk, bt, start, last)
		corr -= tan * corr.dot(tan)
		if corr.length_squared() < 1e-14:
			continue
		pos[bk] += corr * (wa * (1.0 - bt) / denom)
		pos[bk + 1] += corr * (wb * bt / denom)

## Direction of the rope at a point on segment (k, k+1), blended across beads
## so it doesn't jump when the closest point sits right on a bead.
func _rope_tangent(k: int, t: float, start: int, last: int) -> Vector3:
	var here := pos[k + 1] - pos[k]
	if t < 0.5 and k > start:
		here = here.lerp(pos[k] - pos[k - 1], 0.5 - t)
	elif t > 0.5 and k + 1 < last:
		here = here.lerp(pos[k + 2] - pos[k + 1], t - 0.5)
	return here.normalized()

## Cut the rope between particle i and i+1. Particle indices don't change,
## so pins and forces stay attached to the same bits of rope.
func cut_after(i: int) -> bool:
	var r := rope_id[i]
	var start: int = ropes[r].start
	var count: int = ropes[r].count
	if i < start or i >= start + count - 1:
		return false
	var seg := i - r
	seg_a.remove_at(seg); seg_b.remove_at(seg); seg_rest.remove_at(seg); seg_tension.remove_at(seg)
	ropes[r] = {"start": start, "count": i - start + 1}
	ropes.insert(r + 1, {"start": i + 1, "count": start + count - i - 1})
	for k in range(i + 1, pos.size()):
		rope_id[k] += 1
	if grab_index >= 0 and rope_id[grab_index] < 0:
		grab_index = -1
	return true

## Where a hand-held particle may actually go if asked to go to `target`.
## Pulling a point only loads the rope between it and the next held point on
## each side (or the rope's end). If that stretch of rope is at
## hold_max_tension, a move that would stretch it further is refused; easing
## off is always allowed. Each side is judged on its own, so a pin near the end
## (loaded strand one side, slack tail the other) is judged by the loaded
## strand, and tension trapped between two *other* pins doesn't block you.
func limited_move(i: int, target: Vector3) -> Vector3:
	var r := rope_id[i]
	if r >= rope_max.size() or rope_max[r] < hold_max_tension:
		return target
	var start: int = ropes[r].start
	var last: int = start + ropes[r].count - 1
	var d := target - pos[i]
	for side: int in [-1, 1]:
		var nb := i + side
		if nb < start or nb > last:
			continue
		# highest tension between i and the next held point (or the end) this way
		var span_max := 0.0
		var k := i
		while true:
			var a := mini(k, k + side)
			span_max = maxf(span_max, seg_tension[a - r])
			k += side
			if k <= start or k >= last or inv_mass[k] == 0.0:
				break
		if span_max >= hold_max_tension and d.dot(pos[i] - pos[nb]) > 0.0:
			hold_limited = true
			last_limited_step = step_count
			last_limited_index = i
			return pos[i]
	return target

## Held points (other than `except`) on rope r that sit where rope touches rope,
## i.e. pins inside or against a knot, which stop it from tightening.
func held_in_knot(r: int, except: int = -1) -> Array:
	var touching := {}
	var lim := (2.0 * radius * 1.1) ** 2
	for k in pair_a.size():
		var a := pair_a[k]; var b := pair_b[k]
		if pos[a].distance_squared_to(pos[b]) < lim:
			touching[a] = true; touching[b] = true
	var out := []
	var start: int = ropes[r].start
	for i in range(start, start + ropes[r].count):
		if inv_mass[i] != 0.0 or i == except:
			continue
		for k in range(i - 3, i + 4):
			if touching.has(k):
				out.append(i)
				break
	return out

## True if the strength limit acted within the last `within` steps.
func recently_limited(within := 20) -> bool:
	return step_count - last_limited_step <= within

## The particle carrying the most tension: where the rope would give first.
func max_tension_particle() -> int:
	var best := -1
	var bt := -1.0
	for c in seg_tension.size():
		if seg_tension[c] > bt:
			bt = seg_tension[c]; best = c
	if best < 0:
		return -1
	return seg_a[best]

## Tension at a particle = mean of its neighbouring segments.
func particle_tension(i: int) -> float:
	# segments are stored in particle order, skipping rope boundaries
	var r := rope_id[i]
	var seg_index := i - r   # one fewer segment than particles per rope
	var t := 0.0; var c := 0
	var start: int = ropes[r].start
	var count: int = ropes[r].count
	if i > start:
		t += seg_tension[seg_index - 1]; c += 1
	if i < start + count - 1:
		t += seg_tension[seg_index]; c += 1
	return t / maxf(c, 1)

func max_tension() -> float:
	var m := 0.0
	for t in seg_tension:
		m = maxf(m, t)
	return m
