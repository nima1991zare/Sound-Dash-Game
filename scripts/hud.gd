class_name Hud
extends CanvasLayer
## In-game HUD, built entirely in code from standard Controls:
##   * song progress bar (top)
##   * score (top-left), shields (top-right)
##   * combo counter (upper middle)
##   * judgment flash text ("PERFECT!", "OUCH!" ...)
##   * beat-pulse indicator (bottom center circle that pops on every beat)
##   * countdown text (3-2-1-GO)

var _progress: ProgressBar
var _score_label: Label
var _shields_label: Label
var _combo_label: Label
var _judgment_label: Label
var _pulse: Panel
var _countdown: Label

var _judgment_time := 0.0
var _pulse_scale := 1.0


func _ready() -> void:
	var root := Control.new()
	root.set_anchors_preset(Control.PRESET_FULL_RECT)
	root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(root)

	_progress = ProgressBar.new()
	_progress.min_value = 0.0
	_progress.max_value = 1.0
	_progress.show_percentage = false
	_progress.custom_minimum_size = Vector2(0, 10)
	_progress.set_anchors_preset(Control.PRESET_TOP_WIDE)
	_progress.offset_left = 8
	_progress.offset_right = -8
	_progress.offset_top = 8
	root.add_child(_progress)

	_score_label = _make_label(root, 28, HORIZONTAL_ALIGNMENT_LEFT)
	_score_label.set_anchors_preset(Control.PRESET_TOP_LEFT)
	_score_label.position = Vector2(16, 28)
	_score_label.text = "0"

	_shields_label = _make_label(root, 28, HORIZONTAL_ALIGNMENT_RIGHT)
	_shields_label.set_anchors_preset(Control.PRESET_TOP_RIGHT)
	_shields_label.offset_left = -220
	_shields_label.offset_top = 28
	_shields_label.offset_right = -16
	_shields_label.text = "< < <"

	_combo_label = _make_label(root, 42, HORIZONTAL_ALIGNMENT_CENTER)
	_combo_label.set_anchors_preset(Control.PRESET_CENTER_TOP)
	_combo_label.offset_top = 110
	_combo_label.offset_left = -200
	_combo_label.offset_right = 200
	_combo_label.modulate = Color(1, 0.9, 0.3)
	_combo_label.text = ""

	_judgment_label = _make_label(root, 34, HORIZONTAL_ALIGNMENT_CENTER)
	_judgment_label.set_anchors_preset(Control.PRESET_CENTER)
	_judgment_label.offset_top = -180
	_judgment_label.offset_bottom = -120
	_judgment_label.offset_left = -250
	_judgment_label.offset_right = 250
	_judgment_label.text = ""

	# Beat pulse: a circle made from a Panel with fully rounded corners.
	_pulse = Panel.new()
	var style := StyleBoxFlat.new()
	style.bg_color = Color(0.2, 0.95, 0.9, 0.65)
	style.set_corner_radius_all(40)
	_pulse.add_theme_stylebox_override("panel", style)
	_pulse.custom_minimum_size = Vector2(36, 36)
	_pulse.size = Vector2(36, 36)
	_pulse.set_anchors_preset(Control.PRESET_CENTER_BOTTOM)
	_pulse.position = Vector2(-18, -90)
	_pulse.pivot_offset = Vector2(18, 18)
	_pulse.mouse_filter = Control.MOUSE_FILTER_IGNORE
	root.add_child(_pulse)

	_countdown = _make_label(root, 110, HORIZONTAL_ALIGNMENT_CENTER)
	_countdown.set_anchors_preset(Control.PRESET_CENTER)
	_countdown.offset_left = -250
	_countdown.offset_right = 250
	_countdown.offset_top = -80
	_countdown.offset_bottom = 80
	_countdown.text = ""


func _process(delta: float) -> void:
	# Decay the beat pulse back to normal size.
	_pulse_scale = lerpf(_pulse_scale, 1.0, 8.0 * delta)
	_pulse.scale = Vector2.ONE * _pulse_scale

	# Fade out judgment text.
	if _judgment_time > 0.0:
		_judgment_time -= delta
		_judgment_label.modulate.a = clampf(_judgment_time / 0.3, 0.0, 1.0)


func set_score(score: int) -> void:
	_score_label.text = str(score)


func set_combo(combo: int) -> void:
	_combo_label.text = "x%d" % combo if combo >= 2 else ""


func set_shields(count: int) -> void:
	var s := ""
	for i in count:
		s += "< "
	_shields_label.text = s.strip_edges()


func set_progress(ratio: float) -> void:
	_progress.value = ratio


func pulse_beat() -> void:
	_pulse_scale = 1.7


func flash_judgment(text: String, color: Color) -> void:
	_judgment_label.text = text
	_judgment_label.modulate = color
	_judgment_time = 0.6


func show_countdown(text: String) -> void:
	_countdown.text = text


func _make_label(parent: Control, size: int, halign: int) -> Label:
	var l := Label.new()
	l.add_theme_font_size_override("font_size", size)
	l.horizontal_alignment = halign
	l.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.7))
	l.add_theme_constant_override("outline_size", 6)
	l.mouse_filter = Control.MOUSE_FILTER_IGNORE
	parent.add_child(l)
	return l
