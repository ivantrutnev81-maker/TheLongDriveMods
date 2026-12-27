extends SceneTree
## Parameterized TLD Library end-to-end flow test (selects releases by tag/version, never by hardcoded index).
## Args: -- <phase> [mod_id] [target_ver] [rollback_ver] [expected_runtime_ver]
var lib
var failed = false

func _initialize():
	go.call_deferred()

func check(ok, msg):
	print("PASS " if ok else "FAIL ", msg)
	if not ok:
		failed = true
	return ok

func find_release_idx(rows: Array, ver: String) -> int:
	var want := ver.trim_prefix("v")
	for i in rows.size():
		if str(rows[i].get("version", "")) == want:
			return i
	return -1

func go():
	lib = load("res://addons/tld_library/boot.gd").new()
	root.add_child(lib)
	var args := OS.get_cmdline_user_args()
	var phase := args[0] if args.size() > 0 else "install"
	var mod_id := args[1] if args.size() > 1 else "tld_frame"
	var target_ver := (args[2] if args.size() > 2 else "2.1.0").trim_prefix("v")
	var rollback_ver := (args[3] if args.size() > 3 else "2.0.0").trim_prefix("v")
	var runtime_ver := args[4] if args.size() > 4 else target_ver.get_slice(".", 0) + "." + target_ver.get_slice(".", 1)
	print("PHASE ", phase, " mod=", mod_id, " target=", target_ver, " rollback=", rollback_ver, " ", OS.get_user_data_dir())

	if phase == "corrupt":
		check(lib.active.is_empty() and lib.faults.has(mod_id), "corrupt PCK skipped")
	elif phase == "start":
		check(lib.active.has(mod_id), "autoload mounted after restart")
		if lib.active.has(mod_id):
			var node = lib.active[mod_id]
			if "VERSION" in node:
				check(str(node.VERSION) == runtime_ver, "correct runtime VERSION=" + str(node.VERSION))
		lib.change(mod_id)
		check(not lib.state.installed[mod_id].enabled and lib.dirty, "disable")
	elif phase == "off":
		check(lib.active.is_empty(), "off after restart")
		lib.change(mod_id, true)
		check(lib.state.installed.is_empty(), "uninstall")
	elif phase == "removed":
		check(lib.active.is_empty() and lib.state.installed.is_empty(), "clean start")
	elif phase == "external":
		# Verify standalone autoload guard prevents double-loading for all known standalone mods
		for pair in [["tld_frame", "TldFrame"], ["cs_shop_mod", "CsShopMod"], ["ap33", "AP33"], ["road_rescue", "RoadRescue"]]:
			var fake := Node.new()
			fake.name = pair[1]
			root.add_child(fake)
			check(lib.external(pair[0]), "external guard detects /root/" + pair[1])
			fake.free()
			check(not lib.external(pair[0]), "external guard clears after removing /root/" + pair[1])
	else:
		var page = lib.build_page()
		root.add_child(page)
		page.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
		await process_frame
		while lib.refreshing:
			await process_frame
		print(lib.message, lib.releases.keys())
		var rows: Array = lib.releases.get(mod_id, [])
		var idx_target := find_release_idx(rows, target_ver)
		var idx_rollback := find_release_idx(rows, rollback_ver)
		if not check(idx_target >= 0 and idx_rollback >= 0, "found target v" + target_ver + " and rollback v" + rollback_ver):
			quit(1)
			return
		check(lib.source_url("https://github.com/a/b") == "https://raw.githubusercontent.com/a/b/HEAD/catalog.json", "repo conversion")
		check(lib.source_url("http://github.com/a/b") == "" and not lib.valid_id("../x"), "unsafe paths")
		lib.search_changed("нет_совпадений")
		check(lib.grid.get_child(0) is Label, "no matches")
		lib.search_changed(str(lib.registry[mod_id].name).to_lower())
		check(lib.grid.get_child(0) is Button, "search")
		lib.search_changed("")
		lib.switch_tab(2)
		var repo := "https://github.com/ivantrutnev81-maker/tld-mods-catalog"
		var before_count: int = lib.registry.size()
		await lib.add_source(repo)
		check(lib.state.sources.size() == 2 and lib.registry.size() == before_count, "user source + duplicate filtering " + lib.message)
		await lib.remove_source(lib.source_url(repo))
		check(lib.state.sources.size() == 1, "remove source")
		lib.switch_tab(0)
		var card = lib.grid.find_child("Card_" + mod_id, true, false)
		if not check(is_instance_valid(card), "find card Card_" + mod_id):
			quit(1)
			return
		card.emit_signal("pressed")
		check(lib.selected == mod_id, "open card")
		var shots: Array = lib.registry[mod_id].screenshots
		for i in mini(shots.size(), 3):
			var img: String = shots[i]
			for t in 700:
				if FileAccess.file_exists(lib.cache_name(img) + ".img"):
					break
				await create_timer(0.01).timeout
			check(FileAccess.file_exists(lib.cache_name(img) + ".img"), "screenshot " + str(i))
			var pic = lib.body.find_children("*", "TextureRect", true, false)[0]
			var mouse = InputEventMouseButton.new()
			mouse.button_index = MOUSE_BUTTON_LEFT
			mouse.pressed = true
			pic.gui_input.emit(mouse)
			check(is_instance_valid(lib.viewer), "zoom " + str(i))
			lib.close_viewer()
			lib.shift(1)
		var v = lib.page.find_child("Versions", true, false)
		v.select(idx_rollback)
		v.item_selected.emit(idx_rollback)
		lib.page.find_child("Install", true, false).emit_signal("pressed")
		while lib.busy:
			await process_frame
		print("Install rollback version result: ", lib.message)
		if not check(lib.state.installed.has(mod_id), "install rollback version"):
			quit(2)
			return
		check(lib.state.installed[mod_id].version == rollback_ver and lib.banner.visible, "version picker (" + rollback_ver + ") + banner")
		check(lib.status(lib.registry[mod_id]) == "Обновление", "update available")
		await lib.install_mod(mod_id, idx_target)
		print("Upgrade result: ", lib.message)
		check(lib.state.installed[mod_id].version == target_ver, "upgrade " + rollback_ver + " -> " + target_ver)
		await lib.install_mod(mod_id, idx_rollback)
		check(lib.state.installed[mod_id].version == rollback_ver, "rollback " + target_ver + " -> " + rollback_ver)
		await lib.install_mod(mod_id, idx_target)
		check(lib.state.installed[mod_id].version == target_ver, "re-upgrade -> " + target_ver)
		check(lib.status(lib.registry[mod_id]) == "Установлен", "installed")
		lib.restart_game()
		check("вручную" in lib.message, "manual restart headless")
		check(not lib.zip_ok("broken".to_utf8_buffer()), "bad ZIP")
		check("SHA-256" in lib.unpack("wrong".to_utf8_buffer(), lib.registry[mod_id], rows[idx_target]), "SHA mismatch")
		lib.switch_tab(1)
		for i in 12:
			lib.switch_tab(i % 3)
			await process_frame
		await process_frame
		print("remaining HTTP nodes ", lib.get_child_count())
	print("DONE ", phase)
	quit(1 if failed else 0)
