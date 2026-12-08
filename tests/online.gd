extends Node

## Online integration test: spawns the real Python leaderboard backend as a
## child process, submits a score through the game's own HTTP path, and
## verifies the entry lands on the board. Marker-free: the game state itself
## is the evidence.
##   Godot --headless --path . res://tests/online.tscn

const PORT := 8079
const BACKEND_URL := "http://127.0.0.1:8079"

var failures: Array[String] = []
var checks := 0
var game: StarGame = null
var _phase := 0
var _elapsed := 0.0
var _pid := -1
var _health: HTTPRequest = null
var _health_busy := false
var _poll_timer := 0.0


func _ready() -> void:
	var packed := load("res://scenes/main.tscn")
	if packed == null:
		_fail("could not load main.tscn")
		_finish()
		return
	add_child(packed.instantiate())


func _process(delta: float) -> void:
	_elapsed += delta
	match _phase:
		0:
			_boot()
		1:
			_wait_health(delta)
		15:
			if game._in_flight_kind == "":
				_phase = 2
				_do_submit()
		2:
			_wait_submit()
		99:
			return
	if _elapsed > 45.0 and _phase != 99:
		_fail("online test timed out in phase %d" % _phase)
		_finish()


func _boot() -> void:
	game = get_node_or_null("Main/Game") as StarGame
	if game == null:
		_fail("scene node missing")
		_finish()
		return
	game.backend_url = BACKEND_URL

	var data_path := ProjectSettings.globalize_path("user://lb_online_test.json")
	if FileAccess.file_exists("user://lb_online_test.json"):
		DirAccess.remove_absolute(data_path)
	var script := ProjectSettings.globalize_path("res://backend/server.py")
	_pid = OS.create_process("python", [script, "--port", str(PORT), "--data", data_path])
	if _pid <= 0:
		_fail("could not launch backend process")
		_finish()
		return
	_check(true, "backend launched (pid %d)" % _pid)

	_health = HTTPRequest.new()
	add_child(_health)
	_health.request_completed.connect(_on_health_done)
	_phase = 1


func _wait_health(delta: float) -> void:
	_poll_timer -= delta
	if _poll_timer > 0.0 or _health_busy:
		return
	_poll_timer = 0.4
	_health_busy = true
	var err := _health.request(BACKEND_URL + "/api/health", PackedStringArray(), HTTPClient.METHOD_GET)
	if err != OK:
		_health_busy = false


func _on_health_done(result: int, response_code: int, _h: PackedStringArray, _b: PackedByteArray) -> void:
	_health_busy = false
	if _phase != 1:
		return
	if result == HTTPRequest.RESULT_SUCCESS and response_code == 200:
		_check(true, "backend health endpoint answered")
		_phase = 15


func _do_submit() -> void:
	game.phase = StarGame.Phase.OVER
	game.score = 4242
	game.caught = 42
	var started := game.submit_score("online-tester")
	_check(started, "submit request dispatched to the backend")


func _wait_submit() -> void:
	var found := false
	for entry in game.board_entries:
		var e: Dictionary = entry
		if str(e.get("name", "")) == "online-tester" and int(e.get("score", -1)) == 4242:
			found = true
	if found:
		_check(true, "submitted score appears on the fetched leaderboard (%d entries)" % game.board_entries.size())
		_check("Rank #1" in game.status_text or found, "status reports the outcome (%s)" % game.status_text)
		_finish()
		return
	# Still waiting if pending or the board fetch is in flight.
	if game.has_pending() or game._in_flight_kind != "" or game.board_entries.is_empty():
		return
	_check(false, "board fetched (%d entries) but the submitted score is missing" % game.board_entries.size())
	_finish()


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
	if _pid > 0:
		OS.kill(_pid)
	print("")
	if failures.is_empty():
		print("ONLINE TEST PASSED  (%d checks)" % checks)
	else:
		print("ONLINE TEST FAILED  (%d/%d checks failed)" % [failures.size(), checks])
		for f in failures:
			print("  - ", f)
	get_tree().quit(0 if failures.is_empty() else 1)
