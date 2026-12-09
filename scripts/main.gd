extends Control
## Knot Explainer: five interactive sections built around one rope simulation.

const SECTIONS := ["1. Tie it", "2. Pull it", "3. Why it holds", "4. Reef vs granny", "5. Knot or not?", "6. Loose vs tight", "7. How to untie", "8. Sandbox"]
const SEC_TIE := 0
const SEC_PULL := 1
const SEC_CAPSTAN := 2
const SEC_RG := 3
const SEC_TOPO := 4
const SEC_UNTIE := 5
const SEC_HOWTO := 6
const SEC_SB := 7
const KNOTS := ["Overhand", "Figure-eight", "Reef (square)", "Granny"]
const ROPE_COLORS := [Color(0.86, 0.74, 0.52), Color(0.35, 0.72, 0.70)]

var viewport_container: SubViewportContainer
var viewport: SubViewport
var world: Node3D
var camera: Camera3D
var controls: Container
var readout_row: HBoxContainer
var caption: RichTextLabel
var info: RichTextLabel
var section_buttons: Array[Button] = []
var solver_label: Label

## Browser self-test, only when the page URL has ?selftest (normal visitors
## never trigger it). Times the physics and reports to the server that served
## the page, e.g. index.html?selftest or ?selftest&solver=gd (force GDScript).
func _web_selftest() -> void:
	var q := str(JavaScriptBridge.eval("location.search", true))
	if not q.contains("selftest"):
		return
	if q.contains("solver=gd"):
		RopeSim._native_checked = true
		RopeSim._native = null
		_refresh_solver_label()
	for k in 60:
		await get_tree().process_frame
	var sim: RopeSim = sims[0].sim if not sims.is_empty() else null
	var ms := -1.0
	if sim:
		var t0 := Time.get_ticks_usec()
		for k in 60:
			sim.step(1.0 / 60.0)
		ms = (Time.get_ticks_usec() - t0) / 60000.0
	var report := "selftest_native=%s&step_ms=%.3f&beads=%d" % [RopeSim.native_available(), ms, sim.pos.size() if sim else 0]
	JavaScriptBridge.eval("fetch('selftest_report?%s').catch(function(){})" % report, true)

func _refresh_solver_label() -> void:
	var fast := RopeSim.native_available()
	solver_label.text = "Physics: compiled C++ (fast)" if fast else "Physics: GDScript fallback (slow)"
	solver_label.add_theme_color_override("font_color", Color(0.55, 0.85, 0.6) if fast else Color(0.95, 0.7, 0.4))

var section := 0
var knot_index := 0

# camera orbit
var cam_target := Vector3.ZERO
var cam_yaw := 0.0
var cam_pitch := 0.0
var cam_dist := 5.0
var orbiting := false
var grabbing := false
var grab_sim: RopeSim = null
var grab_plane := Plane()
var drag_start := Vector3.ZERO      # where the held point started (for the depth readout)
const DEPTH_STEP := 0.05            # metres per scroll notch while dragging
var axis_lock := -1                 # 0/1/2 = X/Y/Z while dragging, -1 = free
var axis_origin := Vector3.ZERO     # the locked line runs through here
var lock_line: MeshInstance3D
var gizmo: NavGizmo
var moodles: MoodlePanel
var warn_node: Node3D               # 3D marker at the most-stressed spot of the rope
var warn_ring: MeshInstance3D
var cam_anim := false
var scroll_tip: Label               # little readout next to the cursor while scrolling a drag
var scroll_tip_on := false
var view_mouse := Vector2.ZERO      # last mouse position over the 3D view
var cam_goal_yaw := 0.0
var cam_goal_pitch := 0.0

# --- section state ---------------------------------------------------------
var sims: Array = []          # [{sim, views, pull_dirs, offset, label}]
var handles: Array = []       # end markers [{node, sim, index}]
var show_tension := true
var pull_force := 10.0
var friction := 0.6
var readout: Label

var tie_paths: Array = []     # per rope PackedVector3Array
var tie_views: Array = []
var tie_events: Array = []    # [{at, over, rope}]
var tie_t := 0.0
var tie_playing := true
var tie_speed := 1.0
const TIE_STEP := 0.02

var cap_turns := 1.0
var cap_mu := 0.4
var cap_load := 300.0
var cap_graph: CapstanGraph
var cap_root: Node3D

var rg_started := false
var rg_time := 0.0
var rg_hist: Array = [[], []]   # per knot: [[time, separation], ...]
const RG_SETTLE := 8.0
var rg_mu := 0.3

var topo_open: RopeView
var topo_closed: RopeView
var topo_open_path := PackedVector3Array()
var topo_closed_path := PackedVector3Array()
var topo_reveal := 1.0
var topo_target := 1.0

# screenshot automation (for testing): --shot=path --section=N --knot=N --frames=N
var shot_path := ""
var shot_frames := 0
var frame_counter := 0

func _ready() -> void:
	_build_ui()
	var args := {}
	for a in OS.get_cmdline_user_args():
		var kv := a.trim_prefix("--").split("=")
		if kv.size() == 2:
			args[kv[0]] = kv[1]
	if args.has("knot"):
		knot_index = int(args.knot)
	if args.has("shot"):
		shot_path = args.shot
		shot_frames = int(args.get("frames", "120"))
	_set_section(int(args.get("section", str(SEC_SB))))   # the sandbox is the main event
	if args.has("pull_now") and section == 3:
		_rg_start()
	if args.has("demo") and section == SEC_SB:
		_sandbox_demo()
	if IS_WEB:
		_web_selftest()
	if args.has("pull_now") and section == SEC_UNTIE:
		for s in sims:
			untie_pull[s.sim.get_instance_id()] = true
	if args.has("go") and section == SEC_CAPSTAN:
		_capstan_go()

# ---------------------------------------------------------------------------
# UI scaffolding
# ---------------------------------------------------------------------------
func _build_ui() -> void:
	var bg := ColorRect.new()
	bg.color = Color(0.07, 0.08, 0.10)
	bg.set_anchors_preset(Control.PRESET_FULL_RECT)
	add_child(bg)

	var root := HBoxContainer.new()
	root.set_anchors_preset(Control.PRESET_FULL_RECT)
	root.add_theme_constant_override("separation", 0)
	add_child(root)

	# sidebar
	var side := _panel(Color(0.10, 0.11, 0.14))
	side.custom_minimum_size = Vector2(220, 0)
	root.add_child(side)
	var side_box := VBoxContainer.new()
	side_box.add_theme_constant_override("separation", 8)
	side.add_child(side_box)
	var title := Label.new()
	title.text = "How Knots Work"
	title.add_theme_font_size_override("font_size", 24)
	side_box.add_child(title)
	var sub := Label.new()
	sub.text = "An interactive rope lab"
	sub.add_theme_color_override("font_color", Color(0.6, 0.62, 0.68))
	side_box.add_child(sub)
	side_box.add_child(HSeparator.new())
	for i in SECTIONS.size():
		var b := Button.new()
		b.text = SECTIONS[i]
		b.toggle_mode = true
		b.alignment = HORIZONTAL_ALIGNMENT_LEFT
		b.custom_minimum_size = Vector2(0, 38)
		b.pressed.connect(_set_section.bind(i))
		side_box.add_child(b)
		section_buttons.append(b)
	var spacer := Control.new()
	spacer.size_flags_vertical = Control.SIZE_EXPAND_FILL
	side_box.add_child(spacer)
	var help := Label.new()
	help.text = "Right-drag: orbit\nScroll: zoom\nLeft-drag rope: grab it\n(in Pull it / Reef vs granny)"
	help.add_theme_font_size_override("font_size", 12)
	help.add_theme_color_override("font_color", Color(0.55, 0.57, 0.62))
	side_box.add_child(help)
	solver_label = Label.new()
	solver_label.add_theme_font_size_override("font_size", 12)
	side_box.add_child(solver_label)
	_refresh_solver_label()

	# centre: 3D view + caption + controls
	var centre := VBoxContainer.new()
	centre.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	centre.custom_minimum_size = Vector2(300, 0)
	centre.clip_contents = true
	centre.add_theme_constant_override("separation", 0)
	root.add_child(centre)

	var visualizer := Control.new()
	visualizer.name = "Visualizer"
	visualizer.size_flags_vertical = Control.SIZE_EXPAND_FILL
	centre.add_child(visualizer)
	viewport_container = SubViewportContainer.new()
	viewport_container.name = "SubViewportContainer"
	viewport_container.stretch = true
	viewport_container.set_anchors_preset(Control.PRESET_FULL_RECT)
	viewport_container.gui_input.connect(_on_view_input)
	visualizer.add_child(viewport_container)
	viewport = SubViewport.new()
	viewport.name = "SubViewport"
	viewport.msaa_3d = Viewport.MSAA_4X
	viewport_container.add_child(viewport)
	var scene3d := Node3D.new()
	scene3d.name = "Node3D"
	viewport.add_child(scene3d)
	_build_3d(scene3d)
	gizmo = NavGizmo.new()
	gizmo.camera = camera
	gizmo.position = Vector2(10, 10)
	gizmo.axis_clicked.connect(_look_along)
	visualizer.add_child(gizmo)
	moodles = MoodlePanel.new()
	moodles.position = Vector2(10, 128)
	visualizer.add_child(moodles)
	scroll_tip = Label.new()
	scroll_tip.add_theme_font_size_override("font_size", 14)
	var tip_sb := StyleBoxFlat.new()
	tip_sb.bg_color = Color(0.05, 0.06, 0.08, 0.85)
	tip_sb.set_corner_radius_all(4)
	tip_sb.content_margin_left = 6; tip_sb.content_margin_right = 6
	tip_sb.content_margin_top = 2; tip_sb.content_margin_bottom = 2
	scroll_tip.add_theme_stylebox_override("normal", tip_sb)
	scroll_tip.mouse_filter = Control.MOUSE_FILTER_IGNORE
	scroll_tip.visible = false
	visualizer.add_child(scroll_tip)

	var bottom := _panel(Color(0.10, 0.11, 0.14))
	bottom.size_flags_horizontal = Control.SIZE_FILL
	centre.add_child(bottom)
	var bottom_box := VBoxContainer.new()
	bottom_box.add_theme_constant_override("separation", 8)
	bottom.add_child(bottom_box)
	caption = RichTextLabel.new()
	caption.bbcode_enabled = true
	caption.fit_content = true
	caption.scroll_active = false
	caption.custom_minimum_size = Vector2(0, 28)
	bottom_box.add_child(caption)
	controls = HFlowContainer.new()
	controls.add_theme_constant_override("h_separation", 14)
	controls.add_theme_constant_override("v_separation", 8)
	bottom_box.add_child(controls)
	readout_row = HBoxContainer.new()
	bottom_box.add_child(readout_row)

	# right info panel
	var right := _panel(Color(0.10, 0.11, 0.14))
	right.custom_minimum_size = Vector2(360, 0)
	root.add_child(right)
	info = RichTextLabel.new()
	info.bbcode_enabled = true
	info.size_flags_vertical = Control.SIZE_EXPAND_FILL
	info.add_theme_font_size_override("normal_font_size", 15)
	info.add_theme_font_size_override("bold_font_size", 15)
	right.add_child(info)

func _panel(col: Color) -> PanelContainer:
	var p := PanelContainer.new()
	var sb := StyleBoxFlat.new()
	sb.bg_color = col
	sb.content_margin_left = 16; sb.content_margin_right = 16
	sb.content_margin_top = 14; sb.content_margin_bottom = 14
	p.add_theme_stylebox_override("panel", sb)
	return p

func _build_3d(parent: Node3D) -> void:
	var env := WorldEnvironment.new()
	var e := Environment.new()
	e.background_mode = Environment.BG_COLOR
	e.background_color = Color(0.07, 0.08, 0.10)
	e.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	e.ambient_light_color = Color(0.55, 0.57, 0.62)
	e.ambient_light_energy = 0.6
	env.environment = e
	parent.add_child(env)
	var sun := DirectionalLight3D.new()
	sun.rotation_degrees = Vector3(-40, 30, 0)
	sun.light_energy = 1.1
	parent.add_child(sun)
	var fill := DirectionalLight3D.new()
	fill.rotation_degrees = Vector3(20, -140, 0)
	fill.light_energy = 0.35
	parent.add_child(fill)
	camera = Camera3D.new()
	camera.fov = 45
	parent.add_child(camera)
	world = Node3D.new()
	parent.add_child(world)
	warn_node = Node3D.new()
	warn_node.name = "TensionWarning"
	warn_node.visible = false
	parent.add_child(warn_node)
	warn_ring = MeshInstance3D.new()
	var tm := TorusMesh.new()
	tm.inner_radius = 0.09; tm.outer_radius = 0.12
	warn_ring.mesh = tm
	var wm := StandardMaterial3D.new()
	wm.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	wm.albedo_color = Color(1.0, 0.45, 0.2)
	wm.no_depth_test = true
	wm.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	warn_ring.material_override = wm
	warn_node.add_child(warn_ring)
	var wl := Label3D.new()
	wl.text = "⚠"
	wl.font_size = 64
	wl.pixel_size = 0.004
	wl.modulate = Color(1.0, 0.75, 0.25)
	wl.outline_size = 10
	wl.no_depth_test = true
	wl.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	wl.position = Vector3(0, 0.26, 0)
	warn_node.add_child(wl)
	lock_line = MeshInstance3D.new()
	lock_line.mesh = ImmediateMesh.new()
	var lm := StandardMaterial3D.new()
	lm.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	lm.vertex_color_use_as_albedo = true
	lm.no_depth_test = true
	lock_line.material_override = lm
	parent.add_child(lock_line)

func _update_camera() -> void:
	var off := Vector3(cos(cam_pitch) * sin(cam_yaw), sin(cam_pitch), cos(cam_pitch) * cos(cam_yaw)) * cam_dist
	camera.position = cam_target + off
	# looking straight up/down: use the yaw direction as "up" so the view doesn't flip
	var up := Vector3.UP if absf(cam_pitch) < 1.55 else Vector3(-sin(cam_yaw), 0, -cos(cam_yaw)) * signf(cam_pitch)
	camera.look_at(cam_target, up)

func _frame(target: Vector3, dist: float, yaw := 0.0, pitch := 0.0) -> void:
	cam_target = target; cam_dist = dist; cam_yaw = yaw; cam_pitch = pitch
	_update_camera()

# --- small widget helpers ----------------------------------------------------
func _add_slider(text: String, lo: float, hi: float, step: float, value: float, fmt: String, cb: Callable) -> HSlider:
	var box := VBoxContainer.new()
	var lab := Label.new()
	lab.text = text + ": " + fmt % value
	lab.add_theme_font_size_override("font_size", 13)
	box.add_child(lab)
	var s := HSlider.new()
	s.min_value = lo; s.max_value = hi; s.step = step; s.value = value
	s.custom_minimum_size = Vector2(170, 20)
	s.value_changed.connect(func(v: float) -> void:
		lab.text = text + ": " + fmt % v
		cb.call(v))
	box.add_child(s)
	controls.add_child(box)
	return s

func _add_button(text: String, cb: Callable) -> Button:
	var b := Button.new()
	b.text = text
	b.custom_minimum_size = Vector2(0, 34)
	b.pressed.connect(cb)
	controls.add_child(b)
	return b

func _add_knot_picker(only_single := false) -> void:
	var o := OptionButton.new()
	for k in KNOTS:
		o.add_item(k)
	o.selected = knot_index
	o.custom_minimum_size = Vector2(150, 34)
	o.item_selected.connect(func(i: int) -> void:
		knot_index = i
		_set_section(section))
	controls.add_child(o)

func _add_legend() -> void:
	var box := VBoxContainer.new()
	var lab := Label.new()
	lab.text = "slack  →  tension  →  full pull"
	lab.add_theme_font_size_override("font_size", 12)
	box.add_child(lab)
	var tex := GradientTexture1D.new()
	tex.gradient = RopeView.tension_gradient()
	var tr := TextureRect.new()
	tr.texture = tex
	tr.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	tr.stretch_mode = TextureRect.STRETCH_SCALE
	tr.custom_minimum_size = Vector2(180, 14)
	box.add_child(tr)
	controls.add_child(box)

func _add_readout() -> void:
	readout = Label.new()
	readout.add_theme_font_size_override("font_size", 13)
	readout.add_theme_color_override("font_color", Color(0.8, 0.82, 0.86))
	readout.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	readout.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	readout_row.add_child(readout)

static func knot_shape(i: int) -> Array:
	match i:
		0: return KnotShapes.overhand()
		1: return KnotShapes.figure_eight()
		2: return KnotShapes.reef()
		_: return KnotShapes.granny()

# ---------------------------------------------------------------------------
# section switching
# ---------------------------------------------------------------------------
func _set_section(i: int) -> void:
	section = i
	for k in section_buttons.size():
		section_buttons[k].button_pressed = (k == i)
	for c in world.get_children():
		c.queue_free()
	for c in controls.get_children():
		c.queue_free()
	for c in readout_row.get_children():
		c.queue_free()
	sims.clear(); handles.clear(); tie_views.clear(); tie_paths.clear()
	ring_root = null
	ring_nodes.clear()
	cam_user = false
	readout = null
	caption.text = ""
	grabbing = false; grab_sim = null
	match i:
		0: _setup_tie()
		1: _setup_pull()
		2: _setup_capstan()
		3: _setup_reef_granny()
		4: _setup_topology()
		SEC_UNTIE: _setup_untie_compare()
		SEC_HOWTO: _setup_howto()
		SEC_SB: _setup_sandbox()

# ---------------------------------------------------------------------------
# 1. Tie it
# ---------------------------------------------------------------------------
func _setup_tie() -> void:
	_add_knot_picker()
	_add_button("Play / Pause", func() -> void: tie_playing = not tie_playing)
	_add_button("Restart", func() -> void:
		tie_t = 0.0
		tie_playing = true)
	_add_slider("Speed", 0.25, 3.0, 0.25, tie_speed, "%.2fx", func(v: float) -> void: tie_speed = v)
	_add_button("Pull it tight  →", func() -> void: _set_section(1))
	tie_t = 0.0
	tie_playing = true
	var shapes := knot_shape(knot_index)
	for r in shapes.size():
		var p := RopeSim.resample(shapes[r], TIE_STEP)
		tie_paths.append(p)
		var v := RopeView.new()
		world.add_child(v)
		tie_views.append(v)
	tie_events = _find_crossings(tie_paths)
	cam_yaw = 0.0; cam_pitch = 0.0
	var all := PackedVector3Array()
	for p in tie_paths:
		all.append_array(p)
	_frame_points(all, 1.08)
	info.text = TIE_INFO[knot_index]
	_update_tie()

