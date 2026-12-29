class_name BuddyAvatar
extends Control

## Procedural animated 2D mascot character for each of Pianee's 9 themed worlds.
## Bounces gently while idling, blinks periodically, and jumps with sparkles on hits!

var avatar_type: String = "patrol_pup"
var accent_color: Color = Color(0.2, 0.6, 0.98)

var _time: float = 0.0
var _cheer_timer: float = 0.0
var _nudge_timer: float = 0.0
var _blink_timer: float = 2.5
var _is_blinking: bool = false


func _ready() -> void:
	custom_minimum_size = Vector2(124, 124)
	mouse_filter = Control.MOUSE_FILTER_IGNORE


func set_character(p_type: String, p_accent: Color) -> void:
	avatar_type = p_type
	accent_color = p_accent
	queue_redraw()


func trigger_cheer() -> void:
	_cheer_timer = 0.55


func trigger_nudge() -> void:
	_nudge_timer = 0.45


func _process(delta: float) -> void:
	_time += delta
	if _cheer_timer > 0.0:
		_cheer_timer = maxf(0.0, _cheer_timer - delta)
	if _nudge_timer > 0.0:
		_nudge_timer = maxf(0.0, _nudge_timer - delta)

	_blink_timer -= delta
	if _blink_timer <= 0.0:
		if _is_blinking:
			_is_blinking = false
			_blink_timer = randf_range(2.2, 4.4)
		else:
			_is_blinking = true
			_blink_timer = 0.13
	queue_redraw()


func _draw() -> void:
	var c := size * 0.5
	var r := minf(size.x, size.y) * 0.38
	var bounce := sin(_time * 3.4) * 3.0
	var jump := -sin((_cheer_timer / 0.55) * PI) * 16.0 if _cheer_timer > 0.0 else 0.0
	var wiggle := sin(_nudge_timer * 28.0) * 4.0 if _nudge_timer > 0.0 else 0.0
	var pos := c + Vector2(wiggle, bounce + jump + 4.0)

	# Soft glowing backdrop badge
	draw_circle(c + Vector2(0, 4), r * 1.18, Color(accent_color.r, accent_color.g, accent_color.b, 0.22))
	draw_arc(c + Vector2(0, 4), r * 1.18, 0.0, TAU, 36, Color(accent_color.r, accent_color.g, accent_color.b, 0.55), 3.0)

	# Cheer sparkle stars
	if _cheer_timer > 0.0:
		for i in range(5):
			var ang := _time * 4.0 + i * (TAU / 5.0)
			var sp := pos + Vector2(cos(ang), sin(ang)) * (r * 1.12)
			draw_circle(sp, 4.5, Color(1.0, 0.92, 0.35, _cheer_timer / 0.55))

	match avatar_type:
		"patrol_pup":
			_draw_pup(pos, r, Color(0.55, 0.34, 0.18), Color(0.86, 0.72, 0.52), Color(0.14, 0.36, 0.85), true)
		"heeler_pup":
			_draw_pup(pos, r, Color(0.32, 0.62, 0.92), Color(0.86, 0.74, 0.54), Color(0.16, 0.32, 0.62), false)
		"cozy_tiger":
			_draw_tiger(pos, r)
		"music_teacher":
			_draw_teacher(pos, r)
		"rainbow_pony":
			_draw_pony(pos, r)
		"idol_hunter":
			_draw_idol(pos, r)
		"speed_hedgehog":
			_draw_hedgehog(pos, r)
		"mushroom_hero":
			_draw_hero(pos, r)
		"elephant_piggie":
			_draw_elephant_piggie(pos, r)
		_:
			_draw_pup(pos, r, Color(0.4, 0.65, 0.95), Color(0.9, 0.8, 0.65), Color(0.2, 0.4, 0.8), false)


