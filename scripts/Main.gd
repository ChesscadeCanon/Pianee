extends Control

## Pianee — Main Controller (Godot 4.8)
## Kids ages 6+ edutainment piano app backed by ct360_audio_to_midi.py with
## live real-audio passthrough, micro-tap forgiving evaluation, voiceover
## narration so reading isn't required, and live internet character portraits.

const PC_KEY_TO_MIDI := {
	# Lower row: C3..B3
	KEY_Z: 48, KEY_X: 50, KEY_C: 52, KEY_V: 53, KEY_B: 55, KEY_N: 57, KEY_M: 59,
	# Home row + sharps: C4..E5
	KEY_A: 60, KEY_W: 61, KEY_S: 62, KEY_E: 63, KEY_D: 64, KEY_F: 65,
	KEY_T: 66, KEY_G: 67, KEY_Y: 68, KEY_H: 69, KEY_U: 70, KEY_J: 71,
	KEY_K: 72, KEY_O: 73, KEY_L: 74, KEY_P: 75, KEY_SEMICOLON: 76,
}

var progress := ProgressStore.new()
var evaluator := NoteEvaluator.new()
var bridge: BridgeClient
var synth: TestSynth
var narrator: VoiceNarrator
var image_fetcher: ImageFetcher

var worlds: Array[Dictionary] = []
var worlds_by_id: Dictionary = {}
var songs: Array[Dictionary] = []
var _avatar_registry: Dictionary = {}   # world_id -> Array[BuddyAvatar]

# Active screen state
var current_view: String = "home"  # "home", "play", "free_play", "stickers"
var current_world: Dictionary = {}
var current_song: Dictionary = {}
var current_step_idx: int = 0
var visual_beat_pos: float = 0.0
var song_finished: bool = false
var play_mode: String = "wait"  # "wait" or "rhythm"
var streak: int = 0
var clean_steps: int = 0
var last_active_notes: Array[int] = []
var cached_inputs: Array = []
var cached_outputs: Array = []
var _first_home_spoken: bool = false

# UI references
var bg_rect: ColorRect
var top_stars_lbl: Label
var voice_toggle_btn: Button
var status_pill: Button
var clip_badge: Label
var home_scroll: ScrollContainer
var home_grid: GridContainer
var stickers_scroll: ScrollContainer
var stickers_grid: GridContainer
var play_root: VBoxContainer
var song_title_lbl: Label
var hand_hint_lbl: Label
var mode_toggle_btn: Button
var span_toggle_btn: Button
var hand_guide_btn: Button
var hand_diagram: HandPlacementDiagram
var buddy_avatar: BuddyAvatar
var speech_lbl: Label
var progress_bar: ProgressBar
var stats_lbl: Label
var highway: NoteHighway
var keyboard: PianoKeyboard
var celebration_overlay: PanelContainer
var celeb_title_lbl: Label
var celeb_stars_lbl: Label
var celeb_detail_lbl: Label

# Setup modal references
var setup_overlay: ColorRect
var setup_status_lbl: Label
var in_dev_opt: OptionButton
var out_dev_opt: OptionButton
var mode_opt: OptionButton
var monitor_chk: CheckBox
var vol_slider: HSlider
var vol_val_lbl: Label
var gate_slider: HSlider
var gate_val_lbl: Label
var harm_slider: HSlider
var harm_val_lbl: Label
var grace_slider: HSlider
var grace_val_lbl: Label
var start_audio_btn: Button
var learn_status_lbl: Label
var level_bar: ProgressBar
var python_edit: LineEdit


func _ready() -> void:
	progress.load_data()
	play_mode = str(progress.settings.get("play_mode", "wait"))
	evaluator.wrong_note_grace_ms = int(progress.settings.get("micro_tap_grace_ms", 180))
	evaluator.harmonic_ghost_grace_ms = int(progress.settings.get("harmonic_grace_ms", 320))

	worlds = SongLibrary.get_worlds()
	var world_ids: Array[String] = []
	for w in worlds:
		var wid := str(w["id"])
		worlds_by_id[wid] = w
		world_ids.append(wid)
	songs = SongLibrary.get_songs()
	current_world = worlds[0]

	bridge = BridgeClient.new()
	add_child(bridge)
	bridge.bridge_connected_changed.connect(_on_bridge_connected_changed)
	bridge.audio_running_changed.connect(_on_audio_running_changed)
	bridge.devices_received.connect(_on_devices_received)
	bridge.notes_state_updated.connect(_on_notes_state_updated)
	bridge.learn_tone_finished.connect(_on_learn_tone_finished)

	synth = TestSynth.new()
	add_child(synth)
	synth.enabled = true

	narrator = VoiceNarrator.new()
	add_child(narrator)
	narrator.set_enabled(bool(progress.settings.get("voiceovers_enabled", true)))

	image_fetcher = ImageFetcher.new()
	add_child(image_fetcher)
	image_fetcher.image_ready.connect(_on_character_image_ready)

	_build_ui()
	_refresh_home_cards()
	_refresh_stickers()
	image_fetcher.prefetch_all(world_ids)
	_switch_view("home")


func _unhandled_input(event: InputEvent) -> void:
	if setup_overlay.visible:
		if event is InputEventKey and event.pressed and event.keycode == KEY_ESCAPE:
			setup_overlay.visible = false
		return

	if current_view != "play" and current_view != "free_play":
		return

	if event is InputEventKey and not event.echo:
		var ke: InputEventKey = event
		if PC_KEY_TO_MIDI.has(ke.keycode):
			var midi := int(PC_KEY_TO_MIDI[ke.keycode])
			if ke.pressed:
				bridge.set_manual_note(midi, true)
				if not bridge.audio_running:
					synth.note_on(midi)
			else:
				bridge.set_manual_note(midi, false)
				synth.note_off(midi)


func _process(delta: float) -> void:
	if current_view == "play" and not song_finished and not current_song.is_empty():
		var steps: Array = current_song["steps"]
		if current_step_idx < steps.size():
			var target_beat := highway.get_step_beat(current_step_idx)
			if play_mode == "wait":
				var diff := target_beat - visual_beat_pos
				if absf(diff) < 0.01:
					visual_beat_pos = target_beat
				else:
					visual_beat_pos += diff * minf(1.0, delta * 9.0)
			else:
				var bpm := float(current_song.get("bpm", 96))
				visual_beat_pos += (bpm / 60.0) * delta
				if visual_beat_pos > target_beat + 1.1:
					visual_beat_pos = target_beat + 1.1
			highway.set_progress(current_step_idx, visual_beat_pos)
			_evaluate_current_step(last_active_notes)


# ==============================================================================
# UI Construction
# ==============================================================================

func _make_panel_style(bg: Color, border: Color = Color(1, 1, 1, 0.14), radius: int = 14) -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	sb.bg_color = bg
	sb.border_color = border
	sb.set_border_width_all(2)
	sb.set_corner_radius_all(radius)
	sb.set_content_margin_all(12)
	return sb


