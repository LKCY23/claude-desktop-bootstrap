import AppKit
import Darwin
import SwiftUI

signal(SIGPIPE, SIG_IGN)

// MARK: - Pure Unit Tests (--self-test)

private func assertEqual<T: Equatable>(_ actual: T, _ expected: T, _ label: String) throws {
    if actual != expected {
        throw NSError(domain: "BootstrapSelfTest", code: 1, userInfo: [
            NSLocalizedDescriptionKey: "FAIL [\(label)]: expected \(expected), got \(actual)"
        ])
    }
}

private func assertTrue(_ condition: Bool, _ label: String) throws {
    if !condition {
        throw NSError(domain: "BootstrapSelfTest", code: 1, userInfo: [
            NSLocalizedDescriptionKey: "FAIL [\(label)]"
        ])
    }
}

private func runSelfTests() throws {
    // 1. Auto-discovery produces absolute paths with zero CLI flags
    let discovered = BootstrapPaths.discover(home: "/Users/example", bundleResourcePath: nil)
    try assertEqual(discovered.machineFile, "/Users/example/.claude-config-tool/machine.yaml", "discover.machineFile")
    try assertEqual(discovered.desktopApp, "/Applications/Claude.app", "discover.desktopApp")
    try assertEqual(discovered.ccSwitchDir, "/Users/example/.cc-switch", "discover.ccSwitchDir")
    try assertEqual(discovered.claudeLinkApp, "/Applications/Claude Link.app", "discover.claudeLinkApp")

    // 2. extractJSONObject handles leading progress output from claude-config v0.12.0
    let noisy = "[0.0s] 检查状态\n[0.4s] 完成\n{\"status\": \"ok\", \"ready\": true}\n"
    let extracted = extractJSONObject(from: noisy)
    try assertEqual(extracted?["status"] as? String, "ok", "extractJSONObject.status")
    try assertEqual(extracted?["ready"] as? Bool, true, "extractJSONObject.ready")

    // 3. AppProfile parser maps all 6 claude-config v0.12.0 fields accurately
    let profileJSON: [String: Any] = [
        "tool": ["version": "0.12.0"],
        "target": ["profile_file": "/tmp/current.yaml"],
        "revision": "rev123",
        "ready": true,
        "declarations": [
            "userThemeMode": ["declared": true, "value": "dark"],
            "locale": ["declared": false],
            "desktopHome": ["declared": true, "value": "standard"],
            "chatTabEnabled": ["declared": true, "value": true],
            "autoModeEnabled": ["declared": true, "value": false],
            "builtinBrowserEnabled": ["declared": false],
        ],
    ]
    let parsedProfile = BootstrapService.parseAppProfile(profileJSON)
    try assertEqual(parsedProfile.toolVersion, "0.12.0", "parseAppProfile.toolVersion")
    try assertEqual(parsedProfile.draft.userThemeMode, "dark", "parseAppProfile.theme")
    try assertEqual(parsedProfile.draft.locale, "", "parseAppProfile.locale")
    try assertEqual(parsedProfile.draft.desktopHome, "standard", "parseAppProfile.desktopHome")
    try assertEqual(parsedProfile.draft.chatTabEnabled, .enabled, "parseAppProfile.chatTab")
    try assertEqual(parsedProfile.draft.autoModeEnabled, .disabled, "parseAppProfile.autoMode")
    try assertEqual(parsedProfile.draft.builtinBrowserEnabled, .unset, "parseAppProfile.browser")

    // 4. Patch dictionary strictly matches claude-config app-profile v1 closed schema
    var edited = parsedProfile.draft
    edited.userThemeMode = ""                 // unset
    edited.locale = "zh-CN"                   // set
    edited.builtinBrowserEnabled = .enabled   // set
    let patch = edited.patchDictionary(from: parsedProfile.draft)
    try assertEqual(patch["schema_version"] as? Int, 1, "patch.schemaVersion")
    try assertTrue(Set(patch.keys).isSubset(of: ["schema_version", "set", "unset"]), "patch.closedKeys")
    let setMap = patch["set"] as? [String: Any]
    try assertEqual(setMap?["locale"] as? String, "zh-CN", "patch.set.locale")
    try assertEqual(setMap?["builtinBrowserEnabled"] as? Bool, true, "patch.set.browser")
    let unsetList = patch["unset"] as? [String]
    try assertEqual(unsetList ?? [], ["userThemeMode"], "patch.unset")
    try assertEqual(edited.diffItems(from: parsedProfile.draft).count, 3, "diffItems.count")

    // 5. DesktopPlan parser extracts semantic-source-probe for Desktop 7.37095.0
    let planJSON: [String: Any] = [
        "plan_id": "plan-abc",
        "ready": true,
        "checks": [
            ["name": "app_preference_interface", "status": "passed", "version": "7.37095.0", "level": "semantic-source-probe"],
            ["name": "claude_desktop_home_semantics", "status": "warning", "reason": "desktopHome unset"],
        ],
        "decisions": [
            ["action": "unchanged"],
            ["action": "update"],
        ],
    ]
    let parsedPlan = BootstrapService.parseDesktopPlan(planJSON, fallbackVersion: "0.0.0")
    try assertEqual(parsedPlan.desktopVersion, "7.37095.0", "parseDesktopPlan.version")
    try assertEqual(parsedPlan.probeLevel, "semantic-source-probe", "parseDesktopPlan.probeLevel")
    try assertEqual(parsedPlan.pendingChangesCount, 1, "parseDesktopPlan.pendingChangesCount")
    try assertEqual(parsedPlan.warnings.count, 1, "parseDesktopPlan.warnings")

    // 6. Usage parser aggregates totals and daily rows
    let usageJSON: [String: Any] = [
        "status": "ready",
        "sessions": 4,
        "messages": 20,
        "observedTotals": ["input_tokens": 12000, "output_tokens": 3500, "cache_read_input_tokens": 80000, "cache_creation_input_tokens": 4000],
        "models": ["claude-sonnet-5[1m]"],
        "daily": [
            ["date": "2026-11-27", "messages": 8, "tokens": ["input_tokens": 5000, "output_tokens": 1200, "cache_read_input_tokens": 30000]],
            ["date": "2026-11-28", "messages": 12, "tokens": ["input_tokens": 7000, "output_tokens": 2300, "cache_read_input_tokens": 50000]],
        ],
    ]
    let parsedUsage = BootstrapService.parseUsage(usageJSON, windowDays: 7)
    try assertEqual(parsedUsage.sessions, 4, "parseUsage.sessions")
    try assertEqual(parsedUsage.inputTokens, 12000, "parseUsage.inputTokens")
    try assertEqual(parsedUsage.daily.first?.date, "2026-11-28", "parseUsage.dailyReverseOrder")

    // 7. Token formatting and menu bar template icon generation
    try assertEqual(formatTokens(950), "950", "formatTokens.small")
    try assertEqual(formatTokens(12_500), "12.5K", "formatTokens.kilo")
    try assertEqual(formatTokens(2_450_000), "2.45M", "formatTokens.mega")
    let icon = BootstrapMenuBarIcon.image(for: .ready)
    try assertTrue(icon.isTemplate, "menuBarIcon.isTemplate")

    // 8. Reach pairing ticket parser + QR code + share bundle
    let pairJSON: [String: Any] = [
        "code": "sample_ephemeral_code_1234567890_ABCDEFGHIJ",
        "origin": "https://203.0.113.10:8443",
        "expiresAt": 1_800_000_000_000.0,
        "localOnly": true,
    ]
    let ticket = try BootstrapService.parsePairingTicket(pairJSON)
    try assertEqual(ticket.origin, "https://203.0.113.10:8443", "parsePairingTicket.origin")
    try assertTrue(ticket.isPublicHTTPS, "parsePairingTicket.isPublicHTTPS")
    try assertEqual(ticket.scopeBadgeText, "公网 HTTPS · 自动续期", "parsePairingTicket.scopeBadgeText")
    try assertEqual(ticket.pairingURL, "https://203.0.113.10:8443/#pair=sample_ephemeral_code_1234567890_ABCDEFGHIJ", "parsePairingTicket.pairingURL")
    try assertTrue(ticket.formattedShareText.contains("访问地址：https://203.0.113.10:8443"), "parsePairingTicket.shareText")
    try assertTrue(QRCodeRenderer.image(from: ticket.pairingURL) != nil, "QRCodeRenderer.image")

    // 9. Reach gateway status parser preserves per-device metadata, online state, and icons
    let gwJSON: [String: Any] = [
        "pairedCount": 2,
        "pairPending": false,
        "devices": [
            ["deviceId": "a1b2c3d4e5f60708", "deviceLabel": "iPhone · Safari", "pairedAt": 1_795_870_000_000.0, "lastActiveAt": 1_795_871_000_000.0, "expiresAt": 1_797_079_600_000.0, "online": true],
            ["deviceId": "9988776655443322", "deviceLabel": "Mac · Chrome", "pairedAt": 1_795_860_000_000.0, "lastActiveAt": 1_795_865_000_000.0, "expiresAt": 1_797_069_600_000.0, "online": false],
        ],
    ]
    let gwStatus = BootstrapService.parseGatewayStatus(gwJSON)
    try assertEqual(gwStatus.pairedCount, 2, "parseGatewayStatus.pairedCount")
    try assertEqual(gwStatus.devices.count, 2, "parseGatewayStatus.devices.count")
    try assertEqual(gwStatus.devices[0].deviceId, "a1b2c3d4e5f60708", "parseGatewayStatus.deviceId")
    try assertEqual(gwStatus.devices[0].online, true, "parseGatewayStatus.online")
    try assertEqual(gwStatus.devices[0].symbolName, "iphone", "parseGatewayStatus.symbol.iphone")
    try assertEqual(gwStatus.devices[1].symbolName, "laptopcomputer", "parseGatewayStatus.symbol.mac")

    // 10. Context guard & PDF hook parser
    let cgJSON: [String: Any] = [
        "status": "ok",
        "isThirdParty": true,
        "matchedProfileKey": "deepseek",
        "matchedProfileLabel": "DeepSeek (1M 共享输出)",
        "inSync": true,
        "targetTopLevelWindow": 200000,
        "currentTopLevelWindow": 200000,
        "pdfHookEnabled": true,
        "models": [
            ["model": "claude-sonnet-5[1m]", "tier": "1m", "autoCompactWindow": 815489, "effectiveCompactAt": 782489],
        ],
    ]
    let cgSnap = BootstrapService.parseContextGuard(cgJSON)
    try assertTrue(cgSnap.available && cgSnap.inSync && cgSnap.pdfHookEnabled, "parseContextGuard.flags")
    try assertEqual(cgSnap.models.first?.autoCompactWindow, 815489, "parseContextGuard.window")

    print("Claude Bootstrap v3 self-test PASSED (10/10 suites)")
}

