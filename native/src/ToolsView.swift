import SwiftUI

struct ToolsView: View {
    @ObservedObject var store: BootstrapStore
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Form {
            Section {
                HStack {
                    Text("统计窗口")
                        .font(.callout)
                    Spacer()
                    Picker("窗口", selection: Binding(
                        get: { store.usage.windowDays },
                        set: { days in Task { await store.reloadUsage(days: days) } }
                    )) {
                        Text("近 7 天").tag(7)
                        Text("近 30 天").tag(30)
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(width: 180)
                }

                HStack(spacing: 16) {
                    MetricSummaryCell(
                        title: "会话 / 消息",
                        value: "\(store.usage.sessions) / \(store.usage.messages)",
                        subtitle: "已去重统计",
                        tone: .neutral
                    )
                    Divider().frame(height: 36)
                    MetricSummaryCell(
                        title: "输入 / 输出",
                        value: "\(formatTokens(store.usage.inputTokens)) / \(formatTokens(store.usage.outputTokens))",
                        subtitle: "本地实测 Token",
                        tone: .accent
                    )
                    Divider().frame(height: 36)
                    MetricSummaryCell(
                        title: "缓存读取",
                        value: formatTokens(store.usage.cacheReadTokens),
                        subtitle: store.usage.cacheCreationTokens > 0 ? "写入 \(formatTokens(store.usage.cacheCreationTokens))" : "本地缓存命中",
                        tone: .positive
                    )
                }
                .padding(.vertical, 4)

                if !store.usage.daily.isEmpty {
                    ForEach(store.usage.daily.prefix(7)) { day in
                        HStack {
                            Text(day.date)
                                .font(.callout)
                                .monospacedDigit()
                            Spacer()
                            Text("\(day.messages) 条")
                                .font(.caption)
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                                .frame(width: 66, alignment: .trailing)
                            Text("入 \(formatTokens(day.inputTokens))")
                                .font(.caption)
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                                .frame(width: 78, alignment: .trailing)
                            Text("出 \(formatTokens(day.outputTokens))")
                                .font(.caption)
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                                .frame(width: 72, alignment: .trailing)
                            Text("缓存 \(formatTokens(day.cacheReadTokens))")
                                .font(.caption)
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                                .frame(width: 88, alignment: .trailing)
                        }
                    }
                } else {
                    Text("所选时间窗口内暂无用量记录。")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("本地用量统计")
            } footer: {
                Text("仅统计本地消息的 Token 计数，不读取聊天正文，也不估算费用。")
            }

            Section("托管插件与 HUD") {
                if store.plugins.isEmpty {
                    Text("暂无托管插件。")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(store.plugins) { plugin in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(plugin.resource)
                                        .font(.callout.weight(plugin.resource.hasPrefix("claude-hud@") ? .semibold : .regular))
                                    if plugin.resource.hasPrefix("claude-hud@") {
                                        Text("HUD")
                                            .font(.caption2.weight(.semibold))
                                            .foregroundStyle(BootstrapBrand.accent(scheme))
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 1)
                                            .background(Capsule().fill(BootstrapBrand.accent(scheme).opacity(0.14)))
                                    }
                                }
                                Text(plugin.installedVersion == plugin.selectedVersion
                                     ? "v\(plugin.installedVersion)"
                                     : "已安装 v\(plugin.installedVersion) · 目标 v\(plugin.selectedVersion)")
                                    .font(.caption)
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            StatusDotLabel(
                                text: localizedSyncStatus(plugin.status),
                                tone: plugin.status == "in_sync" ? .positive : .warning
                            )
                        }
                    }
                }
            }

            Section {
                HStack(spacing: 12) {
                    AppleIconBadge(
                        systemImage: "shield.lefthalf.filled",
                        color: store.contextGuard.inSync ? .green : (store.contextGuard.conflictingEnvValue != nil ? .orange : BootstrapBrand.accent(scheme)),
                        size: 32
                    )
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 8) {
                            Text("上下文保护")
                                .font(.headline)
                            StatusPill(
                                text: store.contextGuard.inSync ? "已同步" : (store.contextGuard.isThirdParty ? "待同步" : "官方模式"),
                                tone: store.contextGuard.inSync ? .positive : (store.contextGuard.isThirdParty ? .warning : .neutral)
                            )
                        }
                        Text("\(store.contextGuard.matchedProfileLabel)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("立即同步") {
                        Task { await store.applyContextGuard() }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(BootstrapBrand.accent(scheme))
                    .controlSize(.small)
                    .focusEffectDisabled()
                    .disabled(store.isMutating || !store.contextGuard.available)

                    if !store.contextGuard.rulesFile.isEmpty {
                        Button("规则文件") {
                            store.openContextRulesFile()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .focusEffectDisabled()
                    }
                }
                .padding(.vertical, 2)

                if let conflict = store.contextGuard.conflictingEnvValue {
                    Label("检测到冲突环境变量 CLAUDE_CODE_AUTO_COMPACT_WINDOW=\(conflict)，点击「立即同步」自动清理并按模型精确限窗。", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(BootstrapBrand.statusColor(.warning, scheme: scheme))
                }

                ForEach(store.contextGuard.models.prefix(4)) { row in
                    LabeledContent(row.model) {
                        Text("窗口 \(row.autoCompactWindow / 1000)K · \(row.effectiveCompactAt / 1000)K 自动压缩")
                            .font(.caption)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                }
            } header: {
                Text("上下文保护（跟随 CC Switch）")
            } footer: {
                Text("针对第三方共享输入/输出窗口模型自动写入保守 autoCompactWindow，防止长对话爆窗；规则保存在可编辑 JSON 文件中，修改无需重编译。")
            }

            Section("配套工具") {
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

                LabeledContent {
                    HStack(spacing: 8) {
                        StatusDotLabel(
                            text: store.pdfTool.available ? "已内置（v1.0.0）" : "未就绪",
                            tone: store.pdfTool.available ? .positive : .neutral
                        )
                    }
                } label: {
                    Label("PDF 渲染支持", systemImage: "doc.richtext")
                }

                LabeledContent {
                    HStack(spacing: 8) {
                        StatusDotLabel(
                            text: store.contextGuard.pdfHookEnabled ? "已启用（自动补齐 1–10 页）" : "未启用",
                            tone: store.contextGuard.pdfHookEnabled ? .positive : .neutral
                        )
                        Button(store.contextGuard.pdfHookEnabled ? "停用" : "启用") {
                            Task { await store.togglePDFHook(enable: !store.contextGuard.pdfHookEnabled) }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .focusEffectDisabled()
                        .disabled(store.isMutating || !store.contextGuard.available)
                    }
                } label: {
                    Label("PDF Read Hook", systemImage: "doc.text.magnifyingglass")
                }
            }
        }
        .formStyle(.grouped)
    }
}
