import AppKit
import Foundation
import SwiftUI

enum ConsoleSection: String, CaseIterable, Identifiable, Hashable {
    case overview
    case preferences
    case reach
    case tools
    case diagnostics

    var id: String { rawValue }

    var title: String {
        switch self {
        case .overview: return "概览"
        case .preferences: return "桌面偏好"
        case .reach: return "远程控制"
        case .tools: return "用量与工具"
        case .diagnostics: return "诊断与记录"
        }
    }

    var icon: String {
        switch self {
        case .overview: return "square.grid.2x2"
        case .preferences: return "slider.horizontal.3"
        case .reach: return "dot.radiowaves.left.and.right"
        case .tools: return "chart.bar.doc.horizontal"
        case .diagnostics: return "stethoscope"
        }
    }
}

struct BannerMessage: Equatable {
    let text: String
    let tone: SemanticTone
}

@MainActor
final class BootstrapStore: ObservableObject {
    @Published var selectedSection: ConsoleSection = .overview
    @Published var paths: BootstrapPaths
    @Published var isRefreshing = false
    @Published var isMutating = false
    @Published var lastRefreshed: Date? = nil
    @Published var banner: BannerMessage? = nil

    // Core snapshots
    @Published var desktopRunning = false
    @Published var appProfile = AppProfileSnapshot()
    @Published var preferencesDraft = DesktopPreferencesDraft()
    @Published var desktopPlan = DesktopPlanSnapshot()
    @Published var dataRepo = DataRepoStatus()
    @Published var doctorChecks: [DoctorCheckItem] = []
    @Published var runs: [ConfigRunItem] = []
    @Published var plugins: [ManagedPluginItem] = []
    @Published var ccSwitch = CCSwitchSnapshot()
    @Published var reach = ReachSnapshot()
    @Published var usage = UsageSnapshot()
    @Published var claudeLink = ClaudeLinkSnapshot()
    @Published var pdfTool = PDFToolSnapshot()
    @Published var contextGuard = ContextGuardSnapshot()

    // Preview sheet state for Desktop preferences
    @Published var pendingPreviewPlanId: String? = nil
    @Published var pendingPreviewDiffs: [PreferenceDiffItem] = []
    @Published var showPreferencePreviewSheet = false

    // Ephemeral one-time Reach pairing ticket (cleared immediately on dismiss)
    @Published var activePairingTicket: ReachPairingTicket? = nil
    @Published var pairingSucceeded = false
    @Published var pairedDeviceName: String? = nil

    private var bannerTimer: Task<Void, Never>?
    private var pairingPollTask: Task<Void, Never>?

    init(paths: BootstrapPaths = BootstrapPaths.loadWithOverrides(), autoLoad: Bool = true) {
        self.paths = paths
        if autoLoad {
            Task { await self.refreshAll() }
        }
    }

    var service: BootstrapService { BootstrapService(paths: paths) }

    var dirtyPreferenceCount: Int {
        preferencesDraft.changedCountFrom(appProfile.draft)
    }

    var menuBarState: MenuBarState {
        if isMutating { return .busy }
        if reach.state == .crashLoop || !desktopPlan.blockers.isEmpty { return .attention }
        return .ready
    }

    var navigationSubtitle: String {
        switch selectedSection {
        case .overview:
            return "Desktop \(desktopPlan.desktopVersion) · 配置工具 \(appProfile.toolVersion)"
        case .preferences:
            return dirtyPreferenceCount > 0 ? "有 \(dirtyPreferenceCount) 项未保存更改" : "管理桌面外观与功能开关"
        case .reach:
            return "\(reach.state.rawValue) · \(reach.origin)"
        case .tools:
            return "近 \(usage.windowDays) 天用量 · 插件与配套工具"
        case .diagnostics:
            return "环境体检与配置恢复"
        }
    }

    func showBanner(_ text: String, tone: SemanticTone = .positive) {
        banner = BannerMessage(text: text, tone: tone)
        bannerTimer?.cancel()
        bannerTimer = Task {
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            if !Task.isCancelled {
                banner = nil
            }
        }
    }

