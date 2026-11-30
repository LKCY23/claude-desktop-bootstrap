import SwiftUI

struct MainView: View {
    @ObservedObject var store: BootstrapStore
    @State private var columnVisibility: NavigationSplitViewVisibility = .all
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            List(ConsoleSection.allCases, selection: Binding<ConsoleSection?>(
                get: { store.selectedSection },
                set: { if let next = $0 { store.selectedSection = next } }
            )) { item in
                HStack(spacing: 8) {
                    Image(systemName: item.icon)
                        .frame(width: 18)
                    Text(item.title)
                    Spacer()
                    if item == .preferences && store.dirtyPreferenceCount > 0 {
                        Text("\(store.dirtyPreferenceCount)")
                            .font(.caption2.weight(.semibold))
                            .monospacedDigit()
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(BootstrapBrand.accent(scheme).opacity(0.18)))
                            .foregroundStyle(BootstrapBrand.accent(scheme))
                    } else if item == .reach && store.reach.state == .crashLoop {
                        Circle()
                            .fill(BootstrapBrand.statusColor(.warning, scheme: scheme))
                            .frame(width: 7, height: 7)
                    }
                }
                .accessibilityIdentifier("nav-\(item.rawValue)")
                .tag(item)
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 176, ideal: 196, max: 224)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(alignment: .leading, spacing: 4) {
                    Divider()
                    HStack(spacing: 6) {
                        StatusDotLabel(
                            text: store.isRefreshing ? "刷新中…" : "已就绪",
                            tone: store.isRefreshing ? .accent : .positive
                        )
                        Spacer()
                        Text("v3.0")
                            .font(.caption2)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .background(Color(nsColor: .controlBackgroundColor).opacity(0.6))
                }
            }
        } detail: {
            Group {
                switch store.selectedSection {
                case .overview:
                    OverviewView(store: store)
                case .preferences:
                    PreferencesView(store: store)
                case .reach:
                    ReachView(store: store)
                case .tools:
                    ToolsView(store: store)
                case .diagnostics:
                    DiagnosticsView(store: store)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .navigationTitle(store.selectedSection.title)
            .navigationSubtitle(store.navigationSubtitle)
            .toolbar {
                ToolbarItemGroup(placement: .primaryAction) {
                    Button {
                        Task { await store.refreshAll() }
                    } label: {
                        Label("刷新", systemImage: "arrow.clockwise")
                    }
                    .disabled(store.isRefreshing)
                    .help("刷新所有模块状态 (⌘R)")
                    .keyboardShortcut("r", modifiers: .command)

                    Button {
                        Task { await store.launchClaudeDesktop() }
                    } label: {
                        Label(store.desktopRunning ? "切到 Claude" : "启动 Claude", systemImage: "play.fill")
                    }
                    .disabled(store.isMutating)
                    .help("检查配置并启动 Claude Desktop")
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if let banner = store.banner {
                    VStack(spacing: 0) {
                        Divider()
                        HStack(spacing: 8) {
                            StatusDotLabel(text: "", tone: banner.tone)
                            Text(banner.text)
                                .font(.callout)
                                .lineLimit(2)
                            Spacer()
                            Button {
                                store.banner = nil
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.caption)
                            }
                            .buttonStyle(.borderless)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                        .background(.bar)
                    }
                }
            }
        }
        .tint(BootstrapBrand.accent(scheme))
        .frame(minWidth: 840, minHeight: 580)
    }
}
