class_name AudioAnalyzer
extends Node
## Offline audio analysis: decodes a user-supplied MP3/OGG/WAV to PCM,
## extracts per-band energy envelopes, detects onsets (beats), estimates BPM,
## and produces a compact, JSON-serializable analysis dictionary that the
## level generator turns into obstacles.
##
## HOW IT WORKS (step by step)
## ---------------------------------------------------------------------------
## 1. DECODE  - `AudioStream.instantiate_playback()` + `mix_audio()` (Godot
##    4.3+) decode the file to PCM frames at the AudioServer mix rate, fully
##    offline and much faster than real time. Decoding is spread across
##    frames with a millisecond budget so the "Analyzing..." UI stays fluid.
## 2. BANDS   - While decoding, two one-pole low-pass filters split the mono
##    signal into bass (< 200 Hz), mid (200 Hz - 4 kHz) and high (> 4 kHz).
##    Every HOP (512) samples we store the RMS of each band -> four energy
##    envelopes at ~86 Hz resolution.
## 3. ONSETS  - For each band we compute the positive energy flux
##    (flux[i] = max(0, env[i] - env[i-1])) and compare it against a rolling
##    local average. A hop that exceeds `avg * threshold` and is a local
##    maximum becomes an onset. Onset strength is the flux normalized by the
##    band's 95th percentile, classifying beats weak/medium/strong.
## 4. BPM     - Inter-onset intervals are folded into the 70-180 BPM range
##    and accumulated in a histogram; the strongest (smoothed) bin wins.
## 5. PROFILE - Total energy is averaged into 0.5 s bins (0..1 normalized).
##    The generator uses it for speed scaling, rest zones and sections.
## 6. CACHE   - The result is stored via SaveManager keyed by the file's MD5,
##    so replaying a song skips analysis entirely.
##
## RESULT SCHEMA (plain types only, safe for JSON):
## {
##   "version":     int,
##   "hash":        String,        # file MD5
##   "duration":    float,         # seconds
##   "bpm":         float,
##   "first_beat":  float,         # time of first strong onset (beat grid anchor)
##   "onsets":      [[t, strength, band], ...]   # band: 0=bass 1=mid 2=high
##   "energy":      [float, ...],  # total energy, one value per energy_step
##   "bass_energy": [float, ...],  # bass envelope at the same resolution
##   "energy_step": float,         # seconds per energy bin (0.5)
## }

signal progress_changed(ratio: float)          # 0..1 while decoding
signal analysis_finished(result: Dictionary)
signal analysis_failed(message: String)

## Bump when the schema or algorithm changes to invalidate old caches.
const ANALYSIS_VERSION := 1

const HOP := 512                    # samples per envelope value
const CHUNK_FRAMES := 4096          # frames decoded per mix_audio() call
const FRAME_BUDGET_MSEC := 10       # decoding time budget per rendered frame
const BASS_HZ := 200.0              # bass/mid split
const HIGH_HZ := 4000.0             # mid/high split
const ENERGY_STEP := 0.5            # seconds per energy-profile bin
const MIN_ONSET_GAP := 0.09         # seconds between onsets in one band
const ONSET_THRESHOLD := 1.4        # flux must exceed local average * this

var _stream: AudioStream = null
var _playback: AudioStreamPlayback = null
var _mix_rate := 44100.0
var _duration := 0.0
var _song_hash := ""
var _decoded_frames := 0
var _analyzing := false

# Band envelopes (one RMS value per HOP samples).
var _env_total := PackedFloat32Array()
var _env_bass := PackedFloat32Array()
var _env_mid := PackedFloat32Array()
var _env_high := PackedFloat32Array()

# One-pole low-pass filter states + coefficients (kept across chunks).
var _lp_bass := 0.0
var _lp_high := 0.0
var _coef_bass := 0.0
var _coef_high := 0.0

# Accumulators for the current hop window (sum of squares per band).
var _acc_total := 0.0
var _acc_bass := 0.0
var _acc_mid := 0.0
var _acc_high := 0.0
var _hop_fill := 0


# NOTE: processing stays enabled permanently and `_process` early-outs on
# `_analyzing`. This keeps the analyzer independent of _ready()/start()
# ordering (e.g. when started in the same frame the node is added).

# ============================================================== public API ==