    func refreshAll() async {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer {
            isRefreshing = false
            lastRefreshed = Date()
        }

        let svc = service
        let hadEdits = dirtyPreferenceCount > 0
        desktopRunning = svc.isClaudeDesktopRunning()

        async let profileTask = svc.fetchAppProfile()
        async let planTask = svc.fetchDesktopPlan()
        async let repoDocTask = svc.fetchDataRepoAndDoctor()
        async let runsTask = svc.fetchRuns()
        async let pluginsTask = svc.fetchPlugins()
        async let ccTask = svc.fetchCCSwitch()
        async let usageTask = svc.fetchUsage(windowDays: usage.windowDays)
        async let linkTask = svc.fetchClaudeLink()
        async let pdfTask = svc.fetchPDFTool()
        async let guardTask = svc.fetchContextGuard()

        let (prof, plan, repoDoc, runList, plugList, cc, useSnap, linkSnap, pdfSnap, guardSnap) = await (
            profileTask, planTask, repoDocTask, runsTask, pluginsTask, ccTask, usageTask, linkTask, pdfTask, guardTask
        )

        let reachSnap = await svc.fetchReach(attributions: cc.sessionAttributions)

        appProfile = prof
        if !hadEdits {
            preferencesDraft = prof.draft
        }
        desktopPlan = plan
        dataRepo = repoDoc.0
        doctorChecks = repoDoc.1
        runs = runList
        plugins = plugList
        ccSwitch = cc
        reach = reachSnap
        usage = useSnap
        claudeLink = linkSnap
        pdfTool = pdfSnap
        contextGuard = guardSnap
    }

    func reloadUsage(days: Int) async {
        usage.windowDays = days
        usage = await service.fetchUsage(windowDays: days)
    }

    func resetDraft() {
        preferencesDraft = appProfile.draft
    }

    func previewPreferences() async {
        let diffs = preferencesDraft.diffItems(from: appProfile.draft)
        guard !diffs.isEmpty else {
            showBanner("当前没有待应用的偏好变更", tone: .neutral)
            return
        }
        isMutating = true
        defer { isMutating = false }
        do {
            let patch = preferencesDraft.patchDictionary(from: appProfile.draft)
            let preview = try await service.previewAppProfileEdit(patch: patch)
            pendingPreviewPlanId = preview.planId
            pendingPreviewDiffs = diffs
            showPreferencePreviewSheet = true
        } catch {
            showBanner(error.localizedDescription, tone: .danger)
        }
    }

    func commitPreviewedPreferences(applyNative: Bool) async {
        guard let planId = pendingPreviewPlanId else { return }
        isMutating = true
        defer { isMutating = false }
        do {
            let patch = preferencesDraft.patchDictionary(from: appProfile.draft)
            let msg = try await service.saveAndApplyDesktopPreferences(
                patch: patch,
                expectedPlanId: planId,
                applyNative: applyNative && !desktopRunning
            )
            showPreferencePreviewSheet = false
            pendingPreviewPlanId = nil
            pendingPreviewDiffs = []
            showBanner(msg, tone: .positive)
            await refreshAll()
        } catch {
            showBanner(error.localizedDescription, tone: .danger)
        }
    }

    func launchClaudeDesktop() async {
        isMutating = true
        defer { isMutating = false }
        do {
            let msg = try await service.applyDesktopPlanAndLaunch()
            showBanner(msg, tone: .positive)
            await refreshAll()
        } catch {
            showBanner(error.localizedDescription, tone: .danger)
        }
    }

    func toggleReach(start: Bool) async {
        isMutating = true
        defer { isMutating = false }
        do {
            let msg = try await service.controlReach(start: start)
            showBanner(msg, tone: .positive)
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            await refreshAll()
        } catch {
            showBanner(error.localizedDescription, tone: .danger)
        }
    }

    func openReachWebUI() {
        guard let url = URL(string: reach.origin) else { return }
        NSWorkspace.shared.open(url)
    }

    func generateReachPairing() async {
        isMutating = true
        defer { isMutating = false }
        pairingPollTask?.cancel()
        pairingSucceeded = false
        pairedDeviceName = nil
        do {
            let beforeStatus = await service.fetchReachGatewayStatus(
                releaseRoot: reach.releaseRoot,
                browserStateDir: reach.browserStateDir
            )
            let baselineCount = beforeStatus?.pairedCount ?? reach.pairedDevices.count
            let ticket = try await service.generateReachPairingCode(
                releaseRoot: reach.releaseRoot,
                browserStateDir: reach.browserStateDir
            )
            activePairingTicket = ticket
            startPairingStatusPoll(baselineCount: baselineCount, releaseRoot: reach.releaseRoot, browserStateDir: reach.browserStateDir)
        } catch {
            showBanner(error.localizedDescription, tone: .danger)
        }
    }

