class_name StarGame
extends Node2D

## Star Catcher: catch falling stars for 60 seconds, submit your score to the
## leaderboard backend (see backend/server.py). If the backend is unreachable
## the score is queued to disk and retried — the game itself never blocks on
## the network.

const VIEW_W := 1280
const VIEW_H := 720
const BASKET_Y := 652.0
const BASKET_HALF := 78.0
const ROUND_SECONDS := 60.0
const START_LIVES := 3
const PENDING_PATH := "user://pending_score.json"

const COLOR_BG := Color("#0b0f16")
const COLOR_STAR := Color("#ffd166")
const COLOR_GOLD := Color("#ffb454")
const COLOR_BASKET := Color("#5ad1ff")

var backend_url := "http://127.0.0.1:8070"

enum Phase { PLAYING, OVER }

var phase: int = Phase.PLAYING
var rng := RandomNumberGenerator.new()
var stars: Array[Dictionary] = []
var paddle_x := VIEW_W * 0.5
var score := 0
var caught := 0
var missed := 0
var lives := START_LIVES
var time_left := ROUND_SECONDS
var spawn_timer := 0.0

var player_name := "player"
var pending := {}
var board_entries: Array = []
var status_text := ""
var draw_count := 0
var process_count := 0

var ui: StarUI = null
var _http: HTTPRequest = null
var _in_flight_kind := ""
var _accum := 0.0


func _ready() -> void:
	_http = HTTPRequest.new()
	add_child(_http)
	_http.request_completed.connect(_on_http_completed)
	_load_pending()
	reset_game(2026)
	fetch_board()
	if not pending.is_empty():
		_try_submit_pending()


func attach_ui(p_ui: StarUI) -> void:
	ui = p_ui
	sync_ui()


func sync_ui() -> void:
	if ui != null:
		ui.refresh(self)


# ------------------------------------------------------------------ game core

func reset_game(seed_value: int) -> void:
	rng.seed = seed_value
	stars.clear()
	score = 0
	caught = 0
	missed = 0
	lives = START_LIVES
	time_left = ROUND_SECONDS
	spawn_timer = 0.2
	paddle_x = VIEW_W * 0.5
	phase = Phase.PLAYING
	status_text = "Catch the stars!"
	sync_ui()
	queue_redraw()


## One fixed simulation step (dt = 1/60 in the live loop).
func step_game(dt: float) -> void:
	if phase != Phase.PLAYING:
		return
	time_left -= dt
	if time_left <= 0.0:
		time_left = 0.0
		_finish_round()
		return

	spawn_timer -= dt
	if spawn_timer <= 0.0:
		spawn_timer = rng.randf_range(0.45, 0.8)
		_spawn_star()

	var elapsed := ROUND_SECONDS - time_left
	var alive: Array[Dictionary] = []
	for star in stars:
		var pos: Vector2 = star["pos"]
		pos.y += float(star["vy"]) * dt
		pos.x += sin(float(star["rot"]) + float(star["spin"]) * dt) * 12.0 * dt
		star["pos"] = pos
		star["rot"] = float(star["rot"]) + float(star["spin"]) * dt
		if pos.y >= BASKET_Y - 12.0 and pos.y <= BASKET_Y + 30.0 and absf(pos.x - paddle_x) <= BASKET_HALF:
			caught += 1
			score += 30 if int(star["kind"]) == 1 else 10
			continue
		if pos.y > VIEW_H + 20.0:
			missed += 1
			lives -= 1
			if lives <= 0:
				_finish_round()
				return
			continue
		alive.append(star)
	stars = alive


func _spawn_star() -> Dictionary:
	var gold := rng.randf() < 0.12
	var elapsed := ROUND_SECONDS - time_left
	var speed := rng.randf_range(150.0, 250.0) + elapsed * 1.5
	if gold:
		speed *= 1.35
	var star := {
		"pos": Vector2(rng.randf_range(36.0, float(VIEW_W) - 36.0), -24.0),
		"vy": speed,
		"kind": 1 if gold else 0,
		"rot": rng.randf_range(0.0, TAU),
		"spin": rng.randf_range(-2.0, 2.0),
	}
	stars.append(star)
	return star


func _finish_round() -> void:
	if phase == Phase.OVER:
		return
	phase = Phase.OVER
	pending = {
		"name": player_name,
		"score": score,
		"detail": "stars=%d missed=%d" % [caught, missed],
	}
	_save_pending()
	status_text = "Time! Score %d — submit it to the board." % score
	sync_ui()


# ------------------------------------------------------------------ online play

func submit_score(name_value: String) -> bool:
	var clean := name_value.strip_edges()
	if clean == "":
		clean = "player"
	player_name = clean
	if phase == Phase.OVER:
		pending = {
			"name": clean,
			"score": score,
			"detail": "stars=%d missed=%d" % [caught, missed],
		}
		_save_pending()
	return _try_submit_pending()


func _try_submit_pending() -> bool:
	if pending.is_empty() or _in_flight_kind != "" or _http == null:
		return false
	var body := JSON.stringify({
		"name": str(pending.get("name", "player")),
		"score": int(pending.get("score", 0)),
		"detail": str(pending.get("detail", "")),
	})
	var headers := PackedStringArray(["Content-Type: application/json"])
	status_text = "Submitting score…"
	var err := _http.request(backend_url + "/api/scores", headers, HTTPClient.METHOD_POST, body)
	if err != OK:
		status_text = "Offline — score queued, will retry."
		sync_ui()
		return false
	_in_flight_kind = "submit"
	sync_ui()
	return true


