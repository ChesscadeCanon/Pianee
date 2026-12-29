class_name HandPlacementDiagram
extends Control

## Visual top-down diagram of the physical 49-key Casiotone CT-360 keyboard
## (C2..C6) showing Middle C (C4), the active playing zone for the current song,
## and color-coded Left/Right hand silhouettes with numbered fingers (1-5)
## resting directly on the physical keys.

signal diagram_clicked

const MIN_MIDI := 36  # C2 (CT-360 lowest key)
const MAX_MIDI := 84  # C6 (CT-360 highest key)

# Right-hand & left-hand resting anchors (midi note for thumb=1..pinky=5)
var rh_finger_notes: Dictionary = {1: 60, 2: 62, 3: 64, 4: 65, 5: 67}
var lh_finger_notes: Dictionary = {}
var use_left_hand: bool = false
var target_notes: Array[int] = []
var active_notes: Array[int] = []
var accent_color: Color = Color(0.24, 0.64, 0.98)
var placement_caption: String = "Find Middle C (3rd C from the left) — Right Thumb (1) on C4!"

var _pulse: float = 0.0


func _ready() -> void:
	custom_minimum_size = Vector2(640, 146)
	mouse_filter = Control.MOUSE_FILTER_STOP
	mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND


func configure_for_song(steps: Array, accent: Color) -> void:
	accent_color = accent
	var lo := 127
	var hi := 0
	var has_two_hand := false
	for st in steps:
		var notes: Array = st.get("notes", [])
		for n in notes:
			var m := int(n)
			lo = mini(lo, m)
			hi = maxi(hi, m)
		if notes.size() >= 2:
			var span := int(notes[notes.size() - 1]) - int(notes[0])
			if span >= 9 or int(notes[0]) < 60:
				has_two_hand = true

	if lo > hi:
		lo = 60
		hi = 67

	# Choose natural kid-friendly hand positions matching the song's range
	if has_two_hand or lo < 60:
		use_left_hand = true
		if lo <= 57 and lo >= 53:
			# A-minor / F-position left hand
			lh_finger_notes = {5: 53, 4: 55, 3: 57, 2: 59, 1: 60}
		else:
			# Standard C3-G3 left hand
			lh_finger_notes = {5: 48, 4: 50, 3: 52, 2: 53, 1: 55}
		if hi >= 74:
			rh_finger_notes = {1: 67, 2: 69, 3: 71, 4: 72, 5: 74}
		else:
			rh_finger_notes = {1: 60, 2: 62, 3: 64, 4: 65, 5: 67}
		placement_caption = "Two Hands! Left Pinky (5) on %s, Right Thumb (1) on %s" % [
			SongLibrary.midi_to_name(int(lh_finger_notes[5])),
			SongLibrary.midi_to_name(int(rh_finger_notes[1])),
		]
	else:
		use_left_hand = false
		lh_finger_notes.clear()
		if lo >= 65 and hi >= 72:
			# F-position or G-position right hand
			rh_finger_notes = {1: 65, 2: 67, 3: 69, 4: 71, 5: 72}
			placement_caption = "Right Hand: Thumb (1) on F4, Pinky (5) on C5!"
		else:
			# Classic 5-finger Middle-C position (C4-G4)
			rh_finger_notes = {1: 60, 2: 62, 3: 64, 4: 65, 5: 67}
			placement_caption = "Find Middle C (3rd C from the left) — Right Thumb (1) on C4, fingers 1-5 on C-D-E-F-G!"
	queue_redraw()


func set_live_notes(p_targets: Array[int], p_active: Array[int]) -> void:
	target_notes = p_targets
	active_notes = p_active
	queue_redraw()


func get_spoken_placement() -> String:
	if use_left_hand:
		return "Put both hands on your keyboard! Put your left hand on the lower keys and your right thumb, finger one, on Middle C in the center of your keyboard."
	return "Find Middle C right in the middle of your keyboard, the third C from the left. Rest your right thumb, finger one, on Middle C, and let fingers two, three, four, and five rest gently on D, E, F, and G."


func _gui_input(event: InputEvent) -> void:
	if event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT and event.pressed:
		diagram_clicked.emit()


func _process(delta: float) -> void:
	_pulse += delta
	queue_redraw()


