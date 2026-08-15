extends Control
## Settings screen:
##   * audio latency calibration (tap-to-the-beat test -> stored offset)
##   * manual latency fine-tune slider
##   * difficulty (obstacle density), instant-fail toggle, quality preset
##   * analysis-cache wipe
##
## HOW CALIBRATION WORKS
## A metronome click loops every CLICK_PERIOD seconds. On every tap we read
## the true audio clock (same formula as the Conductor) and fold it into
## [-period/2, +period/2] around the nearest click. The median tap error is
## how "late" the player experiences the audio vs. the reported stream time
## (device output latency beyond what Godot reports + human/touch latency).
## We store its negation: the Conductor ADDS it to the clock so judgments
## line up with what the player actually hears. Bluetooth headphones easily
## need -100..-250 ms, hence the wide slider range.

const CLICK_PERIOD := 0.6           # 100 BPM metronome
const TAPS_NEEDED := 8

var _latency_slider: HSlider
var _latency_value: Label
var _difficulty_slider: HSlider
var _difficulty_value: Label
var _instant_fail: CheckButton
var _quality: OptionButton

var _cal_player: AudioStreamPlayer
var _cal_button: Button
var _cal_status: Label
var _cal_errors: Array[float] = []
var _calibrating := false


func _ready() -> void:
	_build_ui()


func _build_ui() -> void:
	set_anchors_preset(Control.PRESET_FULL_RECT)

	var bg := ColorRect.new()
	bg.color = Color(0.04, 0.04, 0.1)
	bg.set_anchors_preset(Control.PRESET_FULL_RECT)
	add_child(bg)

	var margin := MarginContainer.new()
	margin.set_anchors_preset(Control.PRESET_FULL_RECT)
	for side in ["margin_left", "margin_right", "margin_top", "margin_bottom"]:
		margin.add_theme_constant_override(side, 28)
	add_child(margin)

	var scroll := ScrollContainer.new()
	margin.add_child(scroll)

	var box := VBoxContainer.new()
	box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	box.add_theme_constant_override("separation", 18)
	scroll.add_child(box)

	var title := Label.new()
	title.text = "SETTINGS"
	title.add_theme_font_size_override("font_size", 44)
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	box.add_child(title)

	# ---------------------------------------------------------- calibration
	box.add_child(_section("Latency calibration"))

	_cal_status = Label.new()
	_cal_status.text = "Tap along with the click to measure your device's audio delay."
	_cal_status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	box.add_child(_cal_status)

	_cal_button = Button.new()
	_cal_button.text = "Start calibration"
	_cal_button.custom_minimum_size = Vector2(0, 96)
	_cal_button.button_down.connect(_on_cal_button_down)   # button_down = lowest input latency
	box.add_child(_cal_button)

	# ------------------------------------------------------- manual latency
	var latency_ms := int(float(SaveManager.get_setting("latency_offset")) * 1000.0)
	_latency_value = Label.new()
	box.add_child(_section("Latency offset (fine-tune)"))
	_latency_slider = HSlider.new()
	_latency_slider.min_value = -300
	_latency_slider.max_value = 300
	_latency_slider.step = 5
	_latency_slider.value = latency_ms
	_latency_slider.custom_minimum_size = Vector2(0, 40)
	_latency_slider.value_changed.connect(_on_latency_changed)
	box.add_child(_latency_slider)
	_latency_value.text = "%d ms" % latency_ms
	box.add_child(_latency_value)

	# ----------------------------------------------------------- difficulty
	box.add_child(_section("Difficulty (obstacle density)"))
	_difficulty_slider = HSlider.new()
	_difficulty_slider.min_value = 0.5
	_difficulty_slider.max_value = 1.5
	_difficulty_slider.step = 0.05
	_difficulty_slider.value = float(SaveManager.get_setting("difficulty"))
	_difficulty_slider.custom_minimum_size = Vector2(0, 40)
	_difficulty_slider.value_changed.connect(func(v: float):
		SaveManager.set_setting("difficulty", v)
		_difficulty_value.text = "x%.2f  (applies to newly generated levels)" % v)
	box.add_child(_difficulty_slider)
	_difficulty_value = Label.new()
	_difficulty_value.text = "x%.2f" % float(SaveManager.get_setting("difficulty"))
	box.add_child(_difficulty_value)

	# ---------------------------------------------------------------- misc
	_instant_fail = CheckButton.new()
	_instant_fail.text = "Instant fail (one hit ends the run)"
	_instant_fail.button_pressed = bool(SaveManager.get_setting("instant_fail"))
	_instant_fail.toggled.connect(func(on: bool): SaveManager.set_setting("instant_fail", on))
	box.add_child(_instant_fail)

	box.add_child(_section("Quality preset"))
	_quality = OptionButton.new()
	for q in ["low", "medium", "high"]:
		_quality.add_item(q)
	_quality.select(["low", "medium", "high"].find(str(SaveManager.get_setting("quality"))))
	_quality.item_selected.connect(func(i: int):
		SaveManager.set_setting("quality", ["low", "medium", "high"][i]))
	box.add_child(_quality)

	var clear_cache := Button.new()
	clear_cache.text = "Clear analysis cache"
	clear_cache.custom_minimum_size = Vector2(0, 56)
	clear_cache.pressed.connect(func():
		SaveManager.clear_analysis_cache()
		clear_cache.text = "Analysis cache cleared")
	box.add_child(clear_cache)

	var back := Button.new()
	back.text = "Back"
	back.custom_minimum_size = Vector2(0, 64)
	back.pressed.connect(func():
		_stop_calibration()
		GameState.goto_screen("song_select"))
	box.add_child(back)


