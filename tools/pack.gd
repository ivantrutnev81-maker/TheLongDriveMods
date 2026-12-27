extends SceneTree
## Generic Godot 4.8 PCK v4 packer for TLD Library mods.
## Usage:
##   godot --headless --script tools/pack.gd -- <mod_id> <src_dir> <out_pck> [--shot <out_dir> <expected_version>]
## Every file inside <src_dir> (except dotfiles/.gdignore/__pycache__) is packed under res://mods/<mod_id>/.

func _initialize() -> void:
	call_deferred("bake")

func _collect_files(dir_path: String, rel: String, out: Array) -> void:
	var d := DirAccess.open(dir_path)
	if d == null:
		return
	d.list_dir_begin()
	var name := d.get_next()
	while name != "":
		if not name.begins_with(".") and name != "__pycache__":
			var full := dir_path.path_join(name)
			var r := name if rel.is_empty() else rel + "/" + name
			if d.current_is_dir():
				_collect_files(full, r, out)
			else:
				out.append([r, full])
		name = d.get_next()
	d.list_dir_end()

func bake() -> void:
	var args := OS.get_cmdline_user_args()
	if args.size() < 3:
		printerr("Usage: pack.gd -- <mod_id> <src_dir> <out_pck> [--shot <out_dir> <expected_version>]")
		quit(2)
		return
	var mod_id := args[0]
	var src_dir := args[1]
	var out_pck := args[2]
	var files: Array = []
	_collect_files(src_dir, "", files)
	files.sort_custom(func(a, b): return a[0] < b[0])
	var has_boot := false
	var p := PCKPacker.new()
	if p.pck_start(out_pck) != OK:
		printerr("pck_start failed: ", out_pck)
		quit(3)
		return
	for pair in files:
		var rel: String = pair[0]
		var full: String = pair[1]
		if rel == "boot.gd":
			has_boot = true
		var res_path := "res://mods/%s/%s" % [mod_id, rel]
		if p.add_file(res_path, full) != OK:
			printerr("add_file failed: ", res_path)
			quit(4)
			return
	if not has_boot:
		printerr("Missing boot.gd in ", src_dir)
		quit(5)
		return
	if p.flush() != OK:
		printerr("flush failed: ", out_pck)
		quit(6)
		return
	print("[PACK] OK id=%s entries=%d out=%s" % [mod_id, files.size(), out_pck])

	if args.size() >= 6 and args[3] == "--shot":
		var shot_dir := args[4]
		var expected_ver := args[5]
		if not ProjectSettings.load_resource_pack(out_pck, false):
			printerr("Failed to mount built PCK for screenshot verification")
			quit(7)
			return
		var sc: Script = load("res://mods/%s/boot.gd" % mod_id)
		var panel: Node = sc.new()
		root.add_child(panel)
		var actual_ver := str(panel.get("VERSION"))
		if not expected_ver.is_empty() and actual_ver != expected_ver and not expected_ver.begins_with(actual_ver + "."):
			printerr("Version mismatch! Expected ", expected_ver, " got ", actual_ver)
			quit(8)
			return
		if "ui" in panel and panel.ui:
			panel.ui.show()
			if panel.has_method("_paint"):
				panel.call("_paint")
			for i in 2:
				if i and panel.has_method("_flip"):
					panel.call("_flip", 1)
				await process_frame
				await RenderingServer.frame_post_draw
				var img := root.get_texture().get_image()
				img.get_region(Rect2(Vector2.ZERO, panel.ui.size + Vector2(36, 36))).save_png(shot_dir.path_join("panel_%d.png" % (i + 1)))
	quit(0)