## Walk the path(s) in tying order; every time the growing end crosses rope
## that is already laid down, record whether it goes over or under.
func _find_crossings(paths: Array) -> Array:
	var coarse := []
	var total := 0.0
	var offsets := []
	for p in paths:
		var c := RopeSim.resample(p, 0.04)
		coarse.append(c)
		offsets.append(total)
		total += (c.size() - 1) * 0.04
	var flat := PackedVector3Array()
	var arc := PackedFloat32Array()
	var rope := PackedInt32Array()
	for r in coarse.size():
		var c: PackedVector3Array = coarse[r]
		for k in c.size():
			flat.append(c[k]); arc.append(offsets[r] + k * 0.04); rope.append(r)
	var events := []
	for m in range(1, flat.size()):
		if rope[m] != rope[m - 1]:
			continue
		var p1 := Vector2(flat[m - 1].x, flat[m - 1].y)
		var p2 := Vector2(flat[m].x, flat[m].y)
		for k in range(1, m - 2):
			if rope[k] != rope[k - 1]:
				continue
			var q1 := Vector2(flat[k - 1].x, flat[k - 1].y)
			var q2 := Vector2(flat[k].x, flat[k].y)
			var hit = Geometry2D.segment_intersects_segment(p1, p2, q1, q2)
			if hit == null:
				continue
			var tp := (hit as Vector2).distance_to(p1) / maxf(p1.distance_to(p2), 1e-6)
			var tq := (hit as Vector2).distance_to(q1) / maxf(q1.distance_to(q2), 1e-6)
			var zp := lerpf(flat[m - 1].z, flat[m].z, tp)
			var zq := lerpf(flat[k - 1].z, flat[k].z, tq)
			events.append({"at": arc[m] / total, "over": zp > zq, "rope": rope[m], "other": rope[k]})
	events.sort_custom(func(a, b) -> bool: return a.at < b.at)
	return events

func _update_tie() -> void:
	var total := 0.0
	for p in tie_paths:
		total += p.size()
	var shown := tie_t * total
	var acc := 0.0
	for r in tie_paths.size():
		var p: PackedVector3Array = tie_paths[r]
		var count := clampi(int(shown - acc), 0, p.size())
		acc += p.size()
		var cols := PackedColorArray(); cols.resize(p.size()); cols.fill(ROPE_COLORS[r % 2])
		if count > 2:
			for k in range(maxi(0, count - 12), count):
				cols[k] = cols[k].lerp(Color(1, 1, 0.85), 0.5)   # glowing working end
		(tie_views[r] as RopeView).build(p, cols, TIE_STEP, false, count)
	# captions: steps so far
	var lines := []
	var n := 0
	for e in tie_events:
		n += 1
		var who := ""
		if tie_paths.size() > 1:
			who = ("Rope B " if e.rope == 1 else "Rope A ") 
		var what := "[color=#f5c26b]crosses OVER[/color]" if e.over else "[color=#7fb2ff]tucks UNDER[/color]"
		var whom := ""
		if tie_paths.size() > 1:
			whom = " rope A" if e.other == 0 else " rope B"
		else:
			whom = " the rope"
		if tie_t >= e.at:
			lines.append("%d. %s%s%s" % [n, who, what, whom])
	var head := "Tracing the path of the %s — the bright tip is the working end." % KNOTS[knot_index].to_lower()
	if tie_t >= 1.0:
		head = "Done: %d crossings. Now it's loose; [b]Pull it tight →[/b] to see what friction does." % tie_events.size()
	caption.text = head + ("\n" + "   ".join(lines) if lines.size() > 0 else "")

# ---------------------------------------------------------------------------
# 2. Pull it
# ---------------------------------------------------------------------------
func _setup_pull() -> void:
	_add_knot_picker()
	_add_slider("Pull on each end", 0.0, 30.0, 0.5, pull_force, "%.1f N", func(v: float) -> void:
		pull_force = v
		_apply_pull_forces())
	_add_slider("Rope friction μ", 0.0, 0.8, 0.05, friction, "%.2f", func(v: float) -> void:
		friction = v
		for s in sims:
			s.sim.mu_static = v; s.sim.mu_kinetic = v)
	var cb := CheckBox.new()
	cb.text = "Show tension"
	cb.button_pressed = show_tension
	cb.toggled.connect(func(on: bool) -> void: show_tension = on)
	controls.add_child(cb)
	_add_button("Reset", func() -> void: _set_section(1))
	_add_legend()
	_add_readout()
	var entry := _make_sim(knot_shape(knot_index), Vector3.ZERO, "")
	entry.sim.mu_static = friction; entry.sim.mu_kinetic = friction
	_apply_pull_forces()
	cam_yaw = 0.0; cam_pitch = 0.0
	_knot_pts = _knot_points()
	_frame_points(_knot_pts, 1.5)
	info.text = PULL_INFO
	caption.text = "Each end is pulled outward with the force on the slider. Colour shows how hard each bit of rope is being stretched. Drag the rope with the left mouse button."

func _make_sim(shape: Array, offset: Vector3, label: String, one_strand := false) -> Dictionary:
	var sim := RopeSim.new()
	# Air drag. Pull it: light, so knots tighten in a few seconds.
	# Reef vs granny: heavier, so slipping is slow enough to watch.
	sim.damping = 0.999 if section == 1 else 0.995
	# A touch of stiffness in Pull it so slack rope lies naturally. Reef vs
	# granny uses floppy rope (the result holds across stiffness settings too).
	sim.bend_stiffness = 0.005 if section == 1 else 0.0
	for r in shape:
		var moved := PackedVector3Array()
		for p in r:
			moved.append(p + offset)
		sim.add_rope(moved)
	var views := []
	for r in sim.ropes.size():
		var v := RopeView.new()
		v.radius = sim.radius
		world.add_child(v)
		views.append(v)
	# Pull directions. One rope: pull the two ends directly away from each
	# other (equal and opposite, so the knot stays put). Two ropes: each end
	# outward along its lead (rope A's leads point left, rope B's right).
	var dirs := {}
	for id in sim.ropes.size():
		for e in 2:
			var i := sim.rope_end(id, e)
			if sim.ropes.size() == 1:
				var other := sim.rope_end(id, 1 - e)
				dirs[i] = (sim.pos[i] - sim.pos[other]).normalized()
			else:
				var nb := i + (1 if e == 0 else -1)
				dirs[i] = (sim.pos[i] - sim.pos[nb]).normalized()
			if one_strand and e == 1:
				continue
			var h := MeshInstance3D.new()
			var sm := SphereMesh.new()
			sm.radius = sim.radius * 1.9; sm.height = sim.radius * 3.8
			h.mesh = sm
			var m := StandardMaterial3D.new()
			m.albedo_color = Color(0.95, 0.95, 0.98)
			m.emission_enabled = true
			m.emission = Color(0.4, 0.4, 0.45)
			h.material_override = m
			world.add_child(h)
			handles.append({"node": h, "sim": sim, "index": i})
	var entry := {"sim": sim, "views": views, "dirs": dirs, "offset": offset, "label": label, "one_strand": one_strand}
	sims.append(entry)
	return entry

func _apply_pull_forces() -> void:
	for s in sims:
		var sim: RopeSim = s.sim
		for i in s.dirs:
			var loaded: bool = true
			if s.one_strand:
				loaded = (i == sim.rope_end(sim.rope_id[i], 0))
			var f := pull_force if section == 1 else (15.0 if rg_started else 0.0)
			sim.force[i] = s.dirs[i] * f if loaded else Vector3.ZERO

func _update_sim_views() -> void:
	for s in sims:
		var sim: RopeSim = s.sim
		var ref := maxf(pull_force if section == 1 else 15.0, 0.5)
		if section == SEC_SB:
			ref = sb_ref
		elif section == SEC_UNTIE or section == SEC_HOWTO:
			ref = 120.0
		for r in sim.ropes.size():
			var st: int = sim.ropes[r].start
			var cnt: int = sim.ropes[r].count
			var pts := KnotShapes.smooth(sim.pos.slice(st, st + cnt), 2)   # display only
			var cols := PackedColorArray(); cols.resize(cnt)
			for k in cnt:
				if show_tension:
					cols[k] = RopeView.tension_color(sim.particle_tension(st + k) / ref)
				else:
					cols[k] = ROPE_COLORS[r % 2]
			(s.views[r] as RopeView).build(pts, cols, sim.spacing)
	for h in handles:
		(h.node as Node3D).position = (h.sim as RopeSim).pos[h.index]

func _pull_readout() -> void:
	if readout == null or sims.is_empty():
		return
	var sim: RopeSim = sims[0].sim
	# particles currently touching other rope
	var lo := 1 << 30
	var hi := -1
	var touching := 0
	var lim := (2.0 * sim.radius * 1.05) ** 2
	for k in sim.pair_a.size():
		var a := sim.pair_a[k]; var b := sim.pair_b[k]
		if sim.pos[a].distance_squared_to(sim.pos[b]) < lim:
			touching += 1
			if sim.rope_id[a] == 0: lo = mini(lo, a); hi = maxi(hi, a)
			if sim.rope_id[b] == 0: lo = mini(lo, b); hi = maxi(hi, b)
	if touching == 0 or pull_force <= 0.01:
		readout.text = "Knot is loose: the rope isn't gripping itself yet." if touching == 0 else "No pull: everything is slack."
		return
	var tmin := INF
	for c in range(lo, hi):
		tmin = minf(tmin, sim.particle_tension(c))
	readout.text = "Pulling each end with %.1f N.  Deepest inside the knot the rope carries only %.1f N (%d%%).  Rope touching itself at %d points." % [pull_force, tmin, roundi(100.0 * tmin / pull_force), touching]

# ---------------------------------------------------------------------------
# 3. Why it holds: the capstan equation
# ---------------------------------------------------------------------------
const ROPES := [
	["Thin cord (3 mm)", 1.0],
	["Paracord 550", 2.45],
	["8 mm polyester rope", 12.0],
	["Climbing rope (10 mm)", 22.0],
]
const G := 9.81
var cap_counter := 3.0           # kg hanging on your side
var cap_rope := 2
var cap_phase := "ready"         # ready | running | done
var cap_outcome := ""            # holds | slips | lifts | snaps
var cap_s := 0.0                 # how far the rope has run (m): + = load side moving down
var cap_v := 0.0
var cap_a := 0.0
var cap_banner: Label3D
var cap_rope_view: RopeView
var cap_cut_view: RopeView
var cap_load_node: Node3D
var cap_counter_node: Node3D
const CAP_POST_R := 0.3
const CAP_ROPE_R := 0.045
const CAP_D := 1.9               # post to each pulley
const CAP_PR := 0.16             # pulley radius
const CAP_Y0 := 0.45             # height the rope reaches the post
const CAP_PITCH := 0.11          # rise per turn of the wrap
const CAP_FLOOR := -2.2

func _setup_capstan() -> void:
	cam_user = false
	cap_phase = "ready"
	cap_s = 0.0; cap_v = 0.0
	_add_slider("Turns around the post", 0.25, 5.0, 0.25, cap_turns, "%.2f", func(v: float) -> void:
		cap_turns = v
		_capstan_reset())
	_add_slider("Friction μ", 0.05, 0.8, 0.05, cap_mu, "%.2f", func(v: float) -> void:
		cap_mu = v
		_capstan_reset())
	_add_slider("Load", 10.0, 1000.0, 10.0, cap_load, "%.0f kg", func(v: float) -> void:
		cap_load = v
		_capstan_reset())
	_add_slider("Your weight", 1.0, 30.0, 0.5, cap_counter, "%.1f kg", func(v: float) -> void:
		cap_counter = v
		_capstan_reset())
	var pick := OptionButton.new()
	for r in ROPES:
		pick.add_item("%s (≈%.1f kN)" % [r[0], r[1]])
	pick.selected = cap_rope
	pick.custom_minimum_size = Vector2(230, 34)
	pick.item_selected.connect(func(i: int) -> void:
		cap_rope = i
		_capstan_reset())
	controls.add_child(pick)
	_add_button("⬇ Let go!", _capstan_go)
	_add_button("Reset", _capstan_reset)
	cap_graph = CapstanGraph.new()
	controls.add_child(cap_graph)
	_add_readout()
	cap_root = Node3D.new()
	world.add_child(cap_root)
	info.text = CAPSTAN_INFO
	_capstan_build_static()
	_capstan_update()
	_frame(Vector3(0, -0.4, 0), 6.2, 0.35, 0.28)

func _capstan_reset() -> void:
	cap_phase = "ready"
	cap_s = 0.0; cap_v = 0.0
	if cap_root and is_instance_valid(cap_root):
		_capstan_build_static()
		_capstan_update()

## Wrap geometry: the rope arrives at the front of the post moving +x, wraps
## clockwise (seen from above) for theta radians, rising as it goes, and
## leaves along the tangent. Returns the exit point and direction.
func _cap_exit(theta: float) -> Array:
	var rc := CAP_POST_R + CAP_ROPE_R
	var phe := PI / 2.0 - theta
	var p := Vector3(rc * cos(phe), CAP_Y0 + CAP_PITCH * theta / TAU, rc * sin(phe))
	var u := Vector3(sin(phe), 0, -cos(phe))
	return [p, u]

func _capstan_build_static() -> void:
	for c in cap_root.get_children():
		c.queue_free()
	var wood := StandardMaterial3D.new(); wood.albedo_color = Color(0.45, 0.33, 0.22); wood.roughness = 0.9
	var metal := StandardMaterial3D.new(); metal.albedo_color = Color(0.62, 0.64, 0.68); metal.metallic = 0.7; metal.roughness = 0.35
	var post := MeshInstance3D.new()
	var cyl := CylinderMesh.new(); cyl.top_radius = CAP_POST_R; cyl.bottom_radius = CAP_POST_R; cyl.height = 3.2
	post.mesh = cyl; post.material_override = wood
	post.position = Vector3(0, CAP_FLOOR + 1.6, 0)
	cap_root.add_child(post)
	var floor := MeshInstance3D.new()
	var pm := PlaneMesh.new(); pm.size = Vector2(9, 5)
	floor.mesh = pm
	var fm := StandardMaterial3D.new(); fm.albedo_color = Color(0.13, 0.14, 0.17)
	floor.material_override = fm
	floor.position = Vector3(0, CAP_FLOOR, 0)
	cap_root.add_child(floor)
	var theta := cap_turns * TAU
	var ex: Array = _cap_exit(theta)
	var rc := CAP_POST_R + CAP_ROPE_R
	# pulley 1 (your side): rope leaves its top heading +x toward the post
	var p1 := Vector3(-CAP_D, CAP_Y0 - CAP_PR, rc)
	# pulley 2 (load side): along the exit tangent
	var p2: Vector3 = (ex[0] as Vector3) + (ex[1] as Vector3) * CAP_D - Vector3(0, CAP_PR, 0)
	for pair in [[p1, Vector3(1, 0, 0)], [p2, ex[1]]]:
		var wheel := MeshInstance3D.new()
		var wc := CylinderMesh.new(); wc.top_radius = CAP_PR; wc.bottom_radius = CAP_PR; wc.height = 0.07
		wheel.mesh = wc; wheel.material_override = metal
		var dirv: Vector3 = pair[1]
		var axis := dirv.cross(Vector3.UP).normalized()      # wheel turns in the plane of the rope
		wheel.basis = Basis.looking_at(axis, Vector3.UP) * Basis(Vector3.RIGHT, PI / 2.0)
		wheel.position = pair[0]
		cap_root.add_child(wheel)
		# little stand so the pulley isn't floating
		var stand := MeshInstance3D.new()
		var sc := CylinderMesh.new(); sc.top_radius = 0.03; sc.bottom_radius = 0.03; sc.height = (pair[0] as Vector3).y - CAP_FLOOR + 0.0
		stand.mesh = sc; stand.material_override = metal
		stand.position = (pair[0] as Vector3) - axis * 0.09 - Vector3(0, sc.height * 0.5, 0)
		cap_root.add_child(stand)
	cap_rope_view = RopeView.new(); cap_rope_view.radius = CAP_ROPE_R
	cap_root.add_child(cap_rope_view)
	cap_cut_view = RopeView.new(); cap_cut_view.radius = CAP_ROPE_R
	cap_root.add_child(cap_cut_view)
	cap_load_node = _cap_weight(cap_load, 0.25 + 0.3 * pow(cap_load / 1000.0, 1.0 / 3.0))
	cap_counter_node = _cap_weight(cap_counter, 0.12 + 0.12 * pow(cap_counter / 30.0, 1.0 / 3.0))
	cap_banner = Label3D.new()
	cap_banner.font_size = 96
	cap_banner.pixel_size = 0.005
	cap_banner.outline_size = 16
	cap_banner.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	cap_banner.position = Vector3(0, CAP_Y0 + 1.3, 0)
	cap_root.add_child(cap_banner)

func _cap_weight(kg: float, size: float) -> Node3D:
	var n := Node3D.new()
	var box := MeshInstance3D.new()
	var bm := BoxMesh.new(); bm.size = Vector3(size, size, size)
	box.mesh = bm
	var mm := StandardMaterial3D.new(); mm.albedo_color = Color(0.35, 0.36, 0.40); mm.metallic = 0.6
	box.material_override = mm
	box.position = Vector3(0, -size * 0.5, 0)
	n.add_child(box)
	var lab := Label3D.new()
	lab.text = ("%.0f kg" % kg) if kg >= 10 else ("%.1f kg" % kg)
	lab.font_size = 44; lab.pixel_size = 0.004; lab.outline_size = 8
	lab.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	lab.position = Vector3(0, -size * 0.5, size * 0.5 + 0.05)
	n.add_child(lab)
	cap_root.add_child(n)
	return n

## Tensions (N). Holding still: your side carries m·g, the load side M·g, and
## friction takes the difference over part of the wrap. Slipping: the two sides
## are linked by the capstan equation and both weights accelerate.
func _cap_tensions() -> Array:
	var m := cap_counter; var M := cap_load
	var k := exp(cap_mu * cap_turns * TAU)
	if cap_phase != "running" or cap_outcome == "holds":
		return [m * G, M * G]
	if cap_outcome == "slips":
		var th := m * (G + cap_a)
		return [th, th * k]
	if cap_outcome == "lifts":
		var tl := M * (G + cap_a)
		return [tl * k, tl]
	return [0.0, 0.0]    # snapped

func _capstan_go() -> void:
	if cap_phase != "ready":
		_capstan_reset()
	var m := cap_counter; var M := cap_load
	var k := exp(cap_mu * cap_turns * TAU)
	var strength: float = ROPES[cap_rope][1] * 1000.0
	cap_v = 0.0
	if maxf(m, M) * G > strength:
		cap_outcome = "snaps"
		cap_a = G
	elif M <= m * k and m <= M * k:
		cap_outcome = "holds"
		cap_a = 0.0
	elif M > m * k:
		cap_outcome = "slips"
		cap_a = G * (M - m * k) / (M + m * k)
	else:
		cap_outcome = "lifts"
		cap_a = G * (m - M * k) / (m + M * k)
	cap_phase = "running"

