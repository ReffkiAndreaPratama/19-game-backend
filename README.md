# Star Catcher + Leaderboard Backend

A complete game-with-backend loop: a Godot arcade game (**Star Catcher**)
whose scores submit to a Python leaderboard service — with offline queueing
when the backend is unreachable, so a dropped connection never eats a run.

![Screenshot](docs/screenshot.png)

## Play

```sh
# Terminal 1 — the backend (stdlib Python, no installs)
cd 19-game-backend/backend
python server.py                 # http://127.0.0.1:8070

# Terminal 2 — the game
godot --path . res://scenes/main.tscn
```

Catch falling stars for 60 seconds (gold stars are worth 30, others 10;
missing three ends the round). At time-up, type your name and hit
**SUBMIT SCORE**. If the backend is down, the score is queued on disk and
retried next launch — the button becomes **RETRY SUBMIT**.

## Backend API

| Route | Description |
| --- | --- |
| `GET /api/health` | liveness + entry count |
| `GET /api/scores?limit=10` | ranked board (score desc, submission order breaks ties) |
| `GET /api/scores/<name>` | a player's best score + rank |
| `POST /api/scores {name, score, detail}` | submit → entry with its submission-time rank |
| `POST /api/reset {token}` | clear board (needs `LEADERBOARD_ADMIN_TOKEN`) |

Validation: names 1–24 chars, integer scores 0–10,000,000, per-IP rate limit
(30 submissions/minute sliding window → `429`), JSON persisted under a lock
to `leaderboard.json` (`--data` to override, `--port` to move it).

## Tests — three layers

```sh
# 1. Backend API (from backend/, or with -s ../tests)
python -m unittest discover -s tests -v                      # 8 tests

# 2. Game logic + offline queue (headless Godot)
godot --headless --path . res://tests/smoke.tscn             # 20 checks

# 3. Live integration: the Godot test spawns the real Python backend as a
#    child process, submits a score through the game's HTTP path, and
#    confirms it lands on the fetched leaderboard.
godot --headless --path . res://tests/online.tscn            # 5 checks

# Screenshot
godot --path . res://tests/screenshot.tscn
```

```
Ran 8 tests — OK
SMOKE TEST PASSED  (20 checks)
ONLINE TEST PASSED  (5 checks)
```

## Design notes

**Offline-first scoring.** The moment a round ends, the score is written to
`user://pending_score.json`. Submission is a separate, retryable step: the
game never blocks gameplay on the network, and a backend outage costs you
nothing but a button that says RETRY SUBMIT.

**One HTTPRequest, one dispatcher.** Godot's `HTTPRequest` handles a single
request at a time, so submissions and board fetches share a
`_on_http_completed` router keyed by an in-flight kind tag. The naive
alternative — connecting a new one-shot handler per request — double-fires
handlers and once cleared a pending score on a *board fetch* success. The
dispatcher pattern makes that class of bug impossible.

**Determinism where it counts.** Spawning/catching/timers run on a seeded
RNG with a fixed-step `step_game(dt)` the tests drive directly — same seed,
same star field, same score. Networking is tested separately, against the
real backend, because mocking HTTP would hide exactly the bugs that matter
(request busy states, URL handling, JSON shapes).

**Rank semantics, stated plainly.** A submit response reports the rank *at
submission time*; the board endpoint always reports current ranks. Ties break
by submission order — earlier beats later, forever, deterministically.

## Screenshot

![Star Catcher mid-round with leaderboard panel](docs/screenshot.png)
