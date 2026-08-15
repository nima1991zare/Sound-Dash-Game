extends Node
## Autoload: SaveManager
##
## Persists everything in user:// as JSON:
##   - settings (latency offset, difficulty, instant fail, quality preset)
##   - per-song high scores keyed by the song file's MD5 hash
##   - the offline analysis cache (one JSON file per song hash), so replaying
##     a song skips the "Analyzing track..." step entirely.
##
## Everything is fully offline; no network calls anywhere in the project.

const SAVE_PATH := "user://save.json"
const CACHE_DIR := "user://analysis_cache"

## Default settings. `latency_offset` is in seconds and is ADDED to the song
## clock (see conductor.gd); negative values judge earlier (typical for
## Bluetooth headphones the value ends up around -0.1 .. -0.25).
const DEFAULT_SETTINGS := {
	"latency_offset": 0.0,   # seconds, from the calibration screen
	"difficulty": 1.0,       # obstacle density multiplier (0.5 .. 1.5)
	"instant_fail": false,   # true = one hit ends the run
	"quality": "medium",     # "low" | "medium" | "high"
}

var _data: Dictionary = {
	"settings": {},
	"scores": {},            # hash -> {name, path, duration, best_score, grade, last_played}
}


func _ready() -> void:
	DirAccess.make_dir_recursive_absolute(CACHE_DIR)
	_load()


# ---------------------------------------------------------------- settings --

func get_setting(key: String) -> Variant:
	var settings: Dictionary = _data.get("settings", {})
	return settings.get(key, DEFAULT_SETTINGS.get(key))


func set_setting(key: String, value: Variant) -> void:
	var settings: Dictionary = _data.get("settings", {})
	settings[key] = value
	_data["settings"] = settings
	_save()


# ------------------------------------------------------------------ scores --

## All known played songs (for the song-select "recently played" list),
## sorted by most recently played.
func get_all_scores() -> Array:
	var out: Array = []
	var scores: Dictionary = _data.get("scores", {})
	for h: String in scores:
		var entry: Dictionary = (scores[h] as Dictionary).duplicate()
		entry["hash"] = h
		out.append(entry)
	out.sort_custom(func(a, b): return a.get("last_played", 0) > b.get("last_played", 0))
	return out


func get_score(song_hash: String) -> Dictionary:
	var scores: Dictionary = _data.get("scores", {})
	return scores.get(song_hash, {})


## Records a finished run. Returns true if this is a new personal best.
func record_score(song_hash: String, song_name: String, path: String,
		duration: float, score: int, grade: String) -> bool:
	var scores: Dictionary = _data.get("scores", {})
	var entry: Dictionary = scores.get(song_hash, {})
	var previous_best: int = entry.get("best_score", 0)
	var is_new_best := score > previous_best

	entry["name"] = song_name
	entry["path"] = path
	entry["duration"] = duration
	entry["last_played"] = Time.get_unix_time_from_system()
	if is_new_best:
		entry["best_score"] = score
		entry["grade"] = grade

	scores[song_hash] = entry
	_data["scores"] = scores
	_save()
	return is_new_best


# ---------------------------------------------------------- analysis cache --

func _cache_path(song_hash: String) -> String:
	return CACHE_DIR + "/" + song_hash + ".json"


## Returns the cached analysis for a song hash, or an empty Dictionary.
func load_analysis(song_hash: String) -> Dictionary:
	var path := _cache_path(song_hash)
	if not FileAccess.file_exists(path):
		return {}
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return {}
	var parsed: Variant = JSON.parse_string(f.get_as_text())
	if parsed is Dictionary:
		return parsed
	return {}


func save_analysis(song_hash: String, analysis: Dictionary) -> void:
	var f := FileAccess.open(_cache_path(song_hash), FileAccess.WRITE)
	if f != null:
		f.store_string(JSON.stringify(analysis))


## Wipes the analysis cache (exposed in settings for troubleshooting).
func clear_analysis_cache() -> void:
	var dir := DirAccess.open(CACHE_DIR)
	if dir == null:
		return
	for file in dir.get_files():
		dir.remove(file)


# --------------------------------------------------------------- load/save --

func _load() -> void:
	if not FileAccess.file_exists(SAVE_PATH):
		return
	var f := FileAccess.open(SAVE_PATH, FileAccess.READ)
	if f == null:
		return
	var parsed: Variant = JSON.parse_string(f.get_as_text())
	if parsed is Dictionary:
		_data = parsed


func _save() -> void:
	var f := FileAccess.open(SAVE_PATH, FileAccess.WRITE)
	if f != null:
		f.store_string(JSON.stringify(_data))
