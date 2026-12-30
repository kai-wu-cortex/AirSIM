import SwiftUI
import WidgetKit
import AppIntents

/// Shared with the host solely so tests render the exact extension views.
struct AirSIMDeviceWidgetView: View {
    let snapshot: AirSIMWidgetSnapshot
    let date: Date
    let family: WidgetFamily
    @Environment(\.widgetRenderingMode) private var renderingMode
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.colorScheme) private var colorScheme
    @ScaledMetric(relativeTo: .caption) private var historyRowHeight: CGFloat = 26
    @ScaledMetric(relativeTo: .caption) private var historyHeaderHeight: CGFloat = 18
    private var device: AirSIMWidgetSnapshot.Device? { snapshot.devices.first }
    private var accent: Color { colorScheme == .dark ? Color(red: 0.42, green: 0.70, blue: 1) : Color(red: 0, green: 0.32, blue: 0.78) }
    private var secondaryText: Color { colorScheme == .dark ? Color(red: 0.67, green: 0.71, blue: 0.78) : Color(red: 0.35, green: 0.40, blue: 0.47) }
    private var primaryText: Color { colorScheme == .dark ? Color(red: 0.95, green: 0.96, blue: 0.98) : Color(red: 0.06, green: 0.11, blue: 0.20) }
    private var accessory: Bool { [.accessoryInline, .accessoryCircular, .accessoryRectangular].contains(family) }

    var body: some View {
        content
            .buttonStyle(.plain)
            .foregroundStyle(primaryText)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .widgetURL(AirSIMWidgetDestination.status.url(agentID: device?.id))
            .privacySensitive()
    }

    @ViewBuilder private var content: some View {
        if accessory { lockScreen }
        else if let device {
            if textSize.isAccessibilitySize { accessible(device) } else {
            switch family {
            case .systemSmall: small(device)
            case .systemMedium: medium(device)
            case .systemExtraLarge: extraLarge
            default: large(device)
            }
            }
        } else {
            VStack(alignment: .leading, spacing: 10) {
                brand(size: 36)
                Text("连接你的安卓手机").font(.headline)
                Text("打开 AirSIM 完成配对").font(.caption).foregroundStyle(secondaryText)
                if family != .systemSmall {
                    Link(destination: AirSIMWidgetDestination.status.url()) {
                        Label("打开 AirSIM", systemImage: "arrow.up.forward")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(accent)
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .contentShape(Rectangle())
                    }.widgetAccentable()
                }
            }
        }
    }

    @ViewBuilder private func accessible(_ d: AirSIMWidgetSnapshot.Device) -> some View {
        if family == .systemSmall {
            VStack(alignment: .leading, spacing: 2) {
                if snapshot.controls != nil { switchControls(vertical: true, compact: true) }
                else { Text(d.name).font(.caption2.bold()).lineLimit(1) }
                Text(d.status(at: date)).font(.caption2).lineLimit(1).minimumScaleFactor(0.6)
                simSignals(d)
                if snapshot.controls == nil, let observed = d.observedAt {
                    Text(observed, style: .time).font(.caption2).foregroundStyle(secondaryText)
                        .accessibilityLabel("最近更新时间 \(observed.formatted(date: .abbreviated, time: .shortened))")
                }
            }
        } else if family == .systemMedium {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) { accessibleIdentity(d); simSignals(d) }
                    .frame(maxWidth: .infinity, alignment: .leading)
                if snapshot.controls != nil { switchControls(vertical: true, compact: true).frame(maxWidth: .infinity) }
                else { VStack(spacing: 8) {
                    action("通话", symbol: nil, to: .recents, agent: d.id)
                    action("短信", symbol: nil, to: .messages, agent: d.id)
                }.frame(maxWidth: .infinity) }
            }
        } else if family == .systemExtraLarge {
            HStack(alignment: .top, spacing: 24) {
                ForEach(Array(snapshot.devices.prefix(2))) { item in
                    accessibleDetails(item).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        } else { accessibleDetails(d) }
    }
    private func accessibleIdentity(_ d: AirSIMWidgetSnapshot.Device, showTimestamp: Bool = true) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(d.name).font(.caption2.bold()).lineLimit(1)
            Text(d.status(at: date)).font(.caption2).foregroundStyle(secondaryText).lineLimit(1).minimumScaleFactor(0.6)
            if showTimestamp, let observed = d.observedAt {
                Text(observed, style: .time).font(.caption2).foregroundStyle(secondaryText)
            }
        }
    }
    private func accessibleDetails(_ d: AirSIMWidgetSnapshot.Device) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            accessibleIdentity(d, showTimestamp: snapshot.controls == nil)
            if let controls = snapshot.controls,
               family != .systemExtraLarge || d.id == controls.currentAgentID {
                switchControls(vertical: false, compact: true)
            }
            simSignals(d)
            Divider()
            recentDetails(d)
            Spacer(minLength: 0)
        }
    }

    @ViewBuilder private func simSignals(_ d: AirSIMWidgetSnapshot.Device) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            if let signals = d.simSignals, !signals.isEmpty {
                SIMSignalStrip(signals: signals, date: date, available: d.recentlyReachable, retainsLastKnown: true)
                    .foregroundStyle(accent)
            }
            if !(d.simSignals ?? []).contains(where: { $0.phoneNumber?.isEmpty == false }),
               let number = d.phoneNumber, !number.isEmpty {
                Text(number).font(.caption2.monospacedDigit()).lineLimit(1)
                    .minimumScaleFactor(0.7).privacySensitive()
            }
        }
    }

    private func small(_ d: AirSIMWidgetSnapshot.Device) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            if snapshot.controls != nil {
                switchControls(vertical: true)
                Text(d.status(at: date)).font(.caption).lineLimit(1)
                simSignals(d)
                HStack { battery(d, compact: true); Spacer(minLength: 2); updated(d).font(.caption2).lineLimit(1) }
            } else {
            HStack { brand(size: 34); Spacer(); battery(d, compact: true) }
            Spacer(minLength: 2)
            Text(d.name).font(.headline).lineLimit(1)
            Label(d.transport.isEmpty ? "连接待确认" : d.transport, systemImage: transportSymbol(d))
                .font(.caption).foregroundStyle(secondaryText).lineLimit(1)
            Text(d.status(at: date)).font(.caption).lineLimit(1)
            simSignals(d)
            if !textSize.isAccessibilitySize { Divider() }
            updated(d).font(.caption2)
            }
        }
    }

    private func medium(_ d: AirSIMWidgetSnapshot.Device) -> some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 7) {
                if snapshot.controls != nil {
                    switchControls(vertical: true)
                    HStack(spacing: 5) {
                        Text(d.status(at: date)).font(.caption2).foregroundStyle(secondaryText).lineLimit(1)
                        Spacer(minLength: 0)
                        battery(d, compact: true).fixedSize()
                    }
                } else {
                HStack(spacing: 9) {
                    if !textSize.isAccessibilitySize { brand(size: 38) }
                    Text(d.name).font(.headline).lineLimit(1)
                }
                status(d)
                HStack { battery(d, compact: true); Spacer(minLength: 2); updated(d).font(.caption2).lineLimit(1) }
                }
                simSignals(d)
            }.frame(maxWidth: .infinity, alignment: .leading)
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                let call = snapshot.latestCall(for: d.id)
                recentSummary("最近通话", symbol: "phone.fill", text: call?.maskedNumber,
                              timestamp: call?.date, to: .recents, agent: d.id, count: d.unseenMissedCalls ?? 0)
                Divider()
                let message = snapshot.latestMessage(for: d.id)
                recentSummary("最近短信", symbol: "message.fill", text: message?.displayText,
                              timestamp: message?.date, to: .messages, agent: d.id, count: d.unreadMessages ?? 0)
            }.frame(maxWidth: .infinity)
        }
    }

    private func recentSummary(_ title: String, symbol: String, text: String?, timestamp: Date?,
                               to destination: AirSIMWidgetDestination, agent: String, count: Int = 0) -> some View {
        Link(destination: destination.url(agentID: agent)) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    Label(title, systemImage: symbol).font(.caption.weight(.semibold))
                        .foregroundStyle(accent).lineLimit(1)
                    Spacer(minLength: 0)
                    attentionBadge(count, missed: destination == .recents)
                }
                Text(text ?? "暂无记录").font(.caption2).foregroundStyle(primaryText).lineLimit(1)
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .accessibilityLabel("\(title)，\(count) 条\(destination == .recents ? "未查看的未接来电" : "未读短信")，\(text ?? "暂无记录")\(timestamp.map { "，" + $0.formatted(date: .abbreviated, time: .shortened) } ?? "")，打开记录")
    }

    private func large(_ d: AirSIMWidgetSnapshot.Device) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                if !textSize.isAccessibilitySize { brand(size: 36) }
                VStack(alignment: .leading, spacing: 2) {
                    Text("设备状态").font(.caption2).foregroundStyle(secondaryText)
                    Text(d.name).font(.headline).lineLimit(1)
                    status(d)
                }
            }
            Divider()
            if snapshot.controls != nil { switchControls(vertical: false) }
            HStack { battery(d); Spacer(); updated(d).font(.caption2) }
            simSignals(d)
            Divider()
            recentDetails(d)
            Spacer(minLength: 0)
        }
    }

    private func recentDetails(_ d: AirSIMWidgetSnapshot.Device) -> some View {
        GeometryReader { geometry in
            // Accommodate smaller widget sizes and accessibility text without clipping.
            let capacity = max(1, min(AirSIMWidgetSnapshot.recentRecordLimit,
                Int(max(0, geometry.size.height - historyHeaderHeight - 5 + 3) / (historyRowHeight + 3))))
            let calls = Array(snapshot.recentCalls(for: d.id).prefix(capacity))
            let messages = Array(snapshot.recentMessages(for: d.id).prefix(capacity))
            HStack(alignment: .top, spacing: 12) {
                recordDetail("最近通话", symbol: "phone.fill", to: .recents, agent: d.id, count: d.unseenMissedCalls ?? 0) {
                    if calls.isEmpty {
                        Text("暂无通话记录").font(.caption).foregroundStyle(secondaryText)
                    } else {
                        VStack(alignment: .leading, spacing: 3) {
                            ForEach(calls) { call in
                                historyRecord(text: call.maskedNumber, date: call.date,
                                    detail: call.missed ? "未接" : call.incoming ? "呼入" : "呼出",
                                    attention: call.unseen == true, missed: call.missed)
                            }
                        }
                    }
                }
                Divider()
                recordDetail("最近短信", symbol: "message.fill", to: .messages, agent: d.id, count: d.unreadMessages ?? 0) {
                    if messages.isEmpty {
                        Text("暂无短信记录").font(.caption).foregroundStyle(secondaryText)
                    } else {
                        VStack(alignment: .leading, spacing: 3) {
                            // Snapshot-local indices avoid exporting legacy IDs containing SMS bodies.
                            ForEach(Array(messages.enumerated()), id: \.offset) { _, message in
                                historyRecord(text: message.displayText, date: message.date,
                                    detail: message.incoming ? "收到" : "发出",
                                    attention: message.unread == true, missed: false)
                            }
                        }
                    }
                }
            }
        }
    }

    private func historyRecord(text: String, date: Date, detail: String,
                               attention: Bool, missed: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 3) {
                if attention { Circle().fill(missed ? Color.red : accent).frame(width: 5, height: 5) }
                Text(text).font(.caption.weight(attention ? .semibold : .regular))
                    .foregroundStyle(missed ? Color.red : primaryText).lineLimit(1)
            }
            Text("\(detail) · \(date.formatted(.dateTime.month().day().hour().minute()))")
                .font(.caption2).foregroundStyle(secondaryText).lineLimit(1).minimumScaleFactor(0.85)
        }
        .frame(maxWidth: .infinity, minHeight: historyRowHeight, maxHeight: historyRowHeight, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(text)，\(detail)，\(date.formatted(date: .abbreviated, time: .shortened))\(attention ? (missed ? "，未查看" : "，未读") : "")")
    }

    private func recordDetail<Content: View>(_ title: String, symbol: String,
                                             to destination: AirSIMWidgetDestination, agent: String, count: Int,
                                             @ViewBuilder content: () -> Content) -> some View {
        Link(destination: destination.url(agentID: agent)) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .top, spacing: 3) {
                    Label(title, systemImage: symbol)
                        .font(.caption.weight(.semibold)).foregroundStyle(accent).lineLimit(1)
                    Spacer(minLength: 0)
                    attentionBadge(count, missed: destination == .recents)
                }
                content()
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .topLeading)
            .contentShape(Rectangle())
        }
        .accessibilityElement(children: .combine)
        .accessibilityHint("打开\(title)记录")
    }

    private func recordDate(_ value: Date) -> some View {
        Text(value.formatted(.dateTime.month().day().hour().minute()))
            .font(.caption2).foregroundStyle(secondaryText).lineLimit(2)
    }

    @ViewBuilder private func attentionBadge(_ count: Int, missed: Bool) -> some View {
        if let text = AirSIMWidgetSnapshot.badgeText(count) {
            Text(text).font(.system(size: 11, weight: .semibold, design: .rounded))
                .foregroundStyle(.white).padding(.horizontal, 4)
                .frame(minWidth: 18, minHeight: 18)
                .background(Color.red, in: Capsule()).fixedSize()
                .accessibilityLabel("\(count) 条\(missed ? "未查看的未接来电" : "未读短信")")
        }
    }

    private var extraLarge: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 20) {
                ForEach(Array(snapshot.devices.prefix(2).enumerated()), id: \.element.id) { index, d in
                    if index > 0 { Divider() }
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 10) {
                            brand(size: 42)
                            VStack(alignment: .leading, spacing: 5) {
                                Text(d.name).font(.headline).lineLimit(1)
                                status(d)
                            }
                        }
                        HStack { battery(d); Spacer(); updated(d).font(.caption2) }
                        simSignals(d)
                        actions(d, compact: true)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
                if snapshot.devices.count == 1 { Spacer(minLength: 0) }
            }
            Divider()
            if snapshot.controls != nil { switchControls(vertical: false) }
            recentHeader
            HStack(alignment: .top, spacing: 20) {
                ForEach(Array(snapshot.devices.prefix(2).enumerated()), id: \.element.id) { index, d in
                    if index > 0 { Divider() }
                    history(agent: d.id, limit: snapshot.controls != nil || textSize.isAccessibilitySize ? 1 : 2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            Spacer(minLength: 0)
        }
    }

    @ViewBuilder private func switchControls(vertical: Bool, compact: Bool = false) -> some View {
        if let controls = snapshot.controls {
            let layout = vertical ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
                                  : AnyLayout(HStackLayout(alignment: .center, spacing: 12))
            layout {
                switchControl(action: "device", title: "设备",
                    value: snapshot.devices.first(where: { $0.id == controls.currentAgentID })?.name ?? "未选择",
                    expected: controls.currentAgentID, target: controls.nextAgentID ?? "",
                    hint: controls.nextAgentName.map { "切换到 \($0)" } ?? "仅有一台配对设备",
                    disabled: controls.blockedByCall || controls.nextAgentID == nil, compact: compact)
                switchControl(action: "mode", title: "模式", value: controls.modeTitle,
                    expected: controls.modeSelectionID ?? "", target: controls.nextMode,
                    hint: "切换为 \(controls.nextModeTitle)", disabled: controls.blockedByCall, compact: compact)
            }
        }
    }

    @ViewBuilder private func switchControl(action: String, title: String, value: String,
                                            expected: String, target: String, hint: String,
                                            disabled: Bool, compact: Bool) -> some View {
        if #available(iOS 17.0, *) {
            Button(intent: AirSIMWidgetSwitchIntent(action: action, expected: expected, target: target)) {
                controlLabel(title: title, value: value, compact: compact)
            }
            .disabled(disabled).opacity(disabled ? 0.55 : 1)
            .accessibilityLabel("\(title)：\(value)")
            .accessibilityHint(snapshot.controls?.blockedByCall == true ? "通话中不能切换" : hint + "，后台执行")
        } else {
            controlLabel(title: title, value: value, compact: compact)
                .opacity(0.55)
                .accessibilityLabel("\(title)：\(value)，后台切换需要 iOS 17 或更新版本")
        }
    }

    private func controlLabel(title: String, value: String, compact: Bool) -> some View {
        HStack(spacing: 4) {
            if compact {
                Text(title).font(.caption2.bold()).lineLimit(1).minimumScaleFactor(0.6)
            } else {
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.caption2).foregroundStyle(secondaryText)
                    Text(value).font(.caption.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.7)
                }
            }
            Spacer(minLength: 0)
            Image(systemName: "arrow.triangle.2.circlepath").font(.caption2)
        }
        .foregroundStyle(accent)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .contentShape(Rectangle())
    }

    @ViewBuilder private var lockScreen: some View {
        switch family {
        case .accessoryInline:
            Label(device.map { "\($0.name) · \($0.status(at: date))" } ?? "AirSIM · 打开 App 配对", systemImage: "phone.fill")
        case .accessoryCircular:
            VStack(spacing: 2) {
                Image(systemName: "phone.fill").font(.title3)
                Text(device?.name ?? "AirSIM").font(.caption2.bold()).lineLimit(1)
                Text(device.map { $0.isFresh(at: date) ? "最近更新" : "待刷新" } ?? "待配对").font(.caption2).lineLimit(1)
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        default:
            HStack(spacing: 8) {
                Image(systemName: "phone.fill").font(.title2)
                VStack(alignment: .leading, spacing: 3) {
                    Text(device?.name ?? "AirSIM").font(.headline).lineLimit(1)
                    if let d = device { updated(d).font(.caption); Text(d.status(at: date)).font(.caption) }
                    else { Text("打开 App 配对").font(.caption) }
                }
            }.frame(maxHeight: .infinity)
        }
    }

    private func brand(size: CGFloat) -> some View {
        Image(systemName: "phone.fill")
            .font(.system(size: size * 0.55, weight: .semibold))
            .foregroundStyle(LinearGradient(colors: [Color.cyan, Color.blue], startPoint: .topLeading, endPoint: .bottomTrailing))
            .frame(width: size, height: size)
            // Inherit WidgetKit's corner geometry rather than assuming a
            // radius that only fits one Home Screen size or display.
            .background(Color(uiColor: .systemBackground), in: ContainerRelativeShape())
            .overlay(ContainerRelativeShape().stroke(Color.primary.opacity(0.05), lineWidth: 0.5))
            .accessibilityHidden(true)
    }
    private func statusDot(_ d: AirSIMWidgetSnapshot.Device) -> some View {
        Circle().fill(d.isFresh(at: date) && d.recentlyReachable ? Color.green : Color.secondary)
            .frame(width: 8, height: 8).accessibilityHidden(true)
    }
    private func status(_ d: AirSIMWidgetSnapshot.Device) -> some View {
        HStack(spacing: 5) {
            statusDot(d)
            Text(d.isFresh(at: date) && d.recentlyReachable && !d.transport.isEmpty
                 ? "\(d.status(at: date)) · \(d.transport)" : d.status(at: date))
                .lineLimit(2)
        }.font(.caption).foregroundStyle(secondaryText)
    }
    private func updated(_ d: AirSIMWidgetSnapshot.Device) -> some View {
        Group {
            if let observed = d.observedAt {
                if Calendar.current.isDate(observed, inSameDayAs: date) {
                    Text("更新于 \(observed.formatted(date: .omitted, time: .shortened))")
                } else {
                    Text("更新于 \(observed.formatted(.dateTime.month().day().hour().minute()))")
                }
            } else { Text("等待首次同步") }
        }.foregroundStyle(secondaryText).lineLimit(1)
    }
    private func battery(_ d: AirSIMWidgetSnapshot.Device, compact: Bool = false) -> some View {
        let reading = d.battery.flatMap { $0.isFresh(at: date) ? $0 : nil }
        return HStack(spacing: 5) {
            Image(systemName: reading?.symbol ?? "battery.0percent")
                .foregroundStyle(reading.map { $0.charging ? Color.green : $0.percent <= 20 ? Color.red : primaryText } ?? secondaryText)
            Text(reading.map { "\($0.percent)%" } ?? "—")
        }
            .font((compact ? Font.caption2 : Font.subheadline).weight(.semibold))
            .accessibilityLabel(reading.map { "安卓电量 \($0.percent)%，\($0.charging ? "正在充电" : "未充电")，采样于 \($0.observedAt.formatted(date: .omitted, time: .shortened))" } ?? "安卓电量待刷新")
    }
    private func transportSymbol(_ d: AirSIMWidgetSnapshot.Device) -> String {
        d.transport == "云端" ? "cloud" : d.transport == "VoBLE" ? "antenna.radiowaves.left.and.right" : "wifi"
    }
    private func action(_ title: String, symbol: String?, to destination: AirSIMWidgetDestination,
                        agent: String? = nil, primary: Bool = false) -> some View {
        Link(destination: destination.url(agentID: agent)) {
            HStack(spacing: 5) {
                if let symbol { Image(systemName: symbol) }
                Text(title).lineLimit(1)
            }
            .font(.subheadline.weight(.semibold))
            .frame(maxWidth: .infinity, minHeight: 44)
            .foregroundStyle(primary && renderingMode == .fullColor ? (colorScheme == .dark ? Color.black : Color.white) : accent)
            .background(primary ? accent : accent.opacity(0.09), in: ContainerRelativeShape())
            .contentShape(ContainerRelativeShape())
        }.widgetAccentable()
    }
    private func actions(_ d: AirSIMWidgetSnapshot.Device, compact: Bool) -> some View {
        HStack(spacing: 8) {
            action(compact ? "拨号" : "打开拨号", symbol: "phone.fill", to: .dial, agent: d.id)
            action(compact ? "短信" : "查看短信", symbol: "message.fill", to: .messages, agent: d.id)
            if compact && !textSize.isAccessibilitySize { action("联系人", symbol: "person.fill", to: .contacts, agent: d.id) }
        }
    }
    private var recentHeader: some View {
        Link(destination: AirSIMWidgetDestination.recents.url()) {
            HStack {
                Text("最近通话").font(.headline)
                Spacer()
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(secondaryText)
            }.foregroundStyle(.primary)
        }
    }
    @ViewBuilder private func history(agent: String?, limit: Int) -> some View {
        let calls = snapshot.calls.filter { agent == nil || $0.agentID == agent }
        if calls.isEmpty {
            Text("暂无通话记录").font(.subheadline).foregroundStyle(secondaryText)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(Array(calls.prefix(limit))) { call in
                    Link(destination: AirSIMWidgetDestination.recents.url(agentID: call.agentID)) {
                        HStack(spacing: 9) {
                            Image(systemName: call.missed ? "phone.down.fill" : "phone.fill")
                                .font(.subheadline).foregroundStyle(call.missed ? Color.red : Color.secondary)
                                .frame(width: 30, height: 30)
                                .background(Color.secondary.opacity(0.08), in: Circle())
                            VStack(alignment: .leading, spacing: 3) {
                                Text(call.maskedNumber).font(.subheadline.weight(.semibold)).lineLimit(1)
                                Text("\(call.date.formatted(.dateTime.month().day().hour().minute())) · \(call.missed ? "未接来电" : call.incoming ? "呼入" : "呼出")")
                                    .font(.caption2).foregroundStyle(secondaryText).lineLimit(1)
                            }
                            Spacer(minLength: 0)
                        }.foregroundStyle(.primary)
                    }
                }
            }
        }
    }
}

