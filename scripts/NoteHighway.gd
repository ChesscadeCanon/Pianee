class_name NoteHighway
extends Control

## Falling rainbow note highway aligned directly above PianoKeyboard.
## Supports Wait-For-Me mode (notes glide smoothly to the hit line and wait
## patiently for the kid) and Play-Along Rhythm mode.

var keyboard: PianoKeyboard = null
var song_steps: Array[Dictionary] = []
var current_step_index: int = 0
var visual_beat_pos: float = 0.0
var pixels_per_beat: float = 84.0
var world_accent: Color = Color(0.24, 0.62, 0.98)
var is_free_play: bool = false
var free_play_banner: String = "Play any keys on your keyboard!"

var _step_start_beats: Array[float] = []
var _pulse: float = 0.0


func _ready() -> void:
	custom_minimum_size = Vector2(640, 250)
	mouse_filter = Control.MOUSE_FILTER_IGNORE


func load_song(steps: Array[Dictionary], accent: Color) -> void:
	song_steps = steps
	world_accent = accent
	is_free_play = false
	current_step_index = 0
	_step_start_beats.clear()
	var b := 0.0
	for s in song_steps:
		_step_start_beats.append(b)
		b += float(s.get("beats", 1.0))
	visual_beat_pos = 0.0
	queue_redraw()


func set_free_play(enabled: bool, banner: String = "") -> void:
	is_free_play = enabled
	if not banner.is_empty():
		free_play_banner = banner
	queue_redraw()


func set_progress(step_idx: int, beat_pos: float) -> void:
	current_step_index = step_idx
	visual_beat_pos = beat_pos
	queue_redraw()


func get_step_beat(step_idx: int) -> float:
	if step_idx >= 0 and step_idx < _step_start_beats.size():
		return _step_start_beats[step_idx]
	if _step_start_beats.is_empty():
		return 0.0
	return _step_start_beats[_step_start_beats.size() - 1] + 2.0


func _process(delta: float) -> void:
	_pulse += delta
	queue_redraw()


func _draw() -> void:
	var font := ThemeDB.fallback_font
	# Highway dark night-sky background
	draw_rect(Rect2(Vector2.ZERO, size), Color(0.08, 0.10, 0.18, 0.94), true)

	# Subtle lane dividers aligned with white keys
	if keyboard != null:
		for m in range(keyboard.min_midi, keyboard.max_midi + 1):
			if not SongLibrary.is_black_key(m):
				var kr := keyboard.get_key_rect(m)
				if kr.size.x > 0.0:
					var lane_alpha := 0.12 if posmod(m, 12) == 0 else 0.04
					draw_line(
						Vector2(kr.position.x, 0.0),
						Vector2(kr.position.x, size.y),
						Color(1.0, 1.0, 1.0, lane_alpha),
						1.0
					)

	var hit_y := size.y - 18.0
	# Glowing hit line right above the piano keys
	draw_line(Vector2(0.0, hit_y), Vector2(size.x, hit_y), world_accent.lightened(0.2), 4.0)
	draw_rect(Rect2(0.0, hit_y - 10.0, size.x, 20.0), Color(world_accent.r, world_accent.g, world_accent.b, 0.14), true)

	if is_free_play:
		var msg := free_play_banner
		var sz := font.get_string_size(msg, HORIZONTAL_ALIGNMENT_CENTER, -1, 28)
		draw_string(
			font,
			Vector2((size.x - sz.x) * 0.5, size.y * 0.52),
			msg,
			HORIZONTAL_ALIGNMENT_LEFT,
			-1,
			28,
			Color(0.95, 0.97, 1.0)
		)
		return

	if keyboard == null or song_steps.is_empty():
		return

	# Horizontal beat grid lines
	var first_beat := floorf(visual_beat_pos)
	for bi in range(0, 7):
		var b_val := first_beat + float(bi)
		var by := hit_y - (b_val - visual_beat_pos) * pixels_per_beat
		if by >= 0.0 and by <= hit_y:
			draw_line(Vector2(0.0, by), Vector2(size.x, by), Color(1.0, 1.0, 1.0, 0.07), 1.0)

	# Draw falling notes
	var glow := 0.5 + 0.5 * sin(_pulse * 7.0)
	for i in range(current_step_index, song_steps.size()):
		var st: Dictionary = song_steps[i]
		var start_b := _step_start_beats[i]
		var dur_b := float(st.get("beats", 1.0))
		var y_bot := hit_y - (start_b - visual_beat_pos) * pixels_per_beat
		var h := maxf(26.0, dur_b * pixels_per_beat - 8.0)
		var y_top := y_bot - h

		if y_bot < -10.0:
			break
		if y_top > size.y + 10.0:
			continue

		var notes: Array = st["notes"]
		var is_current := (i == current_step_index)
		var cue := str(st.get("cue", ""))

		for ni in range(notes.size()):
			var midi := int(notes[ni])
			var kr := keyboard.get_key_rect(midi)
			if kr.size.x <= 0.0:
				continue
			var col := SongLibrary.midi_color(midi)
			var pad := 3.0 if not SongLibrary.is_black_key(midi) else 1.5
			var nr := Rect2(kr.position.x + pad, y_top, maxf(12.0, kr.size.x - pad * 2.0), h)

			var fill := col.lightened(0.18 * glow) if is_current else col.darkened(0.08)
			draw_rect(nr, fill, true)
			draw_rect(nr, Color.WHITE if is_current else col.lightened(0.35), false, 3.0 if is_current else 1.5)

			var lbl := SongLibrary.midi_to_letter(midi)
			var lsz := font.get_string_size(lbl, HORIZONTAL_ALIGNMENT_CENTER, -1, 14)
			draw_string(
				font,
				Vector2(nr.position.x + (nr.size.x - lsz.x) * 0.5, nr.end.y - 8.0),
				lbl,
				HORIZONTAL_ALIGNMENT_LEFT,
				-1,
				14,
				Color(0.08, 0.08, 0.14)
			)

		# Lyric / cue pill next to the first note of the step
		if not cue.is_empty() and not notes.is_empty():
			var kr0 := keyboard.get_key_rect(int(notes[0]))
			if kr0.size.x > 0.0:
				var c_sz := font.get_string_size(cue, HORIZONTAL_ALIGNMENT_LEFT, -1, 15)
				var cx := clampf(kr0.position.x + kr0.size.x * 0.5 - c_sz.x * 0.5, 8.0, size.x - c_sz.x - 16.0)
				var cy := maxf(20.0, y_top - 6.0)
				var pill := Rect2(cx - 6.0, cy - 16.0, c_sz.x + 12.0, 21.0)
				draw_rect(pill, Color(0.12, 0.14, 0.24, 0.88), true)
				draw_string(font, Vector2(cx, cy), cue, HORIZONTAL_ALIGNMENT_LEFT, -1, 15, Color(1.0, 0.96, 0.72) if is_current else Color(0.86, 0.90, 0.98))