## Begins analysis of an audio file. Emits `analysis_finished` (possibly on
## the next frame if the cache hits) or `analysis_failed`.
func start(path: String) -> void:
	if _analyzing:
		return

	if not FileAccess.file_exists(path):
		_fail("File not found:\n" + path)
		return

	# MD5 identifies the file content: cache key + deterministic level seed.
	_song_hash = FileAccess.get_md5(path)
	if _song_hash.is_empty():
		_fail("Could not read the file.")
		return

	# Cache hit -> skip analysis entirely.
	var cached: Dictionary = SaveManager.load_analysis(_song_hash)
	if cached.get("version", -1) == ANALYSIS_VERSION:
		call_deferred("_emit_finished", cached)
		return

	_stream = load_stream_from_path(path)
	if _stream == null:
		_fail("Unsupported or corrupt audio file.\nSupported formats: MP3, OGG, WAV.")
		return

	_duration = _stream.get_length()
	if _duration <= 0.5:
		_fail("Could not determine the song length (file may be corrupt).")
		return

	_playback = _stream.instantiate_playback()
	if _playback == null:
		_fail("Could not decode this audio file.")
		return
	_playback.start()

	# Filter coefficients for one-pole low-pass: y += a * (x - y)
	_mix_rate = AudioServer.get_mix_rate()
	_coef_bass = 1.0 - exp(-TAU * BASS_HZ / _mix_rate)
	_coef_high = 1.0 - exp(-TAU * HIGH_HZ / _mix_rate)

	_analyzing = true
	set_process(true)


func cancel() -> void:
	_analyzing = false
	set_process(false)
	if _playback != null:
		_playback.stop()
	_playback = null
	_stream = null


## True if the given file extension is playable by Sound Dash.
static func is_supported(path: String) -> bool:
	return path.get_extension().to_lower() in ["mp3", "ogg", "wav"]


## Builds an AudioStream at runtime from raw file bytes. This is required
## because Godot's import pipeline is not available for arbitrary user files
## (e.g. songs on an Android device).
static func load_stream_from_path(path: String) -> AudioStream:
	if not FileAccess.file_exists(path):
		return null
	var bytes := FileAccess.get_file_as_bytes(path)
	if bytes.is_empty():
		return null

	match path.get_extension().to_lower():
		"mp3":
			var mp3 := AudioStreamMP3.new()
			mp3.data = bytes
			# A corrupt MP3 yields a zero-length stream.
			if mp3.data.size() == 0 or mp3.get_length() <= 0.0:
				return null
			return mp3
		"ogg":
			# Returns null by itself if the buffer is not valid Vorbis.
			return AudioStreamOggVorbis.load_from_buffer(bytes)
		"wav":
			return _parse_wav(bytes)
	return null


# ============================================================ decode loop ==

func _process(_delta: float) -> void:
	if not _analyzing:
		return

	var start_ticks := Time.get_ticks_msec()

	# Decode chunks until the per-frame time budget runs out.
	while Time.get_ticks_msec() - start_ticks < FRAME_BUDGET_MSEC:
		var frames: PackedVector2Array = _playback.mix_audio(1.0, CHUNK_FRAMES)
		var decoded_time := float(_decoded_frames) / _mix_rate

		# End of stream: mix_audio returns nothing, playback stops, or we ran
		# past the reported duration (guards against streams that loop).
		if frames.is_empty() or not _playback.is_playing() \
				or decoded_time > _duration + 0.5:
			_finish_decoding()
			return

		_consume(frames)

	progress_changed.emit(clampf(
			float(_decoded_frames) / (_duration * _mix_rate), 0.0, 0.99))


## Feeds a chunk of stereo PCM through the band filters and hop accumulators.
func _consume(frames: PackedVector2Array) -> void:
	# Local copies of member vars: meaningfully faster in a hot GDScript loop.
	var lp_b := _lp_bass
	var lp_h := _lp_high
	var cb := _coef_bass
	var ch := _coef_high
	var acc_t := _acc_total
	var acc_b := _acc_bass
	var acc_m := _acc_mid
	var acc_h := _acc_high
	var fill := _hop_fill

	for f in frames:
		var x := (f.x + f.y) * 0.5          # mono mix
		lp_b += cb * (x - lp_b)             # bass  = low-pass @ 200 Hz
		lp_h += ch * (x - lp_h)             # lp4k  = low-pass @ 4 kHz
		var mid := lp_h - lp_b              # mid   = band 200 Hz .. 4 kHz
		var high := x - lp_h                # high  = everything above 4 kHz
		acc_t += x * x
		acc_b += lp_b * lp_b
		acc_m += mid * mid
		acc_h += high * high
		fill += 1
		if fill == HOP:
			_env_total.append(sqrt(acc_t / HOP))
			_env_bass.append(sqrt(acc_b / HOP))
			_env_mid.append(sqrt(acc_m / HOP))
			_env_high.append(sqrt(acc_h / HOP))
			acc_t = 0.0
			acc_b = 0.0
			acc_m = 0.0
			acc_h = 0.0
			fill = 0

	_lp_bass = lp_b
	_lp_high = lp_h
	_acc_total = acc_t
	_acc_bass = acc_b
	_acc_mid = acc_m
	_acc_high = acc_h
	_hop_fill = fill
	_decoded_frames += frames.size()


