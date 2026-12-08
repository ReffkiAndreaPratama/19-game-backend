extends Node

## Headless smoke test for Star Catcher (game logic + offline queue).
##   Godot --headless --path . res://tests/smoke.tscn

var failures: Array[String] = []
var checks := 0
var game: StarGame = null
var ui: StarUI = null
var _phase := 0
var _proc_before := 0
var _draw_before := 0


func _ready() -> void:
	var packed := load("res://scenes/main.tscn")
	if packed == null:
		_fail("could not load main.tscn")
		_phase = 99
		_finish()
		return
	add_child(packed.instantiate())


func _process(_delta: float) -> void:
	match _phase:
		0:
			_boot()
		1:
			_phase = 3
			_check(game.process_count > _proc_before, "process loop runs (%d -> %d)" % [_proc_before, game.process_count])
			_check(game.draw_count > _draw_before, "game repaints every frame (%d -> %d)" % [_draw_before, game.draw_count])
			_finish()
		3, 99:
			return


func _boot() -> void:
	game = get_node_or_null("Main/Game") as StarGame
	ui = get_node_or_null("Main/UI") as StarUI
	if game == null or ui == null:
		_phase = 99
		_fail("scene nodes missing")
		_finish()
		return

	_check(ui.game == game, "UI wired to game")
	game.backend_url = "http://127.0.0.1:9"  # discard port: guaranteed offline

	_test_deterministic_spawns()
	_test_catch_and_miss()
	_test_round_finish_queues_pending()
	_test_offline_submit_path()
	_test_board_rendering()

	_proc_before = game.process_count
	_draw_before = game.draw_count
	_phase = 1


func _test_deterministic_spawns() -> void:
	game.reset_game(7)
	for i in 180:
		game.step_game(1.0 / 60.0)
	var first_count := game.stars.size()
	var first_score := game.score
	var first_pos := Vector2.ZERO
	if not game.stars.is_empty():
		first_pos = game.stars[0]["pos"]
	game.reset_game(7)
	for i in 180:
		game.step_game(1.0 / 60.0)
	_check(game.stars.size() == first_count, "same seed, same star count (%d)" % first_count)
	_check(game.score == first_score, "same seed, same score (%d)" % first_score)
	if first_count > 0:
		_check(game.stars[0]["pos"] == first_pos, "same seed, same star positions (%s)" % str(first_pos))


func _place_star(x: float, y: float, vy: float, kind: int) -> void:
	game.stars.append({"pos": Vector2(x, y), "vy": vy, "kind": kind, "rot": 0.0, "spin": 0.0})


func _test_catch_and_miss() -> void:
	game.reset_game(11)
	game.stars.clear()
	game.spawn_timer = 99.0
	game.paddle_x = 640.0
	_place_star(640.0, StarGame.BASKET_Y - 30.0, 240.0, 1)
	for i in 20:
		game.step_game(1.0 / 60.0)
	_check(game.caught == 1, "gold star caught (%d)" % game.caught)
	_check(game.score == 30, "gold star worth 30 (%d)" % game.score)

	_place_star(60.0, StarGame.BASKET_Y - 10.0, 260.0, 0)
	for i in 40:
		game.step_game(1.0 / 60.0)
	_check(game.missed == 1, "far star missed (%d)" % game.missed)
	_check(game.lives == StarGame.START_LIVES - 1, "a miss costs a life (%d left)" % game.lives)


func _test_round_finish_queues_pending() -> void:
	game.reset_game(3)
	game.stars.clear()
	game.spawn_timer = 99.0
	game.score = 777
	game.time_left = 0.005
	game.step_game(1.0 / 60.0)
	_check(game.phase == StarGame.Phase.OVER, "round ends when the timer expires")
	_check(game.has_pending(), "finished score is queued for submission")
	_check(int(game.pending.get("score", -1)) == 777, "queued score preserved (%s)" % str(game.pending.get("score")))


func _test_offline_submit_path() -> void:
	# Cut the real HTTP node loose so the manual completions below are the
	# only ones that can fire — fully deterministic, no sockets involved.
	game._http = null
	# Simulate a failed submit completion (connection refused).
	game._in_flight_kind = "submit"
	game._on_http_completed(HTTPRequest.RESULT_CANT_CONNECT, 0, PackedStringArray(), PackedByteArray())
	_check(game.has_pending(), "failed submit keeps the score queued")
	_check("queued" in game.status_text.to_lower(), "status explains the queue (%s)" % game.status_text)

	# Simulate a successful submit with a rank.
	game._in_flight_kind = "submit"
	var body := "{\"rank\": 3}".to_utf8_buffer()
	game._on_http_completed(HTTPRequest.RESULT_SUCCESS, 201, PackedStringArray(), body)
	_check(not game.has_pending(), "successful submit clears the queue")
	_check("Rank #3" in game.status_text, "status shows the rank (%s)" % game.status_text)


func _test_board_rendering() -> void:
	game.reset_game(5)
	game.score = 120
	game.board_entries = [
		{"rank": 1, "name": "rina", "score": 3400},
		{"rank": 2, "name": "tama", "score": 1200},
	]
	game.sync_ui()
	_check(ui.score_label.text.contains("120"), "HUD shows the score (%s)" % ui.score_label.text)
	_check(ui.board_label.text.contains("rina"), "leaderboard renders names (%s)" % ui.board_label.text)
	_check(ui.board_label.text.contains("3400"), "leaderboard renders scores")


# ------------------------------------------------------------------ harness

func _check(cond: bool, label: String) -> void:
	checks += 1
	if not cond:
		failures.append(label)
		print("FAIL  ", label)
	else:
		print("ok    ", label)


func _fail(label: String) -> void:
	failures.append(label)
	print("FAIL  ", label)


func _finish() -> void:
	_phase = 99
	print("")
	if failures.is_empty():
		print("SMOKE TEST PASSED  (%d checks)" % checks)
	else:
		print("SMOKE TEST FAILED  (%d/%d checks failed)" % [failures.size(), checks])
		for f in failures:
			print("  - ", f)
	get_tree().quit(0 if failures.is_empty() else 1)