/// A small, shared signal indicator; it is not the iPhone's own cellular signal.
/// Unknown values use a dash, distinct from a valid zero-bar measurement.
struct SIMSignalStrip: View {
    let signals: [SIMSignalSummary]
    let date: Date
    var available = true
    var compact = false
    var usesSlotBadge = false
    var inline = false
    var retainsLastKnown = false
    var showsCarrier = false
    var equalColumns = false

    private func level(for sim: SIMSignalSummary) -> Int? {
        guard available else { return nil }
        return retainsLastKnown ? sim.signal?.lastKnownLevel(at: date) : sim.signal?.freshLevel(at: date)
    }

    private func isHistorical(_ sim: SIMSignalSummary) -> Bool {
        level(for: sim) != nil && sim.signal?.freshLevel(at: date) == nil
    }

    private var visibleSignals: [SIMSignalSummary] {
        guard usesSlotBadge else { return signals }
        return signals.filter { sim in
            (level(for: sim) != nil)
                || (!compact && sim.phoneNumber?.isEmpty == false)
                || (!compact && showsCarrier && sim.carrierName?.isEmpty == false)
        }
    }

    var body: some View {
        let rows = visibleSignals
        if compact, usesSlotBadge {
            HStack(spacing: 4) {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(rows.prefix(2)) { sim in
                        SIMSignalItem(sim: sim,
                                      level: level(for: sim), historical: isHistorical(sim),
                                      compact: true, usesSlotBadge: true)
                    }
                }
                if rows.count > 2 { Text("+\(rows.count - 2)").font(.system(size: 8)) }
            }
        } else if compact {
            HStack(spacing: 4) {
                ForEach(rows.prefix(2)) { sim in
                    SIMSignalItem(sim: sim,
                                  level: level(for: sim), historical: isHistorical(sim),
                                  compact: true, usesSlotBadge: usesSlotBadge)
                }
                if rows.count > 2 { Text("+\(rows.count - 2)").font(.system(size: 8)) }
            }
        } else if inline, !rows.isEmpty {
            HStack(spacing: 6) {
                ForEach(rows) { sim in
                    SIMSignalItem(sim: sim,
                                  level: level(for: sim), historical: isHistorical(sim),
                                  compact: false, showsNumber: true, usesSlotBadge: usesSlotBadge,
                                  showsCarrier: showsCarrier)
                        .frame(maxWidth: equalColumns ? .infinity : nil, alignment: .leading)
                }
            }
        } else if !rows.isEmpty {
            VStack(alignment: .leading, spacing: 3) {
                ForEach(rows) { sim in
                    SIMSignalItem(sim: sim,
                                  level: level(for: sim), historical: isHistorical(sim),
                                  compact: false, showsNumber: true, usesSlotBadge: usesSlotBadge,
                                  showsCarrier: showsCarrier)
                }
            }
        }
    }
}


