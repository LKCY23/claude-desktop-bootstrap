import Foundation

/// Auto-discovered local paths with optional UserDefaults overrides.
/// Zero CLI flags required for normal use.
struct BootstrapPaths: Equatable, Codable {
    var claudeConfigCLI: String
    var machineFile: String
    var desktopApp: String
    var claudeCodeConfigDir: String
    var ccSwitchDir: String
    var reachLaunchAgentPlist: String
    var reachServiceConfig: String
    var claudeLinkApp: String
    var helperScriptsDir: String

    static func discover(
        home: String = NSHomeDirectory(),
        bundleResourcePath: String? = Bundle.main.resourcePath
    ) -> BootstrapPaths {
        let fm = FileManager.default

        let cliCandidates = [
            "\(home)/.local/bin/claude-config",
            "/opt/homebrew/bin/claude-config",
            "/usr/local/bin/claude-config",
        ]
        let cli = cliCandidates.first(where: { fm.isExecutableFile(atPath: $0) }) ?? cliCandidates[0]

        let reachPlist = "\(home)/Library/LaunchAgents/io.claudespace.reach.plist"
        let reachConfig = discoverReachConfig(plistPath: reachPlist, home: home)

        let helperCandidates = [
            bundleResourcePath.map { "\($0)/helpers" },
            "\(home)/claude-desktop-bootstrap/daily",
        ].compactMap { $0 }
        let helpers = helperCandidates.first(where: { fm.fileExists(atPath: "\($0)/usage.py") })
            ?? "\(home)/claude-desktop-bootstrap/daily"

        return BootstrapPaths(
            claudeConfigCLI: cli,
            machineFile: "\(home)/.claude-config-tool/machine.yaml",
            desktopApp: "/Applications/Claude.app",
            claudeCodeConfigDir: "\(home)/.claude",
            ccSwitchDir: "\(home)/.cc-switch",
            reachLaunchAgentPlist: reachPlist,
            reachServiceConfig: reachConfig,
            claudeLinkApp: "/Applications/Claude Link.app",
            helperScriptsDir: helpers
        )
    }

    static func discoverReachConfig(plistPath: String, home: String) -> String {
        if let data = FileManager.default.contents(atPath: plistPath),
           let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
           let args = plist["ProgramArguments"] as? [String],
           let idx = args.firstIndex(of: "--config"),
           idx + 1 < args.count {
            return args[idx + 1]
        }
        let deploymentsDir = "\(home)/.local/share/claude-reach/deployments"
        if let items = try? FileManager.default.contentsOfDirectory(atPath: deploymentsDir) {
            for item in items.sorted() {
                let candidate = "\(deploymentsDir)/\(item)/service.json"
                if FileManager.default.fileExists(atPath: candidate) {
                    return candidate
                }
            }
        }
        return "\(deploymentsDir)/20261105-completion/service.json"
    }

    private static let defaultsKey = "BootstrapPaths.overrides.v3"

    static func loadWithOverrides() -> BootstrapPaths {
        let base = discover()
        guard let data = UserDefaults.standard.data(forKey: defaultsKey),
              let saved = try? JSONDecoder().decode(BootstrapPaths.self, from: data) else {
            return base
        }
        return saved
    }

    func saveOverrides() {
        if let data = try? JSONEncoder().encode(self) {
            UserDefaults.standard.set(data, forKey: Self.defaultsKey)
        }
    }

    static func resetOverrides() {
        UserDefaults.standard.removeObject(forKey: defaultsKey)
    }
}

// MARK: - Desktop Preferences (claude-config v0.12.0 app-profile)

enum TriStateBool: String, CaseIterable, Identifiable, Equatable {
    case unset = "unset"
    case enabled = "true"
    case disabled = "false"

    var id: String { rawValue }
    var label: String {
        switch self {
        case .unset: return "跟随默认"
        case .enabled: return "开启"
        case .disabled: return "关闭"
        }
    }
}

struct DesktopPreferencesDraft: Equatable {
    var userThemeMode: String = ""        // "", "system", "light", "dark"
    var locale: String = ""               // "", "zh-CN", "en-US", etc.
    var desktopHome: String = ""          // "", "standard", "off"
    var chatTabEnabled: TriStateBool = .unset
    var autoModeEnabled: TriStateBool = .unset
    var builtinBrowserEnabled: TriStateBool = .unset

    var changedCountFrom: (DesktopPreferencesDraft) -> Int {
        { baseline in
            var count = 0
            if userThemeMode != baseline.userThemeMode { count += 1 }
            if locale != baseline.locale { count += 1 }
            if desktopHome != baseline.desktopHome { count += 1 }
            if chatTabEnabled != baseline.chatTabEnabled { count += 1 }
            if autoModeEnabled != baseline.autoModeEnabled { count += 1 }
            if builtinBrowserEnabled != baseline.builtinBrowserEnabled { count += 1 }
            return count
        }
    }

