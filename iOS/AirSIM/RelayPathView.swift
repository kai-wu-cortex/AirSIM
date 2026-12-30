import SwiftUI

/// Only the visible live page may query the already configured Relay. The preview
/// owns no clients and cannot modify the real notification preference.
struct RelayPathMonitor: View {
    @ObservedObject var controller: PrivateRelayController
    let pureLocal: Bool
    let signaling: Bool
    let busy: Bool
    let changeWake: (Bool) -> Void

    @AppStorage(AndroidAgentBindingPreference.key) private var selectedID = ""
    @AppStorage("airsim.push-relay-url") private var savedOrigin = ""
    @Environment(\.scenePhase) private var phase
    @State private var scenario = RelayPathState.Scenario.live
    @State private var probe = RelayPathState.Probe.idle
    @State private var lastCheck: Date?
    @State private var channels: RelayPathState.Channels?
    @State private var generation = 0
    @State private var lastScope: Scope?

    private struct Scope: Equatable {
        let mode: RelayPathState.Mode
        let origin: String
        let identity: String?
        let selection: String?
        let allowed: Set<String>?
    }

    private struct Refresh: Equatable {
        let scope: Scope
        let enabled: Bool
        let generation: Int
    }

    private var mode: RelayPathState.Mode {
        if pureLocal { return .local }
        if controller.isSelected {
            guard let profile = controller.profile else { return .locked }
            if profile.restoring == true { return .restoring }
            if profile.pending { return .pending }
        }
        guard signaling else { return .paused }
        return controller.isSelected ? .hosted : .standard
    }

    private var scope: Scope {
        let target = selectedID.trimmingCharacters(in: .whitespacesAndNewlines)
        let profile = controller.active
        return Scope(mode: mode, origin: profile?.origin ?? savedOrigin, identity: profile?.deviceID,
                     selection: target.isEmpty ? nil : target,
                     allowed: profile.map { Set($0.agents.filter { PairedAndroidDeviceStore.permits($0) }) })
    }

    private var wake: RelayPathState.Wake {
        guard mode == .standard || mode == .hosted else { return .paused }
        if !controller.isSelected {
            return VoIPPushController.shared.privateWakeTokens != nil ? .standard : .missingTokens
        }
        let p = controller.active
        return RelayPathState.wakeStatus(enabled: p?.wakeEnabled == true, hasGrant: p?.wake != nil,
            configured: controller.hasOfficialGateway, confirmed: controller.relayWakeConfirmed,
            renewalFailed: controller.wakeRefreshFailed,
            age: p?.wake?.refreshedAt.map { Date().timeIntervalSince($0) })
    }

    var body: some View {
        let profile = controller.active
        let target = scope
        let display = RelayPathState(mode: target.mode, probe: lastScope == target ? probe : .idle,
            inbox: controller.inboxState, wake: wake, isPrivate: controller.isSelected,
            channels: lastScope == target && phase == .active ? channels : nil)
        let request = Refresh(scope: target, enabled: phase == .active && scenario == .live && !busy && display.usable,
                              generation: generation)
        let canEnable = signaling && controller.hasOfficialGateway && profile?.wake == nil
        RelayPathPanel(live: display, updated: lastScope == target ? lastCheck : nil,
                       scenario: $scenario,
                       wakeSwitch: profile == nil ? nil : Binding(get: { controller.active?.wakeEnabled == true },
                                                                set: changeWake),
                       canEdit: !pureLocal && !busy && (profile?.wakeEnabled == true || canEnable),
                       refresh: request.enabled ? { generation &+= 1 } : nil)
            .task(id: request) {
                guard request.enabled else { return }
                await observe(request.scope)
            }
    }