func _capstan_tick(delta: float) -> void:
	if cap_phase != "running":
		return
	match cap_outcome:
		"slips":
			cap_v += cap_a * delta; cap_s += cap_v * delta
		"lifts":
			cap_v += cap_a * delta; cap_s -= cap_v * delta
		"snaps":
			cap_v += G * delta; cap_s += cap_v * delta
		"holds":
			cap_s = 0.0
	# stop when a weight reaches the floor or its pulley
	if cap_outcome != "holds":
		var load_y := _cap_load_rest_y() - cap_s
		var counter_y := _cap_counter_rest_y() + cap_s
		var load_size: float = 0.25 + 0.3 * pow(cap_load / 1000.0, 1.0 / 3.0)
		var counter_size: float = 0.12 + 0.12 * pow(cap_counter / 30.0, 1.0 / 3.0)
		var hit := false
		if load_y - load_size <= CAP_FLOOR:
			cap_s = _cap_load_rest_y() - load_size - CAP_FLOOR; hit = true
		if cap_outcome != "snaps" and counter_y >= CAP_Y0 - 2.0 * CAP_PR - 0.05:
			cap_s = CAP_Y0 - 2.0 * CAP_PR - 0.05 - _cap_counter_rest_y(); hit = true
		if cap_outcome == "lifts" and load_y >= CAP_Y0 - 2.0 * CAP_PR - 0.05:
			cap_s = _cap_load_rest_y() - (CAP_Y0 - 2.0 * CAP_PR - 0.05); hit = true
		if cap_outcome == "lifts" and counter_y - counter_size <= CAP_FLOOR:
			cap_s = -(_cap_counter_rest_y() - counter_size - CAP_FLOOR); hit = true
		if hit:
			cap_phase = "done"
	else:
		cap_phase = "done"
	_capstan_update()

func _cap_load_rest_y() -> float:
	return CAP_Y0 - 1.6
func _cap_counter_rest_y() -> float:
	return CAP_Y0 - 1.3
func _cap_load_top() -> float:
	return _cap_load_rest_y() - cap_s
func _cap_counter_top() -> float:
	return _cap_counter_rest_y() + cap_s

## Rebuild the rope (and weights) for the current state.
func _capstan_update() -> void:
	var theta := cap_turns * TAU
	var ex: Array = _cap_exit(theta)
	var exit_p: Vector3 = ex[0]
	var u: Vector3 = ex[1]
	var rc := CAP_POST_R + CAP_ROPE_R
	var tens: Array = _cap_tensions()
	var th: float = tens[0]
	var tl: float = tens[1]
	var snapped := cap_outcome == "snaps" and cap_phase != "ready"
	var counter_y := _cap_counter_rest_y() + cap_s * (0.0 if snapped else 1.0)
	var load_y := _cap_load_rest_y() - cap_s
	var pts := PackedVector3Array()
	var t := PackedFloat32Array()
	var step := 0.03
	# your weight, straight up to pulley 1
	var p1c := Vector3(-CAP_D, CAP_Y0 - CAP_PR, rc)
	var down1 := Vector3(-CAP_D - CAP_PR, counter_y, rc)
	var up1 := Vector3(-CAP_D - CAP_PR, CAP_Y0 - CAP_PR, rc)
	_cap_line(pts, t, down1, up1, th, step)
	for k in 13:      # over the pulley: from its left side to its top
		var a := PI - PI * 0.5 * k / 12.0
		pts.append(p1c + Vector3(cos(a), sin(a), 0) * CAP_PR); t.append(th)
	# across to the post
	_cap_line(pts, t, Vector3(-CAP_D, CAP_Y0, rc), Vector3(0, CAP_Y0, rc), th, step)
	# the wrap: from your side, friction builds tension up toward the load side
	var n := maxi(int(theta * rc / 0.02), 4)
	for k in range(1, n + 1):
		var psi := theta * k / n
		var phi := PI / 2.0 - psi
		pts.append(Vector3(rc * cos(phi), CAP_Y0 + CAP_PITCH * psi / TAU, rc * sin(phi)))
		t.append(minf(th * exp(cap_mu * psi), tl) if not snapped else 0.0)
	var wrap_end := pts.size()
	# out to pulley 2, over it, down to the load
	var p2c := exit_p + u * CAP_D - Vector3(0, CAP_PR, 0)
	var load_pts := PackedVector3Array()
	var load_t := PackedFloat32Array()
	_cap_line(load_pts, load_t, exit_p, exit_p + u * CAP_D, tl, step)
	for k in 13:
		var a := PI * 0.5 - PI * 0.5 * k / 12.0
		load_pts.append(p2c + (u * cos(a) + Vector3.UP * sin(a)) * CAP_PR); load_t.append(tl)
	var drop_top := p2c + u * CAP_PR
	_cap_line(load_pts, load_t, drop_top, Vector3(drop_top.x, load_y, drop_top.z), tl, step)
	var ref := maxf(maxf(th, tl), 1.0)
	if snapped:
		# the rope parts where it was under the most tension: as it leaves the post
		var cols := PackedColorArray()
		for x in t: cols.append(RopeView.tension_color(0.05))
		cap_rope_view.build(pts.slice(0, wrap_end), cols.slice(0, wrap_end), step)
		var lp := PackedVector3Array()
		var off := Vector3(0, -cap_s, 0)
		for k in range(load_pts.size() / 2, load_pts.size()):
			lp.append(load_pts[k] + off)
		var lc := PackedColorArray(); lc.resize(lp.size()); lc.fill(RopeView.tension_color(0.05))
		cap_cut_view.build(lp, lc, step)
	else:
		pts.append_array(load_pts); t.append_array(load_t)
		var cols := PackedColorArray()
		for x in t: cols.append(RopeView.tension_color(x / ref))
		# stripes travel with the rope as it runs
		cap_rope_view.stripe_offset = cap_s
		cap_rope_view.build(pts, cols, step)
		cap_cut_view.build(PackedVector3Array(), PackedColorArray(), step)
	cap_counter_node.position = Vector3(-CAP_D - CAP_PR, counter_y, rc)
	cap_load_node.position = Vector3(drop_top.x, load_y, drop_top.z)
	# graph + numbers
	cap_graph.mu = cap_mu; cap_graph.theta = theta; cap_graph.load = cap_load
	cap_graph.queue_redraw()
	var k2 := exp(cap_mu * theta)
	var need_turns := log(cap_load / cap_counter) / cap_mu / TAU if cap_load > cap_counter else 0.0
	var strength: float = ROPES[cap_rope][1] * 1000.0
	cap_banner.text = {"holds": "HOLDS ✓", "slips": "SLIPS ↓", "lifts": "LIFTS ↑", "snaps": "SNAP!"}.get(cap_outcome, "") if cap_phase != "ready" else ""
	cap_banner.modulate = {"holds": Color(0.55, 0.95, 0.6), "slips": Color(1.0, 0.7, 0.3), "lifts": Color(0.6, 0.8, 1.0), "snaps": Color(1.0, 0.35, 0.3)}.get(cap_outcome, Color.WHITE)
	if readout:
		var lines := []
		lines.append("Your %.1f kg can hold up to %.1f kg × e^(μθ) = %.1f × %.1f = [b]%s[/b] with %.2f turns at μ = %.2f." % [cap_counter, cap_counter, cap_counter, k2, _kg(cap_counter * k2), cap_turns, cap_mu])
		if cap_load > cap_counter:
			lines.append("To hold %s you need e^(μθ) ≥ %.0f, so θ ≥ ln(%.0f)/μ = %.1f turns." % [_kg(cap_load), cap_load / cap_counter, cap_load / cap_counter, need_turns])
		lines.append("Rope: %s, breaks at about %.1f kN ≈ %s. The load side carries %s." % [ROPES[cap_rope][0], ROPES[cap_rope][1], _kg(strength / G), _kg(cap_load)])
		readout.text = "\n".join(lines).replace("[b]", "").replace("[/b]", "")
	match cap_outcome if cap_phase != "ready" else "":
		"holds": caption.text = "[color=#8fe3a0][b]Holds.[/b][/color] Friction around the post makes up the difference between %s and %s." % [_kg(cap_counter), _kg(cap_load)]
		"slips": caption.text = "[color=#ffb060][b]Slips![/b][/color] Not enough wrap: %s × %.1f = %s of grip isn't enough for %s. Add turns or friction." % [_kg(cap_counter), k2, _kg(cap_counter * k2), _kg(cap_load)]
		"lifts": caption.text = "[b]Lifts![/b] Your side is heavier than the load even after friction: %s beats %s × %.1f." % [_kg(cap_counter), _kg(cap_load), k2]
		"snaps": caption.text = "[color=#ff6b5a][b]Snap![/b][/color] %s on the load side is more than %s can take (≈%s). No amount of wrapping helps: pick a stronger rope." % [_kg(maxf(cap_load, cap_counter)), ROPES[cap_rope][0], _kg(strength / G)]
		_: caption.text = "Set the turns, friction and rope, then press [b]⬇ Let go![/b] Will %s hold %s?" % [_kg(cap_counter), _kg(cap_load)]

static func _cap_line(pts: PackedVector3Array, t: PackedFloat32Array, a: Vector3, b: Vector3, tension: float, step: float) -> void:
	var n := maxi(int(a.distance_to(b) / step), 1)
	for k in range(0 if pts.is_empty() else 1, n + 1):
		pts.append(a.lerp(b, float(k) / n)); t.append(tension)

static func _kg(v: float) -> String:
	if v >= 100.0:
		return "%.0f kg" % v
	if v >= 1.0:
		return "%.1f kg" % v
	return "%.0f g" % (v * 1000.0)

# ---------------------------------------------------------------------------
# 4. Reef vs granny
# ---------------------------------------------------------------------------
func _setup_reef_granny() -> void:
	rg_started = false
	rg_time = 0.0
	_add_button("Pull!", _rg_start)
	_add_button("Reset", func() -> void: _set_section(3))
	_add_slider("Rope friction μ", 0.1, 0.8, 0.05, rg_mu, "%.2f", func(v: float) -> void:
		rg_mu = v
		for s in sims:
			s.sim.mu_static = v; s.sim.mu_kinetic = v)
	var cb := CheckBox.new()
	cb.text = "Show tension"
	cb.button_pressed = show_tension
	cb.toggled.connect(func(on: bool) -> void: show_tension = on)
	controls.add_child(cb)
	_add_readout()
	var reef := _make_sim(KnotShapes.reef(), Vector3(0, 0.85, 0), "REEF", true)
	var gran := _make_sim(KnotShapes.granny(), Vector3(0, -0.85, 0), "GRANNY", true)
	for s in sims:
		s.sim.mu_static = rg_mu; s.sim.mu_kinetic = rg_mu
	for s in [reef, gran]:
		var l := Label3D.new()
		l.text = s.label
		l.font_size = 56
		l.pixel_size = 0.004
		l.position = s.offset + Vector3(0, 0.55, 0)
		world.add_child(l)
	_apply_pull_forces()
	cam_yaw = 0.0; cam_pitch = 0.0
	_frame_points(_all_rope_points(), 1.05)
	info.text = RG_INFO
	caption.text = "Top: reef knot. Bottom: granny knot. Same ropes, same friction, same pull: one strand of each rope (white balls) is hauled outward."

func _rg_start() -> void:
	rg_started = true
	rg_time = 0.0
	rg_hist = [[], []]
	_apply_pull_forces()

func _rg_sep(s: Dictionary) -> float:
	var sim: RopeSim = s.sim
	return sim.pos[sim.rope_end(1, 0)].x - sim.pos[sim.rope_end(0, 0)].x

func _rg_readout() -> void:
	if readout == null:
		return
	if not rg_started:
		readout.text = "Press Pull! to load both knots."
		return
	if rg_time < RG_SETTLE:
		readout.text = "Tightening… verdict in %.0f s" % (RG_SETTLE - rg_time)
		return
	var parts := []
	for k in 2:
		var h: Array = rg_hist[k]
		var rate := 0.0
		if h.size() > 1:
			rate = (float(h[h.size() - 1][1]) - float(h[0][1])) / maxf(float(h[h.size() - 1][0]) - float(h[0][0]), 0.01)
		var sim: RopeSim = sims[k].sim
		var verdict := ""
		if sim.contact_count == 0:
			verdict = "CAME APART"
		elif rate < 0.005:
			verdict = "HOLDING  (%.0f mm/s)" % (maxf(rate, 0.0) * 1000.0)
		elif rate < 0.02:
			verdict = "creeping  (%.0f mm/s)" % (rate * 1000.0)
		else:
			verdict = "SLIPPING  (%.0f mm/s)" % (rate * 1000.0)
		parts.append("%s: %s" % [String(sims[k].label).capitalize(), verdict])
	readout.text = "      ".join(parts)

# ---------------------------------------------------------------------------
# 5. Knot or not? (topology)
# ---------------------------------------------------------------------------
func _setup_topology() -> void:
	_add_button("See it untied → 6", func() -> void: _set_section(SEC_UNTIE))
	topo_reveal = 1.0; topo_target = 1.0
	var open := KnotShapes.open_up(KnotShapes.trefoil_closed(0.3), 0.03, 0.7)
	topo_open_path = PackedVector3Array()
	for p in RopeSim.resample(KnotShapes.smooth(open, 2), TIE_STEP):
		topo_open_path.append(p + Vector3(-1.55, 0, 0))
	topo_closed_path = RopeSim.resample(KnotShapes.trefoil_closed(0.3), TIE_STEP)
	topo_open = RopeView.new()
	world.add_child(topo_open)
	topo_closed = RopeView.new()
	topo_closed.position = Vector3(1.55, 0, 0)
	world.add_child(topo_closed)
	var cols := PackedColorArray(); cols.resize(topo_closed_path.size()); cols.fill(ROPE_COLORS[1])
	topo_closed.build(topo_closed_path, cols, TIE_STEP, true)
	for pair in [[Vector3(-1.55, 1.25, 0), "Rope with free ends"], [Vector3(1.55, 1.25, 0), "Ends joined: a trefoil"]]:
		var l := Label3D.new()
		l.text = pair[1]
		l.font_size = 48
		l.pixel_size = 0.004
		l.position = pair[0]
		world.add_child(l)
	_frame(Vector3(0, 0.1, 0), 5.6, 0.0, 0.0)
	info.text = TOPO_INFO
	caption.text = "Left: an overhand knot in a rope. Right: the same knot with its ends fused into a loop."

func _update_topology(delta: float) -> void:
	topo_reveal = move_toward(topo_reveal, topo_target, delta * 0.22)
	var n := topo_open_path.size()
	var count := int(n * topo_reveal)
	var cols := PackedColorArray(); cols.resize(n); cols.fill(ROPE_COLORS[0])
	for k in range(maxi(0, count - 12), count):
		cols[k] = cols[k].lerp(Color(1, 1, 0.85), 0.5)
	topo_open.build(topo_open_path, cols, TIE_STEP, false, maxi(count, 2))
	topo_closed.rotate_y(delta * 0.5)

# ---------------------------------------------------------------------------
# 6. Sandbox
# ---------------------------------------------------------------------------
const SB_PRESETS := [
	["Straight rope", "straight"],
	["Overhand", "overhand"],
	["Figure-eight", "figure_eight"],
	["Reef (2 ropes)", "reef"],
	["Granny (2 ropes)", "granny"],
	["Square = overhand + mirror overhand", "chain_square"],
	["Granny = overhand + overhand", "chain_granny"],
	["Three overhands in a row", "chain_three"],
]
const SB_MAX_PARTICLES := 1100
const SB_TOOLS := [["grab", "✋ Grab"], ["pin", "📌 Pin"], ["ring", "◎ Ring"], ["mirror", "⇋ Mirror"], ["pull", "➜ Pull"], ["cut", "✂ Cut"], ["post", "● Post"]]

var sb_tool := "grab"
var sb_preset := 1
var sb_paused := false
var sb_slow := false
var sb_ref := 1.0
var sb_hover := Vector2(-1, -1)
var sb_pull_index := -1
var sb_pull_mouse := Vector2.ZERO
var sb_forces := {}        # particle index -> Vector3 force (N)
var sb_pins := {}          # particle index -> true
var sb_pin_drag := -1      # pin being dragged
var sb_pin_press := Vector2.ZERO
var sb_pin_was_pinned := false
var sb_pin_moved := false
var sb_ring_drag := -1     # id of the ring being dragged
var sb_saved_mass := {}
var sb_arrows: MeshInstance3D
var sb_marks: Node3D
var sb_post_nodes: Node3D
var sb_floor: MeshInstance3D
var sb_spawned := 0
var sb_tool_buttons := {}
# mirror: two rope points linked so moving one moves the other, reflected
var mir_sel: Array = []            # picked particle indices (0..2) before confirming
var mir_axes := Vector3(1, 0, 1)   # 1 = mirror that axis, 0 = copy the movement
var mir_active := false
var mir_a := -1
var mir_b := -1
var mir_a0 := Vector3.ZERO         # positions when mirroring started
var mir_b0 := Vector3.ZERO
var mir_centre := Vector3.ZERO     # the fixed mirror point (midpoint at the start)
var mir_drag := -1                 # which member is being dragged
var mir_saved_w := {}              # inverse masses to restore afterwards
var mir_vis: Node3D
var mir_button: Button
# knot recognition
var kid_busy := false
var kid_task := -1                 # WorkerThreadPool task id while a check runs
var kid_timer := 0.0
var kid_results: Array = []        # per rope: result dictionaries
var kid_last_names: Array = []
# recording / replay / optimise
var rec_state := "idle"            # idle | recording | replaying | optimizing
var recorder: KnotRecording.Recorder
var rec_last: Dictionary = {}      # most recent recording (yours or loaded)
var rec_opt: Dictionary = {}       # optimised version of it
var rec_player: KnotRecording.Player
var rec_settle := 0
var rec_fast := false
var rec_status: Label
var rec_buttons := {}
var rec_task := -1
var rec_dialog: FileDialog
## Browser builds that run on GitHub Pages have no threads and no real file
## system: background jobs run on the main thread, Save downloads the JSON and
## Load uses the browser's file picker.
var HAS_THREADS := not OS.has_feature("web") or OS.has_feature("threads")
var IS_WEB := OS.has_feature("web")
var _web_load_cb: JavaScriptObject
var rec_saved_path := ""           # where the current recording was written
var rec_opt_saved_path := ""
const SB_N_PER_M := 15.0   # pull arrow: newtons per metre of drag

