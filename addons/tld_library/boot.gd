extends Node
## TLD Library • retail Godot 4.8. The host menu owns the page and its children.
const MAIN = "https://raw.githubusercontent.com/ivantrutnev81-maker/tld-mods-catalog/main/catalog.json"
const CACHE = "user://mod_cache/"
const STATE = "user://mods_state.json"
const MODS = "user://mods/"
const LIMIT = 134217728
const EXPAND = Control.SIZE_EXPAND_FILL
var state = {"sources":[MAIN], "installed":{}}
var registry = {}
var image_requests = {}
var image_queue = []
var downloading_images = 0
var releases = {}
var active = {}
var faults = {}
var dirty = false
var locked = false
var busy = false
var refreshing = false
var download: HTTPRequest
var menu: Node
var page: VBoxContainer
var body: VBoxContainer
var banner: HBoxContainer
var notice: Label
var progress: ProgressBar
var grid: GridContainer
var viewer: Control
var tab = 0
var selected = ""
var query = ""
var filter_tag = ""
var gallery_index = 0
var message = ""


func _ready():
	process_mode = PROCESS_MODE_ALWAYS
	var ver = Engine.get_version_info()
	if ver.major != 4 or ver.minor != 8:
		push_warning("[Library] Requires Godot 4.8")
		return
	for folder in [CACHE, MODS]:
		if DirAccess.make_dir_recursive_absolute(folder) != OK or linked(folder.trim_suffix("/")):
			locked = true
	if FileAccess.file_exists(STATE):
		var data = read_json(STATE)
		if data is Dictionary and data.get("installed") is Dictionary and data.get("sources") is Array:
			state = data
			for id in state.installed.keys():
				var record = state.installed[id]
				if not valid_record(id,record):
					problem(id,"Некорректная запись в mods_state.json")
					state.installed.erase(id)
		else:
			locked = true
	if locked:
		message = "Проверьте mods_state.json и папки mods, mod_cache. Запись отключена."
		push_warning(message)
	else:
		clean_pending()
		load_enabled()
	menu = get_node_or_null("/root/Menu")
	if is_instance_valid(menu) and menu.has_method("add_page"):
		menu.call("add_page","tld_library","МОДЫ",build_page,20,2)
		print("[Library] main menu registered")

func _exit_tree():
	for n in get_children():
		if n is HTTPRequest:
			n.cancel_request()
	if is_instance_valid(viewer):
		viewer.queue_free()

func matches(value,pattern):
	if not value is String: return false
	var re = RegEx.new()
	return re.compile(pattern) == OK and re.search(value) != null

func valid_id(id):
	return matches(id,"^[a-z][a-z0-9_]{0,55}$") and not matches(id,"^(con|prn|aux|nul|com[1-9]|lpt[1-9])$")

func valid_hash(h):
	return matches(h,"^[0-9a-fA-F]{64}$")

func decode(bytes):
	var parser = JSON.new()
	if not bytes.is_empty() and parser.parse(bytes.get_string_from_utf8()) == OK:
		return parser.data
	return null

func read_json(path):
	if not FileAccess.file_exists(path): return null
	return decode(FileAccess.get_file_as_bytes(path))

func write_bytes(path,bytes):
	var tmp = path+".tmp"
	if linked(path) or linked(tmp): return false
	var f = FileAccess.open(tmp,FileAccess.WRITE)
	if not f: return false
	var ok = f.store_buffer(bytes)
	f.flush()
	ok = ok and f.get_error() == OK
	f.close()
	return ok and DirAccess.rename_absolute(tmp,path) == OK

func write_json(path,data):
	return write_bytes(path, JSON.stringify(data,"\t").to_utf8_buffer())

func commit(next, restart=true):
	if locked or not write_json(STATE,next):
		say("Не удалось записать mods_state.json. Проверьте права и свободное место.")
		return false
	state = next
	dirty = dirty or restart
	if is_instance_valid(banner): banner.visible = dirty
	return true

func digest(bytes,kind=HashingContext.HASH_SHA256):
	var ctx = HashingContext.new()
	ctx.start(kind)
	ctx.update(bytes)
	return ctx.finish().hex_encode()

func package_dir(id,sha):
	return MODS+id+"/"+sha+"/"

const EXTERNAL_AUTOLOADS = {
	"tld_frame": ["TldFrame", "TldOpt"],
	"cs_shop_mod": ["CsShopMod", "CsShopModBoot"],
	"ap33": ["AP33"],
	"road_rescue": ["RoadRescue"],
}

func external(id):
	for auto in EXTERNAL_AUTOLOADS.get(id, []):
		if has_node("/root/"+auto) or ProjectSettings.has_setting("autoload/"+auto):
			return true
	return false

func valid_record(id,record):
	if not valid_id(id) or not record is Dictionary or not valid_hash(record.get("sha")): return false
	if not record.get("enabled") is bool or not repo_ok(record.get("repo")) or not record.get("version") is String: return false
	if not record.get("dependencies",[]) is Array or not record.get("info") is Dictionary: return false
	if not catalog_ok({"mods":[record.info]}) or record.info.id!=id or record.info.repo!=record.repo: return false
	return true

func valid_manifest(m,id,version):
	if not m is Dictionary or m.get("id") != id or m.get("version") != version: return false
	if not matches(version,"^[0-9]+[.][0-9]+[.][0-9]+$"): return false
	if not matches(m.get("entry_pck"),"^[a-zA-Z0-9_-]{1,70}[.]pck$"): return false
	if m.get("entry_script","res://mods/"+id+"/boot.gd") != "res://mods/"+id+"/boot.gd": return false
	if not m.get("dependencies",[]) is Array: return false
	for dep in m.get("dependencies",[]):
		if not valid_id(dep) or dep == id: return false
	return not m.has("sha256") or valid_hash(m.sha256)

