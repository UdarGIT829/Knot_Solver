class_name KnotID
extends RefCounted
## Identifies the knot tied in a rope by computing its Jones polynomial.
##
## 1. Close the open rope: extend both ends straight out, then join them with
##    an arc that passes over everything (far away, so it adds no knotting).
## 2. Project onto a plane (several directions; keep the one with fewest
##    crossings) and record each crossing: which strand is on top, and its sign.
## 3. Simplify with Reidemeister moves I and II (remove kinks and overlaps).
## 4. Kauffman bracket state sum -> Jones polynomial V(t) -> table lookup.
## Polynomials are Dictionaries {exponent: coefficient}.

const MAX_CROSSINGS := 16      # 2^16 states is about the limit for GDScript

# ---------------------------------------------------------------------------
# public API
# ---------------------------------------------------------------------------
## Returns {ok, crossings, poly, name, detail}
static func identify_rope(points: PackedVector3Array, closed := false) -> Dictionary:
	# Look from many directions and take a majority vote. (Trusting the single
	# view with the fewest crossings was fragile: a tight knot seen nearly
	# edge-on can hide a crossing, and that view then "wins" as an unknot.)
	var views := []
	for k in VIEWS:
		views.append(identify_view(points, k, closed))
	return combine_views(views)

## One viewpoint's vote (k = 0..VIEWS-1). Cheap enough to do one per frame.
static func identify_view(points: PackedVector3Array, k: int, closed := false) -> Dictionary:
	var y := 1.0 - 2.0 * (k + 0.5) / VIEWS
	var r := sqrt(maxf(0.0, 1.0 - y * y))
	var v := Vector3(cos(k * 2.39996) * r, y, sin(k * 2.39996) * r)
	var g := simplify(gauss_code(points, v, closed))
	var n: int = g.passes.size() / 2
	if n > MAX_CROSSINGS:
		return {}
	var poly := jones(g)
	return {"key": poly_key(poly), "n": n, "poly": poly}

static func combine_views(views: Array) -> Dictionary:
	var votes := {}
	var best_for := {}
	var tried := 0
	for vw in views:
		if vw.is_empty():
			continue
		tried += 1
		votes[vw.key] = votes.get(vw.key, 0) + 1
		if not best_for.has(vw.key) or vw.n < best_for[vw.key].n:
			best_for[vw.key] = vw
	if tried == 0:
		return {"ok": false, "crossings": -1, "name": "", "detail": "too tangled to identify. Pull it tighter."}
	var win := ""
	for key in votes:
		if win == "" or votes[key] > votes[win]:
			win = key
	var poly: Dictionary = best_for[win].poly
	return {"ok": true, "crossings": best_for[win].n, "poly": poly, "name": lookup(poly), "detail": poly_to_string(poly),
		"agreement": float(votes[win]) / tried}

const VIEWS := 11     # spread evenly over the sphere (golden-angle spiral)

