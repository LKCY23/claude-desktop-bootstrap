import SwiftUI

struct OverviewView: View {
    @ObservedObject var store: BootstrapStore
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Form {
            // Hero Claude Desktop status
            Section {
                HStack(spacing: 14) {
                    AppleIconBadge(systemImage: "macwindow", color: BootstrapBrand.accent(scheme), size: 38)
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 8) {
                            Text("Claude Desktop")
                                .font(.headline)
                            Text(store.desktopPlan.desktopVersion)
                                .font(.callout)
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                            StatusPill(
                                text: store.desktopRunning ? "运行中" : (store.desktopPlan.ready ? "就绪" : "待检查"),
                                tone: store.desktopRunning ? .positive : (store.desktopPlan.ready ? .positive : .warning)
                            )
                        }
                        Text(probeSubtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(store.desktopRunning ? "切到前台" : "检查并启动") {
                        Task { await store.launchClaudeDesktop() }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(BootstrapBrand.accent(scheme))
                    .focusEffectDisabled()
                    .disabled(store.isMutating)
                }
                .padding(.vertical, 4)
                .listRowBackground(BootstrapBrand.heroWash(scheme))

                HStack(spacing: 16) {
                    MetricSummaryCell(
                        title: "配置工具",
                        value: "v\(store.appProfile.toolVersion)",
                        subtitle: store.dataRepo.branch == "—" ? "本机配置正常" : "\(store.dataRepo.branch) · \(store.dataRepo.head)",
                        tone: store.appProfile.ready ? .positive : .warning
                    )
                    Divider().frame(height: 36)
                    MetricSummaryCell(
                        title: "CC Switch 路由",
                        value: ccSwitchLabel,
                        subtitle: store.ccSwitch.activeProviderName ?? "未检测到当前供应商",
                        tone: store.ccSwitch.available ? .accent : .neutral
                    )
                    Divider().frame(height: 36)
                    MetricSummaryCell(
                        title: "Reach 远程服务",
                        value: store.reach.state.rawValue,
                        subtitle: store.reach.state == .running
                            ? (store.reach.pairedDevices.isEmpty
                                ? "已就绪 · 暂无配对设备"
                                : (store.reach.onlineDeviceCount > 0
                                    ? "\(store.reach.onlineDeviceCount) 台在线 · 共 \(store.reach.pairedDevices.count) 台配对"
                                    : "已配对 \(store.reach.pairedDevices.count) 台设备"))
                            : reachStateSubtitle,
                        tone: reachTone
                    )
                }
                .padding(.vertical, 4)
            } header: {
                Text("当前工作环境")
            }

            if !store.desktopPlan.blockers.isEmpty || store.reach.state == .crashLoop {
                Section("需要关注") {
                    ForEach(store.desktopPlan.blockers, id: \.self) { blocker in
                        Label(blocker, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(BootstrapBrand.statusColor(.danger, scheme: scheme))
                    }
                    if store.reach.state == .crashLoop {
                        VStack(alignment: .leading, spacing: 4) {
                            Label("Claude Reach 启动异常，正在反复重试", systemImage: "exclamationmark.triangle.fill")
                                .foregroundStyle(BootstrapBrand.statusColor(.warning, scheme: scheme))
                            if let err = store.reach.lastError {
                                Text(err)
                                    .font(.caption)
                                    .monospaced()
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                            }
                            Button("前往远程控制排查") {
                                store.selectedSection = .reach
                            }
                            .buttonStyle(.link)
                            .font(.caption)
                        }
                    }
                }
            }

            Section("模块与配套") {
                LabeledContent {
                    HStack(spacing: 8) {
                        Text(preferenceStatusText)
                            .font(.callout)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                        Button("编辑") { store.selectedSection = .preferences }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .focusEffectDisabled()
                    }
                } label: {
                    Label("桌面偏好", systemImage: "slider.horizontal.3")
                }

                LabeledContent {
                    HStack(spacing: 8) {
                        Text("\(store.usage.sessions) 个会话 · \(formatTokens(store.usage.inputTokens + store.usage.outputTokens)) Token")
                            .font(.callout)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                        Button("查看") { store.selectedSection = .tools }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .focusEffectDisabled()
                    }
                } label: {
                    Label("近 \(store.usage.windowDays) 天用量", systemImage: "chart.bar.doc.horizontal")
                }

                LabeledContent {
                    if let hud = store.plugins.first(where: { $0.resource.hasPrefix("claude-hud@") }) {
                        StatusDotLabel(
                            text: "v\(hud.installedVersion) · \(localizedSyncStatus(hud.status))",
                            tone: hud.status == "in_sync" ? .positive : .warning
                        )
                    } else {
                        Text("未安装")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                } label: {
                    Label("Claude HUD", systemImage: "rectangle.bottomthird.inset.filled")
                }

                LabeledContent {
                    HStack(spacing: 8) {
                        StatusDotLabel(
                            text: store.claudeLink.installed
                                ? "v\(store.claudeLink.appVersion) · \(store.claudeLink.daemonRunning ? "运行中" : "未运行")"
                                : "未安装",
                            tone: store.claudeLink.daemonRunning ? .positive : .neutral
                        )
                        if store.claudeLink.installed {
                            Button("打开") { store.openClaudeLink() }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .focusEffectDisabled()
                        }
                    }
                } label: {
                    Label("Claude Link", systemImage: "link")
                }
            }

            if !store.runs.isEmpty {
                Section("最近配置记录") {
                    ForEach(store.runs.prefix(4)) { run in
                        HStack {
                            StatusDotLabel(
                                text: localizedRunStatus(run.status),
                                tone: run.status == "applied" ? .positive : .warning
                            )
                            Text(friendlyScopeName(run.scopes.first))
                                .font(.callout)
                                .lineLimit(1)
                            Spacer()
                            if run.appliedCount > 0 {
                                Text("更新 \(run.appliedCount) 项")
                                    .font(.caption)
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                            }
                            Text(shortTimestamp(run.createdAt))
                                .font(.caption)
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    private var probeSubtitle: String {
        if store.desktopPlan.probeStatus == "passed" {
            return "版本兼容已通过 · 独立第三方数据目录"
        }
        return "待检查兼容性 · 点击右上角刷新"
    }

    private var preferenceStatusText: String {
        if store.dirtyPreferenceCount > 0 {
            return "\(store.dirtyPreferenceCount) 项未保存"
        }
        if store.desktopPlan.pendingChangesCount > 0 {
            return "\(store.desktopPlan.pendingChangesCount) 项待应用"
        }
        return "已同步"
    }

    private var ccSwitchLabel: String {
        guard store.ccSwitch.available else { return "未安装" }
        switch store.ccSwitch.mode {
        case "proxy": return "代理模式"
        case "direct": return "直连模式"
        default: return "已连接"
        }
    }

    private var reachStateSubtitle: String {
        switch store.reach.state {
        case .crashLoop: return "启动失败，重试中"
        case .stopped: return "未启动"
        case .notInstalled: return "未部署"
        case .running: return store.reach.origin
        }
    }

    private var reachTone: SemanticTone {
        switch store.reach.state {
        case .running: return .positive
        case .crashLoop: return .warning
        case .stopped, .notInstalled: return .neutral
        }
    }
}

func formatTokens(_ count: Int) -> String {
    if count >= 1_000_000 {
        return String(format: "%.2fM", Double(count) / 1_000_000.0)
    } else if count >= 1_000 {
        return String(format: "%.1fK", Double(count) / 1_000.0)
    }
    return "\(count)"
}

func shortTimestamp(_ iso: String) -> String {
    let parts = iso.split(separator: "T")
    guard parts.count == 2 else { return iso }
    let time = parts[1].prefix(5)
    return "\(parts[0].suffix(5)) \(time)"
}

func localizedSyncStatus(_ raw: String) -> String {
    switch raw {
    case "in_sync": return "已同步"
    case "out_of_sync", "drift": return "待更新"
    case "missing": return "未安装"
    default: return raw
    }
}

func localizedRunStatus(_ raw: String) -> String {
    switch raw {
    case "applied": return "已应用"
    case "rolled_back": return "已回滚"
    case "failed": return "失败"
    default: return raw
    }
}

func friendlyScopeName(_ raw: String?) -> String {
    guard let raw, !raw.isEmpty else { return "本机配置" }
    if raw.contains(".claude/") || raw.contains("claude-code") { return "Claude Code 配置" }
    if raw.contains(".codex/") || raw.contains("codex") { return "Codex 配置" }
    if raw.contains("Claude-3p") || raw.contains("claude-desktop") { return "Claude Desktop 偏好" }
    if raw.contains(".gemini") || raw.contains("antigravity") { return "Antigravity 配置" }
    if raw.contains("claude-config-tool") { return "本机环境配置" }
    return URL(fileURLWithPath: raw).lastPathComponent
}
