"""Tests for the leaderboard backend.

Run: python -m unittest discover -s tests -v
"""

import http.client
import json
import sys
import tempfile
import threading
import time
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "backend"))

import server as srv  # noqa: E402


class LeaderboardApiTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tmp = tempfile.TemporaryDirectory()
        cls.data_path = Path(cls.tmp.name) / "board.json"
        cls.app = srv.App(board=srv.Leaderboard(cls.data_path), admin_token="secret")
        cls.httpd = srv.make_server(0, cls.app)
        cls.port = cls.httpd.server_address[1]
        threading.Thread(target=cls.httpd.serve_forever, daemon=True).start()

    @classmethod
    def tearDownClass(cls):
        cls.httpd.shutdown()
        cls.tmp.cleanup()

    def setUp(self):
        self.app.board.reset()
        self.app.limiter = srv.RateLimiter()

    def call(self, method, path, body=None):
        conn = http.client.HTTPConnection("127.0.0.1", self.port, timeout=5)
        payload = json.dumps(body) if body is not None else None
        conn.request(method, path, payload, {"Content-Type": "application/json"} if payload else {})
        resp = conn.getresponse()
        raw = resp.read()
        conn.close()
        return resp.status, (json.loads(raw) if raw else None)

    def test_health(self):
        status, data = self.call("GET", "/api/health")
        self.assertEqual(status, 200)
        self.assertTrue(data["ok"])

    def test_submit_and_ranking(self):
        _, e1 = self.call("POST", "/api/scores", {"name": "tama", "score": 1200})
        _, e2 = self.call("POST", "/api/scores", {"name": "rina", "score": 3400})
        _, e3 = self.call("POST", "/api/scores", {"name": "joko", "score": 900})
        # Rank in a submit response is the rank at submission time.
        self.assertEqual(e1["rank"], 1)
        self.assertEqual(e2["rank"], 1)
        self.assertEqual(e3["rank"], 3)

        status, listing = self.call("GET", "/api/scores")
        self.assertEqual([e["name"] for e in listing["scores"]], ["rina", "tama", "joko"])
        self.assertEqual([e["rank"] for e in listing["scores"]], [1, 2, 3])

    def test_limit_parameter(self):
        for i in range(5):
            self.call("POST", "/api/scores", {"name": f"p{i}", "score": i * 100})
        _, listing = self.call("GET", "/api/scores?limit=2")
        self.assertEqual(len(listing["scores"]), 2)
        self.assertEqual(listing["scores"][0]["score"], 400)

    def test_personal_best_endpoint(self):
        self.call("POST", "/api/scores", {"name": "tama", "score": 500})
        self.call("POST", "/api/scores", {"name": "tama", "score": 1500})
        self.call("POST", "/api/scores", {"name": "rina", "score": 1500})
        status, best = self.call("GET", "/api/scores/tama")
        self.assertEqual(status, 200)
        self.assertEqual(best["score"], 1500)
        self.assertEqual(best["rank"], 1)  # earlier submission wins the tie
        status, _ = self.call("GET", "/api/scores/nobody")
        self.assertEqual(status, 404)

    def test_validation(self):
        for body in [{}, {"name": ""}, {"name": "x" * 25, "score": 1},
                     {"name": "ok", "score": -5}, {"name": "ok", "score": "lots"},
                     {"name": "ok", "score": 99_000_000}]:
            status, _ = self.call("POST", "/api/scores", body)
            self.assertEqual(status, 400, body)

    def test_reset_requires_token(self):
        self.call("POST", "/api/scores", {"name": "tama", "score": 1})
        status, _ = self.call("POST", "/api/reset", {"token": "wrong"})
        self.assertEqual(status, 403)
        status, _ = self.call("POST", "/api/reset", {"token": "secret"})
        self.assertEqual(status, 200)
        _, listing = self.call("GET", "/api/scores")
        self.assertEqual(listing["scores"], [])

    def test_persistence(self):
        self.call("POST", "/api/scores", {"name": "durable", "score": 42})
        reloaded = srv.Leaderboard(self.data_path)
        self.assertEqual(reloaded.count(), 1)
        self.assertEqual(reloaded.top(1)[0]["name"], "durable")


class RateLimiterTests(unittest.TestCase):
    def test_window(self):
        limiter = srv.RateLimiter(limit=3, window=60.0)
        now = 1000.0
        self.assertTrue(limiter.allow("1.2.3.4", now))
        self.assertTrue(limiter.allow("1.2.3.4", now + 1))
        self.assertTrue(limiter.allow("1.2.3.4", now + 2))
        self.assertFalse(limiter.allow("1.2.3.4", now + 3))
        self.assertTrue(limiter.allow("5.6.7.8", now + 3))  # per-key
        self.assertTrue(limiter.allow("1.2.3.4", now + 61))  # window slid


if __name__ == "__main__":
    unittest.main()