# ---------------------------------------------------------------------------
# 1+2. closure, projection, crossings
# ---------------------------------------------------------------------------
## Gauss code: {passes: [{c: crossing id, over: bool}], sign: {id: +1/-1}}
static func gauss_code(pts_in: PackedVector3Array, view: Vector3, closed: bool) -> Dictionary:
	var e1 := view.cross(Vector3.UP if absf(view.y) < 0.9 else Vector3.RIGHT).normalized()
	var e2 := view.cross(e1).normalized()
	# work in projected coords: x,y on the plane, z = depth toward the viewer
	var pts := PackedVector3Array()
	for p in pts_in:
		pts.append(Vector3(p.dot(e1), p.dot(e2), p.dot(view)))
	if not closed:
		pts = _close(pts)
	var n := pts.size()
	# uniform grid over segments for fast intersection tests
	var lo := Vector2(INF, INF)
	var hi := Vector2(-INF, -INF)
	for p in pts:
		lo = lo.min(Vector2(p.x, p.y)); hi = hi.max(Vector2(p.x, p.y))
	var cell := maxf((hi - lo).length() / 60.0, 0.05)
	var grid := {}
	for i in n:
		var a := Vector2(pts[i].x, pts[i].y)
		var b := Vector2(pts[(i + 1) % n].x, pts[(i + 1) % n].y)
		var c0 := Vector2i(floori(minf(a.x, b.x) / cell), floori(minf(a.y, b.y) / cell))
		var c1 := Vector2i(floori(maxf(a.x, b.x) / cell), floori(maxf(a.y, b.y) / cell))
		for cx in range(c0.x, c1.x + 1):
			for cy in range(c0.y, c1.y + 1):
				var key := Vector2i(cx, cy)
				if grid.has(key):
					grid[key].append(i)
				else:
					grid[key] = [i]
	var found := {}
	var events := []   # [curve position, crossing id, over]
	var signs := {}
	var cid := 0
	for key in grid:
		var segs: Array = grid[key]
		for x in segs.size():
			for y in range(x + 1, segs.size()):
				var i: int = mini(segs[x], segs[y])
				var j: int = maxi(segs[x], segs[y])
				if j - i <= 1 or (i == 0 and j == n - 1):
					continue
				var pk := i * n + j
				if found.has(pk):
					continue
				var a1 := Vector2(pts[i].x, pts[i].y); var a2 := Vector2(pts[(i + 1) % n].x, pts[(i + 1) % n].y)
				var b1 := Vector2(pts[j].x, pts[j].y); var b2 := Vector2(pts[(j + 1) % n].x, pts[(j + 1) % n].y)
				var hit = Geometry2D.segment_intersects_segment(a1, a2, b1, b2)
				if hit == null:
					continue
				found[pk] = true
				var ta := (hit as Vector2).distance_to(a1) / maxf(a1.distance_to(a2), 1e-9)
				var tb := (hit as Vector2).distance_to(b1) / maxf(b1.distance_to(b2), 1e-9)
				var za := lerpf(pts[i].z, pts[(i + 1) % n].z, ta)
				var zb := lerpf(pts[j].z, pts[(j + 1) % n].z, tb)
				var a_over := za > zb
				var va := a2 - a1
				var vb := b2 - b1
				var over_v := va if a_over else vb
				var under_v := vb if a_over else va
				# right-handed (positive) crossing: over strand rotates counter-clockwise onto under strand
				signs[cid] = 1 if over_v.cross(under_v) > 0.0 else -1
				events.append([i + ta, cid, a_over])
				events.append([j + tb, cid, not a_over])
				cid += 1
	events.sort_custom(func(p, q) -> bool: return p[0] < q[0])
	var passes := []
	for e in events:
		passes.append({"c": e[1], "over": e[2]})
	return {"passes": passes, "sign": signs}

## Extend both ends outward, then join them around the outside, on top of everything.
static func _close(pts: PackedVector3Array) -> PackedVector3Array:
	var n := pts.size()
	var centre := Vector3.ZERO
	for p in pts:
		centre += p
	centre /= n
	var rad := 0.0
	for p in pts:
		rad = maxf(rad, Vector2(p.x - centre.x, p.y - centre.y).length())
	var top := -INF
	for p in pts:
		top = maxf(top, p.z)
	var k := mini(4, n - 1)
	var t_end := (pts[n - 1] - pts[n - 1 - k]).normalized()
	var t_start := (pts[0] - pts[k]).normalized()
	var far := rad * 3.0 + 1.0
	var out := PackedVector3Array()
	var s_far := pts[0] + t_start * far
	var e_far := pts[n - 1] + t_end * far
	out.append(s_far)
	out.append_array(pts)
	out.append(e_far)
	# around a big circle, well above everything
	var big := rad * 6.0 + far * 2.0
	var ang_e := atan2(e_far.y - centre.y, e_far.x - centre.x)
	var ang_s := atan2(s_far.y - centre.y, s_far.x - centre.x)
	var lift := top + far + 1.0
	out.append(Vector3(centre.x + cos(ang_e) * big, centre.y + sin(ang_e) * big, lift))
	var sweep := fposmod(ang_s - ang_e, TAU)
	for k2 in range(1, 16):
		var a := ang_e + sweep * k2 / 16.0
		out.append(Vector3(centre.x + cos(a) * big, centre.y + sin(a) * big, lift))
	out.append(Vector3(centre.x + cos(ang_s) * big, centre.y + sin(ang_s) * big, lift))
	return out