func _make_button(text: String, bg: Color, min_h: int = 38, hover_voice: String = "") -> Button:
	var b := Button.new()
	b.text = text
	b.custom_minimum_size = Vector2(0, min_h)
	b.add_theme_font_size_override("font_size", 15)
	b.add_theme_color_override("font_color", Color.WHITE)
	b.add_theme_stylebox_override("normal", _make_panel_style(bg, bg.lightened(0.25), 10))
	b.add_theme_stylebox_override("hover", _make_panel_style(bg.lightened(0.12), Color.WHITE, 10))
	b.add_theme_stylebox_override("pressed", _make_panel_style(bg.darkened(0.12), Color.WHITE, 10))
	if not hover_voice.is_empty():
		narrator.attach_hover_voice(b, hover_voice)
	return b


func _register_avatar(world_id: String, av: BuddyAvatar) -> void:
	if not _avatar_registry.has(world_id):
		_avatar_registry[world_id] = []
	var arr: Array = _avatar_registry[world_id]
	arr.append(av)
	var tex := image_fetcher.get_texture(world_id)
	if tex != null:
		av.set_portrait_texture(tex)


func _on_character_image_ready(world_id: String, tex: Texture2D) -> void:
	if _avatar_registry.has(world_id):
		var kept: Array = []
		for av in _avatar_registry[world_id]:
			if is_instance_valid(av):
				av.set_portrait_texture(tex)
				kept.append(av)
		_avatar_registry[world_id] = kept
	if buddy_avatar != null and is_instance_valid(buddy_avatar) and buddy_avatar.world_id == world_id:
		buddy_avatar.set_portrait_texture(tex)


