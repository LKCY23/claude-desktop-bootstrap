"""Unit tests for daily/usage.py (bounded, read-only local JSONL token usage)."""
import importlib.util
import json
import tempfile
import unittest
from pathlib import Path

MODULE_PATH = Path(__file__).resolve().parents[2] / "daily" / "usage.py"
SPEC = importlib.util.spec_from_file_location("daily_usage", MODULE_PATH)
usage = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(usage)


class DailyUsageTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name).resolve()

    def test_aggregates_deduplicates_and_supersedes_snapshots(self):
        proj = self.root / "proj-a"
        proj.mkdir()
        records = [
            {
                "type": "assistant",
                "sessionId": "sess-1",
                "timestamp": "2026-11-27T10:00:00Z",
                "message": {
                    "id": "msg-1",
                    "model": "claude-sonnet-5[1m]",
                    "content": "SECRET_TRANSCRIPT_TEXT",
                    "usage": {
                        "input_tokens": 100,
                        "output_tokens": 20,
                        "cache_creation_input_tokens": 50,
                        "cache_read_input_tokens": 200,
                    },
                },
            },
            # Later snapshot for same (sessionId, message.id) supersedes earlier
            {
                "type": "assistant",
                "sessionId": "sess-1",
                "timestamp": "2026-11-27T10:00:05Z",
                "message": {
                    "id": "msg-1",
                    "model": "claude-sonnet-5[1m]",
                    "usage": {
                        "input_tokens": 100,
                        "output_tokens": 45,
                        "cache_creation_input_tokens": 50,
                        "cache_read_input_tokens": 200,
                    },
                },
            },
            # Exact duplicate is ignored
            {
                "type": "assistant",
                "sessionId": "sess-1",
                "timestamp": "2026-11-27T10:00:05Z",
                "message": {
                    "id": "msg-1",
                    "model": "claude-sonnet-5[1m]",
                    "usage": {
                        "input_tokens": 100,
                        "output_tokens": 45,
                        "cache_creation_input_tokens": 50,
                        "cache_read_input_tokens": 200,
                    },
                },
            },
        ]
        (proj / "session.jsonl").write_text("\n".join(json.dumps(r) for r in records) + "\n")

        res = usage.inspect(
            [{"sourceRef": "claude-code", "root": str(self.root)}],
            "2026-11-20T00:00:00Z",
            "2026-11-29T00:00:00Z",
            "Asia/Shanghai",
        )
        self.assertEqual(res["status"], "ready")
        self.assertEqual(res["sessions"], 1)
        self.assertEqual(res["messages"], 1)
        self.assertEqual(res["observedTotals"]["output_tokens"], 45)
        self.assertEqual(res["counts"]["superseded"], 1)
        self.assertEqual(res["counts"]["duplicates"], 1)
        self.assertFalse(res["rawContentIncluded"])
        self.assertNotIn("SECRET_TRANSCRIPT_TEXT", json.dumps(res))

    def test_empty_directory_returns_no_records(self):
        res = usage.inspect(
            [{"sourceRef": "claude-code", "root": str(self.root)}],
            "2026-11-20T00:00:00Z",
            "2026-11-29T00:00:00Z",
            "UTC",
        )
        self.assertEqual(res["status"], "no-records")
        self.assertEqual(res["messages"], 0)


if __name__ == "__main__":
    unittest.main()
