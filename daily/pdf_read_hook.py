#!/usr/bin/env python3
"""Claude Code PreToolUse hook for Read: auto-fill PDF page ranges using native BootstrapPDF.

For 1-10 page PDFs without an explicit `pages` parameter, automatically sets
`pages: "1-N"`. For larger PDFs (>10 pages), sets `pages: "1-10"` and adds
context noting the total page count so subsequent Read calls can paginate.
Never blocks non-PDF reads or fails closed on unreadable files.
"""
from __future__ import annotations

import json
import os
import re
import subprocess
import sys
from pathlib import Path

MAX_PDF_BYTES = 20 * 1024 * 1024
AUTO_MAX_PAGES = 10


def find_bootstrap_pdf() -> str | None:
    override = os.environ.get("BOOTSTRAP_PDF_BIN")
    if override and os.path.isfile(override) and os.access(override, os.X_OK):
        return override
    candidates = [
        Path.home() / "Applications/Claude Bootstrap.app/Contents/MacOS/BootstrapPDF",
        Path("/Applications/Claude Bootstrap.app/Contents/MacOS/BootstrapPDF"),
    ]
    for path in candidates:
        if path.is_file() and os.access(path, os.X_OK):
            return str(path)
    return None


def pdf_page_count(pdf_path: Path, tool_bin: str) -> int | None:
    try:
        res = subprocess.run(
            [tool_bin, "--compat", "pdfinfo", str(pdf_path)],
            capture_output=True,
            text=True,
            timeout=5,
            check=False,
        )
    except (OSError, subprocess.SubprocessError):
        return None
    if res.returncode != 0:
        return None
    match = re.search(r"^Pages:\s*(\d+)\s*$", res.stdout, re.MULTILINE)
    if not match:
        return None
    count = int(match.group(1))
    return count if count > 0 else None


def handle_hook(payload: dict, tool_bin: str | None = None) -> dict | None:
    if not isinstance(payload, dict) or payload.get("tool_name") != "Read":
        return None
    tool_input = payload.get("tool_input")
    if not isinstance(tool_input, dict):
        return None
    if tool_input.get("pages"):
        return None
    raw_path = tool_input.get("file_path")
    if not isinstance(raw_path, str) or not raw_path.lower().endswith(".pdf"):
        return None
    pdf_path = Path(raw_path)
    if not pdf_path.is_absolute():
        cwd = payload.get("cwd")
        if isinstance(cwd, str) and cwd:
            pdf_path = Path(cwd) / pdf_path
        else:
            return None
    try:
        real = pdf_path.resolve(strict=True)
        st = real.stat()
    except OSError:
        return None
    if not real.is_file() or st.st_size <= 0 or st.st_size > MAX_PDF_BYTES:
        return None

    binary = tool_bin or find_bootstrap_pdf()
    if not binary:
        return None
    pages = pdf_page_count(real, binary)
    if not pages:
        return None

    updated = dict(tool_input)
    if pages <= AUTO_MAX_PAGES:
        updated["pages"] = f"1-{pages}"
        out = {
            "hookSpecificOutput": {
                "hookEventName": "PreToolUse",
                "permissionDecision": "allow",
                "updatedInput": updated,
            }
        }
        return out

    updated["pages"] = f"1-{AUTO_MAX_PAGES}"
    return {
        "hookSpecificOutput": {
            "hookEventName": "PreToolUse",
            "permissionDecision": "allow",
            "updatedInput": updated,
            "additionalContext": (
                f"PDF has {pages} pages; automatically reading pages 1-{AUTO_MAX_PAGES} first. "
                f"Pass pages=\"11-20\" etc. in follow-up Read calls to inspect more pages."
            ),
        }
    }


def main() -> int:
    try:
        raw = sys.stdin.read()
        if not raw.strip():
            return 0
        payload = json.loads(raw)
        result = handle_hook(payload)
        if result is not None:
            sys.stdout.write(json.dumps(result, ensure_ascii=False) + "\n")
    except Exception:
        # Never block normal Read tool execution if the hook encounters an error.
        return 0
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