func _draw_eyes(pos: Vector2, r: float, eye_y: float, sep: float, happy: bool) -> void:
	for side in [-1.0, 1.0]:
		var ep := pos + Vector2(side * sep, eye_y)
		if _is_blinking or happy:
			draw_arc(ep, r * 0.12, PI * 1.1, PI * 1.9, 10, Color(0.12, 0.12, 0.16), 2.8)
		else:
			draw_circle(ep, r * 0.14, Color.WHITE)
			draw_circle(ep + Vector2(0, 1), r * 0.085, Color(0.10, 0.12, 0.18))
			draw_circle(ep + Vector2(-2.5, -2.5), r * 0.038, Color.WHITE)


func _draw_pup(pos: Vector2, r: float, fur: Color, muzzle: Color, badge: Color, with_cap: bool) -> void:
	# Pointy ears
	var ear_l := PackedVector2Array([pos + Vector2(-r * 0.75, -r * 0.25), pos + Vector2(-r * 0.92, -r * 1.05), pos + Vector2(-r * 0.22, -r * 0.72)])
	var ear_r := PackedVector2Array([pos + Vector2(r * 0.75, -r * 0.25), pos + Vector2(r * 0.92, -r * 1.05), pos + Vector2(r * 0.22, -r * 0.72)])
	draw_colored_polygon(ear_l, badge if not with_cap else fur.darkened(0.15))
	draw_colored_polygon(ear_r, badge if not with_cap else fur.darkened(0.15))
	# Head
	draw_circle(pos, r * 0.86, fur)
	# Muzzle
	draw_circle(pos + Vector2(0, r * 0.26), r * 0.42, muzzle)
	# Nose & smile
	draw_circle(pos + Vector2(0, r * 0.14), r * 0.13, Color(0.12, 0.10, 0.12))
	draw_arc(pos + Vector2(0, r * 0.28), r * 0.20, 0.2, PI - 0.2, 12, Color(0.15, 0.12, 0.14), 2.5)
	_draw_eyes(pos, r, -r * 0.12, r * 0.30, _cheer_timer > 0.0)
	if with_cap:
		# Rescue cap
		draw_rect(Rect2(pos + Vector2(-r * 0.78, -r * 0.92), Vector2(r * 1.56, r * 0.42)), badge, true)
		draw_circle(pos + Vector2(0, -r * 0.72), r * 0.14, Color(1.0, 0.85, 0.2))


func _draw_tiger(pos: Vector2, r: float) -> void:
	# Round ears
	draw_circle(pos + Vector2(-r * 0.65, -r * 0.62), r * 0.26, Color(0.95, 0.64, 0.22))
	draw_circle(pos + Vector2(r * 0.65, -r * 0.62), r * 0.26, Color(0.95, 0.64, 0.22))
	# Red cardigan collar peek
	draw_rect(Rect2(pos + Vector2(-r * 0.62, r * 0.62), Vector2(r * 1.24, r * 0.34)), Color(0.88, 0.18, 0.20), true)
	# Head
	draw_circle(pos, r * 0.84, Color(0.96, 0.66, 0.24))
	# Tiger stripes
	for y_off in [-0.56, -0.36]:
		draw_line(pos + Vector2(-r * 0.22, r * y_off), pos + Vector2(r * 0.22, r * y_off), Color(0.42, 0.22, 0.08), 4.0)
	# Cream snout
	draw_circle(pos + Vector2(0, r * 0.26), r * 0.36, Color(0.99, 0.92, 0.78))
	draw_circle(pos + Vector2(0, r * 0.14), r * 0.11, Color(0.82, 0.34, 0.32))
	draw_arc(pos + Vector2(0, r * 0.28), r * 0.18, 0.2, PI - 0.2, 12, Color(0.25, 0.16, 0.10), 2.5)
	_draw_eyes(pos, r, -r * 0.08, r * 0.28, _cheer_timer > 0.0)


