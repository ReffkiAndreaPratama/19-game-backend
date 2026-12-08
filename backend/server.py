"""Leaderboard backend for Star Catcher (and friends). Stdlib only.

Endpoints:
  GET  /api/health
  GET  /api/scores?limit=10           ranked entries (score desc, then oldest first)
  GET  /api/scores/<name>             that player's best + rank
  POST /api/scores {name, score, detail?}   submit (validated, rate-limited)
  POST /api/reset  {token}            clear board (needs LEADERBOARD_ADMIN_TOKEN)

Scores persist to a JSON file (default leaderboard.json next to this script).
Run:  python server.py [--port 8070] [--data path]
"""

import argparse
import json
import os
import threading
import time
import uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import urlparse, parse_qs, unquote

ROOT = Path(__file__).resolve().parent
DEFAULT_DATA = ROOT / "leaderboard.json"

MAX_SCORE = 10_000_000
RATE_LIMIT = 30          # submissions per IP per window
RATE_WINDOW = 60.0       # seconds


class RateLimiter:
    """Per-key sliding window over submission timestamps."""

    def __init__(self, limit=RATE_LIMIT, window=RATE_WINDOW):
        self.limit = limit
        self.window = window
        self.hits: dict[str, list[float]] = {}
        self.lock = threading.Lock()

    def allow(self, key: str, now: float | None = None) -> bool:
        now = time.time() if now is None else now
        with self.lock:
            stamps = [t for t in self.hits.get(key, []) if now - t < self.window]
            if len(stamps) >= self.limit:
                self.hits[key] = stamps
                return False
            stamps.append(now)
            self.hits[key] = stamps
            return True


class Leaderboard:
    def __init__(self, path: Path | None = None):
        self.path = Path(path) if path else DEFAULT_DATA
        self.lock = threading.Lock()
        self.entries: list[dict] = []
        if self.path.exists():
            try:
                raw = json.loads(self.path.read_text(encoding="utf-8"))
                self.entries = list(raw.get("entries", []))
            except (ValueError, OSError):
                self.entries = []

    def _save_locked(self):
        tmp = self.path.with_suffix(".json.tmp")
        tmp.write_text(json.dumps({"entries": self.entries}, indent=2), encoding="utf-8")
        tmp.replace(self.path)

    @staticmethod
    def _ranked(entries):
        return sorted(entries, key=lambda e: (-e["score"], e["created_at"]))

    def submit(self, name: str, score: int, detail: str = "") -> dict:
        entry = {
            "id": uuid.uuid4().hex,
            "name": name,
            "score": score,
            "detail": detail[:120],
            "created_at": time.time(),
        }
        with self.lock:
            self.entries.append(entry)
            self._save_locked()
        ranked = self.top(limit=10 ** 9)
        entry_with_rank = dict(entry)
        entry_with_rank["rank"] = next(i + 1 for i, e in enumerate(ranked) if e["id"] == entry["id"])
        return entry_with_rank

    def top(self, limit: int = 10) -> list[dict]:
        with self.lock:
            ranked = self._ranked([dict(e) for e in self.entries])
        for i, entry in enumerate(ranked):
            entry["rank"] = i + 1
        return ranked[:limit]

    def best_for(self, name: str) -> dict | None:
        ranked = self.top(limit=10 ** 9)
        mine = [e for e in ranked if e["name"].lower() == name.lower()]
        return mine[0] if mine else None

    def reset(self):
        with self.lock:
            self.entries.clear()
            self._save_locked()

    def count(self) -> int:
        with self.lock:
            return len(self.entries)


def validate_score(body):
    """Returns (name, score, detail) or raises ValueError with a message."""
    if not isinstance(body, dict):
        raise ValueError("JSON object body required")
    name = str(body.get("name", "")).strip()
    if not name or len(name) > 24:
        raise ValueError("name is required (1-24 chars)")
    try:
        score = int(body.get("score"))
    except (TypeError, ValueError):
        raise ValueError("score must be an integer")
    if score < 0 or score > MAX_SCORE:
        raise ValueError(f"score must be between 0 and {MAX_SCORE}")
    detail = str(body.get("detail", ""))[:120]
    return name, score, detail


class QuietServer(ThreadingHTTPServer):
    daemon_threads = True
    allow_reuse_address = True

    def handle_error(self, request, client_address):
        pass


class App:
    """Bundles the board + limiter so tests can build isolated servers."""

    def __init__(self, board=None, admin_token=None):
        self.board = board or Leaderboard()
        self.limiter = RateLimiter()
        self.admin_token = admin_token or os.environ.get("LEADERBOARD_ADMIN_TOKEN", "")


APP = App()


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    server_version = "Leaderboard/1.0"
    app: App = APP

    def log_message(self, fmt, *args):
        pass

    def _send_json(self, status, payload):
        body = json.dumps(payload).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def _body(self):
        length = int(self.headers.get("Content-Length") or 0)
        if length <= 0:
            return {}
        try:
            value = json.loads(self.rfile.read(length).decode("utf-8"))
        except (ValueError, UnicodeDecodeError):
            return None
        return value if isinstance(value, dict) else None

    def do_GET(self):
        parsed = urlparse(self.path)
        path = parsed.path
        if path == "/api/health":
            self._send_json(200, {"ok": True, "entries": self.app.board.count()})
        elif path == "/api/scores":
            raw_limit = parse_qs(parsed.query).get("limit", ["10"])[0]
            try:
                limit = max(1, min(100, int(raw_limit)))
            except ValueError:
                limit = 10
            self._send_json(200, {"scores": self.app.board.top(limit)})
        elif path.startswith("/api/scores/"):
            name = unquote(path[len("/api/scores/"):])
            best = self.app.board.best_for(name)
            if best is None:
                self._send_json(404, {"error": "player not found"})
            else:
                self._send_json(200, best)
        else:
            self._send_json(404, {"error": "not found"})

    def do_POST(self):
        path = urlparse(self.path).path
        body = self._body()
        if body is None:
            self._send_json(400, {"error": "invalid JSON body"})
            return
        if path == "/api/scores":
            try:
                name, score, detail = validate_score(body)
            except ValueError as exc:
                self._send_json(400, {"error": str(exc)})
                return
            if not self.app.limiter.allow(self.client_address[0]):
                self._send_json(429, {"error": "rate limit exceeded, slow down"})
                return
            entry = self.app.board.submit(name, score, detail)
            self._send_json(201, entry)
        elif path == "/api/reset":
            token = str(body.get("token", ""))
            if not self.app.admin_token or token != self.app.admin_token:
                self._send_json(403, {"error": "admin token required"})
                return
            self.app.board.reset()
            self._send_json(200, {"ok": True})
        else:
            self._send_json(404, {"error": "not found"})


def make_server(port: int, app: App | None = None) -> QuietServer:
    handler_cls = type("BoundHandler", (Handler,), {"app": app or APP})
    return QuietServer(("127.0.0.1", port), handler_cls)


def main():
    parser = argparse.ArgumentParser(description="Star Catcher leaderboard backend.")
    parser.add_argument("--port", type=int, default=int(os.environ.get("PORT", "8070")))
    parser.add_argument("--data", default=str(DEFAULT_DATA))
    args = parser.parse_args()
    app = App(board=Leaderboard(Path(args.data)))
    server = make_server(args.port, app)
    print(f"Leaderboard on http://127.0.0.1:{args.port} (data: {args.data})")
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        print("\nbye")


if __name__ == "__main__":
    main()
