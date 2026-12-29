class_name NoteEvaluator
extends RefCounted

## Kid-friendly piano note evaluator designed for audio-to-MIDI backends.
##
## Key design rule from design.txt:
##   - Discounts brief "micro-taps" on wrong notes caused by audio-to-MIDI attack
##     transients or harmonic leakage (default 180 ms grace window).
##   - Gives an extra grace window (default 320 ms) to classic harmonic ghosts
##     (+12, +19, +24 semitones above an active target note) so bright CT-360
##     patches never falsely penalize a kid.
##   - Allows a brief release overlap window (220 ms) for notes from the PREVIOUS
##     step so kids don't get penalized for lifting their previous finger a hair late.

var wrong_note_grace_ms: int = 180
var harmonic_ghost_grace_ms: int = 320
var prev_step_release_grace_ms: int = 240
var target_confirm_ms: int = 55

var _note_start_ms: Dictionary = {}        # midi -> first seen ms
var _confirmed_wrong: Dictionary = {}      # midi -> true (already flagged this hold)
var _prev_target_notes: Dictionary = {}    # midi -> step_change_ms
var _target_match_start_ms: int = -1
var _discounted_micro_taps: int = 0
var _confirmed_mistakes: int = 0
var _step_had_mistake: bool = false


func reset_session() -> void:
	_note_start_ms.clear()
	_confirmed_wrong.clear()
	_prev_target_notes.clear()
	_target_match_start_ms = -1
	_discounted_micro_taps = 0
	_confirmed_mistakes = 0
	_step_had_mistake = false


func on_step_advanced(previous_targets: Array[int], now_ms: int) -> void:
	_prev_target_notes.clear()
	for n in previous_targets:
		_prev_target_notes[n] = now_ms
	_target_match_start_ms = -1
	_step_had_mistake = false
	_confirmed_wrong.clear()


func get_discounted_micro_taps() -> int:
	return _discounted_micro_taps


func get_confirmed_mistakes() -> int:
	return _confirmed_mistakes


func current_step_had_mistake() -> bool:
	return _step_had_mistake


func _is_harmonic_ghost(note: int, target_set: Dictionary) -> bool:
	for t in target_set.keys():
		var diff := note - int(t)
		if diff == 12 or diff == 19 or diff == 24:
			return true
	return false


func evaluate(active_notes: Array[int], target_notes: Array[int], now_ms: int) -> Dictionary:
	var active_set: Dictionary = {}
	for n in active_notes:
		active_set[n] = true
		if not _note_start_ms.has(n):
			_note_start_ms[n] = now_ms

	var target_set: Dictionary = {}
	for t in target_notes:
		target_set[t] = true

	# Clean up released notes and count discounted micro-taps
	for n in _note_start_ms.keys().duplicate():
		if not active_set.has(n):
			var held_ms := now_ms - int(_note_start_ms[n])
			var was_prev_target := _prev_target_notes.has(n) and (now_ms - int(_prev_target_notes[n])) <= prev_step_release_grace_ms
			if not target_set.has(n) and not was_prev_target and not _confirmed_wrong.has(n):
				if held_ms < wrong_note_grace_ms:
					_discounted_micro_taps += 1
			_note_start_ms.erase(n)
			_confirmed_wrong.erase(n)

	# Classify active non-target notes into:
	#  - forgiving_micro: still inside grace period (shimmer only, no penalty)
	#  - sustained_wrong: held past grace period (gentle nudge)
	var forgiving_micro: Array[int] = []
	var sustained_wrong: Array[int] = []
	var newly_flagged_wrong: Array[int] = []

	for n in active_notes:
		if target_set.has(n):
			continue
		if _prev_target_notes.has(n) and (now_ms - int(_prev_target_notes[n])) <= prev_step_release_grace_ms:
			continue

		var held_ms := now_ms - int(_note_start_ms.get(n, now_ms))
		var grace := harmonic_ghost_grace_ms if _is_harmonic_ghost(n, target_set) else wrong_note_grace_ms
		if held_ms < grace:
			forgiving_micro.append(n)
		else:
			sustained_wrong.append(n)
			if not _confirmed_wrong.has(n):
				_confirmed_wrong[n] = true
				_confirmed_mistakes += 1
				_step_had_mistake = true
				newly_flagged_wrong.append(n)

	# Check if all target notes are currently held AND no sustained wrong note is held
	var all_targets_held := target_notes.size() > 0
	for t in target_notes:
		if not active_set.has(t):
			all_targets_held = false
			break

	var step_completed := false
	if all_targets_held and sustained_wrong.is_empty():
		if _target_match_start_ms < 0:
			_target_match_start_ms = now_ms
		if (now_ms - _target_match_start_ms) >= target_confirm_ms:
			step_completed = true
	else:
		_target_match_start_ms = -1

	# Build a gentle directional hint when a sustained wrong note is held
	var hint_text := ""
	if not sustained_wrong.is_empty() and not target_notes.is_empty():
		var wrong_n := sustained_wrong[0]
		var nearest_t := target_notes[0]
		var best_dist := absi(wrong_n - nearest_t)
		for t in target_notes:
			var d := absi(wrong_n - t)
			if d < best_dist:
				best_dist = d
				nearest_t = t
		if wrong_n < nearest_t:
			hint_text = "Almost! Try a little higher to the right ->"
		else:
			hint_text = "Almost! Try a little lower to the left <-"

	return {
		"step_completed": step_completed,
		"all_targets_held": all_targets_held,
		"forgiving_micro": forgiving_micro,
		"sustained_wrong": sustained_wrong,
		"newly_flagged_wrong": newly_flagged_wrong,
		"hint_text": hint_text,
		"discounted_micro_taps": _discounted_micro_taps,
		"confirmed_mistakes": _confirmed_mistakes,
	}
