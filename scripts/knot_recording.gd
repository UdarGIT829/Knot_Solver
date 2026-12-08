class_name KnotRecording
extends RefCounted
## Record / replay / optimise sandbox sessions.
##
## A recording is plain JSON: a header (the straight rope + simulation
## settings) and a list of input events, each tagged with the physics step it
## happened before. The simulation is deterministic, so replaying the inputs
## reproduces the session exactly.
##
## Event types ("t"):
##   dt {v}            time step from now on (slow-mo changes it)
##   cut {i}           cut the rope after particle i
##   mass {i, w}       inverse mass (0 = held in place: pins, mirrored ends)
##   force {i, v}      constant pull on particle i (N)
##   set {i, p}        move a held particle to p (pin drags, mirror drags)
##   grab {i}          grab particle i with the hand spring (-1 = let go)
##   target {p}        where the hand spring pulls the grabbed particle
##   posts {v}         list of post centres
##   param {k, v}      a simulation setting changed (friction, stiffness...)
##   ring_add {id, p}  thread a sliding pin (ring) on the rope at p
##   ring_move {id, p} move a ring
##   ring_remove {id}  take a ring off

const FORMAT := "knot-explainer-recording"
const PARAM_KEYS := ["mu_static", "mu_kinetic", "post_friction", "bend_stiffness", "damping", "floor_enabled", "floor_y", "gravity"]
const SIM_KEYS := ["spacing", "radius", "particle_mass", "stiffness_ea", "substeps", "contact_relax", "max_move_frac", "grab_stiffness", "post_radius"]

# ---------------------------------------------------------------------------
# JSON helpers
# ---------------------------------------------------------------------------
static func v3(v: Vector3) -> Array:
	return [v.x, v.y, v.z]

static func to_v3(a: Array) -> Vector3:
	return Vector3(a[0], a[1], a[2])

static func _jsonable(v: Variant) -> Variant:
	if v is Vector3:
		return v3(v)
	return v

static func header(sim: RopeSim, from: Vector3, to: Vector3, dt: float) -> Dictionary:
	var s := {}
	for k in SIM_KEYS + PARAM_KEYS:
		s[k] = _jsonable(sim.get(k))
	return {"format": FORMAT, "version": 1, "rope": {"from": v3(from), "to": v3(to)}, "sim": s, "dt": dt, "frames": 0, "events": []}

static func make_sim(rec: Dictionary) -> RopeSim:
	var sim := RopeSim.new()
	var s: Dictionary = rec.sim
	for k in s:
		sim.set(k, to_v3(s[k]) if k == "gravity" else s[k])
	sim.substeps = int(s.substeps)
	sim.add_rope(PackedVector3Array([to_v3(rec.rope.from), to_v3(rec.rope.to)]))
	return sim

# ---------------------------------------------------------------------------
# Recorder: diff the controllable state before every physics step
# ---------------------------------------------------------------------------
class Recorder:
	var rec: Dictionary
	var frame := 0
	var _last := {}

	func begin(sim: RopeSim, from: Vector3, to: Vector3, dt: float) -> void:
		rec = KnotRecording.header(sim, from, to, dt)
		frame = 0
		_last = _snapshot(sim, dt)

	func _snapshot(sim: RopeSim, dt: float) -> Dictionary:
		var kin := {}
		for i in sim.inv_mass.size():
			if sim.inv_mass[i] == 0.0:
				kin[i] = sim.pos[i]
		var params := {}
		for k in KnotRecording.PARAM_KEYS:
			params[k] = sim.get(k)
		var starts := []
		for r in sim.ropes:
			starts.append(r.start)
		var rings := {}
		for rg in sim.rings:
			rings[rg.id] = rg.c
		return {"rings": rings, "w": sim.inv_mass.duplicate(), "f": sim.force.duplicate(), "kin": kin,
			"grab": sim.grab_index, "target": sim.grab_target, "posts": sim.posts.duplicate(),
			"params": params, "starts": starts, "dt": dt}

	## Call right before each sim.step(dt) while recording.
	func capture(sim: RopeSim, dt: float) -> void:
		var now := _snapshot(sim, dt)
		var ev: Array = rec.events
		var f := frame
		if now.dt != _last.dt:
			ev.append({"f": f, "t": "dt", "v": dt})
		for s in now.starts:
			if not _last.starts.has(s):
				ev.append({"f": f, "t": "cut", "i": s - 1})
		for id in _last.rings:
			if not now.rings.has(id):
				ev.append({"f": f, "t": "ring_remove", "id": id})
		for id in now.rings:
			if not _last.rings.has(id):
				ev.append({"f": f, "t": "ring_add", "id": id, "p": KnotRecording.v3(now.rings[id])})
			elif _last.rings[id] != now.rings[id]:
				ev.append({"f": f, "t": "ring_move", "id": id, "p": KnotRecording.v3(now.rings[id])})
		var w: PackedFloat32Array = now.w
		var w0: PackedFloat32Array = _last.w
		for i in w.size():
			if w[i] != w0[i]:
				ev.append({"f": f, "t": "mass", "i": i, "w": w[i]})
		var fo: PackedVector3Array = now.f
		var fo0: PackedVector3Array = _last.f
		for i in fo.size():
			if fo[i] != fo0[i]:
				ev.append({"f": f, "t": "force", "i": i, "v": KnotRecording.v3(fo[i])})
		for i in now.kin:
			if not _last.kin.has(i) or _last.kin[i] != now.kin[i]:
				ev.append({"f": f, "t": "set", "i": i, "p": KnotRecording.v3(now.kin[i])})
		if now.grab != _last.grab:
			ev.append({"f": f, "t": "grab", "i": now.grab})
		if now.grab >= 0 and (now.target != _last.target or now.grab != _last.grab):
			ev.append({"f": f, "t": "target", "p": KnotRecording.v3(now.target)})
		if now.posts != _last.posts:
			var pv := []
			for c in now.posts:
				pv.append([c.x, c.y])
			ev.append({"f": f, "t": "posts", "v": pv})
		for k in now.params:
			if now.params[k] != _last.params[k]:
				ev.append({"f": f, "t": "param", "k": k, "v": KnotRecording._jsonable(now.params[k])})
		_last = now
		frame += 1
		rec.frames = frame

