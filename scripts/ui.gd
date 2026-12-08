class_name StarUI
extends CanvasLayer

## HUD + leaderboard panel + score submission controls for Star Catcher.

const VIEW_W := 1280
const VIEW_H := 720
const BOT_Y := 720 - 128

const DARK := Color("#10151d")
const TEXT := Color("#e8eef7")
const DIM := Color("#8fa3c0")
const GOLD := Color("#ffd166")

var game: StarGame = null

var score_label: Label = null
var time_label: Label = null
var lives_label: Label = null
var status_label: Label = null
var board_label: Label = null
var name_edit: LineEdit = null
var submit_button: Button = null
var restart_button: Button = null


func _ready() -> void:
	layer = 10
	_build()
	game = get_node("../Game") as StarGame
	if game != null:
		game.attach_ui(self)


func _build() -> void:
	# Top strip (transparent over the game field, labels only).
	score_label = _label(Vector2(20, 10), Vector2(360, 36), 26, GOLD)
	time_label = _label(Vector2(VIEW_W - 380, 10), Vector2(360, 36), 26, TEXT, HORIZONTAL_ALIGNMENT_RIGHT)
	lives_label = _label(Vector2(20, 48), Vector2(360, 24), 18, Color("#ff8fab"))

	# Bottom panel.
	_rect(Vector2(0, BOT_Y), Vector2(VIEW_W, VIEW_H - BOT_Y), DARK)
	_rect(Vector2(0, BOT_Y), Vector2(VIEW_W, 2), Color("#33415c"))

	status_label = _label(Vector2(20, BOT_Y + 10), Vector2(560, 24), 15, TEXT)
	name_edit = LineEdit.new()
	name_edit.position = Vector2(20, BOT_Y + 44)
	name_edit.size = Vector2(220, 38)
	name_edit.text = "player"
	name_edit.placeholder_text = "your name"
	name_edit.focus_mode = Control.FOCUS_NONE
	add_child(name_edit)

	submit_button = _button(Vector2(252, BOT_Y + 44), Vector2(160, 38), "SUBMIT SCORE")
	submit_button.pressed.connect(func() -> void: game.submit_score(name_edit.text))
	restart_button = _button(Vector2(424, BOT_Y + 44), Vector2(150, 38), "RESTART (R)")
	restart_button.pressed.connect(func() -> void: game.reset_game(randi()))

	var hint := _label(Vector2(20, BOT_Y + 92), Vector2(560, 22), 13, DIM)
	hint.text = "Move: mouse or ←/→ · catch gold stars for 30 · Enter restarts after time"

	# Leaderboard panel (right side of the bottom bar).
	var board_title := _label(Vector2(620, BOT_Y + 8), Vector2(640, 22), 15, GOLD)
	board_title.text = "LEADERBOARD"
	board_label = _label(Vector2(620, BOT_Y + 32), Vector2(640, 90), 14, TEXT)
	board_label.vertical_alignment = VERTICAL_ALIGNMENT_TOP


func refresh(g: StarGame) -> void:
	if g == null or score_label == null:
		return
	score_label.text = "Score %d" % g.score
	time_label.text = "%ds" % int(ceil(g.time_left))
	lives_label.text = "♥".repeat(maxi(0, g.lives)) + "   caught %d · missed %d" % [g.caught, g.missed]
	status_label.text = g.status_text
	submit_button.text = "RETRY SUBMIT" if g.has_pending() else "SUBMIT SCORE"

	if g.board_entries.is_empty():
		board_label.text = "(no scores yet — be the first!)"
	else:
		var lines: Array[String] = []
		for entry in g.board_entries:
			var e: Dictionary = entry
			lines.append("%2d. %-24s %6d" % [int(e.get("rank", 0)), str(e.get("name", "?")), int(e.get("score", 0))])
			if lines.size() >= 4:
				break
		board_label.text = "\n".join(lines)


# ------------------------------------------------------------------ widgets

func _rect(pos: Vector2, size: Vector2, col: Color) -> ColorRect:
	var r := ColorRect.new()
	r.position = pos
	r.size = size
	r.color = col
	r.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(r)
	return r


func _label(pos: Vector2, size: Vector2, font_size: int, col: Color, align: int = HORIZONTAL_ALIGNMENT_LEFT) -> Label:
	var l := Label.new()
	l.position = pos
	l.size = size
	l.horizontal_alignment = align
	l.add_theme_font_size_override("font_size", font_size)
	l.add_theme_color_override("font_color", col)
	l.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(l)
	return l


func _button(pos: Vector2, size: Vector2, text: String) -> Button:
	var b := Button.new()
	b.position = pos
	b.size = size
	b.text = text
	b.focus_mode = Control.FOCUS_NONE

	var normal := StyleBoxFlat.new()
	normal.bg_color = Color("#1e2836")
	normal.border_color = Color("#3b465c")
	normal.set_border_width_all(1)
	normal.set_corner_radius_all(6)

	var hover := normal.duplicate()
	hover.bg_color = Color("#2a3648")
	var pressed := normal.duplicate()
	pressed.bg_color = Color("#35445a")

	b.add_theme_stylebox_override("normal", normal)
	b.add_theme_stylebox_override("hover", hover)
	b.add_theme_stylebox_override("pressed", pressed)
	b.add_theme_stylebox_override("focus", StyleBoxEmpty.new())
	b.add_theme_color_override("font_color", TEXT)
	b.add_theme_font_size_override("font_size", 14)
	add_child(b)
	return b
