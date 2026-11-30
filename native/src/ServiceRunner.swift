import AppKit
import Foundation

struct CommandResult: Equatable {
    let exitCode: Int32
    let stdout: String
    let stderr: String
    let timedOut: Bool
}

enum ServiceError: LocalizedError {
    case executableMissing(String)
    case commandFailed(String)
    case invalidJSON(String)

    var errorDescription: String? {
        switch self {
        case .executableMissing(let path): return "未找到可执行文件：\(path)"
        case .commandFailed(let detail): return detail
        case .invalidJSON(let detail): return "解析返回数据失败：\(detail)"
        }
    }
}

/// Runs external commands off the main thread with bounded timeout and zero shell interpolation.
enum ProcessRunner {
    static func run(
        executable: String,
        arguments: [String],
        timeout: TimeInterval = 20,
        environment: [String: String]? = nil
    ) async -> CommandResult {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                guard FileManager.default.isExecutableFile(atPath: executable) else {
                    continuation.resume(returning: CommandResult(
                        exitCode: 127,
                        stdout: "",
                        stderr: "Executable not found: \(executable)",
                        timedOut: false
                    ))
                    return
                }

                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: executable)
                proc.arguments = arguments

                var env = ProcessInfo.processInfo.environment
                env["LANG"] = "en_US.UTF-8"
                env["NO_COLOR"] = "1"
                if let extra = environment {
                    for (k, v) in extra { env[k] = v }
                }
                proc.environment = env

                let outPipe = Pipe()
                let errPipe = Pipe()
                proc.standardOutput = outPipe
                proc.standardError = errPipe

                var outData = Data()
                var errData = Data()
                let group = DispatchGroup()

                do {
                    try proc.run()
                } catch {
                    continuation.resume(returning: CommandResult(
                        exitCode: 126,
                        stdout: "",
                        stderr: error.localizedDescription,
                        timedOut: false
                    ))
                    return
                }

                group.enter()
                DispatchQueue.global(qos: .utility).async {
                    outData = outPipe.fileHandleForReading.readDataToEndOfFile()
                    group.leave()
                }
                group.enter()
                DispatchQueue.global(qos: .utility).async {
                    errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                    group.leave()
                }

                let done = DispatchSemaphore(value: 0)
                proc.terminationHandler = { _ in done.signal() }

                var timedOut = false
                if done.wait(timeout: .now() + timeout) == .timedOut {
                    timedOut = true
                    proc.terminate()
                    _ = done.wait(timeout: .now() + 2)
                }

                _ = group.wait(timeout: .now() + 3)

                let stdout = String(data: outData, encoding: .utf8) ?? ""
                let stderr = String(data: errData, encoding: .utf8) ?? ""
                continuation.resume(returning: CommandResult(
                    exitCode: timedOut ? 124 : proc.terminationStatus,
                    stdout: stdout,
                    stderr: stderr,
                    timedOut: timedOut
                ))
            }
        }
    }
}

/// Extracts the JSON object from CLI stdout even if leading progress lines exist.
func extractJSONObject(from text: String) -> [String: Any]? {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    if let data = trimmed.data(using: .utf8),
       let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
        return obj
    }
    guard let start = trimmed.firstIndex(of: "{"),
          let end = trimmed.lastIndex(of: "}") else {
        return nil
    }
    let slice = String(trimmed[start...end])
    guard let data = slice.data(using: .utf8),
          let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
        return nil
    }
    return obj
}

/// Concrete adapter talking to official `claude-config v0.12.0`, `launchctl`, `daily/usage.py`,
/// read-only CC Switch SQLite, and Claude Link.
struct BootstrapService {
    let paths: BootstrapPaths

    // MARK: - Claude Desktop App & Process

    func isClaudeDesktopRunning() -> Bool {
        NSWorkspace.shared.runningApplications.contains { app in
            if app.bundleIdentifier == "com.anthropic.claudefordesktop" {
                return true
            }
            if let url = app.bundleURL?.standardizedFileURL.path {
                return url == URL(fileURLWithPath: paths.desktopApp).standardizedFileURL.path
            }
            return false
        }
    }

    func desktopAppVersion() -> String {
        let plist = "\(paths.desktopApp)/Contents/Info.plist"
        guard let data = FileManager.default.contents(atPath: plist),
              let dict = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let ver = dict["CFBundleShortVersionString"] as? String else {
            return "未安装"
        }
        return ver
    }

    // MARK: - claude-config v0.12.0

    func fetchAppProfile() async -> AppProfileSnapshot {
        let res = await ProcessRunner.run(
            executable: paths.claudeConfigCLI,
            arguments: ["app-profile", "inspect", "--app", "claude-desktop", "--machine", paths.machineFile, "--format", "json"],
            timeout: 15
        )
        guard let json = extractJSONObject(from: res.stdout) else {
            return AppProfileSnapshot(errorMessage: res.stderr.isEmpty ? "无法读取 App Profile" : res.stderr)
        }
        return Self.parseAppProfile(json)
    }

