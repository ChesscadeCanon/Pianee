class_name TestSynth
extends Node

## Lightweight procedural piano preview synthesizer used ONLY when the user
## clicks on-screen keys or presses computer keys in Demo Mode.
## Automatically silenced whenever live CT-360 audio passthrough is active so the
## user always hears the real keyboard audio rather than MIDI synthesis.

var enabled: bool = true

var _player: AudioStreamPlayer
var _gen: AudioStreamGenerator
var _pb: AudioStreamGeneratorPlayback
var _voices: Dictionary = {}   # midi -> {phase, freq, env, releasing}
var _sample_rate: float = 44100.0


func _ready() -> void:
	_player = AudioStreamPlayer.new()
	_gen = AudioStreamGenerator.new()
	_gen.mix_rate = _sample_rate
	_gen.buffer_length = 0.08
	_player.stream = _gen
	_player.volume_db = -10.0
	add_child(_player)
	_player.play()
	_pb = _player.get_stream_playback() as AudioStreamGeneratorPlayback


func note_on(midi: int) -> void:
	if not enabled:
		return
	var freq := 440.0 * pow(2.0, float(midi - 69) / 12.0)
	_voices[midi] = {
		"phase": 0.0,
		"freq": freq,
		"env": 0.85,
		"releasing": false,
	}


func note_off(midi: int) -> void:
	if _voices.has(midi):
		_voices[midi]["releasing"] = true


func all_notes_off() -> void:
	_voices.clear()


func _process(_delta: float) -> void:
	if _pb == null:
		return
	var avail := _pb.get_frames_available()
	if avail <= 0:
		return
	if not enabled or _voices.is_empty():
		var silent := PackedVector2Array()
		silent.resize(mini(avail, 512))
		_pb.push_buffer(silent)
		return

	var count := mini(avail, 1024)
	var buf := PackedVector2Array()
	buf.resize(count)
	var inv_sr := 1.0 / _sample_rate
	var keys := _voices.keys()

	for i in range(count):
		var s := 0.0
		for k in keys:
			var v: Dictionary = _voices[k]
			var ph := float(v["phase"])
			var env := float(v["env"])
			# Warm electric-piano tone (fundamental + soft 2nd & 3rd harmonics)
			var w := sin(ph * TAU) * 0.70 + sin(ph * TAU * 2.0) * 0.22 + sin(ph * TAU * 3.0) * 0.08
			s += w * env * 0.30
			ph = fmod(ph + float(v["freq"]) * inv_sr, 1.0)
			if bool(v["releasing"]):
				env *= 0.9965
			else:
				env *= 0.99993
			v["phase"] = ph
			v["env"] = env
		s = clampf(s, -0.85, 0.85)
		buf[i] = Vector2(s, s)

	for k in keys:
		if float(_voices[k]["env"]) < 0.004:
			_voices.erase(k)

	_pb.push_buffer(buf)
