extends Node

## Captures a real screenshot of Star Catcher mid-round.
##   Godot --path . res://tests/screenshot.tscn
## Writes res://docs/screenshot.png and quits.

const OUT := "res://docs/screenshot.png"

var game: StarGame = null
var _frames := 0
var _setup_done := false


func _ready() -> void:
	var packed := load("res://scenes/main.tscn")
	add_child(packed.instantiate())
	DirAccess.make_dir_recursive_absolute("res://docs")


func _process(_delta: float) -> void:
	game = get_node_or_null("Main/Game") as StarGame
	if game == null:
		push_error("scene node missing")
		get_tree().quit(1)
		return

	if not _setup_done:
		_setup_done = true
		game.backend_url = "http://127.0.0.1:9"
		game.reset_game(99)
		# Run the sim live for a few seconds so stars fill the field.
		for i in 240:
			game.paddle_x = 640.0 + sin(float(i) * 0.05) * 260.0
			game.step_game(1.0 / 60.0)
		game.score = 1250
		game.board_entries = [
			{"rank": 1, "name": "rina", "score": 3400, "detail": ""},
			{"rank": 2, "name": "tama", "score": 2100, "detail": ""},
			{"rank": 3, "name": "joko", "score": 900, "detail": ""},
		]
		game.sync_ui()
		game.queue_redraw()
		return

	_frames += 1
	if _frames < 12:
		return

	var img := get_viewport().get_texture().get_image()
	var err := img.save_png(OUT)
	if err != OK:
		push_error("could not save screenshot")
		get_tree().quit(1)
		return
	print("screenshot written: ", OUT, "  (", img.get_width(), "x", img.get_height(), ")")
	get_tree().quit(0)
