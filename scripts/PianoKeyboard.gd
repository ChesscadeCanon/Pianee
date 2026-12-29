class_name PianoKeyboard
extends Control

## Interactive rainbow-colored piano keyboard matching the CT-360 range.
## Supports:
##   - Kid View (C3..C5, 25 keys) for big easy-to-read targets
##   - Full CT-360 View (C2..C6, 49 keys)
##   - Target key glow + finger number badges
##   - Live played highlights (from ct360_audio_to_midi or mouse/PC keyboard)
##   - Forgiving micro-tap shimmer vs. gentle amber sustained-wrong cue
##   - Confetti/sparkle particle bursts when hitting target notes!

signal manual_note_pressed(midi: int)
signal manual_note_released(midi: int)

var min_midi: int = 48  # C3 (Kid View default)
var max_midi: int = 72  # C5

var active_notes: Dictionary = {}       # midi -> true
var target_notes: Dictionary = {}       # midi -> finger_number (0 if none)
var micro_tap_notes: Dictionary = {}    # midi -> true (discounted grace shimmer)
var wrong_notes: Dictionary = {}        # midi -> true (sustained wrong amber)

var _white_rects: Dictionary = {}       # midi -> Rect2
var _black_rects: Dictionary = {}       # midi -> Rect2
var _mouse_held_note: int = -1
var _pulse_time: float = 0.0
var _sparkles: Array[Dictionary] = []


func _ready() -> void:
	custom_minimum_size = Vector2(640, 178)
	mouse_filter = Control.MOUSE_FILTER_STOP
	_rebuild_geometry()


func set_range(p_min: int, p_max: int) -> void:
	min_midi = p_min
	max_midi = p_max
	_rebuild_geometry()
	queue_redraw()


func set_visual_state(
	p_active: Array[int],
	p_targets: Array[int],
	p_fingers: Array[int],
	p_micro: Array[int],
	p_wrong: Array[int]
) -> void:
	active_notes.clear()
	for n in p_active:
		active_notes[n] = true
	target_notes.clear()
	for i in range(p_targets.size()):
		var f := p_fingers[i] if i < p_fingers.size() else 0
		target_notes[p_targets[i]] = f
	micro_tap_notes.clear()
	for n in p_micro:
		micro_tap_notes[n] = true
	wrong_notes.clear()
	for n in p_wrong:
		wrong_notes[n] = true
	queue_redraw()


func spawn_hit_sparkles(notes: Array[int]) -> void:
	for n in notes:
		var r := get_key_rect(n)
		if r.size.x <= 0.0:
			continue
		var origin := Vector2(r.position.x + r.size.x * 0.5, r.position.y + 12.0)
		var col := SongLibrary.midi_color(n)
		for _i in range(10):
			var ang := randf_range(-PI * 0.92, -PI * 0.08)
			var spd := randf_range(75.0, 210.0)
			_sparkles.append({
				"pos": origin,
				"vel": Vector2(cos(ang), sin(ang)) * spd,
				"color": col.lightened(randf_range(0.15, 0.55)),
				"life": randf_range(0.35, 0.72),
				"max_life": 0.72,
				"radius": randf_range(3.0, 6.5),
			})


func get_key_rect(midi: int) -> Rect2:
	if _black_rects.has(midi):
		return _black_rects[midi]
	if _white_rects.has(midi):
		return _white_rects[midi]
	return Rect2()


func _notification(what: int) -> void:
	if what == NOTIFICATION_RESIZED:
		_rebuild_geometry()
		queue_redraw()


func _process(delta: float) -> void:
	_pulse_time += delta
	if not _sparkles.is_empty():
		var kept: Array[Dictionary] = []
		for s in _sparkles:
			s["life"] = float(s["life"]) - delta
			if float(s["life"]) > 0.0:
				s["pos"] = Vector2(s["pos"]) + Vector2(s["vel"]) * delta
				s["vel"] = Vector2(s["vel"]) + Vector2(0.0, 360.0) * delta
				kept.append(s)
		_sparkles = kept
	if not target_notes.is_empty() or not _sparkles.is_empty():
		queue_redraw()


func _rebuild_geometry() -> void:
	_white_rects.clear()
	_black_rects.clear()
	var whites: Array[int] = []
	for m in range(min_midi, max_midi + 1):
		if not SongLibrary.is_black_key(m):
			whites.append(m)
	if whites.is_empty() or size.x <= 4.0:
		return

	var w_width := size.x / float(whites.size())
	var w_height := size.y
	var b_width := w_width * 0.62
	var b_height := w_height * 0.60

	var white_x: Dictionary = {}
	for i in range(whites.size()):
		var m := whites[i]
		var x := i * w_width
		white_x[m] = x
		_white_rects[m] = Rect2(x, 0.0, w_width, w_height)

	for m in range(min_midi, max_midi + 1):
		if SongLibrary.is_black_key(m):
			var prev_white := m - 1
			if white_x.has(prev_white):
				var bx := float(white_x[prev_white]) + w_width - (b_width * 0.5)
				_black_rects[m] = Rect2(bx, 0.0, b_width, b_height)


func _gui_input(event: InputEvent) -> void:
	if event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT:
		var mb: InputEventMouseButton = event
		if mb.pressed:
			var hit := _hit_test(mb.position)
			if hit >= 0:
				_mouse_held_note = hit
				manual_note_pressed.emit(hit)
		else:
			if _mouse_held_note >= 0:
				var rel := _mouse_held_note
				_mouse_held_note = -1
				manual_note_released.emit(rel)
	elif event is InputEventMouseMotion and _mouse_held_note >= 0:
		var mm: InputEventMouseMotion = event
		var hit := _hit_test(mm.position)
		if hit != _mouse_held_note:
			manual_note_released.emit(_mouse_held_note)
			_mouse_held_note = hit
			if hit >= 0:
				manual_note_pressed.emit(hit)