func _setup_sandbox() -> void:
	sb_forces.clear(); sb_pins.clear(); sb_saved_mass.clear()
	sb_spawned = 0; sb_pull_index = -1; sb_paused = false; sb_pin_drag = -1; sb_ring_drag = -1
	mir_sel.clear(); mir_active = false; mir_a = -1; mir_b = -1; mir_drag = -1; mir_saved_w.clear()
	kid_results.clear(); kid_last_names.clear(); kid_timer = 0.0
	if rec_state == "recording" or rec_state == "replaying":
		rec_state = "idle"
	var outer := controls
	var rows := VBoxContainer.new()
	rows.add_theme_constant_override("separation", 8)
	rows.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	controls.add_child(rows)
	# row 1: build things
	var row1 := HFlowContainer.new()
	row1.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row1.add_theme_constant_override("h_separation", 10)
	row1.add_theme_constant_override("v_separation", 6)
	rows.add_child(row1)
	controls = row1
	var pick := OptionButton.new()
	for p in SB_PRESETS:
		pick.add_item(p[0])
	pick.selected = sb_preset
	pick.custom_minimum_size = Vector2(220, 34)
	pick.clip_text = true
	pick.item_selected.connect(func(i: int) -> void: sb_preset = i)
	controls.add_child(pick)
	_add_button("+ Add", _sandbox_add)
	_add_button("Clear all", func() -> void: _set_section(SEC_SB))
	controls.add_child(VSeparator.new())
	var group := ButtonGroup.new()
	for t in SB_TOOLS:
		var b := Button.new()
		b.text = t[1]
		b.toggle_mode = true
		b.button_group = group
		b.button_pressed = (t[0] == sb_tool)
		b.custom_minimum_size = Vector2(0, 34)
		var tool_name: String = t[0]
		b.pressed.connect(func() -> void:
			sb_tool = tool_name
			_sandbox_hint())
		controls.add_child(b)
		sb_tool_buttons[t[0]] = b
	var axes_lab := Label.new()
	axes_lab.text = "  Mirror axes:"
	controls.add_child(axes_lab)
	for ax in ["X", "Y", "Z"]:
		var c := CheckBox.new()
		c.text = ax
		var idx := ["X", "Y", "Z"].find(ax)
		c.button_pressed = mir_axes[idx] > 0.5
		c.toggled.connect(func(on: bool) -> void:
			mir_axes[idx] = 1.0 if on else 0.0
			_mirror_refresh_visual())
		controls.add_child(c)
	mir_button = Button.new()
	mir_button.text = "Stop mirroring"
	mir_button.disabled = true
	mir_button.custom_minimum_size = Vector2(0, 34)
	mir_button.pressed.connect(_mirror_stop)
	controls.add_child(mir_button)
	# row 2: world settings
	var row2 := HFlowContainer.new()
	row2.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row2.add_theme_constant_override("h_separation", 14)
	row2.add_theme_constant_override("v_separation", 6)
	rows.add_child(row2)
	controls = row2
	_add_slider("Friction μ", 0.0, 1.0, 0.05, friction, "%.2f", func(v: float) -> void:
		friction = v
		for s2 in sims:
			s2.sim.mu_static = v; s2.sim.mu_kinetic = v; s2.sim.post_friction = v)
	_add_slider("Stiffness", 0.0, 0.05, 0.005, 0.005, "%.3f", func(v: float) -> void:
		for s2 in sims:
			s2.sim.bend_stiffness = v)
	var grav := CheckBox.new()
	grav.text = "Gravity + floor"
	grav.toggled.connect(func(on: bool) -> void:
		for s2 in sims:
			s2.sim.gravity = Vector3(0, -9.81, 0) if on else Vector3.ZERO
			s2.sim.floor_enabled = on
		sb_floor.visible = on)
	controls.add_child(grav)
	var slow := CheckBox.new()
	slow.text = "Slow-mo"
	slow.toggled.connect(func(on: bool) -> void: sb_slow = on)
	controls.add_child(slow)
	var pause := Button.new()
	pause.text = "⏸ Pause"
	pause.custom_minimum_size = Vector2(0, 34)
	pause.pressed.connect(func() -> void:
		sb_paused = not sb_paused
		pause.text = "▶ Play" if sb_paused else "⏸ Pause")
	controls.add_child(pause)
	var cb := CheckBox.new()
	cb.text = "Show tension"
	cb.button_pressed = show_tension
	cb.toggled.connect(func(on: bool) -> void: show_tension = on)
	controls.add_child(cb)
	_add_legend()
	# row 3: recording
	var row3 := HFlowContainer.new()
	row3.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row3.add_theme_constant_override("h_separation", 10)
	row3.add_theme_constant_override("v_separation", 6)
	rows.add_child(row3)
	controls = row3
	rec_buttons.clear()
	rec_buttons["record"] = _add_button("● Record (from straight rope)", _rec_start)
	rec_buttons["stop"] = _add_button("■ Stop", _rec_stop)
	rec_buttons["replay"] = _add_button("▶ Replay mine", func() -> void: _rec_replay(rec_last))
	rec_buttons["optimize"] = _add_button("⚡ Optimize", _rec_optimize)
	rec_buttons["replay_opt"] = _add_button("▶ Replay optimized", func() -> void: _rec_replay(rec_opt))
	var fast := CheckBox.new()
	fast.text = "4× speed"
	fast.button_pressed = rec_fast
	fast.toggled.connect(func(on: bool) -> void: rec_fast = on)
	controls.add_child(fast)
	rec_buttons["save"] = _add_button("💾 Save", _rec_save)
	rec_buttons["load"] = _add_button("📂 Load", _rec_load)
	rec_status = Label.new()
	rec_status.add_theme_font_size_override("font_size", 13)
	rec_status.add_theme_color_override("font_color", Color(0.8, 0.82, 0.86))
	controls.add_child(rec_status)
	controls = outer
	_add_readout()
	_rec_refresh_ui()

	# one simulation holds everything, so all ropes interact
	var sim := RopeSim.new()
	sim.damping = 0.998
	sim.bend_stiffness = 0.005
	sim.mu_static = friction; sim.mu_kinetic = friction; sim.post_friction = friction
	sims.append({"sim": sim, "views": [], "dirs": {}, "offset": Vector3.ZERO, "label": "", "one_strand": false})
	sb_arrows = MeshInstance3D.new()
	sb_arrows.mesh = ImmediateMesh.new()
	var am := StandardMaterial3D.new()
	am.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	am.vertex_color_use_as_albedo = true
	am.no_depth_test = true
	sb_arrows.material_override = am
	world.add_child(sb_arrows)
	sb_marks = Node3D.new(); world.add_child(sb_marks)
	mir_vis = Node3D.new(); world.add_child(mir_vis)
	sb_post_nodes = Node3D.new(); world.add_child(sb_post_nodes)
	sb_floor = MeshInstance3D.new()
	var pm := PlaneMesh.new(); pm.size = Vector2(30, 6)
	sb_floor.mesh = pm
	var fm := StandardMaterial3D.new(); fm.albedo_color = Color(0.16, 0.17, 0.20)
	sb_floor.material_override = fm
	sb_floor.position = Vector3(0, sim.floor_y, 0)
	sb_floor.visible = false
	world.add_child(sb_floor)
	_frame(Vector3.ZERO, 6.5, 0.0, 0.0)
	info.text = SANDBOX_INFO
	_sandbox_add()

func _sandbox_add() -> void:
	if rec_state == "recording" or rec_state == "replaying":
		caption.text = "[color=#ff9b8a]Recordings use a single straight rope, so adding rope is off while recording or replaying.[/color]"
		return
	var sim: RopeSim = sims[0].sim
	var kind: String = SB_PRESETS[sb_preset][1]
	var shape: Array
	match kind:
		"straight": shape = [PackedVector3Array([Vector3(-1.8, 0, 0), Vector3(1.8, 0, 0)])]
		"overhand": shape = KnotShapes.overhand()
		"figure_eight": shape = KnotShapes.figure_eight()
		"reef": shape = KnotShapes.reef()
		"granny": shape = KnotShapes.granny()
		"chain_square": shape = [KnotShapes.knot_chain([false, true])]
		"chain_granny": shape = [KnotShapes.knot_chain([false, false])]
		_: shape = [KnotShapes.knot_chain([false, false, true], 1.4, 0.6)]
	# centre the new item and stack items vertically
	var lo := Vector3(INF, INF, INF)
	var hi := -lo
	for r in shape:
		for p in r:
			lo = lo.min(p); hi = hi.max(p)
	var size_needed := 0
	for r in shape:
		size_needed += RopeSim.resample(r, sim.spacing).size()
	if sim.pos.size() + size_needed > SB_MAX_PARTICLES:
		caption.text = "[color=#ff9b8a]That's as much rope as the simulation can run smoothly. Clear something first.[/color]"
		return
	var slots := [0.0, -1.5, 1.5, -3.0, 3.0]   # first item centred, then alternate below/above
	var off := Vector3(0, slots[sb_spawned % slots.size()], 0) - (lo + hi) * 0.5 * Vector3(1, 1, 0)
	# nudge upward until the new rope doesn't overlap any post
	for attempt in 20:
		var clash := false
		for r in shape:
			for p in r:
				for c in sim.posts:
					if Vector2(p.x + off.x, p.y + off.y).distance_to(c) < sim.post_radius + sim.radius * 1.5:
						clash = true
		if not clash:
			break
		off.y += 0.3
	for r in shape:
		var moved := PackedVector3Array()
		for p in r:
			moved.append(p + off)
		sim.add_rope(moved)
	sb_spawned += 1
	_sandbox_hint()

func _sandbox_sync_views() -> void:
	var entry: Dictionary = sims[0]
	var sim: RopeSim = entry.sim
	var views: Array = entry.views
	while views.size() < sim.ropes.size():
		var v := RopeView.new()
		v.radius = sim.radius
		world.add_child(v)
		views.append(v)
	while views.size() > sim.ropes.size():
		(views.pop_back() as Node).queue_free()

func _sandbox_pick(mouse: Vector2, max_px := 16.0) -> int:
	var sim: RopeSim = sims[0].sim
	var best := max_px
	var idx := -1
	for i in sim.pos.size():
		if camera.is_position_behind(sim.pos[i]):
			continue
		var d := camera.unproject_position(sim.pos[i]).distance_to(mouse)
		if d < best:
			best = d; idx = i
	return idx

func _mouse_on_plane(mouse: Vector2, z := 0.0) -> Variant:
	return Plane(Vector3(0, 0, 1), z).intersects_ray(camera.project_ray_origin(mouse), camera.project_ray_normal(mouse))

func _sandbox_click(mb: InputEventMouseButton) -> void:
	var sim: RopeSim = sims[0].sim
	match sb_tool:
		"ring":
			if not mb.pressed:
				return   # releases are handled in _input
			var id := _sandbox_ring_at(mb.position)
			if id < 0:
				var i := _sandbox_pick(mb.position)
				if i < 0:
					return
				id = sim.add_ring(sim.pos[i])
			var k := sim.ring_index(id)
			sb_ring_drag = id
			grab_plane = Plane(-camera.global_transform.basis.z, sim.rings[k].c)
			drag_start = sim.rings[k].c
		"mirror":
			if mb.pressed:
				_mirror_click(mb.position)
		"pin":
			if not mb.pressed:
				return   # releases are handled in _input (they may happen off the view)
			# prefer grabbing an existing pin if one is near the cursor
			var i := -1
			var best := 18.0
			for k in sb_pins:
				var d := camera.unproject_position(sim.pos[k]).distance_to(mb.position)
				if d < best:
					best = d; i = k
			if i < 0:
				i = _sandbox_pick(mb.position)
			if i < 0:
				return
			sb_pin_was_pinned = sb_pins.has(i)
			if not sb_pin_was_pinned:
				sb_pins[i] = true
				sim.inv_mass[i] = 0.0
				sim.vel[i] = Vector3.ZERO
			sb_pin_drag = i
			sb_pin_press = mb.position
			sb_pin_moved = false
			grab_plane = Plane(-camera.global_transform.basis.z, sim.pos[i])
			drag_start = sim.pos[i]
		"cut":
			if not mb.pressed:
				return
			var i := _sandbox_pick(mb.position)
			if i >= 0:
				sim.cut_after(i)
		"post":
			if not mb.pressed:
				return
			var hit = _mouse_on_plane(mb.position)
			if hit == null:
				return
			var p2 := Vector2(hit.x, hit.y)
			for k in sim.posts.size():
				if (sim.posts[k] as Vector2).distance_to(p2) < sim.post_radius * 1.2:
					sim.posts.remove_at(k)
					_sandbox_rebuild_posts()
					return
			# don't drop a post on top of rope
			for p in sim.pos:
				if Vector2(p.x, p.y).distance_to(p2) < sim.post_radius + sim.radius * 1.5:
					caption.text = "[color=#ff9b8a]Put posts in empty space, then drag rope around them.[/color]"
					return
			sim.posts.append(p2)
			_sandbox_rebuild_posts()
		"pull":
			if mb.pressed:
				var i := _sandbox_pick(mb.position)
				sb_pull_index = i
				sb_pull_mouse = mb.position
			elif sb_pull_index >= 0:
				var i := sb_pull_index
				sb_pull_index = -1
				var p := sim.pos[i]
				var drag := camera.unproject_position(p).distance_to(mb.position)
				if drag < 10.0:
					sb_forces.erase(i)      # click without dragging removes a pull
					sim.force[i] = Vector3.ZERO
					return
				var hit = _mouse_on_plane(mb.position, p.z)
				if hit == null:
					return
				var f: Vector3 = ((hit as Vector3) - p) * SB_N_PER_M
				f = f.limit_length(sim.hold_max_tension)   # same strength limit as a hand
				sb_forces[i] = f
				sim.force[i] = f

func _sandbox_ring_at(mouse: Vector2) -> int:
	var sim: RopeSim = sims[0].sim
	for r in sim.rings:
		if camera.unproject_position(r.c).distance_to(mouse) < 18.0:
			return r.id
	return -1

func _sandbox_remove_pin_at(mouse: Vector2) -> bool:
	var rid := _sandbox_ring_at(mouse)
	if rid >= 0:
		(sims[0].sim as RopeSim).remove_ring(rid)
		return true
	var sim: RopeSim = sims[0].sim
	for k in sb_pins.keys():
		if camera.unproject_position(sim.pos[k]).distance_to(mouse) < 18.0:
			sb_pins.erase(k)
			sim.inv_mass[k] = 1.0 / sim.particle_mass
			if sb_pin_drag == k:
				sb_pin_drag = -1
			return true
	return false

func _sandbox_end_pin_drag() -> void:
	if sb_pin_drag < 0:
		return
	var sim: RopeSim = sims[0].sim
	# a click (no drag) on a pin that already existed removes it
	if sb_pin_was_pinned and not sb_pin_moved:
		sb_pins.erase(sb_pin_drag)
		sim.inv_mass[sb_pin_drag] = 1.0 / sim.particle_mass
	sb_pin_drag = -1

func _sandbox_rebuild_posts() -> void:
	var sim: RopeSim = sims[0].sim
	for c in sb_post_nodes.get_children():
		c.queue_free()
	for c in sim.posts:
		var m := MeshInstance3D.new()
		var cyl := CylinderMesh.new()
		cyl.top_radius = sim.post_radius; cyl.bottom_radius = sim.post_radius; cyl.height = 1.2
		m.mesh = cyl
		var mat := StandardMaterial3D.new(); mat.albedo_color = Color(0.45, 0.33, 0.22)
		m.material_override = mat
		m.rotation_degrees = Vector3(90, 0, 0)
		m.position = Vector3(c.x, c.y, 0)
		sb_post_nodes.add_child(m)

func _update_sandbox() -> void:
	if sims.is_empty():
		return
	var sim: RopeSim = sims[0].sim
	_sandbox_sync_views()
	# colour scale: the biggest tension around, smoothed so it doesn't flicker
	sb_ref = lerpf(sb_ref, maxf(sim.max_tension(), 0.5), 0.05)
	_update_sim_views()
	# arrows for applied pulls (+ the one being dragged)
	var im := sb_arrows.mesh as ImmediateMesh
	im.clear_surfaces()
	var arrows := []
	for i in sb_forces:
		if i < sim.pos.size():
			arrows.append([sim.pos[i], sb_forces[i] / SB_N_PER_M, Color(1.0, 0.6, 0.2)])
	if sb_pull_index >= 0:
		var p := sim.pos[sb_pull_index]
		var hit = _mouse_on_plane(sb_pull_mouse, p.z)
		if hit != null:
			arrows.append([p, (hit as Vector3) - p, Color(1, 1, 1)])
	if not arrows.is_empty():
		im.surface_begin(Mesh.PRIMITIVE_LINES)
		for a in arrows:
			var p0: Vector3 = a[0]
			var v: Vector3 = a[1]
			var col: Color = a[2]
			var tip := p0 + v
			var side := v.cross(Vector3(0, 0, 1)).normalized() * minf(v.length() * 0.15, 0.12)
			var back := -v.normalized() * minf(v.length() * 0.25, 0.2)
			for seg in [[p0, tip], [tip, tip + back + side], [tip, tip + back - side]]:
				im.surface_set_color(col); im.surface_add_vertex(seg[0])
				im.surface_set_color(col); im.surface_add_vertex(seg[1])
		im.surface_end()
	# pin markers (during a replay: whatever the recording is holding)
	var pins := sb_pins.keys()
	if rec_state == "replaying":
		pins = []
		for i in sim.inv_mass.size():
			if sim.inv_mass[i] == 0.0:
				pins.append(i)
	while sb_marks.get_child_count() < pins.size():
		var m := MeshInstance3D.new()
		var bm := BoxMesh.new(); bm.size = Vector3.ONE * sim.radius * 3.0
		m.mesh = bm
		var mat := StandardMaterial3D.new(); mat.albedo_color = Color(0.95, 0.95, 1.0)
		mat.emission_enabled = true; mat.emission = Color(0.5, 0.5, 0.6)
		m.material_override = mat
		sb_marks.add_child(m)
	for k in sb_marks.get_child_count():
		var m := sb_marks.get_child(k) as Node3D
		m.visible = k < pins.size()
		if m.visible:
			m.position = sim.pos[pins[k]]
	_mirror_refresh_visual()
	_update_rings_visual()
	_knot_id_tick()
	# readout: hover tension + totals
	var txt := "%d ropes · %d beads · %d rope-on-rope contacts" % [sim.ropes.size(), sim.pos.size(), sim.contact_count]
	if sb_paused:
		txt = "PAUSED · " + txt
	if sim.hold_limited:
		txt = "✋ Hand at its limit (%.0f N): the rope won't stretch any further   ·   " % sim.hold_max_tension + txt
	var h := _sandbox_pick(sb_hover, 14.0) if sb_hover.x >= 0 else -1
	if h >= 0:
		txt = "Tension here: %.1f N   ·   " % sim.particle_tension(h) + txt
	if readout:
		readout.text = _drag_depth_text() + txt + _knot_id_text()

