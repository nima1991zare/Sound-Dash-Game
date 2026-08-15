extends Node
## Entry point. Routes between screens: song_select -> analyzing -> game ->
## results (-> retry / back), plus settings. Screens are full scenes that get
## swapped in/out; shared state travels through the GameState autoload.

const SCREENS := {
	"song_select": "res://scenes/song_select.tscn",
	"analyzing": "res://scenes/analyzing.tscn",
	"game": "res://scenes/game.tscn",
	"results": "res://scenes/results.tscn",
	"settings": "res://scenes/settings.tscn",
}

var _current: Node = null


func _ready() -> void:
	GameState.navigate_requested.connect(_on_navigate)
	_on_navigate("song_select")


func _on_navigate(screen_name: String) -> void:
	if not SCREENS.has(screen_name):
		push_error("Unknown screen: " + screen_name)
		return

	# Leaving a paused game must never leave the whole tree paused.
	get_tree().paused = false

	if _current != null:
		_current.queue_free()

	var packed: PackedScene = load(SCREENS[screen_name])
	_current = packed.instantiate()
	add_child(_current)