    static func parseAppProfile(_ json: [String: Any]) -> AppProfileSnapshot {
        var snap = AppProfileSnapshot()
        if let tool = json["tool"] as? [String: Any], let ver = tool["version"] as? String {
            snap.toolVersion = ver
        }
        if let target = json["target"] as? [String: Any], let file = target["profile_file"] as? String {
            snap.profilePath = file
        }
        snap.revision = (json["revision"] as? String) ?? ""
        snap.ready = (json["ready"] as? Bool) ?? false

        if let decls = json["declarations"] as? [String: Any] {
            var draft = DesktopPreferencesDraft()
            func readString(_ key: String) -> String {
                guard let entry = decls[key] as? [String: Any],
                      entry["declared"] as? Bool == true,
                      let val = entry["value"] as? String else { return "" }
                return val
            }
            func readBool(_ key: String) -> TriStateBool {
                guard let entry = decls[key] as? [String: Any],
                      entry["declared"] as? Bool == true,
                      let val = entry["value"] as? Bool else { return .unset }
                return val ? .enabled : .disabled
            }
            draft.userThemeMode = readString("userThemeMode")
            draft.locale = readString("locale")
            draft.desktopHome = readString("desktopHome")
            draft.chatTabEnabled = readBool("chatTabEnabled")
            draft.autoModeEnabled = readBool("autoModeEnabled")
            draft.builtinBrowserEnabled = readBool("builtinBrowserEnabled")
            snap.draft = draft
        }

        if !snap.ready {
            if let errs = json["errors"] as? [[String: Any]], let first = errs.first {
                snap.errorMessage = (first["message"] as? String) ?? (first["code"] as? String)
            }
        }
        return snap
    }

    func fetchDesktopPlan() async -> DesktopPlanSnapshot {
        let res = await ProcessRunner.run(
            executable: paths.claudeConfigCLI,
            arguments: ["plan", "--app", "claude-desktop", "--machine", paths.machineFile, "--format", "json"],
            timeout: 20
        )
        guard let json = extractJSONObject(from: res.stdout) else {
            return DesktopPlanSnapshot(
                desktopVersion: desktopAppVersion(),
                blockers: [res.stderr.isEmpty ? "plan 执行失败 (exit \(res.exitCode))" : res.stderr]
            )
        }
        return Self.parseDesktopPlan(json, fallbackVersion: desktopAppVersion())
    }

    static func parseDesktopPlan(_ json: [String: Any], fallbackVersion: String) -> DesktopPlanSnapshot {
        var snap = DesktopPlanSnapshot()
        snap.planId = json["plan_id"] as? String
        snap.ready = (json["ready"] as? Bool) ?? false
        snap.desktopVersion = fallbackVersion

        if let checks = json["checks"] as? [[String: Any]] {
            for item in checks {
                let name = item["name"] as? String ?? ""
                let status = item["status"] as? String ?? ""
                if name == "app_preference_interface" {
                    if let ver = item["version"] as? String { snap.desktopVersion = ver }
                    snap.probeLevel = (item["level"] as? String) ?? "unknown"
                    snap.probeStatus = status
                } else if status == "warning", let reason = item["reason"] as? String {
                    snap.warnings.append(reason)
                } else if status == "failed" || status == "blocked", let reason = item["reason"] as? String {
                    snap.blockers.append(reason)
                }
            }
        }
        if let blockers = json["blockers"] as? [[String: Any]] {
            for b in blockers {
                if let msg = (b["reason"] as? String) ?? (b["message"] as? String) ?? (b["code"] as? String) {
                    snap.blockers.append(msg)
                }
            }
        }
        if let decisions = json["decisions"] as? [[String: Any]] {
            snap.pendingChangesCount = decisions.filter {
                let action = ($0["action"] as? String) ?? ""
                return action != "unchanged" && action != "keep" && !action.isEmpty
            }.count
        }
        return snap
    }

    func fetchDataRepoAndDoctor() async -> (DataRepoStatus, [DoctorCheckItem]) {
        async let doctorRes = ProcessRunner.run(
            executable: paths.claudeConfigCLI,
            arguments: ["doctor", "--machine", paths.machineFile, "--no-save", "--format", "json"],
            timeout: 15
        )
        async let dataRes = ProcessRunner.run(
            executable: paths.claudeConfigCLI,
            arguments: ["data", "status", "--machine", paths.machineFile, "--format", "json"],
            timeout: 15
        )
        let (docOut, repoOut) = await (doctorRes, dataRes)

        var checks: [DoctorCheckItem] = []
        if let json = extractJSONObject(from: docOut.stdout),
           let list = json["checks"] as? [[String: Any]] {
            for (idx, item) in list.enumerated() {
                checks.append(DoctorCheckItem(
                    id: (item["id"] as? String) ?? "K\(idx + 1)",
                    name: (item["name"] as? String) ?? "check",
                    subject: item["subject"] as? String,
                    status: (item["status"] as? String) ?? "unknown",
                    reason: (item["reason"] as? String) ?? ""
                ))
            }
        }

        var repo = DataRepoStatus()
        if let json = extractJSONObject(from: repoOut.stdout) {
            let dr = (json["data_repo"] as? [String: Any]) ?? json
            repo.path = (dr["path"] as? String) ?? "—"
            repo.branch = (dr["branch"] as? String) ?? "—"
            repo.head = (dr["head"] as? String) ?? "—"
            repo.state = (dr["state"] as? String) ?? "unknown"
            repo.ahead = (dr["ahead"] as? Int) ?? 0
            repo.behind = (dr["behind"] as? Int) ?? 0
            repo.dirty = (dr["dirty"] as? Bool) ?? false
        }
        return (repo, checks)
    }

