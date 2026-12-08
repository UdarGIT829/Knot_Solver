class_name KnotShapes
extends RefCounted
## Loose, untightened knot paths. Each function returns an Array of
## PackedVector3Array (one per rope). Crossings are separated in z so the
## simulation starts with no overlap; pulling the ends then tightens them.

const SAMPLES := 600

static func trefoil_closed(scale := 0.3) -> PackedVector3Array:
	var pts := PackedVector3Array()
	for k in SAMPLES + 1:
		var t := TAU * k / SAMPLES
		pts.append(Vector3(sin(t) + 2.0 * sin(2.0 * t), cos(t) - 2.0 * cos(2.0 * t), -sin(3.0 * t)) * scale)
	return pts

static func figure_eight_closed(scale := 0.3) -> PackedVector3Array:
	var pts := PackedVector3Array()
	for k in SAMPLES + 1:
		var t := TAU * k / SAMPLES
		var r := 2.0 + cos(2.0 * t)
		pts.append(Vector3(r * cos(3.0 * t), r * sin(3.0 * t), sin(4.0 * t)) * scale)
	return pts

## Cut a closed knot open at its outermost point and add leads that head
## outward (diverging), so the two loose ends never cross each other.
static func open_up(closed: PackedVector3Array, gap_frac := 0.045, lead := 1.2) -> PackedVector3Array:
	var n := closed.size() - 1
	var best := 0
	var best_r := -1.0
	for i in n:
		var r := Vector2(closed[i].x, closed[i].y).length()
		if r > best_r:
			best_r = r; best = i
	var cut := closed[best]
	var gap := int(n * gap_frac)
	var body := PackedVector3Array()
	for k in range(gap, n - gap + 1):
		body.append(closed[(best + k) % n])
	var u := Vector3(cut.x, cut.y, 0).normalized()
	var perp := Vector3(-u.y, u.x, 0)
	var out := PackedVector3Array()
	var start_lead := _lead(body[0], body[0] - body[3], u, perp, lead)
	start_lead.reverse()
	out.append_array(start_lead.slice(0, start_lead.size() - 1))
	out.append_array(body)
	var end_lead := _lead(body[body.size() - 1], body[body.size() - 1] - body[body.size() - 4], u, perp, lead)
	out.append_array(end_lead.slice(1))
	return out

## A smooth lead leaving point p (current heading `heading`), bending round to
## point outward from the knot and slightly away from the other lead.
static func _lead(p: Vector3, heading: Vector3, u: Vector3, perp: Vector3, length: float) -> PackedVector3Array:
	var side := signf(perp.dot(heading))
	var dir := (u - perp * side * 0.5).normalized()   # tilt away from the other lead
	var h := heading.normalized()
	var c1 := p + (h * 0.3 + dir * 0.7).normalized() * 0.12
	var c2 := p + dir * 0.4
	var end := c2 + dir * length
	var pts := PackedVector3Array()
	for k in 25:
		var t := k / 24.0
		pts.append(_bez(p, c1, c2, end, t))
	return pts

static func _bez(p0: Vector3, p1: Vector3, p2: Vector3, p3: Vector3, t: float) -> Vector3:
	var u := 1.0 - t
	return p0 * u * u * u + p1 * 3.0 * u * u * t + p2 * 3.0 * u * t * t + p3 * t * t * t

static func overhand() -> Array:
	return [smooth(open_up(trefoil_closed(0.21)), 2)]

static func figure_eight() -> Array:
	return [smooth(open_up(figure_eight_closed(0.2)), 2)]

