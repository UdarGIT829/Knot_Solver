class_name MoodlePanel
extends VBoxContainer
## Small status tiles ("moodles") stacked under the axis gizmo. Each moodle has
## an id, a symbol, a title, a one-line detail and a hover tooltip. Call
## set_moodle() every frame a condition holds; tiles fade out shortly after
## their condition stops being reported.

const LINGER := 0.8     # seconds a tile stays after its condition ends

var _tiles := {}        # id -> {node, label, detail, last}

func _ready() -> void:
	add_theme_constant_override("separation", 6)
	mouse_filter = Control.MOUSE_FILTER_IGNORE

func set_moodle(id: String, symbol: String, title: String, detail: String, tooltip: String, color: Color) -> void:
	if not _tiles.has(id):
		_tiles[id] = _make_tile(symbol, color)
	var t: Dictionary = _tiles[id]
	(t.title as Label).text = title
	(t.detail as Label).text = detail
	(t.node as Control).tooltip_text = tooltip
	t.last = Time.get_ticks_msec()

func _process(_d: float) -> void:
	var now := Time.get_ticks_msec()
	for id in _tiles.keys():
		var t: Dictionary = _tiles[id]
		var age := (now - int(t.last)) / 1000.0
		var node := t.node as Control
		if age > LINGER:
			node.queue_free()
			_tiles.erase(id)
		else:
			# gentle pulse while active, fade while lingering
			var pulse := 0.85 + 0.15 * sin(now / 180.0)
			node.modulate.a = pulse if age < 0.1 else clampf(1.0 - (age - 0.1) / (LINGER - 0.1), 0.0, 1.0)

func _make_tile(symbol: String, color: Color) -> Dictionary:
	var panel := PanelContainer.new()
	var sb := StyleBoxFlat.new()
	sb.bg_color = Color(0.07, 0.08, 0.10, 0.88)
	sb.border_color = color
	sb.set_border_width_all(2)
	sb.set_corner_radius_all(6)
	sb.content_margin_left = 6; sb.content_margin_right = 10
	sb.content_margin_top = 5; sb.content_margin_bottom = 5
	panel.add_theme_stylebox_override("panel", sb)
	panel.mouse_filter = Control.MOUSE_FILTER_STOP     # so the tooltip shows
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 8)
	panel.add_child(row)
	var icon := Label.new()
	icon.text = symbol
	icon.custom_minimum_size = Vector2(30, 30)
	icon.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	icon.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	icon.add_theme_font_size_override("font_size", 18)
	icon.add_theme_color_override("font_color", Color(0.08, 0.08, 0.1))
	var isb := StyleBoxFlat.new()
	isb.bg_color = color
	isb.set_corner_radius_all(15)
	icon.add_theme_stylebox_override("normal", isb)
	row.add_child(icon)
	var text := VBoxContainer.new()
	text.add_theme_constant_override("separation", 0)
	row.add_child(text)
	var title := Label.new()
	title.add_theme_font_size_override("font_size", 13)
	title.add_theme_color_override("font_color", color.lightened(0.35))
	text.add_child(title)
	var detail := Label.new()
	detail.add_theme_font_size_override("font_size", 11)
	detail.add_theme_color_override("font_color", Color(0.78, 0.8, 0.84))
	text.add_child(detail)
	add_child(panel)
	return {"node": panel, "title": title, "detail": detail, "last": 0}