// MARK: - Offscreen Visual Preview Renderer (--render-preview <dir>)

@MainActor
private func renderPreviewSnapshots(to dirPath: String) throws {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)

    let fm = FileManager.default
    let outDir = URL(fileURLWithPath: dirPath)
    try fm.createDirectory(at: outDir, withIntermediateDirectories: true)

    let store = BootstrapStore.previewFixture()

    func saveSnapshot<V: View>(_ view: V, size: CGSize, appearanceName: NSAppearance.Name, filename: String) throws {
        let wrapped = view
            .frame(width: size.width, height: size.height)
            .environment(\.colorScheme, appearanceName == .darkAqua ? .dark : .light)
        let hosting = NSHostingController(rootView: wrapped)
        let window = NSWindow(contentViewController: hosting)
        window.appearance = NSAppearance(named: appearanceName)
        window.setContentSize(size)
        window.styleMask = [.titled, .fullSizeContentView]
        window.toolbarStyle = .unified
        window.contentView?.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.08))
        guard let contentView = window.contentView else {
            throw NSError(domain: "PreviewRender", code: 2, userInfo: [NSLocalizedDescriptionKey: "contentView missing for \(filename)"])
        }
        contentView.layoutSubtreeIfNeeded()
        guard let rep = contentView.bitmapImageRepForCachingDisplay(in: contentView.bounds) else {
            throw NSError(domain: "PreviewRender", code: 2, userInfo: [NSLocalizedDescriptionKey: "bitmap rep failed for \(filename)"])
        }
        contentView.cacheDisplay(in: contentView.bounds, to: rep)
        guard let png = rep.representation(using: .png, properties: [:]) else {
            throw NSError(domain: "PreviewRender", code: 3, userInfo: [NSLocalizedDescriptionKey: "png encode failed for \(filename)"])
        }
        try png.write(to: outDir.appendingPathComponent(filename))
        window.close()
    }

    for section in ConsoleSection.allCases {
        store.selectedSection = section
        try saveSnapshot(MainView(store: store), size: CGSize(width: 960, height: 640), appearanceName: .aqua, filename: "\(section.rawValue)-light.png")
    }
    store.selectedSection = .overview
    try saveSnapshot(MainView(store: store), size: CGSize(width: 960, height: 640), appearanceName: .darkAqua, filename: "overview-dark.png")
    try saveSnapshot(
        StatusBarPopoverView(store: store, onOpenMain: { _ in }, onQuit: {})
            .background(Color(nsColor: .windowBackgroundColor)),
        size: CGSize(width: 328, height: 224),
        appearanceName: .aqua,
        filename: "popover-light.png"
    )
    let sampleTicket = ReachPairingTicket(
        code: "SxiWJojx_QvtMECV5CJdYR4EcuA14wO-zLh0j3PoZtw",
        origin: "https://203.0.113.10:8443",
        expiresAt: Date().addingTimeInterval(292),
        localOnly: false
    )
    try saveSnapshot(
        ReachPairingSheet(ticket: sampleTicket, store: store)
            .background(Color(nsColor: .windowBackgroundColor)),
        size: CGSize(width: 532, height: 356),
        appearanceName: .aqua,
        filename: "pairing-sheet-light.png"
    )
    try saveSnapshot(
        ReachPairingSheet(ticket: sampleTicket, store: store)
            .background(Color(nsColor: .windowBackgroundColor)),
        size: CGSize(width: 532, height: 356),
        appearanceName: .darkAqua,
        filename: "pairing-sheet-dark.png"
    )
    print("Rendered preview PNGs to \(outDir.path)")
}