func _finish_decoding() -> void:
	_analyzing = false
	set_process(false)
	if _playback != null:
		_playback.stop()
	_playback = null

	if _env_total.size() < 20:
		_fail("The file decoded to almost no audio (corrupt or unsupported).")
		return

	progress_changed.emit(1.0)
	var result := _post_process()
	SaveManager.save_analysis(_song_hash, result)
	_emit_finished(result)


# =========================================================== post-process ==

## Turns the raw envelopes into onsets, BPM, and the energy profile.
func _post_process() -> Dictionary:
	var hop_time := HOP / _mix_rate
	var actual_duration := _env_total.size() * hop_time

	# --- Onset detection per band (bass=0, mid=1, high=2) ------------------
	var onsets: Array = []
	var bands: Array = [_env_bass, _env_mid, _env_high]
	for band_idx in 3:
		for o: Array in _detect_onsets(bands[band_idx], hop_time):
			onsets.append([o[0], o[1], band_idx])   # [time, strength, band]
	onsets.sort_custom(func(a, b): return a[0] < b[0])

	# --- BPM ----------------------------------------------------------------
	var bpm := _estimate_bpm(onsets)

	# --- Beat-grid anchor: the first strong onset ---------------------------
	var first_beat := 0.0
	for o: Array in onsets:
		if o[1] >= 0.5:
			first_beat = o[0]
			break

	# --- Energy profiles (0.5 s bins, normalized 0..1) -----------------------
	var energy := _profile(_env_total, hop_time)
	var bass_energy := _profile(_env_bass, hop_time)

	return {
		"version": ANALYSIS_VERSION,
		"hash": _song_hash,
		"duration": actual_duration,
		"bpm": bpm,
		"first_beat": first_beat,
		"onsets": onsets,
		"energy": energy,
		"bass_energy": bass_energy,
		"energy_step": ENERGY_STEP,
	}


## Energy-flux onset detection with an adaptive rolling threshold.
## Returns an Array of [time_seconds, strength_0_to_1].
func _detect_onsets(env: PackedFloat32Array, hop_time: float) -> Array:
	var n := env.size()
	if n < 8:
		return []

	# Positive flux: how much energy INCREASED since the previous hop.
	var flux := PackedFloat32Array()
	flux.resize(n)
	flux[0] = 0.0
	for i in range(1, n):
		flux[i] = maxf(0.0, env[i] - env[i - 1])

	# Prefix sums let us take a rolling average in O(1) per sample.
	var prefix := PackedFloat64Array()
	prefix.resize(n + 1)
	prefix[0] = 0.0
	for i in n:
		prefix[i + 1] = prefix[i] + flux[i]

	var half_window := int(0.5 / hop_time)          # +-0.5 s local context
	var norm := maxf(_percentile(flux, 0.95), 0.0001)  # strength normalizer
	var min_gap_hops := int(MIN_ONSET_GAP / hop_time)

	var out: Array = []
	var last_idx := -min_gap_hops
	for i in range(2, n - 2):
		var lo: int = maxi(0, i - half_window)
		var hi: int = mini(n, i + half_window)
		var local_avg: float = (prefix[hi] - prefix[lo]) / float(hi - lo)

		# Onset = clearly above local average, a local peak, not too close
		# to the previous onset.
		if flux[i] > local_avg * ONSET_THRESHOLD + 0.0015 \
				and flux[i] >= flux[i - 1] and flux[i] >= flux[i + 1] \
				and flux[i] >= flux[i - 2] and flux[i] >= flux[i + 2] \
				and i - last_idx >= min_gap_hops:
			last_idx = i
			out.append([i * hop_time, clampf(flux[i] / norm, 0.0, 1.0)])
	return out


## BPM from an inter-onset-interval histogram folded into 70..180 BPM.
func _estimate_bpm(onsets: Array) -> float:
	if onsets.size() < 8:
		return 120.0

	# Use bass + mid onsets (band 0/1); highs (hi-hats) are noisy for tempo.
	var times: Array = []
	for o: Array in onsets:
		if int(o[2]) <= 1:
			times.append(float(o[0]))
	if times.size() < 8:
		for o: Array in onsets:
			times.append(float(o[0]))
	times.sort()

	# Histogram of candidate BPMs (1-BPM bins from 70 to 180).
	var hist := PackedFloat32Array()
	hist.resize(111)

	for i in range(times.size() - 1):
		# Compare each onset with its next few neighbours to be robust to
		# missed beats.
		for j in range(i + 1, mini(i + 6, times.size())):
			var interval: float = times[j] - times[i]
			if interval < 0.2 or interval > 2.0:
				continue
			var bpm := 60.0 / interval
			while bpm < 70.0:
				bpm *= 2.0
			while bpm >= 180.0:
				bpm *= 0.5
			var bin := int(round(bpm)) - 70
			if bin >= 0 and bin < 111:
				hist[bin] += 1.0

	# Pick the strongest bin, smoothing with neighbours (+-1 BPM).
	var best_bin := 50   # 120 BPM fallback
	var best_val := -1.0
	for b in range(1, 110):
		var v := hist[b - 1] * 0.5 + hist[b] + hist[b + 1] * 0.5
		if v > best_val:
			best_val = v
			best_bin = b
	if best_val <= 2.0:
		return 120.0
	return float(best_bin + 70)


