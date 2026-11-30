#!/bin/bash
# Builds Claude Bootstrap v3 into an ephemeral temp dir, runs real macOS Accessibility (AXUIElement)
# GUI smoke tests (strictly read-only), optionally saves screenshots to a given directory,
# and always unregisters + deletes the temporary .app on exit so zero extra copies linger.
set -euo pipefail

REPO=$(cd "$(dirname "$0")/.." && pwd)
EVIDENCE_DIR="${1:-}"
LSR="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"

STAGE=$(mktemp -d "${TMPDIR:-/tmp}/bootstrap-ax-smoke.XXXXXX")
cleanup() {
    if [ -d "$STAGE/Claude Bootstrap.app" ]; then
        "$LSR" -u "$STAGE/Claude Bootstrap.app" 2>/dev/null || true
    fi
    rm -rf "$STAGE"
}
trap cleanup EXIT

bash "$REPO/scripts/build-app.sh" "$STAGE" >/dev/null

ARGS=(--app "$STAGE/Claude Bootstrap.app")
if [ -n "$EVIDENCE_DIR" ]; then
    mkdir -p "$EVIDENCE_DIR"
    ARGS+=(--screenshots "$EVIDENCE_DIR" --report "$EVIDENCE_DIR/ax-smoke-report.json")
fi

swift "$REPO/scripts/smoke-gui-ax.swift" "${ARGS[@]}"
