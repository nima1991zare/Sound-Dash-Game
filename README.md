# Sound Dash

A 3D music-driven auto-runner for **Godot 4.4+** (GDScript). Pick any MP3 / OGG / WAV
on your device; the game analyzes it offline and builds a deterministic three-lane
level from its beats, energy, and frequency bands. Fully offline, infinite content.

> **Requires Godot 4.4 or newer** — the offline decoder uses
> `AudioStreamPlayback.start()/mix_audio()`, which were exposed to scripting in 4.4
> (verified: they are missing in 4.3).

## Running it

1. Open the folder in Godot 4.4+ (import `project.godot`).
2. Press F5. Browse for a song, wait for the (cached-after-first-time) analysis,
   and play.
3. Desktop controls: `A/D` or `←/→` lanes, `Space/W/↑` jump, `S/↓` slide, `Esc` pause.
   Touch: swipe left/right/up/down; tap = jump. (Mouse emulates touch in the editor.)

## Project structure

```
res://
  scenes/          minimal scene roots (all content is built in code)
    main.tscn        entry point, routes between screens
    song_select.tscn analyzing.tscn  game.tscn  results.tscn  settings.tscn
    player.tscn      obstacle.tscn   collectible.tscn      (pooled)
  scripts/
    audio_analyzer.gd    offline decode + beat/onset/BPM detection + caching
    level_generator.gd   beat data -> deterministic 3D obstacle layout + speed map
    conductor.gd         master music clock & beat signals
    track_builder.gd     treadmill track segment pooling
    player_controller.gd lanes / jump / slide / swipe input
    obstacle.gd, collectible.gd, game.gd, hud.gd, UI screens...
    save_manager.gd      (autoload) scores, settings, analysis cache
  autoload/
    game_state.gd        current song, results, navigation
    audio_bus_manager.gd Music bus + spectrum analyzer (visuals only)
```

---

## How the beat detection works (audio_analyzer.gd)

1. **Runtime loading.** The file's raw bytes are turned into an
   `AudioStreamMP3` (`.data = bytes`), `AudioStreamOggVorbis`
   (`load_from_buffer`), or `AudioStreamWAV` (hand-written RIFF parser for
   PCM 8/16-bit and float32). Godot's import pipeline never sees the file, so
   any song on the device works.
2. **Offline decoding.** `stream.instantiate_playback()` + `mix_audio()`
   decode the song to PCM far faster than real time, spread across frames with
   a 10 ms budget so the "Analyzing track…" progress bar stays smooth.
3. **Band splitting.** Two one-pole low-pass filters split the mono signal
   into **bass (<200 Hz)**, **mid (200 Hz–4 kHz)**, **high (>4 kHz)**. Every
   512 samples the RMS of each band is stored → four energy envelopes at ~86 Hz.
4. **Onset detection (spectral-flux style).** Per band:
   `flux[i] = max(0, env[i] − env[i−1])`, compared against a rolling ±0.5 s
   average (prefix sums, O(1) per sample). A hop that exceeds `1.4 × average`,
   is a local maximum, and is ≥ 90 ms from the previous onset becomes an onset.
   Strength = flux normalized by the band's 95th percentile → weak/medium/strong.
5. **BPM.** Inter-onset intervals (bass+mid) are folded into 70–180 BPM and
   accumulated into a histogram; the strongest smoothed bin wins. The first
   strong onset anchors the beat grid used for the Conductor's `beat` signal.
6. **Energy profile.** Total + bass energy averaged into 0.5 s bins (0–1),
   used for speed scaling, rest zones, overhead-slide sections, and visuals.
7. **Caching.** The result (plain JSON) is stored in `user://analysis_cache/`
   keyed by the file's MD5 — replays and retries skip analysis entirely.

## How beat data maps to obstacles (level_generator.gd)

| Audio feature                   | Level element                                             |
|---------------------------------|-----------------------------------------------------------|
| Strong bass onset               | **Spike** in the player's projected lane → beat-timed jump |
| Bass/mid onset                  | **Wall** in the projected lane → forced lane change        |
| Mid onset (flavor)              | Wall in a *side* lane (density without trapping)           |
| Sustained bass (≥1 s loud)      | **Overhead bar** across all lanes → slide                  |
| High-frequency hit              | Arc of 3–6 **collectible notes**, beat-spaced, may sweep lanes |
| 3+ rapid onsets (<0.42 s apart) | **Zig-zag** chain of alternating walls                     |
| Quiet section (energy < 0.18)   | **Rest zone** — no obstacles                               |

