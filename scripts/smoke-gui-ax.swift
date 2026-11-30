#!/usr/bin/env swift
// Standalone macOS Accessibility (AXUIElement) GUI smoke test for Claude Bootstrap v3.
// Strictly read-only: launches the provided isolated .app bundle, walks all 5 tabs,
// verifies real local data rendering, exercises close-to-menubar -> popover -> reopen -> quit,
// captures real window screenshots, and outputs a JSON report.
//
// Usage:
//   swift scripts/smoke-gui-ax.swift --app /path/to/Claude\ Bootstrap.app [--screenshots /dir] [--report /file.json]

import ApplicationServices
import Cocoa
import CoreGraphics
import Foundation

struct TabCheckReport: Codable {
    let tab: String
    let expected: [String]
    let missing: [String]
    let screenshot: String?
    let passed: Bool
}

struct LifecycleReport: Codable {
    let closedWindowKeptAlive: Bool
    let menuBarVisibleInCurrentSpace: Bool
    let popoverOpened: Bool?
    let popoverTextsFound: [String]
    let reopenedMainWindow: Bool
    let reopenMethod: String
    let cleanQuit: Bool
    let popoverScreenshot: String?
    let passed: Bool
}

struct SmokeReport: Codable {
    let timestamp: String
    let appPath: String
    let pid: Int32
    let axTrusted: Bool
    let tabs: [TabCheckReport]
    let lifecycle: LifecycleReport
    let passed: Bool
    let error: String?
}

func argValue(_ flag: String) -> String? {
    let args = CommandLine.arguments
    guard let idx = args.firstIndex(of: flag), idx + 1 < args.count else { return nil }
    return args[idx + 1]
}

func axAttr(_ el: AXUIElement, _ attr: String) -> AnyObject? {
    var val: CFTypeRef?
    guard AXUIElementCopyAttributeValue(el, attr as CFString, &val) == .success else { return nil }
    return val
}

func axString(_ el: AXUIElement, _ attr: String) -> String? {
    guard let val = axAttr(el, attr) else { return nil }
    if let s = val as? String, !s.isEmpty { return s }
    return nil
}

func axChildren(_ el: AXUIElement) -> [AXUIElement] {
    (axAttr(el, kAXChildrenAttribute) as? [AXUIElement]) ?? []
}

func axWindows(_ app: AXUIElement) -> [AXUIElement] {
    (axAttr(app, kAXWindowsAttribute) as? [AXUIElement]) ?? []
}

func collectTree(_ root: AXUIElement, maxDepth: Int = 30, maxNodes: Int = 4000) -> [AXUIElement] {
    var out: [AXUIElement] = []
    var queue: [(AXUIElement, Int)] = [(root, 0)]
    var i = 0
    while i < queue.count && out.count < maxNodes {
        let (node, depth) = queue[i]
        i += 1
        out.append(node)
        if depth < maxDepth {
            for child in axChildren(node) {
                queue.append((child, depth + 1))
            }
        }
    }
    return out
}

func extractAllTexts(_ elements: [AXUIElement]) -> [String] {
    var texts: [String] = []
    for el in elements {
        for attr in [kAXTitleAttribute, kAXValueAttribute, kAXDescriptionAttribute, kAXHelpAttribute] {
            if let s = axString(el, attr) {
                texts.append(s)
            }
        }
    }
    return texts
}

func waitUntil(timeout: TimeInterval, interval: TimeInterval = 0.25, _ check: () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if check() { return true }
        Thread.sleep(forTimeInterval: interval)
    }
    return check()
}

func cgWindowID(for pid: Int32, minWidth: CGFloat = 200) -> CGWindowID? {
    guard let infoList = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
        return nil
    }
    for info in infoList {
        guard let ownerPID = info[kCGWindowOwnerPID as String] as? Int32, ownerPID == pid,
              let bounds = info[kCGWindowBounds as String] as? [String: Any],
              let w = bounds["Width"] as? CGFloat, w >= minWidth,
              let h = bounds["Height"] as? CGFloat, h >= 120,
              let num = info[kCGWindowNumber as String] as? UInt32 else {
            continue
        }
        return num
    }
    return nil
}

func captureWindow(pid: Int32, to path: String, minWidth: CGFloat = 200) -> String? {
    guard let wid = cgWindowID(for: pid, minWidth: minWidth) else { return nil }
    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
    proc.arguments = ["-x", "-o", "-l", String(wid), path]
    try? proc.run()
    proc.waitUntilExit()
    return (proc.terminationStatus == 0 && FileManager.default.fileExists(atPath: path)) ? path : nil
}