func _draw_teacher(pos: Vector2, r: float) -> void:
	# Hair back
	draw_circle(pos + Vector2(0, -r * 0.05), r * 0.90, Color(0.45, 0.26, 0.14))
	# Face
	draw_circle(pos + Vector2(0, r * 0.05), r * 0.74, Color(0.98, 0.82, 0.70))
	# Pink headband
	draw_arc(pos + Vector2(0, -r * 0.04), r * 0.78, PI * 1.12, PI * 1.88, 18, Color(0.98, 0.34, 0.64), 7.0)
	# Overalls straps peek
	draw_rect(Rect2(pos + Vector2(-r * 0.52, r * 0.68), Vector2(r * 1.04, r * 0.30)), Color(0.22, 0.44, 0.82), true)
	# Rosy cheeks & big smile
	draw_circle(pos + Vector2(-r * 0.36, r * 0.22), r * 0.12, Color(0.98, 0.56, 0.64, 0.55))
	draw_circle(pos + Vector2(r * 0.36, r * 0.22), r * 0.12, Color(0.98, 0.56, 0.64, 0.55))
	draw_arc(pos + Vector2(0, r * 0.22), r * 0.24, 0.15, PI - 0.15, 14, Color(0.75, 0.20, 0.32), 3.0)
	_draw_eyes(pos, r, -r * 0.06, r * 0.26, _cheer_timer > 0.0)


func _draw_pony(pos: Vector2, r: float) -> void:
	# Rainbow mane streaks
	var mane_cols := [Color(0.98, 0.30, 0.35), Color(0.98, 0.82, 0.20), Color(0.24, 0.82, 0.96), Color(0.74, 0.36, 0.96)]
	for i in range(mane_cols.size()):
		draw_circle(pos + Vector2(-r * 0.52 + i * 7.0, -r * 0.62 + i * 3.0), r * 0.28, mane_cols[i])
	# Unicorn horn
	var horn := PackedVector2Array([pos + Vector2(-r * 0.12, -r * 0.74), pos + Vector2(r * 0.02, -r * 1.24), pos + Vector2(r * 0.16, -r * 0.74)])
	draw_colored_polygon(horn, Color(1.0, 0.88, 0.42))
	# Head
	draw_circle(pos, r * 0.80, Color(0.84, 0.66, 0.98))
	draw_circle(pos + Vector2(r * 0.14, r * 0.22), r * 0.34, Color(0.92, 0.80, 0.99))
	draw_arc(pos + Vector2(r * 0.08, r * 0.26), r * 0.18, 0.2, PI - 0.2, 12, Color(0.32, 0.14, 0.48), 2.5)
	_draw_eyes(pos, r, -r * 0.08, r * 0.28, _cheer_timer > 0.0)


func _draw_idol(pos: Vector2, r: float) -> void:
	# Neon hair silhouette
	draw_circle(pos + Vector2(0, -r * 0.06), r * 0.92, Color(0.56, 0.16, 0.88))
	# Face
	draw_circle(pos + Vector2(0, r * 0.06), r * 0.72, Color(0.99, 0.86, 0.78))
	# Neon star headphones / visor glow
	draw_circle(pos + Vector2(-r * 0.76, r * 0.04), r * 0.20, Color(0.98, 0.22, 0.66))
	draw_circle(pos + Vector2(r * 0.76, r * 0.04), r * 0.20, Color(0.18, 0.90, 0.96))
	# Confident smile
	draw_arc(pos + Vector2(0, r * 0.24), r * 0.22, 0.2, PI - 0.2, 12, Color(0.75, 0.15, 0.45), 2.8)
	_draw_eyes(pos, r, -r * 0.05, r * 0.26, _cheer_timer > 0.0)