func compatible(m):
	var required = str(m.get("min_game_version","")).replace("-","/")
	var game = str(ProjectSettings.get_setting("application/config/version","")).replace("-","/")
	if required.is_empty() or game.is_empty(): return true
	return game >= required if required.contains("/") else not newer(required,game)

func newer(a,b):
	var x = str(a).split(".")
	var y = str(b).split(".")
	for i in 3:
		var n = int(x[i]) if i<x.size() else 0
		var k = int(y[i]) if i<y.size() else 0
		if n != k: return n > k
	return false

# Validate every PCK directory entry before mounting. No game path replacement.
func valid_pack(buf,id):
	var n = buf.size()
	if n < 104 or n > LIMIT or buf.slice(0,4).get_string_from_ascii() != "GDPC": return false
	if buf.decode_u32(4)!=4 or buf.decode_u32(8)!=4 or buf.decode_u32(12)>8 or buf.decode_u32(20)!=2: return false
	var base = buf.decode_u64(24)
	var pos = buf.decode_u64(32)
	if base<96 or pos<base or pos>n-4: return false
	var end = pos
	var count = buf.decode_u32(pos)
	if count<1 or count>8192: return false
	pos += 4
	var seen = {}
	for i in count:
		if pos+4>n: return false
		var length = buf.decode_u32(pos)
		pos += 4
		if length<1 or length>1024 or pos+length+36>n: return false
		var path = buf.slice(pos,pos+length).get_string_from_utf8()
		pos += length
		if not path.begins_with("mods/"+id+"/") or path.contains("..") or path.contains("\\") or path.contains(":") or seen.has(path): return false
		seen[path] = true
		var offset = buf.decode_u64(pos)
		var size = buf.decode_u64(pos+8)
		if offset<0 or offset>end-base or size<0 or size>end-base-offset or buf.decode_u32(pos+32)!=0: return false
		if size>0 and digest(buf.slice(base+offset,base+offset+size),HashingContext.HASH_MD5)!=buf.slice(pos+16,pos+32).hex_encode(): return false
		pos += 36
	return seen.has("mods/"+id+"/boot.gd")

func problem(id,why):
	faults[id] = why
	push_warning("[Library] "+str(id)+": "+why)

func requires_arguments(method):
	return method.name=="_init" and method.args.size()>method.default_args.size()

func load_enabled():
	var ids = state.installed.keys()
	ids.sort()
	var pending = {}
	for id in ids:
		var item = state.installed[id]
		if not valid_id(id) or not item is Dictionary or not valid_hash(item.get("sha")) or not item.get("version") is String:
			problem(id,"Повреждена запись")
			continue
		if item.get("enabled") != true: continue
		if external(id):
			problem(id,"Уже загружен отдельно")
			continue
		var dir = package_dir(id,item.sha)
		var m = read_json(dir+"mod.json")
		if not valid_manifest(m,id,item.version) or not compatible(m):
			problem(id,"Недоступен или несовместим mod.json")
			continue
		pending[id] = m
	while pending.size():
		var before = pending.size()
		for id in pending.keys():
			var m = pending[id]
			var ready = true
			for dep in m.get("dependencies",[]):
				if not active.has(dep): ready = false
			if not ready: continue
			pending.erase(id)
			var sha = state.installed[id].sha
			var file = package_dir(id,sha)+m.entry_pck
			var path = "res://mods/"+id+"/boot.gd"
			if not FileAccess.file_exists(file) or FileAccess.get_sha256(file)!=sha or m.get("sha256",sha).to_lower()!=sha or not valid_pack(FileAccess.get_file_as_bytes(file),id):
				problem(id,"Неверный PCK или SHA-256")
				continue
			if FileAccess.file_exists(path) or not ProjectSettings.load_resource_pack(file,false):
				problem(id,"Конфликт пути или ошибка подключения")
				continue
			var script = ResourceLoader.load(path,"Script",ResourceLoader.CACHE_MODE_IGNORE) as Script
			if not script or not script.can_instantiate() or script.get_script_method_list().any(requires_arguments) or not ClassDB.is_parent_class(script.get_instance_base_type(),"Node"):
				problem(id,"Невозможно загрузить boot.gd")
				continue
			if id=="tld_frame": DirAccess.make_dir_recursive_absolute("user://tld_frame")
			var node = script.new()
			if not is_instance_valid(node) or not node is Node:
				problem(id,"Ошибка запуска")
				continue
			node.name = "Mod_"+id
			add_child(node)
			active[id] = node
			print("[Library] loaded ",id," ",m.version)
		if pending.size()==before:
			for id in pending: problem(id,"Отсутствует зависимость или есть цикл")
			break

func https(url):
	if not url is String or url.length()>4096 or not url.begins_with("https://"): return false
	var host = url.substr(8).get_slice("/",0).to_lower()
	return matches(host,"^[a-z0-9-]+([.][a-z0-9-]+)*[.][a-z]{2,}$") and not host.ends_with(".local") and not url.contains("\\") and not url.contains("\n") and not url.contains("\r")

func repo_ok(repo):
	return matches(repo,"^[A-Za-z0-9_-]{1,60}/[A-Za-z0-9._-]{1,100}$") and not repo.contains("..") and not repo.ends_with("/.")

