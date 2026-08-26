# Sound Dash Implementation Specification

**Sound Dash** is a complete **3D mobile game** in **Godot 4.x (GDScript)**. It is a rhythm-based 3D lane-runner where levels are procedurally generated from any audio file on the player's device. The user's own music library becomes infinite, offline level content.


---


## Core Concept


- The player picks any song stored on their device (MP3 / OGG / WAV).
- The game analyzes the audio and converts beats, energy, and frequency bands into 3D obstacle patterns, lane changes, jumps, and speed changes.
- The level's length equals the song's length. Same song = same level (deterministic generation), so players can practice and master their favorite tracks.
- Fully **offline** with **infinite content** — every song on the device is a new level.


---


## 1. Audio Analysis System


- Load audio at runtime using `AudioStreamMP3` / `AudioStreamOggVorbis` / `AudioStreamWAV` constructed from raw file bytes via `FileAccess`, since Godot's imported resources are not available for arbitrary user files.
- Implement **offline beat detection** (pre-process before the run starts, showing an "Analyzing track..." screen with a progress bar):
  - Decode/sample the audio and compute energy per window (e.g., 1024 samples).
  - Detect onsets via spectral flux or energy spikes compared to a rolling average.
  - Estimate BPM and build a beat grid; classify each beat as weak / medium / strong.
  - Split analysis into 3 frequency bands (bass / mid / high) using simple filtering:
    - **Bass** → ground obstacles and walls
    - **Mids** → lane-blocking barriers
    - **Highs** → floating collectibles
- Use `AudioEffectSpectrumAnalyzer` on the music bus for **real-time visual effects** (environment pulsing, lighting), not for gameplay generation.
- Cache analysis results to `user://analysis_cache/` keyed by a hash of the file, so replaying a song skips the analysis step entirely.


## 2. 3D Gameplay


- **Three-lane runner** (like Subway Surfers / Audiosurf style): the player character runs forward automatically along a 3D track; forward speed scales with song energy and BPM.
- **Camera**: `Camera3D` behind and above the player, slight FOV increase at higher speeds, subtle sway synced to the beat.
- **Controls**:
  - Swipe left/right (or A/D, arrow keys on desktop) → change lanes with a smooth tween.
  - Swipe up / tap (or Space) → jump.
  - Swipe down (or S / Down) → slide under barriers.
- **Obstacle generation rules** (deterministic, seeded from the song file hash):
  - Strong beat → spike / wall in the player's projected lane, requiring a beat-timed jump or lane change.
  - Sustained bass sections → low overhead barriers requiring slides.
  - High-frequency hits → floating collectible notes arranged in beat-timed arcs across lanes.
  - Rapid beat sequences → zig-zag lane-change chains.
  - Quiet sections → rest zones with no obstacles, wider track, calm visuals.
  - Song energy ramps → track tilts, curves, or descends for drama (visual only; gameplay lanes stay consistent).
  - Enforce minimum spacing/reaction time based on current speed so every generated pattern is humanly possible.
- **Sync logic**: use
  `AudioStreamPlayer.get_playback_position() + AudioServer.get_time_since_last_mix() - AudioServer.get_output_latency()`
  as the master game clock — never accumulate `delta` — so obstacles stay perfectly locked to the music. Obstacle positions on the track are a function of song time.
- **Scoring**: combo multiplier for beat-accurate actions, note collection, end-of-song grade (S/A/B/C), per-song local high scores.
- **Fail state**: 3 hits (shield system) or an instant-fail toggle in settings; quick restart that skips re-analysis.


## 3. 3D World & Visuals


- Track built from pooled `MeshInstance3D` segments spawned ahead of the player and recycled behind (treadmill approach — keep the player near the world origin and move the world to avoid floating-point precision issues on long songs).
- Placeholder geometry so the project runs immediately: `BoxMesh` obstacles, `CylinderMesh` collectibles, `PlaneMesh`/`CSGBox3D` track — all replaceable later.
- **Music-reactive environment**:
  - `WorldEnvironment` with glow; emissive materials pulse with the spectrum analyzer.
  - `DirectionalLight3D` / neon accent lights shift hue per song section (verse/chorus detected via energy levels).
  - Skybox color gradient driven by overall song energy.
  - `GPUParticles3D` bursts on strong beats and perfect actions.