    func fetchRuns() async -> [ConfigRunItem] {
        let res = await ProcessRunner.run(
            executable: paths.claudeConfigCLI,
            arguments: ["runs", "--machine", paths.machineFile, "--format", "json"],
            timeout: 15
        )
        guard let json = extractJSONObject(from: res.stdout),
              let list = json["runs"] as? [[String: Any]] else {
            return []
        }
        let parsed: [ConfigRunItem] = list.map { row in
            let ops = row["operations"] as? [String: Any]
            return ConfigRunItem(
                id: (row["run_id"] as? String) ?? "",
                status: (row["status"] as? String) ?? "unknown",
                createdAt: (row["created_at"] as? String) ?? "",
                scopes: (row["scopes"] as? [String]) ?? [],
                appliedCount: (ops?["applied"] as? Int) ?? 0,
                unchangedCount: (ops?["unchanged"] as? Int) ?? 0,
                interrupted: (row["interrupted"] as? Bool) ?? false
            )
        }
        return parsed.sorted { $0.createdAt > $1.createdAt }.prefix(20).map { $0 }
    }

    func fetchPlugins() async -> [ManagedPluginItem] {
        let res = await ProcessRunner.run(
            executable: paths.claudeConfigCLI,
            arguments: ["plugin", "list", "--agent", "claude-code", "--machine", paths.machineFile, "--format", "json"],
            timeout: 20
        )
        guard let json = extractJSONObject(from: res.stdout),
              let list = json["plugins"] as? [[String: Any]] else {
            return []
        }
        return list.map { row in
            ManagedPluginItem(
                resource: (row["resource"] as? String) ?? "unknown",
                installedVersion: (row["installed_version"] as? String) ?? "—",
                selectedVersion: (row["selected_version"] as? String) ?? "—",
                status: (row["status"] as? String) ?? "unknown",
                enabled: (row["enabled"] as? Bool) ?? false
            )
        }
    }

    /// Preview `app-profile edit` and return `(planId, changesSummary)`.
    func previewAppProfileEdit(patch: [String: Any]) async throws -> (planId: String, changesCount: Int) {
        let tmp = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("bootstrap-patch-\(UUID().uuidString).json")
        let data = try JSONSerialization.data(withJSONObject: patch, options: [.sortedKeys])
        try data.write(to: tmp, options: .atomic)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let res = await ProcessRunner.run(
            executable: paths.claudeConfigCLI,
            arguments: ["app-profile", "edit", "--app", "claude-desktop", "--machine", paths.machineFile, "--patch", tmp.path, "--format", "json"],
            timeout: 15
        )
        guard let json = extractJSONObject(from: res.stdout) else {
            throw ServiceError.commandFailed(res.stderr.isEmpty ? "预览失败" : res.stderr)
        }
        guard (json["ready"] as? Bool) == true, let planId = json["plan_id"] as? String else {
            let err = ((json["errors"] as? [[String: Any]])?.first?["message"] as? String) ?? "预览未就绪"
            throw ServiceError.commandFailed(err)
        }
        let changes = (json["changes"] as? [[String: Any]])?.count ?? 0
        return (planId, changes)
    }

    /// Save App Profile declaration (`app-profile edit --write`) and then apply to Desktop (`plan` + `apply`).
    func saveAndApplyDesktopPreferences(patch: [String: Any], expectedPlanId: String, applyNative: Bool) async throws -> String {
        let tmp = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("bootstrap-patch-\(UUID().uuidString).json")
        let data = try JSONSerialization.data(withJSONObject: patch, options: [.sortedKeys])
        try data.write(to: tmp, options: .atomic)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let editRes = await ProcessRunner.run(
            executable: paths.claudeConfigCLI,
            arguments: [
                "app-profile", "edit", "--app", "claude-desktop",
                "--machine", paths.machineFile,
                "--patch", tmp.path,
                "--write", "--expect-plan-id", expectedPlanId,
                "--format", "json",
            ],
            timeout: 20
        )
        guard editRes.exitCode == 0,
              let editJSON = extractJSONObject(from: editRes.stdout),
              (editJSON["status"] as? String) == "ok" else {
            throw ServiceError.commandFailed("保存声明失败：\(editRes.stderr.isEmpty ? editRes.stdout : editRes.stderr)")
        }

        if !applyNative {
            return "声明已保存（未写入原生配置）"
        }

        let plan = await fetchDesktopPlan()
        guard plan.ready, let nativePlanId = plan.planId else {
            throw ServiceError.commandFailed("声明已保存，但原生计划未就绪：\(plan.blockers.joined(separator: "；"))")
        }

        let applyRes = await ProcessRunner.run(
            executable: paths.claudeConfigCLI,
            arguments: [
                "apply", "--app", "claude-desktop",
                "--machine", paths.machineFile,
                "--expect-plan-id", nativePlanId,
                "--format", "json",
            ],
            timeout: 20
        )
        guard applyRes.exitCode == 0 else {
            throw ServiceError.commandFailed("应用原生配置失败：\(applyRes.stderr)")
        }
        return "偏好已保存并应用到 Claude Desktop"
    }