func source_url(input):
	var value = str(input).strip_edges().trim_suffix("/")
	if repo_ok(value): value = "https://github.com/"+value
	if not https(value): return ""
	if value.begins_with("https://github.com/"):
		var rest = value.substr(19).trim_suffix(".git")
		if repo_ok(rest):
			return "https://raw.githubusercontent.com/"+rest+"/HEAD/catalog.json"
		if rest.contains("/blob/"):
			value = "https://raw.githubusercontent.com/"+rest.replace("/blob/","/")
	if not value.get_slice("?",0).ends_with("/catalog.json"): return ""
	return value

func fetch(url,limit,track=false):
	for step in 6:
		if not https(url): return {"error":"Допускаются только публичные адреса HTTPS."}
		var h = HTTPRequest.new()
		add_child(h)
		h.timeout = 90 if track else 15
		h.body_size_limit = limit
		h.accept_gzip = false
		h.max_redirects = 0
		h.use_threads = true
		if track: download = h
		var err = h.request(url,["User-Agent: TLD-Library/1.0"])
		if err!=OK:
			h.queue_free()
			return {"error":"Некорректный адрес или нет сети."}
		var res = await h.request_completed
		if track: download = null
		h.queue_free()
		if res[1] in [301,302,303,307,308]:
			url = ""
			for header in res[2]:
				if header.to_lower().begins_with("location:"):
					url = header.substr(9).strip_edges()
			continue
		if res[1] in [403,429]: return {"error":"GitHub ограничил запросы. Повторите позже."}
		if res[0]==HTTPRequest.RESULT_BODY_SIZE_LIMIT_EXCEEDED: return {"error":"Файл превышает допустимый размер."}
		if res[0]!=HTTPRequest.RESULT_SUCCESS: return {"error":"Нет соединения. Проверьте сеть и сертификат HTTPS."}
		if res[1]!=200: return {"error":"Ошибка HTTP "+str(res[1])+". Проверьте адрес."}
		return {"bytes":res[3]}
	return {"error":"Слишком много перенаправлений HTTPS."}

func cache_name(url):
	return CACHE+url.sha256_text()

func catalog_ok(data):
	if not data is Dictionary or not data.get("mods") is Array or data.mods.size()>500: return false
	for m in data.mods:
		if not m is Dictionary or not valid_id(m.get("id")) or not repo_ok(m.get("repo")): return false
		if not m.get("name") is String or not m.get("author") is String or m.name.length()>120 or m.author.length()>80: return false
		if not m.get("tags",[]) is Array or not m.get("screenshots",[]) is Array: return false
		for key in ["short_description","description","version","icon_url","game_branch"]:
			if not m.get(key,"") is String: return false
		if m.has("sha256") and not valid_hash(m.sha256): return false
		if m.get("tags",[]).size()>32 or m.get("screenshots",[]).size()>40 or m.get("version","").length()>32: return false
		for tag in m.get("tags",[]):
			if not tag is String or tag.length()>45: return false
		for link in m.get("screenshots",[]):
			if not https(link): return false
	return true

func release_rows(data,repo):
	var rows = []
	if not data is Array: return rows
	for item in data:
		if not item is Dictionary or item.get("draft",false) or item.get("prerelease",false): continue
		var version = str(item.get("tag_name","")).trim_prefix("v")
		if not matches(version,"^[0-9]+[.][0-9]+[.][0-9]+$") or not item.get("assets") is Array: continue
		for asset in item.assets:
			if not asset is Dictionary or not str(asset.get("name","")).ends_with(".zip"): continue
			var url = str(asset.get("browser_download_url",""))
			if not url.begins_with("https://github.com/"+repo+"/releases/download/"): continue
			var hash = str(asset.get("digest","")).trim_prefix("sha256:").to_lower()
			if hash == "<null>": hash = ""
			var rx = RegEx.new()
			rx.compile("(?i)sha[-_ ]?256[ :=`]+([a-f0-9]{64})")
			var found = rx.search(str(item.get("body","")))
			if found:
				if hash!="" and hash!=found.get_string(1).to_lower(): hash = "conflict"
				else: hash = found.get_string(1).to_lower()
			rows.append({"version":version,"url":url,"sha":hash,"size":int(asset.get("size",0))})
			break
	rows.sort_custom(func(a,b): return newer(a.version,b.version))
	return rows

func refresh():
	if refreshing or locked or busy: return
	refreshing = true
	say("Получаем каталоги…")
	var messages = []
	var fresh = {}
	var versions = {}
	for source in state.sources.duplicate():
		if not source is String or source_url(source)=="": continue
		var path = cache_name(source)+".json"
		var r = await fetch(source,2097152)
		var data = decode(r.bytes) if r.has("bytes") else null
		if catalog_ok(data):
			write_json(path,data)
		else:
			messages.append(r.get("error","Неверный каталог."))
			data = read_json(path)
			if not catalog_ok(data): continue
			messages.append("Используется кэш.")
		for m in data.mods:
			if fresh.has(m.id): continue
			var prior = state.installed.get(m.id,{})
			if prior is Dictionary and prior.get("repo",m.repo)!=m.repo:
				messages.append("Конфликт источников для "+m.id)
				continue
			m.source = source
			fresh[m.id] = m
	registry = fresh
	releases = {}
	for id in registry:
		var m = registry[id]
		var url = "https://api.github.com/repos/"+m.repo+"/releases?per_page=100"
		var path = cache_name(url)+".json"
		var rows = release_rows(read_json(path),m.repo)
		if rows.size(): releases[id] = rows
	if is_instance_valid(body) and tab==0 and selected=="": render()
	for id in registry:
		var m = registry[id]
		var url = "https://api.github.com/repos/"+m.repo+"/releases?per_page=100"
		if not versions.has(url):
			var r = await fetch(url,4194304)
			var data = decode(r.bytes) if r.has("bytes") else null
			if data is Array:
				write_json(cache_name(url)+".json",data)
				versions[url] = release_rows(data,m.repo)
			else:
				messages.append(r.get("error","Не удалось прочитать список версий."))
				versions[url] = releases.get(id,[])
		releases[id] = versions[url]
	refreshing = false
	if messages.size(): say(" ".join(messages.slice(0,2)))
	else: say("Модов в библиотеке: %d   •   Источников: %d" % [registry.size(),state.sources.size()])
	if is_instance_valid(body) and not busy: render()

