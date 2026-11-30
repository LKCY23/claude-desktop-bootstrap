# DESIGN.md — Claude Bootstrap v3 Native macOS Contract

## 1. Surface & Mode
- **Scenario**: Native macOS Daily Utility Console (`Claude Bootstrap`)
- **Visual Direction**: Authentic Apple macOS HIG (mirroring `Claude Link` craft): frosted translucent `NavigationSplitView` sidebar (`.listStyle(.sidebar)`), unified `NSToolbar` with `.navigationTitle` + `.navigationSubtitle`, native `Form { ... }.formStyle(.grouped)` detail views, and a crisp transient `328pt` `NSPopover` menu bar companion.
- **Brand Identity**: Warm Terracotta accent (`#C2572C` Light / `#E57D52` Dark) via `.tint`, Apple-style `AppleIconBadge` SF Symbol badges, and subtle `accent.opacity(0.08)` hero wash—distinct from Claude Link's cobalt blue (`#006BDB`) while belonging to the same sibling utility family.

## 2. Native Materials & Semantic Tokens
- **Window & Sidebar**: Native `.windowBackgroundColor`, sidebar vibrancy, unified titlebar (`NSWindow.ToolbarStyle.unified`), minimum window `840×580`, default `960×640`.
- **Grouped Sections**: Native `Form { ... }.formStyle(.grouped)` with system hairline dividers (no box-inside-box nested cards, no 1px custom borders around every block).
- **Semantic Status**: Native `Color.green` (online / ready / synced), `Color.orange` (warning / dirty / crash-loop), `Color.red` (blocked / error), `Color.secondary` (idle / unavailable).

## 3. Typography & Numeric Discipline
- **Hierarchy**: Native semantic styles (`.title3.semibold`, `.headline`, `.body`, `.callout`, `.caption`, `.caption2`).
- **Tabular Numerals**: `.monospacedDigit()` / `.monospaced()` on all token counts, session counts, versions, ports, timestamps, run IDs, and paths.

## 4. Zero-Config & Clean Architecture Rules
- **Auto-Discovery First**: Discover `~/.claude-config-tool/machine.yaml`, `~/.local/bin/claude-config` (`v0.12.0+`), `/Applications/Claude.app`, `~/.claude`, `~/.cc-switch`, `~/Library/LaunchAgents/io.claudespace.reach.plist`, and `/Applications/Claude Link.app` automatically. Optional overrides live in a clean Paths sheet—never require 20 CLI flags to build or launch.
- **No Test Bots in Production UI**: Zero `#if BOOTSTRAP_ACCEPTANCE` auto-clicker blocks inside production SwiftUI views. Unit tests live in `--self-test`; visual preview capture lives in `--render-preview <dir>`.
- **Honest Boundaries**: Never expose secrets (`settings_config`, API keys, tokens). Never ship broken Desktop `5.x`-only patch toggles on Desktop `7.x`. Always label unverified or out-of-scope features honestly.
- **Safe Window & Quit Lifecycle**: Closing the main window hides it and keeps the menu bar icon alive; reopening restores the single window. Quitting (`⌘Q` or Popover `退出`) refuses to interrupt an in-flight `apply`/`rollback` write transaction; Reach service lifecycle remains independent of Bootstrap quitting.

## 5. Reach Mobile Pairing & QR Handoff Contract (`Operate` Refinement)
- **Primary Task**: Computer generates a one-time pairing credential; user pairs from **iPhone Safari / PWA** (zero typing via QR auto-login `#pair=`, with clean manual copy fallback).
- **Surface A — macOS Pairing Sheet (`ReachPairingSheet`, `520pt` width)**:
  - **2-Column Split**: Left `188pt` pure-white quiet-zone QR card (`152×152pt` crisp `CIQRCodeGenerator` vector-scaled nearest-neighbor bitmap encoding `<origin>/#pair=<code>`) + live `.monospacedDigit()` countdown (`剩余 04:58`) and inline `重新生成` icon button; Right flex column with two quiet manual copy rows (`访问地址` + `复制`; `一次性配对码` masked/toggleable + `复制`) and honest scope status (`公网 HTTPS · 登录态保持 14 天` vs `仅本机回环 · 30 分钟`).
  - **Footer Action Hierarchy**: Leading `关闭` + quiet tertiary `在本机打开` (never steals primary emphasis); trailing single terracotta `.borderedProminent` primary action **`复制地址与配对码`** (copies clean 2-line formatted text for WeChat/Notes/Universal Clipboard and flashes inline `已复制` confirmation for 2s).
  - **Complete States**: `Active` (countdown >= 60s, neutral), `Expiring` (< 60s, amber `.warning`), `Expired` (00:00, QR dimmed with centered `重新生成配对码` button, copy actions disabled), `Copied` (inline green checkmark feedback), `Dark Mode` (QR keeps mandatory white quiet zone for reliable iPhone camera scanning!).
  - **Ephemeral Secret Hygiene**: Pairing code is never written to disk or logs, cleared immediately from state on sheet dismiss, and delivered in QR strictly via URL `#fragment` (never query string, never sent to Nginx/relay).
- **Surface B — Reach Main View (`ReachView`)**:
  - Hero action button labeled **`手机配对`** (terracotta primary) alongside secondary `打开网页` and `停止`; status rows show honest transport mode (`阿里云 HTTPS 中继 · 已连接` vs `仅本机回环`).
- **Surface C — Mobile Safari Auto-Pair Handoff (`ui-adapter/reach.js`)**:
  - Reads `#pair=<43-char-base64url>` on load, immediately strips `location.hash` via `history.replaceState(null, '', '/')`, displays brief calm inline progress (`正在验证配对码…`), submits `POST /api/login`, and falls back gracefully to the existing password input with clear Chinese error copy (`配对码已过期或已被使用，请回到电脑重新扫码`) on failure.