func _build_ui() -> void:
	bg_rect = ColorRect.new()
	bg_rect.set_anchors_preset(Control.PRESET_FULL_RECT)
	bg_rect.color = Color(0.09, 0.11, 0.21)
	add_child(bg_rect)

	var root_vbox := VBoxContainer.new()
	root_vbox.set_anchors_preset(Control.PRESET_FULL_RECT)
	root_vbox.add_theme_constant_override("separation", 8)
	add_child(root_vbox)

	# --- Top Nav Bar ---
	var nav_panel := PanelContainer.new()
	nav_panel.add_theme_stylebox_override("panel", _make_panel_style(Color(0.12, 0.15, 0.28), Color(1, 1, 1, 0.12), 0))
	root_vbox.add_child(nav_panel)

	var nav := HBoxContainer.new()
	nav.add_theme_constant_override("separation", 10)
	nav_panel.add_child(nav)

	var logo := Label.new()
	logo.text = "PIANEE"
	logo.add_theme_font_size_override("font_size", 26)
	logo.add_theme_color_override("font_color", Color(1.0, 0.88, 0.30))
	nav.add_child(logo)

	var sub_logo := Label.new()
	sub_logo.text = "Kids Piano Adventure"
	sub_logo.add_theme_font_size_override("font_size", 13)
	sub_logo.add_theme_color_override("font_color", Color(0.75, 0.84, 0.98))
	nav.add_child(sub_logo)

	var spacer := Control.new()
	spacer.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	nav.add_child(spacer)

	var btn_home := _make_button("Worlds", Color(0.22, 0.44, 0.86), 36, "Worlds. Pick a world and a song to play.")
	btn_home.pressed.connect(func(): _switch_view("home"))
	nav.add_child(btn_home)

	var btn_free := _make_button("Free Play", Color(0.20, 0.62, 0.48), 36, "Free Play Studio. Play any keys and explore chords!")
	btn_free.pressed.connect(func(): _start_free_play())
	nav.add_child(btn_free)

	var btn_stickers := _make_button("Sticker Book", Color(0.68, 0.34, 0.82), 36, "Sticker Book. See all the buddy stickers you unlocked!")
	btn_stickers.pressed.connect(func(): _switch_view("stickers"))
	nav.add_child(btn_stickers)

	voice_toggle_btn = _make_button("Voice: ON", Color(0.18, 0.54, 0.72), 36)
	voice_toggle_btn.pressed.connect(_toggle_voiceovers)
	nav.add_child(voice_toggle_btn)
	_update_voice_toggle_btn()

	top_stars_lbl = Label.new()
	top_stars_lbl.text = "★ 0"
	top_stars_lbl.add_theme_font_size_override("font_size", 18)
	top_stars_lbl.add_theme_color_override("font_color", Color(1.0, 0.86, 0.24))
	nav.add_child(top_stars_lbl)

	clip_badge = Label.new()
	clip_badge.text = "CLIPPING!"
	clip_badge.visible = false
	clip_badge.add_theme_font_size_override("font_size", 13)
	clip_badge.add_theme_color_override("font_color", Color(1.0, 0.35, 0.35))
	nav.add_child(clip_badge)

	status_pill = _make_button("CT-360 Setup (Demo Mode)", Color(0.26, 0.32, 0.48), 36, "Keyboard setup for grown-ups.")
	status_pill.pressed.connect(_open_setup_modal)
	nav.add_child(status_pill)

	# --- Content Stack ---
	var content_margin := MarginContainer.new()
	content_margin.size_flags_vertical = Control.SIZE_EXPAND_FILL
	content_margin.add_theme_constant_override("margin_left", 16)
	content_margin.add_theme_constant_override("margin_right", 16)
	content_margin.add_theme_constant_override("margin_bottom", 12)
	root_vbox.add_child(content_margin)

	# 1. Home Worlds Grid
	home_scroll = ScrollContainer.new()
	home_scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	home_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	content_margin.add_child(home_scroll)

	var home_wrap := VBoxContainer.new()
	home_wrap.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	home_wrap.add_theme_constant_override("separation", 12)
	home_scroll.add_child(home_wrap)

	var hero_row := HBoxContainer.new()
	hero_row.add_theme_constant_override("separation", 10)
	home_wrap.add_child(hero_row)

	var hero := Label.new()
	hero.text = "Pick a World & Song to Play!  (Hover over anything to hear it read aloud)"
	hero.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	hero.add_theme_font_size_override("font_size", 15)
	hero.add_theme_color_override("font_color", Color(0.84, 0.90, 1.0))
	hero_row.add_child(hero)

	var hear_home_btn := _make_button("Hear Welcome", Color(0.24, 0.52, 0.82), 32, "Hear the welcome instructions again.")
	hear_home_btn.pressed.connect(func():
		narrator.play_clip("vo_welcome_home", "Welcome to Pianee! Pick any world and tap a song to start playing.")
	)
	hero_row.add_child(hear_home_btn)

	home_grid = GridContainer.new()
	home_grid.columns = 3
	home_grid.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	home_grid.add_theme_constant_override("h_separation", 14)
	home_grid.add_theme_constant_override("v_separation", 14)
	home_wrap.add_child(home_grid)

	# 2. Sticker Book Grid
	stickers_scroll = ScrollContainer.new()
	stickers_scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	stickers_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	stickers_scroll.visible = false
	content_margin.add_child(stickers_scroll)

	var st_wrap := VBoxContainer.new()
	st_wrap.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	st_wrap.add_theme_constant_override("separation", 12)
	stickers_scroll.add_child(st_wrap)

	var st_head := Label.new()
	st_head.text = "Your Pianee Sticker Book — Finish a song in each world to unlock its Buddy Sticker!"
	st_head.add_theme_font_size_override("font_size", 17)
	st_head.add_theme_color_override("font_color", Color(1.0, 0.90, 0.45))
	st_wrap.add_child(st_head)

	stickers_grid = GridContainer.new()
	stickers_grid.columns = 3
	stickers_grid.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	stickers_grid.add_theme_constant_override("h_separation", 14)
	stickers_grid.add_theme_constant_override("v_separation", 14)
	st_wrap.add_child(stickers_grid)

	# 3. Play / Free-Play Stage
	play_root = VBoxContainer.new()
	play_root.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	play_root.size_flags_vertical = Control.SIZE_EXPAND_FILL
	play_root.add_theme_constant_override("separation", 10)
	play_root.visible = false
	content_margin.add_child(play_root)

	# Stage Top Bar
	var stage_bar := HBoxContainer.new()
	stage_bar.add_theme_constant_override("separation", 10)
	play_root.add_child(stage_bar)

	var back_btn := _make_button("<- Worlds", Color(0.24, 0.30, 0.46), 34, "Go back to Worlds.")
	back_btn.pressed.connect(func(): _switch_view("home"))
	stage_bar.add_child(back_btn)

	song_title_lbl = Label.new()
	song_title_lbl.text = "Song Title"
	song_title_lbl.add_theme_font_size_override("font_size", 21)
	song_title_lbl.add_theme_color_override("font_color", Color.WHITE)
	stage_bar.add_child(song_title_lbl)

	hand_hint_lbl = Label.new()
	hand_hint_lbl.text = ""
	hand_hint_lbl.add_theme_font_size_override("font_size", 13)
	hand_hint_lbl.add_theme_color_override("font_color", Color(0.80, 0.88, 1.0))
	stage_bar.add_child(hand_hint_lbl)

	var sp2 := Control.new()
	sp2.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	stage_bar.add_child(sp2)

	mode_toggle_btn = _make_button("Mode: Wait For Me", Color(0.18, 0.56, 0.78), 34, "Switch between Wait For Me and Play Along Beat mode.")
	mode_toggle_btn.pressed.connect(_toggle_play_mode)
	stage_bar.add_child(mode_toggle_btn)

	span_toggle_btn = _make_button("Keys: Kid View (C3-C5)", Color(0.32, 0.42, 0.74), 34, "Switch between big Kid View keys and full keyboard.")
	span_toggle_btn.pressed.connect(_toggle_keyboard_span)
	stage_bar.add_child(span_toggle_btn)

	hand_guide_btn = _make_button("Hand Guide: ON", Color(0.24, 0.56, 0.44), 34, "Show or hide the keyboard hand placement diagram.")
	hand_guide_btn.pressed.connect(_toggle_hand_guide)
	stage_bar.add_child(hand_guide_btn)

	var restart_btn := _make_button("Restart", Color(0.76, 0.42, 0.18), 34, "Start this song over from the beginning.")
	restart_btn.pressed.connect(func():
		_restart_current_song()
		narrator.play_clip("vo_lesson_start", "Let's play from the beginning!")
	)
	stage_bar.add_child(restart_btn)

	# Physical CT-360 Hand Placement Diagram (always visible by default, toggleable)
	hand_diagram = HandPlacementDiagram.new()
	hand_diagram.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	hand_diagram.diagram_clicked.connect(func():
		narrator.speak_text(hand_diagram.get_spoken_placement(), true)
	)
	narrator.attach_hover_voice(hand_diagram, "Physical keyboard hand placement diagram. Click to hear where to put your fingers.")
	play_root.add_child(hand_diagram)

	# Middle row: Buddy column + Note Highway
	var mid_row := HBoxContainer.new()
	mid_row.size_flags_vertical = Control.SIZE_EXPAND_FILL
	mid_row.add_theme_constant_override("separation", 12)
	play_root.add_child(mid_row)

	var buddy_panel := PanelContainer.new()
	buddy_panel.custom_minimum_size = Vector2(244, 0)
	buddy_panel.add_theme_stylebox_override("panel", _make_panel_style(Color(0.13, 0.16, 0.29), Color(1, 1, 1, 0.15), 16))
	mid_row.add_child(buddy_panel)

	var buddy_vbox := VBoxContainer.new()
	buddy_vbox.add_theme_constant_override("separation", 8)
	buddy_panel.add_child(buddy_vbox)

	buddy_avatar = BuddyAvatar.new()
	buddy_avatar.custom_minimum_size = Vector2(148, 148)
	buddy_avatar.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	buddy_avatar.avatar_clicked.connect(_speak_current_lesson_help)
	buddy_vbox.add_child(buddy_avatar)

	var bubble := PanelContainer.new()
	bubble.add_theme_stylebox_override("panel", _make_panel_style(Color(0.19, 0.24, 0.40), Color(1, 1, 1, 0.18), 12))
	buddy_vbox.add_child(bubble)

	speech_lbl = Label.new()
	speech_lbl.text = "Ready to play!"
	speech_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	speech_lbl.add_theme_font_size_override("font_size", 14)
	speech_lbl.add_theme_color_override("font_color", Color(0.98, 0.98, 1.0))
	bubble.add_child(speech_lbl)

	var hear_again_btn := _make_button("Hear Tip Again", Color(0.22, 0.56, 0.86), 34, "Hear your buddy explain this step again.")
	hear_again_btn.pressed.connect(_speak_current_lesson_help)
	buddy_vbox.add_child(hear_again_btn)

	progress_bar = ProgressBar.new()
	progress_bar.min_value = 0.0
	progress_bar.max_value = 100.0
	progress_bar.value = 0.0
	progress_bar.custom_minimum_size = Vector2(0, 18)
	buddy_vbox.add_child(progress_bar)

	stats_lbl = Label.new()
	stats_lbl.text = "Streak: 0\nMicro-taps forgiven: 0"
	stats_lbl.add_theme_font_size_override("font_size", 12)
	stats_lbl.add_theme_color_override("font_color", Color(0.74, 0.84, 0.96))
	buddy_vbox.add_child(stats_lbl)

	# Right side: Highway + Keyboard stacked vertically so keys align 1:1
	var lane_vbox := VBoxContainer.new()
	lane_vbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	lane_vbox.size_flags_vertical = Control.SIZE_EXPAND_FILL
	lane_vbox.add_theme_constant_override("separation", 4)
	mid_row.add_child(lane_vbox)

	highway = NoteHighway.new()
	highway.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	highway.size_flags_vertical = Control.SIZE_EXPAND_FILL
	lane_vbox.add_child(highway)

	keyboard = PianoKeyboard.new()
	keyboard.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	keyboard.custom_minimum_size = Vector2(600, 178)
	keyboard.manual_note_pressed.connect(_on_manual_key_down)
	keyboard.manual_note_released.connect(_on_manual_key_up)
	lane_vbox.add_child(keyboard)
	highway.keyboard = keyboard

	_apply_keyboard_span(str(progress.settings.get("keyboard_span", "kid")))

	# --- Celebration Overlay ---
	celebration_overlay = PanelContainer.new()
	celebration_overlay.visible = false
	celebration_overlay.set_anchors_preset(Control.PRESET_CENTER)
	celebration_overlay.custom_minimum_size = Vector2(460, 290)
	celebration_overlay.offset_left = -230
	celebration_overlay.offset_right = 230
	celebration_overlay.offset_top = -145
	celebration_overlay.offset_bottom = 145
	celebration_overlay.add_theme_stylebox_override("panel", _make_panel_style(Color(0.14, 0.18, 0.34, 0.98), Color(1.0, 0.86, 0.25), 20))
	add_child(celebration_overlay)

	var cv := VBoxContainer.new()
	cv.alignment = BoxContainer.ALIGNMENT_CENTER
	cv.add_theme_constant_override("separation", 12)
	celebration_overlay.add_child(cv)

	celeb_title_lbl = Label.new()
	celeb_title_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	celeb_title_lbl.add_theme_font_size_override("font_size", 26)
	celeb_title_lbl.add_theme_color_override("font_color", Color(1.0, 0.92, 0.35))
	cv.add_child(celeb_title_lbl)

	celeb_stars_lbl = Label.new()
	celeb_stars_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	celeb_stars_lbl.add_theme_font_size_override("font_size", 38)
	celeb_stars_lbl.add_theme_color_override("font_color", Color(1.0, 0.84, 0.16))
	cv.add_child(celeb_stars_lbl)

	celeb_detail_lbl = Label.new()
	celeb_detail_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	celeb_detail_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	celeb_detail_lbl.add_theme_font_size_override("font_size", 15)
	celeb_detail_lbl.add_theme_color_override("font_color", Color(0.90, 0.94, 1.0))
	cv.add_child(celeb_detail_lbl)

	var c_btns := HBoxContainer.new()
	c_btns.alignment = BoxContainer.ALIGNMENT_CENTER
	c_btns.add_theme_constant_override("separation", 12)
	cv.add_child(c_btns)

	var again_btn := _make_button("Play Again", Color(0.20, 0.62, 0.44), 40, "Play this song again!")
	again_btn.pressed.connect(func():
		celebration_overlay.visible = false
		_restart_current_song()
		narrator.play_clip("vo_lesson_start", "Let's play again!")
	)
	c_btns.add_child(again_btn)

	var worlds_btn := _make_button("Pick Another Song", Color(0.24, 0.48, 0.88), 40, "Go back and pick another song!")
	worlds_btn.pressed.connect(func():
		celebration_overlay.visible = false
		_switch_view("home")
	)
	c_btns.add_child(worlds_btn)

	_build_setup_modal()


