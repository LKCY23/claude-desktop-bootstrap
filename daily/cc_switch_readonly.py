#!/usr/bin/env python3
"""Read-only, zero-secret inspector for local CC Switch state and proxy logs."""
import json
import os
import sqlite3
import sys
from pathlib import Path
from urllib.parse import quote


def inspect_cc_switch(cc_dir: Path, claude_config_dir: Path) -> dict:
    result = {
        "available": False,
        "mode": "unknown",
        "activeProviderName": None,
        "proxyRouteId": None,
        "targetConfigMatched": False,
        "sessionAttributions": [],
        "totalProxySessions": 0,
        "error": None,
    }
    if not cc_dir.is_dir():
        return result

    settings_path = cc_dir / "settings.json"
    live_path = cc_dir / "live-state.json"
    db_path = cc_dir / "cc-switch.db"

    effective_claude_dir = (Path.home() / ".claude").resolve()
    if settings_path.is_file() and not settings_path.is_symlink():
        try:
            settings = json.loads(settings_path.read_text(encoding="utf-8"))
            raw_dir = settings.get("claudeConfigDir")
            if isinstance(raw_dir, str) and raw_dir.strip():
                effective_claude_dir = Path(os.path.expanduser(raw_dir)).resolve()
        except (OSError, ValueError):
            pass

    result["targetConfigMatched"] = effective_claude_dir == claude_config_dir.resolve()
    result["available"] = True

    proxy_route_id = None
    if live_path.is_file() and not live_path.is_symlink():
        try:
            live = json.loads(live_path.read_text(encoding="utf-8"))
            apps = live.get("apps") if isinstance(live.get("apps"), dict) else live
            claude_state = apps.get("claude") if isinstance(apps, dict) else None
            if isinstance(claude_state, dict):
                mode = claude_state.get("mode")
                if mode in ("proxy", "direct"):
                    result["mode"] = mode
                route = claude_state.get("proxy_route") or claude_state.get("provider_id")
                if isinstance(route, str) and route.strip():
                    proxy_route_id = route.strip()
                    result["proxyRouteId"] = proxy_route_id
        except (OSError, ValueError):
            pass

    if not db_path.is_file() or db_path.is_symlink():
        return result

    # Strictly read-only SQLite URI; NEVER select settings_config, website_url, notes, or keys.
    uri = f"file:{quote(str(db_path))}?mode=ro&immutable=1"
    try:
        conn = sqlite3.connect(uri, uri=True, timeout=2.0)
        try:
            cur = conn.cursor()
            if proxy_route_id:
                row = cur.execute(
                    "SELECT name FROM providers WHERE id = ? AND app_type = 'claude' LIMIT 1",
                    (proxy_route_id,),
                ).fetchone()
                if row and isinstance(row[0], str):
                    result["activeProviderName"] = row[0]
            if result["activeProviderName"] is None:
                row = cur.execute(
                    "SELECT name FROM providers WHERE app_type = 'claude' AND is_current = 1 LIMIT 1"
                ).fetchone()
                if row and isinstance(row[0], str):
                    result["activeProviderName"] = row[0]

            total_row = cur.execute(
                "SELECT COUNT(DISTINCT session_id) FROM proxy_request_logs "
                "WHERE app_type = 'claude' AND session_id IS NOT NULL AND session_id != ''"
            ).fetchone()
            if total_row and isinstance(total_row[0], int):
                result["totalProxySessions"] = total_row[0]

            rows = cur.execute(
                """
                SELECT l.session_id,
                       COALESCE(p.name, l.provider_id) AS provider_name,
                       l.model,
                       COUNT(*) AS request_count,
                       MAX(l.created_at) AS last_seen
                FROM proxy_request_logs l
                LEFT JOIN providers p ON p.id = l.provider_id AND p.app_type = 'claude'
                WHERE l.app_type = 'claude' AND l.session_id IS NOT NULL AND l.session_id != ''
                GROUP BY l.session_id
                ORDER BY last_seen DESC
                LIMIT 20
                """
            ).fetchall()
            attributions = []
            for session_id, provider_name, model, req_count, last_seen in rows:
                attributions.append({
                    "sessionId": str(session_id),
                    "providerName": str(provider_name or "unknown"),
                    "model": str(model or ""),
                    "requestCount": int(req_count or 0),
                    "lastSeen": int(last_seen or 0),
                })
            result["sessionAttributions"] = attributions
        finally:
            conn.close()
    except sqlite3.Error as exc:
        result["error"] = f"sqlite_readonly_error: {exc.__class__.__name__}"

    return result


def main() -> int:
    cc_dir = Path(sys.argv[1]) if len(sys.argv) > 1 else Path.home() / ".cc-switch"
    claude_dir = Path(sys.argv[2]) if len(sys.argv) > 2 else Path.home() / ".claude"
    print(json.dumps(inspect_cc_switch(cc_dir, claude_dir), ensure_ascii=False))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
