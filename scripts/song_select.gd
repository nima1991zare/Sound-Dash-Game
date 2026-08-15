extends Control
## Song select screen:
##   * "Browse..." opens a file picker (native where supported).
##   * Previously played songs are listed with best score + grade and can be
##     replayed with one tap (analysis comes straight from the cache).
##
## ANDROID NOTE: file access needs runtime permissions. We call
## OS.request_permissions() before opening the dialog; the export preset must
## declare READ_MEDIA_AUDIO (Android 13+) and/or READ_EXTERNAL_STORAGE
## (Android 12 and below). See README.md for the full export checklist.

var _dialog: FileDialog
var _list: VBoxContainer


func _ready() -> void:
	_build_ui()
	_populate_recent()


func _build_ui() -> void:
	set_anchors_preset(Control.PRESET_FULL_RECT)

	var bg := ColorRect.new()
	bg.color = Color(0.04, 0.04, 0.1)
	bg.set_anchors_preset(Control.PRESET_FULL_RECT)
	add_child(bg)

	var margin := MarginContainer.new()
	margin.set_anchors_preset(Control.PRESET_FULL_RECT)
	margin.add_theme_constant_override("margin_left", 24)
	margin.add_theme_constant_override("margin_right", 24)
	margin.add_theme_constant_override("margin_top", 32)
	margin.add_theme_constant_override("margin_bottom", 24)
	add_child(margin)

	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 16)
	margin.add_child(box)

	var title := Label.new()
	title.text = "SOUND DASH"
	title.add_theme_font_size_override("font_size", 56)
	title.add_theme_color_override("font_color", Color(0.3, 1.0, 0.95))
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	box.add_child(title)

	var subtitle := Label.new()
	subtitle.text = "Every song on your device is a level."
	subtitle.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	subtitle.add_theme_color_override("font_color", Color(0.7, 0.7, 0.9))
	box.add_child(subtitle)

	var browse := Button.new()
	browse.text = "Browse for a song...   (MP3 / OGG / WAV)"
	browse.custom_minimum_size = Vector2(0, 72)
	browse.pressed.connect(_on_browse)
	box.add_child(browse)

	var recent_label := Label.new()
	recent_label.text = "Previously played"
	recent_label.add_theme_font_size_override("font_size", 24)
	box.add_child(recent_label)

	var scroll := ScrollContainer.new()
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	box.add_child(scroll)

	_list = VBoxContainer.new()
	_list.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_list.add_theme_constant_override("separation", 8)
	scroll.add_child(_list)

	var settings := Button.new()
	settings.text = "Settings & Latency Calibration"
	settings.custom_minimum_size = Vector2(0, 56)
	settings.pressed.connect(func(): GameState.goto_screen("settings"))
	box.add_child(settings)

	# File picker. `use_native_dialog` gives the OS picker where supported
	# and quietly falls back to Godot's own dialog elsewhere.
	_dialog = FileDialog.new()
	_dialog.access = FileDialog.ACCESS_FILESYSTEM
	_dialog.file_mode = FileDialog.FILE_MODE_OPEN_FILE
	_dialog.filters = PackedStringArray([
		"*.mp3 ; MP3 audio", "*.ogg ; Ogg Vorbis audio", "*.wav ; WAV audio"])
	_dialog.use_native_dialog = true
	_dialog.title = "Pick a song"
	_dialog.min_size = Vector2i(600, 800)
	_dialog.file_selected.connect(_on_file_selected)
	add_child(_dialog)


func _populate_recent() -> void:
	for child in _list.get_children():
		child.queue_free()

	var scores: Array = SaveManager.get_all_scores()
	if scores.is_empty():
		var empty := Label.new()
		empty.text = "No songs yet - browse for one above!"
		empty.add_theme_color_override("font_color", Color(0.5, 0.5, 0.6))
		_list.add_child(empty)
		return

	for entry: Dictionary in scores:
		var b := Button.new()
		var mins := int(entry.get("duration", 0.0)) / 60
		var secs := int(entry.get("duration", 0.0)) % 60
		b.text = "%s\n%d:%02d   best %s   [%s]" % [
			entry.get("name", "?"), mins, secs,
			str(int(entry.get("best_score", 0))), entry.get("grade", "-")]
		b.custom_minimum_size = Vector2(0, 76)
		b.alignment = HORIZONTAL_ALIGNMENT_LEFT
		b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		var path := str(entry.get("path", ""))
		b.pressed.connect(_on_file_selected.bind(path))
		_list.add_child(b)


func _on_browse() -> void:
	# Android: prompt for the storage/audio permissions declared in the
	# export preset. A no-op on desktop.
	if OS.get_name() == "Android":
		OS.request_permissions()
		# Start browsing somewhere sensible on a phone.
		_dialog.current_dir = "/storage/emulated/0/Music"
	_dialog.popup_centered_ratio(0.9)


func _on_file_selected(path: String) -> void:
	if path.is_empty() or not FileAccess.file_exists(path):
		_show_error("That file is missing or unreadable:\n" + path)
		return
	if not AudioAnalyzer.is_supported(path):
		_show_error("Unsupported format. Please pick an MP3, OGG or WAV file.")
		return
	GameState.select_song(path)
	GameState.goto_screen("analyzing")


func _show_error(message: String) -> void:
	var dlg := AcceptDialog.new()
	dlg.dialog_text = message
	dlg.title = "Cannot open song"
	add_child(dlg)
	dlg.popup_centered()
