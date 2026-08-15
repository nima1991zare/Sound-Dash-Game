extends Node
## Autoload: GameState
##
## Holds everything about the "current run" so screens can hand data to each
## other without tight coupling:
##   - which song was picked (path / display name / content hash)
##   - the decoded AudioStream (kept alive so a retry never re-reads the file)
##   - the analysis result (beats, energy, bpm) so a retry never re-analyzes
##   - the generated level events
##   - the results of the last run (for the results screen)
##
## It also owns screen navigation: any script calls
## `GameState.goto_screen("song_select")` and main.gd swaps the visible scene.

signal navigate_requested(screen_name: String)

## Absolute path of the currently selected audio file.
var song_path: String = ""

## Display name of the song (file name without extension).
var song_name: String = ""

## MD5 of the audio file - used for the analysis cache, deterministic level
## seeding, and the per-song score table.
var song_hash: String = ""

## The decoded AudioStream (AudioStreamMP3 / OggVorbis / WAV). Kept in memory
## so restarting a run skips file loading entirely.
var stream: AudioStream = null

## Analysis result produced by AudioAnalyzer (see audio_analyzer.gd for the
## exact schema). Empty dictionary = nothing analyzed yet.
var analysis: Dictionary = {}

## Level events produced by LevelGenerator from the analysis.
var level_events: Array = []

## Results of the last finished/failed run, consumed by the results screen.
var last_results: Dictionary = {}


## Ask main.gd to switch to another screen ("song_select", "analyzing",
## "game", "results", "settings").
func goto_screen(screen_name: String) -> void:
	navigate_requested.emit(screen_name)


## Called from the song-select screen when the player picks a file.
## Only records the selection; loading/analysis happens on the analyzing screen.
func select_song(path: String) -> void:
	song_path = path
	song_name = path.get_file().get_basename()
	song_hash = ""          # filled in by the analyzing screen (needs file IO)
	stream = null
	analysis = {}
	level_events = []
	last_results = {}


## Deterministic level seed derived from the song file content hash.
## Same file => same seed => same level, every time.
func level_seed() -> int:
	return song_hash.hash()


## True when everything needed to (re)start a run is in memory.
func ready_to_play() -> bool:
	return stream != null and not analysis.is_empty() and not level_events.is_empty()