    func diffItems(from baseline: DesktopPreferencesDraft) -> [PreferenceDiffItem] {
        var items: [PreferenceDiffItem] = []
        func appendIfChanged(_ key: String, _ title: String, _ oldVal: String, _ newVal: String) {
            if oldVal != newVal {
                items.append(PreferenceDiffItem(
                    field: key,
                    title: title,
                    before: oldVal.isEmpty ? "跟随默认" : oldVal,
                    after: newVal.isEmpty ? "跟随默认" : newVal
                ))
            }
        }
        appendIfChanged("userThemeMode", "外观主题", baseline.userThemeMode, userThemeMode)
        appendIfChanged("locale", "界面语言", baseline.locale, locale)
        appendIfChanged("desktopHome", "桌面首页", baseline.desktopHome, desktopHome)
        if baseline.chatTabEnabled != chatTabEnabled {
            items.append(PreferenceDiffItem(field: "chatTabEnabled", title: "Chat 标签页", before: baseline.chatTabEnabled.label, after: chatTabEnabled.label))
        }
        if baseline.autoModeEnabled != autoModeEnabled {
            items.append(PreferenceDiffItem(field: "autoModeEnabled", title: "Auto 模式", before: baseline.autoModeEnabled.label, after: autoModeEnabled.label))
        }
        if baseline.builtinBrowserEnabled != builtinBrowserEnabled {
            items.append(PreferenceDiffItem(field: "builtinBrowserEnabled", title: "内置浏览器", before: baseline.builtinBrowserEnabled.label, after: builtinBrowserEnabled.label))
        }
        return items
    }

    /// Builds `claude-config app-profile edit --patch` payload (schema_version: 1, set, unset).
    func patchDictionary(from baseline: DesktopPreferencesDraft) -> [String: Any] {
        var setMap: [String: Any] = [:]
        var unsetList: [String] = []

        func handleString(_ key: String, _ oldVal: String, _ newVal: String) {
            guard oldVal != newVal else { return }
            let trimmed = newVal.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                unsetList.append(key)
            } else {
                setMap[key] = trimmed
            }
        }

        func handleBool(_ key: String, _ oldVal: TriStateBool, _ newVal: TriStateBool) {
            guard oldVal != newVal else { return }
            switch newVal {
            case .unset: unsetList.append(key)
            case .enabled: setMap[key] = true
            case .disabled: setMap[key] = false
            }
        }

        handleString("userThemeMode", baseline.userThemeMode, userThemeMode)
        handleString("locale", baseline.locale, locale)
        handleString("desktopHome", baseline.desktopHome, desktopHome)
        handleBool("chatTabEnabled", baseline.chatTabEnabled, chatTabEnabled)
        handleBool("autoModeEnabled", baseline.autoModeEnabled, autoModeEnabled)
        handleBool("builtinBrowserEnabled", baseline.builtinBrowserEnabled, builtinBrowserEnabled)

        var payload: [String: Any] = ["schema_version": 1]
        if !setMap.isEmpty { payload["set"] = setMap }
        if !unsetList.isEmpty { payload["unset"] = unsetList }
        return payload
    }
}

struct PreferenceDiffItem: Identifiable, Equatable {
    var id: String { field }
    let field: String
    let title: String
    let before: String
    let after: String
}

struct AppProfileSnapshot: Equatable {
    var toolVersion: String = "—"
    var profilePath: String = "—"
    var revision: String = ""
    var ready: Bool = false
    var draft: DesktopPreferencesDraft = DesktopPreferencesDraft()
    var errorMessage: String? = nil
}

struct DesktopPlanSnapshot: Equatable {
    var planId: String? = nil
    var ready: Bool = false
    var desktopVersion: String = "—"
    var probeLevel: String = "—"
    var probeStatus: String = "unknown"
    var pendingChangesCount: Int = 0
    var warnings: [String] = []
    var blockers: [String] = []
}

// MARK: - Overview, Config & Doctor

struct DataRepoStatus: Equatable {
    var path: String = "—"
    var branch: String = "—"
    var head: String = "—"
    var state: String = "unknown"
    var ahead: Int = 0
    var behind: Int = 0
    var dirty: Bool = false
}

struct DoctorCheckItem: Identifiable, Equatable {
    let id: String
    let name: String
    let subject: String?
    let status: String
    let reason: String
}

struct ConfigRunItem: Identifiable, Equatable {
    let id: String
    let status: String
    let createdAt: String
    let scopes: [String]
    let appliedCount: Int
    let unchangedCount: Int
    let interrupted: Bool
}

struct ManagedPluginItem: Identifiable, Equatable {
    var id: String { resource }
    let resource: String
    let installedVersion: String
    let selectedVersion: String
    let status: String
    let enabled: Bool
}

// MARK: - CC Switch (Read-Only, Zero Secret)

struct CCSwitchSessionAttribution: Identifiable, Equatable, Codable {
    var id: String { sessionId }
    let sessionId: String
    let providerName: String
    let model: String
    let requestCount: Int
    let lastSeen: Int
}

struct CCSwitchSnapshot: Equatable, Codable {
    var available: Bool = false
    var mode: String = "unknown"
    var activeProviderName: String? = nil
    var proxyRouteId: String? = nil
    var targetConfigMatched: Bool = false
    var sessionAttributions: [CCSwitchSessionAttribution] = []
    var totalProxySessions: Int = 0
    var error: String? = nil
}