## Scripted setup used for screenshots: square knot as two overhands,
## one end pinned, the other pulled, plus a rope draped over a post.
func _sandbox_demo() -> void:
	_set_section(SEC_SB)
	var sim: RopeSim = sims[0].sim
	sim.clear()
	sims[0].views.clear()
	sb_spawned = 0
	sb_preset = 5
	_sandbox_add()
	var a := sim.rope_end(0, 0)
	var b := sim.rope_end(0, 1)
	sb_pins[a] = true; sim.inv_mass[a] = 0.0
	sb_forces[b] = Vector3(14, 0, 0); sim.force[b] = sb_forces[b]
	sb_preset = 0
	_sandbox_add()
	var ry := sim.pos[sim.rope_end(1, 0)].y
	sim.posts.append(Vector2(0, ry - 0.4))
	_sandbox_rebuild_posts()
	_frame(Vector3(0.8, 0.6, 0), 9.0)
	var c := sim.rope_end(1, 0)
	var d := sim.rope_end(1, 1)
	sb_forces[c] = Vector3(0, -1, 0) * 6.0; sim.force[c] = sb_forces[c]
	sb_forces[d] = Vector3(0, -1, 0) * 2.0; sim.force[d] = sb_forces[d]

func _sandbox_hint() -> void:
	var hints := {
		"grab": "✋ Grab: left-drag rope. While holding: SCROLL for depth (over/under), press X / Y / Z to lock movement to an axis (again to unlock). Right-click a pin to remove it.",
		"pin": "📌 Pin: click rope to pin it, drag a pin to move it (SCROLL while dragging for depth). Right-click a pin (or click it without dragging) to remove it.",
		"pull": "➜ Pull: drag from the rope to set a constant pulling force (longer arrow = harder; %.0f N per metre). Click a pulled point without dragging to remove it. Right-click while dragging to cancel." % SB_N_PER_M,
		"ring": "◎ Ring (sliding pin): click rope to thread a ring on it; the rope can slide through but not sideways. Drag a ring to move it (scroll for depth, X/Y/Z to lock). Right-click a ring to remove it.",
		"mirror": "⇋ Mirror: click two points (e.g. both ends). The mirror point appears halfway between them; click anywhere to confirm. Then drag either one, and SCROLL for depth: the other copies the move, reflected on the ticked axes. Right-click a linked point to stop.",
		"cut": "✂ Cut: click rope to cut it there. Cut a loaded knot and watch the tension vanish.",
		"post": "● Post: click empty space to add a post (click a post to remove it). Drag rope around it to try the capstan effect.",
	}
	caption.text = hints.get(sb_tool, "")

const SANDBOX_INFO := "[b]Sandbox[/b]\n\nEverything here is in one simulation, so ropes, knots and posts all interact.\n\n[b]Experiments to try[/b]\n• [b]Capstan:[/b] add a straight rope and a post. Drape the rope over the post, pull one end hard and the other gently. Add a second wrap and watch how much less the gentle end needs.\n• [b]Cut the tension:[/b] pull a knot tight, then cut one strand. Where does the colour go?\n• [b]Composite knots:[/b] add [i]Square = overhand + mirror overhand[/i], pin one end and pull the other. It tightens into two separate trefoil knots that slide along the rope.\n• [b]Friction 0:[/b] what still holds, and what falls apart?\n\n[b]Tie one yourself[/b]\n1. Add a straight rope and pin two points near the middle.\n2. ⇋ Mirror: click both ends, click again to confirm.\n3. Drag one end and scroll: one end goes behind, the other comes in front. Swing them past each other through the middle to make a loop.\n4. Stop mirroring, pin one end, grab the other and thread it through the loop. [b]The key rule:[/b] go in on the [i]opposite[/i] side from how that end crossed. If it crossed [i]behind[/i], lift it toward you (scroll up), bring it over the loop's edge, then push it through to the back (scroll down). Go in on the same side and it just hooks the loop and slides out: no knot.\n5. Unpin, mirror the ends again and pull them apart.\nThe line under the tools names the knot it finds.\n\n[b]How it recognises knots[/b]\nIt joins the rope's ends far away (a mathematical knot is a closed loop), counts the crossings from a few viewpoints, simplifies, then computes the [b]Jones polynomial[/b], a fingerprint that stays the same however the rope is jiggled. That fingerprint is looked up in a table. It tells left- from right-handed, and square from granny.\n\n[b]Knots made of knots[/b]\nTying two knots one after the other in the same rope is what mathematicians call a [b]connected sum[/b], written K₁ # K₂.\n\n• Square knot = trefoil # [i]mirror[/i] trefoil\n• Granny knot = trefoil # trefoil\n\nEvery knot breaks down into [b]prime[/b] knots in exactly one way (Schubert, 1949), like whole numbers into primes. Some knot measurements add up under #: the [i]genus[/i] does (1 + 1 = 2 for both knots above). Knot polynomials multiply. The Alexander polynomial can't tell square from granny (both give (t² − t + 1)²), but the Jones polynomial can, because it notices that the square knot is its own mirror image and the granny isn't.\n\n[color=#8a8f99][i]Tension unit: newtons. Pull arrows apply a constant force. With gravity on, this rope is heavy (about 1.25 kg per metre, like thick mooring line).[/i][/color]"

# ---------------------------------------------------------------------------
# Sandbox: mirror pairs
# ---------------------------------------------------------------------------
func _mirror_click(mouse: Vector2) -> void:
	var sim: RopeSim = sims[0].sim
	if mir_active:
		caption.text = "Already mirroring. Drag either linked point, or press Stop mirroring first."
		return
	if mir_sel.size() == 2:
		# preview is showing: this click confirms
		_mirror_start()
		return
	var i := _sandbox_pick(mouse)
	if i < 0 or mir_sel.has(i):
		return
	mir_sel.append(i)
	if mir_sel.size() == 1:
		caption.text = "⇋ First point picked. Now click the second point."
	else:
		var c := (sim.pos[mir_sel[0]] + sim.pos[mir_sel[1]]) * 0.5
		caption.text = "⇋ The mirror point is halfway between them (shown with the planes it reflects across). Tick the axes you want, then click anywhere to confirm."
	_mirror_refresh_visual()

func _mirror_start() -> void:
	var sim: RopeSim = sims[0].sim
	mir_a = mir_sel[0]; mir_b = mir_sel[1]
	mir_sel.clear()
	mir_a0 = sim.pos[mir_a]; mir_b0 = sim.pos[mir_b]
	mir_centre = (mir_a0 + mir_b0) * 0.5          # fixed for the whole session
	mir_saved_w = {mir_a: sim.inv_mass[mir_a], mir_b: sim.inv_mass[mir_b]}
	sim.inv_mass[mir_a] = 0.0; sim.inv_mass[mir_b] = 0.0   # held by your hand
	mir_active = true
	mir_button.disabled = false
	caption.text = "⇋ Mirroring. Drag either linked point; SCROLL while dragging to push it away (the other comes toward you). Crossing the mirror plane is fine. Right-click either linked point to stop."

func _mirror_stop() -> void:
	if not mir_active:
		mir_sel.clear()
		_mirror_refresh_visual()
		return
	var sim: RopeSim = sims[0].sim
	for i in mir_saved_w:
		if sb_pins.has(i):
			continue        # it was pinned before mirroring: keep it pinned
		sim.inv_mass[i] = mir_saved_w[i] if mir_saved_w[i] > 0.0 else 1.0 / sim.particle_mass
	mir_active = false
	mir_drag = -1
	mir_a = -1; mir_b = -1
	mir_button.disabled = true
	caption.text = "Mirroring stopped. The two points are free again. To make an overhand: thread one end through the loop, going in on the OPPOSITE side from how it crossed (crossed behind? come in over the top, then push through)."
	_mirror_refresh_visual()

## Right-click on a linked point ends mirroring; during selection it cancels.
func _mirror_right_click(mouse: Vector2) -> bool:
	var sim: RopeSim = sims[0].sim
	var pts: Array = [mir_a, mir_b] if mir_active else mir_sel
	for i in pts:
		if i >= 0 and camera.unproject_position(sim.pos[i]).distance_to(mouse) < 18.0:
			if mir_active:
				_mirror_stop()
			else:
				mir_sel.clear()
				_mirror_refresh_visual()
				caption.text = "Mirror selection cancelled."
			return true
	return false

func _mirror_try_drag(mouse: Vector2) -> bool:
	if not mir_active:
		return false
	var sim: RopeSim = sims[0].sim
	for i in [mir_a, mir_b]:
		if camera.unproject_position(sim.pos[i]).distance_to(mouse) < 18.0:
			mir_drag = i
			grab_plane = Plane(-camera.global_transform.basis.z, sim.pos[i])
			drag_start = sim.pos[i]
			return true
	return false

func _mirror_set(i: int, p: Vector3) -> void:
	var sim: RopeSim = sims[0].sim
	var me0 := mir_a0 if i == mir_a else mir_b0
	var other := mir_b if i == mir_a else mir_a
	var other0 := mir_b0 if i == mir_a else mir_a0
	var flip := Vector3(1.0 - 2.0 * mir_axes.x, 1.0 - 2.0 * mir_axes.y, 1.0 - 2.0 * mir_axes.z)
	# hand strength limit on both ends; keep them exact mirror images
	p = sim.limited_move(i, p)
	var q := other0 + (p - me0) * flip
	var q2 := sim.limited_move(other, q)
	if q2 != q:
		q = q2
		p = me0 + (q - other0) * flip      # the mirror map is its own inverse
	sim.pos[i] = p; sim.prev[i] = p
	sim.pos[other] = q; sim.prev[other] = q

func _mirror_refresh_visual() -> void:
	if mir_vis == null or sims.is_empty():
		return
	for c in mir_vis.get_children():
		c.queue_free()
	var sim: RopeSim = sims[0].sim
	var pts := []
	var centre := Vector3.ZERO
	if mir_active:
		pts = [mir_a, mir_b]; centre = mir_centre
	elif mir_sel.size() > 0:
		pts = mir_sel.duplicate()
		centre = sim.pos[mir_sel[0]] if mir_sel.size() == 1 else (sim.pos[mir_sel[0]] + sim.pos[mir_sel[1]]) * 0.5
	if pts.is_empty():
		return
	var cyan := Color(0.3, 0.9, 1.0)
	for i in pts:
		var m := MeshInstance3D.new()
		var sm := SphereMesh.new(); sm.radius = sim.radius * 2.2; sm.height = sim.radius * 4.4
		m.mesh = sm
		var mat := StandardMaterial3D.new(); mat.albedo_color = cyan; mat.emission_enabled = true; mat.emission = cyan * 0.6
		m.material_override = mat
		m.position = sim.pos[i]
		mir_vis.add_child(m)
	if pts.size() < 2:
		return
	var dot := MeshInstance3D.new()
	var dm := SphereMesh.new(); dm.radius = 0.06; dm.height = 0.12
	dot.mesh = dm
	var dmat := StandardMaterial3D.new(); dmat.albedo_color = Color(1, 1, 1); dmat.emission_enabled = true; dmat.emission = Color(0.8, 0.8, 0.8)
	dot.material_override = dmat
	dot.position = centre
	mir_vis.add_child(dot)
	# one translucent plane per mirrored axis
	var rots := [Vector3(0, 0, 90), Vector3(0, 0, 0), Vector3(90, 0, 0)]   # plane normal along x, y, z
	for ax in 3:
		if mir_axes[ax] < 0.5:
			continue
		var pl := MeshInstance3D.new()
		var pm := PlaneMesh.new(); pm.size = Vector2(2.4, 2.4)
		pl.mesh = pm
		var pmat := StandardMaterial3D.new()
		pmat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		pmat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		pmat.cull_mode = BaseMaterial3D.CULL_DISABLED
		pmat.albedo_color = Color(0.3, 0.9, 1.0, 0.12)
		pl.material_override = pmat
		pl.rotation_degrees = rots[ax]
		pl.position = centre
		mir_vis.add_child(pl)

# ---------------------------------------------------------------------------
# Sandbox: knot recognition (runs on a worker thread)
# ---------------------------------------------------------------------------
var kid_last_pos := PackedVector3Array()

## Knot recognition, only when it's worth doing: the rope has to have moved
## since the last check (otherwise the answer can't have changed) and be
## fairly still (a rope in motion will change again in a moment).
func _knot_id_tick() -> void:
	kid_timer += get_process_delta_time()
	if kid_busy or kid_timer < 1.5 or _is_dragging():
		return
	var sim: RopeSim = sims[0].sim
	var moved := sim.pos.size() != kid_last_pos.size()
	var fastest := 0.0
	for i in sim.pos.size():
		if not moved and sim.pos[i].distance_squared_to(kid_last_pos[i]) > 0.0004:   # 2 cm
			moved = true
		fastest = maxf(fastest, sim.vel[i].length_squared())
	if not moved and not kid_results.is_empty():
		kid_timer = 0.0
		return
	if fastest > 0.25 and kid_timer < 6.0:     # still moving faster than 0.5 m/s: wait (but not forever)
		return
	kid_timer = 0.0
	kid_last_pos = sim.pos.duplicate()
	var ropes := []
	for r in sim.ropes:
		ropes.append(sim.pos.slice(r.start, r.start + r.count))
	kid_busy = true
	if HAS_THREADS:
		kid_task = WorkerThreadPool.add_task(func() -> void:
			var res := []
			for pts in ropes:
				res.append(KnotID.identify_rope(pts))
			_knot_id_done.call_deferred(res))
	else:
		_knot_id_sliced(ropes)

## Browser build (no threads): one viewpoint per frame, so the work is spread
## thinly over ~11 frames instead of freezing the page for one long frame.
func _knot_id_sliced(ropes: Array) -> void:
	var res := []
	for pts in ropes:
		var views := []
		for k in KnotID.VIEWS:
			views.append(KnotID.identify_view(pts, k))
			await get_tree().process_frame
			if section != SEC_SB:
				kid_busy = false
				return
		res.append(KnotID.combine_views(views))
	_knot_id_done(res)

func _knot_id_done(res: Array) -> void:
	kid_busy = false
	if kid_task >= 0:
		WorkerThreadPool.wait_for_task_completion(kid_task)   # already finished; frees the task slot
		kid_task = -1
	if section != SEC_SB:
		return
	kid_results = res
	var names := []
	for r in res:
		names.append(r.get("name", ""))
	# announce a newly tied knot
	for k in names.size():
		var nm: String = names[k]
		var before: String = kid_last_names[k] if k < kid_last_names.size() else ""
		if nm != "" and nm != before and not nm.begins_with("no knot") and not before.is_empty():
			caption.text = "[color=#8fe3a0][b]🎉 You tied: %s[/b][/color]" % nm
	kid_last_names = names

func _knot_id_text() -> String:
	if kid_results.is_empty():
		return ""
	var parts := []
	for k in kid_results.size():
		var r: Dictionary = kid_results[k]
		var label := ("Rope %d: " % (k + 1)) if kid_results.size() > 1 else ""
		if not r.get("ok", false):
			parts.append(label + r.get("detail", "?"))
		elif r.name != "":
			parts.append(label + r.name)
		else:
			parts.append(label + "a knot not in my table (%d crossings, %s)" % [r.crossings, r.detail])
	return "\n🔍 " + "   ·   ".join(parts)

# ---------------------------------------------------------------------------
# Sandbox: recording, replay, optimisation
# ---------------------------------------------------------------------------
func _rec_fresh_straight_rope() -> void:
	# a clean sandbox holding just the straight rope (keeps your slider settings)
	var keep_preset := sb_preset
	sb_preset = 0
	_set_section(SEC_SB)
	sb_preset = keep_preset

func _rec_start() -> void:
	if rec_state != "idle":
		return
	_rec_fresh_straight_rope()
	var sim: RopeSim = sims[0].sim
	recorder = KnotRecording.Recorder.new()
	var r: Dictionary = sim.ropes[0]
	recorder.begin(sim, sim.pos[r.start], sim.pos[r.start + r.count - 1], 1.0 / 60.0)
	# rope endpoints define the straight rope; make_sim() rebuilds the same beads
	recorder.rec.rope = {"from": KnotRecording.v3(sim.pos[r.start]), "to": KnotRecording.v3(sim.pos[r.start + r.count - 1])}
	rec_state = "recording"
	caption.text = "[color=#ff8a8a]● Recording.[/color] Tie your knot, then press ■ Stop."
	_rec_refresh_ui()

func _rec_stop() -> void:
	if rec_state == "recording":
		rec_last = recorder.rec.duplicate(true)
		rec_last["knot"] = kid_last_names.duplicate()
		rec_opt = {}
		rec_opt_saved_path = ""
		rec_state = "idle"
		var st := KnotRecording.stats(rec_last)
		if IS_WEB:
			caption.text = "Recorded %.1f s, %d events. ▶ Replay it, ⚡ Optimize it, or 💾 Save to download it." % [st.seconds, st.events]
		else:
			rec_saved_path = _rec_write(rec_last, "recording")
			caption.text = "Recorded %.1f s, %d events. Saved as recordings/%s. ▶ Replay it or ⚡ Optimize it." % [st.seconds, st.events, rec_saved_path.get_file()]
	elif rec_state == "replaying":
		rec_state = "idle"
		caption.text = "Replay stopped."
	_rec_refresh_ui()

func _rec_replay(rec: Dictionary) -> void:
	if rec.is_empty() or rec_state != "idle":
		return
	_rec_fresh_straight_rope()
	_clear_axis_lock()
	grabbing = false; grab_sim = null
	var sim := KnotRecording.make_sim(rec)
	sims[0].sim = sim
	for v in sims[0].views:
		(v as Node).queue_free()
	sims[0].views.clear()
	rec_player = KnotRecording.Player.new(rec)
	rec_settle = KnotRecording.SETTLE
	rec_state = "replaying"
	kid_last_names.clear()
	caption.text = "▶ Replaying… (hands off: clicks on the rope are ignored until it finishes)"
	_rec_refresh_ui()

func _rec_replay_tick() -> void:
	var sim: RopeSim = sims[0].sim
	var posts_before := sim.posts.size()
	for k in (4 if rec_fast else 1):
		if not rec_player.done():
			rec_player.step(sim)
		elif rec_settle > 0:
			sim.step(rec_player.dt)
			rec_settle -= 1
		else:
			rec_state = "idle"
			kid_timer = 10.0      # identify the result straight away
			caption.text = "Replay finished. The line below names the knot it made."
			break
	if sim.posts.size() != posts_before:
		_sandbox_rebuild_posts()
	_rec_refresh_ui()