func _draw() -> void:
	var font := ThemeDB.fallback_font
	var pad := 6.0
	var chassis := Rect2(pad, 2.0, size.x - pad * 2.0, size.y - 4.0)

	# 1. Casiotone CT-360 physical chassis
	draw_rect(chassis, Color(0.13, 0.14, 0.18), true)
	draw_rect(chassis, Color(0.32, 0.36, 0.48), false, 2.0)

	# Top control strip (speaker grille on left + tone/rhythm buttons + label)
	var top_bar_h := 30.0
	var top_bar := Rect2(chassis.position.x + 8.0, chassis.position.y + 5.0, chassis.size.x - 16.0, top_bar_h)
	draw_rect(top_bar, Color(0.09, 0.10, 0.14), true)

	# Left speaker grille slots
	for i in range(9):
		var sx := top_bar.position.x + 10.0 + i * 7.0
		draw_line(
			Vector2(sx, top_bar.position.y + 5.0),
			Vector2(sx, top_bar.end.y - 5.0),
			Color(0.24, 0.26, 0.34),
			2.0
		)

	# Decorative CT-360 tone buttons on the right
	var btn_colors := [Color(0.85, 0.32, 0.28), Color(0.92, 0.65, 0.20), Color(0.24, 0.72, 0.88), Color(0.32, 0.78, 0.44)]
	for i in range(8):
		var bx := top_bar.end.x - 120.0 + i * 13.0
		var bc: Color = btn_colors[i % btn_colors.size()]
		draw_rect(Rect2(bx, top_bar.position.y + 9.0, 9.0, 12.0), bc.darkened(0.15), true)

	# Caption in top control strip
	var cap_x := top_bar.position.x + 84.0
	draw_string(
		font,
		Vector2(cap_x, top_bar.position.y + 20.0),
		"CASIOTONE CT-360 (49 Keys)  •  " + placement_caption,
		HORIZONTAL_ALIGNMENT_LEFT,
		top_bar.size.x - 210.0,
		13,
		Color(0.94, 0.96, 1.0)
	)

	# 2. Full 49-key physical keybed (C2..C6 = 29 white keys)
	var kb_rect := Rect2(
		chassis.position.x + 12.0,
		top_bar.end.y + 6.0,
		chassis.size.x - 24.0,
		chassis.end.y - (top_bar.end.y + 12.0)
	)
	var whites: Array[int] = []
	for m in range(MIN_MIDI, MAX_MIDI + 1):
		if not SongLibrary.is_black_key(m):
			whites.append(m)

	var w_w := kb_rect.size.x / float(whites.size())
	var w_h := kb_rect.size.y
	var b_w := w_w * 0.62
	var b_h := w_h * 0.56

	var key_rects: Dictionary = {}
	var white_x: Dictionary = {}
	for i in range(whites.size()):
		var m := whites[i]
		var rx := kb_rect.position.x + i * w_w
		white_x[m] = rx
		key_rects[m] = Rect2(rx, kb_rect.position.y, w_w, w_h)

	for m in range(MIN_MIDI, MAX_MIDI + 1):
		if SongLibrary.is_black_key(m) and white_x.has(m - 1):
			var bx := float(white_x[m - 1]) + w_w - b_w * 0.5
			key_rects[m] = Rect2(bx, kb_rect.position.y, b_w, b_h)

	var pulse := 0.5 + 0.5 * sin(_pulse * 6.0)

	# Draw white keys
	for m in whites:
		var r: Rect2 = key_rects[m]
		var inner := Rect2(r.position.x + 0.8, r.position.y, r.size.x - 1.6, r.size.y)
		var col := Color(0.95, 0.96, 0.99)
		if active_notes.has(m):
			col = SongLibrary.midi_color(m).lightened(0.22)
		elif target_notes.has(m):
			col = SongLibrary.midi_color(m).lightened(0.42 + 0.18 * pulse)
		elif m == 60:
			col = Color(1.0, 0.92, 0.86)  # Subtle warm tint on Middle C
		draw_rect(inner, col, true)
		draw_rect(inner, Color(0.20, 0.22, 0.30), false, 1.0)

		# Mark every C octave (C2, C3, C4★, C5, C6) at top-bottom of key
		if posmod(m, 12) == 0:
			var cname := "C4★" if m == 60 else SongLibrary.midi_to_name(m)
			var ccol := Color(0.92, 0.20, 0.24) if m == 60 else Color(0.32, 0.36, 0.48)
			draw_string(font, Vector2(inner.position.x + 2.0, inner.end.y - 4.0), cname, HORIZONTAL_ALIGNMENT_LEFT, -1, 10, ccol)

	# Draw black keys
	for m in range(MIN_MIDI, MAX_MIDI + 1):
		if SongLibrary.is_black_key(m) and key_rects.has(m):
			var r: Rect2 = key_rects[m]
			var col := Color(0.12, 0.13, 0.18)
			if active_notes.has(m):
				col = SongLibrary.midi_color(m)
			elif target_notes.has(m):
				col = SongLibrary.midi_color(m).lightened(0.18 * pulse)
			draw_rect(r, col, true)

	# 3. Draw friendly Left & Right Hand silhouettes over the exact resting keys
	if use_left_hand and not lh_finger_notes.is_empty():
		_draw_hand_overlay(key_rects, lh_finger_notes, true, Color(0.28, 0.68, 0.98), "L", pulse)
	if not rh_finger_notes.is_empty():
		_draw_hand_overlay(key_rects, rh_finger_notes, false, Color(0.98, 0.64, 0.26), "R", pulse)


