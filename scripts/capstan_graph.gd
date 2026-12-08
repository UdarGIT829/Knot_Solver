class_name CapstanGraph
extends Control
## Plots rope tension against wrap angle: T(phi) = T_load * e^(-mu * phi)

var mu := 0.3
var theta := TAU * 1.5
var load := 50.0

func _ready() -> void:
	custom_minimum_size = Vector2(300, 150)

func _draw() -> void:
	var font := get_theme_default_font()
	var r := Rect2(Vector2(42, 10), size - Vector2(52, 36))
	draw_rect(Rect2(Vector2.ZERO, size), Color(0.08, 0.09, 0.11))
	draw_line(r.position + Vector2(0, r.size.y), r.end, Color(0.5, 0.5, 0.55))
	draw_line(r.position, r.position + Vector2(0, r.size.y), Color(0.5, 0.5, 0.55))
	var steps := 80
	var prev := Vector2.ZERO
	for k in steps + 1:
		var phi := theta * k / steps
		var t := exp(-mu * phi)
		var p := Vector2(r.position.x + r.size.x * k / steps, r.position.y + r.size.y * (1.0 - t))
		if k > 0:
			draw_line(prev, p, RopeView.tension_color(t), 3.0, true)
		prev = p
	draw_string(font, Vector2(2, r.position.y + 10), "%d kg" % roundi(load), HORIZONTAL_ALIGNMENT_LEFT, -1, 11, Color(0.8, 0.8, 0.85))
	draw_string(font, Vector2(2, r.end.y), "0", HORIZONTAL_ALIGNMENT_LEFT, -1, 11, Color(0.8, 0.8, 0.85))
	draw_string(font, Vector2(r.position.x, size.y - 6), "load side", HORIZONTAL_ALIGNMENT_LEFT, -1, 11, Color(0.8, 0.8, 0.85))
	draw_string(font, Vector2(r.end.x - 120, size.y - 6), "your hand  (%.1f turns)" % (theta / TAU), HORIZONTAL_ALIGNMENT_LEFT, -1, 11, Color(0.8, 0.8, 0.85))