    @MainActor private func observe(_ target: Scope) async {
        probe = .checking
        channels = nil
        lastScope = target
        lastCheck = nil
        while !Task.isCancelled, target == scope, !RelayEgressGate.shared.isBlocked,
              CloudSignalingPreference.isEnabled() {
            if target.mode == .hosted { controller.ensureForegroundInbox() }
            let result: RelayPathState.Probe
            var current: RelayPathState.Channels?
            do {
                let status = try await VoIPPushController.shared.fetchCloudAgentStatusForDiagnostics()
                let roster = status.agents.filter { PairedAndroidDeviceStore.permits($0.agentID) }
                let excluded = roster.isEmpty && (!status.agents.isEmpty ||
                    status.activeAgentID.map { !PairedAndroidDeviceStore.permits($0) } == true)
                let agent = RelayPathState.heartbeat(selected: target.selection, allowed: excluded ? [] : target.allowed,
                    agents: roster.map { ($0.agentID, $0.cloudOnline) }, active: status.activeAgentID,
                    online: status.cloudOnline)
                current = RelayPathState.channels(selected: target.selection, allowed: excluded ? [] : target.allowed,
                    rows: roster.map { .init(id: $0.agentID, ageMS: $0.heartbeatAgeMS, control: $0.commandConnected) })
                result = .received(agent)
            } catch CloudAgentStatusError.unavailable {
                result = .unconfigured
            } catch { result = .failed }
            guard !Task.isCancelled, target == scope, phase == .active, scenario == .live else { return }
            probe = result
            channels = current
            lastCheck = Date()
            do { try await Task.sleep(nanoseconds: target.mode == .hosted ? 15_000_000_000 : 30_000_000_000) } catch { return }
        }
    }
}

/// The same panel renders live facts and examples, with separate controls for the two modes.
struct RelayPathPanel: View {
    let live: RelayPathState
    let updated: Date?
    @Binding var scenario: RelayPathState.Scenario
    let wakeSwitch: Binding<Bool>?
    let canEdit: Bool
    let refresh: (() -> Void)?

    @State private var exampleWake = true
    @State private var detail: Node?
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private enum Node: String, Identifiable {
        case agent, relay, phone, wake
        var id: String { rawValue }
    }