func _draw_hedgehog(pos: Vector2, r: float) -> void:
	# Cobalt quills
	for ang_deg in [-150.0, -115.0, -65.0, -30.0]:
		var a := deg_to_rad(ang_deg)
		var base1 := pos + Vector2(cos(a - 0.25), sin(a - 0.25)) * (r * 0.65)
		var base2 := pos + Vector2(cos(a + 0.25), sin(a + 0.25)) * (r * 0.65)
		var tip := pos + Vector2(cos(a), sin(a)) * (r * 1.18)
		draw_colored_polygon(PackedVector2Array([base1, tip, base2]), Color(0.12, 0.42, 0.95))
	# Head
	draw_circle(pos, r * 0.80, Color(0.16, 0.48, 0.98))
	# Peach muzzle
	draw_circle(pos + Vector2(0, r * 0.24), r * 0.40, Color(0.98, 0.80, 0.62))
	draw_circle(pos + Vector2(0, r * 0.10), r * 0.10, Color(0.10, 0.10, 0.12))
	draw_arc(pos + Vector2(r * 0.06, r * 0.26), r * 0.20, 0.15, PI - 0.25, 12, Color(0.20, 0.14, 0.12), 2.6)
	_draw_eyes(pos, r, -r * 0.10, r * 0.24, _cheer_timer > 0.0)


func _draw_hero(pos: Vector2, r: float) -> void:
	# Face
	draw_circle(pos + Vector2(0, r * 0.10), r * 0.74, Color(0.98, 0.80, 0.66))
	# Iconic red cap
	draw_arc(pos + Vector2(0, -r * 0.06), r * 0.82, PI, TAU, 20, Color(0.92, 0.16, 0.16), r * 0.52)
	draw_rect(Rect2(pos + Vector2(-r * 0.84, -r * 0.34), Vector2(r * 1.68, r * 0.20)), Color(0.82, 0.12, 0.12), true)
	draw_circle(pos + Vector2(0, -r * 0.46), r * 0.22, Color.WHITE)
	# Mustache
	draw_arc(pos + Vector2(0, r * 0.32), r * 0.28, PI * 1.08, PI * 1.92, 14, Color(0.32, 0.18, 0.10), 6.0)
	draw_circle(pos + Vector2(0, r * 0.16), r * 0.15, Color(0.96, 0.72, 0.56))
	_draw_eyes(pos, r, -r * 0.02, r * 0.24, _cheer_timer > 0.0)


func _draw_elephant_piggie(pos: Vector2, r: float) -> void:
	# Left: Gray Elephant with round glasses
	var el := pos + Vector2(-r * 0.36, 0)
	draw_circle(el + Vector2(-r * 0.46, 0), r * 0.34, Color(0.62, 0.66, 0.72))
	draw_circle(el, r * 0.50, Color(0.68, 0.72, 0.78))
	draw_arc(el + Vector2(-r * 0.16, -r * 0.06), r * 0.13, 0, TAU, 16, Color(0.15, 0.15, 0.2), 2.2)
	draw_arc(el + Vector2(r * 0.16, -r * 0.06), r * 0.13, 0, TAU, 16, Color(0.15, 0.15, 0.2), 2.2)
	# Trunk
	draw_line(el + Vector2(0, r * 0.12), el + Vector2(-r * 0.10, r * 0.48), Color(0.60, 0.64, 0.70), 7.0)

	# Right: Pink Piggie
	var pg := pos + Vector2(r * 0.40, r * 0.10)
	draw_circle(pg + Vector2(-r * 0.28, -r * 0.36), r * 0.16, Color(0.98, 0.62, 0.76))
	draw_circle(pg + Vector2(r * 0.28, -r * 0.36), r * 0.16, Color(0.98, 0.62, 0.76))
	draw_circle(pg, r * 0.44, Color(0.99, 0.68, 0.80))
	draw_circle(pg + Vector2(0, r * 0.08), r * 0.16, Color(0.96, 0.48, 0.66))
	draw_circle(pg + Vector2(-r * 0.14, -r * 0.10), r * 0.06, Color(0.12, 0.12, 0.16))
	draw_circle(pg + Vector2(r * 0.14, -r * 0.10), r * 0.06, Color(0.12, 0.12, 0.16))
