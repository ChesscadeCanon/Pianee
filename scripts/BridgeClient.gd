class_name BridgeClient
extends Node

## Communicates with pianee_bridge.py (which wraps ct360_audio_to_midi.py and
## routes real CT-360 audio straight through to speakers/headphones).
## Also supports seamless computer-keyboard / mouse-click Demo Mode when the
## physical keyboard isn't connected.

signal bridge_connected_changed(connected: bool)
signal audio_running_changed(running: bool, status: String)
signal devices_received(inputs: Array, outputs: Array, default_in: int, default_out: int)
signal notes_state_updated(active_notes: Array[int], rms_db: float, clipping: bool)
signal learn_tone_finished(ok: bool, message: String)

const HOST := "127.0.0.1"
const LISTEN_PORT := 47360
const CMD_PORT := 47361

var _rx_udp := PacketPeerUDP.new()
var _tx_udp := PacketPeerUDP.new()
var _bridge_pid: int = -1

var bridge_connected: bool = false
var audio_running: bool = false
var status_text: String = "Demo Mode (connect CT-360 in Setup)"
var rms_db: float = -90.0
var clipping: bool = false

var _bridge_active_notes: Dictionary = {}   # midi -> true
var _manual_active_notes: Dictionary = {}   # midi -> true (mouse / PC keyboard)
var _last_rx_msec: int = 0
var _ping_accum: float = 0.0


func _ready() -> void:
	var err := _rx_udp.bind(LISTEN_PORT, HOST)
	if err != OK:
		push_warning("Pianee BridgeClient: could not bind UDP port %d (err %d)" % [LISTEN_PORT, err])
	_tx_udp.connect_to_host(HOST, CMD_PORT)
	send_command({"cmd": "ping"})
	send_command({"cmd": "list_devices"})


func _exit_tree() -> void:
	if _bridge_pid > 0:
		send_command({"cmd": "shutdown"})
	_rx_udp.close()
	_tx_udp.close()


func _process(delta: float) -> void:
	while _rx_udp.get_available_packet_count() > 0:
		var pkt := _rx_udp.get_packet()
		var txt := pkt.get_string_from_utf8()
		var parsed = JSON.parse_string(txt)
		if typeof(parsed) == TYPE_DICTIONARY:
			_handle_packet(parsed)

	_ping_accum += delta
	if _ping_accum >= 2.0:
		_ping_accum = 0.0
		send_command({"cmd": "ping"})
		if bridge_connected and (Time.get_ticks_msec() - _last_rx_msec) > 5000:
			bridge_connected = false
			audio_running = false
			status_text = "Bridge disconnected — Demo Mode active"
			_bridge_active_notes.clear()
			bridge_connected_changed.emit(false)
			audio_running_changed.emit(false, status_text)
			_emit_merged_notes()


func send_command(payload: Dictionary) -> void:
	var raw := JSON.stringify(payload).to_utf8_buffer()
	_tx_udp.put_packet(raw)


func launch_local_bridge(python_cmd: String = "python") -> bool:
	var bridge_path := ProjectSettings.globalize_path("res://pianee_bridge.py")
	if not FileAccess.file_exists(bridge_path):
		# Also check executable directory for exported builds
		var exe_dir := OS.get_executable_path().get_base_dir()
		var alt := exe_dir.path_join("pianee_bridge.py")
		if FileAccess.file_exists(alt):
			bridge_path = alt
		else:
			status_text = "Could not find pianee_bridge.py next to project"
			audio_running_changed.emit(false, status_text)
			return false

	var cmd := python_cmd.strip_edges()
	if cmd.is_empty():
		cmd = "python"
	var pid := OS.create_process(cmd, PackedStringArray([bridge_path]), false)
	if pid <= 0 and cmd == "python":
		pid = OS.create_process("py", PackedStringArray(["-3", bridge_path]), false)
	if pid > 0:
		_bridge_pid = pid
		status_text = "Starting CT-360 bridge..."
		audio_running_changed.emit(false, status_text)
		return true
	status_text = "Could not launch Python. Run `python pianee_bridge.py` in a terminal."
	audio_running_changed.emit(false, status_text)
	return false


func request_devices() -> void:
	send_command({"cmd": "list_devices"})


