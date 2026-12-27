extends Node
var lib
func _ready():
	process_mode=PROCESS_MODE_ALWAYS
	run.call_deferred()

func shot(name):
	for i in 6: await get_tree().process_frame
	if DisplayServer.get_name()!="headless":
		await RenderingServer.frame_post_draw
		get_viewport().get_texture().get_image().save_png("user://"+name+".png")

func run():
	lib = get_node("/root/TldLibrary")
	var menu=get_node("/root/Menu")
	print("[TEST] start ",ProjectSettings.get_setting("application/config/version")," ",OS.get_user_data_dir())
	for i in 1000:
		if is_instance_valid(menu.layout) and menu.is_main_menu(): break
		await get_tree().process_frame
	if DisplayServer.get_name()!="headless":
		get_window().mode = Window.MODE_WINDOWED
		await get_tree().process_frame
		get_window().size = Vector2i(1280,720) if "1280x720" in OS.get_user_data_dir() else Vector2i(1920,1080)
		for k in 4: await get_tree().process_frame
	var nav=menu.layout.get_node("%Nav")
	var key=nav.get_node_or_null("tld_library")
	if not key:
		print("[TEST] NO BUTTON")
		get_tree().quit()
		return
	print("[TEST] BUTTON ",key.text," ",get_viewport().get_visible_rect())
	key.pressed.emit()
	await get_tree().process_frame
	while lib.refreshing: await get_tree().process_frame
	print("[TEST] menu ",menu.current_page()," registry ",lib.registry.keys()," ",lib.message)
	if DisplayServer.get_name()!="headless":
		for i in 2000:
			if get_tree().current_scene.get("_up")==true: break
			await get_tree().process_frame
		var splash = get_tree().current_scene.get("_loading")
		if is_instance_valid(splash): splash.hide()
		await get_tree().create_timer(1.4).timeout
	await shot("catalog")
	print("[TEST] layout ",lib.page.get_global_rect()," button ",key.get_global_rect())
	if lib.registry.has("tld_frame"):
		lib.grid.get_child(0).emit_signal("pressed")
		await get_tree().create_timer(1.5).timeout
		await shot("details")
		if not lib.state.installed.has("tld_frame"): await lib.install_mod("tld_frame",0)
		else: lib.change("tld_frame")
		print("[TEST] install ",lib.message," banner ",lib.banner.visible," active ",lib.active.keys())
		await shot("installed")
		lib.switch_tab(1)
		await shot("list")
		lib.switch_tab(2)
		await shot("sources")
		menu.close_page()
		await shot("menu")
	print("[TEST] DONE")
	get_tree().quit()