func _rec_optimize() -> void:
	if rec_last.is_empty() or rec_state != "idle":
		return
	rec_state = "optimizing"
	_rec_refresh_ui()
	var src := rec_last.duplicate(true)
	var progress := func(msg: String) -> void: _rec_progress.call_deferred(msg)
	var work := func() -> void:
		var result := KnotRecording.optimize(src, progress)
		_rec_optimized.call_deferred(result)
	if HAS_THREADS:
		rec_task = WorkerThreadPool.add_task(work)
	else:
		# web build: no threads. Show a message first, then do the work (the page pauses).
		caption.text = "⚡ Optimizing… the page will pause for a little while (the browser version can't do this in the background)."
		await get_tree().process_frame
		await get_tree().process_frame
		work.call()

func _rec_progress(msg: String) -> void:
	if rec_status:
		rec_status.text = "⚡ " + msg

func _rec_optimized(result: Dictionary) -> void:
	if rec_task >= 0:
		WorkerThreadPool.wait_for_task_completion(rec_task)
		rec_task = -1
	rec_state = "idle"
	if not result.ok:
		rec_opt = {}
		caption.text = "[color=#ff9b8a]Couldn't simplify this one without changing the knot (%s).[/color] %s" % [result.target, " ".join(result.notes)]
	else:
		rec_opt = result.rec
		if not IS_WEB:
			rec_opt_saved_path = _rec_write(rec_opt, "optimized")
		var b: Dictionary = result.before
		var a: Dictionary = result.after
		caption.text = "[color=#8fe3a0][b]⚡ Optimized:[/b][/color] %s  ·  %.1f s → %.1f s, hand travel %.1f m → %.1f m, %d → %d events.  %s  Verified by replay: same knot. %s" % [
			result.target, b.seconds, a.seconds, b.hand_path, a.hand_path, b.events, a.events, " ".join(result.notes),
			"💾 Save to download it." if IS_WEB else "Saved as recordings/%s." % rec_opt_saved_path.get_file()]
	_rec_refresh_ui()

## Recordings live in the project's own recordings/ folder. (If the project
## folder isn't writable, e.g. an exported build, fall back to user://.)
func _rec_dir() -> String:
	var dir := ProjectSettings.globalize_path("res://recordings")
	DirAccess.make_dir_recursive_absolute(dir)
	var probe := FileAccess.open(dir.path_join(".write_test"), FileAccess.WRITE)
	if probe != null:
		probe.close()
		DirAccess.remove_absolute(dir.path_join(".write_test"))
		return dir
	var fallback := ProjectSettings.globalize_path("user://recordings")
	DirAccess.make_dir_recursive_absolute(fallback)
	return fallback

func _rec_write(rec: Dictionary, kind: String) -> String:
	var stamp := Time.get_datetime_string_from_system().replace(":", "-").replace("T", "_")
	var path := _rec_dir().path_join("knot_%s_%s.json" % [stamp, kind])
	var fa := FileAccess.open(path, FileAccess.WRITE)
	if fa == null:
		caption.text = "[color=#ff9b8a]Couldn't save to %s[/color]" % path
		return ""
	fa.store_string(JSON.stringify(rec, "  ", false, true))
	fa.close()
	return path

func _rec_download(rec: Dictionary, kind: String) -> String:
	var stamp := Time.get_datetime_string_from_system().replace(":", "-").replace("T", "_")
	var name := "knot_%s_%s.json" % [stamp, kind]
	JavaScriptBridge.download_buffer(JSON.stringify(rec, "  ", false, true).to_utf8_buffer(), name, "application/json")
	return name

func _rec_save() -> void:
	if IS_WEB:
		var got := []
		if not rec_last.is_empty():
			got.append(_rec_download(rec_last, "recording"))
		if not rec_opt.is_empty():
			got.append(_rec_download(rec_opt, "optimized"))
		if not got.is_empty():
			caption.text = "Downloaded: %s" % ",  ".join(got)
		return
	# recordings already save themselves on Stop; this saves anything not yet on disk
	var saved := []
	if not rec_last.is_empty() and rec_saved_path == "":
		rec_saved_path = _rec_write(rec_last, "recording")
	if rec_saved_path != "":
		saved.append(rec_saved_path.get_file())
	if not rec_opt.is_empty() and rec_opt_saved_path == "":
		rec_opt_saved_path = _rec_write(rec_opt, "optimized")
	if rec_opt_saved_path != "":
		saved.append(rec_opt_saved_path.get_file())
	if not saved.is_empty():
		caption.text = "Saved in %s:  %s" % [_rec_dir(), ",  ".join(saved)]

func _rec_load() -> void:
	if IS_WEB:
		_web_load_cb = JavaScriptBridge.create_callback(_on_web_file_text)
		JavaScriptBridge.get_interface("window").knotLoadCallback = _web_load_cb
		JavaScriptBridge.eval("""
			(function () {
				var input = document.createElement('input');
				input.type = 'file';
				input.accept = '.json,application/json';
				input.onchange = function (e) {
					var f = e.target.files[0];
					if (f) { f.text().then(function (t) { window.knotLoadCallback(t, f.name); }); }
				};
				input.click();
			})();
		""", true)
		return
	if rec_dialog == null:
		rec_dialog = FileDialog.new()
		rec_dialog.file_mode = FileDialog.FILE_MODE_OPEN_FILE
		rec_dialog.access = FileDialog.ACCESS_FILESYSTEM
		rec_dialog.filters = PackedStringArray(["*.json ; Knot recordings"])
		rec_dialog.size = Vector2i(800, 500)
		rec_dialog.file_selected.connect(_rec_load_file)
		add_child(rec_dialog)
	rec_dialog.current_dir = _rec_dir()
	rec_dialog.popup_centered()

func _on_web_file_text(args: Array) -> void:
	_rec_load_text(str(args[0]), str(args[1]) if args.size() > 1 else "recording.json", "")

func _rec_load_file(path: String) -> void:
	_rec_load_text(FileAccess.get_file_as_string(path), path.get_file(), path)

func _rec_load_text(txt: String, name: String, path: String) -> void:
	var data = JSON.parse_string(txt)
	if typeof(data) != TYPE_DICTIONARY or data.get("format", "") != KnotRecording.FORMAT:
		caption.text = "[color=#ff9b8a]That file isn't a knot recording.[/color]"
		return
	rec_last = data
	rec_opt = {}
	rec_saved_path = path
	rec_opt_saved_path = ""
	caption.text = "Loaded %s (%.1f s). ▶ Replay it or ⚡ Optimize it." % [name, KnotRecording.stats(data).seconds]
	_rec_refresh_ui()

func _rec_refresh_ui() -> void:
	if rec_status == null or not is_instance_valid(rec_status):
		return
	var idle := rec_state == "idle"
	rec_buttons.record.disabled = not idle
	rec_buttons.stop.disabled = not (rec_state == "recording" or rec_state == "replaying")
	rec_buttons.replay.disabled = not idle or rec_last.is_empty()
	rec_buttons.optimize.disabled = not idle or rec_last.is_empty()
	rec_buttons.replay_opt.disabled = not idle or rec_opt.is_empty()
	rec_buttons.save.disabled = not idle or rec_last.is_empty()
	rec_buttons.load.disabled = not idle
	match rec_state:
		"recording":
			rec_status.text = "● REC %.1f s · %d events" % [recorder.frame / 60.0, (recorder.rec.events as Array).size()]
			rec_status.add_theme_color_override("font_color", Color(1.0, 0.55, 0.55))
		"replaying":
			rec_status.text = "▶ %.1f / %.1f s" % [rec_player.frame * rec_player.dt, rec_player.total * rec_player.dt]
			rec_status.add_theme_color_override("font_color", Color(0.6, 0.85, 1.0))
		"optimizing":
			rec_status.add_theme_color_override("font_color", Color(1.0, 0.85, 0.45))
		_:
			var parts := []
			if not rec_last.is_empty():
				parts.append("yours: %.1f s" % KnotRecording.stats(rec_last).seconds)
			if not rec_opt.is_empty():
				parts.append("optimized: %.1f s" % KnotRecording.stats(rec_opt).seconds)
			rec_status.text = "  ·  ".join(parts)
			rec_status.add_theme_color_override("font_color", Color(0.8, 0.82, 0.86))

# ---------------------------------------------------------------------------
# Rings (sliding pins): shared visuals
# ---------------------------------------------------------------------------
var ring_nodes := {}     # sim instance id + ring id -> MeshInstance3D
var ring_root: Node3D

func _update_rings_visual() -> void:
	if ring_root == null or not is_instance_valid(ring_root):
		ring_root = Node3D.new()
		world.add_child(ring_root)
		ring_nodes.clear()
	var seen := {}
	for s in sims:
		var sim: RopeSim = s.sim
		for ring in sim.rings:
			var key := "%d:%d" % [sim.get_instance_id(), ring.id]
			seen[key] = true
			var m: MeshInstance3D = ring_nodes.get(key)
			if m == null:
				m = MeshInstance3D.new()
				var tm := TorusMesh.new()
				tm.inner_radius = sim.radius * 1.35
				tm.outer_radius = sim.radius * 1.95
				m.mesh = tm
				var mat := StandardMaterial3D.new()
				mat.albedo_color = Color(0.95, 0.78, 0.3)
				mat.metallic = 0.8
				mat.roughness = 0.3
				mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
				m.material_override = mat
				ring_root.add_child(m)
				ring_nodes[key] = m
			m.position = ring.c
			# face along the rope where it passes through
			var a: int = ring.a
			var r := sim.rope_id[a]
			var last: int = sim.ropes[r].start + sim.ropes[r].count - 1
			var tan := (sim.pos[mini(a + 1, last)] - sim.pos[a]).normalized()
			if tan.length_squared() > 0.5:
				var up := Vector3.UP if absf(tan.y) < 0.9 else Vector3.RIGHT
				m.basis = Basis.looking_at(tan, up) * Basis(Vector3.RIGHT, PI / 2.0)
			# a ring the rope has slid out of fades away
			var mat2 := m.material_override as StandardMaterial3D
			mat2.albedo_color.a = 1.0 if ring.active else maxf(0.0, mat2.albedo_color.a - 0.02)
	for key in ring_nodes.keys():
		if not seen.has(key):
			(ring_nodes[key] as Node).queue_free()
			ring_nodes.erase(key)

# ---------------------------------------------------------------------------
# Camera framing: keep everything that matters in view
# ---------------------------------------------------------------------------
var cam_user := false          # set when you orbit/zoom: auto-framing backs off

func _fit_distance(points: PackedVector3Array, centre: Vector3, margin := 1.15) -> float:
	var rad := 0.3
	for p in points:
		rad = maxf(rad, p.distance_to(centre))
	var vfov := deg_to_rad(camera.fov)
	var vp := viewport.size
	var aspect := float(vp.x) / maxf(vp.y, 1.0)
	var hfov := 2.0 * atan(tan(vfov * 0.5) * aspect)
	return rad * margin / sin(minf(vfov, hfov) * 0.5)

func _all_rope_points() -> PackedVector3Array:
	var pts := PackedVector3Array()
	for s in sims:
		pts.append_array((s.sim as RopeSim).pos)
	return pts

func _frame_points(points: PackedVector3Array, margin := 1.15, instant := true) -> void:
	if points.is_empty():
		return
	var lo := points[0]
	var hi := points[0]
	for p in points:
		lo = lo.min(p); hi = hi.max(p)
	var c := (lo + hi) * 0.5
	var d := _fit_distance(points, c, margin)
	if instant:
		_frame(c, d, cam_yaw, cam_pitch)
	else:
		cam_target = cam_target.lerp(c, 0.06)
		cam_dist = lerpf(cam_dist, d, 0.06)
		_update_camera()

var _frame_tick := 0
var _knot_pts := PackedVector3Array()

## Points that make up the knot(s): from first to last crossing of each rope,
## plus a little lead either side. Falls back to the whole rope if no knot.
func _knot_points() -> PackedVector3Array:
	var pts := PackedVector3Array()
	for s in sims:
		var sim: RopeSim = s.sim
		for r in sim.ropes:
			var seg := sim.pos.slice(r.start, r.start + r.count)
			var body := _knot_body(seg)
			if body.y < 0:
				continue
			var pad := 12
			pts.append_array(seg.slice(maxi(0, body.x - pad), mini(seg.size(), body.y + pad)))
	return pts if not pts.is_empty() else _all_rope_points()

func _auto_frame(_delta: float) -> void:
	if cam_user or orbiting or _is_dragging() or cam_anim:
		return
	_frame_tick += 1
	if _frame_tick % 45 == 1 or _knot_pts.is_empty():
		_knot_pts = _knot_points()
	_frame_points(_knot_pts, 1.5, false)

# ---------------------------------------------------------------------------
# 6. Loose vs tight   /   7. How to untie
# ---------------------------------------------------------------------------
var untie_pull := {}           # sim instance id -> true while its long end is being pulled
var untie_phase := ""          # how-to: "", "pulling", "loosening", "loosened", "pulling2"
var untie_loosen_t := 0.0
var untie_ring_start := {}     # sim id -> [ring start positions], centre
static var _tight_cache: PackedVector3Array

## An overhand knot in the rope, either loose (as tied) or pulled tight.
func _untie_shape(tight: bool) -> PackedVector3Array:
	var path := RopeSim.resample(KnotShapes.overhand()[0], 0.04)
	if not tight:
		return path
	if _tight_cache.is_empty() and FileAccess.file_exists(TIGHT_FILE):
		# baked once (identical to simulating it here, but instant)
		var data = JSON.parse_string(FileAccess.get_file_as_string(TIGHT_FILE))
		var flat: Array = data.points
		var baked := PackedVector3Array()
		for k in range(0, flat.size(), 3):
			baked.append(Vector3(flat[k], flat[k + 1], flat[k + 2]))
		_tight_cache = baked
	if _tight_cache.is_empty():
		var sim := RopeSim.new(); sim.damping = 0.998; sim.bend_stiffness = 0.005
		sim.mu_static = UNTIE_MU; sim.mu_kinetic = UNTIE_MU
		sim.add_rope_points(path)
		var a := sim.rope_end(0, 0); var b := sim.rope_end(0, 1)
		var d := (sim.pos[b] - sim.pos[a]).normalized()
		# cinch it properly: ramp the pull up to 60 N (a barely-snug knot slides right out)
		for f in 900:
			var F: float = minf(60.0, 12.0 + 60.0 * f / 600.0)
			sim.force[a] = -d * F; sim.force[b] = d * F
			sim.step(1.0 / 60.0)
		sim.force[a] = Vector3.ZERO; sim.force[b] = Vector3.ZERO
		for f in 60: sim.step(1.0 / 60.0)
		_tight_cache = sim.pos.duplicate()
	return _tight_cache

## The stretch of rope that forms the knot (first to last crossing, seen from the front).
static func _knot_body(pos: PackedVector3Array) -> Vector2i:
	# Same answer as checking every pair of segments, but only nearby pairs
	# are tested (uniform grid), so it costs ~O(n) instead of O(n^2).
	var lo := 1 << 30
	var hi := -1
	var n := pos.size()
	if n < 3:
		return Vector2i(lo, hi)
	var cell := 0.15
	var grid := {}
	for i in range(1, n):
		var a := Vector2(pos[i - 1].x, pos[i - 1].y)
		var b := Vector2(pos[i].x, pos[i].y)
		for cx in range(floori(minf(a.x, b.x) / cell), floori(maxf(a.x, b.x) / cell) + 1):
			for cy in range(floori(minf(a.y, b.y) / cell), floori(maxf(a.y, b.y) / cell) + 1):
				var key := Vector2i(cx, cy)
				if grid.has(key):
					grid[key].append(i)
				else:
					grid[key] = [i]
	for key in grid:
		var segs: Array = grid[key]
		for x in segs.size():
			for y in range(x + 1, segs.size()):
				var i: int = maxi(segs[x], segs[y])
				var j: int = mini(segs[x], segs[y])
				if j >= i - 3:
					continue
				if Geometry2D.segment_intersects_segment(Vector2(pos[i-1].x, pos[i-1].y), Vector2(pos[i].x, pos[i].y), Vector2(pos[j-1].x, pos[j-1].y), Vector2(pos[j].x, pos[j].y)) != null:
					lo = mini(lo, j); hi = maxi(hi, i)
	return Vector2i(lo, hi)

const UNTIE_MU := 0.8      # grippy natural-fibre rope: makes the friction lesson clearest
const UNTIE_HAND_LIMIT := 100.0
const TIGHT_FILE := "res://data/tight_overhand.json"

func _make_untie_sim(tight: bool, offset: Vector3, label: String, rings := true, pin_tail := false) -> Dictionary:
	var sim := RopeSim.new()
	sim.damping = 0.998
	sim.bend_stiffness = 0.005
	sim.mu_static = UNTIE_MU
	sim.mu_kinetic = UNTIE_MU
	# A knot jammed between two held ends is the solver's weakest case: above
	# ~150 N its contacts start pumping tension up on their own and it can
	# squeeze through itself. 100 N is safely inside, and plenty for the lesson.
	sim.hold_max_tension = UNTIE_HAND_LIMIT
	var pts := _untie_shape(tight)
	# turn the knot so its long end heads off to the right (+x)
	var body0 := _knot_body(pts)
	var centre := Vector3.ZERO
	for k in range(body0.x, body0.y):
		centre += pts[k]
	centre /= maxf(body0.y - body0.x, 1)
	var out_dir := pts[pts.size() - 1] - centre
	var ang := -atan2(out_dir.y, out_dir.x)
	var moved := PackedVector3Array()
	for p in pts:
		var q := Vector2(p.x - centre.x, p.y - centre.y).rotated(ang)
		moved.append(Vector3(q.x, q.y, p.z) + offset)
	sim.add_rope_points(moved)
	if rings:
		var body := _knot_body(sim.pos)
		for k in 6:
			var i: int = body.x + (body.y - body.x) * (k + 0.5) / 6.0
			sim.add_ring(sim.pos[i])
	var tail := sim.rope_end(0, 0)
	if pin_tail:
		sim.inv_mass[tail] = 0.0
	var v := RopeView.new()
	v.radius = sim.radius
	world.add_child(v)
	var b := sim.rope_end(0, 1)
	var dir := (sim.pos[b] - sim.pos[b - 3]).normalized()
	for idx in ([b, tail] if pin_tail else [b]):
		var h := MeshInstance3D.new()
		var hm := StandardMaterial3D.new(); hm.emission_enabled = true
		if idx == b:
			var sm := SphereMesh.new(); sm.radius = sim.radius * 1.9; sm.height = sim.radius * 3.8
			h.mesh = sm
			hm.albedo_color = Color(0.95, 0.95, 0.98); hm.emission = Color(0.4, 0.4, 0.45)
		else:
			var bm := BoxMesh.new(); bm.size = Vector3.ONE * sim.radius * 3.2
			h.mesh = bm
			hm.albedo_color = Color(0.95, 0.95, 1.0); hm.emission = Color(0.5, 0.5, 0.6)
		h.material_override = hm
		world.add_child(h)
		handles.append({"node": h, "sim": sim, "index": idx})
	var l := Label3D.new()
	l.text = label
	l.font_size = 40
	l.pixel_size = 0.0022
	l.outline_size = 8
	var kb := _knot_body(sim.pos)
	l.position = (sim.pos[kb.x] + sim.pos[kb.y]) * 0.5 + Vector3(0, 0.45, 0) if kb.y > 0 else offset + Vector3(0, 0.45, 0)
	world.add_child(l)
	var entry := {"sim": sim, "views": [v], "dirs": {b: dir}, "offset": offset, "label": label, "one_strand": false, "tag": l,
		"tail_hist": [], "tail_pinned": pin_tail}
	sims.append(entry)
	return entry