func axFrame(_ el: AXUIElement) -> CGRect? {
    var posRef: CFTypeRef?
    var sizeRef: CFTypeRef?
    guard AXUIElementCopyAttributeValue(el, kAXPositionAttribute as CFString, &posRef) == .success,
          AXUIElementCopyAttributeValue(el, kAXSizeAttribute as CFString, &sizeRef) == .success,
          let posVal = posRef, let sizeVal = sizeRef else { return nil }
    var pt = CGPoint.zero
    var sz = CGSize.zero
    guard AXValueGetValue(posVal as! AXValue, .cgPoint, &pt),
          AXValueGetValue(sizeVal as! AXValue, .cgSize, &sz) else { return nil }
    return CGRect(origin: pt, size: sz)
}

func clickCenter(of el: AXUIElement) -> Bool {
    guard let rect = axFrame(el), rect.width > 1, rect.height > 1 else { return false }
    let pt = CGPoint(x: rect.midX, y: rect.midY)
    guard let down = CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: pt, mouseButton: .left),
          let up = CGEvent(mouseEventSource: nil, mouseType: .leftMouseUp, mouseCursorPosition: pt, mouseButton: .left) else {
        return false
    }
    down.post(tap: .cghidEventTap)
    usleep(40_000)
    up.post(tap: .cghidEventTap)
    return true
}

func selectSidebarTab(window: AXUIElement, identifier: String, title: String) -> Bool {
    let nodes = collectTree(window)
    // 1. Prefer AXRow containing matching accessibility identifier or title
    for el in nodes {
        let role = axString(el, kAXRoleAttribute) ?? ""
        if role == kAXRowRole as String {
            let sub = collectTree(el, maxDepth: 6, maxNodes: 60)
            let matched = sub.contains {
                axString($0, kAXIdentifierAttribute) == identifier || axString($0, kAXValueAttribute) == title || axString($0, kAXTitleAttribute) == title
            }
            if matched {
                if AXUIElementSetAttributeValue(el, kAXSelectedAttribute as CFString, kCFBooleanTrue) == .success {
                    return true
                }
                if clickCenter(of: el) { return true }
            }
        }
    }
    // 2. Fallback: click element directly matching identifier or title
    for el in nodes {
        if axString(el, kAXIdentifierAttribute) == identifier || axString(el, kAXValueAttribute) == title || axString(el, kAXTitleAttribute) == title {
            if AXUIElementPerformAction(el, kAXPressAction as CFString) == .success { return true }
            if clickCenter(of: el) { return true }
        }
    }
    return false
}

func pressElement(in root: AXUIElement, identifier: String?, titleContains: String) -> Bool {
    let nodes = collectTree(root)
    for el in nodes {
        let idMatch = identifier != nil && axString(el, kAXIdentifierAttribute) == identifier
        let titleMatch = (axString(el, kAXTitleAttribute)?.contains(titleContains) == true)
            || (axString(el, kAXDescriptionAttribute)?.contains(titleContains) == true)
        if idMatch || titleMatch {
            if AXUIElementPerformAction(el, kAXPressAction as CFString) == .success {
                return true
            }
            if clickCenter(of: el) {
                return true
            }
        }
    }
    return false
}

func emit(_ report: SmokeReport, reportPath: String?) -> Never {
    let enc = JSONEncoder()
    enc.outputFormatting = [.prettyPrinted, .sortedKeys]
    let data = (try? enc.encode(report)) ?? Data("{}".utf8)
    if let p = reportPath {
        try? data.write(to: URL(fileURLWithPath: p))
    }
    print(String(data: data, encoding: .utf8) ?? "{}")
    exit(report.passed ? 0 : 1)
}

// MARK: - Main

guard let appPath = argValue("--app") else {
    fputs("Usage: smoke-gui-ax.swift --app /path/to/Claude\\ Bootstrap.app [--screenshots /dir] [--report /file.json]\n", stderr)
    exit(2)
}
let screenshotDir = argValue("--screenshots")
let reportPath = argValue("--report")
if let dir = screenshotDir {
    try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
}

let iso = ISO8601DateFormatter().string(from: Date())
let trusted = AXIsProcessTrusted()
guard trusted else {
    emit(SmokeReport(
        timestamp: iso, appPath: appPath, pid: 0, axTrusted: false,
        tabs: [],
        lifecycle: LifecycleReport(closedWindowKeptAlive: false, menuBarVisibleInCurrentSpace: false, popoverOpened: nil, popoverTextsFound: [], reopenedMainWindow: false, reopenMethod: "none", cleanQuit: false, popoverScreenshot: nil, passed: false),
        passed: false, error: "AXIsProcessTrusted == false"
    ), reportPath: reportPath)
}

