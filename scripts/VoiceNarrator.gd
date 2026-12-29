class_name VoiceNarrator
extends Node

## Kid-friendly voiceover engine so reading is never required.
## Layer 1: Plays warm, pre-recorded studio WAV clips from res://assets/voiceovers/.
## Layer 2: Uses Godot 4's native DisplayServer.tts_speak() for dynamic lines
##          (hovering buttons, song titles, hand instructions, Free Play chords,
##          and custom user songs).

var enabled: bool = true

var _player: AudioStreamPlayer
var _clip_cache: Dictionary = {}   # clip_id -> AudioStream
var _tts_voice_id: String = ""
var _last_spoken_clip: String = ""
var _last_spoken_text: String = ""
var _hover_timer: float = 0.0
var _pending_hover_text: String = ""
var _last_chord_speak_ms: int = 0
var _last_nudge_speak_ms: int = 0


func _ready() -> void:
	_player = AudioStreamPlayer.new()
	_player.volume_db = -1.0
	add_child(_player)
	_pick_best_tts_voice()


func _pick_best_tts_voice() -> void:
	var voices := DisplayServer.tts_get_voices_for_language("en")
	if voices.is_empty():
		var all_voices := DisplayServer.tts_get_voices()
		if not all_voices.is_empty():
			_tts_voice_id = str(all_voices[0].get("id", ""))
		return
	# Prefer warm modern Windows voices when available
	var preferred := ["aria", "jenny", "zira", "samantha", "hazel", "susan"]
	for pref in preferred:
		for vid in voices:
			if str(vid).to_lower().find(pref) >= 0:
				_tts_voice_id = str(vid)
				return
	_tts_voice_id = str(voices[0])


func set_enabled(p_enabled: bool) -> void:
	enabled = p_enabled
	if not enabled:
		stop_all()


func stop_all() -> void:
	_pending_hover_text = ""
	_hover_timer = 0.0
	if _player != null and _player.playing:
		_player.stop()
	DisplayServer.tts_stop()


func play_clip(clip_id: String, fallback_text: String = "") -> void:
	_last_spoken_clip = clip_id
	_last_spoken_text = fallback_text
	if not enabled:
		return
	stop_all()

	var stream := _get_clip_stream(clip_id)
	if stream != null:
		_player.stream = stream
		_player.play()
	elif not fallback_text.is_empty():
		speak_text(fallback_text, true)


func speak_text(text: String, interrupt: bool = true) -> void:
	var clean := text.strip_edges()
	if clean.is_empty():
		return
	_last_spoken_clip = ""
	_last_spoken_text = clean
	if not enabled:
		return
	if interrupt:
		stop_all()
	if _tts_voice_id.is_empty():
		_pick_best_tts_voice()
	if not _tts_voice_id.is_empty():
		DisplayServer.tts_speak(clean, _tts_voice_id, 85, 1.04, 0.96, 0, interrupt)


func speak_song_intro(world_name: String, song_title: String, hand_hint: String, description: String) -> void:
	var spoken := "%s! %s. %s %s Look for the glowing rainbow key with the finger number!" % [
		world_name,
		song_title,
		description,
		hand_hint.replace("->", "to").replace("-", " to "),
	]
	speak_text(spoken, true)


func speak_nudge(higher: bool) -> void:
	if not enabled:
		return
	var now := Time.get_ticks_msec()
	if (now - _last_nudge_speak_ms) < 2200:
		return
	_last_nudge_speak_ms = now
	if higher:
		play_clip("vo_nudge_higher", "Almost! Try a key a little higher to the right.")
	else:
		play_clip("vo_nudge_lower", "Almost! Try a key a little lower to the left.")


func speak_chord(chord_name: String) -> void:
	if not enabled or chord_name.is_empty():
		return
	var now := Time.get_ticks_msec()
	if (now - _last_chord_speak_ms) < 1300:
		return
	_last_chord_speak_ms = now
	var nice := chord_name.replace("#", " sharp ").replace("!", "")
	speak_text(nice, true)


func repeat_last() -> void:
	if not _last_spoken_clip.is_empty():
		play_clip(_last_spoken_clip, _last_spoken_text)
	elif not _last_spoken_text.is_empty():
		speak_text(_last_spoken_text, true)


func attach_hover_voice(ctrl: Control, spoken_label: String) -> void:
	if ctrl == null or spoken_label.strip_edges().is_empty():
		return
	ctrl.mouse_entered.connect(func():
		if not enabled:
			return
		_pending_hover_text = spoken_label
		_hover_timer = 0.36
	)
	ctrl.mouse_exited.connect(func():
		if _pending_hover_text == spoken_label:
			_pending_hover_text = ""
			_hover_timer = 0.0
	)


func _process(delta: float) -> void:
	if _hover_timer > 0.0:
		_hover_timer -= delta
		if _hover_timer <= 0.0 and not _pending_hover_text.is_empty():
			var txt := _pending_hover_text
			_pending_hover_text = ""
			# Don't interrupt a running studio WAV intro just for a quick hover
			if _player != null and _player.playing:
				return
			if not _tts_voice_id.is_empty():
				DisplayServer.tts_speak(txt, _tts_voice_id, 82, 1.05, 1.0, 0, true)


func _get_clip_stream(clip_id: String) -> AudioStream:
	if _clip_cache.has(clip_id):
		return _clip_cache[clip_id]

	var res_path := "res://assets/voiceovers/%s.wav" % clip_id
	var stream: AudioStream = null

	# 1. Try Godot imported resource first (works seamlessly in exported .pck builds)
	if ResourceLoader.exists(res_path):
		var loaded := load(res_path)
		if loaded is AudioStream:
			stream = loaded

	# 2. Fallback: load raw WAV directly from disk (works immediately before editor reimport)
	if stream == null:
		var abs_path := ProjectSettings.globalize_path(res_path)
		if FileAccess.file_exists(abs_path):
			stream = AudioStreamWAV.load_from_file(abs_path)

	if stream != null:
		_clip_cache[clip_id] = stream
	return stream