func _setup_untie_compare() -> void:
	cam_user = false
	untie_pull.clear()
	_add_button("▶ Pull the long end", func() -> void:
		for s in sims:
			untie_pull[s.sim.get_instance_id()] = true)
	_add_button("⏸ Stop pulling", func() -> void: untie_pull.clear())
	_add_button("Reset", func() -> void: _set_section(SEC_UNTIE))
	_add_legend()
	_add_readout()
	_make_untie_sim(false, Vector3(0, 0.9, 0), "LOOSE (tail free)")
	_make_untie_sim(true, Vector3(0, -0.9, 0), "TIGHT (tail held)", false, true)
	cam_yaw = 0.0; cam_pitch = 0.0
	# frame both knots once and stay there (the loose one disappears as it unties)
	_knot_pts = _knot_points()
	_frame_points(_knot_pts, 1.35)
	cam_user = true
	info.text = UNTIE_INFO
	caption.text = "Gold rings are sliding pins: they keep the loose knot's shape but let rope run through. White ball = your hand on the long end. White block = the tight knot's tail, held fast."

func _setup_howto() -> void:
	cam_user = false
	untie_pull.clear()
	untie_phase = ""
	_add_button("① Try pulling it out", func() -> void: _howto_pull("pulling"))
	_add_button("② Loosen it first", _howto_loosen)
	_add_button("③ Now pull it through", func() -> void: _howto_pull("pulling2"))
	_add_button("Reset", func() -> void: _set_section(SEC_HOWTO))
	_add_legend()
	_add_readout()
	var e := _make_untie_sim(true, Vector3.ZERO, "", false, true)
	(e.tag as Label3D).visible = false
	cam_yaw = 0.0; cam_pitch = 0.0
	_knot_pts = _knot_points()
	_frame_points(_knot_pts, 1.6)
	info.text = HOWTO_INFO
	caption.text = "A tight overhand knot. Try ① first, then ② and ③."

func _howto_pull(phase: String) -> void:
	untie_phase = phase
	for s in sims:
		untie_pull[s.sim.get_instance_id()] = true
	if phase == "pulling":
		caption.text = "Pulling the long end of a tight knot… watch the colours and the tension readout."
	else:
		caption.text = "Pulling it through: the tail follows the knot's path out through each ring."

func _howto_loosen() -> void:
	untie_pull.clear()
	untie_phase = "loosening"
	untie_loosen_t = 0.0
	untie_ring_start.clear()
	for s in sims:
		var sim: RopeSim = s.sim
		if sim.rings.is_empty():
			var body := _knot_body(sim.pos)
			for k in 6:
				sim.add_ring(sim.pos[body.x + (body.y - body.x) * (k + 0.5) / 6.0])
		# let go of the tail so rope can move
		if s.get("tail_pinned", false):
			s.tail_pinned = false
			sim.inv_mass[sim.rope_end(0, 0)] = 1.0 / sim.particle_mass
			for h in handles:
				if h.sim == sim and h.index == sim.rope_end(0, 0):
					(h.node as Node3D).visible = false
		var starts := []
		var c := Vector3.ZERO
		for r in sim.rings:
			starts.append(r.c); c += r.c
		c /= maxf(sim.rings.size(), 1)
		untie_ring_start[sim.get_instance_id()] = [starts, c]
		# hold the long end still while the loops are pried open
		var b := sim.rope_end(0, 1)
		sim.inv_mass[b] = 0.0
	caption.text = "Loosening: let go of the tail, and work the loops open (the rings are your fingers prying the knot apart). Watch the contact count and colours drop."

func _untie_physics(delta: float) -> void:
	for s in sims:
		var sim: RopeSim = s.sim
		var b := sim.rope_end(0, 1)
		if untie_pull.has(sim.get_instance_id()):
			sim.inv_mass[b] = 0.0
			var target: Vector3 = sim.pos[b] + (s.dirs[b] as Vector3) * 0.3 * delta
			var q := sim.limited_move(b, target)
			sim.pos[b] = q; sim.prev[b] = q
		elif untie_phase != "loosening" and untie_phase != "loosened":
			sim.inv_mass[b] = 1.0 / sim.particle_mass
		if s.get("tail_pinned", false):
			sim.inv_mass[sim.rope_end(0, 0)] = 0.0
		if untie_phase == "loosening":
			untie_loosen_t = minf(untie_loosen_t + delta / 3.0, 1.0)
			var st: Array = untie_ring_start[sim.get_instance_id()]
			var k := 1.0 + 1.6 * untie_loosen_t
			for n in sim.rings.size():
				sim.rings[n].c = st[1] + ((st[0][n] as Vector3) - st[1]) * k
			if untie_loosen_t >= 1.0:
				untie_phase = "loosened"
				caption.text = "Loosened: no rope pressing on rope any more, so no friction to hold it. Now ③ pull it through."
		sim.step(delta)

func _untie_readout() -> void:
	if readout == null:
		return
	var parts := []
	for s in sims:
		var sim: RopeSim = s.sim
		var threaded := 0
		for r in sim.rings:
			if r.active:
				threaded += 1
		var b := sim.rope_end(0, 1)
		var pulling := untie_pull.has(sim.get_instance_id())
		var t := sim.particle_tension(b)
		# how fast the free tail is moving (over the last 2 s)
		var tail := sim.pos[sim.rope_end(0, 0)]
		var hist: Array = s.tail_hist
		hist.append([Time.get_ticks_msec() / 1000.0, tail])
		while hist.size() > 2 and float(hist[-1][0]) - float(hist[0][0]) > 2.0:
			hist.pop_front()
		var rate := 0.0
		if hist.size() > 1:
			rate = (hist[-1][1] as Vector3).distance_to(hist[0][1]) / maxf(float(hist[-1][0]) - float(hist[0][0]), 0.1)
		var state := ""
		if s.get("tail_pinned", false) and pulling:
			state = ("LOCKED: both ends held, so pulling only tightens it. %d contacts, %.0f N" % [sim.contact_count, sim.max_tension()]) + (" (hand at its limit)" if sim.recently_limited(30) else "")
		elif sim.rings.size() > 0 and threaded == 0:
			state = "CAME UNDONE: the tail slid out through every ring"
		elif pulling and sim.recently_limited(30) and sim.rings.size() > 0:
			state = "HELD BY FRICTION: %d contacts, you're pulling as hard as the hand can (%.0f N); tail only creeping %.0f cm/s" % [sim.contact_count, t, rate * 100.0]
		elif pulling and sim.rings.size() > 0 and threaded < sim.rings.size():
			state = "sliding through: %d of %d rings still threaded, tail moving %.0f cm/s" % [threaded, sim.rings.size(), rate * 100.0]
		elif pulling:
			state = "pulling %.0f N · %d contacts · tail moving %.0f cm/s" % [t, sim.contact_count, rate * 100.0]
		elif sim.rings.is_empty():
			state = "%d rope-on-rope contacts · tail %s" % [sim.contact_count, "held" if s.get("tail_pinned", false) else "free"]
		else:
			state = "%d rope-on-rope contacts · %d/%d rings threaded" % [sim.contact_count, threaded, sim.rings.size()]
		var name: String = s.label if s.label != "" else "Knot"
		parts.append("%s: %s" % [name, state])
	readout.text = "\n".join(parts)

const UNTIE_INFO := "[b]Loose vs tight[/b]\n\n[b]Loose (top):[/b] the tail is free and the gold rings are [b]sliding pins[/b]: they keep the knot's shape on screen but let rope run straight through them (no friction of their own). Press [b]Pull the long end[/b] and the tail gets drawn back through the knot along its own path, ring by ring, until it slides out. Nothing grips it, because the rope never touches itself.\n\n[b]Tight (bottom):[/b] the tail is held fast (white block), like your other hand gripping it. Now pulling the long end can't draw anything out. It only cinches the knot tighter: the strands squeeze together, rope-on-rope contacts multiply, the colour goes red and the hand hits its strength limit.\n\n[b]The lesson:[/b] pulling on a tight knot's ends only tightens it. Section 7 shows what you do instead: let go, loosen it, then draw the end out.\n\n[color=#8a8f99][i]Rope friction here is a grippy μ = 0.8, and your hand's limit is 100 N in this section (a knot jammed between two held ends is where this simplified rope is weakest).[/i][/color]"

const HOWTO_INFO := "[b]How to untie a tight knot[/b]\n\n[b]① Try pulling it out.[/b] With the tail held (white block), pulling the long end only cinches the knot tighter. Tension climbs, contacts multiply, nothing comes out.\n\n[b]② Loosen it first.[/b] Let go of the tail, then work the loops open: push slack back into the knot, or pry the loops apart with your fingers or a fid. Here gold rings (sliding pins) act as your fingers and spread the knot open. Watch the [b]contact count fall to zero[/b] and the colours cool. No contact means no friction.\n\n[b]③ Now pull it through.[/b] With nothing gripping, the tail slides back out along its own path.\n\n[b]The general rule:[/b] never pull on a jammed knot's ends. That only tightens it. Push rope [i]into[/i] the knot to loosen it, then draw the end out.\n\n[color=#8a8f99][i]Real tip: knots that are hard to untie after loading (like the overhand) are why people prefer the figure-eight or bowline for things they'll need to undo.[/i][/color]"

# ---------------------------------------------------------------------------
# frame loop & input
# ---------------------------------------------------------------------------
func _physics_process(delta: float) -> void:
	if section == SEC_SB:
		if rec_state == "replaying":
			_rec_replay_tick()
			return
		if not sb_paused:
			var dt := delta * (0.25 if sb_slow else 1.0)
			for s in sims:
				if rec_state == "recording":
					recorder.capture(s.sim, dt)
				(s.sim as RopeSim).step(dt)
			if rec_state == "recording":
				_rec_refresh_ui()
		return
	if section == SEC_UNTIE or section == SEC_HOWTO:
		_untie_physics(delta)
		return
	if section == 1 or section == 3:
		if section == 3 and rg_started:
			rg_time += delta
			for k in 2:
				var h: Array = rg_hist[k]
				h.append([rg_time, _rg_sep(sims[k])])
				while h.size() > 0 and rg_time - float(h[0][0]) > 2.0:
					h.pop_front()
		for s in sims:
			(s.sim as RopeSim).step(delta)

func _update_scroll_tip() -> void:
	if not scroll_tip_on or not _is_dragging():
		scroll_tip_on = false
		scroll_tip.visible = false
		return
	var ax := axis_lock if axis_lock >= 0 else 2
	var moved := (_held_point() - drag_start)[ax]
	scroll_tip.text = "%s %+.2f m" % [["X", "Y", "Z"][ax], moved]
	scroll_tip.add_theme_color_override("font_color", NavGizmo.COLORS[ax].lightened(0.3))
	scroll_tip.reset_size()
	var pos := view_mouse + Vector2(18, -scroll_tip.size.y - 6)
	var area: Vector2 = (scroll_tip.get_parent() as Control).size
	if pos.y < 4.0:
		pos.y = view_mouse.y + 22.0                       # near the top: show it under the cursor
	if pos.x + scroll_tip.size.x > area.x - 4.0:
		pos.x = view_mouse.x - scroll_tip.size.x - 18.0   # near the right edge: show it on the left
	scroll_tip.position = pos
	scroll_tip.visible = true

## Strength-limit warning: a 3D marker where the rope is most stressed, plus a
## moodle tile under the gizmo, whenever any simulation's hand limit is acting.
func _update_tension_warning() -> void:
	var active: RopeSim = null
	if section in [SEC_PULL, SEC_RG, SEC_UNTIE, SEC_HOWTO, SEC_SB]:
		for s in sims:
			var sim: RopeSim = s.sim
			if sim.recently_limited():
				active = sim
				break
	if active == null:
		warn_node.visible = false
		return
	var i := active.max_tension_particle()
	if i < 0:
		warn_node.visible = false
		return
	var t := Time.get_ticks_msec() / 1000.0
	warn_node.visible = true
	warn_node.position = active.pos[i]
	# ring sits around the rope, square to it, and pulses
	var nb := i + 1 if i + 1 < active.pos.size() and active.rope_id[i + 1] == active.rope_id[i] else i - 1
	var along := (active.pos[nb] - active.pos[i]).normalized()
	if along.length_squared() > 0.5:
		var b := Basis.looking_at(along, Vector3.UP if absf(along.y) < 0.9 else Vector3.RIGHT)
		warn_ring.basis = b * Basis(Vector3.RIGHT, PI / 2.0)
	var pulse := 1.0 + 0.25 * sin(t * 9.0)
	warn_ring.scale = Vector3.ONE * pulse
	(warn_ring.material_override as StandardMaterial3D).albedo_color.a = 0.65 + 0.35 * sin(t * 9.0)
	var blockers := active.held_in_knot(active.rope_id[i], active.last_limited_index)
	if not blockers.is_empty():
		moodles.set_moodle("pins_in_knot", "📌", "Pins are jamming the knot",
			"Unpin them so the rope can slide through and tighten",
			"PINS INSIDE THE KNOT\n\nA knot tightens by rope sliding through it. A pin on rope that's inside\n(or pressed against) the knot stops that sliding, so pulling just stretches the\nrope against the pin: tension climbs but the knot can't get any tighter.\n\nRight-click the pins sitting in the knot (%d of them), then pull again." % blockers.size(),
			Color(0.95, 0.8, 0.3))
	moodles.set_moodle("tension_cap", "!", "Tension capped",
		"%.0f N here: this is where it would break" % active.rope_max[active.rope_id[i]],
		"STRENGTH LIMIT\n\nYou're pulling harder than this rope can take. The ⚠ marks the most-stressed\nspot on the rope: in real life, that's where it would break first (usually\nright where it enters the knot, which is tightly bent there too).\n\nThe simulation caps the pull at %.0f N and stops your hand from pulling further.\nWithout the cap, the solver would eventually let the tight knot squeeze through\nitself (around 700+ N), which no real rope can do.\n\n%.0f N is this app's safety limit, not a real rope's breaking strength:\nreal ropes range from a few hundred N (string) to hundreds of kN (ship's line)." % [active.hold_max_tension, active.hold_max_tension],
		Color(1.0, 0.55, 0.25))

func _process(delta: float) -> void:
	_update_tension_warning()
	_update_scroll_tip()
	if cam_anim:
		var k := minf(1.0, delta * 10.0)
		cam_yaw = lerpf(cam_yaw, cam_goal_yaw, k)
		cam_pitch = lerpf(cam_pitch, cam_goal_pitch, k)
		if absf(cam_yaw - cam_goal_yaw) < 0.002 and absf(cam_pitch - cam_goal_pitch) < 0.002:
			cam_yaw = cam_goal_yaw; cam_pitch = cam_goal_pitch; cam_anim = false
		_update_camera()
	match section:
		0:
			if tie_playing and tie_t < 1.0:
				tie_t = minf(1.0, tie_t + delta * tie_speed / 9.0)
				_update_tie()
		1:
			_update_sim_views()
			_pull_readout()
			_auto_frame(delta)
		3:
			_update_sim_views()
			_rg_readout()
		4:
			_update_topology(delta)
		SEC_CAPSTAN:
			_capstan_tick(delta)
		SEC_UNTIE, SEC_HOWTO:
			_update_sim_views()
			_update_rings_visual()
			_untie_readout()
			_auto_frame(delta)
		SEC_SB:
			_update_sandbox()
	if shot_path != "":
		frame_counter += 1
		if frame_counter == shot_frames:
			if section == SEC_SB and not sims.is_empty():
				var dsim: RopeSim = sims[0].sim
				var pinned := 0
				for w in dsim.inv_mass:
					if w == 0.0: pinned += 1
				print("SHOTSTATE pins=%s forces=%s pinned_beads=%d grab=%d gravity=%s maxT=%.1f tool=%s" % [sb_pins, sb_forces, pinned, dsim.grab_index, dsim.gravity, dsim.max_tension(), sb_tool])
			get_viewport().get_texture().get_image().save_png(shot_path)
			get_tree().quit()

## Where the held point should go for this mouse position: on the
## camera-facing drag plane, or on the locked axis line if X/Y/Z is active.
func _drag_target(mouse: Vector2) -> Variant:
	var o := camera.project_ray_origin(mouse)
	var d := camera.project_ray_normal(mouse)
	if axis_lock < 0:
		return grab_plane.intersects_ray(o, d)
	var u := Vector3.ZERO
	u[axis_lock] = 1.0
	# closest point on the axis line to the mouse ray
	var w := axis_origin - o
	var b := u.dot(d)
	var denom := 1.0 - b * b
	if denom < 1e-4:
		return null          # axis points at the camera: use the scroll wheel
	var s_line := (b * d.dot(w) - u.dot(w)) / denom
	return axis_origin + u * s_line

func _held_point() -> Vector3:
	if section == SEC_SB and sb_ring_drag >= 0:
		var k := (sims[0].sim as RopeSim).ring_index(sb_ring_drag)
		if k >= 0:
			return sims[0].sim.rings[k].c
	if section == SEC_SB and mir_drag >= 0:
		return sims[0].sim.pos[mir_drag]
	if section == SEC_SB and sb_pin_drag >= 0:
		return sims[0].sim.pos[sb_pin_drag]
	if grabbing and grab_sim:
		return grab_sim.grab_target
	return Vector3.ZERO

func _set_axis_lock(ax: int) -> void:
	var here := _held_point()
	axis_lock = -1 if axis_lock == ax else ax
	axis_origin = here
	# when unlocking, continue on a camera-facing plane through where we are
	grab_plane = Plane(-camera.global_transform.basis.z, here)
	gizmo.locked_axis = axis_lock
	_draw_lock_line()

