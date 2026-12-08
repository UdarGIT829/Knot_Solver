extends SceneTree

## Screenshots for the project page (web/site/screenshots/). Opens the app,
## sets each section up in code, lets it run, and saves the window. No input
## is sent to the desktop. Needs a display (the renderer runs), not --headless:
##
##   godot --path . --resolution 1600x900 --script res://tools/web/take_screenshots.gd
##   godot ... --script res://tools/web/take_screenshots.gd ++ hero capstan   # only some shots

const OUT_DIR := "res://web/site/screenshots"
var app: Node


func _initialize() -> void:
	call_deferred("run")


func run() -> void:
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(OUT_DIR))
	app = load("res://menu.tscn").instantiate()
	root.add_child(app)
	await settle(10)
	var only := OS.get_cmdline_user_args()
	var shots := {
		"hero": shot_pull,
		"tie": shot_tie,
		"capstan": shot_capstan,
		"reef_granny": shot_reef_granny,
		"untie": shot_untie,
		"howto": shot_howto,
		"sandbox": shot_sandbox,
	}
	for shot_name in shots:
		if only.is_empty() or shot_name in only:
			await shots[shot_name].call(shot_name)
	quit(0)


func settle(frames := 30) -> void:
	for i in frames:
		await process_frame


func seconds(s: float) -> void:
	await settle(int(s * 60.0))


func save(shot_name: String) -> void:
	await RenderingServer.frame_post_draw
	var image := root.get_texture().get_image()
	if image.get_width() > 1600:
		image.resize(1600, roundi(float(image.get_height()) * 1600.0 / float(image.get_width())), Image.INTERPOLATE_LANCZOS)
	var path := "%s/%s.jpg" % [OUT_DIR, shot_name]
	image.save_jpg(path, 0.84)
	print("saved %s (%dx%d)" % [path, image.get_width(), image.get_height()])


func shot_pull(shot_name: String) -> void:
	app.knot_index = 0
	app._set_section(app.SEC_PULL)
	await seconds(9.0)
	await save(shot_name)


func shot_tie(shot_name: String) -> void:
	app.knot_index = 1
	app._set_section(app.SEC_TIE)
	app.tie_speed = 3.0
	await seconds(3.5)
	await save(shot_name)


func shot_capstan(shot_name: String) -> void:
	app._set_section(app.SEC_CAPSTAN)
	await settle(5)
	app._capstan_go()
	await seconds(2.5)
	await save(shot_name)


func shot_reef_granny(shot_name: String) -> void:
	app._set_section(app.SEC_RG)
	app._rg_start()
	await seconds(12.0)
	await save(shot_name)


func shot_untie(shot_name: String) -> void:
	app._set_section(app.SEC_UNTIE)
	for s in app.sims:
		app.untie_pull[s.sim.get_instance_id()] = true
	await seconds(14.0)
	await save(shot_name)


func shot_howto(shot_name: String) -> void:
	app._set_section(app.SEC_HOWTO)
	await settle(5)
	app._howto_loosen()
	await seconds(4.0)
	app._howto_pull("pulling2")
	await seconds(5.0)
	await save(shot_name)


func shot_sandbox(shot_name: String) -> void:
	app._set_section(app.SEC_SB)
	app._sandbox_demo()
	await seconds(10.0)
	await save(shot_name)
