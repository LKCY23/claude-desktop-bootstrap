#!/usr/bin/env python3
"""Data-driven Claude Code context protection (autoCompactWindow) + PDF Read hook manager.

- Reads CC Switch provider metadata read-only (never touches secrets or writes cc-switch.db).
- Uses an editable JSON catalog (~/.local/share/claude-bootstrap/context-models.json).
- Atomically writes conservative `autoCompactWindow` and per-model `modelSettings`
  into ~/.claude/settings.json, and removes conflicting env.CLAUDE_CODE_AUTO_COMPACT_WINDOW.
- Manages the idempotent PDF PreToolUse Read hook entry in ~/.claude/settings.json.
"""
from __future__ import annotations

import argparse
import json
import os
import shutil
import sqlite3
import sys
import tempfile
from pathlib import Path

DEFAULT_STATE_DIR = Path.home() / ".local/share/claude-bootstrap"
DEFAULT_RULES_FILE = DEFAULT_STATE_DIR / "context-models.json"
DEFAULT_HOOKS_DIR = DEFAULT_STATE_DIR / "hooks"
DEFAULT_SETTINGS_FILE = Path.home() / ".claude/settings.json"
DEFAULT_CC_SWITCH_DB = Path.home() / ".cc-switch/cc-switch.db"

HOOK_MARKER = "claude-bootstrap/hooks/pdf_read_hook.py"

DEFAULT_CATALOG = {
    "schemaVersion": 1,
    "bufferTokens": 33000,
    "providers": {
        "deepseek": {
            "match": ["deepseek"],
            "label": "DeepSeek (1M 共享输出)",
            "models": {
                "1m": {"physicalContext": 1048576, "windowCap": 1000000, "maxOutput": 128000, "sharedOutput": True, "safetyMargin": 0.15},
                "haiku": {"physicalContext": 1048576, "windowCap": 200000, "maxOutput": 32000, "sharedOutput": True, "safetyMargin": 0.0},
            },
        },
        "kimi": {
            "match": ["kimi"],
            "label": "Kimi (1M / 262K 共享输出)",
            "models": {
                "1m": {"physicalContext": 1048576, "windowCap": 1000000, "maxOutput": 128000, "sharedOutput": True, "safetyMargin": 0.15},
                "haiku": {"physicalContext": 262144, "windowCap": 200000, "maxOutput": 32000, "sharedOutput": True, "safetyMargin": 0.0},
            },
        },
        "minimax": {
            "match": ["minimax"],
            "label": "MiniMax (512K 封顶 / M2.7 204K)",
            "models": {
                "1m": {"physicalContext": 1048576, "windowCap": 524288, "maxOutput": 128000, "sharedOutput": True, "safetyMargin": 0.15},
                "haiku": {"physicalContext": 204800, "windowCap": 200000, "maxOutput": 32000, "sharedOutput": True, "safetyMargin": 0.05},
            },
        },
        "default_3p": {
            "match": ["axon", "sub2api", "opencode", "bailian", "联通", "ai lab"],
            "label": "第三方 1M 代理（保守安全余量）",
            "models": {
                "1m": {"physicalContext": 1000000, "windowCap": 1000000, "maxOutput": 128000, "sharedOutput": True, "safetyMargin": 0.12},
                "haiku": {"physicalContext": 200000, "windowCap": 200000, "maxOutput": 32000, "sharedOutput": False, "safetyMargin": 0.0},
            },
        },
    },
}


def atomic_write_json(path: Path, data: dict, mode: int = 0o600) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    payload = (json.dumps(data, ensure_ascii=False, indent=2) + "\n").encode("utf-8")
    fd, tmp_name = tempfile.mkstemp(prefix=f".{path.name}.", dir=str(path.parent))
    try:
        os.fchmod(fd, mode)
        with os.fdopen(fd, "wb") as stream:
            stream.write(payload)
            stream.flush()
            os.fsync(stream.fileno())
        os.replace(tmp_name, path)
    finally:
        if os.path.exists(tmp_name):
            os.unlink(tmp_name)


def ensure_catalog(rules_file: Path) -> dict:
    if rules_file.is_file():
        try:
            loaded = json.loads(rules_file.read_text(encoding="utf-8"))
            if isinstance(loaded, dict) and isinstance(loaded.get("providers"), dict):
                return loaded
        except (OSError, ValueError):
            pass
    atomic_write_json(rules_file, DEFAULT_CATALOG, mode=0o644)
    return DEFAULT_CATALOG