func add_source(raw):
	if refreshing or busy or locked:
		say("Дождитесь окончания загрузки.")
		return
	var url = source_url(raw)
	if url=="": say("Введите HTTPS-ссылку на catalog.json или GitHub-репозиторий."); return
	if url in state.sources: say("Этот источник уже подключён."); return
	refreshing = true
	say("Проверяем каталог…")
	var r = await fetch(url,2097152)
	refreshing = false
	if not r.has("bytes"): say(r.error); return
	var data = decode(r.bytes)
	if not catalog_ok(data): say("Не удалось прочитать catalog.json. Проверьте поля модов."); return
	var next = state.duplicate(true)
	next.sources.append(url)
	if commit(next,false):
		write_json(cache_name(url)+".json",data)
		render()
		await refresh()

func remove_source(url):
	if refreshing or busy: say("Дождитесь окончания загрузки."); return
	var next = state.duplicate(true)
	next.sources.erase(url)
	if commit(next,false):
		render()
		await refresh()

func texture(bytes):
	if bytes.size()<16: return null
	var img = Image.new()
	var error = ERR_FILE_CORRUPT
	if bytes.decode_u32(0)==0x474e5089:
		if bytes.size()<24: return null
		var w = bytes[16]*16777216+bytes[17]*65536+bytes[18]*256+bytes[19]
		var h = bytes[20]*16777216+bytes[21]*65536+bytes[22]*256+bytes[23]
		if w>8192 or h>8192 or w*h>16777216: return null
		error = img.load_png_from_buffer(bytes)
	elif bytes[0]==255 and bytes[1]==216: error = img.load_jpg_from_buffer(bytes)
	elif bytes.slice(8,12).get_string_from_ascii()=="WEBP": error = img.load_webp_from_buffer(bytes)
	if error!=OK or img.is_empty(): return null
	return ImageTexture.create_from_image(img)

func picture(target,url):
	if locked or not https(url): return
	var path = cache_name(url)+".img"
	var tex = null
	if FileAccess.file_exists(path): tex = texture(FileAccess.get_file_as_bytes(path))
	if tex:
		target.texture = tex
		return
	if not image_requests.has(url):
		image_requests[url] = []
		image_queue.append(url)
	image_requests[url].append(weakref(target))
	pump_images()

func pump_images():
	while downloading_images<4 and not image_queue.is_empty():
		downloading_images += 1
		get_picture(image_queue.pop_front())

func get_picture(url):
	var r = await fetch(url,8388608)
	var tex = null
	if r.has("bytes"):
		tex = texture(r.bytes)
		if tex: write_bytes(cache_name(url)+".img",r.bytes)
	for ref in image_requests[url]:
		var target = ref.get_ref()
		if is_instance_valid(target) and not target.is_queued_for_deletion():
			target.texture = tex
			if not tex: target.tooltip_text = "Изображение недоступно"
	image_requests.erase(url)
	downloading_images -= 1
	pump_images()

func _process(_delta):
	if busy and is_instance_valid(download) and is_instance_valid(progress):
		var total = download.get_body_size()
		if total>0: progress.value = clampf(100.0*download.get_downloaded_bytes()/total,0,100)

func linked(path):
	var home = DirAccess.open("user://")
	return home == null or home.is_link(ProjectSettings.globalize_path(path))

# Only read two bounded entries with ZIPReader. No path supplied by an archive is extracted.
func zip_ok(buf):
	var n = buf.size()
	if n<98 or n>LIMIT: return false
	var end = n-22
	if buf.decode_u32(end)!=0x06054b50 or buf.decode_u16(end+10)!=2: return false
	var p = buf.decode_u32(end+16)
	var names = {}
	for i in 2:
		if p+46>end or buf.decode_u32(p)!=0x02014b50: return false
		var sz = buf.decode_u32(p+24)
		var length = buf.decode_u16(p+28)
		var off = buf.decode_u32(p+42)
		if sz<1 or sz>LIMIT or length<1 or length>80 or p+46+length>end or off+30>p: return false
		if buf.decode_u16(p+10) not in [0,8] or buf.decode_u16(p+8)&1: return false
		var key = buf.slice(p+46,p+46+length).get_string_from_utf8()
		if key=="mod.json":
			if sz>65536: return false
		elif not matches(key,"^[a-zA-Z0-9_-]{1,70}[.]pck$"): return false
		if names.has(key) or buf.decode_u32(off)!=0x04034b50: return false
		names[key] = true
		p += 46+length+buf.decode_u16(p+30)+buf.decode_u16(p+32)
	return p==end and names.has("mod.json")

