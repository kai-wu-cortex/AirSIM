import SwiftUI
import UIKit

/// The dialer, switcher and preview share the same status labels. A relay
/// heartbeat is the last confirmed observation, not a live connection.
struct DeviceTransportStatus: Identifiable {
    let title: String
    let icon: String
    let online: Bool
    var enabled = true
    var lastConfirmed = false

    var id: String { icon }
    var highlighted: Bool { online && enabled }
    var status: String {
        guard enabled else { return L10n.t("关闭") }
        guard online else { return L10n.t("离线") }
        return L10n.t(lastConfirmed ? "上次在线" : "在线")
    }
}

extension AndroidAgentPresentation {
    func transportStatuses(cloudEnabled: Bool) -> [DeviceTransportStatus] {
        [
            .init(title: "VoWLAN", icon: "wifi", online: vowlanOnline),
            .init(title: "VoBLE", icon: "wave.3.right", online: bluetoothOnline),
            .init(title: L10n.t("云端"), icon: "cloud.fill", online: cloudOnline,
                  enabled: cloudEnabled, lastConfirmed: true)
        ]
    }
}

extension View {
    /// Keep the pressed identity stable if another device becomes current.
    func deviceInfoPreview(for deviceID: String, onTap: (() -> Void)? = nil) -> some View {
        modifier(DeviceInfoPreview(deviceID: deviceID, onTap: onTap))
    }
}

private struct DeviceInfoPreview: ViewModifier {
    private struct Selection: Identifiable { let id: String }

    let deviceID: String
    let onTap: (() -> Void)?
    @State private var selection: Selection?
    @GestureState private var pressing = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        interactiveLabel(content)
            .contentShape(Rectangle())
            .scaleEffect(pressing && !reduceMotion ? 0.975 : 1)
            .opacity(pressing ? 0.82 : 1)
            .animation(reduceMotion ? nil : .spring(response: 0.26, dampingFraction: 0.78), value: pressing)
            .accessibilityAction(named: Text(L10n.t("查看设备信息")), present)
            .accessibilityHint(L10n.t("长按查看设备信息"))
            .sheet(item: $selection) { selected in
                DeviceInfoCard(deviceID: selected.id)
            }
            .simultaneousGesture(
                LongPressGesture(minimumDuration: 0.43, maximumDistance: 12)
                    .updating($pressing) { pressed, state, _ in state = pressed }
                    .onEnded { if $0 { present() } }
            )
    }

    @ViewBuilder private func interactiveLabel(_ content: Content) -> some View {
        if let onTap {
            // A long press may also finish with a button release. Never push a
            // settings page underneath its preview.
            Button {
                guard selection == nil else { return }
                onTap()
            } label: {
                content.contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        } else {
            content
        }
    }

    private func present() {
        guard selection == nil else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        selection = Selection(id: deviceID)
    }
}

