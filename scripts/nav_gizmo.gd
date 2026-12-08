class_name NavGizmo
extends Control
## Live axis widget (top-left of the 3D view). Shows the world axes as seen by
## the camera; click an axis ball to look straight along that axis.

signal axis_clicked(dir: Vector3)

const COLORS := [Color(0.93, 0.32, 0.35), Color(0.55, 0.82, 0.27), Color(0.32, 0.56, 0.96)]
const NAMES := ["X", "Y", "Z"]
var camera: Camera3D
var locked_axis := -1          # highlighted while an axis lock is active
var _hover := -1
var _balls := []               # [screen pos, dir, axis, positive]

func _ready() -> void:
	custom_minimum_size = Vector2(110, 110)
	size = Vector2(110, 110)
	mouse_filter = Control.MOUSE_FILTER_STOP
	tooltip_text = "Click an axis to look along it"

func _process(_d: float) -> void:
	queue_redraw()

func _draw() -> void:
	if camera == null:
		return
	var c := size * 0.5
	var r := size.x * 0.36
	draw_circle(c, size.x * 0.48, Color(1, 1, 1, 0.06 if _hover < 0 else 0.10))
	var basis := camera.global_transform.basis
	_balls.clear()
	for ax in 3:
		for positive in [true, false]:
			var dir := Vector3.ZERO
			dir[ax] = 1.0 if positive else -1.0
			var sp := c + Vector2(dir.dot(basis.x), -dir.dot(basis.y)) * r
			var depth := dir.dot(basis.z)      # toward the camera = drawn on top
			_balls.append([sp, dir, ax, positive, depth])
	_balls.sort_custom(func(p, q) -> bool: return p[4] < q[4])
	var font := get_theme_default_font()
	for k in _balls.size():
		var b: Array = _balls[k]
		var col: Color = COLORS[b[2]]
		var sp: Vector2 = b[0]
		var hot: bool = (k == _hover)
		if b[3]:
			draw_line(c, sp, col, 3.0 if b[2] == locked_axis else 2.0, true)
			draw_circle(sp, 11.0 if hot else 9.5, col.lightened(0.25) if hot else col)
			if b[2] == locked_axis:
				draw_arc(sp, 13.5, 0, TAU, 24, Color(1, 1, 1), 2.0, true)
			draw_string(font, sp + Vector2(-4.5, 5), NAMES[b[2]], HORIZONTAL_ALIGNMENT_LEFT, -1, 13, Color(0.08, 0.08, 0.1))
		else:
			draw_circle(sp, 8.0 if hot else 7.0, Color(col, 0.35 if not hot else 0.6))
			draw_arc(sp, 7.5, 0, TAU, 20, col, 1.5, true)

func _gui_input(ev: InputEvent) -> void:
	if ev is InputEventMouseMotion:
		_hover = _ball_at((ev as InputEventMouseMotion).position)
	elif ev is InputEventMouseButton:
		var mb := ev as InputEventMouseButton
		if mb.button_index == MOUSE_BUTTON_LEFT and mb.pressed:
			var k := _ball_at(mb.position)
			if k >= 0:
				axis_clicked.emit(_balls[k][1])
			accept_event()

func _notification(what: int) -> void:
	if what == NOTIFICATION_MOUSE_EXIT:
		_hover = -1

func _ball_at(p: Vector2) -> int:
	var best := -1
	var best_d := 12.0
	# front-most first
	for k in range(_balls.size() - 1, -1, -1):
		var d: float = (_balls[k][0] as Vector2).distance_to(p)
		if d < best_d:
			best_d = d; best = k
	return best
