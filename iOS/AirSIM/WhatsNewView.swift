import SwiftUI

/// The first screen works offline, without a paired phone or any live data.
struct WhatsNewView: View {
    let version: String
    let english: Bool
    let onContinue: () -> Void
    let onDownload: () -> Void
    let onSupport: () -> Void

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var expanded: Highlight?
    @ScaledMetric(relativeTo: .headline) private var iconSide: CGFloat = 44

    var body: some View {
        GeometryReader { proxy in
            let compact = proxy.size.height < 700 || proxy.size.width < 360
            let rowSpacing = compact ? 8 : min(32, max(15, (proxy.size.height - 640) * 0.16))
            ScrollViewReader { reader in
                ScrollView {
                    VStack(spacing: 0) {
                        header(compact: compact, height: proxy.size.height)
                        VStack(spacing: rowSpacing) {
                            ForEach(Highlight.allCases) { item in
                                feature(item)
                                    .id(item)
                            }
                        }
                        .padding(.vertical, compact ? 16 : 30)
                        Spacer(minLength: 0)
                        actions
                    }
                    .frame(maxWidth: 480, minHeight: proxy.size.height)
                    .padding(.horizontal, compact ? 20 : 26)
                    .frame(maxWidth: .infinity)
                }
                .onChange(of: expanded) { selection in
                    guard let selection else { return }
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.25)) {
                        reader.scrollTo(selection)
                    }
                }
            }
        }
        .background((scheme == .dark ? Color.black : .white).ignoresSafeArea())
        .accessibilityIdentifier("onboarding.overview")
    }

    private func header(compact: Bool, height: CGFloat) -> some View {
        VStack(spacing: 0) {
            ZStack(alignment: .topTrailing) {
                AirSIMOrbit()
                    .frame(height: compact ? 108 : min(196, max(152, height * 0.23)))
                    .padding(.top, compact ? 12 : 20)
                    .padding(.bottom, compact ? 0 : 6)
                    .frame(maxWidth: .infinity)
                    .accessibilityHidden(true)
                Button(action: onContinue) {
                    Image(systemName: "xmark")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(.secondary)
                        .frame(width: 34, height: 34)
                        .background(Color.primary.opacity(0.08), in: Circle())
                        .frame(width: 44, height: 44)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(english ? "Close What’s New" : "关闭新功能介绍")
                .accessibilityIdentifier("onboarding.close")
                .padding(.top, 6)
            }
            Text(english ? "What’s New in AirSIM" : "AirSIM 新功能")
                .font(.system(compact ? .title : .largeTitle, design: .rounded, weight: .bold))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            Text(english ? "Version \(version)" : "版本 \(version)")
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(.primary.opacity(0.66))
                .padding(.top, 5)
        }
    }

    private func feature(_ item: Highlight) -> some View {
        let copy = item.content(english: english)
        let isOpen = expanded == item
        return VStack(spacing: 0) {
            Button {
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.22)) {
                    expanded = isOpen ? nil : item
                }
            } label: {
                HStack(alignment: .center, spacing: 14) {
                    Image(systemName: item.symbol)
                        .font(.system(size: min(28, iconSide * 0.52), weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: min(56, iconSide), height: min(56, iconSide))
                        .background(item.tint.gradient, in: RoundedRectangle(cornerRadius: min(16, iconSide * 0.29), style: .continuous))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(copy.title)
                            .font(.headline)
                        Text(copy.summary)
                            .font(.subheadline)
                            .foregroundStyle(.primary.opacity(0.68))
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: "chevron.right")
                        .font(.footnote.bold())
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(isOpen ? 90 : 0))
                        .accessibilityHidden(true)
                }
                .padding(.vertical, 5)
                .frame(minHeight: 52)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(isOpen ? (english ? "Expanded" : "已展开") : (english ? "Collapsed" : "已收起"))
            .accessibilityHint(english ? "Shows or hides the instructions" : "展开或收起操作说明")
            .accessibilityIdentifier("onboarding.\(item.rawValue)")
            if isOpen {
                Text(copy.detail)
                    .font(.subheadline)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
                    .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .padding(.top, 6)
                    .transition(.opacity)
                    .accessibilityIdentifier("onboarding.\(item.rawValue).detail")
            }
        }
        // Confine the fading instructions to the row's animated height.
        .clipped()
    }

    private var actions: some View {
        VStack(spacing: 6) {
            Button(action: onContinue) {
                Text(english ? "Continue" : "开始使用")
            }
            .buttonStyle(AirSIMActionButtonStyle())
            .accessibilityIdentifier("onboarding.continue")

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 16) {
                    download
                    Rectangle().fill(.secondary.opacity(0.3)).frame(width: 1, height: 15)
                    support
                }.fixedSize(horizontal: true, vertical: false)
                VStack(spacing: 0) { download; support }
            }
            .font(.subheadline.weight(.medium))
            .buttonStyle(.plain)
        }
        .padding(.bottom, 12)
    }

    private var download: some View {
        Button(action: onDownload) {
            Label(english ? "Get Android app" : "下载安卓端", systemImage: "arrow.down.circle")
                .frame(minHeight: 44).contentShape(Rectangle())
        }
        .accessibilityIdentifier("onboarding.androidDownload")
    }

    private var support: some View {
        Button(action: onSupport) {
            Label {
                Text(english ? "Support AirSIM" : "赞助 AirSIM")
            } icon: {
                Image(systemName: "heart.fill").foregroundStyle(.pink)
            }
            .frame(minHeight: 44).contentShape(Rectangle())
        }
        .accessibilityIdentifier("onboarding.sponsor")
    }
}

