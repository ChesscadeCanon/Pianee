# Pianee (Godot 4.8)

A fun edutainment piano app for kids ages 6+, powered by `ct360_audio_to_midi.py` as its live pitch/chord detection backend.

## Highlights
- **Real Keyboard Audio Passthrough**: `pianee_bridge.py` routes the actual audio from your Casiotone CT-360 (or any 3.5 mm keyboard) straight to your speakers/headphones instead of synthesizing MIDI notes.
- **Micro-Tap Discounting (`NoteEvaluator.gd`)**: Automatically ignores brief wrong-note glitches (default `180 ms` grace window, plus `320 ms` grace for harmonic ghosts at +12/+19/+24 semitones and `240 ms` finger-lift overlap from the previous step) so kids aren't frustrated by audio-to-MIDI transients.
- **9 Themed Worlds & 17 Progressive Songs**: Animated Buddy Guides inspired by Puppy Rescue HQ, Heeler Backyard, Trolley Neighborhood, Sing-Along Meadow, Friendship Rainbow, Neon Pop Stage, Green Hill Dash, Mushroom Castle, and Best Friends Book Club — from 3-note Level 1 melodies up to two-hand and 3-note hero chords.
- **Wait-For-Me & Play-Along Modes + Free Play Chord Explorer**: Color-coded rainbow keys (`C3–C5` Kid View or full CT-360 `C2–C6` 49-key view), finger numbers, sparkles, stars, and an unlockable Sticker Book.
- **Custom Songs**: Drop any `.json` song file into Godot's `user://songs/` folder to add your own melodies!

## Quick Start (Windows 11 + Godot 4.8)
1. **Install Python dependencies** (in your repo folder):
   ```powershell
   pip install -r requirements.txt
   ```
2. **Open in Godot 4.8**:
   - Unzip/copy these files into your `pianee` repository folder.
   - Open `project.godot` in **Godot 4.8** and press **F5** (Play).
3. **Connect your CT-360**:
   - Click **CT-360 Setup** in the top-right corner of Pianee.
   - Click **Launch Python Bridge** (or run `python pianee_bridge.py` in PowerShell).
   - Select your CT-360 **Audio Input** and your **Speakers / Headphones** output for real-audio passthrough, then click **Start Live CT-360 Audio**.
   - *(Optional)* Hold a single note (e.g., `C4`) on your CT-360 and click **Learn Tone** for ultra-clean chord tracking.
   - **No keyboard plugged in?** Pianee automatically runs in **Demo Mode** — click keys on screen or play with your PC keyboard (`A W S E D F T G Y H U J K` for `C4–C5`, `Z–M` for `C3–B3`).