func unpack(buf,mod,row):
	var id = mod.id
	if not valid_id(id) or not repo_ok(mod.repo): return "Недопустимый идентификатор."
	if external(id): return "Отдельная версия FrameTime уже подключена."
	if state.installed.has(id) and state.installed[id].repo!=mod.repo: return "Конфликт репозиториев."
	var sha = digest(buf)
	if row.sha!="" and sha!=row.sha: return "Не совпадает SHA-256 релиза. Установка отменена."
	if mod.get("version","")==row.version and mod.has("sha256") and sha!=mod.sha256.to_lower(): return "Не совпадает SHA-256 из каталога."
	if not zip_ok(buf): return "Повреждён ZIP. Ожидаются mod.json и один файл PCK."
	var temp = CACHE+"pending-"+sha+".zip"
	if not write_bytes(temp,buf): return "Не удалось записать архив."
	var zip = ZIPReader.new()
	if zip.open(temp)!=OK:
		DirAccess.remove_absolute(temp)
		return "Архив не открывается."
	var m = decode(zip.read_file("mod.json"))
	var data = PackedByteArray()
	if valid_manifest(m,id,row.version) and zip.file_exists(m.entry_pck):
		data = zip.read_file(m.entry_pck)
	zip.close()
	DirAccess.remove_absolute(temp)
	if data.is_empty(): return "В архиве нет корректного mod.json или PCK этой версии."
	if not compatible(m): return "Требуется игра версии "+str(m.min_game_version)
	var hash = digest(data)
	if m.has("sha256") and hash!=m.sha256.to_lower(): return "SHA-256 пакета не совпадает с mod.json."
	if not valid_pack(data,id): return "Повреждён PCK или он содержит чужие пути."
	for dep in m.get("dependencies",[]):
		if not state.installed.get(dep,{}).get("enabled",false): return "Сначала установите и включите "+dep
	var dir = package_dir(id,hash)
	if linked(MODS+id) or linked(dir.trim_suffix("/")) or DirAccess.make_dir_recursive_absolute(dir)!=OK:
		return "Не удалось создать папку мода."
	var old = state.installed.get(id,{})
	if not write_bytes(dir+m.entry_pck,data) or not write_json(dir+"mod.json",m):
		return "Нет доступа к файлам мода."
	var next = state.duplicate(true)
	next.installed[id] = {"enabled":old.get("enabled",true),"version":row.version,"sha":hash,"repo":mod.repo,"info":mod,"file":m.entry_pck,"dependencies":m.get("dependencies",[])}
	if not commit(next): return "Не удалось сохранить установку."
	if old.get("sha",hash)!=hash: cleanup(id,old)
	faults.erase(id)
	return ""

func cleanup(id,old):
	if not valid_id(id) or not valid_hash(old.get("sha")) or not matches(old.get("file"),"^[a-zA-Z0-9_-]{1,70}[.]pck$"): return
	var dir = package_dir(id,old.sha)
	if linked(MODS+id) or linked(dir.trim_suffix("/")): return
	for name in ["mod.json",old.file]:
		if not linked(dir+name) and FileAccess.file_exists(dir+name):
			if DirAccess.remove_absolute(dir+name)!=OK:
				queue_cleanup(id,old)
				return
	DirAccess.remove_absolute(dir)
	DirAccess.remove_absolute(MODS+id)

func queue_cleanup(id,item):
	var next = state.duplicate(true)
	if not next.has("cleanup"): next.cleanup = []
	next.cleanup.append({"id":id,"file":item.file,"sha":item.sha})
	commit(next,false)

func clean_pending():
	if not state.get("cleanup") is Array: return
	var tasks = state.cleanup
	var next = state.duplicate(true)
	next.erase("cleanup")
	if not commit(next,false): return
	for item in tasks:
		if item is Dictionary and valid_id(item.get("id")) and state.installed.get(item.id,{}).get("sha","")!=item.get("sha",""):
			cleanup(item.id,item)

func install_mod(id,index):
	if busy or locked or not registry.has(id) or index<0 or index>=releases.get(id,[]).size(): return
	var mod = registry[id]
	var row = releases[id][index]
	if external(id): say("FrameTime подключён через override.cfg. Дубликат заблокирован."); return
	if row.size>LIMIT: say("Размер архива превышает 128 МБ."); return
	busy = true
	progress.value = 0
	progress.show()
	say("Загрузка "+mod.name+"  v"+row.version+"…")
	var result = await fetch(row.url,LIMIT,true)
	var error = result.get("error","")
	if error=="":
		progress.value = 100
		error = unpack(result.bytes,mod,row)
	busy = false
	if is_instance_valid(progress): progress.hide()
	say(error if error!="" else mod.name+"  v"+row.version+" установлен.")
	if is_instance_valid(body): render()

func change(id,remove=false):
	if busy or locked or not state.installed.has(id): return
	var next = state.duplicate(true)
	var item = next.installed[id]
	if remove or item.enabled:
		for other in state.installed:
			var o = state.installed[other]
			if o is Dictionary and o.get("enabled",false) and id in o.get("dependencies",[]):
				say("Сначала отключите "+other)
				return
	else:
		if external(id): say("Уже подключён через override.cfg."); return
		for dep in item.get("dependencies",[]):
			if not state.installed.get(dep,{}).get("enabled",false): say("Сначала включите "+dep); return
	if remove: next.installed.erase(id)
	else: item.enabled = not item.enabled
	if commit(next):
		if remove:
			cleanup(id,item)
			selected = ""
		say("Мод удалён." if remove else ("Мод включён." if item.enabled else "Мод выключен."))
		if is_instance_valid(body): render()

func restart_game():
	if busy: say("Дождитесь завершения установки."); return
	if OS.has_feature("editor") or DisplayServer.get_name()=="headless" or not OS.get_executable_path().get_file().to_lower()=="thelongdrive.exe":
		say("Закройте игру и запустите её вручную через Steam.")
		return
	if OS.create_process(OS.get_executable_path(),PackedStringArray())>0:
		get_tree().quit()
	else: say("Не удалось перезапустить игру. Запустите её вручную через Steam.")