## Downsamples an envelope into ENERGY_STEP-second bins normalized to 0..1.
func _profile(env: PackedFloat32Array, hop_time: float) -> Array:
	var hops_per_bin := maxi(1, int(ENERGY_STEP / hop_time))
	var bins: Array = []
	var i := 0
	while i < env.size():
		var sum := 0.0
		var count := 0
		var j := i
		while j < mini(i + hops_per_bin, env.size()):
			sum += env[j]
			count += 1
			j += 1
		bins.append(sum / maxf(1.0, count))
		i += hops_per_bin

	# Normalize by the 95th percentile so one loud spike doesn't flatten
	# the whole profile.
	var packed := PackedFloat32Array(bins)
	var norm := maxf(_percentile(packed, 0.95), 0.0001)
	for k in bins.size():
		bins[k] = clampf(bins[k] / norm, 0.0, 1.0)
	return bins


func _percentile(values: PackedFloat32Array, p: float) -> float:
	if values.is_empty():
		return 0.0
	var sorted := values.duplicate()
	sorted.sort()
	return sorted[clampi(int(sorted.size() * p), 0, sorted.size() - 1)]


func _emit_finished(result: Dictionary) -> void:
	analysis_finished.emit(result)


func _fail(message: String) -> void:
	_analyzing = false
	set_process(false)
	analysis_failed.emit(message)


# ================================================================== WAV I/O ==

## Minimal RIFF/WAVE parser -> AudioStreamWAV. Handles the overwhelmingly
## common cases: PCM 8/16-bit and IEEE float32, mono or stereo.
static func _parse_wav(bytes: PackedByteArray) -> AudioStream:
	if bytes.size() < 44:
		return null
	if bytes.slice(0, 4).get_string_from_ascii() != "RIFF" \
			or bytes.slice(8, 12).get_string_from_ascii() != "WAVE":
		return null

	var format_tag := 0
	var channels := 0
	var sample_rate := 0
	var bits := 0
	var data_offset := -1
	var data_size := 0

	# Walk the RIFF chunks to find "fmt " and "data".
	var pos := 12
	while pos + 8 <= bytes.size():
		var chunk_id := bytes.slice(pos, pos + 4).get_string_from_ascii()
		var chunk_size := bytes.decode_u32(pos + 4)
		var body := pos + 8
		if chunk_id == "fmt " and body + 16 <= bytes.size():
			format_tag = bytes.decode_u16(body)
			channels = bytes.decode_u16(body + 2)
			sample_rate = bytes.decode_u32(body + 4)
			bits = bytes.decode_u16(body + 14)
		elif chunk_id == "data":
			data_offset = body
			data_size = mini(chunk_size, bytes.size() - body)
		pos = body + chunk_size + (chunk_size & 1)   # chunks are word-aligned

	if data_offset < 0 or channels < 1 or channels > 2 or sample_rate <= 0:
		return null
	# 0xFFFE = WAVE_FORMAT_EXTENSIBLE; assume PCM layout for 16-bit data.
	if not (format_tag in [1, 3, 0xFFFE]):
		return null

	var wav := AudioStreamWAV.new()
	wav.mix_rate = sample_rate
	wav.stereo = channels == 2
	wav.format = AudioStreamWAV.FORMAT_16_BITS

	if bits == 16 and format_tag != 3:
		wav.data = bytes.slice(data_offset, data_offset + data_size)
	elif bits == 8:
		# WAV 8-bit is unsigned; convert to signed 16-bit.
		var out := PackedByteArray()
		out.resize(data_size * 2)
		for i in data_size:
			var v := (bytes[data_offset + i] - 128) << 8
			out.encode_s16(i * 2, v)
		wav.data = out
	elif bits == 32 and format_tag == 3:
		# IEEE float32 -> signed 16-bit.
		var samples := data_size / 4
		var out := PackedByteArray()
		out.resize(samples * 2)
		for i in samples:
			var v := bytes.decode_float(data_offset + i * 4)
			out.encode_s16(i * 2, int(clampf(v, -1.0, 1.0) * 32767.0))
		wav.data = out
	else:
		return null

	if wav.get_length() <= 0.0:
		return null
	return wav
