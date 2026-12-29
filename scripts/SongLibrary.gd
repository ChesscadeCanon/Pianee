class_name SongLibrary
extends RefCounted

const NOTE_NAMES := ["C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"]

# Boomwhacker / Montessori rainbow colors by pitch class (C D E F G A B)
const PITCH_COLORS := {
	0: Color(0.95, 0.28, 0.32),   # C  - Bright Red
	1: Color(0.85, 0.42, 0.22),   # C#
	2: Color(0.98, 0.56, 0.16),   # D  - Tangerine Orange
	3: Color(0.92, 0.70, 0.18),   # D#
	4: Color(0.98, 0.84, 0.18),   # E  - Sunny Yellow
	5: Color(0.28, 0.82, 0.42),   # F  - Leaf Green
	6: Color(0.18, 0.74, 0.62),   # F#
	7: Color(0.16, 0.72, 0.88),   # G  - Sky Teal
	8: Color(0.24, 0.56, 0.94),   # G#
	9: Color(0.32, 0.44, 0.96),   # A  - Cobalt Blue
	10: Color(0.54, 0.36, 0.92),  # A#
	11: Color(0.76, 0.34, 0.92),  # B  - Grape Purple
}


static func midi_to_name(midi: int) -> String:
	var octave := int(floor(float(midi) / 12.0)) - 1
	return "%s%d" % [NOTE_NAMES[posmod(midi, 12)], octave]


static func midi_to_letter(midi: int) -> String:
	return NOTE_NAMES[posmod(midi, 12)]


static func midi_color(midi: int) -> Color:
	return PITCH_COLORS.get(posmod(midi, 12), Color.WHITE)


static func is_black_key(midi: int) -> bool:
	var pc := posmod(midi, 12)
	return pc == 1 or pc == 3 or pc == 6 or pc == 8 or pc == 10


static func identify_chord(notes: Array[int]) -> String:
	if notes.is_empty():
		return ""
	if notes.size() == 1:
		return midi_to_name(notes[0])
	var pcs: Array[int] = []
	for n in notes:
		var pc := posmod(n, 12)
		if not pcs.has(pc):
			pcs.append(pc)
	pcs.sort()
	if pcs.size() == 2:
		var interval := posmod(pcs[1] - pcs[0], 12)
		if interval == 7:
			return "%s Power Chord!" % NOTE_NAMES[pcs[0]]
		if interval == 5:
			return "%s Power Chord!" % NOTE_NAMES[pcs[1]]
		return "%s + %s" % [midi_to_name(notes[0]), midi_to_name(notes[notes.size() - 1])]

	var templates := [
		[[0, 4, 7], "Major"],
		[[0, 3, 7], "Minor"],
		[[0, 4, 7, 10], "7"],
		[[0, 4, 7, 11], "Maj7"],
		[[0, 3, 7, 10], "m7"],
		[[0, 5, 7], "sus4"],
		[[0, 2, 7], "sus2"],
		[[0, 3, 6], "dim"],
	]
	for root in pcs:
		var rel: Array[int] = []
		for pc in pcs:
			rel.append(posmod(pc - root, 12))
		rel.sort()
		for tpl in templates:
			var pattern: Array = tpl[0]
			if rel.size() == pattern.size():
				var ok := true
				for i in range(pattern.size()):
					if rel[i] != int(pattern[i]):
						ok = false
						break
				if ok:
					return "%s %s!" % [NOTE_NAMES[root], str(tpl[1])]
	var names: Array[String] = []
	for n in notes:
		names.append(midi_to_letter(n))
	return " + ".join(names)