Playability guarantees: a simulated "virtual lane" ensures a valid path always
exists; required actions are spaced by `0.45 s ÷ difficulty` (floor 0.3 s);
notes are never placed inside obstacles; silence-heavy/short tracks get
minimum beat-grid obstacles. The RNG is seeded from the file hash →
**same song = same level, every time**.

Forward speed is `base(BPM) × (0.75 + 0.55 × energy(t))`, and obstacle track
positions are the *integral* of that speed (a precomputed distance map), so
speed changes can never desync the level from the music.

## Sync model (conductor.gd)

```
song_time = get_playback_position()
          + AudioServer.get_time_since_last_mix()
          - AudioServer.get_output_latency()
          + user_calibration_offset
```

Never accumulated from `delta`; clamped monotonic. Everything — obstacle Z
positions, judgments, beat FX — is a pure function of `song_time`. The player
stays at the world origin and the world scrolls past (treadmill), so long
songs never hit floating-point precision issues.

---

## Android export notes

1. **Renderer:** already set to *Mobile*. On very low-end devices switch to
   *Compatibility* (Project Settings → Rendering → Renderer).
2. **Export preset (Project → Export → Android):**
   - Permissions: check **READ_MEDIA_AUDIO** (Android 13+) and
     **READ_EXTERNAL_STORAGE** (Android ≤12 fallback). No network permissions —
     the game is fully offline.
   - Orientation: **portrait** (already the project setting).
3. **Runtime permission:** the song-select screen calls
   `OS.request_permissions()` before opening the picker.
4. **File access:** Godot's `FileDialog` with `ACCESS_FILESYSTEM` +
   `use_native_dialog` can browse `/storage/emulated/0/Music` on most devices
   once permission is granted. For strict scoped-storage devices (or Play
   Store policy compliance) consider a Storage Access Framework plugin (e.g.
   "Godot Android File Picker") and hand the resulting local copy/URI path to
   `GameState.select_song()` — the rest of the pipeline is path-agnostic.
5. **Latency:** run the in-game calibration on every new audio device.
   Bluetooth headphones commonly need −100…−250 ms; the slider allows ±300 ms.
6. **App lifecycle:** `NOTIFICATION_APPLICATION_PAUSED` (home button, phone
   call) pauses music + gameplay together; the clock re-syncs from the stream
   position on resume.

## Testing checklist

- [ ] **Sync:** play a metronome-like track; obstacles should cross the player
      exactly on clicks. Re-test after calibration with wired + Bluetooth audio.
- [ ] **Determinism:** play the same file twice — identical level both times.
      Delete `user://analysis_cache/` and re-analyze — still identical.
- [ ] **Cache:** second play of a song must skip the analysis screen (~instant).
- [ ] **Pooling:** during gameplay, the remote scene tree node count stays
      constant (no spawns/frees); no GC hitches in the profiler.
- [ ] **Formats:** MP3, OGG, WAV (16-bit PCM, 8-bit, float32; mono + stereo).
- [ ] **Corrupt file:** rename a .txt to .mp3 → graceful error, back to song select.
- [ ] **Short song (<30 s) & silence-heavy track:** still generates obstacles.
- [ ] **Pause/resume:** Esc, window focus loss, (on device) home button and an
      incoming call — music and world freeze/resume together.
- [ ] **Fail & retry:** 3 hits ends the run; instant-fail toggle works; retry
      from results/pause skips re-analysis.
- [ ] **Scores:** best score + grade persist per song across restarts.
- [ ] **Performance:** stable 60 FPS on a mid-range phone; try quality "low"
      (glow/particles off) if not.

## Replacing the placeholder art

All geometry is primitive meshes created in code with emissive materials:
player capsule (`player_controller.gd:_build_visuals`), obstacles
(`obstacle.gd:setup`), notes (`collectible.gd`), track (`track_builder.gd`).
Swap any of them for imported models/AnimationPlayers without touching gameplay.

## Known limits / next steps

- Pure-GDScript decoding analyzes ~4-minute songs in a few seconds on desktop,
  longer on phones. If needed, port `_consume()` to C# or a GDExtension.
- BPM estimation is histogram-based; complex tempo-shifting tracks fall back
  to onset-driven (not grid-driven) placement, which still plays well.
- Android scoped storage may require a SAF plugin for non-Music folders.

---

### Built by Nima Zare

**Nima Zare** — Full-Stack Developer & Product Builder · Shiraz, Iran · remote worldwide

- Portfolio: [nimabuild.podu.dev](https://nimabuild.podu.dev/)
- GitHub: [@nima1991zare](https://github.com/nima1991zare)
- LinkedIn: [nima-zare-dev](https://www.linkedin.com/in/nima-zare-dev/)
- Email: nima1991zare@gmail.com