def read_cc_switch_providers(db_path: Path) -> dict:
    result = {"claude": None, "claude-desktop": None}
    if not db_path.is_file():
        return result
    try:
        conn = sqlite3.connect(f"file:{db_path}?mode=ro", uri=True, timeout=2.0)
        try:
            cur = conn.cursor()
            for app_type in ("claude", "claude-desktop"):
                row = cur.execute(
                    "SELECT name FROM providers WHERE app_type = ? AND is_current = 1 LIMIT 1",
                    (app_type,),
                ).fetchone()
                if row and isinstance(row[0], str):
                    result[app_type] = row[0]
        finally:
            conn.close()
    except sqlite3.Error:
        pass
    return result


def compute_window(rule: dict, buffer_tokens: int) -> tuple[int, int]:
    physical = int(rule["physicalContext"])
    cap = int(rule.get("windowCap", 1000000))
    max_out = int(rule.get("maxOutput", 128000))
    shared = bool(rule.get("sharedOutput", True))
    margin = float(rule.get("safetyMargin", 0.15))
    usable = (physical - max_out) if shared else physical
    input_budget = int(usable * (1.0 - margin))
    window = min(cap, input_budget + buffer_tokens)
    window = max(64000, window)
    effective_compact_at = max(32000, window - buffer_tokens)
    return window, effective_compact_at


def match_provider_profile(catalog: dict, settings: dict, cc_providers: dict) -> tuple[str, dict, str]:
    env = settings.get("env") if isinstance(settings.get("env"), dict) else {}
    # Collect non-secret hints: model descriptions first (reflects actual upstream model), then CC Switch names.
    hints = []
    for key in (
        "ANTHROPIC_DEFAULT_SONNET_MODEL_DESCRIPTION",
        "ANTHROPIC_DEFAULT_OPUS_MODEL_DESCRIPTION",
        "CLAUDE_CODE_SUBAGENT_MODEL",
        "ANTHROPIC_DEFAULT_SONNET_MODEL",
        "ANTHROPIC_DEFAULT_OPUS_MODEL",
    ):
        val = env.get(key)
        if isinstance(val, str) and val.strip():
            hints.append(("settings", val.strip()))
    if cc_providers.get("claude-desktop"):
        hints.append(("cc-switch:claude-desktop", cc_providers["claude-desktop"]))
    if cc_providers.get("claude"):
        hints.append(("cc-switch:claude", cc_providers["claude"]))

    providers = catalog.get("providers") or {}
    for source, text in hints:
        lower = text.lower()
        for key, prof in providers.items():
            if key == "default_3p":
                continue
            patterns = prof.get("match") or []
            if any(isinstance(p, str) and p.lower() in lower for p in patterns):
                return key, prof, f"{text} ({source})"

    fallback = providers.get("default_3p") or DEFAULT_CATALOG["providers"]["default_3p"]
    label_src = cc_providers.get("claude") or cc_providers.get("claude-desktop") or "默认第三方代理"
    return "default_3p", fallback, label_src


def collect_target_models(settings: dict) -> list[tuple[str, str]]:
    """Return list of (claude_model_id, tier) where tier is '1m' or 'haiku'."""
    env = settings.get("env") if isinstance(settings.get("env"), dict) else {}
    seen: dict[str, str] = {}

    def add(name: str | None, tier: str) -> None:
        if isinstance(name, str) and name.strip():
            seen.setdefault(name.strip(), tier)

    add(env.get("ANTHROPIC_DEFAULT_OPUS_MODEL"), "1m")
    add(env.get("ANTHROPIC_DEFAULT_SONNET_MODEL"), "1m")
    add(env.get("ANTHROPIC_DEFAULT_FABLE_MODEL"), "1m")
    add(env.get("ANTHROPIC_DEFAULT_HAIKU_MODEL"), "haiku")
    # Also ensure canonical aliases work seamlessly
    for name in ("claude-opus-5[1m]", "claude-sonnet-5[1m]"):
        add(name, "1m")
    add("claude-haiku-4-5", "haiku")
    return list(seen.items())


def is_pdf_hook_installed(settings: dict) -> tuple[bool, str | None]:
    hooks = settings.get("hooks")
    if not isinstance(hooks, dict):
        return False, None
    pre = hooks.get("PreToolUse")
    if not isinstance(pre, list):
        return False, None
    for entry in pre:
        if not isinstance(entry, dict):
            continue
        for h in entry.get("hooks") or []:
            if isinstance(h, dict) and isinstance(h.get("command"), str) and HOOK_MARKER in h["command"]:
                return True, h["command"]
    return False, None