static func get_worlds() -> Array[Dictionary]:
	return [
		{
			"id": "paw_patrol",
			"name": "Puppy Rescue HQ",
			"buddy": "Chase-Style Patrol Pup",
			"avatar": "patrol_pup",
			"accent": Color(0.18, 0.56, 0.96),
			"bg_top": Color(0.08, 0.20, 0.42),
			"bg_bot": Color(0.12, 0.34, 0.56),
			"cheer": "No song is too big, no pup is too small!",
			"sticker_title": "Golden Paw Badge",
		},
		{
			"id": "bluey",
			"name": "Heeler Backyard",
			"buddy": "Playful Blue Heeler",
			"avatar": "heeler_pup",
			"accent": Color(0.32, 0.72, 0.98),
			"bg_top": Color(0.12, 0.30, 0.52),
			"bg_bot": Color(0.16, 0.46, 0.38),
			"cheer": "Hooray! For real life, that sounded awesome!",
			"sticker_title": "Keepy Uppy Balloon",
		},
		{
			"id": "neighborhood",
			"name": "Trolley Neighborhood",
			"buddy": "Cozy Sweater Tiger",
			"avatar": "cozy_tiger",
			"accent": Color(0.94, 0.30, 0.28),
			"bg_top": Color(0.34, 0.16, 0.18),
			"bg_bot": Color(0.46, 0.30, 0.20),
			"cheer": "Ugga Mugga! Playing piano together is grr-ific!",
			"sticker_title": "Red Trolley Bell",
		},
		{
			"id": "sing_along",
			"name": "Sing-Along Meadow",
			"buddy": "Ms. Harmony",
			"avatar": "music_teacher",
			"accent": Color(0.98, 0.42, 0.68),
			"bg_top": Color(0.32, 0.16, 0.36),
			"bg_bot": Color(0.18, 0.42, 0.32),
			"cheer": "Yay! Put it in, put it in, put it... IN! Good job!",
			"sticker_title": "Rainbow Headband",
		},
		{
			"id": "pony",
			"name": "Friendship Rainbow",
			"buddy": "Sparkle Wing Pony",
			"avatar": "rainbow_pony",
			"accent": Color(0.76, 0.40, 0.96),
			"bg_top": Color(0.28, 0.14, 0.44),
			"bg_bot": Color(0.44, 0.24, 0.56),
			"cheer": "20% cooler! Your music magic is shining!",
			"sticker_title": "Starlight Cutie Mark",
		},
		{
			"id": "kpop_hunters",
			"name": "Neon Pop Stage",
			"buddy": "Starlight Idol Hunter",
			"avatar": "idol_hunter",
			"accent": Color(0.98, 0.24, 0.66),
			"bg_top": Color(0.18, 0.08, 0.30),
			"bg_bot": Color(0.34, 0.10, 0.38),
			"cheer": "Encore!! That riff totally banished the shadows!",
			"sticker_title": "Neon Lightstick",
		},
		{
			"id": "sonic",
			"name": "Green Hill Dash",
			"buddy": "Speedy Cobalt Hedgehog",
			"avatar": "speed_hedgehog",
			"accent": Color(0.16, 0.50, 0.98),
			"bg_top": Color(0.08, 0.26, 0.58),
			"bg_bot": Color(0.14, 0.48, 0.30),
			"cheer": "Way past cool! You collected all the musical rings!",
			"sticker_title": "Golden Speed Ring",
		},
		{
			"id": "mario",
			"name": "Mushroom Castle",
			"buddy": "Red-Cap Plumber Hero",
			"avatar": "mushroom_hero",
			"accent": Color(0.96, 0.24, 0.24),
			"bg_top": Color(0.14, 0.34, 0.66),
			"bg_bot": Color(0.26, 0.48, 0.24),
			"cheer": "Wahoo!! Level clear — super star performance!",
			"sticker_title": "Super Power Star",
		},
		{
			"id": "elephant_piggie",
			"name": "Best Friends Book Club",
			"buddy": "Elephant & Piggie Duo",
			"avatar": "elephant_piggie",
			"accent": Color(0.98, 0.58, 0.74),
			"bg_top": Color(0.22, 0.24, 0.36),
			"bg_bot": Color(0.38, 0.26, 0.36),
			"cheer": "We are in a piano book! Let's play it again!",
			"sticker_title": "Best Friends Heart",
		},
	]


static func _step(notes: Array, beats: float = 1.0, fingers: Array = [], cue: String = "") -> Dictionary:
	var n_arr: Array[int] = []
	for x in notes:
		n_arr.append(int(x))
	var f_arr: Array[int] = []
	for f in fingers:
		f_arr.append(int(f))
	return {
		"notes": n_arr,
		"beats": beats,
		"fingers": f_arr,
		"cue": cue,
	}