func _build_setup_modal() -> void:
	setup_overlay = ColorRect.new()
	setup_overlay.set_anchors_preset(Control.PRESET_FULL_RECT)
	setup_overlay.color = Color(0.03, 0.04, 0.09, 0.78)
	setup_overlay.visible = false
	add_child(setup_overlay)

	var center := CenterContainer.new()
	center.set_anchors_preset(Control.PRESET_FULL_RECT)
	setup_overlay.add_child(center)

	var panel := PanelContainer.new()
	panel.custom_minimum_size = Vector2(660, 585)
	panel.add_theme_stylebox_override("panel", _make_panel_style(Color(0.12, 0.15, 0.27), Color(0.35, 0.62, 0.98), 18))
	center.add_child(panel)

	var vb := VBoxContainer.new()
	vb.add_theme_constant_override("separation", 10)
	panel.add_child(vb)

	var hdr := HBoxContainer.new()
	vb.add_child(hdr)

	var title := Label.new()
	title.text = "CT-360 Audio Passthrough & Setup"
	title.add_theme_font_size_override("font_size", 20)
	title.add_theme_color_override("font_color", Color(1.0, 0.90, 0.38))
	title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	hdr.add_child(title)

	var close_b := _make_button("Close", Color(0.42, 0.22, 0.28), 32)
	close_b.pressed.connect(func(): setup_overlay.visible = false)
	hdr.add_child(close_b)

	setup_status_lbl = Label.new()
	setup_status_lbl.text = "Bridge not connected yet. Click 'Launch Python Bridge' or run `python pianee_bridge.py`."
	setup_status_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	setup_status_lbl.add_theme_font_size_override("font_size", 13)
	setup_status_lbl.add_theme_color_override("font_color", Color(0.76, 0.90, 1.0))
	vb.add_child(setup_status_lbl)

	# Bridge launch row
	var launch_row := HBoxContainer.new()
	launch_row.add_theme_constant_override("separation", 8)
	vb.add_child(launch_row)

	var py_lbl := Label.new()
	py_lbl.text = "Python:"
	launch_row.add_child(py_lbl)

	python_edit = LineEdit.new()
	python_edit.text = str(progress.settings.get("python_cmd", "python"))
	python_edit.custom_minimum_size = Vector2(110, 32)
	launch_row.add_child(python_edit)

	var launch_btn := _make_button("Launch Python Bridge", Color(0.20, 0.56, 0.88), 34)
	launch_btn.pressed.connect(func():
		progress.settings["python_cmd"] = python_edit.text.strip_edges()
		progress.save_data()
		bridge.launch_local_bridge(python_edit.text)
	)
	launch_row.add_child(launch_btn)

	var ref_btn := _make_button("Refresh Devices", Color(0.28, 0.36, 0.52), 34)
	ref_btn.pressed.connect(func(): bridge.request_devices())
	launch_row.add_child(ref_btn)

	var img_btn := _make_button("Refresh Images", Color(0.42, 0.34, 0.66), 34)
	img_btn.pressed.connect(func():
		var wids: Array[String] = []
		for w in worlds:
			wids.append(str(w["id"]))
		image_fetcher.clear_cache_and_refetch(wids)
		learn_status_lbl.text = "Re-fetching character portraits from the internet..."
	)
	launch_row.add_child(img_btn)

	# Input & Output device selectors
	var grid := GridContainer.new()
	grid.columns = 2
	grid.add_theme_constant_override("h_separation", 12)
	grid.add_theme_constant_override("v_separation", 8)
	vb.add_child(grid)

	var l_in := Label.new()
	l_in.text = "Keyboard Audio Input (CT-360):"
	grid.add_child(l_in)

	in_dev_opt = OptionButton.new()
	in_dev_opt.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	grid.add_child(in_dev_opt)

	var l_out := Label.new()
	l_out.text = "Speakers / Headphones (Real Audio):"
	grid.add_child(l_out)

	out_dev_opt = OptionButton.new()
	out_dev_opt.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	grid.add_child(out_dev_opt)

	var l_mode := Label.new()
	l_mode.text = "Detection Mode:"
	grid.add_child(l_mode)

	mode_opt = OptionButton.new()
	mode_opt.add_item("Poly (Chords & Single Notes)", 0)
	mode_opt.add_item("Mono (Single Note YIN)", 1)
	mode_opt.selected = 0 if str(progress.settings.get("mode", "poly")) == "poly" else 1
	mode_opt.item_selected.connect(func(_idx): _push_live_config())
	grid.add_child(mode_opt)

	# Passthrough volume & toggle
	monitor_chk = CheckBox.new()
	monitor_chk.text = "Play real keyboard audio through speakers (recommended)"
	monitor_chk.button_pressed = bool(progress.settings.get("monitor_enabled", true))
	monitor_chk.toggled.connect(func(_v): _push_live_config())
	vb.add_child(monitor_chk)

	vol_slider = _add_slider_row(vb, "Real Audio Volume:", 0.0, 1.3, 0.05, float(progress.settings.get("monitor_volume", 0.85)))
	vol_val_lbl = vol_slider.get_meta("val_label")
	vol_slider.value_changed.connect(func(v):
		vol_val_lbl.text = "%d%%" % int(round(v * 100.0))
		_push_live_config()
	)
	vol_val_lbl.text = "%d%%" % int(round(vol_slider.value * 100.0))

	gate_slider = _add_slider_row(vb, "Noise Gate (dB):", -60.0, -15.0, 1.0, float(progress.settings.get("gate_db", -38.0)))
	gate_val_lbl = gate_slider.get_meta("val_label")
	gate_slider.value_changed.connect(func(v):
		gate_val_lbl.text = "%d dB" % int(round(v))
		_push_live_config()
	)
	gate_val_lbl.text = "%d dB" % int(round(gate_slider.value))

	harm_slider = _add_slider_row(vb, "Harmonic Reject:", 0.6, 1.6, 0.05, float(progress.settings.get("harmonic_reject", 1.0)))
	harm_val_lbl = harm_slider.get_meta("val_label")
	harm_slider.value_changed.connect(func(v):
		harm_val_lbl.text = "%.2fx" % v
		_push_live_config()
	)
	harm_val_lbl.text = "%.2fx" % harm_slider.value

	grace_slider = _add_slider_row(vb, "Micro-Tap Grace (ms):", 80.0, 350.0, 10.0, float(progress.settings.get("micro_tap_grace_ms", 180)))
	grace_val_lbl = grace_slider.get_meta("val_label")
	grace_slider.value_changed.connect(func(v):
		var ms := int(round(v))
		grace_val_lbl.text = "%d ms" % ms
		evaluator.wrong_note_grace_ms = ms
		progress.settings["micro_tap_grace_ms"] = ms
		progress.save_data()
	)
	grace_val_lbl.text = "%d ms" % int(round(grace_slider.value))

	# Live level meter
	var meter_row := HBoxContainer.new()
	vb.add_child(meter_row)
	var m_lbl := Label.new()
	m_lbl.text = "Input Level:"
	meter_row.add_child(m_lbl)
	level_bar = ProgressBar.new()
	level_bar.min_value = -70.0
	level_bar.max_value = 0.0
	level_bar.value = -70.0
	level_bar.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	meter_row.add_child(level_bar)

	# Action buttons: Start/Stop + Learn Tone
	var act_row := HBoxContainer.new()
	act_row.add_theme_constant_override("separation", 10)
	vb.add_child(act_row)

	start_audio_btn = _make_button("Start Live CT-360 Audio", Color(0.18, 0.66, 0.36), 40)
	start_audio_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	start_audio_btn.pressed.connect(_toggle_live_audio)
	act_row.add_child(start_audio_btn)

	var learn_btn := _make_button("Learn Tone (Hold C4)", Color(0.76, 0.46, 0.16), 40)
	learn_btn.pressed.connect(func(): bridge.trigger_learn_tone())
	act_row.add_child(learn_btn)

	var clr_btn := _make_button("Clear Tone", Color(0.32, 0.36, 0.48), 40)
	clr_btn.pressed.connect(func(): bridge.clear_learned_tone())
	act_row.add_child(clr_btn)

	learn_status_lbl = Label.new()
	learn_status_lbl.text = "Tip: Hold a single note (like C4) on your CT-360 and click Learn Tone for ultra-clean chord tracking."
	learn_status_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	learn_status_lbl.add_theme_font_size_override("font_size", 12)
	learn_status_lbl.add_theme_color_override("font_color", Color(0.80, 0.86, 0.96))
	vb.add_child(learn_status_lbl)