func _draw_hand_overlay(
	key_rects: Dictionary,
	finger_map: Dictionary,
	is_left: bool,
	hand_col: Color,
	hand_tag: String,
	pulse: float
) -> void:
	var font := ThemeDB.fallback_font
	var xs: Array[float] = []
	var tip_y := 0.0
	var palm_y := 0.0

	for f in finger_map.keys():
		var m := int(finger_map[f])
		if key_rects.has(m):
			var kr: Rect2 = key_rects[m]
			xs.append(kr.position.x + kr.size.x * 0.5)
			tip_y = kr.position.y + kr.size.y * 0.58
			palm_y = kr.end.y - 11.0

	if xs.is_empty():
		return
	xs.sort()
	var cx := (xs[0] + xs[xs.size() - 1]) * 0.5
	var palm_w := maxf(54.0, (xs[xs.size() - 1] - xs[0]) + 18.0)

	# Translucent palm arch resting at front edge of keys
	var palm_rect := Rect2(cx - palm_w * 0.5, palm_y - 12.0, palm_w, 22.0)
	draw_rect(palm_rect, Color(hand_col.r, hand_col.g, hand_col.b, 0.42), true)
	draw_rect(palm_rect, hand_col.lightened(0.25), false, 2.0)

	# Draw each finger stem + numbered fingertip circle on its exact key
	for f in [1, 2, 3, 4, 5]:
		if not finger_map.has(f):
			continue
		var m := int(finger_map[f])
		if not key_rects.has(m):
			continue
		var kr: Rect2 = key_rects[m]
		var fx := kr.position.x + kr.size.x * 0.5
		# Slight natural finger curve (thumb lower, middle finger slightly higher)
		var y_curve := 10.0 if f == 1 else (4.0 if f == 5 else (-4.0 if f == 3 else 0.0))
		var tip := Vector2(fx, tip_y + y_curve)
		var base := Vector2(fx, palm_y - 4.0)

		var is_target := target_notes.has(m)
		var is_active := active_notes.has(m)
		var note_col := SongLibrary.midi_color(m)

		draw_line(base, tip, Color(hand_col.r, hand_col.g, hand_col.b, 0.65), 6.0)
		var rad := 10.5 if (is_target or is_active) else 8.5
		var fill := note_col if (is_target or is_active) else hand_col.darkened(0.08)
		if is_target:
			draw_circle(tip, rad + 3.0 + 1.5 * pulse, Color(1.0, 1.0, 1.0, 0.55))
		draw_circle(tip, rad, fill)
		draw_arc(tip, rad, 0.0, TAU, 18, Color.WHITE, 1.8)

		var f_str := str(f)
		var fsz := font.get_string_size(f_str, HORIZONTAL_ALIGNMENT_CENTER, -1, 11)
		draw_string(font, tip + Vector2(-fsz.x * 0.5, 4.0), f_str, HORIZONTAL_ALIGNMENT_LEFT, -1, 11, Color.WHITE)

	# Hand label badge ("L" / "R") on palm
	var h_txt := "LEFT" if is_left else "RIGHT"
	var hsz := font.get_string_size(h_txt, HORIZONTAL_ALIGNMENT_CENTER, -1, 10)
	draw_string(font, Vector2(cx - hsz.x * 0.5, palm_y + 3.0), h_txt, HORIZONTAL_ALIGNMENT_LEFT, -1, 10, Color.WHITE)