# Widgets inherit the retail menu font, button textures and keyboard navigation.
const GOLD = "ffcc78"
const MUTED = "c5cfc8"
const LIGHT = "f6f1df"
const GREEN = "9ce3a4"
func box(bg,pad=10,edge="00000000"):
	var style = StyleBoxFlat.new()
	style.bg_color = Color(bg)
	style.set_corner_radius_all(6)
	style.set_content_margin_all(pad)
	style.border_color = Color(edge)
	style.set_border_width_all(1)
	return style

func attach(parent,n,expand=false):
	parent.add_child(n)
	if expand: n.size_flags_horizontal = EXPAND
	return n

func rowbox(parent,spacing=8):
	var r = attach(parent,HBoxContainer.new())
	r.add_theme_constant_override("separation",spacing)
	return r

func column(parent,spacing=8):
	var c = attach(parent,VBoxContainer.new(),true)
	c.add_theme_constant_override("separation",spacing)
	return c

func panel(parent,bg="192327f5",pad=12):
	var p = attach(parent,PanelContainer.new(),true)
	p.add_theme_stylebox_override("panel",box(bg,pad,"50605d"))
	return p

func label(parent,txt,sz=15,col=LIGHT,wrap=false):
	var l = attach(parent,Label.new(),wrap)
	l.text = str(txt)
	l.add_theme_font_size_override("font_size",sz)
	l.add_theme_color_override("font_color",Color(col))
	l.add_theme_constant_override("outline_size",0)
	if wrap: l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	return l

func action(parent,title,cb,stretch=false):
	var b = attach(parent,Button.new(),stretch)
	b.text = title
	b.add_theme_font_size_override("font_size",15)
	b.custom_minimum_size.y = 34
	b.pressed.connect(cb)
	return b

func field(parent,placeholder,txt=""):
	var e = attach(parent,LineEdit.new(),true)
	e.placeholder_text = placeholder
	e.text = txt
	e.custom_minimum_size = Vector2(128,36)
	e.add_theme_font_size_override("font_size",16)
	e.add_theme_color_override("font_color",Color(LIGHT))
	e.add_theme_color_override("font_placeholder_color",Color(MUTED))
	e.add_theme_stylebox_override("normal",box("101b20",8,"536564"))
	e.add_theme_stylebox_override("focus",box("101b20",8,GOLD))
	return e

func scroll(parent):
	var s = attach(parent,ScrollContainer.new(),true)
	s.size_flags_vertical = EXPAND
	s.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	return s

func image_rect(parent,height):
	var pic = attach(parent,TextureRect.new(),true)
	pic.custom_minimum_size.y = height
	pic.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	pic.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	return pic

func clear(node):
	for child in node.get_children():
		node.remove_child(child)
		child.queue_free()

func say(txt):
	message = txt
	if is_instance_valid(notice):
		notice.text = txt
		notice.tooltip_text = txt

func build_page():
	page = VBoxContainer.new()
	page.name = "ModLibrary"
	page.size_flags_vertical = EXPAND
	page.size_flags_horizontal = EXPAND
	page.add_theme_constant_override("separation",7)
	page.visibility_changed.connect(page_visibility)
	var nav = rowbox(page)
	var names = ["Библиотека","Установленные","Источники"]
	for i in 3:
		var b = action(nav,names[i],switch_tab.bind(i),true)
		b.toggle_mode = true
	banner = rowbox(page)
	banner.visible = dirty
	var hint = label(banner,"Изменения вступят в силу после перезапуска",15,GOLD,true)
	hint.add_theme_stylebox_override("normal",box("5a3a19",7))
	action(banner,"Перезапустить игру",restart_game)
	body = column(page)
	body.size_flags_vertical = EXPAND
	progress = attach(page,ProgressBar.new(),true)
	progress.custom_minimum_size.y = 23
	progress.visible = busy
	notice = label(page,message,14,MUTED)
	notice.clip_text = true
	notice.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	render()
	if registry.is_empty() and not refreshing: refresh.call_deferred()
	return page

func page_visibility():
	if is_instance_valid(page) and not page.is_visible_in_tree(): close_viewer()

func switch_tab(i):
	tab = i
	selected = ""
	render()

func render():
	if not is_instance_valid(body): return

	clear(body)
	for i in 3:
		page.get_child(0).get_child(i).set_pressed_no_signal(tab==i)
	if selected!="":
		details()
	elif tab==0: library()
	elif tab==1: installed()
	else: sources()

func library():
	var bar = rowbox(body)
	var search = field(bar,"Поиск по названию или автору",query)
	search.text_changed.connect(search_changed)
	var tags = attach(bar,OptionButton.new())
	tags.add_theme_font_size_override("font_size",15)
	tags.fit_to_longest_item = false
	tags.custom_minimum_size.x = 164
	tags.add_item("Все теги")
	var values = []
	for mod in registry.values():
		for tag in mod.get("tags",[]):
			if not tag in values: values.append(tag)
	values.sort()
	if not filter_tag in values: filter_tag = ""
	for tag in values:
		tags.add_item(tag)
		if tag==filter_tag: tags.select(tags.item_count-1)
	tags.item_selected.connect(func(i): filter_tag = "" if i==0 else values[i-1]; draw_cards())
	action(bar,"Обновить список",refresh).disabled = refreshing or busy
	var holder = scroll(body)
	grid = attach(holder,GridContainer.new(),true)
	grid.add_theme_constant_override("h_separation",12)
	grid.add_theme_constant_override("v_separation",12)
	holder.resized.connect(resize_grid.bind(holder))
	resize_grid(holder)
	draw_cards()