    func applyDesktopPlanAndLaunch() async throws -> String {
        let plan = await fetchDesktopPlan()
        if !isClaudeDesktopRunning(), plan.ready, plan.pendingChangesCount > 0, let planId = plan.planId {
            let applyRes = await ProcessRunner.run(
                executable: paths.claudeConfigCLI,
                arguments: [
                    "apply", "--app", "claude-desktop",
                    "--machine", paths.machineFile,
                    "--expect-plan-id", planId,
                    "--format", "json",
                ],
                timeout: 20
            )
            if applyRes.exitCode != 0 {
                throw ServiceError.commandFailed("应用配置失败：\(applyRes.stderr)")
            }
        }
        let appURL = URL(fileURLWithPath: paths.desktopApp)
        guard FileManager.default.fileExists(atPath: appURL.path) else {
            throw ServiceError.executableMissing(paths.desktopApp)
        }
        let openRes = await ProcessRunner.run(executable: "/usr/bin/open", arguments: ["-a", paths.desktopApp], timeout: 10)
        guard openRes.exitCode == 0 else {
            throw ServiceError.commandFailed("启动 Claude Desktop 失败：\(openRes.stderr)")
        }
        return plan.pendingChangesCount > 0 ? "已同步配置并启动 Claude Desktop" : "配置已是最新，已启动 Claude Desktop"
    }

    func rollbackRun(runId: String, scope: String = "claude-desktop") async throws -> String {
        let targetFlag = scope.contains("claude-code") ? "--agent" : "--app"
        let targetValue = scope.contains("claude-code") ? "claude-code" : "claude-desktop"
        let preview = await ProcessRunner.run(
            executable: paths.claudeConfigCLI,
            arguments: ["rollback", targetFlag, targetValue, "--machine", paths.machineFile, "--run", runId, "--format", "json"],
            timeout: 20
        )
        guard let pJson = extractJSONObject(from: preview.stdout),
              (pJson["ready"] as? Bool) == true,
              let planId = pJson["plan_id"] as? String else {
            throw ServiceError.commandFailed("无法预览回滚：\(preview.stderr.isEmpty ? preview.stdout : preview.stderr)")
        }
        let exec = await ProcessRunner.run(
            executable: paths.claudeConfigCLI,
            arguments: ["rollback", targetFlag, targetValue, "--machine", paths.machineFile, "--run", runId, "--write", "--expect-plan-id", planId, "--format", "json"],
            timeout: 20
        )
        guard exec.exitCode == 0 else {
            throw ServiceError.commandFailed("回滚失败：\(exec.stderr)")
        }
        return "已回滚运行 \(String(runId.prefix(8)))"
    }

    // MARK: - CC Switch (Read-Only)

    func fetchCCSwitch() async -> CCSwitchSnapshot {
        let script = "\(paths.helperScriptsDir)/cc_switch_readonly.py"
        guard FileManager.default.fileExists(atPath: script) else {
            return CCSwitchSnapshot(error: "未找到只读检查脚本")
        }
        let res = await ProcessRunner.run(
            executable: "/usr/bin/python3",
            arguments: [script, paths.ccSwitchDir, paths.claudeCodeConfigDir],
            timeout: 8
        )
        guard let data = res.stdout.data(using: .utf8),
              let snap = try? JSONDecoder().decode(CCSwitchSnapshot.self, from: data) else {
            return CCSwitchSnapshot(error: res.stderr.isEmpty ? "CC Switch 解析失败" : res.stderr)
        }
        return snap
    }

    // MARK: - Reach Service

    func fetchReach(attributions: [CCSwitchSessionAttribution]) async -> ReachSnapshot {
        var snap = ReachSnapshot()
        snap.configPath = paths.reachServiceConfig

        let plistExists = FileManager.default.fileExists(atPath: paths.reachLaunchAgentPlist)
        let configExists = FileManager.default.fileExists(atPath: paths.reachServiceConfig)

        var loopbackOrigin = "http://127.0.0.1:8756"
        if configExists,
           let data = FileManager.default.contents(atPath: paths.reachServiceConfig),
           let cfg = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let gw = cfg["gateway"] as? [String: Any],
               let host = gw["listenHost"] as? String,
               let port = gw["port"] as? Int {
                loopbackOrigin = "http://\(host):\(port)"
                if let pub = gw["trustedPublicOrigin"] as? String, !pub.isEmpty {
                    snap.origin = pub
                } else {
                    snap.origin = loopbackOrigin
                }
            }
            if let provider = cfg["provider"] as? [String: Any], let model = provider["model"] as? String {
                snap.configuredModel = model
            }
            if let rel = cfg["releaseRoot"] as? String {
                snap.releaseRoot = rel
                snap.releaseName = URL(fileURLWithPath: rel).lastPathComponent
            }
            snap.nativeMode = (cfg["nativeMode"] as? Bool) ?? false
            if let bf = cfg["browserFeatures"] as? [String: Any] {
                snap.pushEnabled = (bf["enablePush"] as? Bool) ?? false
            }
            if let sdkDir = cfg["sdkDirectory"] as? String,
               let pkgData = FileManager.default.contents(atPath: "\(sdkDir)/package.json"),
               let pkg = try? JSONSerialization.jsonObject(with: pkgData) as? [String: Any] {
                if let sv = pkg["version"] as? String { snap.sdkVersion = sv }
                if let cv = pkg["claudeCodeVersion"] as? String { snap.cliVersion = cv }
            }
            if let hs = cfg["hostState"] as? String {
                snap.hostStateDir = hs
            }
            if let bs = cfg["browserState"] as? String {
                snap.browserStateDir = bs
            }
            if let root = cfg["root"] as? String {
                let errLog = "\(root)/logs/service.stderr.jsonl"
                if let errText = try? String(contentsOfFile: errLog, encoding: .utf8),
                   let lastLine = errText.split(separator: "\n").last {
                    snap.lastError = String(lastLine)
                }
            }
        }

