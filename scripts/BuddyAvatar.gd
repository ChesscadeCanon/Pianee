class_name BuddyAvatar
extends Control

## Displays the world's real character image (pulled from the internet via
## ImageFetcher and cached locally) inside a lively bouncing framed portrait
## with cheer jumps, sparkles, and click-to-speak support.
## Shows a clean musical star badge while loading or if completely offline.

signal avatar_clicked

var world_id: String = ""
var avatar_type: String = "patrol_pup"
var accent_color: Color = Color(0.2, 0.6, 0.98)
var portrait_texture: Texture2D = null

var _time: float = 0.0
var _cheer_timer: float = 0.0
var _nudge_timer: float = 0.0


func _ready() -> void:
	custom_minimum_size = Vector2(124, 124)
	mouse_filter = Control.MOUSE_FILTER_STOP
	mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND


func set_character(p_type: String, p_accent: Color, p_world_id: String = "", p_texture: Texture2D = null) -> void:
	avatar_type = p_type
	accent_color = p_accent
	if not p_world_id.is_empty():
		world_id = p_world_id
	portrait_texture = p_texture
	queue_redraw()


func set_portrait_texture(tex: Texture2D) -> void:
	portrait_texture = tex
	queue_redraw()


func trigger_cheer() -> void:
	_cheer_timer = 0.55


func trigger_nudge() -> void:
	_nudge_timer = 0.45


func _gui_input(event: InputEvent) -> void:
	if event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT and event.pressed:
		trigger_cheer()
		avatar_clicked.emit()


func _process(delta: float) -> void:
	_time += delta
	if _cheer_timer > 0.0:
		_cheer_timer = maxf(0.0, _cheer_timer - delta)
	if _nudge_timer > 0.0:
		_nudge_timer = maxf(0.0, _nudge_timer - delta)
	queue_redraw()


func _draw() -> void:
	var c := size * 0.5
	var side := minf(size.x, size.y) * 0.80
	var bounce := sin(_time * 3.4) * 3.0
	var jump := -sin((_cheer_timer / 0.55) * PI) * 14.0 if _cheer_timer > 0.0 else 0.0
	var wiggle := sin(_nudge_timer * 28.0) * 4.0 if _nudge_timer > 0.0 else 0.0
	var center := c + Vector2(wiggle, bounce + jump)
	var rect := Rect2(center - Vector2(side, side) * 0.5, Vector2(side, side))

	# Glowing backdrop frame
	draw_rect(rect.grow(5.0), Color(accent_color.r, accent_color.g, accent_color.b, 0.30), true)
	draw_rect(rect.grow(2.0), Color(0.10, 0.12, 0.22), true)

	if portrait_texture != null:
		draw_texture_rect(portrait_texture, rect, false)
	else:
		# Clean pulsing loading / offline musical badge
		var pulse := 0.5 + 0.5 * sin(_time * 4.5)
		draw_rect(rect, accent_color.darkened(0.45), true)
		var r := side * 0.28
		draw_circle(center, r, accent_color.lightened(0.15 * pulse))
		var font := ThemeDB.fallback_font
		var txt := "♪"
		var sz := font.get_string_size(txt, HORIZONTAL_ALIGNMENT_CENTER, -1, int(side * 0.36))
		draw_string(font, center + Vector2(-sz.x * 0.5, sz.y * 0.28), txt, HORIZONTAL_ALIGNMENT_LEFT, -1, int(side * 0.36), Color.WHITE)

	# Crisp colorful border
	draw_rect(rect, accent_color.lightened(0.25), false, 3.5)

	# Cheer sparkle stars
	if _cheer_timer > 0.0:
		for i in range(6):
			var ang := _time * 4.5 + i * (TAU / 6.0)
			var sp := center + Vector2(cos(ang), sin(ang)) * (side * 0.56)
			draw_circle(sp, 4.8, Color(1.0, 0.92, 0.35, _cheer_timer / 0.55))
