# Claude Bootstrap v3 Native macOS Console

Clean, zero-config native macOS SwiftUI console (`NavigationSplitView` + `Form.formStyle(.grouped)` + `NSPopover` menu bar) talking directly to official **`claude-config v0.12.0`**, standalone **`claude-reach`**, read-only **`CC Switch`**, **`daily/usage.py`**, **`Claude Link`**, and **`PDFTool.swift`**.

## Build & Self-Test (Isolated, Zero Path Flags)

```bash
bash scripts/build-app.sh /private/tmp/bootstrap-v3-out
```

This single command:
1. Generates the reproducible terracotta macOS Squircle `.icns` icon (`scripts/generate-app-icon.swift`).
2. Compiles the native macOS PDFKit helper (`native/PDFTool.swift` -> `BootstrapPDF`).
3. Compiles the SwiftUI console (`native/src/*.swift` -> `ClaudeBootstrap`).
4. Bundles read-only helpers (`daily/usage.py`, `daily/cc_switch_readonly.py`).
5. Signs and verifies with `codesign --verify --deep --strict`.
6. Runs `ClaudeBootstrap --self-test` and `BootstrapPDF --version`.

It never modifies `~/Applications/Claude Bootstrap.app`, `/Applications/Claude.app`, or any live config.

## Real GUI Accessibility Smoke Test (Mac mini)

```bash
bash scripts/run-gui-smoke.sh /private/tmp/bootstrap-ax-evidence
```

Builds into an ephemeral temporary directory, launches the real SwiftUI app (read-only), drives all 5 tabs and window close/reopen/quit lifecycle via macOS `AXUIElement`, saves window screenshots + JSON report, and automatically unregisters and removes the temporary `.app` on exit.

## Visual Preview Capture

```bash
"/private/tmp/bootstrap-v3-out/Claude Bootstrap.app/Contents/MacOS/ClaudeBootstrap" --render-preview /private/tmp/bootstrap-previews
```

## Architecture Principles

- **Zero CLI ceremony**: Auto-discovers `~/.claude-config-tool/machine.yaml`, `~/.local/bin/claude-config`, `/Applications/Claude.app`, `~/.claude`, `~/.cc-switch`, `~/Library/LaunchAgents/io.claudespace.reach.plist`, and `/Applications/Claude Link.app` (with optional overrides in Diagnostics -> Paths).
- **Zero G2 fork dependency**: Calls standard `claude-config v0.12.0` (`app-profile`, `plan`, `apply`, `rollback`, `doctor --no-save`, `runs`, `plugin list`, `data status`) directly.
- **Zero production test bots**: No `#if BOOTSTRAP_ACCEPTANCE` UI auto-clickers baked into app views.
- **Zero secret exposure**: CC Switch inspection uses read-only SQLite URI (`?mode=ro&immutable=1`) and never selects `settings_config`, `website_url`, `notes`, or credentials.
