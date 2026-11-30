import SwiftUI

struct PreferencesView: View {
    @ObservedObject var store: BootstrapStore
    @Environment(\.colorScheme) private var scheme

    private let themeOptions: [(String, String)] = [
        ("", "跟随默认"),
        ("system", "跟随系统"),
        ("light", "浅色"),
        ("dark", "深色"),
    ]

    private let localeOptions: [(String, String)] = [
        ("", "跟随默认"),
        ("zh-CN", "简体中文"),
        ("zh-TW", "繁體中文"),
        ("en-US", "English"),
        ("ja-JP", "日本語"),
    ]

    private let homeOptions: [(String, String)] = [
        ("", "跟随默认"),
        ("standard", "标准统一界面"),
        ("off", "经典布局"),
    ]

    var body: some View {
        Form {
            if store.desktopRunning {
                Section {
                    HStack(spacing: 10) {
                        Image(systemName: "info.circle.fill")
                            .foregroundStyle(BootstrapBrand.statusColor(.warning, scheme: scheme))
                        Text("Claude Desktop 正在运行：可先保存配置声明，退出后再自动写入原生偏好。")
                            .font(.callout)
                    }
                }
            }

            Section {
                Picker("外观主题", selection: $store.preferencesDraft.userThemeMode) {
                    ForEach(themeOptions, id: \.0) { value, label in
                        Text(label).tag(value)
                    }
                }

                Picker("界面语言", selection: $store.preferencesDraft.locale) {
                    ForEach(localeOptions, id: \.0) { value, label in
                        Text(label).tag(value)
                    }
                }

                Picker("桌面首页", selection: $store.preferencesDraft.desktopHome) {
                    ForEach(homeOptions, id: \.0) { value, label in
                        Text(label).tag(value)
                    }
                }
            } header: {
                Text("外观与界面")
            } footer: {
                Text("选择「跟随默认」将保留 Claude Desktop 原生设置，不做覆盖。")
            }

            Section("功能开关") {
                Picker("Chat 标签页", selection: $store.preferencesDraft.chatTabEnabled) {
                    ForEach(TriStateBool.allCases) { opt in
                        Text(opt.label).tag(opt)
                    }
                }
                .pickerStyle(.segmented)

                Picker("Auto 模式", selection: $store.preferencesDraft.autoModeEnabled) {
                    ForEach(TriStateBool.allCases) { opt in
                        Text(opt.label).tag(opt)
                    }
                }
                .pickerStyle(.segmented)

                Picker("内置浏览器", selection: $store.preferencesDraft.builtinBrowserEnabled) {
                    ForEach(TriStateBool.allCases) { opt in
                        Text(opt.label).tag(opt)
                    }
                }
                .pickerStyle(.segmented)
            }

            Section("配置文件") {
                LabeledContent("声明文件") {
                    Text(store.appProfile.profilePath)
                        .font(.caption)
                        .monospaced()
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }

                HStack {
                    Button("还原更改") {
                        store.resetDraft()
                    }
                    .focusEffectDisabled()
                    .disabled(store.dirtyPreferenceCount == 0 || store.isMutating)

                    Spacer()

                    Button("预览并应用…") {
                        Task { await store.previewPreferences() }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(BootstrapBrand.accent(scheme))
                    .focusEffectDisabled()
                    .disabled(store.dirtyPreferenceCount == 0 || store.isMutating || !store.appProfile.ready)
                }
            }
        }
        .formStyle(.grouped)
        .sheet(isPresented: $store.showPreferencePreviewSheet) {
            PreferencePreviewSheet(store: store)
        }
    }
}

private struct PreferencePreviewSheet: View {
    @ObservedObject var store: BootstrapStore
    @State private var alsoApplyNative = true
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                AppleIconBadge(systemImage: "doc.badge.gearshape", color: BootstrapBrand.accent(scheme), size: 32)
                VStack(alignment: .leading, spacing: 2) {
                    Text("确认桌面偏好变更")
                        .font(.headline)
                    if let pid = store.pendingPreviewPlanId {
                        Text("变更计划 \(String(pid.prefix(10)))")
                            .font(.caption)
                            .monospaced()
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
            }

            Divider()

            VStack(spacing: 8) {
                ForEach(store.pendingPreviewDiffs) { item in
                    HStack {
                        Text(item.title)
                            .font(.callout.weight(.medium))
                        Spacer()
                        Text(item.before)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        Image(systemName: "arrow.right")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Text(item.after)
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(BootstrapBrand.accent(scheme))
                    }
                    .padding(.vertical, 2)
                }
            }

            Divider()

            if store.desktopRunning {
                Label("Claude Desktop 正在运行，本次仅保存配置声明，不直接覆盖运行中的文件。", systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(BootstrapBrand.statusColor(.warning, scheme: scheme))
            } else {
                Toggle("保存后立即应用到 Claude Desktop", isOn: $alsoApplyNative)
                    .font(.callout)
            }

            HStack {
                Button("取消") {
                    store.showPreferencePreviewSheet = false
                }
                .keyboardShortcut(.cancelAction)
                Spacer()
                Button(store.desktopRunning || !alsoApplyNative ? "仅保存声明" : "保存并应用") {
                    Task { await store.commitPreviewedPreferences(applyNative: alsoApplyNative) }
                }
                .buttonStyle(.borderedProminent)
                .tint(BootstrapBrand.accent(scheme))
                .disabled(store.isMutating)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 460)
    }
}
