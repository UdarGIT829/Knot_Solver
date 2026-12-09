class_name RopeView
extends MeshInstance3D
## Renders a rope as a smooth tube with per-point colours and a helical
## "lay" stripe that moves with the rope material, so sliding is visible.

var radius := 0.05
var sides := 12
var stripe_pitch := 0.16      # metres of rope per stripe turn
var stripe_offset := 0.0      # shifts the stripes along the rope (shows rope running)
# reused between frames: rebuilding these every frame was a big part of drawing cost
var _verts := PackedVector3Array()
var _norms := PackedVector3Array()
var _cols := PackedColorArray()
var _idx := PackedInt32Array()
var _idx_key := Vector2i(-1, -1)
var _ring_cos := PackedFloat32Array()
var _ring_sin := PackedFloat32Array()

func _init() -> void:
	var mat := StandardMaterial3D.new()
	mat.vertex_color_use_as_albedo = true
	mat.roughness = 0.75
	material_override = mat
	mesh = ArrayMesh.new()

## points: centre line. colors: one per point. arc_step: rest length between
## points (drives the stripe so it follows the material). count: how many
## points to draw (for reveal animations); -1 = all. from_index: first point.
func build(points: PackedVector3Array, colors: PackedColorArray, arc_step: float,
		closed := false, count := -1, from_index := 0) -> void:
	var am := mesh as ArrayMesh
	am.clear_surfaces()
	var last := points.size() if count < 0 else mini(from_index + count, points.size())
	var n := last - from_index
	if n < 2:
		return
	if _ring_cos.size() != sides:
		_ring_cos.resize(sides); _ring_sin.resize(sides)
		for j in sides:
			_ring_cos[j] = cos(TAU * j / sides); _ring_sin[j] = sin(TAU * j / sides)
	_verts.resize(n * sides); _norms.resize(n * sides); _cols.resize(n * sides)
	var verts := _verts
	var norms := _norms
	var cols := _cols
	var normal := Vector3.ZERO
	for k in n:
		var i := from_index + k
		var a := points[i - 1] if i > from_index else (points[last - 1] if closed else points[i])
		var b := points[i + 1] if i < last - 1 else (points[from_index] if closed else points[i])
		var t := (b - a).normalized()
		if t == Vector3.ZERO:
			t = Vector3.RIGHT
		if k == 0:
			normal = t.cross(Vector3.UP if absf(t.y) < 0.9 else Vector3.RIGHT).normalized()
		else:
			normal = (normal - t * normal.dot(t)).normalized()
		var binormal := t.cross(normal)
		var s := i * arc_step - stripe_offset
		var base_col := colors[i] if i < colors.size() else Color.WHITE
		for j in sides:
			var ang := TAU * j / sides
			var dir := normal * _ring_cos[j] + binormal * _ring_sin[j]
			verts[k * sides + j] = points[i] + dir * radius
			norms[k * sides + j] = dir
			var phase := fposmod(s / stripe_pitch + ang / TAU * 3.0, 1.0)
			var shade := 0.82 if phase < 0.5 else 1.0
			cols[k * sides + j] = Color(base_col.r * shade, base_col.g * shade, base_col.b * shade)
	var rings := n if closed else n - 1
	if _idx_key != Vector2i(n, 1 if closed else 0):
		_idx_key = Vector2i(n, 1 if closed else 0)
		_idx.resize(rings * sides * 6)
		var w := 0
		for k in rings:
			var k2 := (k + 1) % n
			for j in sides:
				var j2 := (j + 1) % sides
				var a0 := k * sides + j; var a1 := k * sides + j2
				var b0 := k2 * sides + j; var b1 := k2 * sides + j2
				_idx[w] = a0; _idx[w + 1] = b0; _idx[w + 2] = a1
				_idx[w + 3] = a1; _idx[w + 4] = b0; _idx[w + 5] = b1
				w += 6
	var idx := _idx
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = verts
	arrays[Mesh.ARRAY_NORMAL] = norms
	arrays[Mesh.ARRAY_COLOR] = cols
	arrays[Mesh.ARRAY_INDEX] = idx
	am.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)

static func tension_color(x: float) -> Color:
	x = clampf(x, 0.0, 1.0)
	var slack := Color(0.30, 0.42, 0.78)
	var mid := Color(0.98, 0.78, 0.25)
	var hot := Color(0.93, 0.22, 0.15)
	return slack.lerp(mid, x * 2.0) if x < 0.5 else mid.lerp(hot, (x - 0.5) * 2.0)

static func tension_gradient() -> Gradient:
	var g := Gradient.new()
	g.set_color(0, tension_color(0.0))
	g.set_color(1, tension_color(1.0))
	g.add_point(0.5, tension_color(0.5))
	return g