let execURL = URL(fileURLWithPath: appPath).appendingPathComponent("Contents/MacOS/ClaudeBootstrap")
guard FileManager.default.isExecutableFile(atPath: execURL.path) else {
    emit(SmokeReport(
        timestamp: iso, appPath: appPath, pid: 0, axTrusted: true,
        tabs: [],
        lifecycle: LifecycleReport(closedWindowKeptAlive: false, menuBarVisibleInCurrentSpace: false, popoverOpened: nil, popoverTextsFound: [], reopenedMainWindow: false, reopenMethod: "none", cleanQuit: false, popoverScreenshot: nil, passed: false),
        passed: false, error: "Executable missing: \(execURL.path)"
    ), reportPath: reportPath)
}

let proc = Process()
proc.executableURL = execURL
proc.standardOutput = FileHandle.nullDevice
proc.standardError = FileHandle.nullDevice
try proc.run()
let pid = proc.processIdentifier
defer {
    if proc.isRunning {
        proc.terminate()
        _ = waitUntil(timeout: 3) { !proc.isRunning }
        if proc.isRunning { kill(pid, SIGKILL) }
    }
}

let appEl = AXUIElementCreateApplication(pid)

// Wait for main window and initial live refresh to populate real Mac mini data
var mainWin: AXUIElement?
let windowAppeared = waitUntil(timeout: 12) {
    if let w = axWindows(appEl).first {
        mainWin = w
        return true
    }
    return false
}

guard windowAppeared, let win = mainWin else {
    emit(SmokeReport(
        timestamp: iso, appPath: appPath, pid: pid, axTrusted: true,
        tabs: [],
        lifecycle: LifecycleReport(closedWindowKeptAlive: false, menuBarVisibleInCurrentSpace: false, popoverOpened: nil, popoverTextsFound: [], reopenedMainWindow: false, reopenMethod: "none", cleanQuit: false, popoverScreenshot: nil, passed: false),
        passed: false, error: "Main window did not appear within 12s"
    ), reportPath: reportPath)
}

// Activate window so macOS paints active controls cleanly
if let running = NSRunningApplication(processIdentifier: pid) {
    running.activate()
}

// Wait for live data load on Overview (e.g., Desktop version 7.x and claude-config 0.12.x)
_ = waitUntil(timeout: 18) {
    let joined = extractAllTexts(collectTree(win)).joined(separator: "\n")
    return joined.contains("0.12.") && joined.contains("7.37")
}
Thread.sleep(forTimeInterval: 0.4)

let tabSpecs: [(id: String, title: String, key: String, expected: [String])] = [
    ("nav-overview", "概览", "overview", ["Claude Desktop", "7.37", "v0.12.", "Claude HUD", "Claude Link"]),
    ("nav-preferences", "桌面偏好", "preferences", ["外观主题", "界面语言", "桌面首页", "Chat 标签页", "Auto 模式", "内置浏览器"]),
    ("nav-reach", "远程控制", "reach", ["Claude Reach", "https://", "手机配对", "已配对设备", "2.1.332"]),
    ("nav-tools", "用量与工具", "tools", ["本地用量统计", "claude-hud@claudespace-external", "PDF 渲染支持"]),
    ("nav-diagnostics", "诊断与记录", "diagnostics", ["Python 运行环境", "本机绑定文件", "配置历史与恢复"]),
]

var tabReports: [TabCheckReport] = []
for spec in tabSpecs {
    if spec.key != "overview" {
        _ = selectSidebarTab(window: win, identifier: spec.id, title: spec.title)
        _ = waitUntil(timeout: 5) {
            let joined = extractAllTexts(collectTree(win)).joined(separator: "\n")
            return spec.expected.allSatisfy { joined.contains($0) }
        }
        Thread.sleep(forTimeInterval: 0.25)
    }
    let joined = extractAllTexts(collectTree(win)).joined(separator: "\n")
    let missing = spec.expected.filter { !joined.contains($0) }
    let shot = screenshotDir.map { captureWindow(pid: pid, to: "\($0)/ax-\(spec.key).png", minWidth: 600) } ?? nil
    tabReports.append(TabCheckReport(tab: spec.key, expected: spec.expected, missing: missing, screenshot: shot, passed: missing.isEmpty))
}

// Lifecycle Test 1: Click close button -> main window hides (no longer on screen), app stays alive
var closedKeptAlive = false
func isMainWindowOnScreen(_ pid: Int32) -> Bool {
    cgWindowID(for: pid, minWidth: 500) != nil
}

_ = AXUIElementPerformAction(win, kAXRaiseAction as CFString)
Thread.sleep(forTimeInterval: 0.15)
if let closeBtn = axAttr(win, kAXCloseButtonAttribute) {
    _ = AXUIElementPerformAction(closeBtn as! AXUIElement, kAXPressAction as CFString)
    closedKeptAlive = waitUntil(timeout: 4) { !isMainWindowOnScreen(pid) && proc.isRunning }
}
if !closedKeptAlive {
    if let running = NSRunningApplication(processIdentifier: pid) {
        running.activate()
    }
    Thread.sleep(forTimeInterval: 0.15)
    if let closeBtn = axAttr(win, kAXCloseButtonAttribute) {
        _ = clickCenter(of: closeBtn as! AXUIElement)
    }
    closedKeptAlive = waitUntil(timeout: 4) { !isMainWindowOnScreen(pid) && proc.isRunning }
}