    private func startPairingStatusPoll(baselineCount: Int, releaseRoot: String, browserStateDir: String) {
        pairingPollTask?.cancel()
        pairingPollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                guard !Task.isCancelled, let self, self.activePairingTicket != nil else { break }
                if let status = await self.service.fetchReachGatewayStatus(releaseRoot: releaseRoot, browserStateDir: browserStateDir) {
                    self.reach.pairedDevices = status.devices
                    if !status.pairPending && status.pairedCount > baselineCount {
                        self.pairingSucceeded = true
                        self.pairedDeviceName = status.devices.max(by: { $0.pairedAt < $1.pairedAt })?.deviceLabel ?? "手机设备"
                        self.showBanner("\(self.pairedDeviceName ?? "设备") 配对成功", tone: .positive)
                        break
                    }
                }
            }
        }
    }

    func revokeReachDevice(_ device: ReachPairedDevice) async {
        isMutating = true
        defer { isMutating = false }
        do {
            let revoked = try await service.revokeReachDevice(
                releaseRoot: reach.releaseRoot,
                browserStateDir: reach.browserStateDir,
                deviceId: device.deviceId
            )
            showBanner(revoked ? "已断开「\(device.deviceLabel)」" : "该设备已断开或会话已过期", tone: .neutral)
            await refreshAll()
        } catch {
            showBanner(error.localizedDescription, tone: .danger)
        }
    }

    func revokeAllReachDevices() async {
        isMutating = true
        defer { isMutating = false }
        do {
            let count = try await service.revokeAllReachDevices(
                releaseRoot: reach.releaseRoot,
                browserStateDir: reach.browserStateDir
            )
            showBanner(count > 0 ? "已断开 \(count) 台已配对设备" : "当前没有已配对设备", tone: .neutral)
            await refreshAll()
        } catch {
            showBanner(error.localizedDescription, tone: .danger)
        }
    }

    func copyToPasteboard(_ text: String, bannerText: String? = nil) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        if let bannerText {
            showBanner(bannerText, tone: .positive)
        }
    }

    func copyPairingBundle() {
        guard let ticket = activePairingTicket else { return }
        copyToPasteboard(ticket.formattedShareText, bannerText: "已复制访问地址与一次性配对码")
    }

    func clearPairingTicket() {
        pairingPollTask?.cancel()
        pairingPollTask = nil
        activePairingTicket = nil
        pairingSucceeded = false
        pairedDeviceName = nil
    }

    func openClaudeLink() {
        let url = URL(fileURLWithPath: paths.claudeLinkApp)
        if FileManager.default.fileExists(atPath: url.path) {
            NSWorkspace.shared.open(url)
        } else {
            showBanner("未找到 Claude Link.app", tone: .warning)
        }
    }

    func applyContextGuard() async {
        isMutating = true
        defer { isMutating = false }
        do {
            contextGuard = try await service.runContextGuardAction("apply")
            showBanner("已按「\(contextGuard.matchedProfileLabel)」同步上下文保护阈值", tone: .positive)
        } catch {
            showBanner(error.localizedDescription, tone: .danger)
        }
    }

    func clearContextGuard() async {
        isMutating = true
        defer { isMutating = false }
        do {
            contextGuard = try await service.runContextGuardAction("clear")
            showBanner("已清除自定义上下文保护阈值", tone: .neutral)
        } catch {
            showBanner(error.localizedDescription, tone: .danger)
        }
    }

    func togglePDFHook(enable: Bool) async {
        isMutating = true
        defer { isMutating = false }
        do {
            contextGuard = try await service.runContextGuardAction(enable ? "install-pdf-hook" : "remove-pdf-hook")
            showBanner(enable ? "已启用 PDF 自动补页码 Hook（三端生效）" : "已停用 PDF 自动补页码 Hook", tone: enable ? .positive : .neutral)
        } catch {
            showBanner(error.localizedDescription, tone: .danger)
        }
    }

    func openContextRulesFile() {
        guard !contextGuard.rulesFile.isEmpty else { return }
        NSWorkspace.shared.open(URL(fileURLWithPath: contextGuard.rulesFile))
    }

    func rollback(run: ConfigRunItem) async {
        isMutating = true
        defer { isMutating = false }
        do {
            let scope = run.scopes.first ?? "claude-desktop"
            let msg = try await service.rollbackRun(runId: run.id, scope: scope)
            showBanner(msg, tone: .positive)
            await refreshAll()
        } catch {
            showBanner(error.localizedDescription, tone: .danger)
        }
    }

    func updatePaths(_ updated: BootstrapPaths) async {
        paths = updated
        updated.saveOverrides()
        showBanner("已更新路径配置", tone: .positive)
        await refreshAll()
    }

    func resetPathsToDefaults() async {
        BootstrapPaths.resetOverrides()
        paths = BootstrapPaths.discover()
        showBanner("已恢复默认自动探测路径", tone: .neutral)
        await refreshAll()
    }

    /// Rich realistic fixture store used exclusively for `--render-preview` visual verification.
    static func previewFixture() -> BootstrapStore {
        let store = BootstrapStore(paths: BootstrapPaths.discover(), autoLoad: false)
        store.desktopRunning = false
        store.lastRefreshed = Date()
        store.appProfile = AppProfileSnapshot(
            toolVersion: "0.12.0",
            profilePath: "~/claude-config-data/profiles/apps/claude-desktop/current.yaml",
            revision: "e522e410",
            ready: true,
            draft: DesktopPreferencesDraft(
                userThemeMode: "system",
                locale: "zh-CN",
                desktopHome: "standard",
                chatTabEnabled: .enabled,
                autoModeEnabled: .enabled,
                builtinBrowserEnabled: .enabled
            )
        )
        store.preferencesDraft = store.appProfile.draft
        store.desktopPlan = DesktopPlanSnapshot(
            planId: "3b3fc67f",
            ready: true,
            desktopVersion: "7.37095.0",
            probeLevel: "semantic-source-probe",
            probeStatus: "passed",
            pendingChangesCount: 0,
            warnings: [],
            blockers: []
        )
        store.dataRepo = DataRepoStatus(
            path: "/Users/example/claude-config-data",
            branch: "master",
            head: "42a78a4",
            state: "clean",
            ahead: 0,
            behind: 0,
            dirty: false
        )
        store.ccSwitch = CCSwitchSnapshot(
            available: true,
            mode: "proxy",
            activeProviderName: "ExampleProxy",
            proxyRouteId: "5d6a9b48",
            targetConfigMatched: true,
            sessionAttributions: [
                CCSwitchSessionAttribution(sessionId: "1c094b9d-83c9-48fa-91a8-20951689c72d", providerName: "DeepSeek", model: "deepseek-flash", requestCount: 8, lastSeen: Int(Date().timeIntervalSince1970) - 3600),
                CCSwitchSessionAttribution(sessionId: "5d7a2ba2-1151-4ef2-bc5c-dee4f7baea34", providerName: "ExampleProxy", model: "claude-sonnet-5[1m]", requestCount: 14, lastSeen: Int(Date().timeIntervalSince1970) - 7200),
            ],
            totalProxySessions: 11
        )
        store.reach = ReachSnapshot(
            state: .running,
            launchdState: "running",
            pid: 48210,
            origin: "https://203.0.113.10:8443",
            gatewayReachable: true,
            relayConnected: true,
            pairedDevices: [
                ReachPairedDevice(
                    deviceId: "a1b2c3d4e5f60708",
                    deviceLabel: "iPhone · Safari",
                    pairedAt: Date().addingTimeInterval(-3600 * 3),
                    lastActiveAt: Date().addingTimeInterval(-45),
                    expiresAt: Date().addingTimeInterval(86400 * 14),
                    online: true
                ),
                ReachPairedDevice(
                    deviceId: "9988776655443322",
                    deviceLabel: "Mac · Chrome",
                    pairedAt: Date().addingTimeInterval(-86400 * 2),
                    lastActiveAt: Date().addingTimeInterval(-3600 * 5),
                    expiresAt: Date().addingTimeInterval(86400 * 12),
                    online: false
                ),
            ],
            configuredModel: "claude-sonnet-5[1m]",
            releaseName: "20261130-unified",
            nativeMode: true,
            cliVersion: "2.1.332",
            sdkVersion: "0.3.332",
            configPath: "~/.local/share/claude-reach/deployments/20261128-sdk332/service.json",
            releaseRoot: "~/.local/share/claude-reach/releases/20261128-sdk332",
            hostStateDir: "~/.local/share/claude-reach/deployments/20261128-sdk332/host",
            browserStateDir: "~/.local/share/claude-reach/deployments/20261128-sdk332/browser",
            lastError: nil,
            sessions: [
                ReachSessionRow(id: "1c094b9d", title: "deepseek-flash", provider: "CLI", status: "8 次请求", attributedProvider: "DeepSeek", updatedAt: "11-28 02:14"),
                ReachSessionRow(id: "5d7a2ba2", title: "claude-sonnet-5[1m]", provider: "CLI", status: "14 次请求", attributedProvider: "ExampleProxy", updatedAt: "11-28 01:05"),
            ],
            cliSessionCount: 2
        )
        store.usage = UsageSnapshot(
            status: "ready",
            windowDays: 7,
            sessions: 18,
            messages: 246,
            inputTokens: 1_842_310,
            outputTokens: 312_940,
            cacheReadTokens: 14_290_120,
            cacheCreationTokens: 980_450,
            models: ["claude-sonnet-5[1m]", "deepseek-flash"],
            daily: [
                DailyUsageRow(date: "2026-11-28", messages: 52, inputTokens: 410_200, outputTokens: 68_120, cacheReadTokens: 3_120_400),
                DailyUsageRow(date: "2026-11-27", messages: 84, inputTokens: 690_500, outputTokens: 112_400, cacheReadTokens: 5_410_000),
                DailyUsageRow(date: "2026-11-26", messages: 61, inputTokens: 420_110, outputTokens: 78_200, cacheReadTokens: 3_620_720),
            ]
        )
        store.plugins = [
            ManagedPluginItem(resource: "claude-hud@claudespace-external", installedVersion: "0.15.0", selectedVersion: "0.15.0", status: "in_sync", enabled: true),
            ManagedPluginItem(resource: "clarity@claudespace-personal", installedVersion: "0.7.6", selectedVersion: "0.7.6", status: "in_sync", enabled: true),
            ManagedPluginItem(resource: "code-review@claudespace-external", installedVersion: "1.0.0", selectedVersion: "1.0.0", status: "in_sync", enabled: true),
        ]
        store.claudeLink = ClaudeLinkSnapshot(installed: true, appVersion: "3.0.0", buildNumber: "3001", daemonState: "running", daemonRunning: true)
        store.pdfTool = PDFToolSnapshot(available: true, version: "Bootstrap PDF 1.0.0", path: "/Applications/Claude Bootstrap.app/Contents/MacOS/BootstrapPDF")
        store.doctorChecks = [
            DoctorCheckItem(id: "K1", name: "python_runtime", subject: nil, status: "passed", reason: "uv tool claude-config 0.12.0"),
            DoctorCheckItem(id: "K2", name: "machine_binding", subject: nil, status: "passed", reason: "~/.claude-config-tool/machine.yaml"),
            DoctorCheckItem(id: "K5", name: "profile_file", subject: "claude-code", status: "passed", reason: "profiles/agents/claude-code/third-party.yaml"),
            DoctorCheckItem(id: "K14", name: "app_preference_interface", subject: "claude-desktop", status: "passed", reason: "Desktop 7.37095.0 semantic probe passed"),
        ]
        store.runs = [
            ConfigRunItem(id: "0196a00c29394500be70928b8fd3930d", status: "applied", createdAt: "2026-11-24T13:07:36Z", scopes: ["claude-desktop"], appliedCount: 3, unchangedCount: 12, interrupted: false),
            ConfigRunItem(id: "064856b23fcf43409cdfd7c9ac3bdeb7", status: "applied", createdAt: "2026-11-20T09:21:15Z", scopes: ["claude-code"], appliedCount: 12, unchangedCount: 140, interrupted: false),
        ]
        return store
    }
}