# ---------------------------------------------------------------------------
# Player: feed a recording into a simulation step by step
# ---------------------------------------------------------------------------
class Player:
	var rec: Dictionary
	var frame := 0
	var dt := 1.0 / 60.0
	var total := 0
	var _by_frame := {}

	func _init(r: Dictionary) -> void:
		rec = r
		dt = r.get("dt", 1.0 / 60.0)
		total = int(r.frames)
		for e in r.events:
			var f := int(e.f)
			if not _by_frame.has(f):
				_by_frame[f] = []
			_by_frame[f].append(e)

	func done() -> bool:
		return frame >= total

	func step(sim: RopeSim) -> void:
		for e in _by_frame.get(frame, []):
			KnotRecording.apply_event(sim, e, self)
		sim.step(dt)
		frame += 1

static func apply_event(sim: RopeSim, e: Dictionary, player: Player) -> void:
	match e.t:
		"dt": player.dt = e.v
		"cut": sim.cut_after(int(e.i))
		"mass":
			var i := int(e.i)
			sim.inv_mass[i] = e.w
			if e.w == 0.0:
				sim.vel[i] = Vector3.ZERO
		"force": sim.force[int(e.i)] = to_v3(e.v)
		"set":
			var i := int(e.i)
			var p := to_v3(e.p)
			sim.pos[i] = p; sim.prev[i] = p
		"grab": sim.grab_index = int(e.i)
		"target": sim.grab_target = to_v3(e.p)
		"posts":
			var ps: Array = []
			for c in e.v:
				ps.append(Vector2(c[0], c[1]))
			sim.posts = ps
		"param": sim.set(e.k, to_v3(e.v) if e.k == "gravity" else e.v)
		"ring_add":
			sim.next_ring_id = int(e.id)
			sim.add_ring(to_v3(e.p))
		"ring_move":
			var k := sim.ring_index(int(e.id))
			if k >= 0:
				sim.rings[k].c = to_v3(e.p)
		"ring_remove": sim.remove_ring(int(e.id))

## Replay a whole recording off-screen, then let it settle. Returns the sim.
static func replay(rec: Dictionary, settle := 90) -> RopeSim:
	var sim := make_sim(rec)
	var pl := Player.new(rec)
	while not pl.done():
		pl.step(sim)
	for k in settle:
		sim.step(pl.dt)
	return sim

## The knot(s) in a simulation, as one comparable string.
static func knot_signature(sim: RopeSim) -> String:
	var names := []
	for r in sim.ropes:
		var res := KnotID.identify_rope(sim.pos.slice(r.start, r.start + r.count))
		names.append(res.get("name", "") if res.get("ok", false) and res.get("name", "") != "" else "unrecognised")
	return " | ".join(names)

# ---------------------------------------------------------------------------
# Optimiser
# ---------------------------------------------------------------------------
const IDLE_KEEP := 12          # longest pause kept between actions (frames)
const HAND_SPEED := 0.9        # m/s for retimed hand movements (fast, but no pass-through)
const SETTLE := 90