// MARK: - Reach Service

enum ReachRunState: String, Equatable {
    case running = "运行中"
    case crashLoop = "重启循环"
    case stopped = "已停止"
    case notInstalled = "未配置"
}

struct ReachSessionRow: Identifiable, Equatable {
    let id: String
    let title: String
    let provider: String
    let status: String
    let attributedProvider: String?
    let updatedAt: String
}

struct ReachPairingTicket: Equatable {
    let code: String
    let origin: String
    let expiresAt: Date
    let localOnly: Bool

    var isPublicHTTPS: Bool {
        origin.hasPrefix("https://")
    }

    var scopeBadgeText: String {
        isPublicHTTPS ? "公网 HTTPS · 自动续期" : "仅本机 · 30 分钟"
    }

    var pairingURL: String {
        let base = origin.hasSuffix("/") ? String(origin.dropLast()) : origin
        return "\(base)/#pair=\(code)"
    }

    var formattedShareText: String {
        "访问地址：\(origin)\n一次性配对码：\(code)"
    }
}

struct ReachPairedDevice: Identifiable, Equatable {
    var id: String { deviceId }
    let deviceId: String
    let deviceLabel: String
    let pairedAt: Date
    let lastActiveAt: Date
    let expiresAt: Date
    let online: Bool

    var symbolName: String {
        let lower = deviceLabel.lowercased()
        if lower.contains("iphone") { return "iphone" }
        if lower.contains("ipad") { return "ipad" }
        if lower.contains("android") { return "smartphone" }
        if lower.contains("mac") || lower.contains("windows") { return "laptopcomputer" }
        return "globe"
    }
}

struct ReachGatewayStatus: Equatable {
    let pairedCount: Int
    let pairPending: Bool
    let devices: [ReachPairedDevice]
}

struct ReachSnapshot: Equatable {
    var state: ReachRunState = .notInstalled
    var launchdState: String = "—"
    var pid: Int? = nil
    var origin: String = "http://127.0.0.1:8756"
    var gatewayReachable: Bool = false
    var relayConnected: Bool = false
    var pairedDevices: [ReachPairedDevice] = []
    var configuredModel: String = "—"
    var releaseName: String = "—"
    var nativeMode: Bool = false
    var pushEnabled: Bool = false
    var cliVersion: String = ""
    var sdkVersion: String = ""
    var configPath: String = ""
    var releaseRoot: String = ""
    var hostStateDir: String = ""
    var browserStateDir: String = ""
    var nodeId: String = ""
    var lastError: String? = nil
    var sessions: [ReachSessionRow] = []
    var cliSessionCount: Int = 0

    var isPublicHTTPS: Bool {
        origin.hasPrefix("https://")
    }

    var onlineDeviceCount: Int {
        pairedDevices.filter(\.online).count
    }

    var runtimeSummary: String {
        if !cliVersion.isEmpty && !sdkVersion.isEmpty {
            return "Claude Code \(cliVersion) · SDK \(sdkVersion)"
        }
        if !cliVersion.isEmpty { return "Claude Code \(cliVersion)" }
        if !sdkVersion.isEmpty { return "SDK \(sdkVersion)" }
        return "—"
    }
}

// MARK: - Local Usage & Companion Tools

struct DailyUsageRow: Identifiable, Equatable {
    var id: String { date }
    let date: String
    let messages: Int
    let inputTokens: Int
    let outputTokens: Int
    let cacheReadTokens: Int
}

struct UsageSnapshot: Equatable {
    var status: String = "idle"
    var windowDays: Int = 7
    var sessions: Int = 0
    var messages: Int = 0
    var inputTokens: Int = 0
    var outputTokens: Int = 0
    var cacheReadTokens: Int = 0
    var cacheCreationTokens: Int = 0
    var models: [String] = []
    var daily: [DailyUsageRow] = []
    var error: String? = nil
}

struct ClaudeLinkSnapshot: Equatable {
    var installed: Bool = false
    var appVersion: String = "—"
    var buildNumber: String = "—"
    var daemonState: String = "unknown"
    var daemonRunning: Bool = false
}

struct PDFToolSnapshot: Equatable {
    var available: Bool = false
    var version: String = "—"
    var path: String = ""
}

struct ContextGuardModelRow: Identifiable, Equatable {
    var id: String { model }
    let model: String
    let tier: String
    let autoCompactWindow: Int
    let effectiveCompactAt: Int
}

struct ContextGuardSnapshot: Equatable {
    var available: Bool = false
    var isThirdParty: Bool = false
    var matchedProfileKey: String = ""
    var matchedProfileLabel: String = "—"
    var matchedSource: String = "—"
    var rulesFile: String = ""
    var targetTopLevelWindow: Int = 0
    var currentTopLevelWindow: Int? = nil
    var conflictingEnvValue: String? = nil
    var inSync: Bool = false
    var models: [ContextGuardModelRow] = []
    var pdfHookEnabled: Bool = false
    var error: String? = nil
}