static func get_songs() -> Array[Dictionary]:
	var songs: Array[Dictionary] = [
		# --- 1. Puppy Rescue HQ ---
		{
			"id": "rescue_roll_call",
			"world_id": "paw_patrol",
			"title": "Rescue Roll Call",
			"level": 1,
			"bpm": 92,
			"hand_hint": "Right Hand: C4 (1), E4 (3), G4 (5)",
			"description": "Heroic 3-note rescue fanfare to warm up your right hand!",
			"steps": [
				_step([60], 1.0, [1], "Pup"),
				_step([64], 1.0, [3], "Pup"),
				_step([67], 2.0, [5], "Go!"),
				_step([67], 1.0, [5], "Read-"),
				_step([64], 1.0, [3], "y"),
				_step([60], 2.0, [1], "Now!"),
				_step([60], 1.0, [1], "C"),
				_step([62], 1.0, [2], "D"),
				_step([64], 1.0, [3], "E"),
				_step([67], 1.0, [5], "G"),
				_step([64], 1.0, [3], "E"),
				_step([67], 2.0, [5], "Yip!"),
			],
		},
		{
			"id": "twinkle_star",
			"world_id": "paw_patrol",
			"title": "Twinkle, Twinkle, Little Star",
			"level": 1,
			"bpm": 96,
			"hand_hint": "Right Hand: C4-A4",
			"description": "Classic starlight melody using C, D, E, F, G, and A.",
			"steps": [
				_step([60], 1.0, [1], "Twin-"),
				_step([60], 1.0, [1], "kle"),
				_step([67], 1.0, [5], "twin-"),
				_step([67], 1.0, [5], "kle"),
				_step([69], 1.0, [5], "lit-"),
				_step([69], 1.0, [5], "tle"),
				_step([67], 2.0, [4], "star,"),
				_step([65], 1.0, [3], "How"),
				_step([65], 1.0, [3], "I"),
				_step([64], 1.0, [2], "won-"),
				_step([64], 1.0, [2], "der"),
				_step([62], 1.0, [2], "what"),
				_step([62], 1.0, [2], "you"),
				_step([60], 2.0, [1], "are!"),
			],
		},

		# --- 2. Heeler Backyard ---
		{
			"id": "keepy_uppy_bounce",
			"world_id": "bluey",
			"title": "Keepy Uppy Bounce",
			"level": 1,
			"bpm": 104,
			"hand_hint": "Right Hand: C4-G4 bouncy steps",
			"description": "Keep the balloon in the air with bouncy pentatonic hops!",
			"steps": [
				_step([60], 1.0, [1], "Boop!"),
				_step([62], 1.0, [2], "Up!"),
				_step([64], 1.0, [3], "High!"),
				_step([67], 1.0, [5], "Fly!"),
				_step([64], 1.0, [3], "Tap!"),
				_step([67], 1.0, [5], "Pop!"),
				_step([69], 2.0, [5], "Whoa!"),
				_step([67], 1.0, [4], "Catch"),
				_step([64], 1.0, [3], "it"),
				_step([62], 1.0, [2], "now"),
				_step([60], 2.0, [1], "Yay!"),
			],
		},
		{
			"id": "ode_to_joy",
			"world_id": "bluey",
			"title": "Ode to Joy",
			"level": 2,
			"bpm": 100,
			"hand_hint": "Right Hand: 5-finger C position (C4-G4)",
			"description": "Beethoven's joyful tune — every note fits right under your 5 fingers!",
			"steps": [
				_step([64], 1.0, [3], "E"),
				_step([64], 1.0, [3], "E"),
				_step([65], 1.0, [4], "F"),
				_step([67], 1.0, [5], "G"),
				_step([67], 1.0, [5], "G"),
				_step([65], 1.0, [4], "F"),
				_step([64], 1.0, [3], "E"),
				_step([62], 1.0, [2], "D"),
				_step([60], 1.0, [1], "C"),
				_step([60], 1.0, [1], "C"),
				_step([62], 1.0, [2], "D"),
				_step([64], 1.0, [3], "E"),
				_step([64], 1.5, [3], "E"),
				_step([62], 0.5, [2], "D"),
				_step([62], 2.0, [2], "D"),
			],
		},

		# --- 3. Trolley Neighborhood ---
		{
			"id": "mary_lamb",
			"world_id": "neighborhood",
			"title": "Mary Had a Little Lamb",
			"level": 1,
			"bpm": 96,
			"hand_hint": "Right Hand: C4, D4, E4, G4",
			"description": "Gentle neighborhood favorite — only 4 keys needed!",
			"steps": [
				_step([64], 1.0, [3], "Ma-"),
				_step([62], 1.0, [2], "ry"),
				_step([60], 1.0, [1], "had"),
				_step([62], 1.0, [2], "a"),
				_step([64], 1.0, [3], "lit-"),
				_step([64], 1.0, [3], "tle"),
				_step([64], 2.0, [3], "lamb,"),
				_step([62], 1.0, [2], "lit-"),
				_step([62], 1.0, [2], "tle"),
				_step([62], 2.0, [2], "lamb,"),
				_step([64], 1.0, [3], "lit-"),
				_step([67], 1.0, [5], "tle"),
				_step([67], 2.0, [5], "lamb!"),
			],
		},
		{
			"id": "trolley_sway",
			"world_id": "neighborhood",
			"title": "Ding-Ding Trolley Sway",
			"level": 1,
			"bpm": 88,
			"hand_hint": "Right Hand: C4-G4 warm sway",
			"description": "Cozy bell chimes as the trolley rolls into the neighborhood.",
			"steps": [
				_step([60], 1.0, [1], "Ding"),
				_step([64], 1.0, [3], "ding"),
				_step([67], 2.0, [5], "bell!"),
				_step([65], 1.0, [4], "Won't"),
				_step([64], 1.0, [3], "you"),
				_step([62], 2.0, [2], "play?"),
				_step([60], 1.0, [1], "Hi"),
				_step([62], 1.0, [2], "there"),
				_step([64], 1.0, [3], "neigh-"),
				_step([62], 1.0, [2], "bor"),
				_step([60], 2.0, [1], "friend!"),
			],
		},

		# --- 4. Sing-Along Meadow ---
		{
			"id": "wheels_bus",
			"world_id": "sing_along",
			"title": "Wheels on the Bus",
			"level": 1,
			"bpm": 100,
			"hand_hint": "Right Hand: C4-A4",
			"description": "Sing along as the wheels go round and round!",
			"steps": [
				_step([60], 1.0, [1], "The"),
				_step([65], 1.0, [3], "wheels"),
				_step([65], 0.5, [3], "on"),
				_step([65], 0.5, [3], "the"),
				_step([65], 1.0, [3], "bus"),
				_step([69], 1.0, [5], "go"),
				_step([72], 1.0, [5], "round"),
				_step([69], 1.0, [4], "and"),
				_step([65], 2.0, [2], "round,"),
				_step([67], 1.0, [3], "round"),
				_step([64], 1.0, [2], "and"),
				_step([60], 2.0, [1], "round!"),
			],
		},
		{
			"id": "old_macdonald",
			"world_id": "sing_along",
			"title": "Old MacDonald Had a Farm",
			"level": 2,
			"bpm": 104,
			"hand_hint": "Right Hand: C4-A4",
			"description": "Classic farmyard melody — E-I-E-I-O!",
			"steps": [
				_step([67], 1.0, [4], "Old"),
				_step([67], 1.0, [4], "Mac-"),
				_step([67], 1.0, [4], "Don-"),
				_step([62], 1.0, [1], "ald"),
				_step([64], 1.0, [2], "had"),
				_step([64], 1.0, [2], "a"),
				_step([62], 2.0, [1], "farm,"),
				_step([71], 1.0, [5], "E-"),
				_step([71], 1.0, [5], "I-"),
				_step([69], 1.0, [4], "E-"),
				_step([69], 1.0, [4], "I-"),
				_step([67], 2.0, [3], "O!"),
			],
		},

		# --- 5. Friendship Rainbow ---
		{
			"id": "rainbow_arpeggio",
			"world_id": "pony",
			"title": "Rainbow Sparkle Climb",
			"level": 2,
			"bpm": 98,
			"hand_hint": "Right Hand: C-E-G-C arpeggio + C chord finale",
			"description": "Climb up the rainbow and finish with a glowing C Major chord!",
			"steps": [
				_step([60], 1.0, [1], "Red"),
				_step([64], 1.0, [2], "Yel-"),
				_step([67], 1.0, [3], "Teal"),
				_step([72], 1.5, [5], "Star!"),
				_step([67], 1.0, [3], "Glide"),
				_step([64], 1.0, [2], "Down"),
				_step([60], 1.5, [1], "Home"),
				_step([60, 64], 1.5, [1, 3], "C+E!"),
				_step([60, 64, 67], 2.0, [1, 3, 5], "C Major!"),
			],
		},
		{
			"id": "happy_birthday",
			"world_id": "pony",
			"title": "Happy Birthday",
			"level": 2,
			"bpm": 92,
			"hand_hint": "Right Hand: C4-C5",
			"description": "Every kid's favorite party song to play for family and friends!",
			"steps": [
				_step([60], 0.75, [1], "Hap-"),
				_step([60], 0.25, [1], "py"),
				_step([62], 1.0, [2], "Birth-"),
				_step([60], 1.0, [1], "day"),
				_step([65], 1.0, [4], "to"),
				_step([64], 2.0, [3], "you!"),
				_step([60], 0.75, [1], "Hap-"),
				_step([60], 0.25, [1], "py"),
				_step([62], 1.0, [2], "Birth-"),
				_step([60], 1.0, [1], "day"),
				_step([67], 1.0, [5], "to"),
				_step([65], 2.0, [4], "you!"),
			],
		},

		# --- 6. Neon Pop Stage ---
		{
			"id": "starlight_hunter_hook",
			"world_id": "kpop_hunters",
			"title": "Starlight Hunter Hook",
			"level": 3,
			"bpm": 112,
			"hand_hint": "Two Hands: A minor bass + neon synth hook",
			"description": "Driving K-pop idol hook with dramatic minor chords!",
			"steps": [
				_step([57, 69], 1.0, [5, 1], "Boom!"),
				_step([72], 1.0, [3], "Shine"),
				_step([71], 1.0, [2], "bright"),
				_step([69], 1.0, [1], "now"),
				_step([64, 71], 1.5, [1, 4], "Spark!"),
				_step([69], 1.0, [1], "Strike"),
				_step([72], 1.0, [3], "the"),
				_step([76], 1.5, [5], "beat!"),
				_step([57, 60, 64], 2.0, [1, 3, 5], "A Minor!"),
			],
		},
		{
			"id": "chopsticks_duet",
			"world_id": "kpop_hunters",
			"title": "Chopsticks Pop Bounce",
			"level": 2,
			"bpm": 108,
			"hand_hint": "Two-note chords: F4+G4, E4+G4, D4+B4, C4+C5",
			"description": "Playful two-note bounces — even adjacent keys F+G work cleanly!",
			"steps": [
				_step([65, 67], 1.0, [2, 3], "F+G"),
				_step([65, 67], 1.0, [2, 3], "F+G"),
				_step([65, 67], 1.0, [2, 3], "F+G"),
				_step([64, 67], 1.0, [1, 3], "E+G"),
				_step([64, 67], 1.0, [1, 3], "E+G"),
				_step([64, 67], 1.0, [1, 3], "E+G"),
				_step([62, 71], 1.0, [1, 5], "D+B"),
				_step([62, 71], 1.0, [1, 5], "D+B"),
				_step([60, 72], 2.0, [1, 5], "C+C!"),
			],
		},

		# --- 7. Green Hill Dash ---
		{
			"id": "emerald_loop_sprint",
			"world_id": "sonic",
			"title": "Emerald Loop Sprint",
			"level": 3,
			"bpm": 116,
			"hand_hint": "Right Hand: Fast bright C-G-A-E jumps",
			"description": "Zoom through the loop collecting golden musical rings!",
			"steps": [
				_step([60], 0.75, [1], "Dash!"),
				_step([64], 0.75, [2], "Ring!"),
				_step([67], 1.0, [3], "Loop!"),
				_step([72], 1.0, [5], "Zoom!"),
				_step([71], 0.75, [4], "Spin"),
				_step([67], 0.75, [3], "Fast"),
				_step([69], 1.0, [4], "Jump!"),
				_step([67], 1.0, [3], "Boost"),
				_step([64], 1.0, [2], "Clear"),
				_step([60, 67], 2.0, [1, 5], "Goal!"),
			],
		},

		# --- 8. Mushroom Castle ---
		{
			"id": "coin_block_hop",
			"world_id": "mario",
			"title": "Coin Block Hop",
			"level": 2,
			"bpm": 106,
			"hand_hint": "Right Hand: Bouncy staccato hops & coins",
			"description": "Hop from block to block and grab a 1-Up chord at the flagpole!",
			"steps": [
				_step([64], 0.75, [3], "Hop!"),
				_step([64], 0.75, [3], "Hop!"),
				_step([67], 1.0, [5], "Coin!"),
				_step([64], 1.0, [3], "Boing"),
				_step([60], 1.0, [1], "Land"),
				_step([67], 1.0, [5], "High!"),
				_step([72], 1.5, [5], "1-Up!"),
				_step([60, 64, 67], 2.0, [1, 3, 5], "Flag!"),
			],
		},
		{
			"id": "castle_power_chords",
			"world_id": "mario",
			"title": "Castle Power Chords",
			"level": 3,
			"bpm": 96,
			"hand_hint": "Chords: C Major, F Major, G Major",
			"description": "Master the 3 hero chords (C, F, G) that unlock hundreds of songs!",
			"steps": [
				_step([60, 64, 67], 2.0, [1, 3, 5], "C Major"),
				_step([60, 64, 67], 2.0, [1, 3, 5], "C Major"),
				_step([65, 69, 72], 2.0, [1, 3, 5], "F Major"),
				_step([65, 69, 72], 2.0, [1, 3, 5], "F Major"),
				_step([67, 71, 74], 2.0, [1, 3, 5], "G Major"),
				_step([67, 71, 74], 2.0, [1, 3, 5], "G Major"),
				_step([60, 64, 67], 2.5, [1, 3, 5], "Victory!"),
			],
		},

		# --- 9. Best Friends Book Club ---
		{
			"id": "piggie_happy_dance",
			"world_id": "elephant_piggie",
			"title": "Piggie's Happy Dance",
			"level": 1,
			"bpm": 98,
			"hand_hint": "Elephant (C4) & Piggie (E4, G4) take turns!",
			"description": "Elephant plays the gentle low note and Piggie dances up high!",
			"steps": [
				_step([60], 1.0, [1], "Gerald"),
				_step([64], 1.0, [3], "Pig-"),
				_step([67], 1.0, [5], "gie!"),
				_step([60], 1.0, [1], "Step"),
				_step([65], 1.0, [4], "Twirl"),
				_step([64], 1.0, [3], "Hop!"),
				_step([62], 1.0, [2], "Wig-"),
				_step([64], 1.0, [3], "gle"),
				_step([60, 64], 2.0, [1, 3], "Best Friends!"),
			],
		},
		{
			"id": "share_the_chord",
			"world_id": "elephant_piggie",
			"title": "Share the Chord!",
			"level": 2,
			"bpm": 90,
			"hand_hint": "Two-note buddy chords: C+E, D+F, E+G, C+G",
			"description": "Just like sharing ice cream — play two buddy notes together!",
			"steps": [
				_step([60, 64], 2.0, [1, 3], "C + E"),
				_step([62, 65], 2.0, [2, 4], "D + F"),
				_step([64, 67], 2.0, [3, 5], "E + G"),
				_step([62, 65], 2.0, [2, 4], "D + F"),
				_step([60, 64], 2.0, [1, 3], "C + E"),
				_step([60, 67], 2.0, [1, 5], "C + G"),
				_step([60, 64, 67], 2.5, [1, 3, 5], "Yum!!"),
			],
		},
	]

	# Also load any custom JSON songs placed in user://songs/
	var custom_dir := DirAccess.open("user://songs")
	if custom_dir != null:
		custom_dir.list_dir_begin()
		var fname := custom_dir.get_next()
		while fname != "":
			if not custom_dir.current_is_dir() and fname.ends_with(".json"):
				var f := FileAccess.open("user://songs/" + fname, FileAccess.READ)
				if f != null:
					var parsed = JSON.parse_string(f.get_as_text())
					f.close()
					if typeof(parsed) == TYPE_DICTIONARY and parsed.has("steps"):
						var raw_steps: Array = parsed["steps"]
						var clean_steps: Array[Dictionary] = []
						for s in raw_steps:
							if typeof(s) == TYPE_DICTIONARY and s.has("notes"):
								clean_steps.append(_step(
									s["notes"],
									float(s.get("beats", 1.0)),
									s.get("fingers", []),
									str(s.get("cue", ""))
								))
						if not clean_steps.is_empty():
							songs.append({
								"id": str(parsed.get("id", fname.get_basename())),
								"world_id": str(parsed.get("world_id", "paw_patrol")),
								"title": str(parsed.get("title", fname.get_basename())),
								"level": int(parsed.get("level", 1)),
								"bpm": int(parsed.get("bpm", 96)),
								"hand_hint": str(parsed.get("hand_hint", "Custom Song")),
								"description": str(parsed.get("description", "Custom song from user://songs")),
								"steps": clean_steps,
							})
			fname = custom_dir.get_next()
		custom_dir.list_dir_end()

	return songs