static func stats(rec: Dictionary) -> Dictionary:
	var path := 0.0
	var last := {}
	var moves := 0
	for e in rec.events:
		if e.t == "set" or e.t == "target":
			moves += 1
			var key := ("s%d" % int(e.i)) if e.t == "set" else "target"
			var p := to_v3(e.p)
			if last.has(key):
				path += (p - last[key]).length()
			last[key] = p
	return {"seconds": float(rec.frames) * float(rec.get("dt", 1.0 / 60.0)), "events": rec.events.size(), "hand_path": path, "moves": moves}

## Rebuild the recording with idle time trimmed. Hand movements keep every
## recorded position (world coordinates, so camera angle never matters):
##   eps = 0  -> same path, replayed at a steady HAND_SPEED
##   eps < 0  -> same path, original timing
## (eps > 0 would thin the path to keyframes; the optimiser doesn't use that,
##  because over/under depends on exactly where the end passes.)
static func simplify(rec: Dictionary, eps: float) -> Dictionary:
	var total := int(rec.frames)
	var frames := []
	frames.resize(total)
	for f in total:
		frames[f] = []
	for e in rec.events:
		frames[int(e.f)].append(e)
	var out := []
	var runs := []      # [start, end) output frames of each hand movement
	var of := 0
	var f := 0
	var step_len := HAND_SPEED * float(rec.get("dt", 1.0 / 60.0))
	while f < total:
		var evs: Array = frames[f]
		if evs.is_empty():
			var g := f
			while g < total and (frames[g] as Array).is_empty():
				g += 1
			of += mini(g - f, IDLE_KEEP if g < total else SETTLE)
			f = g
			continue
		if not _all_motion(evs):
			for e in evs:
				var c: Dictionary = e.duplicate(); c.f = of; out.append(c)
			of += 1; f += 1
			continue
		# a run of hand movement (small gaps allowed)
		var samples := []
		var g := f
		while g < total:
			if not (frames[g] as Array).is_empty() and _all_motion(frames[g]):
				samples.append(frames[g]); g += 1
			elif (frames[g] as Array).is_empty():
				var h := g
				while h < total and (frames[h] as Array).is_empty():
					h += 1
				if h - g <= 3 and h < total and _all_motion(frames[h]):
					g = h
				else:
					break
			else:
				break
		var run_start := of
		if eps < 0.0:
			# verbatim: same positions, same timing, just shifted in time
			for k in range(f, g):
				for e in frames[k]:
					var c: Dictionary = e.duplicate(); c.f = of + (k - f); out.append(c)
			of += g - f
		else:
			of = _emit_run(samples, eps, step_len, of, out)
		runs.append([run_start, of])
		f = g
	var r2 := rec.duplicate(true)
	r2.events = out
	r2.frames = of
	r2["runs"] = runs
	return r2

static func _all_motion(evs: Array) -> bool:
	for e in evs:
		if e.t != "set" and e.t != "target":
			return false
	return true

static func _emit_run(samples: Array, eps: float, step_len: float, of: int, out: Array) -> int:
	# per key: value at every sample inside its active span (carry forward = unchanged)
	var keys := {}
	for s in samples.size():
		for e in samples[s]:
			var key := ("s%d" % int(e.i)) if e.t == "set" else "target"
			if not keys.has(key):
				keys[key] = {"first": s, "last": s, "vals": {}, "i": int(e.get("i", -1))}
			keys[key].last = s
			keys[key].vals[s] = to_v3(e.p)
	var series := {}
	for key in keys:
		var k: Dictionary = keys[key]
		var arr := []
		var cur: Vector3 = k.vals[k.first]
		for s in range(k.first, k.last + 1):
			if k.vals.has(s):
				cur = k.vals[s]
			arr.append(cur)
		series[key] = arr
	# keyframes: union of each key's simplified path (plus its start and end)
	var kf := {}
	for key in keys:
		var k: Dictionary = keys[key]
		for idx in _rdp(series[key], eps):
			kf[k.first + idx] = true
	var kfs := kf.keys()
	kfs.sort()
	var value_at := func(key: String, s: int) -> Variant:
		var k: Dictionary = keys[key]
		if s < k.first or s > k.last:
			return null
		return series[key][s - k.first]
	# first keyframe
	for key in keys:
		var v = value_at.call(key, kfs[0])
		if v != null:
			out.append(_ev(key, keys[key].i, v, of))
	of += 1
	for n in range(1, kfs.size()):
		var a: int = kfs[n - 1]
		var b: int = kfs[n]
		var dmax := 0.0
		for key in keys:
			var va = value_at.call(key, a)
			var vb = value_at.call(key, b)
			if va != null and vb != null:
				dmax = maxf(dmax, (vb as Vector3).distance_to(va))
		var steps := maxi(1, ceili(dmax / step_len))
		for d in range(1, steps + 1):
			var t := float(d) / steps
			for key in keys:
				var va = value_at.call(key, a)
				var vb = value_at.call(key, b)
				if vb == null:
					continue
				if va == null:
					if d == steps:
						out.append(_ev(key, keys[key].i, vb, of))   # key starts here
					continue
				out.append(_ev(key, keys[key].i, (va as Vector3).lerp(vb, t), of))
			of += 1
	return of

