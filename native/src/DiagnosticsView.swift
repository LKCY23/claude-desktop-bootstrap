import SwiftUI

struct DiagnosticsView: View {
    @ObservedObject var store: BootstrapStore
    @State private var confirmRollbackRun: ConfigRunItem? = nil
    @State private var showPathsSheet = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Form {
            Section("环境健康检查") {
                if store.doctorChecks.isEmpty {
                    Text("尚未加载体检结果，请点击右上角刷新。")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(store.doctorChecks) { item in
                        HStack(alignment: .top, spacing: 10) {
                            StatusDotLabel(
                                text: localizedCheckStatus(item.status),
                                tone: item.status == "passed" ? .positive : (item.status == "warning" ? .warning : .danger)
                            )
                            .frame(width: 54, alignment: .leading)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(friendlyDoctorTitle(item))
                                    .font(.callout.weight(.medium))
                                if !item.reason.isEmpty {
                                    Text(item.reason)
                                        .font(.caption)
                                        .monospaced()
                                        .foregroundStyle(.secondary)
                                        .textSelection(.enabled)
                                }
                            }
                            Spacer()
                        }
                    }
                }
            }

            Section {
                if store.runs.isEmpty {
                    Text("暂无配置执行记录。")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(store.runs.prefix(10)) { run in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(friendlyScopeName(run.scopes.first))
                                        .font(.callout.weight(.medium))
                                    StatusDotLabel(
                                        text: localizedRunStatus(run.status),
                                        tone: run.status == "applied" ? .positive : .warning
                                    )
                                }
                                Text(run.appliedCount > 0
                                     ? "更新 \(run.appliedCount) 项 · \(String(run.id.prefix(10)))"
                                     : "无变更 · \(String(run.id.prefix(10)))")
                                    .font(.caption)
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(shortTimestamp(run.createdAt))
                                .font(.caption)
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                            if run.status == "applied" {
                                Button("回滚") {
                                    confirmRollbackRun = run
                                }
                                .controlSize(.small)
                                .buttonStyle(.bordered)
                                .focusEffectDisabled()
                                .disabled(store.isMutating)
                            }
                        }
                    }
                }
            } header: {
                Text("配置历史与恢复")
            } footer: {
                Text("回滚前会先进行完整性校验，确保不会误改未受管的文件。")
            }

            Section("桌面兼容性说明") {
                LabeledContent("Claude Desktop") {
                    Text(store.desktopPlan.desktopVersion)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                LabeledContent("偏好同步") {
                    StatusDotLabel(text: "已支持（不改动程序签名）", tone: .positive)
                }
                LabeledContent("旧版界面补丁") {
                    Text("已停用（仅适用于 5.x，避免影响新版稳定性）")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Section("自动探测路径") {
                LabeledContent("配置工具") {
                    Text(store.paths.claudeConfigCLI).font(.caption).monospaced().foregroundStyle(.secondary)
                }
                LabeledContent("本机绑定") {
                    Text(store.paths.machineFile).font(.caption).monospaced().foregroundStyle(.secondary)
                }
                LabeledContent("Reach 配置") {
                    Text(store.paths.reachServiceConfig).font(.caption).monospaced().foregroundStyle(.secondary)
                }
                HStack {
                    Button("自定义路径…") { showPathsSheet = true }
                        .focusEffectDisabled()
                    Spacer()
                    Button("恢复默认") {
                        Task { await store.resetPathsToDefaults() }
                    }
                    .foregroundStyle(.secondary)
                    .focusEffectDisabled()
                }
            }
        }
        .formStyle(.grouped)
        .alert("确认回滚这次配置变更？", isPresented: Binding(
            get: { confirmRollbackRun != nil },
            set: { if !$0 { confirmRollbackRun = nil } }
        )) {
            Button("取消", role: .cancel) { confirmRollbackRun = nil }
            Button("执行回滚", role: .destructive) {
                if let run = confirmRollbackRun {
                    confirmRollbackRun = nil
                    Task { await store.rollback(run: run) }
                }
            }
        } message: {
            if let run = confirmRollbackRun {
                Text("将回滚「\(friendlyScopeName(run.scopes.first))」（\(String(run.id.prefix(10)))）。执行前请确保对应应用已退出。")
            }
        }
        .sheet(isPresented: $showPathsSheet) {
            PathsOverrideSheet(store: store, isPresented: $showPathsSheet)
        }
    }

    private func localizedCheckStatus(_ status: String) -> String {
        switch status {
        case "passed": return "正常"
        case "warning": return "注意"
        case "failed", "blocked": return "异常"
        default: return status
        }
    }

    private func friendlyDoctorTitle(_ item: DoctorCheckItem) -> String {
        let base: String
        switch item.name {
        case "python_runtime": base = "Python 运行环境"
        case "machine_binding": base = "本机绑定文件"
        case "machine_profile_selection": base = "配置方案选择"
        case "configuration_directory": base = "配置数据目录"
        case "profile_file": base = "配置文件"
        case "profile_compatibility": base = "版本兼容检查"
        case "native_entry": base = "程序入口"
        case "app_preference_interface": base = "桌面偏好接口"
        default: base = item.name
        }
        if let subject = item.subject, !subject.isEmpty {
            return "\(base)（\(subject)）"
        }
        return base
    }
}

private struct PathsOverrideSheet: View {
    @ObservedObject var store: BootstrapStore
    @Binding var isPresented: Bool
    @State private var draft: BootstrapPaths

    init(store: BootstrapStore, isPresented: Binding<Bool>) {
        self.store = store
        self._isPresented = isPresented
        self._draft = State(initialValue: store.paths)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("自定义路径覆盖")
                .font(.headline)
            Text("默认自动探测本机路径；仅在非标准安装位置时才需要修改。")
                .font(.caption)
                .foregroundStyle(.secondary)

            Form {
                TextField("配置工具 CLI", text: $draft.claudeConfigCLI)
                TextField("本机绑定文件", text: $draft.machineFile)
                TextField("Claude Desktop", text: $draft.desktopApp)
                TextField("CC Switch 目录", text: $draft.ccSwitchDir)
                TextField("Reach 配置文件", text: $draft.reachServiceConfig)
            }
            .formStyle(.grouped)

            HStack {
                Button("恢复默认") {
                    draft = BootstrapPaths.discover()
                }
                Spacer()
                Button("取消") { isPresented = false }
                    .keyboardShortcut(.cancelAction)
                Button("保存") {
                    isPresented = false
                    Task { await store.updatePaths(draft) }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 540, height: 380)
    }
}