## Several overhand knots tied one after another in a single rope, running
## left to right along x. mirrors[k] = true makes knot k the mirror image.
## [false, true] = square knot (trefoil # mirror trefoil),
## [false, false] = granny knot (trefoil # trefoil).
static func knot_chain(mirrors: Array, gap := 1.5, tail := 1.0) -> PackedVector3Array:
	var closed := trefoil_closed(0.21)
	var n := closed.size() - 1
	# rotate so the outermost point sits at the bottom
	var best := 0
	var best_r := -1.0
	for i in n:
		var r := Vector2(closed[i].x, closed[i].y).length()
		if r > best_r:
			best_r = r; best = i
	var rot := -PI / 2.0 - atan2(closed[best].y, closed[best].x)
	var cut := int(n * 0.05)
	var body := PackedVector3Array()
	for k in range(cut, n - cut + 1):
		var p := closed[(best + k) % n]
		var q := Vector2(p.x, p.y).rotated(rot)
		body.append(Vector3(q.x, q.y, p.z))
	if body[0].x > body[body.size() - 1].x:
		body.reverse()
	var base_y := body[0].y - 0.3
	var out := PackedVector3Array()
	for k in mirrors.size():
		var cx := k * gap
		var zs := -1.0 if mirrors[k] else 1.0
		var left_x := cx - gap * 0.5 - (tail if k == 0 else 0.0)
		var right_x := cx + gap * 0.5 + (tail if k == mirrors.size() - 1 else 0.0)
		var a := body[0]
		var b := body[body.size() - 1]
		var piece := PackedVector3Array()
		piece.append(Vector3(left_x, base_y, 0))
		piece.append_array(_bez_pts(Vector3(cx + a.x - 0.45, base_y, 0), Vector3(cx + a.x - 0.15, base_y, 0), Vector3(cx + a.x, a.y - 0.15, a.z * zs), Vector3(cx + a.x, a.y, a.z * zs)))
		for p in body:
			piece.append(Vector3(cx + p.x, p.y, p.z * zs))
		piece.append_array(_bez_pts(Vector3(cx + b.x, b.y, b.z * zs), Vector3(cx + b.x, b.y - 0.15, b.z * zs), Vector3(cx + b.x + 0.15, base_y, 0), Vector3(cx + b.x + 0.45, base_y, 0)))
		piece.append(Vector3(right_x, base_y, 0))
		if k > 0:
			piece = piece.slice(1)
		out.append_array(piece)
	return smooth(out, 2)

static func _bez_pts(p0: Vector3, p1: Vector3, p2: Vector3, p3: Vector3) -> PackedVector3Array:
	var pts := PackedVector3Array()
	for k in 13:
		pts.append(_bez(p0, p1, p2, p3, k / 12.0))
	return pts

## Rope wrapped clockwise around a post at the origin (post along z),
## starting at the top, for `theta` radians, with straight leads.
static func post_wrap(theta: float, post_r: float, rope_r: float, lead := 1.6) -> PackedVector3Array:
	var rc := post_r + rope_r + 0.005
	var out := PackedVector3Array()
	var z_total := 0.14 * theta / TAU
	var start := Vector3(0, rc, 0)
	for k in range(20, 0, -1):
		out.append(start + Vector3(-lead * k / 20.0, 0, 0))
	var n := maxi(int(theta * rc / 0.01), 4)
	for k in n + 1:
		var phi := PI / 2.0 - theta * k / n
		out.append(Vector3(rc * cos(phi), rc * sin(phi), z_total * k / n))
	var phe := PI / 2.0 - theta
	var dir := Vector3(sin(phe), -cos(phe), 0)
	var e := out[out.size() - 1]
	for k in range(1, 21):
		out.append(e + dir * lead * k / 20.0)
	return out

## Reef (square) and granny knots as two interlocked bights.
## Rope A enters from the left (both ends on the left), rope B from the right.
## The only difference: where B's U-turn crosses A's two strands.
## Reef  -> both of A's strands pass the same side of B's bight.
## Granny -> A's strands pass opposite sides.
static func reef() -> Array:
	return _bights(false)

static func granny() -> Array:
	return _bights(true)