# ---------------------------------------------------------------------------
# 3. Reidemeister simplification on the Gauss code
# ---------------------------------------------------------------------------
static func simplify(g: Dictionary) -> Dictionary:
	var passes: Array = g.passes.duplicate()
	var changed := true
	while changed and passes.size() > 0:
		changed = false
		var m := passes.size()
		# R1: a crossing whose two passes are neighbours (a kink)
		for k in m:
			if passes[k].c == passes[(k + 1) % m].c:
				var c: int = passes[k].c
				passes = passes.filter(func(p) -> bool: return p.c != c)
				changed = true
				break
		if changed:
			continue
		# R2: crossings c1, c2 that appear side by side twice, one strand over both times
		var pairs := {}
		for k in m:
			var p: Dictionary = passes[k]
			var q: Dictionary = passes[(k + 1) % m]
			if p.c == q.c or p.over != q.over:
				continue
			var key := Vector2i(mini(p.c, q.c), maxi(p.c, q.c))
			if pairs.has(key) and pairs[key] != p.over:
				var c1 := key.x; var c2 := key.y
				passes = passes.filter(func(pp) -> bool: return pp.c != c1 and pp.c != c2)
				changed = true
				break
			pairs[key] = p.over
	return {"passes": passes, "sign": g.sign}

# ---------------------------------------------------------------------------
# 4. Kauffman bracket -> Jones polynomial
# ---------------------------------------------------------------------------
static func jones(g: Dictionary) -> Dictionary:
	var passes: Array = g.passes
	var m := passes.size()
	if m == 0:
		return {0: 1}
	# edge k runs from pass k to pass k+1. Build PD code X[a,b,c,d]:
	# a = under incoming, c = under outgoing, b/d = over strand (counter-clockwise order)
	var under_at := {}
	var over_at := {}
	for k in m:
		if passes[k].over:
			over_at[passes[k].c] = k
		else:
			under_at[passes[k].c] = k
	var pd := []
	var writhe := 0
	for c in under_at:
		var u: int = under_at[c]
		var o: int = over_at[c]
		var a := (u - 1 + m) % m
		var cc := u
		var o_in := (o - 1 + m) % m
		var o_out := o
		var sgn: int = g.sign[c]
		writhe += sgn
		if sgn > 0:
			pd.append([a, o_out, cc, o_in])
		else:
			pd.append([a, o_in, cc, o_out])
	var n := pd.size()
	# state sum: count states by (#A - #B, loops)
	var tally := {}
	var parent := PackedInt32Array(); parent.resize(m)
	for state in (1 << n):
		for e in m:
			parent[e] = e
		var na := 0
		for k in n:
			var x: Array = pd[k]
			if (state >> k) & 1 == 0:
				na += 1
				_union(parent, x[0], x[1]); _union(parent, x[2], x[3])
			else:
				_union(parent, x[0], x[3]); _union(parent, x[1], x[2])
		var loops := 0
		for e in m:
			if _find(parent, e) == e:
				loops += 1
		var key := Vector2i(na - (n - na), loops)
		tally[key] = tally.get(key, 0) + 1
	# <D> = sum A^(a-b) * d^(loops-1), d = -A^2 - A^-2
	var bracket := {}
	var dpow := [{0: 1}]
	for key in tally:
		var loops: int = key.y
		while dpow.size() < loops:
			dpow.append(poly_mul(dpow[dpow.size() - 1], {2: -1, -2: -1}))
		var term := poly_mul({key.x: tally[key]}, dpow[loops - 1])
		bracket = poly_add(bracket, term)
	# V(t) = (-A^3)^(-w) <D>,  t = A^-4
	var f := poly_mul(bracket, {-3 * writhe: (1 if writhe % 2 == 0 else -1)})
	var v := {}
	for e in f:
		if f[e] == 0:
			continue
		if posmod(e, 4) != 0:
			return {}   # not a knot (shouldn't happen for one closed rope)
		v[-e / 4] = f[e]
	return v