func _hit_test(pt: Vector2) -> int:
	for m in _black_rects.keys():
		if Rect2(_black_rects[m]).has_point(pt):
			return int(m)
	for m in _white_rects.keys():
		if Rect2(_white_rects[m]).has_point(pt):
			return int(m)
	return -1


func _draw() -> void:
	var font := ThemeDB.fallback_font
	var pulse := 0.5 + 0.5 * sin(_pulse_time * 6.5)

	# White keys first
	for m in _white_rects.keys():
		var r: Rect2 = _white_rects[m]
		var inner := Rect2(r.position.x + 1.5, r.position.y + 1.0, r.size.x - 3.0, r.size.y - 3.0)
		var base_col := SongLibrary.midi_color(int(m))
		var is_target := target_notes.has(m)
		var is_active := active_notes.has(m)
		var is_wrong := wrong_notes.has(m)
		var is_micro := micro_tap_notes.has(m)

		var fill := Color(0.98, 0.98, 1.0)
		if is_active and is_target:
			fill = base_col.lightened(0.18)
		elif is_wrong:
			fill = Color(1.0, 0.72, 0.34)  # Gentle warm amber, never harsh red
		elif is_active and is_micro:
			fill = Color(0.86, 0.89, 0.95)  # Subtle shimmer while micro-tap grace is active
		elif is_active:
			fill = base_col.lightened(0.32)
		elif is_target:
			fill = base_col.lightened(0.45 + 0.20 * pulse)

		draw_rect(inner, fill, true)
		# Rainbow color cap strip at bottom of every white key
		var strip := Rect2(inner.position.x + 2.0, inner.end.y - 16.0, inner.size.x - 4.0, 14.0)
		draw_rect(strip, base_col, true)
		draw_rect(inner, Color(0.18, 0.22, 0.34), false, 1.8)

		# Pulsing target outline
		if is_target:
			draw_rect(inner.grow(-2.0), base_col.darkened(0.1), false, 3.5)

		# Note label (C4 highlighted with a little dot)
		var lbl := SongLibrary.midi_to_name(int(m)) if int(m) == 60 else SongLibrary.midi_to_letter(int(m))
		var font_size := 13 if inner.size.x >= 32.0 else 10
		var t_size := font.get_string_size(lbl, HORIZONTAL_ALIGNMENT_CENTER, -1, font_size)
		var tx := inner.position.x + (inner.size.x - t_size.x) * 0.5
		var ty := inner.end.y - 22.0
		draw_string(font, Vector2(tx, ty), lbl, HORIZONTAL_ALIGNMENT_LEFT, -1, font_size, Color(0.12, 0.14, 0.22))

		# Finger number badge on target keys
		if is_target:
			var finger := int(target_notes[m])
			var badge_c := Vector2(inner.position.x + inner.size.x * 0.5, inner.end.y - 48.0)
			draw_circle(badge_c, 13.0, base_col.darkened(0.12))
			draw_arc(badge_c, 13.0, 0, TAU, 20, Color.WHITE, 2.0)
			var f_txt := str(finger) if finger > 0 else "*"
			var fs := font.get_string_size(f_txt, HORIZONTAL_ALIGNMENT_CENTER, -1, 14)
			draw_string(font, badge_c + Vector2(-fs.x * 0.5, 5.0), f_txt, HORIZONTAL_ALIGNMENT_LEFT, -1, 14, Color.WHITE)

	# Black keys on top
	for m in _black_rects.keys():
		var r: Rect2 = _black_rects[m]
		var base_col := SongLibrary.midi_color(int(m))
		var is_target := target_notes.has(m)
		var is_active := active_notes.has(m)
		var is_wrong := wrong_notes.has(m)
		var is_micro := micro_tap_notes.has(m)

		var fill := Color(0.13, 0.15, 0.22)
		if is_active and is_target:
			fill = base_col
		elif is_wrong:
			fill = Color(0.95, 0.62, 0.22)
		elif is_active and is_micro:
			fill = Color(0.32, 0.36, 0.48)
		elif is_active:
			fill = base_col.lightened(0.10)
		elif is_target:
			fill = base_col.lerp(Color.WHITE, 0.18 + 0.20 * pulse)

		draw_rect(r, fill, true)
		draw_rect(r, Color(0.05, 0.06, 0.10), false, 1.6)
		if is_target:
			draw_rect(r.grow(-1.5), Color.WHITE, false, 2.5)
			var finger := int(target_notes[m])
			var badge_c := Vector2(r.position.x + r.size.x * 0.5, r.end.y - 16.0)
			draw_circle(badge_c, 10.0, base_col.darkened(0.15))
			var f_txt := str(finger) if finger > 0 else "*"
			var fs := font.get_string_size(f_txt, HORIZONTAL_ALIGNMENT_CENTER, -1, 12)
			draw_string(font, badge_c + Vector2(-fs.x * 0.5, 4.0), f_txt, HORIZONTAL_ALIGNMENT_LEFT, -1, 12, Color.WHITE)

	# Sparkles
	for s in _sparkles:
		var alpha := clampf(float(s["life"]) / float(s["max_life"]), 0.0, 1.0)
		var col: Color = s["color"]
		col.a = alpha
		draw_circle(Vector2(s["pos"]), float(s["radius"]) * (0.5 + 0.5 * alpha), col)
