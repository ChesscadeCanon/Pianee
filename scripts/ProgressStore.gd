class_name ProgressStore
extends RefCounted

const SAVE_PATH := "user://pianee_save.json"

var stars_by_song: Dictionary = {}
var best_accuracy_by_song: Dictionary = {}
var unlocked_stickers: Array[String] = []
var total_notes_hit: int = 0
var settings: Dictionary = {
	"in_dev": -1,
	"out_dev": -1,
	"mode": "poly",
	"gate_db": -38.0,
	"harmonic_reject": 1.0,
	"monitor_enabled": true,
	"monitor_volume": 0.85,
	"micro_tap_grace_ms": 180,
	"harmonic_grace_ms": 320,
	"play_mode": "wait",
	"keyboard_span": "kid",
	"python_cmd": "python",
	"voiceovers_enabled": true,
}


func load_data() -> void:
	if not FileAccess.file_exists(SAVE_PATH):
		return
	var f := FileAccess.open(SAVE_PATH, FileAccess.READ)
	if f == null:
		return
	var text := f.get_as_text()
	f.close()
	var parsed = JSON.parse_string(text)
	if typeof(parsed) != TYPE_DICTIONARY:
		return
	var d: Dictionary = parsed
	if d.has("stars_by_song") and typeof(d["stars_by_song"]) == TYPE_DICTIONARY:
		stars_by_song = d["stars_by_song"]
	if d.has("best_accuracy_by_song") and typeof(d["best_accuracy_by_song"]) == TYPE_DICTIONARY:
		best_accuracy_by_song = d["best_accuracy_by_song"]
	if d.has("unlocked_stickers") and typeof(d["unlocked_stickers"]) == TYPE_ARRAY:
		unlocked_stickers.clear()
		for s in d["unlocked_stickers"]:
			unlocked_stickers.append(str(s))
	total_notes_hit = int(d.get("total_notes_hit", 0))
	if d.has("settings") and typeof(d["settings"]) == TYPE_DICTIONARY:
		for k in d["settings"].keys():
			settings[k] = d["settings"][k]


func save_data() -> void:
	var payload := {
		"stars_by_song": stars_by_song,
		"best_accuracy_by_song": best_accuracy_by_song,
		"unlocked_stickers": unlocked_stickers,
		"total_notes_hit": total_notes_hit,
		"settings": settings,
	}
	var f := FileAccess.open(SAVE_PATH, FileAccess.WRITE)
	if f == null:
		return
	f.store_string(JSON.stringify(payload, "\t"))
	f.close()


func record_song_result(song_id: String, world_id: String, stars: int, accuracy: float, notes_hit: int) -> bool:
	var prev_stars := int(stars_by_song.get(song_id, 0))
	if stars > prev_stars:
		stars_by_song[song_id] = stars
	var prev_acc := float(best_accuracy_by_song.get(song_id, 0.0))
	if accuracy > prev_acc:
		best_accuracy_by_song[song_id] = accuracy
	total_notes_hit += notes_hit

	var newly_unlocked := false
	if stars >= 1 and not unlocked_stickers.has(world_id):
		unlocked_stickers.append(world_id)
		newly_unlocked = true
	save_data()
	return newly_unlocked


func get_total_stars() -> int:
	var total := 0
	for v in stars_by_song.values():
		total += int(v)
	return total