struct AirSIMActionButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .multilineTextAlignment(.center)
            .foregroundStyle(.white)
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, minHeight: 52)
            .background(Color(red: 0.02, green: 0.36, blue: 0.83), in: Capsule())
            .contentShape(Capsule())
            .opacity(configuration.isPressed ? 0.78 : 1)
    }
}

private enum Highlight: String, Identifiable, CaseIterable {
    case relay, checks, sms, island
    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .relay: return "qrcode.viewfinder"
        case .checks: return "waveform.path.ecg"
        case .sms: return "message.fill"
        case .island: return "platter.filled.top.iphone"
        }
    }

    var tint: Color {
        switch self {
        case .relay: return .blue
        case .checks: return .orange
        case .sms: return .green
        case .island: return .indigo
        }
    }

    func content(english: Bool) -> (title: String, summary: String, detail: String) {
        switch (self, english) {
        case (.relay, false):
            return ("扫码连接自建 Relay", "复制提示词部署，再扫码连接。",
                    "进入「设置 → 设备 → 云端 Relay」，打开「使用自建 Relay」。复制提示词，交给能操作服务器的 AI。部署后让两台手机连上同一 Wi-Fi，用 iPhone 扫码并确认同步。")
        case (.checks, false):
            return ("中继与唤醒分开自检", "分别查看安卓心跳和 iPhone 推送状态。",
                    "在「云端 Relay → 云端连接自检」选择单独检查或一起运行。两项可以使用不同的服务器，唤醒网关需与自建 Relay 的配置一致。")
        case (.sms, false):
            return ("双卡短信会话", "同一张卡的短信和回复显示在一起。",
                    "如果回信缺少 SIM 信息，且这台设备与该号码只有一条已知线路，收发记录会显示在一起。不同手机或能区分的两张卡仍各自保留会话。")
        case (.island, false):
            return ("灵动岛定时续期", "用快捷指令定时运行「开启灵动岛」。",
                    "在「快捷指令 → 自动化」中设置每天定时运行 AirSIM 的「开启灵动岛」，建议在 0、6、12、18 点各运行一次，选择「立即运行」。无需先关闭，能否显示取决于系统状态。")
        case (.relay, true):
            return ("Pair with your own Relay", "Copy the setup prompt, then scan to connect.",
                    "In Settings → Devices → Cloud Relay, turn on Use Self-Hosted Relay. Copy the prompt for an AI with access to your server. Connect both phones to the same Wi-Fi, then scan the QR code with your iPhone and confirm.")
        case (.checks, true):
            return ("Check each service", "Check the Android heartbeat and push readiness separately.",
                    "Open Cloud Relay → Cloud diagnostics to test one or both services. Relay and wake can use different hosts. The wake address must match your Relay’s configuration.")
        case (.sms, true):
            return ("One SMS conversation", "Find messages and replies together on the same device.",
                    "When a reply lacks SIM info and there’s only one known line for that number and device, it joins the existing conversation. Different devices and distinct lines stay separate.")
        case (.island, true):
            return ("Renew Dynamic Island", "Schedule the AirSIM shortcut to refresh your Live Activity.",
                    "In Shortcuts → Automation, schedule Turn On Dynamic Island, for example every six hours. There’s no need to turn it off first. Availability depends on the system.")
        }
    }
}