func resize_grid(holder):
	if is_instance_valid(grid) and grid.get_parent()==holder:
		grid.columns = clampi(int((holder.size.x-12)/263.0),1,4)

func search_changed(value):
	query = value
	draw_cards()

func latest(m):
	var rows = releases.get(m.id,[])
	return rows[0].version if rows.size() else m.get("version","—")

func status(m):
	if external(m.id): return "Установлен отдельно"
	if not state.installed.has(m.id): return "Не установлен"
	if newer(latest(m),state.installed[m.id].version): return "Обновление"
	return "Установлен"

func ignore_mouse(n):
	for c in n.get_children():
		if c is Control: c.mouse_filter = Control.MOUSE_FILTER_IGNORE
		ignore_mouse(c)

func draw_cards():
	if not is_instance_valid(grid): return
	clear(grid)
	for m in registry.values():
		if filter_tag!="" and not filter_tag in m.get("tags",[]): continue
		if query.strip_edges()!="" and not (m.name+" "+m.author+" "+m.get("short_description","")).to_lower().contains(query.to_lower().strip_edges()): continue
		var card = action(grid,"",open_mod.bind(m.id),true)
		card.name = "Card_"+m.id
		card.custom_minimum_size = Vector2(225,264)
		card.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
		card.add_theme_stylebox_override("normal",box("192528f7",0,"53625f"))
		for mode in ["hover","focus","pressed"]: card.add_theme_stylebox_override(mode,box("243537",0,GOLD))
		var inner = column(card,5)
		inner.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
		inner.offset_left = 11
		inner.offset_top = 10
		inner.offset_right = -11
		inner.offset_bottom = -10
		var pic = image_rect(inner,113)
		pic.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_COVERED
		pic.clip_contents = true
		picture(pic,m.get("icon_url",""))
		var line = rowbox(inner)
		var title = label(line,m.name,18)
		title.size_flags_horizontal = EXPAND
		title.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
		label(line,"v"+latest(m),14,GOLD)
		var author = label(inner,m.author,13,MUTED)
		author.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
		var summary = label(inner,m.get("short_description",""),14,LIGHT,true)
		summary.max_lines_visible = 2
		summary.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
		summary.size_flags_vertical = EXPAND
		var badge = label(inner,status(m),13,GREEN if state.installed.has(m.id) or external(m.id) else GOLD)
		badge.add_theme_stylebox_override("normal",box("0e171a",4))
		badge.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		ignore_mouse(card)
	if not grid.get_child_count():
		label(grid,"Получаем каталог…" if refreshing else "Моды не найдены. Проверьте фильтры и источники.",16,MUTED,true)

func open_mod(id):
	selected = id
	gallery_index = 0
	render()

func installed():
	var list = column(scroll(body))
	var ids = state.installed.keys()
	ids.sort()
	for id in ids:
		var item = state.installed[id]
		if not valid_id(id) or not item is Dictionary or not item.get("info") is Dictionary or not item.get("version") is String:
			label(list,"Некорректная запись: "+str(id),14,GOLD,true)
			continue
		var m = registry.get(id,item.info)
		var line = rowbox(panel(list))
		var name_col = column(line,3)
		label(name_col,m.get("name",id),18,LIGHT,true)
		label(name_col,"v"+item.version+"   •   "+faults.get(id,"Включён" if item.get("enabled",false) else "Выключен"),14,MUTED,true)
		if registry.has(id) and newer(latest(m),item.version): action(line,"Есть обновление",open_mod.bind(id))
		else: action(line,"Подробнее",open_mod.bind(id))
		var toggle = attach(line,CheckButton.new())
		toggle.set_pressed_no_signal(item.get("enabled",false))
		toggle.text = "Вкл." if toggle.button_pressed else "Выкл."
		toggle.disabled = busy
		toggle.pressed.connect(change.bind(id,false))
	if external("tld_frame") and not state.installed.has("tld_frame"):
		label(panel(list),"FrameTime подключён отдельно через override.cfg. Для смены версии сначала отключите его штатным установщиком.",15,GOLD,true)
	if external("cs_shop_mod") and not state.installed.has("cs_shop_mod"):
		label(panel(list),"CS Shop установлен отдельно через override.cfg. Управление через его установщик.",15,MUTED,true)
	if external("ap33") and not state.installed.has("ap33"):
		label(panel(list),"Аркадий Паровозов (AP33) установлен отдельно через override.cfg. Управление через его установщик.",15,MUTED,true)
	if external("road_rescue") and not state.installed.has("road_rescue"):
		label(panel(list),"RoadRescue (Аркадий) установлен отдельно через override.cfg. Управление через его установщик.",15,MUTED,true)
	if not list.get_child_count(): label(list,"Здесь появятся моды, установленные через библиотеку.",16,MUTED,true)

func sources():
	var list = column(scroll(body),11)
	label(panel(list,"48351f"),"Добавляйте только доверенные источники. Моды исполняют код с правами игры и могут обращаться к вашим файлам.",16,GOLD,true)
	var line = rowbox(list)
	var input = field(line,"https://github.com/автор/каталог или HTTPS-ссылка на catalog.json")
	input.text_submitted.connect(add_source)
	action(line,"Добавить источник",func(): add_source(input.text)).disabled = refreshing or busy
	for url in state.sources:
		if not url is String: continue
		var one = rowbox(panel(list))
		var text_col = column(one,3)
		var data = read_json(cache_name(url)+".json")
		label(text_col,str(data.get("catalog_name","Каталог")) if data is Dictionary else "Каталог",17,LIGHT,true)
		label(text_col,url,14,MUTED,true)
		action(one,"Удалить",remove_source.bind(url)).disabled = refreshing or busy
	if MAIN not in state.sources: action(list,"Вернуть основной каталог",add_source.bind(MAIN))