func _section(text: String) -> Label:
	var l := Label.new()
	l.text = text
	l.add_theme_font_size_override("font_size", 24)
	l.add_theme_color_override("font_color", Color(0.4, 0.9, 0.9))
	return l


# ============================================================= calibration ==

func _on_cal_button_down() -> void:
	if not _calibrating:
		_start_calibration()
	else:
		_register_tap()


func _start_calibration() -> void:
	_cal_errors.clear()
	_calibrating = true
	_cal_button.text = "TAP HERE ON EVERY CLICK"
	_cal_status.text = "Listen... tap %d times on the click." % TAPS_NEEDED

	_cal_player = AudioStreamPlayer.new()
	_cal_player.stream = _build_click_stream()
	_cal_player.bus = AudioBusManager.MUSIC_BUS
	add_child(_cal_player)
	_cal_player.play()


func _register_tap() -> void:
	# Same clock formula the Conductor uses in-game.
	var pos := _cal_player.get_playback_position() \
			+ AudioServer.get_time_since_last_mix() \
			- AudioServer.get_output_latency()
	# Fold onto the nearest click: error in [-period/2, +period/2].
	var err := fposmod(pos, CLICK_PERIOD)
	if err > CLICK_PERIOD * 0.5:
		err -= CLICK_PERIOD
	_cal_errors.append(err)

	_cal_status.text = "Tap %d/%d   (this tap: %+d ms)" % [
			_cal_errors.size(), TAPS_NEEDED, int(err * 1000.0)]

	if _cal_errors.size() >= TAPS_NEEDED:
		_finish_calibration()


func _finish_calibration() -> void:
	# Median is robust against one badly mistimed tap.
	_cal_errors.sort()
	var median: float = _cal_errors[_cal_errors.size() / 2]
	var offset := clampf(-median, -0.35, 0.35)

	SaveManager.set_setting("latency_offset", offset)
	_latency_slider.set_value_no_signal(offset * 1000.0)
	_latency_value.text = "%d ms" % int(offset * 1000.0)
	_cal_status.text = "Done! Offset saved: %+d ms." % int(offset * 1000.0)
	_stop_calibration()


func _stop_calibration() -> void:
	_calibrating = false
	_cal_button.text = "Start calibration"
	if _cal_player != null:
		_cal_player.queue_free()
		_cal_player = null


func _on_latency_changed(value_ms: float) -> void:
	SaveManager.set_setting("latency_offset", value_ms / 1000.0)
	_latency_value.text = "%d ms" % int(value_ms)


## Builds a short looping metronome: a 1 kHz click at the start of every
## CLICK_PERIOD-second loop, generated in code (no external assets).
func _build_click_stream() -> AudioStreamWAV:
	var rate := 44100
	var total := int(CLICK_PERIOD * rate)
	var click_len := 1200                      # ~27 ms click

	var data := PackedByteArray()
	data.resize(total * 2)                     # 16-bit mono
	for i in click_len:
		var envelope := exp(-6.0 * float(i) / click_len)
		var sample := sin(TAU * 1000.0 * i / rate) * envelope * 0.8
		data.encode_s16(i * 2, int(sample * 32767.0))
	# (rest of the buffer stays silent zeros)

	var wav := AudioStreamWAV.new()
	wav.format = AudioStreamWAV.FORMAT_16_BITS
	wav.mix_rate = rate
	wav.stereo = false
	wav.data = data
	wav.loop_mode = AudioStreamWAV.LOOP_FORWARD
	wav.loop_begin = 0
	wav.loop_end = total
	return wav