static func _bights(granny_knot: bool) -> Array:
	var h := 0.07
	var L := 1.25
	var s := -1.0 if granny_knot else 1.0   # flips the bottom crossings
	var a := PackedVector3Array([
		Vector3(-L, 0.15, 0), Vector3(-0.9, 0.15, 0),
		Vector3(-0.55, 0.15, -h),            # under B's U-turn
		Vector3(-0.1, 0.15, 0), Vector3(0.22, 0.18, h * 0.5),
		Vector3(0.35, 0.3, h),                # over B's top strand
		Vector3(0.45, 0.45, 0), Vector3(0.6, 0.38, -h * 0.5),
		Vector3(0.62, 0.3, -h),               # under B's top strand
		Vector3(0.64, 0.0, 0),
		Vector3(0.62, -0.3, -h * s),          # under (reef) / over (granny) B's bottom strand
		Vector3(0.6, -0.38, -h * 0.5 * s), Vector3(0.45, -0.45, 0),
		Vector3(0.35, -0.3, h * s),           # over (reef) / under (granny)
		Vector3(0.22, -0.18, h * 0.5 * s), Vector3(-0.1, -0.15, 0),
		Vector3(-0.55, -0.15, -h * s),        # under (reef) / over (granny) B's U-turn
		Vector3(-0.9, -0.15, 0), Vector3(-L, -0.15, 0),
	])
	var b := PackedVector3Array([
		Vector3(L, 0.3, 0), Vector3(0.95, 0.3, 0),
		Vector3(0.62, 0.3, h),                # over A's U-turn
		Vector3(0.48, 0.3, 0),
		Vector3(0.35, 0.3, -h),               # under A
		Vector3(0.1, 0.3, 0), Vector3(-0.35, 0.3, 0),
		Vector3(-0.5, 0.27, h * 0.5),
		Vector3(-0.55, 0.15, h),              # over A's top strand
		Vector3(-0.58, 0.0, 0),
		Vector3(-0.55, -0.15, h * s),         # over (reef) / under (granny) A's bottom strand
		Vector3(-0.5, -0.27, h * 0.5 * s),
		Vector3(-0.35, -0.3, 0), Vector3(0.1, -0.3, 0),
		Vector3(0.35, -0.3, -h * s),
		Vector3(0.48, -0.3, 0),
		Vector3(0.62, -0.3, h * s),
		Vector3(0.95, -0.3, 0), Vector3(L, -0.3, 0),
	])
	return [smooth(catmull(a), 1), smooth(catmull(b), 1)]

static func catmull(ctrl: PackedVector3Array, per_seg := 16) -> PackedVector3Array:
	var out := PackedVector3Array()
	var n := ctrl.size()
	for i in n - 1:
		var p0 := ctrl[maxi(i - 1, 0)]
		var p1 := ctrl[i]
		var p2 := ctrl[i + 1]
		var p3 := ctrl[mini(i + 2, n - 1)]
		for k in per_seg:
			var t := float(k) / per_seg
			var t2 := t * t; var t3 := t2 * t
			out.append(0.5 * ((2.0 * p1) + (-p0 + p2) * t + (2.0 * p0 - 5.0 * p1 + 4.0 * p2 - p3) * t2 + (-p0 + 3.0 * p1 - 3.0 * p2 + p3) * t3))
	out.append(ctrl[n - 1])
	return out

static func smooth(pts: PackedVector3Array, passes := 1) -> PackedVector3Array:
	var cur := pts
	for p in passes:
		var nxt := cur.duplicate()
		for i in range(1, cur.size() - 1):
			nxt[i] = (cur[i - 1] + cur[i] * 2.0 + cur[i + 1]) * 0.25
		cur = nxt
	return cur

## Smallest distance between parts of the rope(s) that aren't neighbours
## along the rope. Used to sanity-check that loose shapes don't overlap.
static func min_clearance(ropes: Array, step := 0.06, skip_len := 0.35) -> float:
	var res := []
	for r in ropes:
		res.append(RopeSim.resample(r, step))
	var best := INF
	var skip := int(skip_len / step)
	for ri in res.size():
		for rj in range(ri, res.size()):
			var A: PackedVector3Array = res[ri]
			var B: PackedVector3Array = res[rj]
			for i in A.size():
				for j in B.size():
					if ri == rj and j <= i + skip:
						continue
					best = minf(best, A[i].distance_to(B[j]))
	return best