        let uid = getuid()
        let lc = await ProcessRunner.run(
            executable: "/bin/launchctl",
            arguments: ["print", "gui/\(uid)/io.claudespace.reach"],
            timeout: 6
        )

        if lc.exitCode != 0 {
            snap.state = (plistExists || configExists) ? .stopped : .notInstalled
            snap.launchdState = "unloaded"
        } else {
            let stateVal = Self.matchRegex(#"^\s*state = (.+)$"#, in: lc.stdout) ?? "unknown"
            let pidStr = Self.matchRegex(#"^\s*pid = (\d+)$"#, in: lc.stdout)
            snap.launchdState = stateVal
            snap.pid = pidStr.flatMap(Int.init)
            if stateVal == "running" || stateVal == "active" || snap.pid != nil {
                snap.state = .running
            } else if stateVal == "spawn scheduled" {
                snap.state = .crashLoop
            } else {
                snap.state = .stopped
            }
        }

        if snap.state == .running {
            snap.gatewayReachable = await checkLoopbackHTTP(origin: loopbackOrigin, hostHeader: URL(string: snap.origin)?.host.flatMap { h in
                if let p = URL(string: snap.origin)?.port { return "\(h):\(p)" }
                return h
            })
            if snap.isPublicHTTPS {
                let connOut = "\(NSHomeDirectory())/.local/share/claude-reach/connector/connector.stdout.jsonl"
                let connLC = await ProcessRunner.run(
                    executable: "/bin/launchctl",
                    arguments: ["print", "gui/\(uid)/io.claudespace.reach-connector"],
                    timeout: 4
                )
                let connRunning = connLC.exitCode == 0 && (connLC.stdout.contains("state = running") || connLC.stdout.contains("state = active") || Self.matchRegex(#"^\s*pid = (\d+)$"#, in: connLC.stdout) != nil)
                if connRunning,
                   let logText = try? String(contentsOfFile: connOut, encoding: .utf8),
                   let last = logText.split(separator: "\n").last {
                    snap.relayConnected = last.contains("\"connected\"")
                }
            }
            // Query live CLI sessions if node + reach.js exist
            if !snap.releaseRoot.isEmpty, !snap.hostStateDir.isEmpty {
                let node = Self.findNodeExecutable()
                let reachJS = "\(snap.releaseRoot)/bin/reach.js"
                if FileManager.default.fileExists(atPath: reachJS) {
                    let inspectRes = await ProcessRunner.run(
                        executable: node,
                        arguments: [reachJS, "inspect", "--state-dir", snap.hostStateDir],
                        timeout: 6
                    )
                    if let json = extractJSONObject(from: inspectRes.stdout) {
                        if let nid = json["nodeId"] as? String {
                            snap.nodeId = nid
                        }
                        if let binding = json["binding"] as? [String: Any], let liveModel = binding["model"] as? String {
                            snap.configuredModel = liveModel
                        }
                        if let sess = json["sessions"] as? [String: Any] {
                            snap.cliSessionCount = (sess["managedCliCount"] as? Int) ?? (sess["count"] as? Int) ?? 0
                        }
                    }
                }
            }
            if !snap.releaseRoot.isEmpty, !snap.browserStateDir.isEmpty {
                if let gwStatus = await fetchReachGatewayStatus(releaseRoot: snap.releaseRoot, browserStateDir: snap.browserStateDir) {
                    snap.pairedDevices = gwStatus.devices
                }
            }
        }

        // Populate recent sessions from CC Switch proxy attributions as fallback visibility
        if snap.sessions.isEmpty && !attributions.isEmpty {
            snap.sessions = attributions.prefix(8).map { item in
                let date = Date(timeIntervalSince1970: TimeInterval(item.lastSeen))
                let fmt = DateFormatter()
                fmt.dateFormat = "MM-dd HH:mm"
                return ReachSessionRow(
                    id: item.sessionId,
                    title: item.model.isEmpty ? "Claude 会话" : item.model,
                    provider: "CLI",
                    status: "\(item.requestCount) 次请求",
                    attributedProvider: item.providerName,
                    updatedAt: fmt.string(from: date)
                )
            }
        }

        return snap
    }

    func controlReach(start: Bool) async throws -> String {
        let uid = getuid()
        let target = "gui/\(uid)/io.claudespace.reach"
        if start {
            guard FileManager.default.fileExists(atPath: paths.reachLaunchAgentPlist) else {
                throw ServiceError.executableMissing(paths.reachLaunchAgentPlist)
            }
            let res = await ProcessRunner.run(
                executable: "/bin/launchctl",
                arguments: ["bootstrap", "gui/\(uid)", paths.reachLaunchAgentPlist],
                timeout: 10
            )
            if res.exitCode != 0 {
                // If already loaded in spawn scheduled, try kickstart
                let kick = await ProcessRunner.run(
                    executable: "/bin/launchctl",
                    arguments: ["kickstart", "-k", target],
                    timeout: 10
                )
                guard kick.exitCode == 0 else {
                    throw ServiceError.commandFailed("启动 Reach 失败：\(res.stderr)")
                }
            }
            return "已请求启动 Reach 服务"
        } else {
            let res = await ProcessRunner.run(
                executable: "/bin/launchctl",
                arguments: ["bootout", target],
                timeout: 10
            )
            guard res.exitCode == 0 else {
                throw ServiceError.commandFailed("停止 Reach 失败：\(res.stderr)")
            }
            return "已停止 Reach 服务"
        }
    }

    func fetchReachGatewayStatus(releaseRoot: String, browserStateDir: String) async -> ReachGatewayStatus? {
        let script = "\(releaseRoot)/bin/reach-browser.js"
        guard !browserStateDir.isEmpty, FileManager.default.fileExists(atPath: script) else { return nil }
        let node = Self.findNodeExecutable()
        let res = await ProcessRunner.run(
            executable: node,
            arguments: [script, "status", "--state-dir", browserStateDir],
            timeout: 5
        )
        guard res.exitCode == 0, let json = extractJSONObject(from: res.stdout) else { return nil }
        return Self.parseGatewayStatus(json)
    }

    static func parseGatewayStatus(_ json: [String: Any]) -> ReachGatewayStatus {
        let pairedCount = (json["pairedCount"] as? Int) ?? 0
        let pairPending = (json["pairPending"] as? Bool) ?? false
        let rawDevices = (json["devices"] as? [[String: Any]]) ?? []
        let devices: [ReachPairedDevice] = rawDevices.enumerated().map { idx, row in
            let pairedMs = (row["pairedAt"] as? Double) ?? 0
            let lastActiveMs = (row["lastActiveAt"] as? Double) ?? pairedMs
            let expiresMs = (row["expiresAt"] as? Double) ?? 0
            let label = (row["deviceLabel"] as? String) ?? "已配对设备"
            let devId = (row["deviceId"] as? String) ?? "\(label)-\(Int(pairedMs))-\(idx)"
            return ReachPairedDevice(
                deviceId: devId,
                deviceLabel: label,
                pairedAt: Date(timeIntervalSince1970: pairedMs / 1000.0),
                lastActiveAt: Date(timeIntervalSince1970: lastActiveMs / 1000.0),
                expiresAt: Date(timeIntervalSince1970: expiresMs / 1000.0),
                online: (row["online"] as? Bool) ?? false
            )
        }
        return ReachGatewayStatus(pairedCount: pairedCount, pairPending: pairPending, devices: devices)
    }

    func revokeReachDevice(releaseRoot: String, browserStateDir: String, deviceId: String) async throws -> Bool {
        let script = "\(releaseRoot)/bin/reach-browser.js"
        guard FileManager.default.fileExists(atPath: script) else {
            throw ServiceError.executableMissing(script)
        }
        let node = Self.findNodeExecutable()
        let res = await ProcessRunner.run(
            executable: node,
            arguments: [script, "revoke", "--state-dir", browserStateDir, "--device-id", deviceId],
            timeout: 6
        )
        guard res.exitCode == 0, let json = extractJSONObject(from: res.stdout) else {
            throw ServiceError.commandFailed("断开该设备失败")
        }
        return (json["revoked"] as? Bool) ?? false
    }

    func revokeAllReachDevices(releaseRoot: String, browserStateDir: String) async throws -> Int {
        let script = "\(releaseRoot)/bin/reach-browser.js"
        guard FileManager.default.fileExists(atPath: script) else {
            throw ServiceError.executableMissing(script)
        }
        let node = Self.findNodeExecutable()
        let res = await ProcessRunner.run(
            executable: node,
            arguments: [script, "revoke-all", "--state-dir", browserStateDir],
            timeout: 6
        )
        guard res.exitCode == 0, let json = extractJSONObject(from: res.stdout) else {
            throw ServiceError.commandFailed("断开已配对设备失败")
        }
        return (json["revokedCount"] as? Int) ?? 0
    }

    func generateReachPairingCode(releaseRoot: String, browserStateDir: String) async throws -> ReachPairingTicket {
        let script = "\(releaseRoot)/bin/reach-browser.js"
        guard FileManager.default.fileExists(atPath: script) else {
            throw ServiceError.executableMissing(script)
        }
        guard !browserStateDir.isEmpty else {
            throw ServiceError.commandFailed("未找到 Reach 浏览器状态目录")
        }
        let node = Self.findNodeExecutable()
        let res = await ProcessRunner.run(
            executable: node,
            arguments: [script, "pair", "--state-dir", browserStateDir],
            timeout: 8
        )
        guard res.exitCode == 0, let json = extractJSONObject(from: res.stdout) else {
            throw ServiceError.commandFailed("生成配对码失败：\(res.stderr.isEmpty ? res.stdout : res.stderr)")
        }
        return try Self.parsePairingTicket(json)
    }

    static func parsePairingTicket(_ json: [String: Any]) throws -> ReachPairingTicket {
        guard let code = json["code"] as? String, !code.isEmpty,
              let origin = json["origin"] as? String,
              let expiresMs = json["expiresAt"] as? Double else {
            throw ServiceError.invalidJSON("配对码响应字段不完整")
        }
        let localOnly = (json["localOnly"] as? Bool) ?? true
        return ReachPairingTicket(
            code: code,
            origin: origin,
            expiresAt: Date(timeIntervalSince1970: expiresMs / 1000.0),
            localOnly: localOnly
        )
    }

    // MARK: - Local Usage (daily/usage.py)

    func fetchUsage(windowDays: Int) async -> UsageSnapshot {
        let usageScript = "\(paths.helperScriptsDir)/usage.py"
        let projectsDir = "\(paths.claudeCodeConfigDir)/projects"
        guard FileManager.default.fileExists(atPath: usageScript) else {
            return UsageSnapshot(status: "unavailable", windowDays: windowDays, error: "未找到 usage.py")
        }
        guard FileManager.default.fileExists(atPath: projectsDir) else {
            return UsageSnapshot(status: "no-records", windowDays: windowDays)
        }

        let now = Date()
        let start = Calendar.current.date(byAdding: .day, value: -windowDays, to: now) ?? now
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]
        let tz = TimeZone.current.identifier

        let pyCode = """
        import json, sys
        sys.path.insert(0, sys.argv[1])
        import usage
        res = usage.inspect([{'sourceRef': 'claude-code', 'root': sys.argv[2]}], sys.argv[3], sys.argv[4], sys.argv[5])
        print(json.dumps(res, ensure_ascii=False))
        """
        let res = await ProcessRunner.run(
            executable: "/usr/bin/python3",
            arguments: ["-c", pyCode, paths.helperScriptsDir, projectsDir, iso.string(from: start), iso.string(from: now), tz],
            timeout: 15
        )
        guard let json = extractJSONObject(from: res.stdout) else {
            return UsageSnapshot(status: "error", windowDays: windowDays, error: res.stderr.isEmpty ? "用量统计失败" : res.stderr)
        }
        return Self.parseUsage(json, windowDays: windowDays)
    }

    static func parseUsage(_ json: [String: Any], windowDays: Int) -> UsageSnapshot {
        var snap = UsageSnapshot(
            status: (json["status"] as? String) ?? "unknown",
            windowDays: windowDays,
            sessions: (json["sessions"] as? Int) ?? 0,
            messages: (json["messages"] as? Int) ?? 0
        )
        if let totals = json["observedTotals"] as? [String: Any] {
            snap.inputTokens = (totals["input_tokens"] as? Int) ?? 0
            snap.outputTokens = (totals["output_tokens"] as? Int) ?? 0
            snap.cacheReadTokens = (totals["cache_read_input_tokens"] as? Int) ?? 0
            snap.cacheCreationTokens = (totals["cache_creation_input_tokens"] as? Int) ?? 0
        }
        snap.models = (json["models"] as? [String]) ?? []
        if let days = json["daily"] as? [[String: Any]] {
            snap.daily = days.reversed().map { row in
                let tok = row["tokens"] as? [String: Any]
                return DailyUsageRow(
                    date: (row["date"] as? String) ?? "",
                    messages: (row["messages"] as? Int) ?? 0,
                    inputTokens: (tok?["input_tokens"] as? Int) ?? 0,
                    outputTokens: (tok?["output_tokens"] as? Int) ?? 0,
                    cacheReadTokens: (tok?["cache_read_input_tokens"] as? Int) ?? 0
                )
            }
        }
        return snap
    }

    // MARK: - Claude Link & PDF Tool

    func fetchClaudeLink() async -> ClaudeLinkSnapshot {
        var snap = ClaudeLinkSnapshot()
        let plistPath = "\(paths.claudeLinkApp)/Contents/Info.plist"
        if let data = FileManager.default.contents(atPath: plistPath),
           let dict = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] {
            snap.installed = true
            snap.appVersion = (dict["CFBundleShortVersionString"] as? String) ?? "—"
            snap.buildNumber = (dict["CFBundleVersion"] as? String) ?? "—"
        }
        let lc = await ProcessRunner.run(
            executable: "/bin/launchctl",
            arguments: ["print", "system/local.codex.ClaudeLink.executor"],
            timeout: 5
        )
        if lc.exitCode == 0 {
            let st = Self.matchRegex(#"^\s*state = (.+)$"#, in: lc.stdout) ?? "loaded"
            snap.daemonState = st
            snap.daemonRunning = (st == "running" || st == "active")
        } else {
            snap.daemonState = "未加载"
            snap.daemonRunning = false
        }
        return snap
    }

    func fetchPDFTool() async -> PDFToolSnapshot {
        let candidates = [
            Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("BootstrapPDF").path,
            "\(paths.helperScriptsDir)/../build/BootstrapPDF",
        ].compactMap { $0 }
        guard let found = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
            return PDFToolSnapshot(available: false, version: "未内置", path: "")
        }
        let res = await ProcessRunner.run(executable: found, arguments: ["--version"], timeout: 5)
        let ver = res.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        return PDFToolSnapshot(available: res.exitCode == 0, version: ver.isEmpty ? "1.0.0" : ver, path: found)
    }

    // MARK: - Context Protection & PDF PreToolUse Hook (daily/context_guard.py)

    func fetchContextGuard() async -> ContextGuardSnapshot {
        let script = "\(paths.helperScriptsDir)/context_guard.py"
        guard FileManager.default.fileExists(atPath: script) else {
            return ContextGuardSnapshot(available: false, error: "未找到 context_guard.py")
        }
        let res = await ProcessRunner.run(
            executable: "/usr/bin/python3",
            arguments: [script, "inspect"],
            timeout: 8
        )
        guard res.exitCode == 0, let json = extractJSONObject(from: res.stdout) else {
            return ContextGuardSnapshot(available: false, error: res.stderr.isEmpty ? "上下文保护状态读取失败" : res.stderr)
        }
        return Self.parseContextGuard(json)
    }

    func runContextGuardAction(_ action: String) async throws -> ContextGuardSnapshot {
        let script = "\(paths.helperScriptsDir)/context_guard.py"
        guard FileManager.default.fileExists(atPath: script) else {
            throw ServiceError.executableMissing(script)
        }
        let res = await ProcessRunner.run(
            executable: "/usr/bin/python3",
            arguments: [script, action],
            timeout: 10
        )
        guard res.exitCode == 0, let json = extractJSONObject(from: res.stdout) else {
            throw ServiceError.commandFailed("执行 \(action) 失败：\(res.stderr.isEmpty ? res.stdout : res.stderr)")
        }
        return Self.parseContextGuard(json)
    }

    static func parseContextGuard(_ json: [String: Any]) -> ContextGuardSnapshot {
        var snap = ContextGuardSnapshot()
        snap.available = (json["status"] as? String) == "ok"
        snap.isThirdParty = (json["isThirdParty"] as? Bool) ?? false
        snap.matchedProfileKey = (json["matchedProfileKey"] as? String) ?? ""
        snap.matchedProfileLabel = (json["matchedProfileLabel"] as? String) ?? "—"
        snap.matchedSource = (json["matchedSource"] as? String) ?? "—"
        snap.rulesFile = (json["rulesFile"] as? String) ?? ""
        snap.targetTopLevelWindow = (json["targetTopLevelWindow"] as? Int) ?? 0
        snap.currentTopLevelWindow = json["currentTopLevelWindow"] as? Int
        snap.conflictingEnvValue = json["conflictingEnvValue"] as? String
        snap.inSync = (json["inSync"] as? Bool) ?? false
        snap.pdfHookEnabled = (json["pdfHookEnabled"] as? Bool) ?? false
        if let rows = json["models"] as? [[String: Any]] {
            snap.models = rows.compactMap { row in
                guard let model = row["model"] as? String,
                      let win = row["autoCompactWindow"] as? Int,
                      let compact = row["effectiveCompactAt"] as? Int else { return nil }
                return ContextGuardModelRow(
                    model: model,
                    tier: (row["tier"] as? String) ?? "1m",
                    autoCompactWindow: win,
                    effectiveCompactAt: compact
                )
            }
        }
        return snap
    }

    // MARK: - Helpers

    private func checkLoopbackHTTP(origin: String, hostHeader: String? = nil) async -> Bool {
        guard let url = URL(string: origin),
              let host = url.host,
              host == "127.0.0.1" || host == "localhost" else { return false }
        var req = URLRequest(url: url)
        if let hostHeader, !hostHeader.isEmpty {
            req.setValue(hostHeader, forHTTPHeaderField: "Host")
        }
        req.timeoutInterval = 2.0
        let config = URLSessionConfiguration.ephemeral
        config.connectionProxyDictionary = [:]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        do {
            let (_, resp) = try await session.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            return code == 200 || code == 403
        } catch {
            return false
        }
    }

    private static func findNodeExecutable() -> String {
        let home = NSHomeDirectory()
        let candidates = [
            "\(home)/.nvm/versions/node/v22.22.0/bin/node",
            "/opt/homebrew/bin/node",
            "/usr/local/bin/node",
        ]
        return candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) ?? candidates[0]
    }

    static func matchRegex(_ pattern: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.anchorsMatchLines]),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              match.numberOfRanges >= 2,
              let range = Range(match.range(at: 1), in: text) else {
            return nil
        }
        return String(text[range]).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
