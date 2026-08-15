extends Control
## Results screen: grade, score, accuracy, note count, best-score comparison,
## instant retry (which skips re-analysis because the stream + analysis +
## level all stay in GameState).

func _ready() -> void:
	var r: Dictionary = GameState.last_results
	set_anchors_preset(Control.PRESET_FULL_RECT)

	var bg := ColorRect.new()
	bg.color = Color(0.04, 0.04, 0.1)
	bg.set_anchors_preset(Control.PRESET_FULL_RECT)
	add_child(bg)

	var center := CenterContainer.new()
	center.set_anchors_preset(Control.PRESET_FULL_RECT)
	add_child(center)

	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 14)
	box.custom_minimum_size = Vector2(460, 0)
	center.add_child(box)

	var failed: bool = r.get("failed", false)

	var title := Label.new()
	title.text = "TRACK FAILED" if failed else "TRACK CLEAR!"
	title.add_theme_font_size_override("font_size", 44)
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	title.add_theme_color_override("font_color",
			Color(1, 0.35, 0.35) if failed else Color(0.3, 1, 0.8))
	box.add_child(title)

	var song := Label.new()
	song.text = GameState.song_name
	song.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	song.add_theme_color_override("font_color", Color(0.7, 0.7, 0.9))
	box.add_child(song)

	var grade := Label.new()
	grade.text = str(r.get("grade", "-"))
	grade.add_theme_font_size_override("font_size", 130)
	grade.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	grade.add_theme_color_override("font_color", _grade_color(str(r.get("grade", "-"))))
	box.add_child(grade)

	box.add_child(_stat("Score", str(int(r.get("score", 0)))
			+ ("   NEW BEST!" if r.get("new_best", false) else "")))
	box.add_child(_stat("Best", str(int(r.get("best", 0)))))
	box.add_child(_stat("Accuracy", "%d%%" % int(float(r.get("accuracy", 0.0)) * 100.0)))
	box.add_child(_stat("Notes", "%d / %d" % [int(r.get("notes_collected", 0)),
			int(r.get("notes_total", 0))]))
	box.add_child(_stat("Hits taken", str(int(r.get("hits", 0)))))

	var retry := Button.new()
	retry.text = "Retry (instant)"
	retry.custom_minimum_size = Vector2(0, 64)
	retry.pressed.connect(func(): GameState.goto_screen("game"))
	box.add_child(retry)

	var back := Button.new()
	back.text = "Song Select"
	back.custom_minimum_size = Vector2(0, 64)
	back.pressed.connect(func(): GameState.goto_screen("song_select"))
	box.add_child(back)


func _stat(label: String, value: String) -> Control:
	var row := HBoxContainer.new()
	var l := Label.new()
	l.text = label
	l.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	l.add_theme_color_override("font_color", Color(0.6, 0.6, 0.8))
	row.add_child(l)
	var v := Label.new()
	v.text = value
	v.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	row.add_child(v)
	return row


func _grade_color(grade: String) -> Color:
	match grade:
		"S": return Color(1.0, 0.9, 0.2)
		"A": return Color(0.3, 1.0, 0.5)
		"B": return Color(0.3, 0.8, 1.0)
		"C": return Color(0.9, 0.7, 0.4)
		"D": return Color(0.8, 0.5, 0.4)
		_: return Color(1.0, 0.35, 0.35)