/// A read-only view of the same device-scoped telemetry as the dialer.
/// Opening the card must never reconnect, change the binding or choose a SIM.
private struct DeviceInfoCard: View {
    let deviceID: String
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var height: CGFloat = 350

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if let device = model.pairedDeviceHistory.first(where: { $0.id == deviceID }) {
                    identity(device)
                    connections(device)
                    lines(device)
                } else {
                    HStack {
                        Text(L10n.t("设备已移除")).font(.headline)
                        Spacer()
                        closeButton
                    }
                }
            }
            .padding(.horizontal, 22)
            .padding(.top, 28)
            .padding(.bottom, 22)
            .background {
                GeometryReader { proxy in
                    Color.clear.preference(key: DeviceCardHeight.self, value: ceil(proxy.size.height))
                }
            }
        }
        .scrollIndicators(.hidden)
        .onPreferenceChange(DeviceCardHeight.self) { if $0 > 0 { height = $0 } }
        .presentationDetents([.height(height), .large])
        .presentationDragIndicator(.visible)
        .accessibilityIdentifier("deviceInfo.card")
    }

    private var closeButton: some View {
        Button { dismiss() } label: {
            Image(systemName: "xmark")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.primary)
                .frame(width: 32, height: 32)
                .background(.quaternary, in: Circle())
                .frame(width: 44, height: 44)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(L10n.t("关闭卡片"))
        .accessibilityIdentifier("deviceInfo.close")
    }

    private func identity(_ device: AndroidAgentPresentation) -> some View {
        let reported = model.pairedDeviceRecords.first { $0.id == device.id }?.deviceName
        let subtitle = [reported, device.agentKindTitle].compactMap { $0 }
            .filter { !$0.isEmpty && $0 != device.deviceName }.joined(separator: " · ")
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
            : AnyLayout(HStackLayout(spacing: 14))
        return HStack(alignment: .top, spacing: 6) {
            layout {
                DeviceBrandMark(brand: model.deviceBrand(for: device), size: 56)
                VStack(alignment: .leading, spacing: 4) {
                    Text(device.deviceName)
                        .font(.title3.weight(.semibold))
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier("deviceInfo.name")
                    if !subtitle.isEmpty {
                        Text(subtitle).font(.subheadline).foregroundStyle(.secondary)
                    }
                    AndroidDeviceBatteryLabel(reading: model.androidBattery(for: device.id))
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.secondary)
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            closeButton
        }
    }

    private func connections(_ device: AndroidAgentPresentation) -> some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: 12))
            : AnyLayout(HStackLayout(spacing: 0))
        return layout {
            ForEach(device.transportStatuses(cloudEnabled: CloudModePreference.isEnabled())) { connection($0) }
        }
        .padding(.vertical, 14)
        .padding(.horizontal, 8)
        .background(Color(uiColor: .quaternarySystemFill), in: RoundedRectangle(cornerRadius: 20))
    }

    private func connection(_ link: DeviceTransportStatus) -> some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(HStackLayout(spacing: 10))
            : AnyLayout(VStackLayout(spacing: 4))
        return layout {
            Image(systemName: link.icon)
                .font(.body.weight(.medium))
                .foregroundStyle(link.highlighted ? Color.green : .secondary)
                .frame(height: 22)
            Text(link.title).font(.subheadline.weight(.semibold))
            Text(link.status).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: typeSize.isAccessibilitySize ? .leading : .center)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(link.title)，\(link.status)")
    }

    @ViewBuilder
    private func lines(_ device: AndroidAgentPresentation) -> some View {
        let slots = model.simSlots(for: device.id)
        let selected = model.selectedSIMSlotID(for: device.id)
        VStack(alignment: .leading, spacing: 12) {
            if slots.isEmpty {
                Label(device.phoneNumber ?? L10n.t("暂无 SIM 卡信息"), systemImage: "simcard")
                    .font(.subheadline).foregroundStyle(.secondary)
                    .privacySensitive()
            } else {
                ForEach(slots) { slot in
                    if slot.id != slots.first?.id { Divider() }
                    line(slot, selected: slot.id == selected)
                }
                if selected == nil {
                    Text(L10n.t("请在拨号页选择通话卡"))
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func line(_ slot: AndroidSIMSlot, selected: Bool) -> some View {
        let carrier = slot.carrierName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let title = [slot.displaySlotTitle, slot.isEmbedded == true ? "eSIM" : "", carrier]
            .filter { !$0.isEmpty }.joined(separator: " · ")
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(spacing: 8))
        return HStack(spacing: 12) {
            Image(systemName: "simcard")
                .font(.title2.weight(.medium))
                .foregroundStyle(selected ? Color.accentColor : .secondary)
                .frame(width: 28)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                layout {
                    Text(title).font(.subheadline.weight(.medium))
                    if selected {
                        Text(L10n.t("通话卡")).font(.caption2.weight(.semibold))
                            .foregroundStyle(Color.accentColor)
                            .padding(.horizontal, 7).padding(.vertical, 3)
                            .background(Color.accentColor.opacity(0.11), in: Capsule())
                    }
                }
                Text(slot.displayNumber ?? L10n.t("号码未提供"))
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .privacySensitive()
            }
            Spacer(minLength: 0)
            if let level = slot.signal?.freshLevel(at: Date()) {
                HStack(alignment: .bottom, spacing: 2) {
                    ForEach(0..<4) { index in
                        RoundedRectangle(cornerRadius: 1)
                            .fill(Color.primary.opacity(index < level ? 0.86 : 0.15))
                            .frame(width: 3.5, height: CGFloat(5 + index * 3))
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(String(format: L10n.t("信号 %d 格"), level))
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(selected ? "deviceInfo.selectedSIM" : "deviceInfo.sim")
    }
}

private struct DeviceCardHeight: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}
