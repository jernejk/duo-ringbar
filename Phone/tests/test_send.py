"""Temporary synthetic ledgers only. No CLI, network, device or account access."""
from pathlib import Path
import importlib.util
import sqlite3
import tempfile
import unittest
from unittest.mock import patch


spec = importlib.util.spec_from_file_location("send", Path(__file__).resolve().parents[1] / "send.py")
send = importlib.util.module_from_spec(spec)
spec.loader.exec_module(send)
HOUR = 1800000000


class SenderTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.path = Path(tmp.name) / "fixture.db"

    def create(self, sql):
        db = sqlite3.connect(self.path)
        try:
            db.executescript(sql)
        finally:
            db.close()

    def test_mac_counts_local_rows_and_cache_once(self):
        self.create(f"""
            PRAGMA application_id=0x52474248;
            CREATE TABLE token_buckets(hour INTEGER, input INTEGER, output INTEGER, cache_read INTEGER,
                                       cache_write INTEGER, reasoning INTEGER);
            CREATE TABLE metered_calls AS SELECT * FROM token_buckets;
            CREATE TABLE sync_tokens AS SELECT * FROM token_buckets;
            INSERT INTO token_buckets VALUES({HOUR},11,5,6,3,2),({HOUR}-3600,7,3,0,1,1),
                ({HOUR}-193*3600,100,3,5,8,0),({HOUR}+3600,100,3,5,8,0);
            INSERT INTO metered_calls VALUES({HOUR},1,2,3,4,0);
            INSERT INTO sync_tokens VALUES({HOUR},800,30,50,90,1);
        """)
        before = self.path.read_bytes()
        self.assertEqual(send.token_hours(self.path, False, HOUR + 55), [(HOUR - 3600, 11), (HOUR, 35)])
        self.assertEqual(self.path.read_bytes(), before)

    def test_windows_sums_both_cache_durations_once(self):
        self.create(f"""
            CREATE TABLE token_events(ts_utc TEXT, input INTEGER, output INTEGER, cache_read INTEGER,
                                      cache_write_5m INTEGER, cache_write_1h INTEGER, session_id TEXT);
            INSERT INTO token_events VALUES(strftime('%Y-%m-%dT%H:%M:%SZ',{HOUR},'unixepoch'),6,4,10,20,30,'ignored'),
                (strftime('%Y-%m-%dT%H:%M:%SZ',{HOUR}+60,'unixepoch'),2,3,4,5,6,'ignored');
        """)
        self.assertEqual(send.token_hours(self.path, True, HOUR + 90), [(HOUR, 90)])

    def test_windows_headlines_preserve_distinct_ids(self):
        items = ["claude-code:a:weekly_scoped_fable", "grok-bot:a:weekly",
                 "github-copilot:b:premium_interactions", "claude-code:a:weekly_all",
                 "codex:one%3Atwo:primary_10080"]
        ordered = sorted([{"id": item} for item in items], key=send.plan_priority)
        self.assertEqual([p["id"] for p in ordered], items[::-1])
        self.assertEqual(send.plan_priority({"id": "copilot-personal"}), 2)

    def test_unintended_destination_does_not_start_request(self):
        with patch.object(send.http.client, "HTTPSConnection") as connection:
            for url in ["http://demo.ts.net", "https://demo.ts.net.invalid", "https://user@demo.ts.net",
                        "https://example.invalid", "https://demo.ts.net/path", "https://demo.ts.net?arg"]:
                with self.assertRaises(ValueError):
                    send.send(url, {})
            connection.assert_not_called()


if __name__ == "__main__":
    unittest.main()
