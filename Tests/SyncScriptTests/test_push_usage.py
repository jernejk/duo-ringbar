import contextlib
import datetime as dt
import http.server
import importlib.util
import io
import json
import os
from pathlib import Path
import sqlite3
import threading
import unittest
import urllib.error
from unittest import mock
import uuid

ROOT = Path(__file__).resolve().parents[2]
SPEC = importlib.util.spec_from_file_location("push_usage", ROOT / "scripts/windows/push_usage.py")
SCRIPT = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(SCRIPT)
NOW = dt.datetime(2026, 12, 23, 3, 0, tzinfo=dt.timezone.utc)


class ScriptTests(unittest.TestCase):
    def setUp(self):
        self.home = ROOT / ".lane" / "python-sync-tests" / str(uuid.uuid4())
        self.home.mkdir(parents=True)
        self.database = self.home / "usage.db"
        self.machine = {"id": "win-test", "name": "Windows laptop", "os": "Windows", "app": "AvaCodeStats"}
        with sqlite3.connect(self.database) as connection:
            connection.executescript("""
                CREATE TABLE token_events (source TEXT, event_id TEXT, ts_utc TEXT, session_id TEXT,
                    model TEXT, input INTEGER, cache_read INTEGER, cache_write_5m INTEGER,
                    cache_write_1h INTEGER, output INTEGER, speed TEXT);
                CREATE TABLE samples (id INTEGER PRIMARY KEY, provider TEXT, account TEXT, metric TEXT,
                    metric_name TEXT, ts_utc TEXT, used REAL, entitlement REAL, unlimited INTEGER,
                    period_start_utc TEXT, period_end_utc TEXT, plan TEXT);
            """)

    def token(self, source="claude-code:default", model="claude-opus-5-5", inp=1, at="2026-12-23T02:10:00.000Z"):
        with sqlite3.connect(self.database) as connection:
            connection.execute("INSERT INTO token_events VALUES (?, 'private-event', ?, 'private-session', ?, ?, 3, 4, 5, 2, 'standard')",
                               (source, at, model, inp))

    def limit(self, provider="claude-code", metric="seven_day", used=42, at="2026-12-23T02:10:00.000Z"):
        with sqlite3.connect(self.database) as connection:
            connection.execute("INSERT INTO samples VALUES (NULL, ?, 'default', ?, 'private-label', ?, ?, 100, 0, '2026-12-20T00:00:00Z', '2026-12-27T00:00:00Z', 'private-plan')",
                               (provider, metric, at, used))

    def build(self, mapping=None):
        return SCRIPT.build_bundle(self.database, self.machine, mapping, NOW)

    def test_aggregates_disjoint_counts_and_only_exports_public_fields(self):
        self.token()
        self.token(at="2026-12-23T02:50:00Z")
        self.limit()
        bundle, rejected = self.build()
        self.assertEqual(rejected, 0)
        self.assertEqual(len(bundle["tokens"]), 1)
        row = bundle["tokens"][0]
        self.assertEqual((row["input"], row["output"], row["cacheRead"], row["cacheWrite"], row["requests"]), (2, 4, 6, 18, 2))
        self.assertEqual(row["hour"], "2026-12-23T02:00:00Z")
        self.assertEqual(bundle["limits"][0]["used"], 0.42)
        self.assertEqual(bundle["limits"][0]["quota"], "main")
        text = SCRIPT.encode(bundle).decode()
        for private in ("private-event", "private-session", "private-label", "private-plan", "session_id", "event_id"):
            self.assertNotIn(private, text)

    def test_read_only_database_is_unchanged(self):
        self.token()
        before = self.database.read_bytes()
        self.build()
        self.assertEqual(before, self.database.read_bytes())

    def test_local_copilot_source_uses_its_configured_account_and_scope(self):
        self.token("github-copilot:~local")
        bundle, rejected = self.build({("github-copilot", "configured-account"): "work"})
        self.assertEqual(rejected, 0)
        self.assertEqual(bundle["tokens"][0]["account"], "configured-account")
        self.assertEqual(bundle["tokens"][0]["scope"], "work")

    def test_provider_mapping_and_profiles(self):
        for provider in SCRIPT.PROVIDERS:
            self.token(provider + ":default")
        bundle, rejected = self.build({("codex", "default"): "work"})
        self.assertEqual(rejected, 0)
        self.assertEqual({row["provider"] for row in bundle["tokens"]}, set(SCRIPT.PROVIDERS.values()))
        self.assertEqual(next(row for row in bundle["tokens"] if row["provider"] == "codex")["scope"], "work")
        settings = self.home / "settings.json"
        settings.write_text(json.dumps({"Subscriptions": [{"Provider": "codex", "Account": "default", "Profile": "work", "TokenSource": "do-not-export"}]}))
        self.assertEqual(SCRIPT.profiles(settings), {("codex", "default"): "work"})

    def test_invalid_rows_are_counted_without_leaking_identifiers(self):
        self.token()
        self.token("unknown:default")
        self.token("codex:person@example.com")
        self.token(model="/private/project")
        self.token(inp=-1)
        self.token(at="2038-01-01T00:00:00Z")
        self.limit(used=300)
        bundle, rejected = self.build()
        self.assertEqual(rejected, 6)
        self.assertEqual(len(bundle["tokens"]), 1)
        self.assertEqual(bundle["limits"], [])
        self.assertNotIn("person@example.com", SCRIPT.encode(bundle).decode())

    def test_limits_keep_latest_in_five_minute_slot(self):
        self.limit(used=20)
        self.limit(used=50, at="2026-12-23T02:14:00Z")
        self.limit(used=60, at="2026-12-23T02:14:00.900Z")
        self.limit(used=55, at="2026-12-23T02:14:00.100Z")
        bundle, _ = self.build()
        self.assertEqual(len(bundle["limits"]), 1)
        self.assertEqual(bundle["limits"][0]["used"], 0.6)

    def test_metric_mapping_keeps_extra_quotas(self):
        for provider, metric in (("codex", "secondary_10080"), ("github-copilot", "premium_interactions"),
                                 ("grok-bot", "weekly"), ("claude-code", "seven_day_fable")):
            self.limit(provider, metric)
        bundle, rejected = self.build()
        self.assertEqual(rejected, 0)
        self.assertEqual([row["quota"] for row in bundle["limits"]].count("main"), 3)
        self.assertIn("seven_day_fable", [row["quota"] for row in bundle["limits"]])

    def test_dry_run_writes_nothing_and_needs_no_key(self):
        self.token()
        with contextlib.redirect_stdout(io.StringIO()) as output:
            result = SCRIPT.main(["--database", str(self.database), "--key-file", str(self.home / "sync-key"), "--dry-run"])
        self.assertEqual(result, 0)
        self.assertIn("1 token hours", output.getvalue())
        self.assertFalse((self.home / "sync-state.json").exists())
        self.assertFalse((self.home / "sync-key").exists())

    def test_file_export_keeps_identity_and_refuses_overwrite(self):
        self.token()
        out = self.home / "usage.json"
        args = ["--database", str(self.database), "--key-file", str(self.home / "sync-key"), "--out", str(out)]
        with contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(io.StringIO()):
            self.assertEqual(SCRIPT.main(args), 0)
            first = json.loads(out.read_text())["machine"]["id"]
            self.assertEqual(SCRIPT.main(args), 1)
            self.assertEqual(SCRIPT.main(args + ["--force"]), 0)
        self.assertEqual(json.loads(out.read_text())["machine"]["id"], first)
        state = json.loads((self.home / "sync-state.json").read_text())
        self.assertIsNotNone(state["last_sent"])
        if os.name != "nt":
            self.assertEqual(out.stat().st_mode & 0o777, 0o600)

    def test_posts_to_real_loopback_hub(self):
        self.token()
        bundle, _ = self.build()
        received = []

        class Handler(http.server.BaseHTTPRequestHandler):
            def do_POST(self):
                received.append((self.path, self.headers["Authorization"], json.loads(self.rfile.read(int(self.headers["Content-Length"])))))
                self.send_response(200)
                self.end_headers()
                self.wfile.write(b'{"accepted":{"limits":0,"tokens":1},"rejected":0}')

            def log_message(self, *args):
                pass

        server = http.server.HTTPServer(("127.0.0.1", 0), Handler)
        thread = threading.Thread(target=server.handle_request)
        thread.start()
        try:
            reply = SCRIPT.post(f"http://127.0.0.1:{server.server_port}", "a" * 43, bundle)
            self.assertEqual(reply["accepted"]["tokens"], 1)
        finally:
            thread.join(timeout=5)
            server.server_close()
        self.assertEqual(received[0][0], "/v1/usage")
        self.assertEqual(received[0][2], bundle)

    def test_redirect_is_refused_and_remote_http_is_refused(self):
        self.token()
        bundle, _ = self.build()
        with self.assertRaises(ValueError):
            SCRIPT.post("http://mini.example", "a" * 43, bundle)
        self.assertIsNone(SCRIPT.NoRedirect().redirect_request(None, None, 302, "", {}, "https://elsewhere.example"))

    def test_batch_and_file_bounds(self):
        self.token()
        bundle, _ = self.build()
        bundle["tokens"] *= 5001
        bundle["limits"] = [{"dummy": True}]
        pages = list(SCRIPT.batches(bundle))
        self.assertEqual([len(page["limits"]) + len(page["tokens"]) for page in pages], [5000, 2])
        self.assertTrue(all(len(SCRIPT.encode(page)) < SCRIPT.MAX_BYTES for page in pages))
        bundle["tokens"] *= 11
        with self.assertRaises(ValueError):
            SCRIPT.encode(bundle)

    def test_failed_upload_does_not_advance_state(self):
        self.token()
        args = ["--database", str(self.database), "--key-file", str(self.home / "sync-key"), "--url", "https://mini.example"]
        with mock.patch.dict(os.environ, {"RINGBAR_SYNC_KEY": "a" * 43}), mock.patch.object(SCRIPT, "post", side_effect=ValueError("private-error")), contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(io.StringIO()) as errors:
            self.assertEqual(SCRIPT.main(args), 1)
        state = json.loads((self.home / "sync-state.json").read_text())
        self.assertIsNone(state["last_sent"])
        self.assertNotIn("private-error", errors.getvalue())


if __name__ == "__main__":
    unittest.main()