func _add_slider_row(parent: VBoxContainer, label_txt: String, lo: float, hi: float, step: float, init_val: float) -> HSlider:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 10)
	parent.add_child(row)

	var lbl := Label.new()
	lbl.text = label_txt
	lbl.custom_minimum_size = Vector2(180, 0)
	row.add_child(lbl)

	var sl := HSlider.new()
	sl.min_value = lo
	sl.max_value = hi
	sl.step = step
	sl.value = init_val
	sl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.add_child(sl)

	var v_lbl := Label.new()
	v_lbl.custom_minimum_size = Vector2(68, 0)
	v_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	row.add_child(v_lbl)
	sl.set_meta("val_label", v_lbl)
	return sl


# ==============================================================================
# Voiceovers & Navigation
# ==============================================================================

func _toggle_voiceovers() -> void:
	var nxt := not narrator.enabled
	narrator.set_enabled(nxt)
	progress.settings["voiceovers_enabled"] = nxt
	progress.save_data()
	_update_voice_toggle_btn()
	if nxt:
		narrator.speak_text("Voiceovers are on!", true)


func _update_voice_toggle_btn() -> void:
	if narrator.enabled:
		voice_toggle_btn.text = "Voice: ON"
		voice_toggle_btn.add_theme_stylebox_override("normal", _make_panel_style(Color(0.18, 0.54, 0.72), Color(0.50, 0.86, 1.0), 10))
	else:
		voice_toggle_btn.text = "Voice: OFF"
		voice_toggle_btn.add_theme_stylebox_override("normal", _make_panel_style(Color(0.32, 0.34, 0.44), Color(0.55, 0.58, 0.68), 10))


