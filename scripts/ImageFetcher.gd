class_name ImageFetcher
extends Node

## Pulls real character / show images from the internet (via Wikipedia's public
## REST Page Summary API) and caches them locally in user://character_cache/.
## Priority order for each world_id:
##   1. Custom local image in user://characters/<world_id>.(png|jpg|webp)
##   2. Bundled image in res://assets/characters/<world_id>.(png|jpg|webp)
##   3. Disk-cached internet image in user://character_cache/<world_id>.png
##   4. Live HTTPS fetch from Wikipedia REST summary -> thumbnail.source -> cache!

signal image_ready(world_id: String, texture: Texture2D)

const CACHE_DIR := "user://character_cache"
const CUSTOM_DIR := "user://characters"
const USER_AGENT := "PianeeKidsPianoApp/1.0 (https://github.com/chesscadecanon/pianee)"

# Ordered Wikipedia REST summary slugs per world (primary + fallback)
const WORLD_WIKI_SLUGS := {
	"paw_patrol": ["PAW_Patrol"],
	"bluey": ["Bluey_(character)", "Bluey_(TV_series)"],
	"neighborhood": ["Daniel_Tiger%27s_Neighborhood", "Mister_Rogers%27_Neighborhood"],
	"sing_along": ["Ms._Rachel"],
	"pony": ["Twilight_Sparkle", "My_Little_Pony:_Friendship_Is_Magic"],
	"kpop_hunters": ["KPop_Demon_Hunters"],
	"sonic": ["Sonic_the_Hedgehog_(character)", "Sonic_the_Hedgehog"],
	"mario": ["Mario", "Super_Mario"],
	"elephant_piggie": ["Elephant_and_Piggie", "Mo_Willems"],
}

var _textures: Dictionary = {}   # world_id -> Texture2D
var _in_flight: Dictionary = {}  # world_id -> true


func _ready() -> void:
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(CACHE_DIR))
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(CUSTOM_DIR))


func get_texture(world_id: String) -> Texture2D:
	return _textures.get(world_id, null)


func prefetch_all(world_ids: Array[String]) -> void:
	for wid in world_ids:
		ensure_image(wid)


func clear_cache_and_refetch(world_ids: Array[String]) -> void:
	_textures.clear()
	_in_flight.clear()
	var dir := DirAccess.open(CACHE_DIR)
	if dir != null:
		dir.list_dir_begin()
		var fn := dir.get_next()
		while fn != "":
			if not dir.current_is_dir():
				dir.remove(fn)
			fn = dir.get_next()
		dir.list_dir_end()
	prefetch_all(world_ids)


func ensure_image(world_id: String) -> Texture2D:
	if _textures.has(world_id):
		return _textures[world_id]

	# 1. Check user custom overrides & bundled assets
	for base_dir in [CUSTOM_DIR, "res://assets/characters"]:
		for ext in ["png", "jpg", "jpeg", "webp"]:
			var p := "%s/%s.%s" % [base_dir, world_id, ext]
			var tex := _load_local_texture(p)
			if tex != null:
				_textures[world_id] = tex
				image_ready.emit(world_id, tex)
				return tex

	# 2. Check disk cache from previous internet download
	var cache_path := "%s/%s.png" % [CACHE_DIR, world_id]
	var cached := _load_local_texture(cache_path)
	if cached != null:
		_textures[world_id] = cached
		image_ready.emit(world_id, cached)
		return cached

	# 3. Fetch live from internet
	if not _in_flight.has(world_id) and WORLD_WIKI_SLUGS.has(world_id):
		_in_flight[world_id] = true
		_fetch_wiki_summary(world_id, WORLD_WIKI_SLUGS[world_id], 0)

	return null


func _load_local_texture(path: String) -> Texture2D:
	if path.begins_with("res://") and ResourceLoader.exists(path):
		var res: Resource = load(path)
		if res is Texture2D:
			return res as Texture2D
	var abs_p := ProjectSettings.globalize_path(path)
	if not FileAccess.file_exists(abs_p):
		return null
	var img := Image.new()
	var err := img.load(abs_p)
	if err == OK and not img.is_empty():
		return ImageTexture.create_from_image(img)
	return null


