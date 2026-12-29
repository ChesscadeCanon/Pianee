# Pianee (Godot 4.8)

A fun edutainment piano app for kids ages 6+, powered by `ct360_audio_to_midi.py` as its live pitch/chord detection backend.

## Highlights
- **No Reading Needed — Full Voiceovers (`VoiceNarrator.gd`)**:
  - Bundles 12 warm studio-recorded `.wav` voiceovers (`assets/voiceovers/vo_*.wav`) for welcome instructions, Free Play, Sticker Book, mode explanations, gentle higher/lower nudges, streak cheers, and song celebrations.
  - Combines them with Godot 4's built-in `DisplayServer.tts_speak()` so hovering over any button, world, or song reads it aloud, starting a lesson explains the hand position, Free Play announces chords, and tapping the Buddy portrait or **Hear Tip Again** repeats the current prompt.
  - Toggle narration anytime with the **Voice: ON / OFF** button in the top bar.
- **Live Internet Character Images (`ImageFetcher.gd`)**:
  - Automatically pulls real character/show portraits from Wikipedia's public REST API on startup and caches them locally in `user://character_cache/` so subsequent launches are instant and work offline.
  - Want to override any portrait with your own artwork? Drop `<world_id>.png` (or `.jpg`/`.webp`) into `assets/characters/` or `user://characters/` (`paw_patrol`, `bluey`, `neighborhood`, `sing_along`, `pony`, `kpop_hunters`, `sonic`, `mario`, `elephant_piggie`).
- **Real Keyboard Audio Passthrough**: `pianee_bridge.py` routes the actual audio from your Casiotone CT-360 (or any 3.5 mm keyboard) straight to your speakers/headphones instead of synthesizing MIDI notes.
- **Micro-Tap Discounting (`NoteEvaluator.gd`)**: Ignores brief wrong-note glitches (default `180 ms` grace, plus `320 ms` for harmonic ghosts and `240 ms` previous-step release overlap).
- **9 Themed Worlds & 17 Progressive Songs**: From 3-note Level 1 melodies up to two-hand and 3-note hero chords, plus custom `.json` song support in `user://songs/`.

## Quick Start (Windows 11 + Godot 4.8)
1. **Install Python dependencies**:
   ```powershell
   pip install -r requirements.txt
   ```
2. **Open in Godot 4.8**:
   - Extract these files into your `pianee` repository folder (replacing the updated scripts and adding `assets/voiceovers/`).
   - Open `project.godot` in **Godot 4.8** and press **F5** (Play).
3. **Connect your CT-360**:
   - Click **CT-360 Setup** → **Launch Python Bridge** → select your CT-360 **Audio Input** and **Speakers / Headphones** → **Start Live CT-360 Audio**.
   - **No keyboard plugged in?** Play immediately in **Demo Mode** by clicking keys or pressing `A–K` / `Z–M` on your PC keyboard.