func _speak_current_lesson_help() -> void:
	if current_view == "free_play":
		narrator.play_clip("vo_free_play_intro", "Welcome to Free Play Studio! Press any keys to explore music and chords!")
		return
	if current_song.is_empty():
		return
	var steps: Array = current_song["steps"]
	if current_step_idx < steps.size():
		var st: Dictionary = steps[current_step_idx]
		var notes: Array = st["notes"]
		var names: Array[String] = []
		for n in notes:
			names.append(SongLibrary.midi_to_letter(int(n)).replace("#", " sharp"))
		if names.size() == 1:
			narrator.speak_text("Press the glowing %s key!" % names[0], true)
		else:
			narrator.speak_text("Press %s together!" % " and ".join(names), true)
	else:
		narrator.repeat_last()


func _switch_view(view_name: String) -> void:
	current_view = view_name
	home_scroll.visible = (view_name == "home")
	stickers_scroll.visible = (view_name == "stickers")
	play_root.visible = (view_name == "play" or view_name == "free_play")
	celebration_overlay.visible = false
	top_stars_lbl.text = "★ %d" % progress.get_total_stars()
	if view_name == "home":
		bg_rect.color = Color(0.09, 0.11, 0.21)
		_refresh_home_cards()
		if not _first_home_spoken:
			_first_home_spoken = true
			narrator.play_clip("vo_welcome_home", "Welcome to Pianee! Pick any world and tap a song to start playing.")
	elif view_name == "stickers":
		bg_rect.color = Color(0.11, 0.10, 0.22)
		_refresh_stickers()
		narrator.play_clip("vo_stickers_intro", "Here is your Sticker Book! Finish a song in any world to unlock its special buddy sticker.")


func _refresh_home_cards() -> void:
	for c in home_grid.get_children():
		c.queue_free()

	for w in worlds:
		var wid := str(w["id"])
		var accent: Color = w["accent"]
		var card := PanelContainer.new()
		card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		card.add_theme_stylebox_override("panel", _make_panel_style(Color(0.13, 0.16, 0.29), accent, 16))
		home_grid.add_child(card)

		var vb := VBoxContainer.new()
		vb.add_theme_constant_override("separation", 8)
		card.add_child(vb)

		var top_row := HBoxContainer.new()
		top_row.add_theme_constant_override("separation", 10)
		vb.add_child(top_row)

		var av := BuddyAvatar.new()
		av.custom_minimum_size = Vector2(84, 84)
		av.set_character(str(w["avatar"]), accent, wid, image_fetcher.get_texture(wid))
		av.avatar_clicked.connect(func():
			narrator.speak_text("%s! %s" % [str(w["name"]), str(w["cheer"])], true)
		)
		narrator.attach_hover_voice(av, str(w["name"]))
		_register_avatar(wid, av)
		top_row.add_child(av)

		var info := VBoxContainer.new()
		info.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		top_row.add_child(info)

		var w_lbl := Label.new()
		w_lbl.text = str(w["name"])
		w_lbl.add_theme_font_size_override("font_size", 18)
		w_lbl.add_theme_color_override("font_color", Color.WHITE)
		info.add_child(w_lbl)

		var b_lbl := Label.new()
		b_lbl.text = str(w["buddy"])
		b_lbl.add_theme_font_size_override("font_size", 12)
		b_lbl.add_theme_color_override("font_color", accent.lightened(0.35))
		info.add_child(b_lbl)

		# Songs in this world
		for s in songs:
			if str(s["world_id"]) != wid:
				continue
			var sid := str(s["id"])
			var st_count := int(progress.stars_by_song.get(sid, 0))
			var star_txt := "★".repeat(st_count) + "☆".repeat(3 - st_count)
			var hover_txt := "%s, Level %d." % [str(s["title"]), int(s["level"])]
			var btn := _make_button("Lv %d  %s   %s" % [int(s["level"]), str(s["title"]), star_txt], accent.darkened(0.28), 36, hover_txt)
			btn.alignment = HORIZONTAL_ALIGNMENT_LEFT
			btn.pressed.connect(func(): _start_song(s, w))
			vb.add_child(btn)


func _refresh_stickers() -> void:
	for c in stickers_grid.get_children():
		c.queue_free()

	for w in worlds:
		var wid := str(w["id"])
		var unlocked := progress.unlocked_stickers.has(wid)
		var accent: Color = w["accent"] if unlocked else Color(0.32, 0.34, 0.42)
		var card := PanelContainer.new()
		card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		card.add_theme_stylebox_override("panel", _make_panel_style(Color(0.13, 0.16, 0.28), accent, 16))
		stickers_grid.add_child(card)

		var vb := VBoxContainer.new()
		vb.alignment = BoxContainer.ALIGNMENT_CENTER
		vb.add_theme_constant_override("separation", 6)
		card.add_child(vb)

		var av := BuddyAvatar.new()
		av.custom_minimum_size = Vector2(104, 104)
		av.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
		av.set_character(str(w["avatar"]), accent, wid, image_fetcher.get_texture(wid))
		av.modulate = Color.WHITE if unlocked else Color(0.35, 0.38, 0.48, 0.65)
		av.avatar_clicked.connect(func():
			if unlocked:
				narrator.speak_text("%s! Unlocked from %s!" % [str(w["sticker_title"]), str(w["name"])], true)
			else:
				narrator.speak_text("Locked sticker. Finish a song in %s to unlock it!" % str(w["name"]), true)
		)
		_register_avatar(wid, av)
		vb.add_child(av)

		var t_lbl := Label.new()
		t_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		t_lbl.text = str(w["sticker_title"]) if unlocked else "Locked Sticker"
		t_lbl.add_theme_font_size_override("font_size", 16)
		t_lbl.add_theme_color_override("font_color", Color(1.0, 0.92, 0.42) if unlocked else Color(0.60, 0.64, 0.74))
		vb.add_child(t_lbl)

		var s_lbl := Label.new()
		s_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		s_lbl.text = str(w["name"]) + (" — Unlocked!" if unlocked else " — Finish a song to unlock")
		s_lbl.add_theme_font_size_override("font_size", 12)
		s_lbl.add_theme_color_override("font_color", Color(0.76, 0.84, 0.95))
		vb.add_child(s_lbl)


# ==============================================================================
# Gameplay Loop
# ==============================================================================

func _start_song(song: Dictionary, world: Dictionary) -> void:
	current_song = song
	current_world = world
	var wid := str(world["id"])
	_switch_view("play")
	bg_rect.color = Color(world["bg_top"]).darkened(0.25)

	song_title_lbl.text = "%s — %s" % [str(world["name"]), str(song["title"])]
	hand_hint_lbl.text = str(song.get("hand_hint", ""))
	mode_toggle_btn.visible = true
	_update_mode_btn_label()

	buddy_avatar.set_character(str(world["avatar"]), world["accent"], wid, image_fetcher.get_texture(wid))
	speech_lbl.text = str(song.get("description", "Let's play!"))

	var steps: Array[Dictionary] = []
	for st in song["steps"]:
		steps.append(st)
	highway.load_song(steps, world["accent"])
	hand_diagram.configure_for_song(steps, world["accent"])

	var lo_note := 127
	var hi_note := 0
	for st in steps:
		for n in st["notes"]:
			lo_note = mini(lo_note, int(n))
			hi_note = maxi(hi_note, int(n))
	if lo_note < 48 or hi_note > 72:
		_apply_keyboard_span("full")
	else:
		_apply_keyboard_span(str(progress.settings.get("keyboard_span", "kid")))

	_restart_current_song()
	narrator.speak_song_intro(
		str(world["name"]),
		str(song["title"]),
		str(song.get("hand_hint", "")),
		str(song.get("description", ""))
	)