// MARK: - App Delegate (Single Window + Menu Bar Resident + Safe Quit)

@MainActor
final class BootstrapAppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var store: BootstrapStore!
    private var statusBar: StatusBarController!
    private var mainWindow: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        setupMainMenu()
        store = BootstrapStore()
        statusBar = StatusBarController(
            store: store,
            onOpenMain: { [weak self] section in self?.showMainWindow(section: section) },
            onQuit: { [weak self] in self?.requestQuit() }
        )
        showMainWindow(section: .overview)
    }

    private func setupMainMenu() {
        let mainMenu = NSMenu()

        // App menu
        let appItem = NSMenuItem()
        let appMenu = NSMenu(title: "Claude Bootstrap")
        appMenu.addItem(withTitle: "打开控制台", action: #selector(menuOpenMain(_:)), keyEquivalent: "0")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "隐藏 Claude Bootstrap", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let hideOthers = appMenu.addItem(withTitle: "隐藏其他", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        appMenu.addItem(withTitle: "全部显示", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "退出 Claude Bootstrap", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        mainMenu.addItem(appItem)

        // Edit menu (enables Cmd+C/V/X/A in text fields & selectable monospaced text)
        let editItem = NSMenuItem()
        let editMenu = NSMenu(title: "编辑")
        editMenu.addItem(withTitle: "撤销", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "重做", action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "拷贝", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = editMenu
        mainMenu.addItem(editItem)

        // Window menu
        let windowItem = NSMenuItem()
        let windowMenu = NSMenu(title: "窗口")
        windowMenu.addItem(withTitle: "关闭窗口", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowMenu.addItem(withTitle: "最小化", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowItem.submenu = windowMenu
        mainMenu.addItem(windowItem)

        NSApp.mainMenu = mainMenu
        NSApp.windowsMenu = windowMenu
    }

    @objc private func menuOpenMain(_ sender: Any?) {
        showMainWindow(section: nil)
    }

    func showMainWindow(section: ConsoleSection?) {
        if let section {
            store.selectedSection = section
        }
        if let window = mainWindow {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let hosting = NSHostingController(rootView: MainView(store: store))
        let window = NSWindow(contentViewController: hosting)
        window.title = "Claude Bootstrap"
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        window.toolbarStyle = .unified
        window.setContentSize(NSSize(width: 960, height: 640))
        window.minSize = NSSize(width: 840, height: 580)
        window.center()
        window.isReleasedWhenClosed = false
        window.initialFirstResponder = nil
        window.delegate = self
        mainWindow = window
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(nil)
        DispatchQueue.main.async { [weak window] in
            window?.makeFirstResponder(nil)
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    // Closing red button or Cmd-W hides main window while keeping menu bar alive.
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        sender.orderOut(nil)
        return false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            showMainWindow(section: nil)
        }
        return true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if store.isMutating {
            store.showBanner("配置操作进行中，请等待完成后再退出 Claude Bootstrap。", tone: .warning)
            return .terminateCancel
        }
        return .terminateNow
    }

    private func requestQuit() {
        NSApp.terminate(nil)
    }
}

// MARK: - Entry Point

let cliArgs = Array(CommandLine.arguments.dropFirst())

if cliArgs.contains("--self-test") {
    do {
        try runSelfTests()
        exit(0)
    } catch {
        fputs("\(error.localizedDescription)\n", stderr)
        exit(1)
    }
}

if let idx = cliArgs.firstIndex(of: "--render-preview"), idx + 1 < cliArgs.count {
    do {
        try MainActor.assumeIsolated {
            try renderPreviewSnapshots(to: cliArgs[idx + 1])
        }
        exit(0)
    } catch {
        fputs("Preview render failed: \(error.localizedDescription)\n", stderr)
        exit(1)
    }
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = BootstrapAppDelegate()
    app.delegate = delegate
    app.run()
}