def inspect_state(settings_file: Path, rules_file: Path, db_path: Path) -> dict:
    catalog = ensure_catalog(rules_file)
    settings = {}
    if settings_file.is_file():
        try:
            settings = json.loads(settings_file.read_text(encoding="utf-8"))
        except (OSError, ValueError):
            settings = {}

    env = settings.get("env") if isinstance(settings.get("env"), dict) else {}
    base_url = env.get("ANTHROPIC_BASE_URL", "")
    is_third_party = isinstance(base_url, str) and (
        base_url.startswith("http://127.0.0.1") or base_url.startswith("http://localhost") or base_url.startswith("http://[::1]")
    )
    cc_providers = read_cc_switch_providers(db_path)
    profile_key, profile, matched_source = match_provider_profile(catalog, settings, cc_providers)
    buffer_tokens = int(catalog.get("bufferTokens", 33000))

    target_models = collect_target_models(settings)
    computed_models = {}
    summary_rows = []
    for model_id, tier in target_models:
        rule = (profile.get("models") or {}).get(tier) or (profile.get("models") or {}).get("1m")
        if not rule:
            continue
        win, compact_at = compute_window(rule, buffer_tokens)
        computed_models[model_id] = win
        summary_rows.append({
            "model": model_id,
            "tier": tier,
            "autoCompactWindow": win,
            "effectiveCompactAt": compact_at,
        })

    top_level_target = min(computed_models.values()) if computed_models else 200000
    current_top = settings.get("autoCompactWindow")
    current_model_settings = settings.get("modelSettings") if isinstance(settings.get("modelSettings"), dict) else {}
    conflict_env = env.get("CLAUDE_CODE_AUTO_COMPACT_WINDOW")

    in_sync = (
        is_third_party
        and conflict_env is None
        and current_top == top_level_target
        and all(
            isinstance(current_model_settings.get(m), dict)
            and current_model_settings[m].get("autoCompactWindow") == w
            for m, w in computed_models.items()
        )
    )

    pdf_hook_enabled, pdf_hook_cmd = is_pdf_hook_installed(settings)

    return {
        "status": "ok",
        "isThirdParty": is_third_party,
        "rulesFile": str(rules_file),
        "settingsFile": str(settings_file),
        "ccSwitchProviders": cc_providers,
        "matchedProfileKey": profile_key,
        "matchedProfileLabel": profile.get("label", profile_key),
        "matchedSource": matched_source,
        "bufferTokens": buffer_tokens,
        "targetTopLevelWindow": top_level_target,
        "currentTopLevelWindow": current_top,
        "conflictingEnvValue": str(conflict_env) if conflict_env is not None else None,
        "inSync": in_sync,
        "models": summary_rows,
        "pdfHookEnabled": pdf_hook_enabled,
        "pdfHookCommand": pdf_hook_cmd,
    }


def backup_settings_once(settings_file: Path) -> None:
    if not settings_file.is_file():
        return
    bak = settings_file.with_name(settings_file.name + ".before-context-guard.bak")
    if not bak.exists():
        shutil.copy2(settings_file, bak)
        os.chmod(bak, 0o600)


def apply_context_guard(settings_file: Path, rules_file: Path, db_path: Path) -> dict:
    info = inspect_state(settings_file, rules_file, db_path)
    if not settings_file.is_file():
        raise FileNotFoundError(f"settings.json not found: {settings_file}")
    backup_settings_once(settings_file)
    settings = json.loads(settings_file.read_text(encoding="utf-8"))

    if not info["isThirdParty"]:
        # Official 1P mode: release managed overrides cleanly
        return clear_context_guard(settings_file, rules_file, db_path)

    settings["autoCompactWindow"] = info["targetTopLevelWindow"]
    ms = settings.get("modelSettings") if isinstance(settings.get("modelSettings"), dict) else {}
    for row in info["models"]:
        entry = ms.get(row["model"]) if isinstance(ms.get(row["model"]), dict) else {}
        entry["autoCompactWindow"] = row["autoCompactWindow"]
        ms[row["model"]] = entry
    settings["modelSettings"] = ms

    removed_env = None
    if isinstance(settings.get("env"), dict) and "CLAUDE_CODE_AUTO_COMPACT_WINDOW" in settings["env"]:
        removed_env = settings["env"].pop("CLAUDE_CODE_AUTO_COMPACT_WINDOW")

    atomic_write_json(settings_file, settings, mode=0o600)
    updated = inspect_state(settings_file, rules_file, db_path)
    updated["removedConflictingEnv"] = removed_env
    return updated


def clear_context_guard(settings_file: Path, rules_file: Path, db_path: Path) -> dict:
    if not settings_file.is_file():
        raise FileNotFoundError(f"settings.json not found: {settings_file}")
    backup_settings_once(settings_file)
    settings = json.loads(settings_file.read_text(encoding="utf-8"))
    settings.pop("autoCompactWindow", None)
    if isinstance(settings.get("modelSettings"), dict):
        for model_key in list(settings["modelSettings"].keys()):
            entry = settings["modelSettings"][model_key]
            if isinstance(entry, dict):
                entry.pop("autoCompactWindow", None)
                if not entry:
                    settings["modelSettings"].pop(model_key, None)
        if not settings["modelSettings"]:
            settings.pop("modelSettings", None)
    atomic_write_json(settings_file, settings, mode=0o600)
    return inspect_state(settings_file, rules_file, db_path)


