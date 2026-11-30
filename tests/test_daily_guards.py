"""Unit tests for daily/pdf_read_hook.py and daily/context_guard.py."""
import importlib.util
import json
import os
import sqlite3
import stat
import tempfile
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parents[1]


def load_mod(name: str, rel: str):
    spec = importlib.util.spec_from_file_location(name, REPO / rel)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


pdf_hook = load_mod("pdf_read_hook", "daily/pdf_read_hook.py")
ctx_guard = load_mod("context_guard", "daily/context_guard.py")


class DailyGuardsTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)

    def make_fake_pdf_tool(self, pages: int) -> str:
        script = self.root / "fake-pdf-tool"
        script.write_text(f"#!/bin/sh\necho 'Pages: {pages}'\n", encoding="utf-8")
        script.chmod(0o755)
        return str(script)

    def test_pdf_hook_autofills_small_and_large_pdfs_and_ignores_non_pdfs(self):
        pdf = self.root / "sample.pdf"
        pdf.write_bytes(b"%PDF-1.7\nfixture\n")
        txt = self.root / "note.txt"
        txt.write_text("hello", encoding="utf-8")

        # Small PDF (6 pages) -> pages: "1-6"
        res_small = pdf_hook.handle_hook(
            {"tool_name": "Read", "tool_input": {"file_path": str(pdf)}},
            tool_bin=self.make_fake_pdf_tool(6),
        )
        self.assertEqual(res_small["hookSpecificOutput"]["updatedInput"]["pages"], "1-6")
        self.assertNotIn("additionalContext", res_small["hookSpecificOutput"])

        # Large PDF (42 pages) -> pages: "1-10" + context
        res_large = pdf_hook.handle_hook(
            {"tool_name": "Read", "tool_input": {"file_path": str(pdf)}},
            tool_bin=self.make_fake_pdf_tool(42),
        )
        self.assertEqual(res_large["hookSpecificOutput"]["updatedInput"]["pages"], "1-10")
        self.assertIn("42 pages", res_large["hookSpecificOutput"]["additionalContext"])

        # Explicit pages untouched
        self.assertIsNone(
            pdf_hook.handle_hook(
                {"tool_name": "Read", "tool_input": {"file_path": str(pdf), "pages": "3-4"}},
                tool_bin=self.make_fake_pdf_tool(6),
            )
        )
        # Non-PDF untouched
        self.assertIsNone(
            pdf_hook.handle_hook(
                {"tool_name": "Read", "tool_input": {"file_path": str(txt)}},
                tool_bin=self.make_fake_pdf_tool(6),
            )
        )

    def make_cc_switch_db(self, claude_name: str, desktop_name: str) -> Path:
        db = self.root / "cc-switch.db"
        if db.exists():
            db.unlink()
        conn = sqlite3.connect(str(db))
        conn.execute("CREATE TABLE providers (id TEXT, app_type TEXT, name TEXT, is_current INT)")
        conn.execute("INSERT INTO providers VALUES ('1', 'claude', ?, 1)", (claude_name,))
        conn.execute("INSERT INTO providers VALUES ('2', 'claude-desktop', ?, 1)", (desktop_name,))
        conn.commit()
        conn.close()
        return db

    def test_context_guard_calculates_deepseek_and_minimax_and_clears_conflict_env(self):
        settings = self.root / "settings.json"
        rules = self.root / "context-models.json"
        settings.write_text(json.dumps({
            "env": {
                "ANTHROPIC_BASE_URL": "http://127.0.0.1:15721",
                "ANTHROPIC_AUTH_TOKEN": "FAKE_SECRET_STAY_INTACT",
                "ANTHROPIC_DEFAULT_SONNET_MODEL": "claude-sonnet-5[1m]",
                "ANTHROPIC_DEFAULT_OPUS_MODEL": "claude-opus-5[1m]",
                "ANTHROPIC_DEFAULT_HAIKU_MODEL": "claude-haiku-5-5",
                "ANTHROPIC_DEFAULT_SONNET_MODEL_DESCRIPTION": "DeepSeek · deepseek-flash · 1M",
                "CLAUDE_CODE_AUTO_COMPACT_WINDOW": "1000000",
            }
        }), encoding="utf-8")
        db = self.make_cc_switch_db("ExampleProxy", "DeepSeek")

        before = ctx_guard.inspect_state(settings, rules, db)
        self.assertEqual(before["matchedProfileKey"], "deepseek")
        self.assertEqual(before["conflictingEnvValue"], "1000000")
        self.assertFalse(before["inSync"])

        after = ctx_guard.apply_context_guard(settings, rules, db)
        self.assertTrue(after["inSync"])
        self.assertEqual(after["removedConflictingEnv"], "1000000")
        self.assertEqual(after["currentTopLevelWindow"], 200000)

        saved = json.loads(settings.read_text(encoding="utf-8"))
        self.assertEqual(saved["env"]["ANTHROPIC_AUTH_TOKEN"], "FAKE_SECRET_STAY_INTACT")
        self.assertNotIn("CLAUDE_CODE_AUTO_COMPACT_WINDOW", saved["env"])
        self.assertEqual(saved["modelSettings"]["claude-sonnet-5[1m]"]["autoCompactWindow"], 815489)
        self.assertEqual(saved["modelSettings"]["claude-haiku-5-5"]["autoCompactWindow"], 200000)

        # Switch to MiniMax (512K cap for 1m, ~197K for haiku)
        saved["env"].pop("ANTHROPIC_DEFAULT_SONNET_MODEL_DESCRIPTION", None)
        settings.write_text(json.dumps(saved), encoding="utf-8")
        db_mm = self.make_cc_switch_db("MiniMax", "MiniMax")
        mm = ctx_guard.apply_context_guard(settings, rules, db_mm)
        self.assertEqual(mm["matchedProfileKey"], "minimax")
        saved_mm = json.loads(settings.read_text(encoding="utf-8"))
        self.assertEqual(saved_mm["modelSettings"]["claude-sonnet-5[1m]"]["autoCompactWindow"], 524288)
        self.assertEqual(saved_mm["modelSettings"]["claude-haiku-5-5"]["autoCompactWindow"], 197160)

        # Clear restores cleanly
        cleared = ctx_guard.clear_context_guard(settings, rules, db_mm)
        self.assertIsNone(cleared["currentTopLevelWindow"])

    def test_pdf_hook_install_and_remove_preserves_other_hooks(self):
        settings = self.root / "settings.json"
        rules = self.root / "context-models.json"
        db = self.make_cc_switch_db("DeepSeek", "DeepSeek")
        settings.write_text(json.dumps({
            "env": {"ANTHROPIC_BASE_URL": "http://127.0.0.1:15721"},
            "hooks": {"PreToolUse": [{"matcher": "Bash", "hooks": [{"type": "command", "command": "echo other"}]}]},
        }), encoding="utf-8")
        hooks_dir = self.root / "claude-bootstrap/hooks"
        st = ctx_guard.install_pdf_hook(settings, rules, db, REPO / "daily/pdf_read_hook.py", hooks_dir)
        self.assertTrue(st["pdfHookEnabled"])
        saved = json.loads(settings.read_text(encoding="utf-8"))
        self.assertEqual(len(saved["hooks"]["PreToolUse"]), 2)

        # Idempotent re-install does not duplicate
        ctx_guard.install_pdf_hook(settings, rules, db, REPO / "daily/pdf_read_hook.py", hooks_dir)
        saved2 = json.loads(settings.read_text(encoding="utf-8"))
        self.assertEqual(len(saved2["hooks"]["PreToolUse"]), 2)

        # Remove keeps unrelated Bash hook intact
        st2 = ctx_guard.remove_pdf_hook(settings, rules, db)
        self.assertFalse(st2["pdfHookEnabled"])
        saved3 = json.loads(settings.read_text(encoding="utf-8"))
        self.assertEqual(len(saved3["hooks"]["PreToolUse"]), 1)
        self.assertEqual(saved3["hooks"]["PreToolUse"][0]["matcher"], "Bash")


if __name__ == "__main__":
    unittest.main()
