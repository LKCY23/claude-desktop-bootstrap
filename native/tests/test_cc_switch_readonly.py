"""Unit tests for daily/cc_switch_readonly.py (read-only, zero-secret guarantee)."""
import importlib.util
import json
import sqlite3
import tempfile
import unittest
from pathlib import Path

MODULE_PATH = Path(__file__).resolve().parents[2] / "daily" / "cc_switch_readonly.py"
SPEC = importlib.util.spec_from_file_location("cc_switch_readonly", MODULE_PATH)
mod = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(mod)


class CCSwitchReadonlyTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.cc_dir = self.root / "cc-switch"
        self.claude_dir = self.root / "claude"
        self.cc_dir.mkdir()
        self.claude_dir.mkdir()

    def _create_db(self):
        db = self.cc_dir / "cc-switch.db"
        conn = sqlite3.connect(db)
        conn.execute(
            "CREATE TABLE providers (id TEXT, app_type TEXT, name TEXT, is_current INTEGER, settings_config TEXT, website_url TEXT, notes TEXT)"
        )
        conn.execute(
            "CREATE TABLE proxy_request_logs (session_id TEXT, app_type TEXT, provider_id TEXT, model TEXT, created_at INTEGER)"
        )
        conn.execute(
            "INSERT INTO providers VALUES (?, 'claude', ?, 1, ?, ?, ?)",
            ("prov-1", "DeepSeek", '{"api_key":"SUPER_SECRET_KEY_123"}', "https://secret.example", "private note"),
        )
        conn.execute(
            "INSERT INTO proxy_request_logs VALUES (?, 'claude', ?, ?, ?)",
            ("11111111-2222-3333-4444-555555555555", "prov-1", "deepseek-flash", 1794646066),
        )
        conn.commit()
        conn.close()

    def test_reads_proxy_mode_and_session_attribution_without_secrets(self):
        (self.cc_dir / "settings.json").write_text(json.dumps({"claudeConfigDir": str(self.claude_dir)}))
        (self.cc_dir / "live-state.json").write_text(
            json.dumps({"version": 1, "apps": {"claude": {"mode": "proxy", "proxy_route": "prov-1"}}})
        )
        self._create_db()

        res = mod.inspect_cc_switch(self.cc_dir, self.claude_dir)
        dumped = json.dumps(res)

        self.assertTrue(res["available"])
        self.assertTrue(res["targetConfigMatched"])
        self.assertEqual(res["mode"], "proxy")
        self.assertEqual(res["activeProviderName"], "DeepSeek")
        self.assertEqual(res["totalProxySessions"], 1)
        self.assertEqual(len(res["sessionAttributions"]), 1)
        self.assertEqual(res["sessionAttributions"][0]["providerName"], "DeepSeek")
        self.assertNotIn("SUPER_SECRET_KEY_123", dumped)
        self.assertNotIn("secret.example", dumped)
        self.assertNotIn("private note", dumped)

    def test_missing_directory_returns_unavailable_cleanly(self):
        res = mod.inspect_cc_switch(self.root / "does-not-exist", self.claude_dir)
        self.assertFalse(res["available"])
        self.assertIsNone(res["error"])


if __name__ == "__main__":
    unittest.main()
