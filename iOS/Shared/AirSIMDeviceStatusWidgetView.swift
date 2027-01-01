import SwiftUI
import WidgetKit

/// Read-only companion to DeviceInfoCard. Kept in Shared so the host can
/// render the actual widget tree in tests without starting a provider.
struct AirSIMDeviceStatusWidgetView: View {
    private typealias Device = AirSIMWidgetSnapshot.Device
    private typealias State = AirSIMWidgetSnapshot.StatusCard.State
    let device: AirSIMWidgetSnapshot.Device?
    let date: Date
    let family: WidgetFamily

    @Environment(\.colorScheme) private var scheme
    @Environment(\.widgetRenderingMode) private var renderingMode
    @Environment(\.dynamicTypeSize) private var textSize
    private var large: Bool { family == .systemLarge }
    private var accent: Color { scheme == .dark ? Color(red: 0.26, green: 0.69, blue: 1) : Color(red: 0, green: 0.36, blue: 0.78) }
    private var live: Color { scheme == .dark ? Color(red: 0.32, green: 1, blue: 0.52) : Color(red: 0, green: 0.52, blue: 0.24) }

    var body: some View {
        GeometryReader { proxy in
            let compact = proxy.size.height < (large ? 330 : 155)
            if let device {
                let lines = device.visibleLines(limit: 2)
                let dense = !large && (compact || lines.count > 1 || textSize >= .xLarge)
                VStack(alignment: .leading, spacing: 0) {
                    identity(device, compact: compact)
                    Spacer(minLength: large ? 10 : 4)
                    connections(device, compact: compact)
                    Spacer(minLength: large ? 10 : 4)
                    simRows(device, lines: lines, dense: dense)
                }
                .lineLimit(1)
                .minimumScaleFactor(0.82)
                .dynamicTypeSize(...(large ? .xxLarge : .xLarge))
                .padding(.horizontal, large ? 19 : 15)
                .padding(.vertical, large ? (compact ? 17 : lines.count < 2 ? 32 : 22) : (compact ? 10 : 12))
                .frame(width: proxy.size.width, height: proxy.size.height)
                .privacySensitive()
            } else {
                VStack(spacing: 8) {
                    Image(systemName: "iphone.gen3.radiowaves.left.and.right")
                        .font(.title2).foregroundStyle(accent)
                    Text("设备状态").font(.headline)
                    Text("打开 AirSIM 查看或添加设备").font(.caption).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .widgetURL(device.map { AirSIMWidgetDestination.deviceInfo.url(agentID: $0.id) }
                   ?? AirSIMWidgetDestination.status.url())
    }

    private func identity(_ device: Device, compact: Bool) -> some View {
        let brand = DeviceBrand(rawValue: device.statusCard?.brand ?? "") ?? .phone
        let size: CGFloat = large ? (compact ? 51 : 57) : (compact ? 32 : 36)
        return HStack(spacing: large ? 13 : 9) {
            if renderingMode == .fullColor {
                DeviceBrandMark(brand: brand, size: size)
            } else if let asset = brand.assetName {
                Image(asset).renderingMode(.template).resizable().scaledToFit()
                    .frame(width: size, height: size).widgetAccentable().accessibilityHidden(true)
            } else {
                Image(systemName: brand == .hotspot ? "wifi.router.fill" : "smartphone")
                    .font(.title2).frame(width: size, height: size).widgetAccentable().accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: large ? 3 : 1) {
                Text(verbatim: device.name).font(large ? .title3.weight(.semibold) : .subheadline.bold())
                    .minimumScaleFactor(0.72).truncationMode(.middle)
                if let kind = device.statusCard?.agentTitle {
                    Text(verbatim: kind).font(large ? .subheadline : .caption2).foregroundStyle(.secondary)
                }
                if large { battery(device) }
            }
            Spacer(minLength: 2)
            if !large { battery(device).fixedSize() }
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func battery(_ device: Device) -> some View {
        if let reading = device.battery, reading.isFresh(at: date) {
            HStack(spacing: 5) {
                Image(systemName: reading.symbol)
                    .foregroundStyle(reading.charging ? live : reading.percent <= 20 ? Color.red : .secondary)
                Text("\(reading.percent)%").monospacedDigit().foregroundStyle(.secondary)
            }
            .font(large ? .footnote.weight(.medium) : .caption.weight(.medium))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("电量 \(reading.percent)%\(reading.charging ? "，正在充电" : "")")
        }
    }

    private func connections(_ device: Device, compact: Bool) -> some View {
        let card = device.statusCard
        return HStack(spacing: 0) {
            connection("VoWLAN", "wifi", card?.wlan.value(at: date) ?? .unknown)
            connection("VoBLE", "wave.3.right", card?.bluetooth.value(at: date) ?? .unknown)
            connection("云端", "cloud.fill", card?.cloud.value(at: date) ?? .unknown)
        }
        .padding(.vertical, large ? (compact ? 10 : 14) : (compact ? 5 : 7))
        .background(.primary.opacity(scheme == .dark ? 0.085 : 0.05),
                    in: RoundedRectangle(cornerRadius: large ? 19 : 14, style: .continuous))
    }

    private func connection(_ title: String, _ icon: String, _ state: State) -> some View {
        let active = state == .online || state == .lastOnline
        let layout = large ? AnyLayout(VStackLayout(spacing: 4)) : AnyLayout(HStackLayout(spacing: 4))
        return VStack(spacing: large ? 3 : 1) {
            layout {
                Image(systemName: icon)
                    .font(large ? .body.weight(.semibold) : .caption.weight(.semibold))
                    .foregroundStyle(active ? live : Color.secondary)
                    .frame(height: large ? 21 : 14)
                    .widgetAccentable(active)
                Text(verbatim: title).font(large ? .subheadline.weight(.semibold) : .caption.weight(.semibold))
            }
            Text(verbatim: state.caption).font(large ? .caption : .caption2).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title)，\(state.caption)")
    }

    @ViewBuilder private func simRows(_ device: Device, lines: [SIMSignalSummary], dense: Bool) -> some View {
        if lines.isEmpty {
            Label(device.phoneNumber ?? "暂无 SIM 卡信息", systemImage: "simcard")
                .font(large ? .subheadline : .caption).foregroundStyle(.secondary).privacySensitive()
        } else {
            VStack(spacing: large ? 11 : 3) {
                ForEach(lines) { line in
                    if large, line.id != lines.first?.id { Divider() }
                    simRow(line, card: device.statusCard, dense: dense)
                }
            }
        }
    }

    private func simRow(_ line: SIMSignalSummary, card: AirSIMWidgetSnapshot.StatusCard?, dense: Bool) -> some View {
        let selected = line.id == card?.callRow
        let embedded = card?.embeddedRows.contains(line.id) == true
        let carrier = dense || textSize >= .xLarge ? line.carrierLabel : line.carrierName
        let slot = embedded ? line.slotBadge.map { "eSIM " + $0 } ?? "eSIM" : line.title
        let title = [slot, carrier].compactMap { $0 }.joined(separator: " · ")
        let level = line.signal?.freshLevel(at: date)
        let layout = dense ? AnyLayout(HStackLayout(spacing: 6)) : AnyLayout(VStackLayout(alignment: .leading, spacing: large ? 4 : 1))
        return HStack(spacing: large ? 12 : 6) {
            Image(systemName: "simcard")
                .font(large ? .title3.weight(.medium) : .caption.weight(.medium))
                .foregroundStyle(selected ? accent : .secondary)
                .widgetAccentable(selected)
                .accessibilityHidden(true)
            layout {
                HStack(spacing: large ? 8 : 4) {
                    Text(verbatim: title)
                        .font(large ? .subheadline.weight(.medium) : .caption.weight(.medium))
                        .minimumScaleFactor(0.78)
                    if selected {
                        Text("通话卡").font(.caption2.weight(.semibold)).foregroundStyle(accent)
                            .padding(.horizontal, large ? 7 : 5).padding(.vertical, large ? 3 : 1)
                            .background(accent.opacity(0.14), in: Capsule()).fixedSize()
                    }
                }
                .layoutPriority(dense && (carrier?.count ?? 0) <= 4 ? 1 : 0)
                if let number = line.phoneNumber {
                    ViewThatFits(in: .horizontal) {
                        Text(verbatim: number).fixedSize()
                        if dense, number.filter(\.isNumber).count >= 4 {
                            Text(verbatim: "•••• " + number.filter(\.isNumber).suffix(4)).fixedSize()
                        }
                        Text(verbatim: number).truncationMode(.middle)
                    }
                    .font(large ? .subheadline.monospacedDigit() : .caption.monospacedDigit())
                    .foregroundStyle(.secondary).privacySensitive()
                } else if !dense {
                    Text("号码未提供").font(large ? .footnote : .caption2).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            if let level {
                HStack(alignment: .bottom, spacing: large ? 2 : 1.5) {
                    ForEach(0..<4) { index in
                        RoundedRectangle(cornerRadius: 1)
                            .fill(Color.primary.opacity(index < level ? 0.9 : 0.16))
                            .frame(width: large ? 3.5 : 3, height: CGFloat(4 + index * (large ? 3 : 2)))
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("信号 \(level) 格")
            }
        }
        .accessibilityElement(children: .combine)
    }
}

private extension AirSIMWidgetSnapshot.StatusCard.State {
    var caption: String {
        switch self {
        case .online: return "在线"
        case .lastOnline: return "上次在线"
        case .offline: return "离线"
        case .disabled: return "关闭"
        case .unknown: return "待刷新"
        }
    }
}