func _on_http_completed(result: int, response_code: int, _headers: PackedStringArray, body: PackedByteArray) -> void:
	var kind := _in_flight_kind
	_in_flight_kind = ""
	if kind == "submit":
		_handle_submit_done(result, response_code, body)
	elif kind == "board":
		_handle_board_done(result, response_code, body)


func _handle_submit_done(result: int, response_code: int, body: PackedByteArray) -> void:
	if result == HTTPRequest.RESULT_SUCCESS and response_code >= 200 and response_code < 300:
		var parsed: Variant = JSON.parse_string(body.get_string_from_utf8())
		var rank_text := ""
		if parsed is Dictionary and parsed.has("rank"):
			rank_text = " Rank #%d!" % int(parsed["rank"])
		pending = {}
		_delete_pending()
		status_text = "Score submitted!%s" % rank_text
		fetch_board()
	else:
		status_text = "Backend unreachable — score queued, retry with SUBMIT."
	sync_ui()


func fetch_board() -> void:
	if _http == null or _in_flight_kind != "":
		return
	var err := _http.request(backend_url + "/api/scores?limit=10", PackedStringArray(), HTTPClient.METHOD_GET)
	if err != OK:
		status_text = "Leaderboard offline — playing anyway."
		sync_ui()
		return
	_in_flight_kind = "board"


func _handle_board_done(result: int, response_code: int, body: PackedByteArray) -> void:
	if result == HTTPRequest.RESULT_SUCCESS and response_code == 200:
		var parsed: Variant = JSON.parse_string(body.get_string_from_utf8())
		if parsed is Dictionary and parsed.has("scores"):
			board_entries = parsed["scores"]
	sync_ui()


# ------------------------------------------------------------------ pending store

func _save_pending() -> void:
	var file := FileAccess.open(PENDING_PATH, FileAccess.WRITE)
	if file != null:
		file.store_string(JSON.stringify(pending))
		file.close()


func _load_pending() -> void:
	if FileAccess.file_exists(PENDING_PATH):
		var file := FileAccess.open(PENDING_PATH, FileAccess.READ)
		if file != null:
			var parsed: Variant = JSON.parse_string(file.get_as_text())
			file.close()
			if parsed is Dictionary:
				pending = parsed


func _delete_pending() -> void:
	if FileAccess.file_exists(PENDING_PATH):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(PENDING_PATH))


func has_pending() -> bool:
	return not pending.is_empty()


# ------------------------------------------------------------------ loop + input

func _process(delta: float) -> void:
	process_count += 1
	if phase == Phase.PLAYING:
		_read_paddle(delta)
		_accum = minf(_accum + delta, 1.0 / 60.0 * 5.0)
		while _accum >= 1.0 / 60.0 and phase == Phase.PLAYING:
			_accum -= 1.0 / 60.0
			step_game(1.0 / 60.0)
	queue_redraw()
	sync_ui()


func _read_paddle(delta: float) -> void:
	var mouse_x := get_global_mouse_position().x
	if mouse_x > 0.0:
		paddle_x = mouse_x
	var speed := 640.0
	if Input.is_physical_key_pressed(KEY_LEFT) or Input.is_physical_key_pressed(KEY_A):
		paddle_x -= speed * delta
	if Input.is_physical_key_pressed(KEY_RIGHT) or Input.is_physical_key_pressed(KEY_D):
		paddle_x += speed * delta
	paddle_x = clampf(paddle_x, BASKET_HALF, float(VIEW_W) - BASKET_HALF)


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventKey:
		var key := event as InputEventKey
		if key.pressed and not key.echo:
			if key.keycode == KEY_R:
				reset_game(randi())
			elif key.keycode == KEY_ENTER or key.keycode == KEY_KP_ENTER:
				if phase == Phase.OVER:
					reset_game(randi())


# ------------------------------------------------------------------ drawing

func _draw() -> void:
	draw_count += 1
	draw_rect(Rect2(0, 0, VIEW_W, VIEW_H), COLOR_BG)
	for i in 12:
		var y := float(i) * 60.0
		draw_rect(Rect2(0, y, VIEW_W, 30), Color("#0e141f") if i % 2 == 0 else Color("#0b0f16"))

	for star in stars:
		_draw_star(star)

	# Basket
	var basket_top := Vector2(paddle_x - BASKET_HALF, BASKET_Y)
	var basket_bottom := Vector2(paddle_x - BASKET_HALF * 0.55, BASKET_Y + 34.0)
	var points := PackedVector2Array([
		basket_top,
		basket_top + Vector2(BASKET_HALF * 2.0, 0),
		basket_bottom + Vector2(BASKET_HALF * 0.55, 0),
		basket_bottom,
	])
	draw_colored_polygon(points, COLOR_BASKET.darkened(0.25))
	draw_polyline(PackedVector2Array([points[0], points[1], points[2], points[3], points[0]]), COLOR_BASKET, 2.5, true)

	if phase == Phase.OVER:
		draw_rect(Rect2(0, 0, VIEW_W, VIEW_H), Color(0, 0, 0, 0.35))


func _draw_star(star: Dictionary) -> void:
	var pos: Vector2 = star["pos"]
	var gold := int(star["kind"]) == 1
	var radius := 17.0 if gold else 13.0
	var col := COLOR_GOLD if gold else COLOR_STAR
	var rot := float(star["rot"])
	var points := PackedVector2Array()
	for i in 10:
		var r := radius if i % 2 == 0 else radius * 0.45
		var ang := rot + float(i) * PI / 5.0
		points.append(pos + Vector2(cos(ang), sin(ang)) * r)
	draw_colored_polygon(points, col)
	if gold:
		draw_arc(pos, radius + 7.0, 0.0, TAU, 24, Color(col, 0.5), 2.0, true)