- Camera shake (subtle) on strong beats, speed lines / FOV kick during high-energy sections.


## 4. Scenes & Project Structure


```
res://
  scenes/
    main.tscn              # entry point, routes between screens
    song_select.tscn       # file browsing + song list UI
    analyzing.tscn         # analysis progress screen
    game.tscn              # 3D gameplay scene
    player.tscn            # CharacterBody3D + animations
    obstacle.tscn          # pooled 3D obstacle variants
    collectible.tscn       # pooled note pickups
    results.tscn           # grade, score, retry
  scripts/
    audio_analyzer.gd      # offline beat/onset/BPM detection
    level_generator.gd     # beat data -> 3D obstacle layout
    conductor.gd           # master music clock & beat signals
    track_builder.gd       # treadmill track segment pooling
    player_controller.gd   # lanes, jump, slide, hit detection
    save_manager.gd        # scores, settings, analysis cache
  autoload/
    game_state.gd          # current song, results, navigation
    audio_bus_manager.gd   # bus setup, spectrum analyzer access
```


## 5. UI / UX


- **Song select screen**: native file picker — `FileDialog` on desktop; on Android use scoped storage with proper permission requests (`OS.request_permissions()`, document `READ_MEDIA_AUDIO` / legacy `READ_EXTERNAL_STORAGE` manifest entries or recommend a file-access plugin).
- Show song name, duration, best score, and grade per previously played track.
- **In-game HUD**: song progress bar, combo counter, score, beat-pulse indicator.
- **Results screen**: grade, accuracy %, notes collected, best-score comparison, instant retry.
- Settings: audio latency calibration screen (tap-to-the-beat test that stores an offset), difficulty (obstacle density multiplier), instant-fail toggle, quality presets.


## 6. Technical Requirements


- Target: **Android (primary)** + desktop (for development/testing). Stable 60 FPS on mid-range phones — use the **Mobile** or **Compatibility** renderer.
- Fully offline — zero network calls.
- Save data (scores, settings, analysis cache) in `user://` via JSON or `ConfigFile`.
- **Object pooling** for all obstacles, collectibles, track segments, and particles; no runtime allocation spikes during gameplay.
- Audio latency compensation: apply the user-calibrated offset to all beat-timing judgments.
- Handle edge cases:
  - Corrupt or unsupported files (graceful error, return to song select).
  - Very short songs (< 30 s) and silence-heavy tracks (minimum obstacle guarantees).
  - WAV vs MP3 vs OGG decoding differences.
  - App pause/resume and phone calls (pause audio + gameplay together, resync on resume).
  - Bluetooth headphone latency (larger calibration range).


## 7. Deliverables


1. Full Godot 4 project structure with every script fully commented.
2. Step-by-step explanation of the beat-detection algorithm and how beat data maps to 3D obstacle patterns.
3. Placeholder 3D assets (primitive meshes + emissive materials) so the game runs immediately with zero external assets.
4. Android export notes: required permissions, manifest changes, file-access approach, renderer settings.
5. A short testing checklist (sync accuracy, pooling, edge cases).


## Build Order


Start by scaffolding the project structure, then implement in this order — everything depends on accurate beat data and sync:


1. `audio_analyzer.gd` — offline analysis + caching
2. `conductor.gd` — master clock + beat signals
3. `track_builder.gd` + `level_generator.gd` — treadmill world + deterministic obstacle placement
4. `player_controller.gd` — lanes / jump / slide / collisions
5. UI screens, scoring, results, and polish (visualizers, particles, camera juice)


---


## Implementation Priorities


- Prioritize **runtime audio file loading on Android**, **beat detection**, and **audio/gameplay sync**.
- Implement the latency calibration screen early; rhythm games feel broken without it on mobile.