func _clear_axis_lock() -> void:
	axis_lock = -1
	if gizmo:
		gizmo.locked_axis = -1
	_draw_lock_line()

func _draw_lock_line() -> void:
	var im := lock_line.mesh as ImmediateMesh
	im.clear_surfaces()
	if axis_lock < 0:
		return
	var u := Vector3.ZERO
	u[axis_lock] = 1.0
	var col: Color = NavGizmo.COLORS[axis_lock]
	im.surface_begin(Mesh.PRIMITIVE_LINES)
	im.surface_set_color(col); im.surface_add_vertex(axis_origin - u * 40.0)
	im.surface_set_color(col); im.surface_add_vertex(axis_origin + u * 40.0)
	im.surface_end()

func _apply_drag_target(p: Vector3) -> void:
	if section == SEC_SB and sb_ring_drag >= 0:
		var sim: RopeSim = sims[0].sim
		var k := sim.ring_index(sb_ring_drag)
		if k >= 0:
			sim.rings[k].c = p
	elif section == SEC_SB and mir_drag >= 0:
		_mirror_set(mir_drag, p)
	elif section == SEC_SB and sb_pin_drag >= 0:
		var sim: RopeSim = sims[0].sim
		if camera.unproject_position(p).distance_to(sb_pin_press) > 6.0:
			sb_pin_moved = true
		var q := sim.limited_move(sb_pin_drag, p)
		sim.pos[sb_pin_drag] = q; sim.prev[sb_pin_drag] = q
	elif grabbing and grab_sim:
		grab_sim.grab_target = p

## Click on the gizmo: look straight along that axis (camera sits on that side).
func _look_along(dir: Vector3) -> void:
	if absf(dir.y) > 0.5:
		cam_goal_pitch = 1.5697 * signf(dir.y)
		cam_goal_yaw = cam_yaw
	else:
		cam_goal_pitch = 0.0
		cam_goal_yaw = atan2(dir.x, dir.z)
		# take the short way round
		cam_goal_yaw = cam_yaw + wrapf(cam_goal_yaw - cam_yaw, -PI, PI)
	cam_anim = true

func _is_dragging() -> bool:
	return (grabbing and grab_sim != null) or (section == SEC_SB and (sb_pin_drag >= 0 or mir_drag >= 0 or sb_ring_drag >= 0))

## Scroll while holding rope: move the held point toward (+) or away from (-)
## the camera, so it can pass over or under other strands.
func _drag_depth(dir: float, mouse: Vector2) -> void:
	scroll_tip_on = true
	view_mouse = mouse
	if axis_lock >= 0:
		var u := Vector3.ZERO
		u[axis_lock] = 1.0
		# scroll up moves toward the camera's side of the axis
		var toward := signf(u.dot(camera.global_transform.basis.z))
		if toward == 0.0:
			toward = 1.0
		var p := _held_point() + u * DEPTH_STEP * dir * toward
		axis_origin = p
		_apply_drag_target(p)
		_draw_lock_line()
		return
	grab_plane.d -= dir * DEPTH_STEP     # plane normal points away from camera
	var hit = grab_plane.intersects_ray(camera.project_ray_origin(mouse), camera.project_ray_normal(mouse))
	if hit == null:
		return
	_apply_drag_target(hit)

func _drag_depth_text() -> String:
	if not _is_dragging():
		return ""
	if axis_lock >= 0:
		return "Locked to %s axis (press %s again to free, scroll to slide)   ·   " % [["X", "Y", "Z"][axis_lock], ["X", "Y", "Z"][axis_lock]]
	var sim: RopeSim = grab_sim if (grabbing and grab_sim) else sims[0].sim
	var idx := sim.grab_index if (grabbing and grab_sim) else (mir_drag if mir_drag >= 0 else sb_pin_drag)
	if section == SEC_SB and sb_ring_drag >= 0:
		var toward_r := (_held_point() - drag_start).dot(camera.global_transform.basis.z)
		return "Ring depth: %+.2f m   ·   " % toward_r
	if idx < 0:
		return ""
	var toward := (sim.pos[idx] - drag_start).dot(camera.global_transform.basis.z)
	if absf(toward) < 0.01:
		return "Depth: level (scroll to lift toward you / push away)   ·   "
	return "Depth: %+.2f m %s   ·   " % [toward, "toward you (over)" if toward > 0 else "away from you (under)"]

## Mouse releases anywhere in the window end a grab or a pull-drag.
## (The 3D view only hears releases that happen over it, so without this a
## rope could stay grabbed forever if you let go over the side panel.)
func _input(ev: InputEvent) -> void:
	if ev is InputEventKey and (ev as InputEventKey).pressed and not (ev as InputEventKey).echo and _is_dragging():
		var key := (ev as InputEventKey).keycode
		if key in [KEY_X, KEY_Y, KEY_Z]:
			_set_axis_lock([KEY_X, KEY_Y, KEY_Z].find(key))
			get_viewport().set_input_as_handled()
			return
	if ev is InputEventMouseButton and not (ev as InputEventMouseButton).pressed:
		var mb := ev as InputEventMouseButton
		if mb.button_index == MOUSE_BUTTON_LEFT:
			_clear_axis_lock()
			grabbing = false
			if grab_sim:
				grab_sim.grab_index = -1
			grab_sim = null
			if section == SEC_SB and sb_pin_drag >= 0:
				_sandbox_end_pin_drag()
			if section == SEC_SB:
				mir_drag = -1
				sb_ring_drag = -1
				kid_timer = 10.0   # identify right after letting go
			if section == SEC_SB and sb_pull_index >= 0:
				var local := viewport_container.get_global_transform_with_canvas().affine_inverse() * mb.position
				var fake := InputEventMouseButton.new()
				fake.button_index = MOUSE_BUTTON_LEFT
				fake.pressed = false
				fake.position = local
				_sandbox_click(fake)
		elif mb.button_index == MOUSE_BUTTON_RIGHT:
			orbiting = false

## Never let a background knot check outlive the app (it would report back
## into freed memory and crash on quit).
func _exit_tree() -> void:
	if rec_state == "recording":
		_rec_stop()      # saves it: closing the window never loses a recording
	if rec_task >= 0:
		WorkerThreadPool.wait_for_task_completion(rec_task)
		rec_task = -1
	if kid_task >= 0:
		WorkerThreadPool.wait_for_task_completion(kid_task)
		kid_task = -1

func _notification(what: int) -> void:
	if what == NOTIFICATION_APPLICATION_FOCUS_OUT:
		_clear_axis_lock()
		grabbing = false
		orbiting = false
		if grab_sim:
			grab_sim.grab_index = -1
		grab_sim = null
		sb_pull_index = -1
		if section == SEC_SB:
			mir_drag = -1
			sb_ring_drag = -1
			sb_pin_moved = true   # don't treat an interrupted drag as a click
			_sandbox_end_pin_drag()

func _on_view_input(ev: InputEvent) -> void:
	if section == SEC_SB and rec_state == "replaying" and ev is InputEventMouseButton and (ev as InputEventMouseButton).button_index == MOUSE_BUTTON_LEFT:
		return   # hands off while a recording plays
	if ev is InputEventMouseButton:
		var mb := ev as InputEventMouseButton
		if mb.button_index == MOUSE_BUTTON_RIGHT:
			if mb.pressed and section == SEC_SB and sb_tool == "pull" and sb_pull_index >= 0:
				sb_pull_index = -1      # right-click while dragging out a pull cancels it
				caption.text = "Pull cancelled."
				return
			if mb.pressed and section == SEC_SB and _mirror_right_click(mb.position):
				return
			if mb.pressed and section == SEC_SB and _sandbox_remove_pin_at(mb.position):
				return
			orbiting = mb.pressed
		elif (mb.button_index == MOUSE_BUTTON_WHEEL_UP or mb.button_index == MOUSE_BUTTON_WHEEL_DOWN) and mb.pressed and _is_dragging():
			_drag_depth(1.0 if mb.button_index == MOUSE_BUTTON_WHEEL_UP else -1.0, mb.position)
		elif mb.button_index == MOUSE_BUTTON_WHEEL_UP and mb.pressed:
			cam_user = true
			cam_dist = maxf(1.5, cam_dist * 0.9); _update_camera()
		elif mb.button_index == MOUSE_BUTTON_WHEEL_DOWN and mb.pressed:
			cam_user = true
			cam_dist = minf(20.0, cam_dist * 1.1); _update_camera()
		elif mb.button_index == MOUSE_BUTTON_LEFT and mb.pressed and section == SEC_SB and _mirror_try_drag(mb.position):
			pass
		elif mb.button_index == MOUSE_BUTTON_LEFT and section == SEC_SB and sb_tool != "grab":
			if mb.pressed or (sb_tool != "pull" and sb_tool != "pin" and sb_tool != "ring"):
				_sandbox_click(mb)   # pull and pin releases are handled in _input
		elif mb.button_index == MOUSE_BUTTON_LEFT:
			if mb.pressed:
				_try_grab(mb.position)
			else:
				grabbing = false
				if grab_sim:
					grab_sim.grab_index = -1
				grab_sim = null
	elif ev is InputEventMouseMotion:
		var mm := ev as InputEventMouseMotion
		sb_hover = mm.position
		view_mouse = mm.position
		if orbiting:
			cam_anim = false
			cam_user = true
			cam_yaw -= mm.relative.x * 0.008
			cam_pitch = clampf(cam_pitch + mm.relative.y * 0.008, -1.4, 1.4)
			_update_camera()
		elif section == SEC_SB and (mir_drag >= 0 or sb_ring_drag >= 0 or (sb_tool == "pin" and sb_pin_drag >= 0)):
			var t = _drag_target(mm.position)
			if t != null:
				_apply_drag_target(t)
		elif section == SEC_SB and sb_tool == "pull" and sb_pull_index >= 0:
			sb_pull_mouse = mm.position
		elif grabbing and grab_sim:
			var hit = _drag_target(mm.position)
			if hit != null:
				grab_sim.grab_target = hit

func _try_grab(mouse: Vector2) -> void:
	var best := 18.0
	for s in sims:
		var sim: RopeSim = s.sim
		for i in sim.pos.size():
			if camera.is_position_behind(sim.pos[i]):
				continue
			var d := camera.unproject_position(sim.pos[i]).distance_to(mouse)
			if d < best:
				best = d; grab_sim = sim; sim.grab_index = i
	if grab_sim:
		for s in sims:
			if s.sim != grab_sim:
				s.sim.grab_index = -1
		grabbing = true
		var p := grab_sim.pos[grab_sim.grab_index]
		grab_sim.grab_target = p
		grab_plane = Plane(-camera.global_transform.basis.z, p)
		drag_start = p

# ---------------------------------------------------------------------------
# explanatory text
# ---------------------------------------------------------------------------
const TIE_INFO := [
	"[b]Overhand knot[/b]\n\nThe simplest knot there is, and the start of most others.\n\n[b]How to tie it[/b]\n1. Make a loop by crossing the end over the rope.\n2. Pass the end through the loop.\n3. Pull both ends.\n\nIt has [b]3 crossings[/b]. Watch the bright tip: it goes over, then under, then over. That alternating weave is what stops it falling apart: no crossing can slide off without another one getting in the way.\n\n[b]Use it for:[/b] a stopper at the end of a rope. It jams hard and can be difficult to untie after a heavy load.",
	"[b]Figure-eight knot[/b]\n\nA bigger, rounder stopper knot that climbers use because it's easy to check by eye and easier to untie than an overhand after loading.\n\n[b]How to tie it[/b]\n1. Make a loop.\n2. Take the end around behind the standing part.\n3. Bring it back down through the loop.\n4. Pull tight: it looks like an 8.\n\nIt has [b]4 crossings[/b], one more than the overhand. The rope bends less sharply inside it, which is gentler on the fibres and is part of why it weakens the rope less.",
	"[b]Reef (square) knot[/b]\n\nTies two ends together, classically for bandages and parcels.\n\n[b]How to tie it[/b]\n\"Right over left and under, then left over right and under.\"\n\nLook at the result: each rope makes a U-shaped [i]bight[/i] that hooks through the other's. In a reef knot both parts of each rope pass the [b]same side[/b] of the other rope's bight, so the knot lies flat and symmetric.\n\n[b]Warning:[/b] it's a binding knot, not a bend for joining ropes under load. Section 4 shows why.",
	"[b]Granny knot[/b]\n\nWhat you get when you tie a reef knot wrong.\n\n[b]How it happens[/b]\n\"Right over left and under, then [i]right[/i] over left and under again.\" Repeating the same move instead of mirroring it.\n\nIt looks almost identical: same ropes, same number of crossings. The only difference is that the two parts of each rope pass [b]opposite sides[/b] of the other rope's bight. Look at where rope B's U-turn crosses rope A: over one strand, under the other.\n\nThat tiny change makes it much more likely to slip. Try it in section 4.",
]

const PULL_INFO := "[b]What happens when you pull?[/b]\n\nPulling the ends drags slack out of the knot. Loops shrink, the rope presses on itself, and every place where rope touches rope becomes a contact point with [b]friction[/b].\n\n[b]Reading the colours[/b]\nRed is full pull, blue is slack. Notice that the rope is red outside the knot but cools as it goes deeper in. Each contact grips the rope and takes over part of the load, so less tension reaches the middle. Section 3 shows the maths behind that.\n\n[b]Try this[/b]\n• Set friction to [b]0[/b]. The colour goes uniform: with no friction, nothing can take load off the rope, so tension is the same everywhere. (An overhand still can't come undone; it just jams.)\n• Turn friction up and watch the inside of the knot go blue.\n• Grab the knot and twist it around.\n\n[b]Why knots weaken rope[/b]\nWhere the loaded rope first bends into the knot, it carries full tension [i]and[/i] is bent tightly. Fibres on the outside of that bend are stretched extra. That's why ropes almost always break right at the entrance to a knot, and why most knots cost 30–50% of a rope's strength.\n\n[color=#8a8f99][i]Simulation: a chain of beads with stretchy links, self-collision and Coulomb friction. Tension shown is the real force each link carries, which matches the applied pull to within a few percent. Checked against the capstan equation: rope over a post starts slipping at the predicted force ratio. Not engineering-grade: no twist, and the rope is a chain of beads.[/i][/color]"

const CAPSTAN_INFO := "[b]The challenge[/b]\nCan a 3 kg weight hold up 300 kg? Not on its own. But wrap the rope around a post and friction does the work.\n\n[b]The capstan equation[/b]\n[b]T_load ≤ T_yours × e^(μθ)[/b]\n\n• [b]μ[/b]: friction between rope and post (steel ≈ 0.2, wood ≈ 0.3–0.5)\n• [b]θ[/b]: total wrap angle in radians (one turn = 2π ≈ 6.28)\n\nEvery extra turn [i]multiplies[/i] your holding power by the same factor. With μ = 0.4, one turn gives about ×12, two turns ×150, three turns ×1,900.\n\n[b]Three ways it can end[/b]\n• [b]Holds:[/b] enough wrap. The rope's tension climbs from your weight to the load's around the post.\n• [b]Slips:[/b] not enough wrap. The load drops and drags your weight up. While it runs, the grip is still the capstan factor, but it's not enough.\n• [b]Snaps:[/b] the load side carries the full load no matter how many turns you add. If that's more than the rope's breaking strength, it snaps. Wrapping can't make a rope stronger.\n\nThat's how sailors hold a ship with a few turns on a bollard, and why they still choose a rope rated for the load.\n\n[b]What this has to do with knots[/b]\nInside a knot the rope wraps around [i]itself[/i]. Each curve is a little capstan, so tension drops at every wrap going into the knot. By the tail end almost nothing is left to pull it out.\n\n[color=#8a8f99][i]Rope strengths are typical new-rope ratings (they vary by brand, and knots reduce them). The outcome uses the capstan equation exactly; pulleys are frictionless and the rope's own weight is ignored.[/i][/color]"

const RG_INFO := "[b]Why the granny slips[/b]\n\nBoth knots are two interlocked U-shaped bights. The difference:\n\n• [b]Reef[/b]: both parts of each rope pass the same side of the other's bight.\n• [b]Granny[/b]: they pass opposite sides.\n\nUnder load, the reef's bights squeeze each other flat and lock. In the granny, the asymmetry lets the rope [b]roll[/b] around the other bight, so it can keep feeding through.\n\nThe stripes on the rope move with the material. Watch them crawl through the granny while the reef's stay put.\n\n[b]What the research says[/b]\nA 2020 study by MIT mathematicians and engineers (Patil, Dunkel and colleagues, [i]Science[/i]) filmed knots tied with fibres that change colour under strain. One thing they found mattered for stability is [i]twist[/i]: in secure knots, neighbouring strands tend to rotate in opposite directions as they slide and jam each other, which they called \"twist fights\".\n\n[b]Honest caveat:[/b] this simulation's rope can bend but can't twist. So the difference you see here comes from friction and geometry alone. Real rope adds twist effects on top.\n\n[b]Try the friction slider[/b]\n• Very slippery (0.15): both come apart.\n• Slippery (0.2–0.3, like smooth synthetic rope): the reef creeps slowly; the granny comes apart. That's the real-world advice: granny knots fail in slippery rope.\n• Grippy (0.45+): both hold, or barely creep.\n\nWe also ran this with stiffer rope. Stiffness changes the details: at some settings both slip, at others both hold, and sometimes the gap gets bigger. But across every combination of friction and stiffness we tried, the granny was never more secure than the reef.\n\n[color=#8a8f99][i]Here one strand of each rope is pulled with 15 N; the other strands are free, like a load pulling only the standing parts.[/i][/color]"

const TOPO_INFO := "[b]Is a knot in a rope really a knot?[/b]\n\nTo a mathematician, [b]no[/b].\n\nIn knot theory a knot is a [i]closed loop[/i], like a tangled rubber band. Two knots count as the same if you can wiggle one into the other without cutting it or passing it through itself.\n\nA rope with free ends can always be untied: the end can always slide back out along the path it came in on (section 6 shows it happening). So mathematically every knot you can tie in a rope is the same as no knot at all, the [b]unknot[/b].\n\nFuse the ends together and everything changes. The loop on the right is the [b]trefoil[/b], the simplest true knot. No amount of wiggling turns it into a plain circle. Proving that rigorously takes real mathematics (for example, counting the ways to 3-colour its diagram).\n\n[b]So why do rope knots hold?[/b]\nNot topology. [b]Friction[/b] (section 3) and [b]geometry[/b]: the rope is too thick to slide through the tight gaps without enormous force.\n\nMathematicians also study the friction-free version: given a rope of fixed thickness, how short can a knot be? The tightest trefoil needs about 16.4 rope diameters of length. Only near-optimal answers are known."