def install_pdf_hook(settings_file: Path, rules_file: Path, db_path: Path, hook_source: Path, hooks_dir: Path) -> dict:
    if not hook_source.is_file():
        raise FileNotFoundError(f"pdf_read_hook.py not found: {hook_source}")
    hooks_dir.mkdir(parents=True, exist_ok=True)
    target = hooks_dir / "pdf_read_hook.py"
    shutil.copy2(hook_source, target)
    os.chmod(target, 0o755)

    if not settings_file.is_file():
        raise FileNotFoundError(f"settings.json not found: {settings_file}")
    backup_settings_once(settings_file)
    settings = json.loads(settings_file.read_text(encoding="utf-8"))

    command = f"/usr/bin/python3 {target}"
    hooks = settings.get("hooks") if isinstance(settings.get("hooks"), dict) else {}
    pre = hooks.get("PreToolUse") if isinstance(hooks.get("PreToolUse"), list) else []
    # Remove any prior copy of our hook before inserting cleanly
    cleaned = []
    for entry in pre:
        if not isinstance(entry, dict):
            cleaned.append(entry)
            continue
        sub = [h for h in (entry.get("hooks") or []) if not (isinstance(h, dict) and isinstance(h.get("command"), str) and HOOK_MARKER in h["command"])]
        if sub:
            e2 = dict(entry)
            e2["hooks"] = sub
            cleaned.append(e2)
    cleaned.append({
        "matcher": "Read",
        "hooks": [{"type": "command", "command": command, "timeout": 10}],
    })
    hooks["PreToolUse"] = cleaned
    settings["hooks"] = hooks
    atomic_write_json(settings_file, settings, mode=0o600)
    return inspect_state(settings_file, rules_file, db_path)


def remove_pdf_hook(settings_file: Path, rules_file: Path, db_path: Path) -> dict:
    if not settings_file.is_file():
        raise FileNotFoundError(f"settings.json not found: {settings_file}")
    backup_settings_once(settings_file)
    settings = json.loads(settings_file.read_text(encoding="utf-8"))
    hooks = settings.get("hooks")
    if isinstance(hooks, dict) and isinstance(hooks.get("PreToolUse"), list):
        cleaned = []
        for entry in hooks["PreToolUse"]:
            if not isinstance(entry, dict):
                cleaned.append(entry)
                continue
            sub = [h for h in (entry.get("hooks") or []) if not (isinstance(h, dict) and isinstance(h.get("command"), str) and HOOK_MARKER in h["command"])]
            if sub:
                e2 = dict(entry)
                e2["hooks"] = sub
                cleaned.append(e2)
        if cleaned:
            hooks["PreToolUse"] = cleaned
        else:
            hooks.pop("PreToolUse", None)
        if not hooks:
            settings.pop("hooks", None)
    atomic_write_json(settings_file, settings, mode=0o600)
    return inspect_state(settings_file, rules_file, db_path)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=["inspect", "apply", "clear", "install-pdf-hook", "remove-pdf-hook"])
    parser.add_argument("--settings", type=Path, default=DEFAULT_SETTINGS_FILE)
    parser.add_argument("--rules", type=Path, default=DEFAULT_RULES_FILE)
    parser.add_argument("--cc-switch-db", type=Path, default=DEFAULT_CC_SWITCH_DB)
    parser.add_argument("--hooks-dir", type=Path, default=DEFAULT_HOOKS_DIR)
    parser.add_argument("--hook-source", type=Path, default=Path(__file__).resolve().parent / "pdf_read_hook.py")
    args = parser.parse_args()

    try:
        if args.action == "inspect":
            out = inspect_state(args.settings, args.rules, args.cc_switch_db)
        elif args.action == "apply":
            out = apply_context_guard(args.settings, args.rules, args.cc_switch_db)
        elif args.action == "clear":
            out = clear_context_guard(args.settings, args.rules, args.cc_switch_db)
        elif args.action == "install-pdf-hook":
            out = install_pdf_hook(args.settings, args.rules, args.cc_switch_db, args.hook_source, args.hooks_dir)
        else:
            out = remove_pdf_hook(args.settings, args.rules, args.cc_switch_db)
        print(json.dumps(out, ensure_ascii=False, indent=2))
        return 0
    except Exception as exc:
        print(json.dumps({"status": "error", "error": str(exc)}, ensure_ascii=False))
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