func _restart_current_song() -> void:
	if current_view == "free_play":
		highway.set_free_play(true, "Play any keys or chords on your keyboard!")
		return
	if current_song.is_empty():
		return
	current_step_idx = 0
	visual_beat_pos = 0.0
	song_finished = false
	streak = 0
	clean_steps = 0
	evaluator.reset_session()
	celebration_overlay.visible = false
	progress_bar.value = 0.0
	speech_lbl.text = "Match the glowing rainbow key(s)!"
	_update_stage_visuals(last_active_notes, [], [])


func _start_free_play() -> void:
	_switch_view("free_play")
	current_song = {}
	song_finished = false
	mode_toggle_btn.visible = false
	var wid := str(current_world.get("id", "bluey"))
	song_title_lbl.text = "Free Play Studio"
	hand_hint_lbl.text = "Play any notes or chords — watch live chord names & rainbow sparkles!"
	buddy_avatar.set_character(
		str(current_world.get("avatar", "heeler_pup")),
		current_world.get("accent", Color(0.28, 0.72, 0.98)),
		wid,
		image_fetcher.get_texture(wid)
	)
	speech_lbl.text = "Make your own song! Try playing C + E + G together for a C Major chord!"
	highway.set_free_play(true, "Play any keys or chords on your keyboard!")
	hand_diagram.configure_for_song([{"notes": [60, 62, 64, 65, 67]}], current_world.get("accent", Color(0.28, 0.72, 0.98)))
	progress_bar.value = 100.0
	stats_lbl.text = "Live Chord Explorer\nReal CT-360 audio passthrough ready"
	_update_stage_visuals(last_active_notes, [], [])
	narrator.play_clip("vo_free_play_intro", "Welcome to Free Play Studio! Press any keys to see rainbow fireworks and hear your music!")


func _toggle_play_mode() -> void:
	play_mode = "rhythm" if play_mode == "wait" else "wait"
	progress.settings["play_mode"] = play_mode
	progress.save_data()
	_update_mode_btn_label()
	if play_mode == "wait":
		narrator.play_clip("vo_mode_wait", "Wait For Me mode is on!")
	else:
		narrator.play_clip("vo_mode_rhythm", "Play Along Beat mode is on!")


func _update_mode_btn_label() -> void:
	mode_toggle_btn.text = "Mode: Wait For Me" if play_mode == "wait" else "Mode: Play-Along Beat"


func _toggle_keyboard_span() -> void:
	var cur := str(progress.settings.get("keyboard_span", "kid"))
	var nxt := "full" if cur == "kid" else "kid"
	progress.settings["keyboard_span"] = nxt
	progress.save_data()
	_apply_keyboard_span(nxt)
	narrator.play_clip("vo_keys_span", "Keyboard view updated!")


func _apply_keyboard_span(span: String) -> void:
	if span == "full":
		keyboard.set_range(36, 84)  # Full CT-360 C2..C6 (49 keys)
		span_toggle_btn.text = "Keys: Full CT-360 (C2-C6)"
	else:
		keyboard.set_range(48, 72)  # Big Kid View C3..C5 (25 keys)
		span_toggle_btn.text = "Keys: Kid View (C3-C5)"


func _toggle_hand_guide() -> void:
	hand_diagram.visible = not hand_diagram.visible
	hand_guide_btn.text = "Hand Guide: ON" if hand_diagram.visible else "Hand Guide: OFF"
	if hand_diagram.visible:
		narrator.speak_text(hand_diagram.get_spoken_placement(), true)


func _evaluate_current_step(active_notes: Array[int]) -> void:
	if current_song.is_empty() or song_finished:
		return
	var steps: Array = current_song["steps"]
	if current_step_idx >= steps.size():
		return

	var step: Dictionary = steps[current_step_idx]
	var targets: Array[int] = []
	for n in step["notes"]:
		targets.append(int(n))

	var now_ms := Time.get_ticks_msec()
	var res := evaluator.evaluate(active_notes, targets, now_ms)

	var micro: Array[int] = res["forgiving_micro"]
	var wrong: Array[int] = res["sustained_wrong"]
	var newly_wrong: Array[int] = res["newly_flagged_wrong"]

	if not newly_wrong.is_empty():
		streak = 0
		buddy_avatar.trigger_nudge()
		var hint := str(res["hint_text"])
		if not hint.is_empty():
			speech_lbl.text = hint
			narrator.speak_nudge(hint.find("higher") >= 0)

	if bool(res["step_completed"]):
		keyboard.spawn_hit_sparkles(targets)
		buddy_avatar.trigger_cheer()
		if not evaluator.current_step_had_mistake():
			clean_steps += 1
			streak += 1
		else:
			streak = 1

		var cheers := [
			"Awesome!", "Nice note!", "You got it!", "Super star!", "Great job!", "Keep going!"
		]
		if streak >= 4:
			speech_lbl.text = "%d in a row!! %s" % [streak, cheers[streak % cheers.size()]]
			if streak == 5 or streak == 10:
				narrator.play_clip("vo_cheer_streak", "Woohoo! Awesome playing!")
		else:
			speech_lbl.text = cheers[current_step_idx % cheers.size()]

		evaluator.on_step_advanced(targets, now_ms)
		current_step_idx += 1
		progress_bar.value = (float(current_step_idx) / float(steps.size())) * 100.0

		if current_step_idx >= steps.size():
			_finish_song(steps.size())
			return

	stats_lbl.text = "Step: %d / %d  |  Streak: %d\nMicro-taps forgiven: %d" % [
		mini(current_step_idx + 1, steps.size()),
		steps.size(),
		streak,
		evaluator.get_discounted_micro_taps(),
	]
	_update_stage_visuals(active_notes, micro, wrong)