func _fetch_wiki_summary(world_id: String, slugs: Array, slug_idx: int) -> void:
	if slug_idx >= slugs.size():
		_in_flight.erase(world_id)
		return

	var url := "https://en.wikipedia.org/api/rest_v1/page/summary/%s" % str(slugs[slug_idx])
	var http := HTTPRequest.new()
	http.timeout = 12.0
	add_child(http)
	http.request_completed.connect(func(result: int, code: int, _headers: PackedStringArray, body: PackedByteArray):
		http.queue_free()
		if result == HTTPRequest.RESULT_SUCCESS and code == 200:
			var parsed = JSON.parse_string(body.get_string_from_utf8())
			if typeof(parsed) == TYPE_DICTIONARY:
				var img_url := ""
				if parsed.has("thumbnail") and typeof(parsed["thumbnail"]) == TYPE_DICTIONARY:
					img_url = str(parsed["thumbnail"].get("source", ""))
				if img_url.is_empty() and parsed.has("originalimage") and typeof(parsed["originalimage"]) == TYPE_DICTIONARY:
					img_url = str(parsed["originalimage"].get("source", ""))
				if not img_url.is_empty():
					_download_image_bytes(world_id, img_url, slugs, slug_idx)
					return
		# Try fallback slug if this one had no image
		_fetch_wiki_summary(world_id, slugs, slug_idx + 1)
	)
	var headers := PackedStringArray([
		"User-Agent: " + USER_AGENT,
		"Accept: application/json",
	])
	var err := http.request(url, headers)
	if err != OK:
		http.queue_free()
		_in_flight.erase(world_id)


func _download_image_bytes(world_id: String, img_url: String, slugs: Array, slug_idx: int) -> void:
	var http := HTTPRequest.new()
	http.timeout = 15.0
	add_child(http)
	http.request_completed.connect(func(result: int, code: int, _headers: PackedStringArray, body: PackedByteArray):
		http.queue_free()
		if result == HTTPRequest.RESULT_SUCCESS and code == 200 and body.size() > 128:
			var img := _decode_image_bytes(body, img_url)
			if img != null and not img.is_empty():
				img = _make_square_portrait(img, 256)
				var cache_abs := ProjectSettings.globalize_path("%s/%s.png" % [CACHE_DIR, world_id])
				img.save_png(cache_abs)
				var tex := ImageTexture.create_from_image(img)
				_textures[world_id] = tex
				_in_flight.erase(world_id)
				image_ready.emit(world_id, tex)
				return
		_fetch_wiki_summary(world_id, slugs, slug_idx + 1)
	)
	var headers := PackedStringArray(["User-Agent: " + USER_AGENT])
	var err := http.request(img_url, headers)
	if err != OK:
		http.queue_free()
		_in_flight.erase(world_id)


func _decode_image_bytes(body: PackedByteArray, url: String) -> Image:
	var img := Image.new()
	var lower := url.to_lower()
	# Try extension hint first, then magic-byte fallbacks
	if lower.ends_with(".png") and img.load_png_from_buffer(body) == OK:
		return img
	if (lower.ends_with(".jpg") or lower.ends_with(".jpeg")) and img.load_jpg_from_buffer(body) == OK:
		return img
	if lower.ends_with(".webp") and img.load_webp_from_buffer(body) == OK:
		return img
	if img.load_png_from_buffer(body) == OK:
		return img
	if img.load_jpg_from_buffer(body) == OK:
		return img
	if img.load_webp_from_buffer(body) == OK:
		return img
	return null


func _make_square_portrait(src: Image, target_size: int) -> Image:
	var img: Image = src.duplicate() as Image
	if img.get_format() != Image.FORMAT_RGBA8:
		img.convert(Image.FORMAT_RGBA8)
	var w: int = img.get_width()
	var h: int = img.get_height()
	var side: int = mini(w, h)
	# Bias crop slightly upward so character faces stay centered
	var x0: int = (w - side) / 2
	var y0: int = int(float(h - side) * 0.25)
	var cropped: Image = img.get_region(Rect2i(x0, y0, side, side))
	cropped.resize(target_size, target_size, Image.INTERPOLATE_LANCZOS)
	return cropped