func start_audio(in_dev: int, out_dev: int, cfg: Dictionary) -> void:
	send_command({
		"cmd": "start",
		"in_dev": in_dev,
		"out_dev": out_dev,
		"mode": str(cfg.get("mode", "poly")),
		"gate_db": float(cfg.get("gate_db", -38.0)),
		"harmonic_reject": float(cfg.get("harmonic_reject", 1.0)),
		"monitor_enabled": bool(cfg.get("monitor_enabled", true)),
		"monitor_volume": float(cfg.get("monitor_volume", 0.85)),
	})


func stop_audio() -> void:
	send_command({"cmd": "stop"})


func update_config(cfg: Dictionary) -> void:
	send_command({
		"cmd": "set_config",
		"mode": str(cfg.get("mode", "poly")),
		"gate_db": float(cfg.get("gate_db", -38.0)),
		"harmonic_reject": float(cfg.get("harmonic_reject", 1.0)),
		"monitor_enabled": bool(cfg.get("monitor_enabled", true)),
		"monitor_volume": float(cfg.get("monitor_volume", 0.85)),
	})


func trigger_learn_tone() -> void:
	send_command({"cmd": "learn_tone"})


func clear_learned_tone() -> void:
	send_command({"cmd": "clear_tone"})


func set_manual_note(midi: int, pressed: bool) -> void:
	if pressed:
		_manual_active_notes[midi] = true
	else:
		_manual_active_notes.erase(midi)
	_emit_merged_notes()


func clear_manual_notes() -> void:
	if not _manual_active_notes.is_empty():
		_manual_active_notes.clear()
		_emit_merged_notes()


func get_active_notes() -> Array[int]:
	var merged: Dictionary = {}
	for n in _bridge_active_notes.keys():
		merged[int(n)] = true
	for n in _manual_active_notes.keys():
		merged[int(n)] = true
	var out: Array[int] = []
	for n in merged.keys():
		out.append(int(n))
	out.sort()
	return out


func _emit_merged_notes() -> void:
	notes_state_updated.emit(get_active_notes(), rms_db, clipping)


func _handle_packet(msg: Dictionary) -> void:
	_last_rx_msec = Time.get_ticks_msec()
	if not bridge_connected:
		bridge_connected = true
		bridge_connected_changed.emit(true)
		send_command({"cmd": "list_devices"})

	var ptype := str(msg.get("type", ""))
	match ptype:
		"hello":
			status_text = str(msg.get("status", "Bridge ready"))
			if msg.has("inputs") and msg.has("outputs"):
				devices_received.emit(
					msg["inputs"],
					msg["outputs"],
					int(msg.get("default_in", -1)),
					int(msg.get("default_out", -1))
				)
			audio_running_changed.emit(audio_running, status_text)

		"pong":
			var now_running := bool(msg.get("running", false))
			var new_status := str(msg.get("status", status_text))
			if now_running != audio_running or new_status != status_text:
				audio_running = now_running
				status_text = new_status
				audio_running_changed.emit(audio_running, status_text)

		"devices":
			devices_received.emit(
				msg.get("inputs", []),
				msg.get("outputs", []),
				int(msg.get("default_in", -1)),
				int(msg.get("default_out", -1))
			)

		"start_result":
			if bool(msg.get("ok", false)):
				audio_running = true
				status_text = str(msg.get("status", "Live CT-360 audio"))
			else:
				audio_running = false
				status_text = "Audio error: " + str(msg.get("error", "unknown"))
			audio_running_changed.emit(audio_running, status_text)

		"stop_result":
			audio_running = false
			_bridge_active_notes.clear()
			status_text = "Audio stopped"
			audio_running_changed.emit(false, status_text)
			_emit_merged_notes()

		"notes":
			_bridge_active_notes.clear()
			var active_arr = msg.get("active", [])
			if typeof(active_arr) == TYPE_ARRAY:
				for n in active_arr:
					_bridge_active_notes[int(n)] = true
			rms_db = float(msg.get("rms_db", -90.0))
			clipping = bool(msg.get("clipping", false))
			_emit_merged_notes()

		"learn_tone_result":
			if bool(msg.get("ok", false)):
				learn_tone_finished.emit(true, "Learned CT-360 tone on %s!" % str(msg.get("note_name", "?")))
			else:
				learn_tone_finished.emit(false, str(msg.get("error", "Hold one clear note and try again.")))

		"clear_tone_result":
			learn_tone_finished.emit(true, "Cleared learned tone (using default harmonic profile).")