func _finish_song(total_steps: int) -> void:
	song_finished = true
	var acc := float(clean_steps) / maxf(1.0, float(total_steps))
	var stars := 3 if acc >= 0.85 else (2 if acc >= 0.60 else 1)
	var unlocked := progress.record_song_result(
		str(current_song["id"]),
		str(current_world["id"]),
		stars,
		acc,
		total_steps
	)
	top_stars_lbl.text = "★ %d" % progress.get_total_stars()
	buddy_avatar.trigger_cheer()
	speech_lbl.text = str(current_world.get("cheer", "Hooray!! You finished the song!"))
	narrator.play_clip("vo_song_complete", "Hooray! You finished the song! What a superstar piano player!")

	celeb_title_lbl.text = "Song Complete!"
	celeb_stars_lbl.text = "★ ".repeat(stars) + "☆ ".repeat(3 - stars)
	var detail := "%s\nClean notes: %d / %d (%d%%)   •   Micro-taps forgiven: %d" % [
		str(current_world.get("cheer", "Awesome job!")),
		clean_steps,
		total_steps,
		int(round(acc * 100.0)),
		evaluator.get_discounted_micro_taps(),
	]
	if unlocked:
		detail += "\nNEW STICKER UNLOCKED: %s!" % str(current_world.get("sticker_title", "Buddy Sticker"))
	celeb_detail_lbl.text = detail
	celebration_overlay.visible = true
	_update_stage_visuals(last_active_notes, [], [])


func _update_stage_visuals(active_notes: Array[int], micro: Array[int], wrong: Array[int]) -> void:
	var targets: Array[int] = []
	var fingers: Array[int] = []
	if current_view == "play" and not song_finished and not current_song.is_empty():
		var steps: Array = current_song["steps"]
		if current_step_idx < steps.size():
			var st: Dictionary = steps[current_step_idx]
			for n in st["notes"]:
				targets.append(int(n))
			for f in st.get("fingers", []):
				fingers.append(int(f))
	keyboard.set_visual_state(active_notes, targets, fingers, micro, wrong)
	if hand_diagram != null:
		hand_diagram.set_live_notes(targets, active_notes)


# ==============================================================================
# Bridge & Input Callbacks
# ==============================================================================

func _on_manual_key_down(midi: int) -> void:
	bridge.set_manual_note(midi, true)
	if not bridge.audio_running:
		synth.note_on(midi)


func _on_manual_key_up(midi: int) -> void:
	bridge.set_manual_note(midi, false)
	synth.note_off(midi)


func _on_notes_state_updated(active_notes: Array[int], rms_db: float, is_clipping: bool) -> void:
	last_active_notes = active_notes
	clip_badge.visible = is_clipping
	if setup_overlay.visible:
		level_bar.value = clampf(rms_db, -70.0, 0.0)

	if current_view == "free_play":
		if not active_notes.is_empty():
			var chord_name := SongLibrary.identify_chord(active_notes)
			highway.set_free_play(true, chord_name)
			keyboard.spawn_hit_sparkles(active_notes)
			buddy_avatar.trigger_cheer()
			if active_notes.size() >= 2:
				narrator.speak_chord(chord_name)
		else:
			highway.set_free_play(true, "Play any keys or chords on your keyboard!")
		_update_stage_visuals(active_notes, [], [])
	elif current_view == "play":
		_evaluate_current_step(active_notes)


func _on_bridge_connected_changed(connected: bool) -> void:
	if connected:
		setup_status_lbl.text = "Connected to pianee_bridge.py! Pick your CT-360 input & speakers, then click Start."
	else:
		setup_status_lbl.text = "Bridge disconnected. Demo Mode is active."
	_update_status_pill()


func _on_audio_running_changed(running: bool, status: String) -> void:
	synth.enabled = not running
	if running:
		synth.all_notes_off()
	setup_status_lbl.text = status
	start_audio_btn.text = "Stop Live CT-360 Audio" if running else "Start Live CT-360 Audio"
	_update_status_pill()


func _update_status_pill() -> void:
	if bridge.audio_running:
		status_pill.text = "CT-360 Live (Real Audio)"
		status_pill.add_theme_stylebox_override("normal", _make_panel_style(Color(0.16, 0.56, 0.32), Color(0.45, 0.96, 0.62), 10))
	elif bridge.bridge_connected:
		status_pill.text = "CT-360 Setup (Bridge Ready)"
		status_pill.add_theme_stylebox_override("normal", _make_panel_style(Color(0.22, 0.44, 0.76), Color(0.55, 0.78, 1.0), 10))
	else:
		status_pill.text = "CT-360 Setup (Demo Mode)"
		status_pill.add_theme_stylebox_override("normal", _make_panel_style(Color(0.26, 0.32, 0.48), Color(0.60, 0.68, 0.85), 10))


func _on_devices_received(inputs: Array, outputs: Array, default_in: int, default_out: int) -> void:
	cached_inputs = inputs
	cached_outputs = outputs
	in_dev_opt.clear()
	out_dev_opt.clear()

	var saved_in := int(progress.settings.get("in_dev", -1))
	var saved_out := int(progress.settings.get("out_dev", -1))
	var sel_in := 0
	var sel_out := 0

	for i in range(inputs.size()):
		var d: Dictionary = inputs[i]
		var idx := int(d.get("index", -1))
		in_dev_opt.add_item(str(d.get("label", "Input %d" % idx)), idx)
		if idx == saved_in or (saved_in < 0 and idx == default_in):
			sel_in = i

	out_dev_opt.add_item("None (Input Only — No Passthrough)", -1)
	for i in range(outputs.size()):
		var d: Dictionary = outputs[i]
		var idx := int(d.get("index", -1))
		out_dev_opt.add_item(str(d.get("label", "Output %d" % idx)), idx)
		if idx == saved_out or (saved_out < 0 and idx == default_out):
			sel_out = i + 1

	if in_dev_opt.item_count > 0:
		in_dev_opt.selected = sel_in
	if out_dev_opt.item_count > 0:
		out_dev_opt.selected = sel_out


func _on_learn_tone_finished(_ok: bool, message: String) -> void:
	learn_status_lbl.text = message


func _open_setup_modal() -> void:
	setup_overlay.visible = true
	bridge.request_devices()
	narrator.play_clip("vo_setup_intro", "Here is the keyboard setup for grown-ups.")


func _collect_bridge_config() -> Dictionary:
	var mode_str := "poly" if mode_opt.selected == 0 else "mono"
	var cfg := {
		"mode": mode_str,
		"gate_db": gate_slider.value,
		"harmonic_reject": harm_slider.value,
		"monitor_enabled": monitor_chk.button_pressed,
		"monitor_volume": vol_slider.value,
	}
	for k in cfg.keys():
		progress.settings[k] = cfg[k]
	progress.save_data()
	return cfg


func _push_live_config() -> void:
	bridge.update_config(_collect_bridge_config())


func _toggle_live_audio() -> void:
	if bridge.audio_running:
		bridge.stop_audio()
		return
	if in_dev_opt.item_count == 0:
		setup_status_lbl.text = "No audio inputs found yet. Click 'Launch Python Bridge' or 'Refresh Devices'."
		return
	var in_idx := in_dev_opt.get_item_id(in_dev_opt.selected)
	var out_idx := out_dev_opt.get_item_id(out_dev_opt.selected) if out_dev_opt.item_count > 0 else -1
	progress.settings["in_dev"] = in_idx
	progress.settings["out_dev"] = out_idx
	var cfg := _collect_bridge_config()
	bridge.start_audio(in_idx, out_idx, cfg)
