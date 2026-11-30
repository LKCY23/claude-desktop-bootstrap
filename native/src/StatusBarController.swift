import AppKit
import Combine
import SwiftUI

struct StatusBarPopoverView: View {
    @ObservedObject var store: BootstrapStore
    let onOpenMain: (ConsoleSection?) -> Void
    let onQuit: () -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Header
            HStack(spacing: 10) {
                AppleIconBadge(systemImage: "terminal.fill", color: BootstrapBrand.accent(scheme), size: 30)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Claude Bootstrap")
                        .font(.headline)
                    Text("Desktop \(store.desktopPlan.desktopVersion) · 配置工具 \(store.appProfile.toolVersion)")
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    Task { await store.refreshAll() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.borderless)
                .disabled(store.isRefreshing)
                .help("刷新状态")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)

            Divider()

            // Quick status rows
            VStack(spacing: 8) {
                // Desktop row
                HStack(spacing: 10) {
                    AppleIconBadge(systemImage: "macwindow", color: BootstrapBrand.accent(scheme), size: 26)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Claude Desktop")
                            .font(.subheadline.weight(.medium))
                        HStack(spacing: 6) {
                            StatusDotLabel(
                                text: store.desktopRunning ? "运行中" : (store.desktopPlan.ready ? "就绪" : "需检查"),
                                tone: store.desktopRunning ? .positive : (store.desktopPlan.ready ? .positive : .warning)
                            )
                            if store.dirtyPreferenceCount > 0 {
                                Text("· \(store.dirtyPreferenceCount) 项草稿")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    Spacer()
                    Button(store.desktopRunning ? "切到前台" : "检查并启动") {
                        Task { await store.launchClaudeDesktop() }
                    }
                    .controlSize(.small)
                    .buttonStyle(.borderedProminent)
                    .tint(BootstrapBrand.accent(scheme))
                    .disabled(store.isMutating)
                }

                // CC Switch row
                HStack(spacing: 10) {
                    AppleIconBadge(systemImage: "arrow.triangle.branch", color: .indigo, size: 26)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("CC Switch 路由")
                            .font(.subheadline.weight(.medium))
                        HStack(spacing: 6) {
                            StatusDotLabel(
                                text: store.ccSwitch.available ? (store.ccSwitch.mode == "proxy" ? "代理模式" : (store.ccSwitch.mode == "direct" ? "直连模式" : "已发现")) : "未安装",
                                tone: store.ccSwitch.available ? .positive : .neutral
                            )
                            if let prov = store.ccSwitch.activeProviderName {
                                Text("· \(prov)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                    }
                    Spacer()
                    if store.ccSwitch.totalProxySessions > 0 {
                        Text("\(store.ccSwitch.totalProxySessions) 会话")
                            .font(.caption)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                }

                // Reach row
                HStack(spacing: 10) {
                    AppleIconBadge(
                        systemImage: "dot.radiowaves.left.and.right",
                        color: store.reach.state == .running ? .green : (store.reach.state == .crashLoop ? .orange : .gray),
                        size: 26
                    )
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Claude Reach")
                            .font(.subheadline.weight(.medium))
                        HStack(spacing: 6) {
                            StatusDotLabel(
                                text: store.reach.state.rawValue,
                                tone: store.reach.state == .running ? .positive : (store.reach.state == .crashLoop ? .warning : .neutral)
                            )
                            Text(store.reach.pairedDevices.isEmpty
                                 ? "· 未配对设备"
                                 : (store.reach.onlineDeviceCount > 0
                                     ? "· \(store.reach.onlineDeviceCount) 台在线 / \(store.reach.pairedDevices.count) 台"
                                     : "· 已配对 \(store.reach.pairedDevices.count) 台"))
                                .font(.caption)
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    if store.reach.state == .running {
                        HStack(spacing: 4) {
                            Button("手机配对") {
                                onOpenMain(.reach)
                                Task { await store.generateReachPairing() }
                            }
                            .controlSize(.small)
                            .buttonStyle(.bordered)
                            .focusEffectDisabled()
                            .disabled(store.isMutating || store.reach.browserStateDir.isEmpty)

                            Button("网页") {
                                store.openReachWebUI()
                            }
                            .controlSize(.small)
                            .buttonStyle(.bordered)
                            .focusEffectDisabled()
                        }
                    } else if store.reach.state != .notInstalled {
                        Button("启动") {
                            Task { await store.toggleReach(start: true) }
                        }
                        .controlSize(.small)
                        .buttonStyle(.bordered)
                        .disabled(store.isMutating)
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

            Divider()

            // Footer actions
            HStack {
                Button {
                    onOpenMain(nil)
                } label: {
                    Label("打开控制台", systemImage: "macwindow.badge.plus")
                        .font(.callout)
                }
                .buttonStyle(.borderless)
                .accessibilityIdentifier("popover-open-main")

                Spacer()

                Button {
                    onQuit()
                } label: {
                    Text(store.isMutating ? "等待完成…" : "退出")
                        .font(.callout)
                        .foregroundStyle(store.isMutating ? .secondary : .primary)
                }
                .buttonStyle(.borderless)
                .disabled(store.isMutating)
                .accessibilityIdentifier("popover-quit")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
        }
        .frame(width: 328)
        .fixedSize(horizontal: false, vertical: true)
    }
}

@MainActor
final class StatusBarController: NSObject {
    private let statusItem: NSStatusItem
    private let popover: NSPopover
    private let store: BootstrapStore
    private var cancellable: AnyCancellable?

    init(store: BootstrapStore, onOpenMain: @escaping (ConsoleSection?) -> Void, onQuit: @escaping () -> Void) {
        self.store = store
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        self.popover = NSPopover()
        super.init()

        popover.behavior = .transient
        popover.animates = true
        let hosting = NSHostingController(
            rootView: StatusBarPopoverView(
                store: store,
                onOpenMain: { [weak self] section in
                    self?.popover.performClose(nil)
                    onOpenMain(section)
                },
                onQuit: { [weak self] in
                    self?.popover.performClose(nil)
                    onQuit()
                }
            )
        )
        hosting.sizingOptions = [.preferredContentSize]
        popover.contentViewController = hosting

        if let button = statusItem.button {
            button.image = BootstrapMenuBarIcon.image(for: store.menuBarState)
            button.imagePosition = .imageOnly
            button.toolTip = "Claude Bootstrap"
            button.action = #selector(togglePopover(_:))
            button.target = self
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }

        cancellable = Publishers.CombineLatest3(store.$isMutating, store.$reach, store.$desktopPlan)
            .receive(on: RunLoop.main)
            .sink { [weak self] _, _, _ in
                guard let self else { return }
                self.statusItem.button?.image = BootstrapMenuBarIcon.image(for: self.store.menuBarState)
            }
    }

    @objc private func togglePopover(_ sender: Any?) {
        guard let button = statusItem.button else { return }
        if popover.isShown {
            popover.performClose(sender)
        } else {
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            if let popoverWindow = popover.contentViewController?.view.window {
                popoverWindow.makeKey()
            }
            NSApp.activate(ignoringOtherApps: true)
            Task { await store.refreshAll() }
        }
    }
}
