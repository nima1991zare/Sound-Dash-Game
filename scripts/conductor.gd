class_name Conductor
extends Node
## The master music clock. Everything in a run (obstacle positions, beat
## effects, judgments) is a function of `song_time`, which is derived from
## the ACTUAL audio hardware position - never from accumulated delta - so
## gameplay stays perfectly locked to the music:
##
##   song_time = get_playback_position()            # last mixed chunk start
##             + AudioServer.get_time_since_last_mix()  # time within chunk
##             - AudioServer.get_output_latency()       # driver/hw latency
##             + user calibration offset                # from settings
##
## The raw value can jitter or briefly step backwards between mix chunks, so
## we clamp it to be monotonic while playing.

signal beat(index: int)      # fired once per beat of the estimated BPM grid
signal song_finished         # fired when the stream reaches its end

var music_player: AudioStreamPlayer = null

## Current song time in seconds (monotonic while playing).
var song_time := 0.0

## Playback state (true between start() and the song finishing).
var playing := false

var bpm := 120.0
var first_beat := 0.0        # beat-grid anchor from the analysis
var duration := 0.0

var _calibration := 0.0
var _last_beat := -1
var _started := false


## Creates the AudioStreamPlayer on the Music bus and reads timing data from
## the analysis dictionary. Call once before start().
func setup(stream: AudioStream, analysis: Dictionary) -> void:
	music_player = AudioStreamPlayer.new()
	music_player.stream = stream
	music_player.bus = AudioBusManager.MUSIC_BUS
	add_child(music_player)

	bpm = float(analysis.get("bpm", 120.0))
	first_beat = float(analysis.get("first_beat", 0.0))
	duration = float(analysis.get("duration", stream.get_length()))
	_calibration = float(SaveManager.get_setting("latency_offset"))


func start() -> void:
	song_time = 0.0
	_last_beat = -1
	_started = true
	playing = true
	music_player.play()


func stop() -> void:
	_started = false
	playing = false
	if music_player != null:
		music_player.stop()


## Pauses/resumes the audio together with gameplay. The clock resynchronizes
## automatically on resume because it is derived from the stream position.
func set_music_paused(paused: bool) -> void:
	if music_player != null:
		music_player.stream_paused = paused


## Seconds per beat of the estimated grid.
func beat_length() -> float:
	return 60.0 / maxf(bpm, 1.0)


## Phase 0..1 within the current beat (for pulsing visuals).
func beat_phase() -> float:
	if song_time < first_beat:
		return 0.0
	return fposmod(song_time - first_beat, beat_length()) / beat_length()


func progress() -> float:
	if duration <= 0.0:
		return 0.0
	return clampf(song_time / duration, 0.0, 1.0)


func _process(_delta: float) -> void:
	if not _started:
		return

	if music_player.playing and not music_player.stream_paused:
		# The one true clock (see class docs). Never accumulate delta.
		var raw := music_player.get_playback_position() \
				+ AudioServer.get_time_since_last_mix() \
				- AudioServer.get_output_latency() \
				+ _calibration
		# Monotonic clamp: raw can jitter backwards a few ms between mixes.
		if raw > song_time:
			song_time = raw

		# Emit beat signals whenever we cross a beat-grid boundary.
		if song_time >= first_beat:
			var idx := int(floor((song_time - first_beat) / beat_length()))
			while _last_beat < idx:
				_last_beat += 1
				beat.emit(_last_beat)
	elif not music_player.stream_paused:
		# The stream stopped by itself -> song is over.
		_started = false
		playing = false
		song_finished.emit()