static func _ev(key: String, i: int, p: Vector3, f: int) -> Dictionary:
	if key == "target":
		return {"f": f, "t": "target", "p": v3(p)}
	return {"f": f, "t": "set", "i": i, "p": v3(p)}

## Ramer-Douglas-Peucker on a polyline; returns kept indices (always first and last).
static func _rdp(pts: Array, eps: float) -> Array:
	var n := pts.size()
	if n <= 2 or eps <= 0.0:
		return range(n)
	var keep := {0: true, n - 1: true}
	var stack := [[0, n - 1]]
	while not stack.is_empty():
		var seg: Array = stack.pop_back()
		var a: Vector3 = pts[seg[0]]
		var b: Vector3 = pts[seg[1]]
		var best := -1.0
		var bi := -1
		for i in range(seg[0] + 1, seg[1]):
			var d := Geometry3D.get_closest_point_to_segment(pts[i], a, b).distance_to(pts[i])
			if d > best:
				best = d; bi = i
		if best > eps:
			keep[bi] = true
			stack.append([seg[0], bi]); stack.append([bi, seg[1]])
	var out := keep.keys()
	out.sort()
	return out

## Remove one hand movement (output frames [a, b)) and shift later events back.
static func drop_run(rec: Dictionary, run_index: int) -> Dictionary:
	var runs: Array = rec.runs
	var a: int = runs[run_index][0]
	var b: int = runs[run_index][1]
	var r2 := rec.duplicate(true)
	var out := []
	for e in rec.events:
		var f := int(e.f)
		if f >= a and f < b:
			continue
		var c: Dictionary = e.duplicate()
		if f >= b:
			c.f = f - (b - a)
		out.append(c)
	r2.events = out
	r2.frames = int(rec.frames) - (b - a)
	var nr := []
	for k in runs.size():
		if k == run_index:
			continue
		var s: int = runs[k][0]; var t: int = runs[k][1]
		if s >= b:
			s -= (b - a); t -= (b - a)
		nr.append([s, t])
	r2.runs = nr
	return r2

## Full optimisation. `report` is called with progress strings (from a thread:
## use call_deferred inside it). Returns {ok, rec, target, before, after, notes}.
static func optimize(rec: Dictionary, report: Callable, budget_s := 120.0) -> Dictionary:
	var t0 := Time.get_ticks_msec()
	report.call("Replaying your original to see which knot it makes…")
	var target := knot_signature(replay(rec))
	var notes := []
	if target.begins_with("no knot") and not target.contains("|"):
		return {"ok": false, "target": target, "notes": ["Your recording doesn't end with a knot in the rope, so there's nothing to preserve. Tie one first."], "before": stats(rec)}
	if target.contains("unrecognised"):
		return {"ok": false, "target": target, "notes": ["The knot at the end wasn't recognised, so there's no way to check a simplified version against it. Try pulling it tighter before stopping."], "before": stats(rec)}
	var best: Dictionary = {}
	for attempt in [[0.0, "Pauses trimmed; your hand paths kept exactly, replayed at a steady pace."],
			[-1.0, "Pauses trimmed; your hand paths kept exactly, with your original timing (a steady pace changed the knot)."]]:
		report.call("Trimming pauses and replaying your exact moves%s…" % ("" if attempt[0] == 0.0 else " at your own pace"))
		var cand := simplify(rec, attempt[0])
		var got := knot_signature(replay(cand))
		if got == target:
			best = cand
			notes.append(attempt[1])
			break
		notes.append("A steady pace changed the result (%s), so it was dropped." % got if attempt[0] == 0.0 else "Even trimming pauses changed the result (%s)." % got)
	if best.is_empty():
		return {"ok": false, "target": target, "notes": notes, "before": stats(rec)}
	# try deleting whole movements that turn out not to matter
	var k := 0
	var removed := 0
	while k < (best.runs as Array).size():
		if (Time.get_ticks_msec() - t0) / 1000.0 > budget_s:
			notes.append("Stopped looking for removable movements (time budget).")
			break
		report.call("Checking whether movement %d of %d is needed…" % [k + 1 + removed, (best.runs as Array).size() + removed])
		var cand := drop_run(best, k)
		if knot_signature(replay(cand)) == target:
			best = cand
			removed += 1
		else:
			k += 1
	if removed > 0:
		notes.append("Removed %d movement(s) that didn't affect the knot." % removed)
	best.erase("runs")
	best["optimized_from"] = {"seconds": stats(rec).seconds, "knot": target}
	return {"ok": true, "rec": best, "target": target, "before": stats(rec), "after": stats(best), "notes": notes}