func details():
	var id = selected
	var item = state.installed.get(id,{})
	var m = registry.get(id,item.get("info",{}))
	if m.is_empty():
		selected = ""
		render()
		return
	var top = rowbox(body)
	action(top,"‹  Назад",switch_tab.bind(tab))
	label(top,m.name,21,LIGHT,true)
	label(top,status(m),15,GOLD)
	var center = rowbox(body,12)
	center.size_flags_vertical = EXPAND
	center.size_flags_horizontal = EXPAND
	var shots = m.get("screenshots",[]).duplicate()
	if not shots.size() and https(m.get("icon_url","")): shots.append(m.icon_url)
	if shots.size():
		var gallery = column(panel(center,"10191d",8))
		gallery_index = posmod(gallery_index,shots.size())
		var pic = image_rect(gallery,90)
		pic.size_flags_vertical = EXPAND
		pic.mouse_filter = Control.MOUSE_FILTER_STOP
		pic.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
		pic.gui_input.connect(zoom.bind(pic))
		picture(pic,shots[gallery_index])
		var controls = rowbox(gallery)
		action(controls,"◀",shift.bind(-1)).disabled = shots.size()<2
		var count = label(controls,"%d / %d" % [gallery_index+1,shots.size()],14,MUTED)
		count.size_flags_horizontal = EXPAND
		count.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		action(controls,"▶",shift.bind(1)).disabled = shots.size()<2
	var info = column(scroll(panel(center)))
	label(info,m.author+"    /    "+m.get("game_branch","new-test"),15,GOLD,true)
	label(info,m.get("description",m.get("short_description","")),16,LIGHT,true)
	label(info,"   •   ".join(m.get("tags",[])),14,MUTED,true)
	label(info,"GitHub   /   "+m.repo,13,MUTED,true)
	if external(id):
		label(info,"В профиле уже подключена отдельная установка «"+str(m.get("name",id))+"». Отключите её штатным установщиком перед сменой версии.",15,GOLD,true)
	elif item.size():
		label(info,"Установлена версия "+item.version,15,GREEN,true)
	if m.get("source","")!=MAIN:
		label(info,"Сторонний код получит доступ к файлам. Устанавливайте только проверенные моды.",14,GOLD,true)
	var actions = rowbox(body)
	var versions = attach(actions,OptionButton.new(),true)
	versions.name = "Versions"
	versions.add_theme_font_size_override("font_size",15)
	versions.fit_to_longest_item = false
	versions.custom_minimum_size.x = 124
	var rows = releases.get(id,[])
	for release in rows:
		versions.add_item("v"+release.version+("   •   текущая" if item.get("version","")==release.version else ""))
	if not rows.size():
		versions.add_item("Получаем версии…" if refreshing else "Нет доступных релизов")
		versions.disabled = true
	var go = action(actions,"Установить",func(): install_mod(id,versions.selected))
	go.name = "Install"
	var update = func(i):
		go.disabled = not rows.size() or external(id) or busy or locked
		if item.size() and rows.size() and i>=0:
			go.text = "Обновить" if newer(rows[i].version,item.version) else ("Переустановить" if rows[i].version==item.version else "Откатить")
	versions.item_selected.connect(update)
	update.call(0)
	if item.size():
		action(actions,"Выключить" if item.enabled else "Включить",change.bind(id,false)).disabled = busy
		action(actions,"Удалить",confirm_remove.bind(id)).disabled = busy

func confirm_remove(id):
	var dialog = ConfirmationDialog.new()
	dialog.title = "Удалить мод?"
	dialog.dialog_text = "Будет удалён пакет "+id+". Настройки сохранятся."
	dialog.ok_button_text = "Удалить"
	dialog.cancel_button_text = "Отмена"
	page.add_child(dialog)
	dialog.confirmed.connect(change.bind(id,true))
	dialog.visibility_changed.connect(func():
		if not dialog.visible: dialog.queue_free())
	dialog.popup_centered()

func shift(step):
	gallery_index += step
	render()

func zoom(event,pic):
	if not event is InputEventMouseButton or event.button_index!=MOUSE_BUTTON_LEFT or not event.pressed or not pic.texture: return
	close_viewer()
	viewer = ColorRect.new()
	viewer.color = Color("090e11f5")
	viewer.z_index = 500
	var layout = menu.get("layout") if is_instance_valid(menu) else page.get_parent()
	layout.add_child(viewer)
	viewer.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	var full = TextureRect.new()
	full.texture = pic.texture
	full.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	full.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	full.mouse_filter = Control.MOUSE_FILTER_IGNORE
	viewer.add_child(full)
	full.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	viewer.gui_input.connect(func(e):
		if e is InputEventMouseButton and e.pressed: close_viewer())
	var back = action(viewer,"Закрыть  ×",close_viewer)
	back.position = Vector2(18,18)

func close_viewer():
	if is_instance_valid(viewer):
		viewer.queue_free()
		viewer = null

func _input(event):
	if is_instance_valid(viewer) and event is InputEventKey and event.pressed and event.keycode==KEY_ESCAPE:
		close_viewer()
		get_viewport().set_input_as_handled()