// Lifecycle Test 2 & 3: Reopen main window via Menu Bar Popover (if menu bar is visible in this Space)
// or via macOS LaunchServices reopen (when running in a fullscreen/auto-hidden menu bar Space).
var menuBarVisible = false
var popoverOpened: Bool? = nil
var popoverTexts: [String] = []
var popoverShot: String? = nil
var reopenedWindow = false
var reopenMethod = "none"

func findPopoverRoots(appEl: AXUIElement) -> [AXUIElement] {
    var roots: [AXUIElement] = []
    roots.append(contentsOf: axWindows(appEl))
    for child in axChildren(appEl) {
        let role = axString(child, kAXRoleAttribute) ?? ""
        if role == (kAXPopoverRole as String) || role == (kAXWindowRole as String) {
            roots.append(child)
        }
    }
    return roots
}

if let extras = axAttr(appEl, kAXExtrasMenuBarAttribute) {
    let extrasEl = extras as! AXUIElement
    let items = collectTree(extrasEl, maxDepth: 5, maxNodes: 40)
    if let statusBtn = items.first(where: {
        let r = axString($0, kAXRoleAttribute) ?? ""
        return r == (kAXMenuBarItemRole as String) || r == (kAXButtonRole as String)
    }) {
        menuBarVisible = true
        _ = clickCenter(of: statusBtn)
        var opened = waitUntil(timeout: 3) {
            let roots = findPopoverRoots(appEl: appEl)
            let txt = roots.flatMap { extractAllTexts(collectTree($0, maxDepth: 16, maxNodes: 1500)) }.joined(separator: "\n")
            return txt.contains("打开控制台")
        }
        if !opened {
            _ = AXUIElementPerformAction(statusBtn, kAXPressAction as CFString)
            opened = waitUntil(timeout: 3) {
                let roots = findPopoverRoots(appEl: appEl)
                let txt = roots.flatMap { extractAllTexts(collectTree($0, maxDepth: 16, maxNodes: 1500)) }.joined(separator: "\n")
                return txt.contains("打开控制台")
            }
        }
        popoverOpened = opened
        if opened {
            Thread.sleep(forTimeInterval: 0.35)
            let popRoots = findPopoverRoots(appEl: appEl)
            popoverTexts = popRoots.flatMap { extractAllTexts(collectTree($0, maxDepth: 16, maxNodes: 1500)) }
            if let dir = screenshotDir {
                popoverShot = captureWindow(pid: pid, to: "\(dir)/ax-popover.png", minWidth: 250)
            }
            for root in popRoots {
                if pressElement(in: root, identifier: "popover-open-main", titleContains: "打开控制台") {
                    break
                }
            }
            reopenedWindow = waitUntil(timeout: 5) { isMainWindowOnScreen(pid) && proc.isRunning }
            reopenMethod = "menubar-popover"
        }
    }
}

if !reopenedWindow {
    // Verify single-instance reopen restores the hidden window.
    let reopen = Process()
    reopen.executableURL = URL(fileURLWithPath: "/usr/bin/open")
    reopen.arguments = [appPath]
    try? reopen.run()
    reopen.waitUntilExit()
    reopenedWindow = waitUntil(timeout: 5) { isMainWindowOnScreen(pid) && proc.isRunning }
    reopenMethod = "applicationShouldHandleReopen"
}

// Lifecycle Test 4: Graceful quit via NSRunningApplication.terminate()
if let running = NSRunningApplication(processIdentifier: pid) {
    running.terminate()
}
let cleanQuit = waitUntil(timeout: 5) { !proc.isRunning } && proc.terminationStatus == 0

let lifecycle = LifecycleReport(
    closedWindowKeptAlive: closedKeptAlive,
    menuBarVisibleInCurrentSpace: menuBarVisible,
    popoverOpened: popoverOpened,
    popoverTextsFound: Array(Set(popoverTexts.filter { $0.count <= 40 })).sorted().prefix(12).map { $0 },
    reopenedMainWindow: reopenedWindow,
    reopenMethod: reopenMethod,
    cleanQuit: cleanQuit,
    popoverScreenshot: popoverShot,
    passed: closedKeptAlive && reopenedWindow && cleanQuit
)

let allPassed = tabReports.allSatisfy(\.passed) && lifecycle.passed
emit(SmokeReport(
    timestamp: iso, appPath: appPath, pid: pid, axTrusted: true,
    tabs: tabReports, lifecycle: lifecycle, passed: allPassed, error: nil
), reportPath: reportPath)
