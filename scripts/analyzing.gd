extends Control
## "Analyzing track..." screen. Runs the offline AudioAnalyzer with a
## progress bar, then generates the level and jumps into the game.
## If the analysis is already cached this screen flashes by in one frame.

var _analyzer: AudioAnalyzer
var _bar: ProgressBar
var _status: Label


func _ready() -> void:
	_build_ui()

	_analyzer = AudioAnalyzer.new()
	add_child(_analyzer)
	_analyzer.progress_changed.connect(_on_progress)
	_analyzer.analysis_finished.connect(_on_finished)
	_analyzer.analysis_failed.connect(_on_failed)
	_analyzer.start(GameState.song_path)


func _build_ui() -> void:
	set_anchors_preset(Control.PRESET_FULL_RECT)

	var bg := ColorRect.new()
	bg.color = Color(0.04, 0.04, 0.1)
	bg.set_anchors_preset(Control.PRESET_FULL_RECT)
	add_child(bg)

	var center := CenterContainer.new()
	center.set_anchors_preset(Control.PRESET_FULL_RECT)
	add_child(center)

	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 20)
	box.custom_minimum_size = Vector2(480, 0)
	center.add_child(box)

	var title := Label.new()
	title.text = "Analyzing track..."
	title.add_theme_font_size_override("font_size", 40)
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	box.add_child(title)

	_status = Label.new()
	_status.text = GameState.song_name
	_status.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_status.add_theme_color_override("font_color", Color(0.7, 0.7, 0.9))
	box.add_child(_status)

	_bar = ProgressBar.new()
	_bar.min_value = 0.0
	_bar.max_value = 1.0
	_bar.custom_minimum_size = Vector2(0, 28)
	box.add_child(_bar)

	var tip := Label.new()
	tip.text = "Finding beats, BPM and energy...\nResults are cached: next time is instant."
	tip.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	tip.add_theme_color_override("font_color", Color(0.5, 0.5, 0.65))
	box.add_child(tip)

	var cancel := Button.new()
	cancel.text = "Cancel"
	cancel.custom_minimum_size = Vector2(0, 56)
	cancel.pressed.connect(_on_cancel)
	box.add_child(cancel)


func _on_progress(ratio: float) -> void:
	_bar.value = ratio
	if ratio >= 0.99:
		_status.text = "Building the level..."


func _on_finished(result: Dictionary) -> void:
	GameState.analysis = result
	GameState.song_hash = str(result.get("hash", ""))

	# Decode the playable stream (kept in GameState so retries are instant).
	GameState.stream = AudioAnalyzer.load_stream_from_path(GameState.song_path)
	if GameState.stream == null:
		_on_failed("The file could not be decoded for playback.")
		return

	# Warn (in output only) about very short tracks; the generator's minimum
	# content guarantee keeps them playable anyway.
	if float(result.get("duration", 0.0)) < 30.0:
		print("Sound Dash: short track (<30 s) - minimum obstacle rules apply.")

	# Deterministic level: seeded by the file hash -> same song, same level.
	GameState.level_events = LevelGenerator.generate(
			result,
			float(SaveManager.get_setting("difficulty")),
			GameState.level_seed())

	GameState.goto_screen("game")


func _on_failed(message: String) -> void:
	var dlg := AcceptDialog.new()
	dlg.dialog_text = message
	dlg.title = "Analysis failed"
	add_child(dlg)
	dlg.confirmed.connect(func(): GameState.goto_screen("song_select"))
	dlg.canceled.connect(func(): GameState.goto_screen("song_select"))
	dlg.popup_centered()


func _on_cancel() -> void:
	_analyzer.cancel()
	GameState.goto_screen("song_select")