private struct SIMSignalItem: View {
    let sim: SIMSignalSummary
    let level: Int?
    var historical = false
    let compact: Bool
    var showsNumber = false
    var usesSlotBadge = false
    var showsCarrier = false

    // The summary ID is a row identity, not a physical SIM slot. Use its display label.
    private var slotBadge: String? {
        sim.slotBadge
    }

    // Keep the second physical SIM as dots even when SIM 1 has no fresh reading.
    private var usesSignalDots: Bool { compact && usesSlotBadge && slotBadge == "2" }
    private var visibleSlotBadge: String? { compact ? nil : slotBadge }

    private var spokenLabel: String {
        let strength = level.map { "\(historical ? "最近信号" : "信号") \($0)/4 格" } ?? (usesSlotBadge ? nil : "信号未知或待刷新")
        let number = showsNumber ? sim.phoneNumber ?? (usesSlotBadge ? nil : "号码未提供") : nil
        return [sim.title, showsCarrier ? sim.carrierName : nil, number, strength].compactMap { $0 }.joined(separator: "，")
    }
    var body: some View {
        HStack(spacing: 3) {
            if usesSlotBadge, level != nil {
                ZStack(alignment: .bottomLeading) {
                    signalGlyph
                        .frame(width: 15, height: usesSignalDots ? 3 : 11)
                        .padding(.leading, visibleSlotBadge == nil ? 0 : 9)
                        .padding(.bottom, visibleSlotBadge == nil ? 0 : 5)
                    if let slotBadge = visibleSlotBadge {
                        Text(slotBadge)
                            .font(.system(size: 8, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .fixedSize()
                    }
                }
                .fixedSize()
                .opacity(historical ? 0.55 : 1)
                .accessibilityHidden(true)
            } else {
                Text(sim.title).font(.system(size: compact ? 8 : 10, weight: .medium)).lineLimit(1)
            }
            if showsNumber, let number = sim.phoneNumber ?? (usesSlotBadge ? nil : "号码未提供") {
                Text(number)
                    .font(.system(size: 10)).monospacedDigit()
                    .lineLimit(1).truncationMode(.middle).privacySensitive()
                    .minimumScaleFactor(0.85)
            }
            if showsCarrier, let carrier = sim.carrierLabel {
                Text(carrier)
                    .font(.system(size: 8, weight: .medium))
                    .lineLimit(1)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 3)
                    .padding(.vertical, 1)
                    .background(.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 3))
                    .layoutPriority(-1)
            }
            if !usesSlotBadge {
                signalGlyph.opacity(historical ? 0.55 : 1)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spokenLabel)
    }

    @ViewBuilder
    private var signalGlyph: some View {
        if let level, usesSignalDots {
            HStack(spacing: 1) {
                ForEach(0..<4, id: \.self) { dot in
                    Circle().opacity(dot < level ? 1 : 0.18)
                        .frame(width: 3, height: 3)
                }
            }
        } else if let level {
            HStack(alignment: .bottom, spacing: 1.5) {
                ForEach(0..<4, id: \.self) { bar in
                    Capsule().opacity(bar < level ? 1 : 0.18)
                        .frame(width: 2.5, height: 3 + CGFloat(bar) * 2.5)
                }
            }.frame(height: 11)
        } else {
            Text(compact ? "—" : "信号未知")
                .font(.system(size: compact ? 11 : 9))
                .foregroundStyle(.secondary)
        }
    }
}