    private var display: RelayPathState {
        RelayPathState.example(scenario, wakeEnabled: exampleWake) ?? live
    }
    private var preview: Bool { scenario != .live }
    private var noteColor: Color { .primary.opacity(scheme == .dark ? 0.70 : 0.66) }
    private var blue: Color { scheme == .dark ? Color(red: 0.41, green: 0.75, blue: 1) : Color(red: 0.02, green: 0.35, blue: 0.78) }
    private var orange: Color { scheme == .dark ? Color(red: 1, green: 0.68, blue: 0.33) : Color(red: 0.72, green: 0.29, blue: 0.02) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ViewThatFits(in: .horizontal) {
                HStack { heading; Spacer(minLength: 4); modeMenu; refreshButton }
                VStack(alignment: .leading, spacing: 0) {
                    heading
                    HStack { modeMenu; Spacer(); refreshButton }
                }
            }
            if preview {
                Text("仅模拟自建 Relay，不改变当前设置。")
                    .font(.footnote).foregroundStyle(noteColor)
            }
            if typeSize.isAccessibilitySize {
                ForEach([Node.agent, .relay, .phone]) { node in nodeButton(node, compact: false) }
            } else {
                HStack(alignment: .top, spacing: 0) {
                    ForEach([Node.agent, .relay, .phone]) { node in nodeButton(node, compact: true) }
                }
                .background {
                    GeometryReader { proxy in
                        let w = proxy.size.width
                        let length = max(0, w / 3 - 56)
                        connector(display.agent, length: length).position(x: w / 3, y: 26)
                        connector(display.phone, length: length).position(x: 2 * w / 3, y: 26)
                    }.accessibilityHidden(true)
                }
            }
            if !preview, display.usable, let channels = display.channels {
                TimelineView(.periodic(from: .now, by: 2)) { tick in
                    channelReadings(channels, at: tick.date)
                }
            }
            wakeRow
            Divider()
            if let detail {
                Button {
                    self.detail = nil
                } label: {
                    HStack(alignment: .firstTextBaseline) {
                        Text(description(detail)).font(.footnote).multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 6)
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }.frame(minHeight: 44).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityHint("收起说明")
            } else {
                Text(display.guidance).font(.footnote).foregroundStyle(noteColor)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("relay.path.guidance")
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.vertical, 4)
        .onChange(of: scenario) { value in
            detail = nil
            if value == .live || value == .noWake { exampleWake = true }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: display)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: detail)
    }

    @MainActor private func callMedia(_ channels: RelayPathState.Channels, at now: Date) -> RelayPathState.Media {
        let session = IPhoneCloudCallSession.shared
        guard let call = session.call else { return .idle }
        let health = session.mediaHealthSnapshot
        func recent(_ time: Date?) -> Bool {
            guard let time else { return false }
            return (0..<3).contains(now.timeIntervalSince(time))
        }
        let flow = channels.media(agentID: call.agentID, inCall: true,
                                  up: recent(health.lastUplinkAt), down: recent(health.lastDownlinkAt))
        if flow == .idle || flow == .unknown { return flow }
        switch session.audioState {
        case .failed: return .failed
        case .connecting: return .connecting
        case .degraded: return flow == .uplink || flow == .downlink ? flow : .degraded
        case .idle: return session.answered ? .preparing : .waiting
        case .connected: return flow
        }
    }

    @MainActor private func channelReadings(_ channels: RelayPathState.Channels, at now: Date) -> some View {
        let media = callMedia(channels, at: now)
        let control = channels.control.map { $0 ? "已连接" : "未连接" } ?? "未上报"
        let controlLink = channels.control.map { $0 ? RelayPathState.Link.available : .warning } ?? .unknown
        let age = channels.ageSeconds.map { "\($0) 秒前" } ?? display.agentText
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
                                                 : AnyLayout(HStackLayout(spacing: 4))
        return layout {
            reading("最近心跳", age, display.agent)
            reading("控制指令", control, controlLink)
            reading("通话媒体", media.rawValue, media.link)
        }
        .accessibilityIdentifier("relay.path.channels")
    }

    private func reading(_ label: String, _ value: String, _ state: RelayPathState.Link) -> some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(HStackLayout(spacing: 8))
                                                 : AnyLayout(VStackLayout(spacing: 3))
        return layout {
            Text(label).font(.caption2).foregroundStyle(noteColor)
            Text(value).font(.caption.weight(.medium)).monospacedDigit().foregroundStyle(tint(state))
        }
        .frame(maxWidth: .infinity, alignment: typeSize.isAccessibilitySize ? .leading : .center)
        .accessibilityElement(children: .combine)
    }

    private var heading: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(preview ? "情景预览" : "连接状态").font(.headline)
            if !preview, let updated {
                Text(updated, format: .dateTime.hour().minute().second()).font(.caption.monospacedDigit())
                    .foregroundStyle(noteColor).accessibilityLabel("最近检查 \(updated.formatted(date: .omitted, time: .standard))")
            }
        }.fixedSize(horizontal: true, vertical: false)
    }

    private var modeMenu: some View {
        Menu {
            Picker("网络情景", selection: $scenario) {
                ForEach(RelayPathState.Scenario.allCases) { example in
                    Text(example.rawValue).tag(example)
                }
            }
        } label: {
            HStack(spacing: 5) {
                Text(scenario.rawValue)
                Image(systemName: "chevron.down").font(.caption.weight(.semibold))
            }
            .font(.subheadline.weight(.medium))
            .foregroundStyle(preview ? orange : blue)
            .padding(.horizontal, 12).padding(.vertical, 7)
            .background((preview ? orange : blue).opacity(0.09), in: Capsule())
            .frame(minHeight: 44)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("网络情景，\(scenario.rawValue)").accessibilityIdentifier("relay.path.scenario")
    }

    @ViewBuilder private var refreshButton: some View {
        if preview || refresh != nil {
            Button {
                if preview { scenario = .live } else { refresh?() }
            } label: {
                Image(systemName: preview ? "xmark.circle" : "arrow.clockwise")
                    .font(.body.weight(.medium)).foregroundStyle(blue).frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }.buttonStyle(.plain)
                .disabled(!preview && live.probe == .checking)
                .accessibilityLabel(preview ? "退出预览" : "刷新连接状态")
                .accessibilityIdentifier("relay.path.refresh")
        }
    }

    private func info(_ node: Node) -> (title: String, text: String, link: RelayPathState.Link) {
        switch node {
        case .agent: return ("安卓", display.agentText, display.agent)
        case .relay: return (display.isPrivate ? "自建 Relay" : "云端 Relay", display.relayText, display.relay)
        case .phone: return ("iPhone", display.phoneText, display.phone)
        case .wake: return (display.isPrivate ? "官方唤醒 → APNs" : "系统推送 · APNs", display.wakeText, display.notification)
        }
    }

    private func description(_ node: Node) -> String {
        switch node {
        case .agent:
            if display.agent == .failed {
                return "Relay 超过 150 秒没有收到安卓心跳。请检查安卓网络。若只在熄屏后出现，请在安卓「状态 → Push / Relay」检查后台运行设置。"
            }
            return "安卓定期向 Relay 报告心跳。只检查当前设备，超过 150 秒没有新心跳就标记为超时。"
        case .relay: return "蓝线表示通话音频、指令和短信的中继路径。状态查询成功只能确认能访问 Relay，双向声音需要通话验证。"
        case .phone: return display.isPrivate
            ? "AirSIM 在前台通过自建 Relay 接收来电和短信。锁屏后是否能及时提醒，取决于下方的官方唤醒与系统通知权限。"
            : "iPhone 用已保存的配置查询云端设备。只有 Relay 验证成功才会显示已验证。"
        case .wake:
            if display.isPrivate {
                if display.wake == .unavailable { return "请检查网关配置、设备验证和通知权限。若中继已停用唤醒，请关闭后重新开启。前台收取独立运行。" }
                if display.wake == .unsupported { return "当前版本未配置官方唤醒网关。前台仍可通过自建 Relay 收取。" }
                return "开启后，自建 Relay 把唤醒请求交给官方网关，再由 Apple 推送。官方网关接收随机路由标识和加密事件，不转发通话音频。已授权不保证送达。"
            }
            return "普通 Relay 通过 Apple 推送来电和短信通知。令牌就绪只表示 iPhone 已取得推送令牌。"
        }
    }

    private func tint(_ state: RelayPathState.Link, wake: Bool = false) -> Color {
        switch state {
        case .available: return wake ? orange : blue
        case .warning: return orange
        case .failed: return scheme == .dark ? Color(red: 1, green: 0.53, blue: 0.51) : Color(red: 0.78, green: 0.12, blue: 0.15)
        case .off, .unknown, .checking: return noteColor
        }
    }

    private func symbol(_ link: RelayPathState.Link) -> String {
        switch link {
        case .available: return "checkmark.circle.fill"
        case .unknown: return "questionmark.circle"
        case .checking: return "clock"
        case .failed: return "xmark.circle.fill"
        case .warning: return "exclamationmark.circle.fill"
        case .off: return "minus.circle"
        }
    }

    private func nodeButton(_ node: Node, compact: Bool) -> some View {
        let row = info(node)
        let color = tint(row.link)
        let stack = compact ? AnyLayout(VStackLayout(spacing: 4)) : AnyLayout(HStackLayout(spacing: 10))
        return Button { detail = detail == node ? nil : node } label: {
            stack {
                glyph(node, color: color)
                    .frame(width: 52, height: 52)
                    .background(color.opacity(detail == node ? 0.16 : 0.065), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                VStack(alignment: compact ? .center : .leading, spacing: 3) {
                    Text(row.title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                    HStack(spacing: 3) {
                        Image(systemName: symbol(row.link)).imageScale(.small)
                        Text(row.text)
                    }
                    .font(.caption.weight(.medium)).foregroundStyle(color)
                }
                .multilineTextAlignment(compact ? .center : .leading)
                .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: compact ? .center : .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(row.title)，\(row.text)").accessibilityHint("查看此节点说明")
        .accessibilityIdentifier("relay.path." + node.rawValue)
    }

    @ViewBuilder private func glyph(_ node: Node, color: Color) -> some View {
        if node == .relay {
            VStack(spacing: 3) {
                ForEach(0..<2, id: \.self) { _ in
                    HStack(spacing: 3) {
                        Circle().fill(color).frame(width: 4, height: 4)
                        Capsule().fill(color.opacity(0.56)).frame(width: 14, height: 2)
                    }.frame(width: 31, height: 11)
                        .overlay(RoundedRectangle(cornerRadius: 3).stroke(color, lineWidth: 1.6))
                }
            }
        } else {
            ZStack {
                RoundedRectangle(cornerRadius: 5, style: .continuous).stroke(color, lineWidth: 1.7)
                VStack(spacing: 0) {
                    Capsule().fill(color).frame(width: node == .phone ? 8 : 2.5, height: 2.5)
                    Spacer()
                    Image(systemName: node == .agent ? "simcard" : "waveform")
                        .font(.system(size: 13, weight: .semibold)).foregroundStyle(color)
                    Spacer()
                    Capsule().fill(color.opacity(0.7)).frame(width: 8, height: 1.5)
                }.padding(.vertical, 3)
            }.frame(width: 21, height: 34)
        }
    }

    private func connector(_ link: RelayPathState.Link, length: CGFloat) -> some View {
        let color = tint(link)
        return ZStack {
            Path { path in
                path.move(to: CGPoint(x: 4, y: 8))
                path.addLine(to: CGPoint(x: length - 4, y: 8))
            }
            .stroke(color, style: StrokeStyle(lineWidth: 1.7, lineCap: .round, dash: link == .available ? [] : [3, 4]))
            HStack(spacing: 0) {
                Image(systemName: "chevron.left")
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
            }.font(.system(size: 10, weight: .bold)).foregroundStyle(color)
        }.frame(width: length, height: 16)
    }

    private var wakeRow: some View {
        let wake = info(.wake)
        let color = tint(wake.link, wake: true)
        let linkActive = wake.link == .available && display.relay == .available && display.agent == .available
        return VStack(spacing: 10) {
            if !typeSize.isAccessibilitySize {
                HStack(spacing: 8) {
                    Text("通话 · 指令 · 短信")
                        .font(.caption.weight(.medium)).foregroundStyle(display.relay == .available ? blue : noteColor)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    GeometryReader { p in
                        let w = p.size.width * 0.69
                        Path { line in
                            line.move(to: .init(x: 0, y: 0))
                            line.addQuadCurve(to: .init(x: 14, y: 12), control: .init(x: 0, y: 12))
                            line.addLine(to: .init(x: w / 2 - 13, y: 12))
                            line.move(to: .init(x: w / 2 + 13, y: 12))
                            line.addLine(to: .init(x: w - 14, y: 12))
                            line.addQuadCurve(to: .init(x: w, y: 0), control: .init(x: w, y: 12))
                        }.stroke(linkActive ? color : .secondary.opacity(0.56),
                                 style: StrokeStyle(lineWidth: 1.6, lineCap: .round, dash: linkActive ? [] : [3, 4]))
                        Image(systemName: "chevron.up")
                            .font(.system(size: 10, weight: .bold)).foregroundStyle(linkActive ? color : .secondary)
                            .position(x: w, y: 2)
                        Image(systemName: wake.link == .available ? "bell.fill" : "bell.slash")
                            .font(.caption.weight(.semibold)).foregroundStyle(color)
                            .frame(width: 26, height: 19)
                            .position(x: w / 2, y: 12)
                    }.frame(maxWidth: .infinity).frame(height: 23).accessibilityHidden(true)
                }
            }
            HStack(spacing: 8) {
                Button { detail = detail == .wake ? nil : .wake } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(preview ? "模拟唤醒 → APNs" : wake.title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                        Label(wake.text, systemImage: symbol(wake.link))
                            .labelStyle(.titleAndIcon).font(.caption.weight(.medium)).foregroundStyle(color)
                    }
                    .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
                }
                .buttonStyle(.plain).accessibilityHint("查看通知投递说明")
                .accessibilityIdentifier("relay.path.wake")
                if preview {
                    Toggle("模拟官方唤醒", isOn: $exampleWake)
                        .labelsHidden().fixedSize().tint(blue).accessibilityIdentifier("relay.path.exampleWake")
                } else if let wakeSwitch {
                    Toggle("官方唤醒", isOn: wakeSwitch)
                        .labelsHidden().fixedSize().tint(blue).disabled(!canEdit)
                        .accessibilityIdentifier("relay.private.wake")
                }
            }
        }
    }
}