/// A short arrival motion connects the app's handset with a message and a wake
/// notification. The finished illustration is also the Reduce Motion version.
private struct AirSIMOrbit: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var arrived = false
    private var settled: Bool { reduceMotion || arrived }

    var body: some View {
        GeometryReader { geometry in
            let scale = min(geometry.size.width / 270, geometry.size.height / 160)
            ZStack {
                Ellipse()
                    .stroke(Color.blue.opacity(scheme == .dark ? 0.45 : 0.26), lineWidth: 1.3)
                    .frame(width: 235, height: 79)
                    .rotationEffect(.degrees(-13))
                Ellipse()
                    .stroke(Color.indigo.opacity(scheme == .dark ? 0.55 : 0.3),
                            style: StrokeStyle(lineWidth: 1.6, lineCap: .round, dash: [1, 6]))
                    .frame(width: 224, height: 82)
                    .rotationEffect(.degrees(18))
                ForEach([CGPoint(x: -104, y: -35), CGPoint(x: 83, y: 53), CGPoint(x: 59, y: -48)], id: \.x) { point in
                    Circle().fill(point.y > 0 ? Color.indigo : .blue)
                        .frame(width: point.y > 0 ? 8 : 6)
                        .offset(x: point.x, y: point.y)
                }
                satellite("message.fill", color: Color(red: 0.03, green: 0.72, blue: 0.40))
                    .rotationEffect(.degrees(-12))
                    .offset(x: settled ? -95 : -32, y: settled ? 23 : 8)
                satellite("bell.fill", color: .orange)
                    .rotationEffect(.degrees(12))
                    .offset(x: settled ? 95 : 32, y: settled ? -24 : -8)
                handset
                    .rotationEffect(.degrees(settled ? -8 : -16))
                    .scaleEffect(settled ? 1 : 0.88)
            }
            .frame(width: 270, height: 160)
            .scaleEffect(scale)
            .position(x: geometry.size.width / 2, y: geometry.size.height / 2)
        }
        .onAppear {
            guard !arrived else { return }
            withAnimation(reduceMotion ? nil : .spring(response: 0.62, dampingFraction: 0.75)) {
                arrived = true
            }
        }
    }

    private var handset: some View {
        let shape = RoundedRectangle(cornerRadius: 25, style: .continuous)
        return ZStack {
            shape.fill(LinearGradient(colors: [.white, Color(red: 0.89, green: 0.94, blue: 1)],
                                      startPoint: .topLeading, endPoint: .bottomTrailing))
            shape.strokeBorder(.white, lineWidth: 2)
            Image(systemName: "phone.fill")
                .font(.system(size: 57, weight: .medium))
                .foregroundStyle(LinearGradient(colors: [Color(red: 0.31, green: 0.72, blue: 1),
                                                         Color(red: 0, green: 0.35, blue: 0.95)],
                                                  startPoint: .top, endPoint: .bottom))
                .offset(x: 1, y: 1)
        }
        .frame(width: 94, height: 94)
        .shadow(color: .blue.opacity(0.25), radius: 16, y: 9)
        .shadow(color: .black.opacity(0.08), radius: 2, y: 2)
    }

    private func satellite(_ symbol: String, color: Color) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 20, weight: .medium))
            .foregroundStyle(.white)
            .frame(width: 42, height: 42)
            .background(color.gradient, in: Circle())
            .overlay(Circle().strokeBorder(.white.opacity(0.32), lineWidth: 1))
            .shadow(color: color.opacity(0.25), radius: 7, y: 4)
    }
}
