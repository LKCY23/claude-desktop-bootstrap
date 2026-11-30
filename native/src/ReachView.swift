import AppKit
import CoreImage
import SwiftUI

enum QRCodeRenderer {
    private static let context = CIContext()

    static func image(from string: String, pixelSize: CGFloat = 320) -> NSImage? {
        guard let data = string.data(using: .utf8),
              let filter = CIFilter(name: "CIQRCodeGenerator") else {
            return nil
        }
        filter.setValue(data, forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let output = filter.outputImage else { return nil }

        let extent = output.extent.integral
        guard extent.width > 0, extent.height > 0 else { return nil }
        let scale = max(1, floor(pixelSize / max(extent.width, extent.height)))
        let scaled = output.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        guard let cgImage = context.createCGImage(scaled, from: scaled.extent) else { return nil }
        return NSImage(cgImage: cgImage, size: NSSize(width: extent.width * scale, height: extent.height * scale))
    }
}

struct ReachView: View {
    @ObservedObject var store: BootstrapStore
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Form {
            Section("独立服务状态") {
                HStack(spacing: 12) {
                    AppleIconBadge(
                        systemImage: "dot.radiowaves.left.and.right",
                        color: store.reach.state == .running ? .green : (store.reach.state == .crashLoop ? .orange : .gray),
                        size: 36
                    )
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 8) {
                            Text("Claude Reach")
                                .font(.headline)
                            StatusPill(
                                text: store.reach.state.rawValue,
                                tone: store.reach.state == .running ? .positive : (store.reach.state == .crashLoop ? .warning : .neutral)
                            )
                        }
                        Text("\(store.reach.origin)\(store.reach.pid.map { " · 进程 \($0)" } ?? "")")
                            .font(.caption)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    Spacer()

                    if store.reach.state == .running {
                        Button("手机配对") {
                            Task { await store.generateReachPairing() }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(BootstrapBrand.accent(scheme))
                        .focusEffectDisabled()
                        .disabled(store.isMutating || store.reach.browserStateDir.isEmpty)

                        Button("打开网页") { store.openReachWebUI() }
                            .buttonStyle(.bordered)
                            .focusEffectDisabled()

                        Button("停止") {
                            Task { await store.toggleReach(start: false) }
                        }
                        .focusEffectDisabled()
                        .disabled(store.isMutating)
                    } else if store.reach.state == .crashLoop {
                        Button("停止重试") {
                            Task { await store.toggleReach(start: false) }
                        }
                        .focusEffectDisabled()
                        .disabled(store.isMutating)
                        Button("重试启动") {
                            Task { await store.toggleReach(start: true) }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(BootstrapBrand.accent(scheme))
                        .focusEffectDisabled()
                        .disabled(store.isMutating)
                    } else if store.reach.state == .stopped {
                        Button("启动服务") {
                            Task { await store.toggleReach(start: true) }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(BootstrapBrand.accent(scheme))
                        .focusEffectDisabled()
                        .disabled(store.isMutating)
                    }
                }
                .padding(.vertical, 4)

                LabeledContent("远程接入") {
                    if store.reach.isPublicHTTPS {
                        StatusDotLabel(
                            text: store.reach.relayConnected ? "公网 HTTPS 中继 · 已连接（重启免重扫 · 90 天续期）" : "公网 HTTPS 中继 · 连接中",
                            tone: store.reach.relayConnected ? .positive : .warning
                        )
                    } else {
                        StatusDotLabel(text: "仅本机回环（30 分钟会话）", tone: .neutral)
                    }
                }
                LabeledContent("运行引擎") {
                    Text(store.reach.runtimeSummary)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                LabeledContent("会话模式") {
                    StatusDotLabel(
                        text: store.reach.nativeMode ? "统一本机模式（共享 ~/.claude）" : "独立隔离模式",
                        tone: store.reach.nativeMode ? .positive : .neutral
                    )
                }
                LabeledContent("后台推送") {
                    StatusDotLabel(
                        text: store.reach.pushEnabled ? "已启用（主屏幕 App 支持锁屏通知）" : "未启用",
                        tone: store.reach.pushEnabled ? .positive : .neutral
                    )
                }
                LabeledContent("当前模型") {
                    Text(store.reach.configuredModel)
                        .monospaced()
                        .foregroundStyle(.secondary)
                }
                LabeledContent("本地网关") {
                    HStack(spacing: 8) {
                        StatusDotLabel(
                            text: store.reach.gatewayReachable ? "正常" : "未连接",
                            tone: store.reach.gatewayReachable ? .positive : .neutral
                        )
                        if store.reach.state == .running && store.reach.cliSessionCount > 0 {
                            Text("· \(store.reach.cliSessionCount) 个活跃会话")
                                .font(.caption)
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                LabeledContent("部署版本") {
                    Text(store.reach.releaseName)
                        .monospaced()
                        .foregroundStyle(.secondary)
                }
                if let err = store.reach.lastError, store.reach.state != .running {
                    LabeledContent("最近错误") {
                        Text(err)
                            .font(.caption)
                            .monospaced()
                            .foregroundStyle(BootstrapBrand.statusColor(.warning, scheme: scheme))
                            .textSelection(.enabled)
                    }
                }
            }

            Section {
                if store.reach.pairedDevices.isEmpty {
                    HStack(spacing: 10) {
                        AppleIconBadge(systemImage: "iphone.slash", color: .gray, size: 28)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("暂无已配对设备")
                                .font(.callout.weight(.medium))
                            Text(store.reach.state == .running
                                 ? "点击上方「手机配对」，使用手机扫码即可自动登录并建立加密会话。"
                                 : "启动 Reach 服务后可生成一次性二维码配对设备。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                    .padding(.vertical, 2)
                } else {
                    ForEach(store.reach.pairedDevices) { device in
                        HStack(spacing: 12) {
                            AppleIconBadge(
                                systemImage: device.symbolName,
                                color: device.online ? .green : .gray,
                                size: 30
                            )
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 8) {
                                    Text(device.deviceLabel)
                                        .font(.callout.weight(.medium))
                                    StatusPill(
                                        text: device.online ? "在线" : "离线",
                                        tone: device.online ? .positive : .neutral
                                    )
                                }
                                Text(Self.deviceMetadataLine(device))
                                    .font(.caption)
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("断开") {
                                Task { await store.revokeReachDevice(device) }
                            }
                            .controlSize(.small)
                            .buttonStyle(.bordered)
                            .focusEffectDisabled()
                            .disabled(store.isMutating)
                        }
                        .padding(.vertical, 2)
                    }
                }
            } header: {
                HStack {
                    if store.reach.pairedDevices.isEmpty {
                        Text("已配对设备")
                    } else {
                        Text("已配对设备（\(store.reach.pairedDevices.count) 台）")
                            .monospacedDigit()
                    }
                    Spacer()
                    if store.reach.pairedDevices.count > 1 {
                        Button("断开全部") {
                            Task { await store.revokeAllReachDevices() }
                        }
                        .buttonStyle(.link)
                        .font(.caption)
                        .disabled(store.isMutating)
                    }
                }
            } footer: {
                Text("支持随时单独断开任意设备；断开后对应设备的活跃连接和登录凭证立即失效。")
            }

            Section {
                if store.reach.sessions.isEmpty {
                    Text("暂无近期会话记录。")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(store.reach.sessions) { row in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(row.title)
                                        .font(.callout.weight(.medium))
                                    if let prov = row.attributedProvider {
                                        Text(prov)
                                            .font(.caption2.weight(.medium))
                                            .foregroundStyle(BootstrapBrand.accent(scheme))
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 1)
                                            .background(Capsule().fill(BootstrapBrand.accent(scheme).opacity(0.12)))
                                    }
                                }
                                Text(String(row.id.prefix(12)))
                                    .font(.caption2)
                                    .monospaced()
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            VStack(alignment: .trailing, spacing: 2) {
                                Text(row.status)
                                    .font(.caption)
                                    .monospacedDigit()
                                Text(row.updatedAt)
                                    .font(.caption2)
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            } header: {
                Text("近期会话与路由归属")
            } footer: {
                Text("退出 Claude Bootstrap 不会停止 Reach 服务；归属信息仅来自只读代理日志，不读取任何密钥。")
            }
        }
        .formStyle(.grouped)
        .sheet(isPresented: Binding(
            get: { store.activePairingTicket != nil },
            set: { if !$0 { store.clearPairingTicket() } }
        )) {
            if let ticket = store.activePairingTicket {
                ReachPairingSheet(ticket: ticket, store: store)
            }
        }
    }

    private static let shortDateFormatter: DateFormatter = {
        let fmt = DateFormatter()
        fmt.dateFormat = "MM-dd HH:mm"
        return fmt
    }()

    private static let expireDateFormatter: DateFormatter = {
        let fmt = DateFormatter()
        fmt.dateFormat = "MM-dd"
        return fmt
    }()

    private static func relativeActivity(_ date: Date) -> String {
        let delta = max(0, Int(Date().timeIntervalSince(date)))
        if delta < 60 { return "刚刚" }
        if delta < 3600 { return "\(delta / 60) 分钟前" }
        if delta < 86400 { return "\(delta / 3600) 小时前" }
        return shortDateFormatter.string(from: date)
    }

    private static func deviceMetadataLine(_ device: ReachPairedDevice) -> String {
        let paired = shortDateFormatter.string(from: device.pairedAt)
        let active = relativeActivity(device.lastActiveAt)
        let expires = expireDateFormatter.string(from: device.expiresAt)
        return "配对于 \(paired) · 最近活跃 \(active) · 有效期至 \(expires)"
    }
}

struct ReachPairingSheet: View {
    let ticket: ReachPairingTicket
    @ObservedObject var store: BootstrapStore
    @State private var revealCode = false
    @State private var copiedField: String? = nil
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let remaining = max(0, Int(ticket.expiresAt.timeIntervalSince(context.date)))
            let expired = remaining == 0 && !store.pairingSucceeded
            let qrImage = QRCodeRenderer.image(from: ticket.pairingURL)

            VStack(alignment: .leading, spacing: 16) {
                // Header
                HStack(spacing: 12) {
                    AppleIconBadge(
                        systemImage: store.pairingSucceeded ? "checkmark.circle.fill" : "qrcode",
                        color: store.pairingSucceeded ? .green : BootstrapBrand.accent(scheme),
                        size: 34
                    )
                    VStack(alignment: .leading, spacing: 2) {
                        Text(store.pairingSucceeded ? "设备配对成功" : "手机与浏览器配对")
                            .font(.headline)
                        Text(store.pairingSucceeded
                             ? "\(store.pairedDeviceName ?? "手机设备") 已连接并建立加密会话"
                             : (expired ? "当前配对码已过期，请重新生成" : "手机扫码自动登录 · 等待设备接入中…"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    StatusPill(
                        text: store.pairingSucceeded ? "已配对" : (expired ? "已过期" : ticket.scopeBadgeText),
                        tone: store.pairingSucceeded ? .positive : (expired ? .warning : (ticket.isPublicHTTPS ? .positive : .neutral))
                    )
                }

                Divider()

                if store.pairingSucceeded {
                    VStack(spacing: 12) {
                        Image(systemName: "checkmark.seal.fill")
                            .font(.system(size: 44))
                            .foregroundStyle(BootstrapBrand.statusColor(.positive, scheme: scheme))
                        Text("\(store.pairedDeviceName ?? "手机设备") 已成功配对")
                            .font(.title3.weight(.semibold))
                        Text(ticket.isPublicHTTPS
                             ? "会话已持久化保存（重启免重扫，活跃自动续期 90 天）。在手机 Safari 点「分享 → 添加到主屏幕」即可获得带 3P 图标的全屏应用体验。"
                             : "会话已建立（当前为本机回环，有效期 30 分钟）。")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: 380)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 28)

                    Divider()

                    HStack {
                        Button("继续配对另一台") {
                            Task { await store.generateReachPairing() }
                        }
                        .focusEffectDisabled()
                        Spacer()
                        Button("完成") {
                            store.clearPairingTicket()
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(BootstrapBrand.accent(scheme))
                        .focusEffectDisabled()
                        .keyboardShortcut(.defaultAction)
                    }
                } else {
                // 2-Column Native Body: Left QR + Right Manual Copy
                HStack(alignment: .top, spacing: 20) {
                    // Left QR column
                    VStack(spacing: 10) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(Color.white)
                                .frame(width: 168, height: 168)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .strokeBorder(Color.black.opacity(0.08), lineWidth: 0.75)
                                )

                            if let qrImage {
                                Image(nsImage: qrImage)
                                    .interpolation(.none)
                                    .resizable()
                                    .scaledToFit()
                                    .frame(width: 144, height: 144)
                                    .opacity(expired ? 0.14 : 1.0)
                                    .blur(radius: expired ? 1.5 : 0)
                            }

                            if expired {
                                VStack(spacing: 8) {
                                    Text("配对码已过期")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(BootstrapBrand.statusColor(.warning, scheme: .light))
                                    Button("重新生成") {
                                        Task { await store.generateReachPairing() }
                                    }
                                    .controlSize(.small)
                                    .buttonStyle(.borderedProminent)
                                    .tint(BootstrapBrand.accent(.light))
                                    .focusEffectDisabled()
                                }
                            }
                        }

                        HStack(spacing: 6) {
                            Text("有效期")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text(formatCountdown(remaining))
                                .font(.caption.weight(.semibold))
                                .monospacedDigit()
                                .foregroundStyle(remaining < 60 && !expired ? BootstrapBrand.statusColor(.warning, scheme: scheme) : .primary)
                            if !expired {
                                Button("换新码") {
                                    Task { await store.generateReachPairing() }
                                }
                                .controlSize(.mini)
                                .buttonStyle(.bordered)
                                .focusEffectDisabled()
                                .disabled(store.isMutating)
                            }
                        }

                        Text("iPhone 扫码即自动登录")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(width: 168)
                    }

                    // Right manual copy column
                    VStack(alignment: .leading, spacing: 14) {
                        VStack(alignment: .leading, spacing: 5) {
                            Text("访问地址")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.secondary)
                            HStack(spacing: 8) {
                                Text(ticket.origin)
                                    .font(.callout)
                                    .monospaced()
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                    .textSelection(.enabled)
                                Spacer()
                                Button(copiedField == "url" ? "已复制" : "复制") {
                                    store.copyToPasteboard(ticket.origin)
                                    flashCopied("url")
                                }
                                .controlSize(.small)
                                .buttonStyle(.bordered)
                                .focusEffectDisabled()
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.05)))
                        }

                        VStack(alignment: .leading, spacing: 5) {
                            HStack {
                                Text("一次性配对码")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(.secondary)
                                Spacer()
                                if !expired {
                                    Text("默认掩码")
                                        .font(.caption2)
                                        .foregroundStyle(.tertiary)
                                }
                            }
                            HStack(spacing: 6) {
                                Text(expired ? "已失效，请重新生成" : (revealCode ? ticket.code : String(repeating: "•", count: 20)))
                                    .font(.callout)
                                    .monospaced()
                                    .foregroundStyle(expired ? .secondary : .primary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                    .textSelection(.enabled)
                                Spacer()
                                if !expired {
                                    Button(revealCode ? "隐藏" : "显示") {
                                        revealCode.toggle()
                                    }
                                    .controlSize(.small)
                                    .buttonStyle(.bordered)
                                    .focusEffectDisabled()

                                    Button(copiedField == "code" ? "已复制" : "复制") {
                                        store.copyToPasteboard(ticket.code)
                                        flashCopied("code")
                                    }
                                    .controlSize(.small)
                                    .buttonStyle(.bordered)
                                    .focusEffectDisabled()
                                }
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.05)))
                            .opacity(expired ? 0.65 : 1.0)
                        }

                        VStack(alignment: .leading, spacing: 4) {
                            Text("• 配对码通过浏览器本地段（#）传递，不经服务端日志")
                            Text("• 登录后点 Safari「分享 → 添加到主屏幕」即可全屏使用")
                        }
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                Divider()

                // Native Footer
                HStack(spacing: 12) {
                    Button("关闭") {
                        store.clearPairingTicket()
                    }
                    .keyboardShortcut(.cancelAction)
                    .focusEffectDisabled()

                    if !expired {
                        Button("在本机打开") {
                            store.openReachWebUI()
                        }
                        .buttonStyle(.borderless)
                        .foregroundStyle(.secondary)
                        .focusEffectDisabled()
                    }

                    Spacer()

                    if expired {
                        Button("重新生成配对码") {
                            Task { await store.generateReachPairing() }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(BootstrapBrand.accent(scheme))
                        .focusEffectDisabled()
                        .disabled(store.isMutating)
                    } else {
                        Button(copiedField == "bundle" ? "已复制地址与配对码" : "复制地址与配对码") {
                            store.copyPairingBundle()
                            flashCopied("bundle")
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(BootstrapBrand.accent(scheme))
                        .focusEffectDisabled()
                    }
                }
                }
            }
            .padding(20)
            .frame(width: 532)
        }
    }

    private func formatCountdown(_ seconds: Int) -> String {
        String(format: "%02d:%02d", seconds / 60, seconds % 60)
    }

    private func flashCopied(_ key: String) {
        copiedField = key
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
            if copiedField == key {
                copiedField = nil
            }
        }
    }
}