static func _find(parent: PackedInt32Array, x: int) -> int:
	while parent[x] != x:
		parent[x] = parent[parent[x]]
		x = parent[x]
	return x

static func _union(parent: PackedInt32Array, a: int, b: int) -> void:
	var ra := _find(parent, a); var rb := _find(parent, b)
	if ra != rb:
		parent[ra] = rb

# ---------------------------------------------------------------------------
# Laurent polynomial helpers and the lookup table
# ---------------------------------------------------------------------------
static func poly_mul(p: Dictionary, q: Dictionary) -> Dictionary:
	var r := {}
	for a in p:
		for b in q:
			r[a + b] = r.get(a + b, 0) + p[a] * q[b]
	return _clean(r)

static func poly_add(p: Dictionary, q: Dictionary) -> Dictionary:
	var r := p.duplicate()
	for b in q:
		r[b] = r.get(b, 0) + q[b]
	return _clean(r)

static func mirror(p: Dictionary) -> Dictionary:
	var r := {}
	for e in p:
		r[-e] = p[e]
	return r

static func _clean(p: Dictionary) -> Dictionary:
	var r := {}
	for e in p:
		if p[e] != 0:
			r[e] = p[e]
	return r

static func poly_key(p: Dictionary) -> String:
	var ks := p.keys()
	ks.sort()
	var s := ""
	for k in ks:
		s += "%d:%d," % [k, p[k]]
	return s

static func poly_to_string(p: Dictionary) -> String:
	if p.is_empty():
		return "0"
	var ks := p.keys()
	ks.sort()
	var s := ""
	for k in ks:
		var c: int = p[k]
		var sign := " - " if c < 0 else (" + " if s != "" else "")
		if c < 0 and s == "":
			sign = "-"
		var mag := absi(c)
		var coef := "" if (mag == 1 and k != 0) else str(mag)
		var tp := "" if k == 0 else ("t" if k == 1 else "t^%d" % k)
		s += sign + coef + tp
	return "V(t) = " + s

static var _table := {}

static func lookup(p: Dictionary) -> String:
	if _table.is_empty():
		_build_table()
	return _table.get(poly_key(p), "")

static func _build_table() -> void:
	var unknot := {0: 1}
	var r3 := {1: 1, 3: 1, 4: -1}                      # right-handed trefoil
	var l3 := mirror(r3)
	var f8 := {-2: 1, -1: -1, 0: 1, 1: -1, 2: 1}        # figure-eight (its own mirror image)
	var r5 := {2: 1, 4: 1, 5: -1, 6: 1, 7: -1}          # cinquefoil = torus knot T(2,5)
	var add := func(poly: Dictionary, name: String) -> void: _table[poly_key(poly)] = name
	add.call(unknot, "no knot (unknot)")
	add.call(r3, "overhand knot: trefoil, right-handed")
	add.call(l3, "overhand knot: trefoil, left-handed")
	add.call(f8, "figure-eight knot")
	add.call(r5, "cinquefoil (5₁), right-handed")
	add.call(mirror(r5), "cinquefoil (5₁), left-handed")
	add.call(poly_mul(r3, r3), "granny knot: two right-handed overhands (trefoil # trefoil)")
	add.call(poly_mul(l3, l3), "granny knot: two left-handed overhands (trefoil # trefoil)")
	add.call(poly_mul(r3, l3), "square (reef) knot: overhand + mirror overhand (trefoil # mirror trefoil)")
	add.call(poly_mul(r3, f8), "overhand + figure-eight (right trefoil # figure-eight)")
	add.call(poly_mul(l3, f8), "overhand + figure-eight (left trefoil # figure-eight)")
	add.call(poly_mul(f8, f8), "two figure-eights (figure-eight # figure-eight)")
	add.call(poly_mul(poly_mul(r3, r3), r3), "three right-handed overhands")
	add.call(poly_mul(poly_mul(l3, l3), l3), "three left-handed overhands")
	add.call(poly_mul(poly_mul(r3, r3), l3), "three overhands (two right, one left)")
	add.call(poly_mul(poly_mul(r3, l3), l3), "three overhands (one right, two left)")
