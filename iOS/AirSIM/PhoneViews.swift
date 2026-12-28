import SwiftUI
import AVFoundation
import UIKit
import LinkPresentation
import UniformTypeIdentifiers

enum DialPadPasteSanitizer {
    static func sanitize(_ value: String) -> String {
        let allowed = CharacterSet(charactersIn: "+*#0123456789")
        var filtered = String(value.unicodeScalars.filter { allowed.contains($0) })
        if filtered.dropFirst().contains("+") {
            filtered = String(filtered.enumerated().compactMap { index, character in
                character == "+" && index != 0 ? nil : character
            })
        }
        return String(filtered.prefix(64))
    }
}

enum SMSVerificationCodeClipboard {
    static let enabledKey = "airsim.auto-copy-sms-code"

    @MainActor
    static func handle(_ messages: [SMSMessage]) {
        let defaults = UserDefaults.standard
        let enabled = defaults.object(forKey: enabledKey) as? Bool ?? true
        guard enabled else { return }
        let recent = messages
            .filter { !$0.isOutgoing && $0.timestamp > Date().addingTimeInterval(-300) }
            .sorted { $0.timestamp < $1.timestamp }
        guard let message = recent.last,
              let code = SMSVerificationCodeExtractor.extract(from: message.content) else { return }
        let delivery = message.deliveryID ?? message.id
        guard defaults.string(forKey: "airsim.last-auto-copied-sms-code") != delivery else { return }
        UIPasteboard.general.string = code
        defaults.set(delivery, forKey: "airsim.last-auto-copied-sms-code")
    }
}

enum SMSVerificationCodeExtractor {
    static func extract(from text: String) -> String? {
        let patterns = [
            "(?:验证码|校验码|动态码|确认码|verification code|security code|code|otp)[^0-9]{0,24}([0-9]{4,8})",
            "(?<![0-9])([0-9]{4,8})(?![0-9])",
        ]
        for pattern in patterns {
            guard let expression = try? NSRegularExpression(
                pattern: pattern, options: [.caseInsensitive]
            ) else { continue }
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            if let match = expression.firstMatch(in: text, options: [], range: range),
               let codeRange = Range(match.range(at: 1), in: text) {
                return String(text[codeRange])
            }
        }
        return nil
    }
}

enum PhoneContentSearch {
    static func numberMatches(_ number: String?, query: String) -> Bool {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return true }
        guard let number else { return false }
        if number.localizedStandardContains(query) { return true }
        let allowed = CharacterSet(charactersIn: "+0123456789 -().")
        guard query.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { return false }
        func digits(_ value: String) -> String {
            let compact = value.filter { $0.isASCII && $0.isNumber }
            if value.trimmingCharacters(in: .whitespaces).hasPrefix("+86") { return String(compact.dropFirst(2)) }
            if value.trimmingCharacters(in: .whitespaces).hasPrefix("0086") { return String(compact.dropFirst(4)) }
            return compact
        }
        let token = digits(query)
        return !token.isEmpty && digits(number).contains(token)
    }
    static func smsMatches(sender: String, contactName: String?, messages: [SMSMessage], query: String) -> Bool {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return query.isEmpty || numberMatches(sender, query: query)
            || contactName?.localizedStandardContains(query) == true
            || messages.contains { $0.content.localizedStandardContains(query) }
    }
}

enum RecentCallTimeFormatter {
    static func string(
        for date: Date,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> String {
        let day = calendar.dateComponents([.year, .month, .day], from: date)
        let currentDay = calendar.dateComponents([.year, .month, .day], from: now)
        if day == currentDay {
            let time = calendar.dateComponents([.hour, .minute], from: date)
            return String(format: "%02d:%02d", time.hour ?? 0, time.minute ?? 0)
        }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
           day == calendar.dateComponents([.year, .month, .day], from: yesterday) {
            return "昨天"
        }
        if day.year == currentDay.year {
            return String(format: "%02d/%02d", day.month ?? 0, day.day ?? 0)
        }
        return String(format: "%04d/%02d/%02d", day.year ?? 0, day.month ?? 0, day.day ?? 0)
    }
}

enum RecentCallDialPolicy {
    static func numberToDial(_ number: String?) -> String? {
        guard let number, !number.isEmpty else { return nil }
        return number
    }
}

enum DialPadDeletePolicy {
    static func removingLast(from number: String) -> String {
        String(number.dropLast())
    }
}

struct DialPadTransportPresentation: Equatable {
    let title: String
    let detail: String
    let systemImage: String
    let transport: CallTransport

    static func make(
        mode: AirSIMConnectionMode = .automatic,
        vowlanOnline: Bool,
        cloudOnline: Bool,
        bluetoothReady: Bool = false
    ) -> DialPadTransportPresentation? {
        let selected = DialRouteSelector.preferred(
            mode: mode,
            vowlanReady: vowlanOnline,
            bluetoothReady: bluetoothReady,
            cloudReady: cloudOnline
        )
        if selected == .vowlan {
            return DialPadTransportPresentation(
                title: "VoWLAN",
                detail: "拨号及通话音频将通过同一 Wi-Fi 或三星热点",
                systemImage: "wifi",
                transport: .vowlan
            )
        }
        if selected == .bluetooth {
            return DialPadTransportPresentation(
                title: "蓝牙",
                detail: "拨号及通话音频将通过 VoBLE，不使用 Relay",
                systemImage: "wave.3.right",
                transport: .bluetooth
            )
        }
        if selected == .cloud {
            return DialPadTransportPresentation(
                title: "云端",
                detail: "拨号及通话音频将通过云端 Relay",
                systemImage: "cloud.fill",
                transport: .cloud
            )
        }
        return nil
    }
}

enum DialPadAgentSection: Equatable {
    case current, selection, bluetooth, none

    static func make(mode: AirSIMConnectionMode, hasCurrent: Bool, pairedCount: Int) -> Self {
        if hasCurrent { return .current }
        if pairedCount > 0 { return .selection }
        if mode == .bluetooth { return .bluetooth }
        return .none
    }
}

private enum PhoneListMetrics {
    static let rowHeight: CGFloat = 74
    static let avatarSize: CGFloat = 50
    static let horizontalInset: CGFloat = 16
    static let avatarSpacing: CGFloat = 11
    static let trailingSpacing: CGFloat = 8
    static let timeColumnWidth: CGFloat = 76
    static let actionSize: CGFloat = 44
    static let separatorLeading: CGFloat = horizontalInset + avatarSize + avatarSpacing
}

/// Window-based rules: regular-width phones and resizable windows are not iPads.
/// Keep two usable columns; accessibility sizes retain a scrollable single column.
enum PhoneWindowLayout {
    static func usesTwoColumns(_ size: CGSize, accessibilitySize: Bool) -> Bool {
        !accessibilitySize && size.width >= 700 && size.height >= 280
    }
}

struct DialPadLayoutMetrics {
    let keySize: CGFloat
    let keySpacing: CGFloat
    let rowSpacing: CGFloat
    let sectionSpacing: CGFloat
    let verticalPadding: CGFloat
    let numberFontSize: CGFloat
    let numberHeight: CGFloat
    let contactHeight: CGFloat

    var keypadWidth: CGFloat { keySize * 3 + keySpacing * 2 }
    var digitFontSize: CGFloat { min(31, max(23, keySize * 0.34)) }
    var letterFontSize: CGFloat { min(10, max(8, keySize * 0.115)) }
    var callIconSize: CGFloat { min(30, max(23, keySize * 0.33)) }
    var deleteIconSize: CGFloat { min(24, max(19, keySize * 0.27)) }

    init(availableHeight: CGFloat, availableWidth: CGFloat, compactWidth: Bool, twoColumns: Bool = false) {
        let compactHeight = availableHeight < 700
        let desiredKeySize: CGFloat = compactWidth ? 84 : 90
        let desiredKeySpacing: CGFloat = compactWidth ? 28 : 34
        let reservedHeight: CGFloat = twoColumns ? 64 : (compactHeight ? 205 : 220)
        let verticalKeySize = (availableHeight - reservedHeight) / 5
        let contentWidth = min(520, max(0, availableWidth - 32))
        let horizontalKeySize = (contentWidth - desiredKeySpacing * 2) / 3

        keySize = min(desiredKeySize, max(twoColumns ? 44 : 56, min(verticalKeySize, horizontalKeySize)))
        keySpacing = min(
            desiredKeySpacing,
            max(14, (contentWidth - keySize * 3) / 2)
        )
        rowSpacing = compactHeight ? 8 : (compactWidth ? 12 : 16)
        sectionSpacing = compactHeight ? 8 : (compactWidth ? 12 : 16)
        verticalPadding = compactHeight ? 6 : 10
        numberFontSize = compactHeight ? 32 : (compactWidth ? 36 : 42)
        numberHeight = compactHeight ? 40 : 46
        contactHeight = compactHeight ? 18 : 20
    }
}

// MARK: - 拨号

struct DialPadView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var deleteRepeatTask: Task<Void, Never>?
    @State private var zeroWasLongPressed = false
    @State private var pairedAgentListPresentation: PairedAgentListPresentation?

    private let rows = [
        [("1", ""), ("2", "ABC"), ("3", "DEF")],
        [("4", "GHI"), ("5", "JKL"), ("6", "MNO")],
        [("7", "PQRS"), ("8", "TUV"), ("9", "WXYZ")],
        [("*", ""), ("0", "+"), ("#", "")],
    ]

    private var matchedName: String? {
        model.contacts.contact(for: model.numberInput)?.name
    }

    private var isCompact: Bool { horizontalSizeClass == .compact }

    var body: some View {
        NavigationStack {
            GeometryReader { proxy in
                let twoColumns = PhoneWindowLayout.usesTwoColumns(proxy.size,
                    accessibilitySize: dynamicTypeSize.isAccessibilitySize)
                let layout = twoColumns
                    ? AnyLayout(HStackLayout(alignment: .center, spacing: 32))
                    : AnyLayout(VStackLayout(spacing: 12))
                let metrics = DialPadLayoutMetrics(
                    availableHeight: proxy.size.height,
                    availableWidth: twoColumns ? (proxy.size.width - 64) / 2 : proxy.size.width,
                    compactWidth: isCompact,
                    twoColumns: twoColumns
                )
                let pairedAgents = model.pairedAndroidAgents
                let currentAgent = pairedAgents.first(where: \.isCurrent)
                let agentSection = DialPadAgentSection.make(mode: ConnectionModePreference.selected(),
                    hasCurrent: currentAgent != nil, pairedCount: pairedAgents.count)

                ScrollView {
                    layout {
                        VStack(spacing: metrics.sectionSpacing) {
                            VStack(spacing: 2) {
                                Text(model.numberInput.isEmpty ? L10n.t("输入号码") : model.numberInput)
                                    .font(
                                        .system(
                                            size: metrics.numberFontSize,
                                            weight: .light,
                                            design: .rounded
                                        )
                                    )
                                    .monospacedDigit()
                                    .foregroundStyle(model.numberInput.isEmpty ? .secondary : .primary)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.45)
                                    .frame(minHeight: metrics.numberHeight)
                                    .accessibilityIdentifier("dialpad.number")

                                Text(matchedName ?? " ")
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(.green)
                                    .frame(minHeight: metrics.contactHeight)

                            }
                            .padding(.horizontal, 12)
                            .contextMenu {
                                Button {
                                    UIPasteboard.general.string = model.numberInput
                                } label: {
                                    Label("复制号码", systemImage: "doc.on.doc")
                                }
                                .disabled(model.numberInput.isEmpty)
                                Button {
                                    guard let raw = UIPasteboard.general.string else { return }
                                    model.numberInput = DialPadPasteSanitizer.sanitize(raw)
                                } label: {
                                    Label("粘贴号码", systemImage: "doc.on.clipboard")
                                }
                            }

                            if agentSection == .current, let currentAgent {
                                DialPadCurrentAgentCard(
                                    agent: currentAgent,
                                    brand: model.deviceBrand(for: currentAgent),
                                    agentCount: pairedAgents.count,
                                    cloudModeEnabled: CloudModePreference.isEnabled(),
                                    simSlots: model.simSlots(for: currentAgent.id),
                                    selectedSIMSlotID: model.selectedSIMSlotID(for: currentAgent.id),
                                    selectSIMSlot: { slot in
                                        model.selectSIMSlot(slot.id, for: currentAgent.id)
                                    }
                                ) {
                                    pairedAgentListPresentation = PairedAgentListPresentation()
                                }
                            } else if agentSection == .bluetooth {
                                HStack(spacing: 10) {
                                    Image(systemName: "wave.3.right")
                                        .foregroundStyle(model.voble.state == .ready ? .green : .orange)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("VoBLE 蓝牙模式")
                                            .font(.subheadline.weight(.semibold))
                                        Text(
                                            model.voble.state == .ready
                                                ? "已认证 · 通话不经过 Relay"
                                                : "等待 Android 蓝牙 Agent"
                                        )
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Text(model.voble.state == .ready ? "在线" : "连接中")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(model.voble.state == .ready ? .green : .orange)
                                }
                                .padding(12)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(
                                    .thinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                            } else if agentSection == .selection {
                                Button {
                                    pairedAgentListPresentation = PairedAgentListPresentation()
                                } label: {
                                    HStack(spacing: 10) {
                                        Image(
                                            systemName: ConnectionModePreference.selected() == .bluetooth
                                                ? "wave.3.right" : "smartphone"
                                        )
                                        .foregroundStyle(.secondary)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text("已配对 Android Agent · \(pairedAgents.count)")
                                                .font(.subheadline.weight(.semibold))
                                            Text(pairedAgents.count > 1 ? "请选择拨号设备" : "选择设备并检查拨号链路")
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
                                        Spacer()
                                        Image(systemName: "chevron.right")
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(.tertiary)
                                    }
                                    .padding(12)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(
                                        .thinMaterial,
                                        in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                                }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("dial-pad-device-selector")
                            }

                        }
                        .frame(maxWidth: twoColumns ? 420 : 520)

                        VStack(spacing: metrics.sectionSpacing) {
                            dialKeyGrid(metrics: metrics)
                            dialActions(metrics: metrics)
                        }
                    }
                    .frame(maxWidth: twoColumns ? 1000 : 520)
                    .padding(.horizontal, 16)
                    .padding(.vertical, metrics.verticalPadding)
                    .frame(maxWidth: .infinity, minHeight: proxy.size.height)
                }
                .scrollDisabled(true)
                .scrollIndicators(.hidden)
            }
            .background(PhoneBackdrop())
            .toolbar(.hidden, for: .navigationBar)
            .sheet(item: $pairedAgentListPresentation) { _ in
                PairedAndroidAgentsView(
                    agents: model.pairedAndroidAgents,
                    cloudModeEnabled: CloudModePreference.isEnabled(),
                    selectAgent: { agentID in
                        model.bindAndroidAgent(agentID)
                    }
                )
            }
            .onDisappear(perform: stopRepeatingDelete)
        }
    }

    @ViewBuilder
    private func dialKeyGrid(metrics: DialPadLayoutMetrics) -> some View {
        if #available(iOS 26.0, *) {
            // 融合距离必须明显小于按键的真实间距，否则 Liquid Glass 会把相邻圆键吸成一体。
            GlassEffectContainer(spacing: 6) {
                dialKeyRows(metrics: metrics)
            }
        } else {
            dialKeyRows(metrics: metrics)
        }
    }

    private func dialKeyRows(metrics: DialPadLayoutMetrics) -> some View {
        VStack(spacing: metrics.rowSpacing) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                HStack(spacing: metrics.keySpacing) {
                    ForEach(row, id: \.0) { digit, letters in
                        dialKey(digit: digit, letters: letters, metrics: metrics)
                    }
                }
            }
        }
        .frame(width: metrics.keypadWidth)
    }

    private func dialActions(metrics: DialPadLayoutMetrics) -> some View {
        HStack(spacing: metrics.keySpacing) {
            Button(action: clearNumber) {
                Text(L10n.t("清空"))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(width: metrics.keySize, height: metrics.keySize)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(model.numberInput.isEmpty)
            .opacity(model.numberInput.isEmpty ? 0.4 : 1)
            .accessibilityLabel(L10n.t("清空号码"))
            .accessibilityIdentifier("dialpad.clear")
            Button {
                Task { await model.dial() }
            } label: {
                Circle()
                    .fill(.green)
                    .frame(width: metrics.keySize, height: metrics.keySize)
                    .overlay {
                        Image(systemName: "phone.fill")
                            .font(.system(size: metrics.callIconSize, weight: .semibold))
                            .foregroundStyle(.white)
                    }
            }
            .buttonStyle(.plain)
            .disabled(
                model.numberInput.isEmpty
                    || model.isBusy
                    || !model.canStartOutgoingCommand
            )
            .opacity(model.numberInput.isEmpty || !model.canStartOutgoingCommand ? 0.4 : 1)

            Image(systemName: "delete.left")
                .font(.system(size: metrics.deleteIconSize))
                .foregroundStyle(.secondary)
                .frame(width: metrics.keySize, height: metrics.keySize)
                .contentShape(Rectangle())
                .gesture(deleteGesture)
                .allowsHitTesting(!model.numberInput.isEmpty)
                .opacity(model.numberInput.isEmpty ? 0.4 : 1)
                .accessibilityLabel(L10n.t("删除"))
                .accessibilityHint(L10n.t("轻点删除一位，长按连续删除"))
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { deleteLastDigit() }
                .accessibilityAction(named: Text(L10n.t("清空号码"))) { clearNumber() }
        }
        .frame(width: metrics.keypadWidth)
    }

    private func clearNumber() {
        stopRepeatingDelete()
        model.numberInput = ""
    }

    private func deleteLastDigit() {
        guard !model.numberInput.isEmpty else { return }
        model.numberInput = DialPadDeletePolicy.removingLast(from: model.numberInput)
    }

    private func beginDeleting() {
        guard deleteRepeatTask == nil, !model.numberInput.isEmpty else { return }
        deleteLastDigit()
        deleteRepeatTask = Task { @MainActor in
            do {
                try await Task.sleep(for: .milliseconds(350))
            } catch {
                return
            }
            while !Task.isCancelled, !model.numberInput.isEmpty {
                deleteLastDigit()
                try? await Task.sleep(for: .milliseconds(90))
            }
            deleteRepeatTask = nil
        }
    }

    private func stopRepeatingDelete() {
        deleteRepeatTask?.cancel()
        deleteRepeatTask = nil
    }

    private var deleteGesture: some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { _ in beginDeleting() }
            .onEnded { _ in stopRepeatingDelete() }
    }

    @ViewBuilder
    private func dialKey(
        digit: String,
        letters: String,
        metrics: DialPadLayoutMetrics
    ) -> some View {
        Button {
            guard !(digit == "0" && zeroWasLongPressed) else {
                zeroWasLongPressed = false
                return
            }
            model.numberInput.append(digit)
        } label: {
            VStack(spacing: 0) {
                Text(digit)
                    .font(.system(size: metrics.digitFontSize, weight: .regular, design: .rounded))
                Text(letters)
                    .font(.system(size: metrics.letterFontSize, weight: .semibold))
                    .tracking(1.4)
            }
            .foregroundStyle(.primary)
            .frame(width: metrics.keySize, height: metrics.keySize)
            .dialKeySurface()
            .contentShape(Circle())
        }
        .buttonStyle(DialToneButtonStyle(digit: digit, enabled: !model.isMuted && !model.callLifecycleSnapshot.state.representsCall))
        .simultaneousGesture(
            LongPressGesture(minimumDuration: 0.45).onEnded { _ in
                if digit == "0" {
                    zeroWasLongPressed = true
                    model.numberInput.append("+")
                }
            }
        )
        .accessibilityLabel(letters.isEmpty ? digit : "\(digit) \(letters)")
    }
}

private struct PairedAgentListPresentation: Identifiable {
    let id = "paired-android-agents"
}

private struct DialPadCurrentAgentCard: View {
    let agent: AndroidAgentPresentation
    let brand: DeviceBrand
    let agentCount: Int
    let cloudModeEnabled: Bool
    let simSlots: [AndroidSIMSlot]
    let selectedSIMSlotID: String?
    let selectSIMSlot: (AndroidSIMSlot) -> Void
    let showAll: () -> Void

    private var selectedSlot: AndroidSIMSlot? {
        simSlots.first { $0.id == selectedSIMSlotID }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                DeviceBrandMark(brand: brand, size: 34)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(agent.deviceName)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                        Text("当前")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.green)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.green.opacity(0.12), in: Capsule())
                    }
                    Text(agent.phoneNumber ?? "号码未提供")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                if agentCount > 1 {
                    Button("全部 \(agentCount)", action: showAll)
                        .font(.caption.weight(.semibold))
                        .buttonStyle(.plain)
                        .foregroundStyle(.blue)
                }
            }

            HStack(spacing: 8) {
                AgentTransportPill(title: "VoWLAN", online: agent.vowlanOnline, enabled: true)
                AgentTransportPill(title: "VoBLE", online: agent.bluetoothOnline, enabled: true)
                AgentTransportPill(title: "云端", online: agent.cloudOnline, enabled: cloudModeEnabled, lastConfirmed: true)
                Spacer(minLength: 0)
                Text(agent.agentKindTitle)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            // Keep explicit reselection available after a SIM/account change,
            // including a single-card device with a stale saved selection.
            if !simSlots.isEmpty {
                Divider().overlay(Color.primary.opacity(0.08))
                if selectedSlot == nil {
                    Text("原通话卡已变更，请重新选择下面的通话卡。")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
                CompactSIMPicker(slots: simSlots, selectedID: selectedSIMSlotID, select: selectSIMSlot) {
                    HStack(spacing: 6) {
                        Image(systemName: "simcard.2")
                            .font(.caption)
                        Text(selectedSlot?.displayName ?? "选择通话卡")
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.caption2)
                    }
                    .foregroundStyle(.blue)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.blue.opacity(0.10), in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("dial-pad-sim-slot")
                .accessibilityLabel("拨号使用的 SIM 卡槽")
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(Color.primary.opacity(0.07), lineWidth: 0.5)
        }
    }
}

private struct AgentTransportPill: View {
    let title: String
    let online: Bool
    let enabled: Bool
    let lastConfirmed: Bool

    init(title: String, online: Bool, enabled: Bool, lastConfirmed: Bool = false) {
        self.title = title; self.online = online; self.enabled = enabled
        self.lastConfirmed = lastConfirmed
    }

    private var statusText: String {
        if !enabled { return "关闭" }
        if !online { return "离线" }
        return lastConfirmed ? "上次在线" : "在线"
    }

    private var color: Color { !enabled ? .secondary : (online ? .green : .secondary) }

    var body: some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text("\(title) \(statusText)")
                .font(.caption2.weight(.medium))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .foregroundStyle(color)
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(color.opacity(0.1), in: Capsule())
    }
}

private struct PairedAndroidAgentsView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let agents: [AndroidAgentPresentation]
    let cloudModeEnabled: Bool
    let selectAgent: (String) -> Void

    var body: some View {
        NavigationStack {
            List(agents) { agent in
                Button {
                    selectAgent(agent.id)
                } label: {
                    VStack(alignment: .leading, spacing: 9) {
                    HStack(spacing: 10) {
                        DeviceBrandMark(brand: model.deviceBrand(for: agent), size: DeviceBrandMark.listSize)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(agent.deviceName)
                                .font(.headline)
                            Text(agent.phoneNumber ?? "号码未提供")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: agent.isCurrent ? "checkmark.circle.fill" : "circle")
                            .font(.title3)
                            .foregroundStyle(agent.isCurrent ? .green : .secondary)
                    }
                    HStack(spacing: 8) {
                        AgentTransportPill(title: "VoWLAN", online: agent.vowlanOnline, enabled: true)
                        AgentTransportPill(title: "VoBLE", online: agent.bluetoothOnline, enabled: true)
                        AgentTransportPill(title: "云端", online: agent.cloudOnline, enabled: cloudModeEnabled, lastConfirmed: true)
                        Spacer()
                        Text(agent.agentKindTitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    }
                    .padding(.vertical, 5)
                }
                .buttonStyle(.plain)
            }
            .overlay {
                if agents.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "smartphone.slash")
                            .font(.system(size: 34))
                            .foregroundStyle(.secondary)
                        Text("暂无已配对 Android Agent")
                            .font(.headline)
                    }
                }
            }
            .navigationTitle("已配对 Android Agent")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.t("完成")) { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

private struct DialToneButtonStyle: ButtonStyle {
    let digit: String
    let enabled: Bool
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.7 : 1)
            .onChange(of: configuration.isPressed) { pressed in
                if pressed && enabled { LocalDialTone.shared.start(digit) }
                else { LocalDialTone.shared.stop(respectingMinimum: true) }
            }.onChange(of: enabled) { value in
                if !value { LocalDialTone.shared.stop() }
            }.onDisappear { LocalDialTone.shared.stop() }
    }
}

enum DialToneTiming {
    static let minimumDuration: TimeInterval = 0.16
    static func releaseDelay(held: TimeInterval) -> TimeInterval { max(0, minimumDuration - max(0, held)) }
}

@MainActor private final class LocalDialTone {
    static let shared = LocalDialTone()
    private var player: AVAudioPlayer?
    private var startedAt: TimeInterval = 0
    private var releaseTask: Task<Void, Never>?
    func start(_ digit: String) {
        stop()
        let rows = ["123", "456", "789", "*0#"]
        guard let row = rows.firstIndex(where: { $0.contains(digit) }),
              let column = rows[row].firstIndex(of: Character(digit)) else { return }
        let low = [697.0,770,852,941][row], high = [1209.0,1336,1477][rows[row].distance(from: rows[row].startIndex, to: column)]
        let rate = 44100, count = 8820
        var pcm = Data()
        for n in 0..<count {
            let t = Double(n) / Double(rate)
            let envelope = min(1, min(Double(n)/160, Double(count-1-n)/160))
            var sample = Int16((sin(2 * .pi * low * t) + sin(2 * .pi * high * t)) * 4500 * envelope).littleEndian
            withUnsafeBytes(of: &sample) { pcm.append(contentsOf: $0) }
        }
        var wav = Data()
        func word<T: FixedWidthInteger>(_ number: T) { var value = number.littleEndian; withUnsafeBytes(of: &value) { wav.append(contentsOf: $0) } }
        wav.append(Data("RIFF".utf8)); word(UInt32(36 + pcm.count)); wav.append(Data("WAVEfmt ".utf8))
        word(UInt32(16)); word(UInt16(1)); word(UInt16(1)); word(UInt32(rate)); word(UInt32(rate*2)); word(UInt16(2)); word(UInt16(16))
        wav.append(Data("data".utf8)); word(UInt32(pcm.count)); wav.append(pcm)
        // Never change AVAudioSession category/activation or PCM routing.
        startedAt = ProcessInfo.processInfo.systemUptime
        player = try? AVAudioPlayer(data: wav); player?.numberOfLoops = -1; player?.volume = 0.55; player?.play()
    }
    func stop(respectingMinimum: Bool = false) {
        releaseTask?.cancel(); releaseTask = nil
        let remaining = DialToneTiming.releaseDelay(held: ProcessInfo.processInfo.systemUptime - startedAt)
        if respectingMinimum, player != nil, remaining > 0 {
            releaseTask = Task { @MainActor [weak self] in
                do { try await Task.sleep(for: .seconds(remaining)) } catch { return }
                self?.stop()
            }
            return
        }
        player?.stop(); player = nil
    }
}

// MARK: - 最近通话

// Give each action a single circular surface, even next to other toolbar items.
@ToolbarContentBuilder
private func phoneRoundAction<Content: View>(
    _ placement: ToolbarItemPlacement, @ViewBuilder content: () -> Content
) -> some ToolbarContent {
    if #available(iOS 26.0, *) {
        ToolbarItem(placement: placement) { content().buttonStyle(.plain) }
            .sharedBackgroundVisibility(.hidden)
    } else {
        ToolbarItem(placement: placement) { content().buttonStyle(.plain) }
    }
}

private struct PhoneRoundActionSurface: ViewModifier {
    static let diameter: CGFloat = 44
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let icon = content
            .font(.system(size: 16, weight: .medium))
            .imageScale(.medium)
            .symbolRenderingMode(.monochrome)
            .foregroundStyle(.white)
            .frame(width: Self.diameter, height: Self.diameter)
            .contentShape(Circle())
        let ink = Color(red: 0.16, green: 0.21, blue: 0.29)
        if #available(iOS 26.0, *), !reduceTransparency, contrast == .standard {
            let glass: Glass = scheme == .dark ? .regular : .regular.tint(ink.opacity(0.76))
            icon.glassEffect(glass.interactive(), in: Circle())
        } else {
            icon.background(contrast == .increased ? Color.black : ink, in: Circle())
                .overlay(Circle().strokeBorder(.white.opacity(scheme == .dark ? 0.35 : 0), lineWidth: 1))
        }
    }
}

/// Scope a handoff to the destination toolbar. A quick reversal must not allow
/// an older animation to settle the newly selected tab.
struct InboxToolbarMotion {
    let id = UUID()
    let destination: PhoneTab
    private(set) var showingSource = true

    init?(from: PhoneTab, to: PhoneTab) {
        guard (from == .recents && to == .messages) || (from == .messages && to == .recents) else { return nil }
        destination = to
    }

    func usesSource(on tab: PhoneTab) -> Bool {
        destination == tab && showingSource
    }

    mutating func advance(id: UUID) {
        guard self.id == id else { return }
        showingSource = false
    }
}

/// Each tab owns its navigation stack. Recreate only the previous symbols in the
/// incoming toolbar so the list, search field and navigation title stay put.
private struct InboxLeadingSymbol: View {
    let showsRecording: Bool
    let arriving: Bool

    var body: some View {
        let symbol = Image(systemName: showsRecording != arriving ? "waveform" : "ellipsis")
        if #available(iOS 26, *) {
            symbol.contentTransition(.symbolEffect(.replace))
                .animation(arriving ? nil : .smooth(duration: 0.22), value: arriving)
        } else {
            symbol
        }
    }
}

private struct InboxTrailingActions: View {
    @Binding var motion: InboxToolbarMotion?
    let hasUnread: Bool
    var onMarkSeen: (() -> Void)? = nil
    var selectionDisabled = false
    let primaryAction: () -> Void

    @Namespace private var glass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    private var isRecents: Bool { onMarkSeen != nil }
    private var tab: PhoneTab { isRecents ? .recents : .messages }
    private var arriving: Bool { motion?.usesSource(on: tab) == true }
    private var mailSymbol: String { hasUnread ? "envelope.badge" : "envelope.open" }
    private static let gap: CGFloat = 12

    var body: some View {
        if #available(iOS 26, *), !reduceMotion, !reduceTransparency, contrast == .standard {
            let expanded = isRecents != arriving
            let diameter = PhoneRoundActionSurface.diameter
            // Keep both surfaces alive while their centers converge. The gap
            // at rest is larger than the fusion distance, so they fully separate.
            GlassEffectContainer(spacing: Self.gap - 2) {
                ZStack(alignment: .trailing) {
                    if isRecents || motion?.destination == tab {
                        mail(expanded: expanded)
                            .glassEffectID("mail", in: glass)
                            .glassEffectTransition(.matchedGeometry)
                            .padding(.trailing, expanded ? diameter + Self.gap : 0)
                            .allowsHitTesting(isRecents && motion?.destination != tab)
                            .accessibilityHidden(!isRecents || motion?.destination == tab)
                    }
                    primary(expanded: expanded)
                        .glassEffectID("primary", in: glass)
                        .glassEffectTransition(.matchedGeometry)
                }
                .frame(width: diameter * 2 + Self.gap, height: diameter, alignment: .trailing)
            }
            .background {
                // Only request a frame while the destination is displaying
                // the source layout. Tab construction can take multiple frames.
                if let request = motion, request.usesSource(on: tab) {
                    TimelineView(.animation) { tick in
                        Color.clear.onChange(of: tick.date) {
                            guard motion?.id == request.id, arriving else { return }
                            withAnimation(.spring(duration: 0.36, bounce: 0.18), completionCriteria: .removed) {
                                motion?.advance(id: request.id)
                            } completion: {
                                if motion?.id == request.id { motion = nil }
                            }
                        }
                    }
                    .id(request.id)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
            }
        } else {
            HStack(spacing: Self.gap) {
                if isRecents { mail(expanded: true) }
                primary(expanded: isRecents)
            }
            .onAppear { if motion?.destination == tab { motion = nil } }
        }
    }

    @ViewBuilder private func mail(expanded: Bool) -> some View {
        let symbol = Image(systemName: mailSymbol)
            .opacity(expanded ? 1 : 0)
            .modifier(PhoneRoundActionSurface())
        if let onMarkSeen {
            Button(action: onMarkSeen) {
                symbol
            }
            .accessibilityLabel(L10n.t(hasUnread ? "将全部未接来电标为已读" : "没有未读的未接来电"))
            .accessibilityIdentifier("recents.markAllSeen")
        } else {
            // A disappearing envelope on Messages must never carry a call action.
            symbol
                .accessibilityHidden(true)
                .allowsHitTesting(false)
        }
    }

    private func primary(expanded: Bool) -> some View {
        Button(action: primaryAction) {
            let icon = Image(systemName: expanded ? "checkmark" : "square.and.pencil")
            if #available(iOS 26, *), !reduceMotion {
                icon.contentTransition(.symbolEffect(.replace)).modifier(PhoneRoundActionSurface())
            } else {
                icon.modifier(PhoneRoundActionSurface())
            }
        }
        .allowsHitTesting(!arriving)
        .disabled(selectionDisabled)
        .accessibilityLabel(L10n.t(isRecents ? "选择通话记录" : "新信息"))
        .accessibilityIdentifier(isRecents ? "recents.select" : "sms-compose")
    }
}

/// A filter may remove a selection before the selection binding catches up.
/// Never turn that stale selection into a request to mark everything read.
struct InboxSelectionTargets {
    let marksAll: Bool
    let readIDs: Set<String>
    let deleteIDs: Set<String>

    // nil means nothing was chosen. An empty set can mean the selected
    // conversation disappeared when the phone refreshed its messages.
    init(visible: Set<String>, selected: Set<String>?, unread: Set<String>) {
        marksAll = selected == nil
        deleteIDs = selected?.intersection(visible) ?? []
        readIDs = (marksAll ? visible : deleteIDs).intersection(unread)
    }
}

/// Let the system group, size and position the two bottom controls, including
/// its scroll edge treatment and the home indicator / keyboard safe areas.
private struct InboxSelectionToolbar: ToolbarContent {
    let targets: InboxSelectionTargets
    let readIdentifier: String
    let deleteIdentifier: String
    let markRead: (Set<String>) -> Void
    let delete: (Set<String>) -> Void

    var body: some ToolbarContent {
        ToolbarItem(placement: .bottomBar) {
            Button(L10n.t(targets.marksAll ? "全部已读" : "已读")) {
                markRead(targets.readIDs)
            }
            .accessibilityLabel(L10n.t(targets.marksAll ? "全部标为已读" : "标为已读"))
            .tint(Color.primary)
            .accessibilityIdentifier(readIdentifier)
            .disabled(targets.readIDs.isEmpty)
        }
        if #available(iOS 26, *) {
            ToolbarSpacer(.flexible, placement: .bottomBar)
        } else {
            ToolbarItem(placement: .bottomBar) { Spacer() }
        }
        ToolbarItem(placement: .bottomBar) {
            Button(role: .destructive) {
                delete(targets.deleteIDs)
            } label: {
                Label(L10n.t("删除"), systemImage: "trash")
            }
            .labelStyle(.iconOnly)
            .tint(Color.primary)
            .accessibilityIdentifier(deleteIdentifier)
            .disabled(targets.deleteIDs.isEmpty)
        }
    }
}

private struct CallReadNotice: Identifiable {
    let id = UUID()
    let count: Int?
    var text: String {
        guard let count else { return L10n.t("未能保存已读状态，请重试") }
        return count == 0 ? L10n.t("没有未读的未接来电")
            : String(format: L10n.t("已将 %d 通未接来电标为已读"), count)
    }
}

// Snapshot individual calls. A later call from a selected number must never
// become part of the selection without another tap.
struct RecentCallSelection {
    private(set) var ids: Set<String> = []

    mutating func toggle(_ records: Set<String>) {
        if records.isSubset(of: ids) { ids.subtract(records) }
        else { ids.formUnion(records) }
    }

    mutating func retainVisible(_ visible: Set<String>) {
        ids.formIntersection(visible)
    }
}

struct RecentsView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var contacts: ContactStore
    @EnvironmentObject private var settings: AppSettings
    let onCall: (CallRecord) -> Void
    let onMessage: (String) -> Void
    @Binding var showingDetail: Bool
    @Binding var toolbarMotion: InboxToolbarMotion?
    private var toolbarArriving: Bool { toolbarMotion?.usesSource(on: .recents) == true }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var readNotice: CallReadNotice?
    @State private var selection: RecentCallSelection?
    @State private var pendingDeletion: Set<String> = []
    @State private var confirmingDeletion = false
    @State private var searchText = ""
    @State private var missedOnly = false
    private var groups: [RecentCallGroup] {
        RecentCallGroup.grouped(model.callHistory.filter { !missedOnly || ($0.direction == "incoming" && $0.missed) }).filter { group in
            group.records.contains { PhoneContentSearch.numberMatches($0.number, query: searchText) }
        }
    }
    var body: some View {
        let visibleGroups = groups
        let visibleIDs = selection == nil ? Set<String>() : Set(visibleGroups.flatMap { $0.records.map(\.id) })
        NavigationStack {
            List {
                Picker(L10n.t("通话记录筛选"), selection: $missedOnly) {
                    Text(L10n.t("全部")).tag(false)
                    Text(L10n.t("未接来电")).tag(true)
                }
                .pickerStyle(.segmented)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
                .listRowInsets(.init(top: 8, leading: PhoneListMetrics.horizontalInset,
                                     bottom: 12, trailing: PhoneListMetrics.horizontalInset))
                .accessibilityIdentifier("recents.filter")

                if visibleGroups.isEmpty {
                    EmptyStateView(title: searchText.isEmpty ? L10n.t(missedOnly ? "暂无未接来电" : "暂无通话记录") : L10n.t("未找到匹配号码"),
                                   systemImage: searchText.isEmpty ? (missedOnly ? "phone.badge.checkmark" : "phone.arrow.up.right") : "magnifyingglass")
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }
                ForEach(visibleGroups) { group in
                    let highlighted = selection.map { !$0.ids.isDisjoint(with: group.recordIDs) } ?? false
                    recentRow(group)
                        .listRowBackground(highlighted ? Color(uiColor: .tertiarySystemFill) : Color.clear)
                        .listRowInsets(.init(top: 0, leading: PhoneListMetrics.horizontalInset,
                                             bottom: 0, trailing: PhoneListMetrics.horizontalInset))
                        .alignmentGuide(.listRowSeparatorLeading) { _ in PhoneListMetrics.separatorLeading }
                }
            }
            .listStyle(.plain)
            .phoneListScrollEdges()
            .scrollContentBackground(.hidden)
            .environment(\.defaultMinListRowHeight, PhoneListMetrics.rowHeight)
            .background(PhoneBackdrop())
            .navigationTitle(L10n.t("最近通话"))
            .navigationBarTitleDisplayMode(selection == nil ? .automatic : .inline)
            .toolbar(selection == nil ? .automatic : .hidden, for: .tabBar)
            .toolbar(selection == nil ? .automatic : .visible, for: .bottomBar)
            .searchable(text: $searchText, placement: .navigationBarDrawer(displayMode: .always), prompt: L10n.t("搜索号码"))
            .toolbar { recentsToolbar(visibleIDs: visibleIDs, isEmpty: visibleGroups.isEmpty) }
            .overlay(alignment: .bottom) { readFeedback }
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: selection != nil)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: readNotice?.id)
            .onChange(of: visibleIDs) { selection?.retainVisible($0) }
            .onChange(of: missedOnly) { _ in resetSelection() }
            .onChange(of: searchText) { _ in resetSelection() }
            .onAppear { showingDetail = false }
            .onDisappear { selection = nil; readNotice = nil }
            .confirmationDialog(L10n.t(selection == nil ? "删除该号码的全部本机通话记录？" : "删除所选本机通话记录？"),
                                isPresented: $confirmingDeletion, titleVisibility: .visible) {
                Button(String(format: L10n.t("删除 %d 条记录"), pendingDeletion.count), role: .destructive) {
                    model.deleteCallHistory(ids: pendingDeletion)
                    pendingDeletion = []
                    selection = nil
                }
                Button(L10n.t("取消"), role: .cancel) { pendingDeletion = [] }
            } message: {
                Text(L10n.t("仅删除此 iPhone 的通话记录，已保存的录音和安卓系统记录会保留。"))
            }
        }
    }

    private func markSeen(_ records: [CallRecord]? = nil) {
        let notice = CallReadNotice(count: model.markMissedCallsSeen(records))
        if notice.count != nil { selection = nil }
        readNotice = notice
        UIAccessibility.post(notification: .announcement, argument: notice.text)
    }

    @ViewBuilder private var readFeedback: some View {
        if let notice = readNotice {
            Label(notice.text, systemImage: notice.count == nil ? "exclamationmark.circle" : "checkmark.circle.fill")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.primary)
                .padding(.horizontal, 16).padding(.vertical, 12)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                .padding(.horizontal, 12).padding(.bottom, 10)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(notice.text)
                .accessibilityIdentifier("recents.readFeedback")
                .allowsHitTesting(false)
                .task(id: notice.id) {
                    try? await Task.sleep(nanoseconds: 2_500_000_000)
                    guard !Task.isCancelled, readNotice?.id == notice.id else { return }
                    readNotice = nil
                }
        }
    }

    private func resetSelection() {
        if selection != nil { selection = RecentCallSelection() }
    }

    @ToolbarContentBuilder
    private func recentsToolbar(visibleIDs: Set<String>, isEmpty: Bool) -> some ToolbarContent {
        if let current = selection {
            let targets = InboxSelectionTargets(visible: visibleIDs, selected: current.ids.isEmpty ? nil : current.ids,
                                                unread: model.unseenMissedCallIDs)
            ToolbarItem(placement: .topBarLeading) {
                let all = !isEmpty && visibleIDs.isSubset(of: current.ids)
                Button(L10n.t(all ? "取消全选" : "全选")) { selection?.toggle(visibleIDs) }
                    .disabled(isEmpty)
                    .accessibilityIdentifier("recents.selectAll")
            }
            ToolbarItem(placement: .principal) {
                Text(String(format: L10n.t("已选 %d 条"), targets.deleteIDs.count))
                    .font(.headline).monospacedDigit()
                    .lineLimit(1).minimumScaleFactor(0.8)
                    .accessibilityIdentifier("recents.selectionCount")
            }
            phoneRoundAction(.topBarTrailing) {
                Button { selection = nil } label: {
                    Image(systemName: "xmark").modifier(PhoneRoundActionSurface())
                }
                .accessibilityLabel(L10n.t("取消选择"))
                .accessibilityIdentifier("recents.cancelSelection")
            }
            InboxSelectionToolbar(targets: targets, readIdentifier: "recents.markSelectionSeen",
                                  deleteIdentifier: "recents.deleteSelection") { ids in
                markSeen(model.callHistory.filter { ids.contains($0.id) })
            } delete: { ids in
                pendingDeletion = ids
                confirmingDeletion = true
            }
        } else {
            phoneRoundAction(.topBarLeading) {
                NavigationLink {
                    CallRecordingLibraryView().onAppear { showingDetail = true }
                } label: {
                    InboxLeadingSymbol(showsRecording: true, arriving: toolbarArriving)
                        .modifier(PhoneRoundActionSurface())
                }
                .accessibilityLabel(L10n.t("通话录音"))
                .accessibilityIdentifier("recents.recordings")
                .allowsHitTesting(!toolbarArriving)
            }
            phoneRoundAction(.topBarTrailing) {
                InboxTrailingActions(motion: $toolbarMotion, hasUnread: !model.unseenMissedCallIDs.isEmpty,
                                     onMarkSeen: { markSeen() }, selectionDisabled: isEmpty) {
                    readNotice = nil
                    selection = RecentCallSelection()
                }
            }
        }
    }

    @ViewBuilder
    private func recentRow(_ group: RecentCallGroup) -> some View {
        if let current = selection {
            let ids = group.recordIDs
            let selected = ids.isSubset(of: current.ids)
            let partial = !selected && !ids.isDisjoint(with: current.ids)
            Button { selection?.toggle(ids) } label: {
                HStack(spacing: 10) {
                    Image(systemName: selected ? "checkmark.circle.fill" : partial ? "minus.circle.fill" : "circle")
                        .font(.system(size: 20))
                        .foregroundStyle(selected || partial ? Color.accentColor : Color.secondary)
                        .accessibilityHidden(true)
                    recentLabel(group)
                }
                .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: selected)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("recents.selectionRow")
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityValue(partial ? L10n.t("部分已选") : "")
        } else {
            NavigationLink { detail(group.id).onAppear { showingDetail = true } } label: { recentLabel(group) }
                .swipeActions(edge: .leading, allowsFullSwipe: false) {
                    if !group.recordIDs.isDisjoint(with: model.unseenMissedCallIDs) {
                        Button { markSeen(group.records) } label: {
                            Label(L10n.t("标为已读"), systemImage: "checkmark")
                        }
                    }
                }
                .swipeActions(allowsFullSwipe: false) {
                    Button(role: .destructive) {
                        pendingDeletion = RecentCallGroup.grouped(model.callHistory).first { $0.id == group.id }?.recordIDs ?? group.recordIDs
                        confirmingDeletion = true
                    } label: { Label(L10n.t("删除全部记录"), systemImage: "trash") }
                }
        }
    }

    private func recentLabel(_ group: RecentCallGroup) -> some View {
        let hasUnread = group.records.contains { model.unseenMissedCallIDs.contains($0.id) }
        let lines = model.recentCallSIMPresentation(for: group.latest).listLines(
            hideUnknownSIM: settings.hideUnknownSIMInRecents,
            region: PhoneRegionLookup.infoLine(number: group.latest.number, slotIndex: nil))
        return HStack(spacing: PhoneListMetrics.avatarSpacing) {
            InitialAvatar(name: contacts.displayName(for: group.latest.number),
                photoData: group.latest.number.flatMap { contacts.contact(for: $0)?.photoData },
                fallbackContent: RecentAvatarPolicy.content(contactName: group.latest.number.flatMap { contacts.contact(for: $0)?.name }),
                size: PhoneListMetrics.avatarSize)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(contacts.displayName(for: group.latest.number))
                        .font(.body.weight(.semibold))
                        .foregroundStyle(hasUnread ? Color.red : Color.primary)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text(group.latest.startedAt, format: .dateTime.month(.abbreviated).day())
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .frame(width: PhoneListMetrics.timeColumnWidth, alignment: .trailing)
                        .accessibilityLabel(Text(group.latest.startedAt, style: .date))
                }
                if let sim = lines.sim {
                    Text(sim).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                }
                if let origin = lines.origin {
                    Text(origin).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                HStack(spacing: 6) {
                    Text([L10n.t(group.latest.missed ? "未接" : group.latest.direction == "incoming" ? "呼入" : "呼出"),
                          String(format: L10n.t("%d 次通话"), group.records.count)].joined(separator: " · "))
                        .foregroundStyle(.secondary)
                    if hasUnread {
                        Text(L10n.t("未查看")).foregroundStyle(.red)
                    }
                }
                .font(.caption2)
                .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(minHeight: PhoneListMetrics.rowHeight)
    }

    private func quickAction(_ title: String, _ symbol: String) -> some View {
        VStack(spacing: 7) {
            Image(systemName: symbol).font(.title3)
            Text(title).font(.subheadline).fixedSize(horizontal: true, vertical: true)
        }.frame(maxWidth: .infinity, minHeight: 52)
    }
    @ViewBuilder private func detail(_ id: String) -> some View {
        let records = RecentCallGroup.grouped(model.callHistory).first { $0.id == id }?.records ?? []
        List {
            if let first = records.first {
                let line = model.recentCallSIMPresentation(for: first)
                Section {
                    VStack(spacing: 10) {
                        Text(contacts.displayName(for: first.number)).font(.title2.bold()).multilineTextAlignment(.center)
                        if let number = first.number { Text(number).font(.body.monospacedDigit()).textSelection(.enabled) }
                        Label(line.title, systemImage: "simcard")
                            .font(.subheadline).foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                        Text("最近一次使用：\(line.deviceName)").font(.caption).foregroundStyle(.secondary)
                        if let info = PhoneRegionLookup.infoLine(number: first.number, slotIndex: nil) {
                            Label(info, systemImage: "mappin.and.ellipse")
                                .font(.subheadline).foregroundStyle(.secondary)
                        }
                        Text("\(records.count) 次通话").font(.subheadline).foregroundStyle(.secondary)
                        if let number = RecentCallDialPolicy.numberToDial(first.number) {
                            HStack(spacing: 12) {
                                Button { onCall(first) } label: { quickAction("呼出", "phone.fill") }
                                Button { onMessage(number) } label: { quickAction("短信", "message.fill") }
                                Button { UIPasteboard.general.string = RecentCallGroup.normalizedNumber(number) ?? number } label: { quickAction("复制", "doc.on.doc") }
                            }.buttonStyle(.bordered).controlSize(.regular)
                        }
                    }.frame(maxWidth: .infinity).padding(.vertical, 12)
                }
                Section("通话时间轴") {
                    ForEach(records) { call in
                        let line = model.recentCallSIMPresentation(for: call)
                        HStack(alignment: .top, spacing: 14) {
                            Image(systemName: call.missed ? "phone.badge.xmark" : call.direction == "incoming" ? "phone.arrow.down.left" : "phone.arrow.up.right")
                                .foregroundStyle(call.missed ? Color.red : Color.accentColor).frame(width: 30, height: 44)
                            VStack(alignment: .leading, spacing: 6) {
                                Text(call.missed ? "未接来电" : call.direction == "incoming" ? "呼入" : "呼出").font(.headline)
                                Text(call.startedAt.formatted(date: .abbreviated, time: .standard)).foregroundStyle(.secondary)
                                Label(line.title, systemImage: "simcard")
                                    .font(.subheadline).foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .accessibilityIdentifier("recent-call-line-\(call.id)")
                                Text(line.deviceName).font(.caption).foregroundStyle(.secondary)
                                if call.missed { Text("未接通").font(.caption).foregroundStyle(.red) }
                                else if let duration = call.connectedDuration { Text("通话时长 \(Int(duration) / 60) 分 \(Int(duration) % 60) 秒").font(.caption).foregroundStyle(.secondary) }
                                else { Text("通话时长未记录").font(.caption).foregroundStyle(.secondary) }
                            }
                        }.padding(.vertical, 5)
                    }
                }
            } else { Text("记录已删除").foregroundStyle(.secondary) }
        }
        .listStyle(.insetGrouped).scrollContentBackground(.hidden).background(PhoneBackdrop())
        .navigationTitle("通话详情")
        .onAppear { model.markMissedCallsSeen(records) }.navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - 短信

struct SMSConversationListState {
    var searchText = ""
    var composer: SMSComposeDraft?
    var showingClearConfirmation = false
    var editMode: EditMode = .inactive
    var selectedConversations: Set<SMSConversationKey> = []
    var pendingDeletion: Set<String> = []
    var showingDeleteConfirmation = false

    mutating func requestDelete(_ ids: Set<String>) {
        guard !ids.isEmpty else { return }
        pendingDeletion = ids
        showingDeleteConfirmation = true
    }
}

/// The TabView root owns the navigation bar; the list and toolbar share only
/// presentation state so the title/actions cannot be swallowed by the tab.
struct SMSConversationListToolbar: ToolbarContent {
    @EnvironmentObject private var model: AppModel
    @Binding var state: SMSConversationListState
    @Binding var toolbarMotion: InboxToolbarMotion?
    private var toolbarArriving: Bool { toolbarMotion?.usesSource(on: .messages) == true }

    var body: some ToolbarContent {
        phoneRoundAction(.topBarLeading) {
            ZStack {
                InboxLeadingSymbol(showsRecording: false, arriving: toolbarArriving)
                    .accessibilityHidden(true)
                SMSCompactActionsMenu(menu: actionsMenu)
            }
            .modifier(PhoneRoundActionSurface())
            .allowsHitTesting(!toolbarArriving)
        }
        phoneRoundAction(.topBarTrailing) {
            if state.editMode.isEditing {
                Button {
                    state.selectedConversations = []
                    state.editMode = .inactive
                } label: {
                    Image(systemName: "xmark").modifier(PhoneRoundActionSurface())
                }
                .accessibilityLabel(L10n.t("取消选择"))
                .accessibilityIdentifier("sms.cancelSelection")
            } else {
                InboxTrailingActions(motion: $toolbarMotion, hasUnread: !model.unseenMissedCallIDs.isEmpty) {
                    state.composer = SMSComposeDraft()
                }
            }
        }
    }
    private var actionsMenu: UIMenu {
        let toggle = UIAction(title: L10n.t(state.editMode.isEditing ? "完成选择" : "选择会话"),
                              image: UIImage(systemName: "checkmark.circle")) { _ in
            state.editMode = state.editMode.isEditing ? .inactive : .active
            state.selectedConversations = []
        }
        let refresh = UIAction(title: L10n.t("刷新短信"), image: UIImage(systemName: "arrow.clockwise")) { _ in
            Task { await model.refreshMessages() }
        }
        if state.editMode.isEditing {
            // Keep edits scoped to visible conversations via the bottom toolbar.
            let menu = UIMenu(children: [toggle, refresh])
            menu.preferredElementSize = .small
            return menu
        }
        let markRead = UIAction(title: L10n.t("全部已读"), image: UIImage(systemName: "checkmark.circle"),
                                attributes: model.unreadMessageIDs.isEmpty ? [.disabled] : []) { _ in
            model.markMessagesRead(model.messages)
        }
        let clear = UIAction(title: L10n.t("清空全部短信"), image: UIImage(systemName: "trash"),
                             attributes: model.messages.isEmpty ? [.destructive, .disabled] : [.destructive]) { _ in
            state.pendingDeletion = Set(model.messages.map(\.id))
            state.showingClearConfirmation = true
        }
        let menu = UIMenu(children: [UIMenu(options: .displayInline, children: [toggle, refresh, markRead]),
                                    UIMenu(options: .displayInline, children: [clear])])
        menu.preferredElementSize = .small
        return menu
    }

}

/// Native compact menu metrics, with the same glass toolbar shell as compose.
private struct SMSCompactActionsMenu: UIViewRepresentable {
    let menu: UIMenu

    // The native menu receives touches itself. Match the button, not just
    // its SwiftUI background, to the full circular hit area.
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UIButton, context: Context) -> CGSize? {
        let diameter = PhoneRoundActionSurface.diameter
        return CGSize(width: diameter, height: diameter)
    }

    func makeUIView(context: Context) -> UIButton {
        // SwiftUI draws the morphing symbol. UIKit owns the whole menu hit target.
        let button = UIButton(type: .system)
        button.showsMenuAsPrimaryAction = true
        button.accessibilityLabel = L10n.t("短信操作")
        button.accessibilityIdentifier = "sms-list-actions"
        return button
    }
    func updateUIView(_ button: UIButton, context: Context) { button.menu = menu }
}

extension View {
    @ViewBuilder
    func phoneListScrollEdges() -> some View {
        if #available(iOS 26.0, *) {
            scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
                .scrollEdgeEffectHidden(false, for: .bottom)
        } else {
            self
        }
    }
}

private struct SMSInboxHeader: View {
    @Binding var searchText: String
    @ScaledMetric(relativeTo: .body) private var searchHeight = 44.0

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L10n.t("短信"))
                .font(.largeTitle.bold())
                .accessibilityAddTraits(.isHeader)
                .padding(.horizontal, 8)
            SMSInboxSearchField(text: $searchText)
                .frame(height: searchHeight)
        }
        .padding(.top, 8)
        .padding(.bottom, 8)
    }
}

private struct SMSInboxSearchField: UIViewRepresentable {
    @Binding var text: String

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    func makeUIView(context: Context) -> UISearchBar {
        let searchBar = UISearchBar()
        searchBar.searchBarStyle = .minimal
        searchBar.delegate = context.coordinator
        searchBar.searchTextField.adjustsFontForContentSizeCategory = true
        return searchBar
    }

    func updateUIView(_ searchBar: UISearchBar, context: Context) {
        context.coordinator.text = $text
        let prompt = L10n.t("搜索姓名、号码或短信内容")
        if searchBar.placeholder != prompt { searchBar.placeholder = prompt }
        if searchBar.text != text { searchBar.text = text }
    }

    final class Coordinator: NSObject, UISearchBarDelegate {
        var text: Binding<String>

        init(text: Binding<String>) { self.text = text }

        func searchBar(_ searchBar: UISearchBar, textDidChange searchText: String) {
            text.wrappedValue = searchText
        }

        func searchBarSearchButtonClicked(_ searchBar: UISearchBar) {
            searchBar.resignFirstResponder()
        }
    }
}

struct MessagesView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var contacts: ContactStore
    @Binding var state: SMSConversationListState
    let openConversation: (SMSConversationKey) -> Void

    private var conversations: [(key: SMSConversationKey, messages: [SMSMessage])] {
        Dictionary(grouping: model.messages, by: \.conversationKey)
            .map { (key: $0.key, messages: SMSConversationPresentation.chronological($0.value)) }
            .filter { key, messages in
                let query = state.searchText.trimmingCharacters(in: .whitespacesAndNewlines)
                return PhoneContentSearch.smsMatches(sender: key.sender, contactName: contacts.contact(for: key.sender)?.name,
                    messages: messages, query: query)
                    || key.agentID.flatMap { model.smsDeviceName(for: $0) }?.localizedStandardContains(query) == true
                    || messages.contains { $0.simNumber?.localizedStandardContains(query) == true }
            }
            .sorted { lhs, rhs in
                let lhsDate = lhs.messages.last?.timestamp ?? .distantPast
                let rhsDate = rhs.messages.last?.timestamp ?? .distantPast
                if lhsDate != rhsDate { return lhsDate > rhsDate }
                return (lhs.messages.last?.id ?? "") < (rhs.messages.last?.id ?? "")
            }
    }

    var body: some View {
        let conversations = conversations
        Group {
            // Outside explicit deletion mode, row taps belong to navigation, not selection.
            List(selection: state.editMode.isEditing ? $state.selectedConversations : nil) {
                SMSInboxHeader(searchText: $state.searchText)
                    .listRowInsets(.init(top: 0, leading: 12, bottom: 0, trailing: 12))
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
                if conversations.isEmpty {
                    EmptyStateView(title: state.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        ? L10n.t("暂无短信") : L10n.t("未找到匹配的短信"), systemImage: "message")
                        .listRowBackground(Color.clear)
                } else {
                    ForEach(conversations, id: \.key) { conversation in
                        Group {
                            if state.editMode.isEditing {
                                MessageConversationRow(sender: conversation.key.sender, messages: conversation.messages, searchQuery: state.searchText)
                            } else {
                                Button {
                                    openConversation(conversation.key)
                                } label: {
                                    HStack(spacing: 8) {
                                        MessageConversationRow(sender: conversation.key.sender, messages: conversation.messages, searchQuery: state.searchText)
                                        Image(systemName: "chevron.right")
                                            .font(.footnote.weight(.semibold))
                                            .foregroundStyle(.tertiary)
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .listRowBackground(Color.clear)
                        .listRowInsets(.init(
                            top: 0,
                            leading: PhoneListMetrics.horizontalInset,
                            bottom: 0,
                            trailing: PhoneListMetrics.horizontalInset
                        ))
                        .alignmentGuide(.listRowSeparatorLeading) { _ in
                            PhoneListMetrics.separatorLeading
                        }
                        .tag(conversation.key)
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button(role: .destructive) {
                                state.requestDelete(Set(conversation.messages.map(\.id)))
                            } label: { Label("删除会话", systemImage: "trash") }
                        }
                    }
                }
            }
            .listStyle(.plain)
            .phoneListScrollEdges()
            .scrollDismissesKeyboard(.interactively)
            .toolbar(state.editMode.isEditing ? .hidden : .automatic, for: .tabBar)
            .toolbar(state.editMode.isEditing ? .visible : .automatic, for: .bottomBar)
            .toolbar {
                if state.editMode.isEditing {
                    conversationSelectionToolbar(conversations)
                }
            }
            .onChange(of: state.searchText) { _ in state.selectedConversations = [] }
            .environment(\.editMode, $state.editMode)
            .scrollContentBackground(.hidden)
            .environment(\.defaultMinListRowHeight, PhoneListMetrics.rowHeight)

            .background(PhoneBackdrop())
            .task { await contacts.loadIfAuthorized() }
            .task {
                await model.loadMessagesFromAgent(silently: true)
            }
            .confirmationDialog(L10n.t("清空全部短信"), isPresented: $state.showingClearConfirmation, titleVisibility: .visible) {
                Button(L10n.t("删除"), role: .destructive) {
                    model.deleteMessages(ids: state.pendingDeletion)
                    state.pendingDeletion = []
                }
                Button(L10n.t("取消"), role: .cancel) {}
            } message: {
                Text("仅删除此 iPhone 上 AirSIM 内的短信记录，不删除安卓系统短信，无法恢复。")
            }
            .confirmationDialog("删除短信记录？", isPresented: $state.showingDeleteConfirmation, titleVisibility: .visible) {
                Button("删除", role: .destructive) {
                    model.deleteMessages(ids: state.pendingDeletion)
                    state.selectedConversations = []
                    state.editMode = .inactive
                    state.pendingDeletion = []
                }
                Button("取消", role: .cancel) { state.pendingDeletion = [] }
            } message: {
                Text("仅删除此 iPhone 上的所选记录，不删除安卓系统短信。新收到的短信不受影响。")
            }
        }
    }

    private func conversationSelectionToolbar(
        _ conversations: [(key: SMSConversationKey, messages: [SMSMessage])]
    ) -> some ToolbarContent {
        let keys = state.selectedConversations
        let visible = Set(conversations.lazy.flatMap(\.messages).map(\.id))
        let selected = keys.isEmpty ? nil : Set(conversations.lazy.filter { keys.contains($0.key) }
            .flatMap(\.messages).map(\.id))
        let targets = InboxSelectionTargets(visible: visible, selected: selected, unread: model.unreadMessageIDs)
        return InboxSelectionToolbar(targets: targets, readIdentifier: "sms.markSelectionRead",
                                     deleteIdentifier: "sms.deleteSelection") { ids in
            model.markMessagesRead(model.messages.filter { ids.contains($0.id) })
            guard model.unreadMessageIDs.isDisjoint(with: ids) else { return }
            state.selectedConversations = []
            state.editMode = .inactive
        } delete: { ids in
            state.requestDelete(ids)
        }
    }

    private struct MessageConversationRow: View {
        @EnvironmentObject private var model: AppModel
        @EnvironmentObject private var contacts: ContactStore
        let sender: String
        let messages: [SMSMessage]
        let searchQuery: String

        private var previewMessage: SMSMessage? {
            messages.last(where: { SMSConversationSearch.contains($0.content, query: searchQuery) }) ?? messages.last
        }

        private var contact: ContactStore.Contact? {
            contacts.contact(for: sender)
        }

        private var displayName: String {
            contact?.name ?? contacts.displayName(for: sender)
        }

        private var unreadCount: Int {
            messages.filter { model.unreadMessageIDs.contains($0.id) }.count
        }

        private func deliveryLabel(for message: SMSMessage) -> String {
            SMSConversationPresentation.deliveryLabel(
                message, english: L10n.effectiveLanguage == .en,
                metadata: SMSDeliveryMetadata(carrierName: message.simCarrier, number: message.simNumber,
                    deviceName: message.sourceAgentID.flatMap { model.smsDeviceName(for: $0) })
            )
        }

        var body: some View {
            HStack(spacing: PhoneListMetrics.avatarSpacing) {
                InitialAvatar(
                    name: displayName,
                    photoData: contact?.photoData,
                    fallbackContent: contact == nil
                        ? .person
                        : RecentAvatarPolicy.content(contactName: contact?.name),
                    size: PhoneListMetrics.avatarSize
                )
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(displayName)
                            .font(.body.weight(.semibold))
                            .lineLimit(1)
                        if unreadCount > 0 {
                            Text(unreadCount > 99 ? "99+" : String(unreadCount))
                                .font(.caption2.weight(.bold).monospacedDigit())
                                .foregroundStyle(.white)
                                .padding(.horizontal, 6)
                                .frame(minWidth: 20, minHeight: 20)
                                .background(Color(uiColor: .systemBlue), in: Capsule())
                                .fixedSize()
                                .accessibilityLabel(String(format: L10n.t("%d 条未读短信"), unreadCount))
                                .accessibilityIdentifier("smsConversation.unread.\(sender)")
                        }
                    }
                    Text(previewMessage?.content ?? "")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    if let latest = previewMessage {
                        Text(deliveryLabel(for: latest))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if let message = previewMessage {
                    VStack(alignment: .trailing, spacing: 3) {
                        Text(message.timestamp, format: .dateTime.month(.abbreviated).day())
                            .font(.subheadline)
                        Text(message.timestamp, style: .time)
                            .font(.caption2)
                    }
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .frame(width: PhoneListMetrics.timeColumnWidth, alignment: .trailing)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text(message.timestamp, format: .dateTime.year().month().day().hour().minute()))
                }
            }
            .frame(minHeight: PhoneListMetrics.rowHeight)
        }
    }
}

@MainActor
final class SMSComposeDraft: ObservableObject, Identifiable {
    @Published var recipient: String
    @Published var text = ""
    @Published private(set) var line: SMSReplyLine?
    @Published private(set) var sending = false
    // Older devices can send via Android's default without advertising accounts.
    @Published private var defaultDevice: String?

    init(recipient: String = "") { self.recipient = recipient }

    func choose(_ slot: AndroidSIMSlot, agentID: String, using model: AppModel) {
        line = slot.smsLine(agentID: agentID)
        defaultDevice = nil
        model.selectSMSSlot(slot.id, for: agentID, recipient: recipient)
    }

    func captureLine(using model: AppModel) {
        guard line == nil, defaultDevice == nil, !text.isEmpty,
              let id = model.smsDeviceID else { return }
        let selected = model.selectedSMSSlotID(for: id, recipient: recipient)
        if let slot = model.smsSIMSlots(for: id).first(where: { $0.id == selected }) {
            line = slot.smsLine(agentID: id)
        } else {
            defaultDevice = id
        }
    }

    func needsSelection(using model: AppModel) -> Bool {
        if let line {
            guard model.smsDeviceID == line.agentID else { return true }
            return line.matchingSlot(in: model.smsSIMSlots(for: line.agentID)) == nil
        }
        if let defaultDevice {
            return defaultDevice != model.smsDeviceID || !model.smsSIMSlots(for: defaultDevice).isEmpty
        }
        return false
    }

    func send(using model: AppModel) async -> Bool {
        guard !sending else { return false }
        captureLine(using: model)
        guard !needsSelection(using: model) else { return false }
        let target = recipient
        let body = text
        sending = true
        defer { sending = false }
        // Reuse the reply path's live transport validation without changing
        // how replies to a non-current device are routed.
        let sent = await model.sendSMS(to: target, content: body, replyLine: line)
        return sent && recipient == target && text == body
    }
}

private struct SMSAccountPicker: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var draft: SMSComposeDraft

    var body: some View {
        let invalid = draft.needsSelection(using: model)
        let slots = model.smsDeviceID.map { model.smsSIMSlots(for: $0) } ?? []
        if let agentID = model.smsDeviceID, !slots.isEmpty {
            let selected = invalid ? nil : (draft.line?.accountID ?? model.selectedSMSSlotID(for: agentID, recipient: draft.recipient))
            let title = slots.first(where: { $0.id == selected })?.label ?? "请选择发送卡"
            CompactSIMPicker(slots: slots, selectedID: selected, select: { slot in
                draft.choose(slot, agentID: agentID, using: model)
            }) {
                HStack(spacing: 4) {
                    Text(title).lineLimit(1)
                    if slots.count > 1 || invalid { Image(systemName: "chevron.down").font(.caption2.weight(.semibold)) }
                }
                .font(.caption)
            }
            .disabled(slots.count < 2 && !invalid)
            .accessibilityLabel("发送线路，\(title)")
            .accessibilityIdentifier("sms.simSelector")
        } else if invalid {
            Text("发送卡已变化，请重新选择").font(.caption)
        } else if model.smsDeviceID != nil {
            Label("安卓默认短信卡", systemImage: "simcard").font(.caption).foregroundStyle(.secondary)
        }
    }
}

// RootView keeps only the current conversation across navigation and size changes.
final class SMSReplyDraft: ObservableObject, Identifiable {
    @Published var conversation: SMSConversationKey
    @Published var chosenLine: SMSReplyLine?
    @Published var text = ""
    @Published var sending = false

    init(conversation: SMSConversationKey) { self.conversation = conversation }
}

struct MessageThreadView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.inAppCallOverlayVisible) private var callOverlayVisible
    @State private var showingConversationInfo = false
    @State private var isVisible = false
    // Keep the draft when a later modem delivery corrects a MIUI preview.
    @ObservedObject var draft: SMSReplyDraft
    private var conversation: SMSConversationKey { draft.conversation }
    private var sender: String { conversation.sender }
    var usesSystemBack = true
    var returnMotion: SMSReturnMotion? = nil
    let onBack: () -> Void
    @ScaledMetric(relativeTo: .headline) private var headerClearance: CGFloat = 58
    private static let avatarSize: CGFloat = 60
    @State private var bottomOverlayHeight: CGFloat = 64
    @StateObject private var scrollEdges = SMSScrollEdgeSource()
    @State private var feedbackClock = Date()
    @State private var pendingDeletion: Set<String> = []
    @State private var showingDeleteConfirmation = false
    @State private var selection = SMSMessageSelection()
    @FocusState private var composerFocused: Bool

    private var dateLocale: Locale {
        let language = settings.language == .system ? L10n.effectiveLanguage : settings.language
        var components = Locale.Components(locale: .autoupdatingCurrent)
        components.languageComponents.languageCode = language == .zh ? "zh" : "en"
        components.languageComponents.script = language == .zh ? "Hans" : nil
        return Locale(components: components)
    }

    private var messages: [SMSMessage] {
        model.messages
            .filter { $0.conversationKey == conversation }
            .sorted { $0.timestamp < $1.timestamp }
    }


    private var trimmedReply: String {
        draft.text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var replyAgentID: String? {
        conversation.agentID ?? model.currentAndroidAgent?.id ?? AndroidAgentBindingPreference.selected()
    }

    private var replySlots: [AndroidSIMSlot] {
        replyAgentID.map { model.smsSIMSlots(for: $0) } ?? []
    }

    private var replyLine: SMSReplyLine? {
        guard let agentID = replyAgentID else { return nil }
        let lines = replySlots.map { $0.smsLine(agentID: agentID) }
        if let chosenLine = draft.chosenLine {
            return lines.contains(chosenLine) ? chosenLine : nil
        }
        guard let latest = messages.last else { return nil }
        return SMSReplyLine.suggested(for: latest, candidates: lines)
    }

    private var replyFeedback: SMSSubmissionFeedback? {
        model.smsSubmissionFeedback(for: sender, agentID: replyAgentID, at: feedbackClock)
    }

    @ViewBuilder private var replyPicker: some View {
        if let agentID = replyAgentID {
            let slots = replySlots
            if let device = model.smsDeviceName(for: agentID) {
                LabeledContent("设备", value: device)
            }
            if slots.isEmpty {
                Text("请连接原设备并刷新 SIM 卡后再回复").foregroundStyle(.secondary)
            } else {
                let selected = replyLine
                CompactSIMPicker(slots: slots, selectedID: selected?.accountID, select: { slot in
                    draft.chosenLine = slot.smsLine(agentID: agentID)
                }) {
                    Label(slots.first(where: { $0.id == selected?.accountID })?.displayName ?? "请选择发送卡",
                          systemImage: "simcard")
                }
                .accessibilityIdentifier("sms.simSelector")
                .disabled(draft.sending)
            }
        } else {
            Text("请先选择发送设备").foregroundStyle(.secondary)
        }
    }

    private var replyBar: some View {
        VStack(spacing: 6) {
            if let line = replyLine {
                Button { showingConversationInfo = true } label: {
                    Label([model.smsDeviceName(for: line.agentID), line.slot, line.number]
                        .compactMap { $0 }.joined(separator: " · "), systemImage: "simcard")
                        .lineLimit(1).truncationMode(.middle)
                }
                .font(.caption).foregroundStyle(.secondary)
            } else {
                Button("选择回复线路") { showingConversationInfo = true }.font(.caption)
            }
            if let feedback = replyFeedback {
                SMSSubmissionFeedbackLabel(feedback: feedback, date: feedbackClock)
            }
            replyInputBar
        }
        .modifier(SMSProtectionClock(deadline: replyFeedback?.retryAfter, date: $feedbackClock))
    }

    private var replyInputBar: some View {
        HStack(alignment: .bottom, spacing: 12) {
            Menu {
                Button { showingConversationInfo = true } label: {
                    Label("发送线路与联系人", systemImage: "simcard")
                }
                Button {
                    if let text = UIPasteboard.general.string { draft.text += text }
                    composerFocused = true
                } label: {
                    Label("粘贴", systemImage: "doc.on.clipboard")
                }
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 25, weight: .regular))
                    .foregroundStyle(.primary)
                    .frame(width: 44, height: 44)
                    .smsComposerGlass()
            }
            .tint(.primary)
            .accessibilityLabel("短信操作")
            .accessibilityIdentifier("sms.actions")

            HStack(alignment: .bottom, spacing: 0) {
                TextField(L10n.t("信息 · 短信"), text: $draft.text, axis: .vertical)
                    .accessibilityIdentifier("sms.reply")
                    .focused($composerFocused)
                    .textFieldStyle(.plain)
                    .font(.body)
                    .lineLimit(1...5)
                    .padding(.leading, 16)
                    .padding(.vertical, 11)
                if !trimmedReply.isEmpty {
                    Button(action: sendReply) {
                        Group {
                            if draft.sending { ProgressView().tint(.white) }
                            else { Image(systemName: "arrow.up") }
                        }
                            .font(.system(size: 17, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 30, height: 30)
                            .background(.green, in: Circle())
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L10n.t(draft.sending ? "正在发送" : "发送"))
                    .disabled(draft.sending || (replyFeedback?.remainingSeconds(at: feedbackClock) ?? 0) > 0)
                    .opacity((replyFeedback?.remainingSeconds(at: feedbackClock) ?? 0) > 0 ? 0.4 : 1)
                } else {
                    // SMS has no audio-message transport. This opens the system
                    // keyboard, where the user can also use system dictation.
                    Button { composerFocused = true } label: {
                        Image(systemName: "waveform")
                            .font(.system(size: 20, weight: .medium))
                            .foregroundStyle(.tertiary)
                            .frame(width: 44, height: 44)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("打开短信输入键盘")
                }
            }
            .padding(.trailing, 4)
            .smsComposerGlass()
        }
        .padding(.horizontal, 20)
        .padding(.top, 8)
        .padding(.bottom, 6)
    }

    private var conversationHeader: some View {
        VStack(spacing: 1) {
            conversationAvatar.accessibilityHidden(true)
            Button { showingConversationInfo = true } label: {
                HStack(spacing: 5) {
                    Text(model.contacts.displayName(for: sender))
                        .font(.headline)
                        .lineLimit(1).minimumScaleFactor(0.8)
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                }
                .foregroundStyle(.primary)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .smsComposerGlass()
            }
            .buttonStyle(.plain)
            .accessibilityLabel("联系人与发送线路，\(model.contacts.displayName(for: sender))")
            .accessibilityIdentifier("sms.conversationInfo")
        }
        .frame(maxWidth: 280)
    }

    @ViewBuilder
    private var conversationAvatar: some View {
        if let contact = model.contacts.contact(for: sender) {
            InitialAvatar(name: contact.name, photoData: contact.photoData, size: Self.avatarSize)
        } else {
            Circle()
                .fill(LinearGradient(colors: [Color(red: 0.36, green: 0.34, blue: 0.45),
                                               Color(red: 0.28, green: 0.25, blue: 0.38)],
                                     startPoint: .top, endPoint: .bottom))
                .overlay {
                    Image(systemName: "person.fill")
                        .font(.system(size: 50))
                        .foregroundStyle(.white)
                        .offset(y: 7)
                }
                .frame(width: Self.avatarSize, height: Self.avatarSize)
                .clipShape(Circle())
        }
    }

    private var conversationInfo: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("联系人", value: model.contacts.displayName(for: sender))
                    LabeledContent("号码", value: sender)
                        .textSelection(.enabled)
                }
                Section("发送线路") { replyPicker }
            }
            .navigationTitle("联系人与发送线路")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { showingConversationInfo = false }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private func sendReply() {
        let body = trimmedReply
        guard !body.isEmpty, !draft.sending,
              (replyFeedback?.remainingSeconds(at: Date()) ?? 0) == 0 else { return }
        guard let line = replyLine else {
            showingConversationInfo = true
            return
        }
        let submitted = draft.text
        let recipient = sender
        draft.sending = true
        Task {
            let sent = await model.sendSMS(to: recipient, content: body, replyLine: line)
            if sent {
                if draft.text == submitted { draft.text = "" }
                draft.conversation = line.conversation(with: recipient)
                draft.chosenLine = nil
            }
            draft.sending = false
        }
    }

    var body: some View {
        conversationChrome(timeline)
        .overlay(alignment: .top) {
            // Align the avatar with the native back control without fitting it into the toolbar.
            conversationHeader.padding(.top, -40)
        }
        .sheet(isPresented: $showingConversationInfo) { conversationInfo }

        .onChange(of: messages) { [previous = messages.last] rows in
            selection.reconcile(with: rows)
            if rows.isEmpty, let previous, let corrected = model.correctedSMSConversation(for: previous) {
                draft.conversation = corrected
                draft.chosenLine = nil
            } else {
                acknowledgeVisibleMessages()
            }
        }
        .onDisappear { isVisible = false }
        .onChange(of: scenePhase) { _ in acknowledgeVisibleMessages() }
        .onChange(of: callOverlayVisible) { visible in
            if visible { composerFocused = false }
            acknowledgeVisibleMessages()
        }
        .navigationBarBackButtonHidden(!usesSystemBack)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .toolbar {
            if !usesSystemBack {
                ToolbarItem(placement: .topBarLeading) { backButton }
            }
            if selection.isSelecting {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(L10n.t("取消选择")) { selection.cancel(); composerFocused = false }
                }
            }
        }
        .confirmationDialog(
            String(format: L10n.t("删除所选 %d 条短信？"), pendingDeletion.count),
            isPresented: $showingDeleteConfirmation,
            titleVisibility: .visible
        ) {
            Button(L10n.t("删除"), role: .destructive) {
                let ids = pendingDeletion
                model.deleteMessages(ids: ids)
                // Persistence failure leaves the records and selection intact.
                if !model.messages.contains(where: { ids.contains($0.id) }) {
                    selection.cancel()
                }
                pendingDeletion = []
            }
            Button(L10n.t("取消"), role: .cancel) { pendingDeletion = [] }
        } message: { Text(L10n.t("仅删除此 iPhone 上 AirSIM 内的记录，不删除安卓系统短信。")) }
    }

    private func closeConversation() {
        composerFocused = false
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.28)) { onBack() }
    }

    private var backButton: some View {
        Button(action: closeConversation) {
            HStack(spacing: 7) {
                Image(systemName: "chevron.left")
                    .font(.system(size: 22, weight: .medium))
                if !model.unreadMessageIDs.isEmpty {
                    Text(model.unreadMessageIDs.count.formatted())
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .foregroundStyle(Color.black.opacity(0.65))
                        .background(.white, in: Capsule())
                }
            }
            .foregroundStyle(.primary)
            .frame(minWidth: 44, minHeight: 44)
        }
        .buttonStyle(.automatic)
        .accessibilityLabel("返回短信")
        .accessibilityIdentifier("sms.back")
        .fixedSize(horizontal: true, vertical: false)
    }


    private var timeline: some View {
            SMSConversationTimelineView(
                messages: messages,
                selection: selection,
                locale: dateLocale,
                topOverlayHeight: headerClearance,
                bottomOverlayHeight: bottomOverlayHeight + 8,
                scrollEdges: scrollEdges,
                onBeginSelection: { id in
                    composerFocused = false
                    selection.begin(with: id)
                },
                onToggleSelection: { selection.toggle($0) },
                onBeginTextSelection: { composerFocused = false },
                onDidAppear: {
                    isVisible = true
                    acknowledgeVisibleMessages()
                }
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(uiColor: .systemBackground))
    }

    private var composer: some View {
        VStack(spacing: 0) {
            if selection.isSelecting { selectionBar } else { replyBar }
        }
    }

    @ViewBuilder
    private func conversationChrome<Content: View>(_ content: Content) -> some View {
        if #available(iOS 26.0, *) {
            // Extend only the scrolling surface beneath system bars. Keep the
            // overlay controls in the safe area and continue avoiding keyboards.
            // Otherwise UIKit clips its edge effect at the navigation bar seam.
            GeometryReader { _ in
                content.ignoresSafeArea(.container, edges: .vertical)
            }
                .overlay(alignment: .bottom) {
                    SMSNativeEdgeContainer(source: scrollEdges, edge: .bottom,
                        returnMotion: returnMotion,
                        content: composer.environmentObject(model).environmentObject(settings))
                        .background(GeometryReader { geometry in
                            Color.clear.preference(key: SMSComposerHeightKey.self, value: geometry.size.height)
                        })
                }
                .onPreferenceChange(SMSComposerHeightKey.self) { height in
                    if height > 0, abs(bottomOverlayHeight - height) > 0.5 {
                        var transaction = Transaction()
                        transaction.disablesAnimations = true
                        withTransaction(transaction) { bottomOverlayHeight = height }
                    }
                }
                .scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
        } else {
            content
                .overlay(alignment: .bottom) {
                    composer
                        .background {
                            SMSScrollEdgeBlur(edge: .bottom)
                                .padding(.top, -32)
                                .ignoresSafeArea(edges: .bottom)
                                .allowsHitTesting(false)
                        }
                        .background(GeometryReader { geometry in
                            Color.clear.preference(key: SMSComposerHeightKey.self, value: geometry.size.height)
                        })
                }
                .onPreferenceChange(SMSComposerHeightKey.self) { height in
                    if height > 0, abs(bottomOverlayHeight - height) > 0.5 {
                        var transaction = Transaction()
                        transaction.disablesAnimations = true
                        withTransaction(transaction) { bottomOverlayHeight = height }
                    }
                }
        }
    }

    private func acknowledgeVisibleMessages() {
        guard isVisible, scenePhase == .active, !callOverlayVisible else { return }
        model.markMessagesRead(messages)
    }

    private var selectionBar: some View {
        HStack {
            Button(role: .destructive) {
                pendingDeletion = selection.selectedIDs
                showingDeleteConfirmation = true
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 22))
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel(L10n.t("删除所选短信"))
            .buttonStyle(.plain)
            .foregroundStyle(.primary)
            .phoneGlassSurface(cornerRadius: 22, interactive: true)
            .disabled(selection.selectedIDs.isEmpty)
            Spacer()
            Text(String(format: L10n.t("已选 %d 条"), selection.selectedIDs.count))
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .accessibilityAddTraits(.updatesFrequently)
            Spacer()
            SMSMessageShareButton(texts: selection.selectedMessages(in: messages).map(\.content))
                .frame(width: 44, height: 44)
                .phoneGlassSurface(cornerRadius: 22, interactive: true)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }
}

/// Anchor iPad's native activity popover to the tapped sharing button.
private struct SMSMessageShareButton: UIViewRepresentable {
    let texts: [String]

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UIButton {
        let button = UIButton(type: .system)
        button.setImage(UIImage(systemName: "square.and.arrow.up"), for: .normal)
        button.setPreferredSymbolConfiguration(
            UIImage.SymbolConfiguration(pointSize: 22), forImageIn: .normal
        )
        button.tintColor = .label
        button.addAction(UIAction { [weak button, weak coordinator = context.coordinator] _ in
            guard let button else { return }
            coordinator?.share(from: button)
        }, for: .touchUpInside)
        return button
    }

    func updateUIView(_ button: UIButton, context: Context) {
        context.coordinator.texts = texts
        button.isEnabled = !texts.isEmpty
        button.accessibilityLabel = L10n.t("共享所选短信")
    }

    final class Coordinator {
        var texts: [String] = []

        func share(from button: UIButton) {
            guard !texts.isEmpty else { return }
            var responder: UIResponder? = button
            while let current = responder {
                if let presenter = current as? UIViewController {
                    guard presenter.presentedViewController == nil else { return }
                    let title = texts.count == 1 ? L10n.t("1 条短信")
                        : String(format: L10n.t("%d 条短信"), texts.count)
                    let activity = UIActivityViewController(
                        activityItems: texts.map { SMSMessageShareItem(text: $0, title: title) },
                        applicationActivities: nil
                    )
                    if let popover = activity.popoverPresentationController {
                        popover.sourceView = button
                        popover.sourceRect = button.bounds
                    }
                    presenter.present(activity, animated: true)
                    return
                }
                responder = current.next
            }
        }
    }
}

private final class SMSMessageShareItem: NSObject, UIActivityItemSource {
    private let text: String
    private let title: String

    init(text: String, title: String) {
        self.text = text
        self.title = title
    }

    func activityViewControllerPlaceholderItem(_ activityViewController: UIActivityViewController) -> Any { text }

    func activityViewController(_ activityViewController: UIActivityViewController,
                                itemForActivityType activityType: UIActivity.ActivityType?) -> Any? { text }

    func activityViewController(_ activityViewController: UIActivityViewController,
                                dataTypeIdentifierForActivityType activityType: UIActivity.ActivityType?) -> String {
        UTType.plainText.identifier
    }

    func activityViewControllerLinkMetadata(_ activityViewController: UIActivityViewController) -> LPLinkMetadata? {
        let metadata = LPLinkMetadata()
        metadata.title = title
        return metadata
    }
}

struct MessageComposer: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var model: AppModel
    @ObservedObject var draft: SMSComposeDraft
    @State private var feedbackClock = Date()
    @State private var showingContacts = false

    private var recipient: String { draft.recipient }

    private var matchedContact: ContactStore.Contact? {
        model.contacts.contact(for: recipient)
    }

    private var suggestions: [ContactStore.Contact] {
        let query = recipient.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty, matchedContact == nil else { return [] }
        return Array(model.contacts.contacts.filter { contact in
            contact.name.localizedCaseInsensitiveContains(query)
                || contact.phones.contains {
                    $0.localizedCaseInsensitiveContains(query) || $0.hasSuffix(query)
                }
        }.prefix(5))
    }

    private var feedback: SMSSubmissionFeedback? {
        model.smsSubmissionFeedback(for: recipient, at: feedbackClock)
    }

    private var canSend: Bool {
        !recipient.trimmingCharacters(in: .whitespaces).isEmpty
            && !draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !draft.sending && !draft.needsSelection(using: model)
            && (feedback?.remainingSeconds(at: feedbackClock) ?? 0) == 0
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                recipientBar
                HStack(spacing: 8) {
                    Text("发件线路：").font(.subheadline).foregroundStyle(.secondary)
                    SMSAccountPicker(draft: draft).disabled(draft.sending)
                    Spacer()
                }
                .padding(.horizontal, 16).padding(.vertical, 8)

                if !suggestions.isEmpty {
                    Divider()
                    contactSuggestions
                }

                Divider()
                Spacer(minLength: 0)
                Divider()
                if let feedback {
                    SMSSubmissionFeedbackLabel(feedback: feedback, date: feedbackClock)
                }
                messageInputBar
            }
            .background(PhoneBackdrop())
            .navigationTitle(L10n.t("新信息"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.t("取消")) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.t("发送"), action: sendNow)
                        .disabled(!canSend)
                }
            }
            .modifier(SMSProtectionClock(deadline: feedback?.retryAfter, date: $feedbackClock))
            .onChange(of: draft.text) { _ in draft.captureLine(using: model) }
            .task { await model.contacts.loadIfAuthorized(force: true) }
            .sheet(isPresented: $showingContacts) {
                MessageContactPicker { phone in
                    draft.recipient = phone
                    showingContacts = false
                }
                .environmentObject(model)
            }
        }
    }

    private var recipientBar: some View {
        HStack(spacing: 9) {
            Button {
                showingContacts = true
            } label: {
                Image(systemName: "plus.circle.fill")
                    .font(.title2)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L10n.t("从通讯录选择"))

            Text(L10n.t("收件人："))
                .foregroundStyle(.secondary)

            TextField(L10n.t("输入号码或姓名"), text: $draft.recipient)
                .accessibilityIdentifier("sms.recipient")
                .textFieldStyle(.plain)
                .keyboardType(.phonePad)
                .textContentType(.telephoneNumber)

            if let contact = matchedContact {
                HStack(spacing: 6) {
                    InitialAvatar(name: contact.name, photoData: contact.photoData, size: 28)
                    Text(contact.name)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                .frame(maxWidth: 130, alignment: .trailing)
                .accessibilityElement(children: .combine)
                .accessibilityLabel("已识别联系人：\(contact.name)")
            }
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 52)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
    }

    private var contactSuggestions: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(suggestions) { contact in
                    Button {
                        draft.recipient = contact.phones.first ?? recipient
                    } label: {
                        HStack(spacing: 7) {
                            InitialAvatar(name: contact.name, photoData: contact.photoData, size: 28)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(contact.name)
                                    .font(.footnote.weight(.semibold))
                                    .foregroundStyle(.primary)
                                Text(contact.phones.first ?? "")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(
                            Color(uiColor: .secondarySystemGroupedBackground),
                            in: Capsule()
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
    }

    private var messageInputBar: some View {
        VStack(spacing: 5) {
            HStack(alignment: .bottom, spacing: 9) {
                TextField(L10n.t("短信内容"), text: $draft.text, axis: .vertical)
                    .accessibilityIdentifier("sms.body")
                    .textFieldStyle(.plain)
                    .lineLimit(1...5)
                    .padding(.horizontal, 13)
                    .padding(.vertical, 9)
                    .background(
                        Color(uiColor: .secondarySystemGroupedBackground),
                        in: RoundedRectangle(cornerRadius: 18, style: .continuous)
                    )

                Button(action: sendNow) {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 36, height: 36)
                        .background(
                            canSend ? Color.blue : Color.secondary.opacity(0.4),
                            in: Circle()
                        )
                }
                .buttonStyle(.plain)
                .disabled(!canSend)
                .accessibilityLabel(L10n.t("发送"))
            }

            Text(L10n.t("短信将通过 4G 模块发送"))
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Color(uiColor: .systemBackground))
    }

    private func sendNow() {
        guard canSend else { return }
        Task {
            if await draft.send(using: model) { dismiss() }
        }
    }
}

private struct MessageContactPicker: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var model: AppModel
    @State private var search = ""
    let onSelect: (String) -> Void

    private var filteredContacts: [ContactStore.Contact] {
        let query = search.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return model.contacts.contacts }
        return model.contacts.contacts.filter { contact in
            contact.name.localizedCaseInsensitiveContains(query)
                || contact.phones.contains { $0.localizedCaseInsensitiveContains(query) }
        }
    }

    var body: some View {
        NavigationStack {
            Group {
                if !model.contacts.isAuthorized {
                    EmptyStateView(
                        title: L10n.t("授权访问通讯录"),
                        systemImage: "person.crop.circle.badge.questionmark",
                        actionTitle: L10n.t("授权访问通讯录")
                    ) {
                        Task { await model.contacts.requestAccessAndLoad() }
                    }
                } else if filteredContacts.isEmpty {
                    EmptyStateView(title: L10n.t("通讯录为空"), systemImage: "person.2")
                } else {
                    List(filteredContacts) { contact in
                        ForEach(contact.phones, id: \.self) { phone in
                            Button {
                                onSelect(phone)
                                dismiss()
                            } label: {
                                HStack(spacing: 12) {
                                    InitialAvatar(name: contact.name, photoData: contact.photoData)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(contact.name)
                                            .font(.body.weight(.semibold))
                                            .foregroundStyle(.primary)
                                        Text(phone)
                                            .font(.subheadline)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Image(systemName: "chevron.right")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.tertiary)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .listStyle(.plain)
                }
            }
            .navigationTitle(L10n.t("选择联系人"))
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $search, prompt: L10n.t("搜索姓名或号码"))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.t("取消")) { dismiss() }
                }
            }
            .task { await model.contacts.loadIfAuthorized(force: true) }
            .safeAreaInset(edge: .top, spacing: 0) {
                if model.contacts.isLimitedAccess {
                    Button {
                        if let url = URL(string: UIApplication.openSettingsURLString) {
                            UIApplication.shared.open(url)
                        }
                    } label: {
                        Label("通讯录为受限访问，只显示已授权联系人；点此选择更多联系人", systemImage: "person.crop.circle.badge.exclamationmark")
                            .font(.footnote)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(12)
                            .background(.thinMaterial)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}

// MARK: - 通讯录

struct ContactsView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.openURL) private var openURL
    let onCall: (String) -> Void
    let onMessage: (String) -> Void
    @State private var search = ""

    private var filtered: [ContactStore.Contact] {
        guard !search.isEmpty else { return model.contacts.contacts }
        return model.contacts.contacts.filter {
            $0.name.localizedCaseInsensitiveContains(search) || $0.phones.contains { $0.contains(search) }
        }
    }

    var body: some View {
        NavigationStack {
            Group {
                if !model.contacts.isAuthorized {
                    EmptyStateView(
                        title: model.contacts.authorizationState == .denied
                            ? "通讯录权限已关闭"
                            : L10n.t("授权访问通讯录"),
                        systemImage: "person.crop.circle.badge.questionmark",
                        actionTitle: model.contacts.authorizationState == .denied
                            ? "前往系统设置"
                            : L10n.t("授权访问通讯录")
                    ) {
                        if model.contacts.authorizationState == .denied {
                            openURL(URL(string: UIApplication.openSettingsURLString)!)
                        } else {
                            Task { await model.contacts.requestAccessAndLoad() }
                        }
                    }
                } else if filtered.isEmpty {
                    EmptyStateView(title: L10n.t("通讯录为空"), systemImage: "person.2")
                } else {
                    List(filtered) { contact in
                        NavigationLink {
                            ContactDetailView(contact: contact, onCall: onCall, onMessage: onMessage)
                        } label: {
                            HStack(spacing: PhoneListMetrics.avatarSpacing) {
                                InitialAvatar(
                                    name: contact.name,
                                    photoData: contact.photoData,
                                    fallbackContent: RecentAvatarPolicy.content(contactName: contact.name),
                                    size: PhoneListMetrics.avatarSize
                                )
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(contact.name)
                                        .font(.body.weight(.semibold))
                                        .lineLimit(1)
                                    Text(contact.phones.first ?? "")
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .frame(minHeight: PhoneListMetrics.rowHeight)
                        }
                        .listRowBackground(Color.clear)
                        .listRowInsets(.init(
                            top: 0,
                            leading: PhoneListMetrics.horizontalInset,
                            bottom: 0,
                            trailing: PhoneListMetrics.horizontalInset
                        ))
                        .alignmentGuide(.listRowSeparatorLeading) { _ in
                            PhoneListMetrics.separatorLeading
                        }
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                    .environment(\.defaultMinListRowHeight, PhoneListMetrics.rowHeight)

                }
            }
            .background(PhoneBackdrop())
            .navigationTitle("\(L10n.t("通讯录")) · \(model.contacts.contacts.count)")
            .searchable(
                text: $search,
                placement: .navigationBarDrawer(displayMode: .always),
                prompt: L10n.t("搜索姓名或号码")
            )
            .refreshable { await model.contacts.requestAccessAndLoad() }
            .task { await model.contacts.loadIfAuthorized(force: true) }
            .safeAreaInset(edge: .top, spacing: 0) {
                if model.contacts.isLimitedAccess {
                    Button {
                        if let url = URL(string: UIApplication.openSettingsURLString) {
                            UIApplication.shared.open(url)
                        }
                    } label: {
                        Label("通讯录为受限访问，只显示已授权联系人；点此选择更多联系人", systemImage: "person.crop.circle.badge.exclamationmark")
                            .font(.footnote)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(12)
                            .background(.thinMaterial)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}

private extension View {
    /// iOS 26 起短信输入框使用原生 Liquid Glass；旧系统回退为系统填充色。
    @ViewBuilder
    func smsComposerGlass() -> some View {
        if #available(iOS 26.0, *) {
            glassEffect(.regular, in: Capsule(style: .continuous))
        } else {
            background(
                Capsule(style: .continuous).fill(Color(uiColor: .secondarySystemBackground))
            )
            .overlay(
                Capsule(style: .continuous)
                    .strokeBorder(Color(uiColor: .separator).opacity(0.45), lineWidth: 0.5)
            )
        }
    }

    @ViewBuilder
    func dialKeySurface() -> some View {
        if #available(iOS 26.0, *) {
            glassEffect(.regular.interactive(), in: Circle())
        } else {
            background(Color(uiColor: .tertiarySystemFill), in: Circle())
        }
    }
}

private struct ContactDetailView: View {
    let contact: ContactStore.Contact
    let onCall: (String) -> Void
    let onMessage: (String) -> Void

    var body: some View {
        List {
            Section {
                HStack {
                    Spacer()
                    VStack(spacing: 10) {
                        InitialAvatar(name: contact.name, photoData: contact.photoData, size: 82)
                        Text(contact.name).font(.title2.weight(.semibold))
                    }
                    Spacer()
                }
                .listRowBackground(Color.clear)
            }
            Section {
                ForEach(contact.phones, id: \.self) { phone in
                    HStack {
                        Text(phone)
                            .font(.body.monospacedDigit())
                        Spacer()
                        HStack(spacing: 12) {
                            Button { onMessage(phone) } label: {
                                Image(systemName: "message.fill")
                                    .foregroundStyle(.blue)
                                    .frame(width: 42, height: 42)
                                    .background(Color.blue.opacity(0.12), in: Circle())
                            }
                            .buttonStyle(.borderless)
                            .accessibilityLabel(L10n.t("发短信"))

                            Button { onCall(phone) } label: {
                                Image(systemName: "phone.fill")
                                    .foregroundStyle(.green)
                                    .frame(width: 42, height: 42)
                                    .background(Color.green.opacity(0.12), in: Circle())
                            }
                            .buttonStyle(.borderless)
                            .accessibilityLabel(L10n.t("拨号"))
                        }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(contact.name)
        .navigationBarTitleDisplayMode(.inline)
    }
}

enum AvatarFallbackContent: Equatable {
    case person
    case initial(String)
}

enum RecentAvatarPolicy {
    static func content(contactName: String?) -> AvatarFallbackContent {
        let trimmed = contactName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard let first = trimmed.first else { return .person }
        return .initial(String(first))
    }
}

struct InitialAvatar: View {
    let name: String
    var photoData: Data? = nil
    var fallbackContent: AvatarFallbackContent? = nil
    var size: CGFloat = 44

    private var resolvedFallback: AvatarFallbackContent {
        fallbackContent
            ?? .initial(String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(1)))
    }

    var body: some View {
        Group {
            if let photoData, let image = UIImage(data: photoData) {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                avatarFallback
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
    }

    private var avatarFallback: some View {
        Circle()
            .fill(
                LinearGradient(
                    colors: fallbackColors,
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )
            .overlay {
                switch resolvedFallback {
                case .person:
                    Image(systemName: "person.fill")
                        .font(.system(size: size * 0.52, weight: .semibold))
                        .foregroundStyle(.white)
                        .offset(y: size * 0.08)
                case let .initial(initial):
                    Text(initial)
                        .font(.system(size: size * 0.46, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                        .shadow(color: Color.indigo.opacity(0.55), radius: 1.4, x: 0, y: 1.2)
                        .overlay {
                            Text(initial)
                                .font(.system(size: size * 0.46, weight: .bold, design: .rounded))
                                .foregroundStyle(.white.opacity(0.28))
                                .offset(y: -0.8)
                        }
                }
            }
            .overlay {
                Circle().stroke(
                    LinearGradient(
                        colors: [.white.opacity(0.5), .white.opacity(0.06)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 1
                )
            }
            .shadow(color: fallbackColors.last?.opacity(0.22) ?? .clear, radius: 3, y: 2)
    }

    private var fallbackColors: [Color] {
        switch resolvedFallback {
        case .person:
            return [
                Color(red: 0.64, green: 0.76, blue: 0.91),
                Color(red: 0.43, green: 0.48, blue: 0.78),
            ]
        case .initial:
            return [
                Color(red: 0.66, green: 0.78, blue: 0.92),
                Color(red: 0.43, green: 0.49, blue: 0.79),
            ]
        }
    }
}

/// 新系统使用原生 ContentUnavailableView，iOS 16 保留等价回退。
private struct EmptyStateView: View {
    let title: String
    let systemImage: String
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil

    @ViewBuilder
    var body: some View {
        if #available(iOS 17.0, *) {
            ContentUnavailableView {
                Label(title, systemImage: systemImage)
            } description: {
                Text(emptyStateDescription)
            } actions: {
                if let actionTitle, let action {
                    Button(actionTitle, action: action)
                        .buttonStyle(.borderedProminent)
                }
            }
        } else {
            VStack(spacing: 14) {
                Image(systemName: systemImage)
                    .font(.system(size: 42))
                    .foregroundStyle(.secondary)
                Text(title)
                    .font(.headline)
                    .multilineTextAlignment(.center)
                if let actionTitle, let action {
                    Button(actionTitle, action: action)
                        .buttonStyle(.borderedProminent)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding()
        }
    }

    private var emptyStateDescription: String {
        switch systemImage {
        case "message": return "收到的短信会显示在这里。"
        case "phone.arrow.up.right": return "完成通话后，记录会显示在这里。"
        case "person.2": return "联系人会从系统通讯录同步。"
        default: return "完成连接或授权后即可使用。"
        }
    }
}

// MARK: - 通话覆盖层

enum CallSurfacePhase: Equatable {
    case incoming
    case outgoing
    case connected
}

enum CallSurfaceAction: Equatable {
    case decline
    case answer
    case mute
    case end
    case keypad
    case speaker
}

struct CallSurfaceContent: Equatable {
    let phase: CallSurfacePhase
    let primaryActions: [CallSurfaceAction]
    let secondaryActions: [CallSurfaceAction]
    let showsDuration: Bool

    init(state: String) {
        if ["incoming", "waiting"].contains(state) {
            phase = .incoming
            primaryActions = [.decline, .answer]
            secondaryActions = []
            showsDuration = false
        } else if ["active", "held"].contains(state) {
            phase = .connected
            primaryActions = [.end]
            secondaryActions = [.mute, .keypad, .speaker]
            showsDuration = true
        } else {
            phase = .outgoing
            primaryActions = [.end]
            secondaryActions = [.speaker]
            showsDuration = false
        }
    }
}

enum CallProximityPolicy {
    static func shouldMonitor(state: String, speakerEnabled: Bool) -> Bool {
        guard !speakerEnabled else { return false }
        return ["dialing", "alerting", "connecting", "active", "held", "ending"].contains(state)
    }
}

/// Remains reachable above every tab, including the SMS thread and its keyboard.
/// Restoring this surface does not answer, redial or change the audio route.
private struct RecordingIndicator: View {
    let startedAt: Date
    var body: some View {
        HStack(spacing: 5) {
            Circle().fill(.red).frame(width: 8, height: 8)
            Text(L10n.t("录音中"))
            Text(startedAt, style: .timer).monospacedDigit().fixedSize()
        }
        .font(.subheadline.weight(.semibold))
        .foregroundStyle(.primary)
        .lineLimit(1)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("call.recordingIndicator")
    }
}

struct MinimizedCallBar: View {
    @EnvironmentObject private var model: AppModel
    let call: CallRecord
    let onRestore: () -> Void

    private var status: String {
        if model.isRecording { return L10n.t("录音中") }
        switch CallSurfaceContent(state: call.state).phase {
        case .incoming: return "来电待接听"
        case .outgoing: return "正在连接"
        case .connected: return model.isVoWLANCallReconnecting ? model.callAudioStatusText : L10n.t("通话中")
        }
    }

    var body: some View {
        Button(action: onRestore) {
            HStack(spacing: 10) {
                if let start = model.recordingStartedAt {
                    RecordingIndicator(startedAt: start).layoutPriority(1)
                } else {
                    Image(systemName: "phone.fill")
                        .foregroundStyle(model.isVoWLANCallReconnecting ? Color.orange : Color.green)
                    Text(status).fontWeight(.semibold).layoutPriority(1)
                }
                Text(model.contacts.displayName(for: call.number))
                    .foregroundStyle(.secondary).lineLimit(1)
                Spacer(minLength: 0)
                Text("返回通话").fontWeight(.semibold).fixedSize()
                Image(systemName: "chevron.up").font(.caption.weight(.semibold))
            }
            .font(.subheadline)
            .foregroundStyle(.primary)
            .padding(.horizontal, 16)
            .frame(minHeight: 44)
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(.regularMaterial)
        .accessibilityLabel("\(status)，\(model.contacts.displayName(for: call.number))，返回通话")
        .accessibilityIdentifier("call.return")
    }
}

struct ActiveCallView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let call: CallRecord
    let onMinimize: () -> Void
    let onOpenMessages: () -> Void
    @State private var showingKeypad = false

    private var isCompact: Bool { horizontalSizeClass == .compact }
    private var content: CallSurfaceContent { CallSurfaceContent(state: call.state) }
    private var avatarSize: CGFloat {
        content.phase == .incoming ? (isCompact ? 116 : 132) : (isCompact ? 92 : 112)
    }
    private var controlSize: CGFloat { isCompact ? 62 : 68 }
    private var displayName: String { model.contacts.displayName(for: call.number) }
    private var callSIMLabel: String? {
        guard let slot = call.slotIndex, slot >= 0 else { return nil }
        let agentID = call.sourceAgentID ?? model.currentAndroidAgent?.id
        if let agentID,
           let info = model.simSlots(for: agentID).first(where: { $0.slotIndex == slot }) {
            let carrier = info.carrierName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return carrier.isEmpty ? "SIM \(slot + 1)" : "SIM \(slot + 1) · \(carrier)"
        }
        return "SIM \(slot + 1)"
    }
    private var contactPhotoData: Data? {
        guard let number = call.number else { return nil }
        return model.contacts.contact(for: number)?.photoData
    }

    var body: some View {
        ZStack {
            PhoneBackdrop()
            GeometryReader { proxy in
                let twoColumns = PhoneWindowLayout.usesTwoColumns(proxy.size,
                    accessibilitySize: dynamicTypeSize.isAccessibilitySize)
                let layout = twoColumns
                    ? AnyLayout(HStackLayout(alignment: .center, spacing: 32))
                    : AnyLayout(VStackLayout(spacing: 32))
                ScrollView {
                    VStack(spacing: 24) {
                        callHeader(title: content.phase == .incoming ? "AirSIM 来电" : "AirSIM 通话",
                                   showsRecording: content.phase == .connected)
                        layout {
                            callIdentity(avatarDiameter: twoColumns ? 64 : avatarSize)
                                .frame(maxWidth: .infinity)
                            callActions
                                .frame(maxWidth: .infinity)
                        }
                        .frame(maxWidth: 1000, maxHeight: .infinity)
                    }
                    .padding(24)
                    .frame(maxWidth: .infinity, minHeight: proxy.size.height)
                }
                .scrollIndicators(.hidden)
            }
        }
        // The view identity and audio lifecycle survive window resizing. Overflow
        // remains reachable in short windows and at accessibility text sizes.
        .contentShape(Rectangle())
        .sheet(isPresented: $showingKeypad) { DTMFKeypadView() }
        .environment(\.colorScheme, .dark)
        .preferredColorScheme(.dark)
        .onAppear { updateProximityMonitoring() }
        .onChange(of: call.state) { _ in updateProximityMonitoring() }
        .onChange(of: model.audio.speakerEnabled) { _ in updateProximityMonitoring() }
        .onDisappear { UIDevice.current.isProximityMonitoringEnabled = false }
    }

    private func callIdentity(avatarDiameter: CGFloat) -> some View {
        VStack(spacing: 16) {
            InitialAvatar(name: displayName, photoData: contactPhotoData, size: avatarDiameter)
                .overlay { Circle().strokeBorder(.white.opacity(0.20), lineWidth: 1) }
                .accessibilityHidden(true)
            Text(displayName)
                .font(.largeTitle.weight(.semibold))
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
                .textSelection(.enabled)
            if let number = call.number, number != displayName {
                Text(number)
                    .font(.title3.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.68))
                    .textSelection(.enabled)
            }
            let simLabel = [callSIMLabel, PhoneRegionLookup.serviceDescription(for: call.number) ?? PhoneRegionLookup.region(for: call.number)].compactMap { $0 }.joined(separator: " · ")
            if !simLabel.isEmpty {
                Label(simLabel, systemImage: call.slotIndex == nil ? "mappin.and.ellipse" : "simcard")
                    .font(.caption.weight(.semibold)).foregroundStyle(.white.opacity(0.68))
            }
            if content.phase == .incoming {
                Text(L10n.t("等待接听"))
                    .font(.subheadline).foregroundStyle(.white.opacity(0.68))
                connectivityBadge
            } else {
                if content.phase == .outgoing {
                    Text("正在呼叫 · 尚未接通")
                        .font(.subheadline).foregroundStyle(.white.opacity(0.68))
                }
                if let progress = model.cloudAnswerProgress {
                    CloudAnswerProgressPanel(progress: progress)
                } else {
                    if content.showsDuration {
                        TimelineView(.periodic(from: .now, by: 1)) { context in
                            Text(durationText(at: context.date))
                                .font(.title2.weight(.medium).monospacedDigit())
                                .foregroundStyle(.white.opacity(0.82))
                                .contentTransition(.numericText())
                        }
                    }
                    audioStatusBadge
                }
                if let error = model.audio.errorMessage, !error.isEmpty {
                    Text(error).font(.caption).foregroundStyle(.red)
                        .multilineTextAlignment(.center)
                }
            }
        }
    }

    @ViewBuilder
    private var callActions: some View {
        if content.phase == .incoming {
            HStack(spacing: 48) {
                CallDecisionButton(title: L10n.t("拒接"), icon: "phone.down.fill", color: .red) {
                    Task { await model.reject() }
                }
                CallDecisionButton(title: L10n.t("接听"), icon: "phone.fill", color: .green) {
                    Task { await model.answer() }
                }
            }
        } else {
            VStack(spacing: 28) {
                HStack(spacing: 20) {
                    if content.phase == .connected {
                    CallCircleButton(
                        title: model.isMuted ? L10n.t("取消静音") : L10n.t("静音"),
                        icon: model.isMuted ? "mic.slash.fill" : "mic.fill",
                        color: model.isMuted ? .orange : nil,
                        foregroundColor: .white, size: controlSize
                    ) { Task { await model.toggleMute() } }
                    CallCircleButton(title: "键盘", icon: "circle.grid.3x3.fill", color: nil,
                                     foregroundColor: .white, size: controlSize) {
                        showingKeypad = true
                    }
                    }
                    SpeakerRouteButton(audio: model.audio, size: controlSize, action: model.toggleSpeaker)
                }
                CallDecisionButton(title: L10n.t("挂断"), icon: "phone.down.fill", color: .red) {
                    Task { await model.hangup() }
                }
            }
        }
    }

    private func callHeader(title: String, showsRecording: Bool) -> some View {
        HStack(spacing: 10) {
            Button(action: onMinimize) {
                Image(systemName: "chevron.down")
                    .font(.system(size: 18, weight: .semibold))
                    .frame(width: 44, height: 44)
            }
            .callControlGlass(tint: nil)
            .accessibilityLabel("收起通话")
            .accessibilityHint("通话继续，可查看短信或其他页面")
            .accessibilityIdentifier("call.minimize")
            if let start = model.recordingStartedAt {
                RecordingIndicator(startedAt: start)
            } else if model.recordingSaved {
                Label(L10n.t("录音已保存"), systemImage: "checkmark.circle")
                    .foregroundStyle(.green)
                    .lineLimit(1).minimumScaleFactor(0.8)
            } else {
                Text(title).lineLimit(1).minimumScaleFactor(0.8)
            }
            Spacer()
            Button(action: onOpenMessages) {
                Image(systemName: "message.fill")
                    .font(.system(size: 18, weight: .semibold))
                    .frame(width: 44, height: 44)
                    .overlay(alignment: .topTrailing) {
                        if !model.unreadMessageIDs.isEmpty {
                            Circle().fill(.red).frame(width: 9, height: 9)
                                .padding(5)
                        }
                    }
            }
            .callControlGlass(tint: nil)
            .accessibilityLabel("查看短信")
            .accessibilityValue("\(model.unreadMessageIDs.count) 条未读短信")
            .accessibilityIdentifier("call.messages")
            if showsRecording || model.isRecording {
                Button {
                    model.toggleRecording(for: call)
                } label: {
                    Image(systemName: model.isRecording ? "stop.circle.fill" : "record.circle")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(model.isRecording ? .red : .white)
                        .frame(width: 44, height: 44)
                }
                .callControlGlass(tint: model.isRecording ? .red.opacity(0.16) : nil)
                .accessibilityLabel(model.isRecording ? L10n.t("停止录音") : L10n.t("录音"))
                .accessibilityHint(model.isRecording ? L10n.t("停止并保存到最近通话中的通话录音") : L10n.t("录制双方通话并保存到此 iPhone"))
                .accessibilityIdentifier("call.record")
            }
        }
        .font(.subheadline.weight(.semibold))
        .foregroundStyle(.white.opacity(0.72))
        .frame(maxWidth: 520)
    }

    private var connectivityBadge: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(moduleIsReachable ? Color.green : Color.orange)
                .frame(width: 8, height: 8)
            Text(connectivityText)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.white.opacity(0.88))
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 38)
        .callControlGlass(tint: (moduleIsReachable ? Color.green : Color.orange).opacity(0.10))
        .accessibilityElement(children: .combine)
    }

    private var audioStatusBadge: some View {
        let statusColor = audioStatusColor
        return HStack(spacing: 7) {
            Circle()
                .fill(statusColor)
                .frame(width: 8, height: 8)
            Text(model.callAudioStatusText)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.white.opacity(0.88))
            if !model.isVoWLANCallReconnecting, model.audio.active, !model.audio.routeDescription.isEmpty {
                Text("· \(model.audio.routeDescription)")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.58))
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 13)
        .frame(minHeight: 38)
        .callControlGlass(tint: statusColor.opacity(0.10))
    }

    private var moduleIsReachable: Bool {
        model.callConnectionIsReady
    }

    private var connectivityText: String {
        if model.bluetoothIncomingRecoveryPending { return "正在恢复蓝牙连接，请稍候…" }
        if model.callUsesBluetooth { return moduleIsReachable ? "蓝牙已连接" : "蓝牙连接中" }
        let status = moduleIsReachable ? "模块在线" : "模块连接中"
        let signal = model.modemStatus?.signalDBM ?? model.cloudAgentStatus?.signalDBM
        guard let signal else { return status }
        return "\(status) · 信号 \(signal) dBm"
    }

    private var audioStatusColor: Color {
        if model.isVoWLANCallReconnecting { return .orange }
        if model.audio.receiveOnly { return .blue }
        if model.callAudioIsActive { return .green }
        switch model.cloudCallAudioState {
        case .failed: return .red
        case .connected: return .green
        case .connecting: return .orange
        case .idle: return model.audio.active ? .green : .orange
        }
    }

    private func durationText(at date: Date) -> String {
        let total = max(0, Int(date.timeIntervalSince(model.callConnectedAt ?? date)))
        return String(format: "%02d:%02d", total / 60, total % 60)
    }

    private func updateProximityMonitoring() {
        UIDevice.current.isProximityMonitoringEnabled = CallProximityPolicy.shouldMonitor(
            state: call.state,
            speakerEnabled: model.audio.speakerEnabled
        )
    }
}

/// Four cloud answer steps with the waited time, or the failure and what to do.
private struct CloudAnswerProgressPanel: View {
    let progress: CloudAnswerProgress

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let average = CloudAnswerDurationHistory.average()
            VStack(alignment: .leading, spacing: 8) {
                if let failure = progress.failure {
                    Text(failure.title).font(.headline).foregroundStyle(.red)
                    if let advice = failure.advice {
                        Text(advice).font(.subheadline).foregroundStyle(.white.opacity(0.82))
                    }
                } else {
                    ForEach(CloudAnswerStage.allCases, id: \.self) { stage in
                        HStack(spacing: 8) {
                            if stage < progress.stage {
                                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                            } else if stage == progress.stage {
                                ProgressView().controlSize(.small).tint(.white)
                            } else {
                                Image(systemName: "circle").foregroundStyle(.white.opacity(0.35))
                            }
                            Text(stage.title)
                                .font(.subheadline.weight(stage == progress.stage ? .semibold : .regular))
                                .foregroundStyle(.white.opacity(stage > progress.stage ? 0.45 : 0.9))
                        }
                    }
                    Text(progress.detail(at: context.date, average: average))
                        .font(.footnote).foregroundStyle(.white.opacity(0.75))
                    Text(progress.waitedText(at: context.date, average: average))
                        .font(.footnote.monospacedDigit()).foregroundStyle(.white.opacity(0.75))
                }
            }
            .padding(14)
            .frame(maxWidth: 360, alignment: .leading)
            .background((progress.failure == nil ? Color.white : Color.red).opacity(0.08),
                        in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .accessibilityElement(children: .combine)
        }
    }
}

private struct SpeakerRouteButton: View {
    @ObservedObject var audio: AudioSessionController
    let size: CGFloat
    let action: () -> Void

    var body: some View {
        CallCircleButton(
            title: L10n.t("扬声器"),
            icon: audio.speakerEnabled ? "speaker.wave.2.fill" : "speaker.fill",
            color: audio.speakerEnabled ? .blue : nil,
            foregroundColor: .white,
            size: size,
            action: action
        )
    }
}

private struct CallDecisionButton: View {
    let title: String
    let icon: String
    let color: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 10) {
                Circle()
                    .fill(color.gradient)
                    .frame(width: 76, height: 76)
                    .overlay {
                        Image(systemName: icon)
                            .font(.system(size: 28, weight: .semibold))
                            .foregroundStyle(.white)
                    }
                    .shadow(color: color.opacity(0.28), radius: 16, y: 8)
                Text(title)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.white.opacity(0.92))
            }
            .frame(minWidth: 96, minHeight: 108)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }
}

private struct CallCircleButton: View {
    let title: String
    let icon: String
    let color: Color?
    var foregroundColor: Color = .white
    var size: CGFloat = 68
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 7) {
                Circle().fill(.clear).frame(width: size, height: size).overlay {
                    Image(systemName: icon).font(.title2.weight(.semibold)).foregroundStyle(foregroundColor)
                }
                .callControlGlass(tint: color?.opacity(0.24), shape: .circle)
                Text(title)
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.88))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .frame(minWidth: size)
        }
        .buttonStyle(.plain)
    }
}

private enum CallControlShape { case capsule, circle }

private struct CallControlGlass: ViewModifier {
    let tint: Color?
    let shape: CallControlShape

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            switch shape {
            case .capsule:
                content.glassEffect(.regular.tint(tint).interactive(), in: Capsule())
            case .circle:
                content.glassEffect(.regular.tint(tint).interactive(), in: Circle())
            }
        } else {
            switch shape {
            case .capsule:
                content.background(.ultraThinMaterial, in: Capsule())
            case .circle:
                content.background(.ultraThinMaterial, in: Circle())
            }
        }
    }
}

private extension View {
    func callControlGlass(
        tint: Color? = nil,
        shape: CallControlShape = .capsule
    ) -> some View {
        modifier(CallControlGlass(tint: tint, shape: shape))
    }
}

private struct DTMFKeypadView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @EnvironmentObject private var model: AppModel
    @State private var enteredDigits = ""
    private let rows = [["1", "2", "3"], ["4", "5", "6"], ["7", "8", "9"], ["*", "0", "#"]]

    private var keySize: CGFloat { horizontalSizeClass == .compact ? 62 : 70 }

    var body: some View {
        NavigationStack {
            ScrollView {
              VStack(spacing: 20) {
                if let start = model.recordingStartedAt { RecordingIndicator(startedAt: start) }
                Text(enteredDigits.isEmpty ? "按键发送双音多频" : enteredDigits)
                    .font(.system(.title3, design: .rounded).monospacedDigit())
                    .foregroundStyle(enteredDigits.isEmpty ? .secondary : .primary)
                    .lineLimit(1)
                    .contentTransition(.numericText())
                    .accessibilityLabel(enteredDigits.isEmpty ? "尚未输入按键" : enteredDigits)
                if #available(iOS 26.0, *) {
                    GlassEffectContainer(spacing: 16) { keypad }
                } else {
                    keypad
                }
              }
              .frame(maxWidth: .infinity)
              .padding(24)
            }
            .navigationTitle("通话键盘")
            .toolbar { Button(L10n.t("取消")) { dismiss() } }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private var keypad: some View {
        VStack(spacing: 16) {
            ForEach(rows, id: \.description) { row in
                HStack(spacing: 24) {
                    ForEach(row, id: \.self) { digit in
                        Button {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            enteredDigits = String((enteredDigits + digit).suffix(18))
                            Task { await model.sendDTMF(digit) }
                        } label: {
                            Text(digit)
                                .font(.system(size: 29, weight: .medium, design: .rounded))
                                .frame(width: keySize, height: keySize)
                                .contentShape(Circle())
                        }
                        .buttonStyle(DTMFGlassButtonStyle())
                        .accessibilityLabel("发送 DTMF \(digit)")
                    }
                }
            }
        }
    }
}

private struct DTMFGlassButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Group {
            if #available(iOS 26.0, *) {
                configuration.label
                    .glassEffect(.regular.tint(configuration.isPressed ? .cyan : .clear).interactive(), in: Circle())
            } else {
                configuration.label
                    .background(.ultraThinMaterial, in: Circle())
                    .overlay(Circle().fill(Color.cyan.opacity(configuration.isPressed ? 0.28 : 0)))
            }
        }
        .foregroundStyle(configuration.isPressed ? Color.cyan : Color.primary)
        .scaleEffect(configuration.isPressed ? 0.91 : 1)
        .animation(.spring(response: 0.2, dampingFraction: 0.7), value: configuration.isPressed)
    }
}


/// Shared presentation only. Callers retain their existing SIM actions.
struct CompactSIMPicker<LabelContent: View>: View {
    let slots: [AndroidSIMSlot]
    let selectedID: String?
    let select: (AndroidSIMSlot) -> Void
    @ViewBuilder let label: () -> LabelContent
    @State private var isPresented = false
    var body: some View {
        Button { isPresented = true } label: { label() }
            .popover(isPresented: $isPresented) {
                CompactSIMSelectionPanel(slots: slots, selectedID: selectedID) { slot in
                    isPresented = false
                    select(slot)
                }.compactSIMPopoverPresentation()
            }
    }
}

struct CompactSIMSelectionPanel: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let slots: [AndroidSIMSlot]
    let selectedID: String?
    var title: String? = nil
    let select: (AndroidSIMSlot) -> Void

    static func title(for slot: AndroidSIMSlot) -> String {
        let card = slot.displaySlotTitle
        if let carrier = slot.carrierName?.trimmingCharacters(in: .whitespacesAndNewlines), !carrier.isEmpty {
            return "\(card) · \(carrier)"
        }
        // The legacy label may already contain its carrier. Never append the
        // full subscriber number or build a second oversized description row.
        return slot.label.isEmpty ? card : slot.label
    }

    private var rows: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let title {
                Text(title).font(.caption).foregroundStyle(.secondary)
                    .padding(.horizontal, 12).padding(.top, 8).padding(.bottom, 2)
            }
            ForEach(Array(slots.enumerated()), id: \.element.id) { index, slot in
                Button {
                    select(slot)
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "simcard").font(.system(size: 16)).foregroundStyle(.tint).frame(width: 20)
                        Text(Self.title(for: slot)).font(.subheadline.weight(.medium))
                            .foregroundStyle(.primary).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 4)
                        Image(systemName: "checkmark").font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.tint).opacity(selectedID == slot.id ? 1 : 0)
                    }.padding(.horizontal, 12).frame(maxWidth: .infinity, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Self.title(for: slot))
                .accessibilityAddTraits(selectedID == slot.id ? .isSelected : [])
                if index < slots.count - 1 { Divider().padding(.leading, 42).padding(.trailing, 12) }
            }
        }.padding(.vertical, title == nil ? 4 : 0)
            .padding(.bottom, title == nil ? 0 : 4)
            .frame(width: dynamicTypeSize.isAccessibilitySize ? 300 : 232)
    }
    // The system popover owns its material, shape and arrow. Adding glass to
    // the rows draws a second inset panel inside the native Liquid Glass shell.
    var body: some View { rows }
}

extension View {
    @ViewBuilder func compactSIMPopoverPresentation() -> some View {
        if #available(iOS 16.4, *) {
            self.presentationCompactAdaptation(.popover)
        } else { self }
    }
}


/// Mainland-China number allocation labels, loaded locally. Never a live location.
enum PhoneRegionLookup {
    struct Table: Sendable {
        let data: Data
        let regions: [String]
        let count: Int
        let recordsOffset: Int
        init?(data: Data) {
            guard data.count >= 16, data.prefix(8) == Data("ASREG001".utf8) else { return nil }
            func u32(_ offset: Int) -> Int { data.withUnsafeBytes { Int(UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self))) } }
            let count = u32(8), regionCount = u32(12)
            guard count > 0, count <= 800_000, regionCount > 0, regionCount < 10_000 else { return nil }
            var offset = 16
            var names: [String] = []
            for _ in 0..<regionCount {
                guard offset + 2 <= data.count else { return nil }
                let length = data.withUnsafeBytes { Int(UInt16(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt16.self))) }
                offset += 2
                guard offset + length <= data.count,
                      let name = String(data: data.subdata(in: offset..<(offset + length)), encoding: .utf8) else { return nil }
                names.append(name); offset += length
            }
            guard offset + count * 10 == data.count else { return nil }
            self.data = data; self.regions = names; self.count = count; self.recordsOffset = offset
        }
        func region(for prefix: UInt64) -> String? {
            data.withUnsafeBytes { bytes in
                var low = 0, high = count
                while low < high {
                    let mid = (low + high) / 2, offset = recordsOffset + mid * 10
                    let value = UInt64(littleEndian: bytes.loadUnaligned(fromByteOffset: offset, as: UInt64.self))
                    if value < prefix { low = mid + 1 } else { high = mid }
                }
                guard low < count else { return nil }
                let offset = recordsOffset + low * 10
                guard UInt64(littleEndian: bytes.loadUnaligned(fromByteOffset: offset, as: UInt64.self)) == prefix else { return nil }
                let index = Int(UInt16(littleEndian: bytes.loadUnaligned(fromByteOffset: offset + 8, as: UInt16.self)))
                return regions.indices.contains(index) ? regions[index] : nil
            }
        }
    }
    static let table: Table? = {
        let url = Bundle.main.url(forResource: "PhoneRegionCN", withExtension: "dat")
            ?? Bundle.main.url(forResource: "PhoneRegionCN", withExtension: "dat", subdirectory: "PhoneRegionResources")
        guard let url, let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        return Table(data: data)
    }()
    static func normalizedCN(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let allowed = CharacterSet(charactersIn: "+0123456789 -().\u{00a0}")
        guard trimmed.unicodeScalars.allSatisfy({ allowed.contains($0) }),
              !trimmed.dropFirst().contains("+") else { return nil }
        var digits = trimmed.filter { $0.isASCII && $0.isNumber }
        let international = trimmed.hasPrefix("+86") || trimmed.hasPrefix("0086")
        if trimmed.hasPrefix("+"), !trimmed.hasPrefix("+86") { return nil }
        if trimmed.hasPrefix("0086") { digits = String(digits.dropFirst(4)) }
        else if trimmed.hasPrefix("+86") { digits = String(digits.dropFirst(2)) }
        else if digits.count == 13 && digits.hasPrefix("86") { digits = String(digits.dropFirst(2)) }
        if digits.hasPrefix("400") || digits.hasPrefix("800") { return nil }
        if digits.count == 11, digits.first == "1", let second = digits.dropFirst().first, "3456789".contains(second) { return "86" + digits }
        if digits.hasPrefix("0") { digits.removeFirst() }
        else if !international { return nil }
        guard (9...11).contains(digits.count), digits.hasPrefix("10") || digits.first.map({ "23456789".contains($0) }) == true else { return nil }
        return "86" + digits
    }
    static func region(for raw: String?) -> String? {
        guard let number = normalizedCN(raw), let table else { return nil }
        for length in (4...min(15, number.count)).reversed() {
            if let prefix = UInt64(number.prefix(length)), let region = table.region(for: prefix), region != "中国" { return region }
        }
        return nil
    }
    // Service prefixes identify a number category, never a verified caller/company.
    static func serviceDescription(for raw: String?) -> String? {
        guard let raw else { return nil }
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value.unicodeScalars.allSatisfy({ CharacterSet(charactersIn: "+0123456789 -().").contains($0) }),
              !value.dropFirst().contains("+") else { return nil }
        var digits = value.filter { $0.isASCII && $0.isNumber }
        if value.hasPrefix("+") {
            guard value.hasPrefix("+86") else { return nil }
            digits = String(digits.dropFirst(2))
        } else if value.hasPrefix("00") {
            guard value.hasPrefix("0086") else { return nil }
            digits = String(digits.dropFirst(4))
        }
        guard (5...8).contains(digits.count) else { return nil }
        if digits.hasPrefix("95") { return "国内 95 服务号码" }
        if digits.hasPrefix("96") { return "国内 96 服务号码" }
        return nil
    }
    static func infoLine(number: String?, slotIndex: Int?, fallbackSIM: String? = nil) -> String? {
        let region = serviceDescription(for: number) ?? region(for: number)
        let slot = slotIndex.flatMap { $0 >= 0 ? "SIM \($0 + 1)" : nil }
        if let region { return [slot, region].compactMap { $0 }.joined(separator: " · ") }
        return fallbackSIM ?? slot
    }
}

// Tick only during a known protection window; stop on expiry or when the view leaves.
private struct SMSProtectionClock: ViewModifier {
    let deadline: Date?
    @Binding var date: Date

    func body(content: Content) -> some View {
        content.task(id: deadline) {
            date = Date()
            guard let deadline else { return }
            while date < deadline, !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: 1_000_000_000) }
                catch { return }
                date = Date()
            }
        }
    }
}

private struct SMSSubmissionFeedbackLabel: View {
    let feedback: SMSSubmissionFeedback
    let date: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(feedback.message)
            if feedback.remainingSeconds(at: date) > 0 {
                Text("暂缓发送 · 还需等待 \(feedback.remainingSeconds(at: date)) 秒")
                    .monospacedDigit()
            }
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 20)
        .padding(.vertical, 8)
        .accessibilityElement(children: .combine)
    }
}

private struct SMSComposerHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// A native backdrop blur with a graded mask. No private variable-blur filters,
/// scroll-driven snapshots or per-frame SwiftUI state updates are required.
private struct SMSScrollEdgeBlur: UIViewRepresentable {
    enum Edge { case top, bottom }
    let edge: Edge
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func makeUIView(context: Context) -> Backdrop { Backdrop() }
    func updateUIView(_ view: Backdrop, context: Context) {
        view.effect = reduceTransparency ? nil : UIBlurEffect(style: .systemMaterial)
        view.backgroundColor = reduceTransparency ? .systemBackground : .clear
        view.fade.startPoint = CGPoint(x: 0.5, y: edge == .top ? 0 : 1)
        view.fade.endPoint = CGPoint(x: 0.5, y: edge == .top ? 1 : 0)
    }

    final class Backdrop: UIVisualEffectView {
        let fade = CAGradientLayer()
        init() {
            super.init(effect: nil)
            isUserInteractionEnabled = false
            accessibilityElementsHidden = true
            fade.colors = [1.0, 1.0, 0.85, 0.35, 0.0].map { UIColor.black.withAlphaComponent($0).cgColor }
            fade.locations = [0, 0.35, 0.65, 0.85, 1]
            layer.mask = fade
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
        override func layoutSubviews() {
            super.layoutSubviews()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            fade.frame = bounds
            CATransaction.commit()
        }
    }
}

/// Register the actual chrome host with UIKit, so the collection view receives
/// the same system soft-edge treatment as native list/navigation bars.
@available(iOS 26.0, *)
private struct SMSNativeEdgeContainer<Content: View>: UIViewControllerRepresentable {
    @ObservedObject var source: SMSScrollEdgeSource
    let edge: UIRectEdge
    let returnMotion: SMSReturnMotion?
    let content: Content

    func makeUIViewController(context: Context) -> Host {
        let host = Host(rootView: content)
        host.sizingOptions = .intrinsicContentSize
        host.loadViewIfNeeded()
        host.view.backgroundColor = .clear
        host.edgeInteraction.edge = edge
        host.edgeInteraction.scrollView = source.scrollView
        host.view.addInteraction(host.edgeInteraction)
        returnMotion?.composerView = host.view
        return host
    }

    func updateUIViewController(_ host: Host, context: Context) {
        host.rootView = content
        host.edgeInteraction.scrollView = source.scrollView
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiViewController: Host, context: Context) -> CGSize? {
        guard let width = proposal.width, width > 0 else { return nil }
        return uiViewController.sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude))
    }

    final class Host: UIHostingController<Content> {
        let edgeInteraction = UIScrollEdgeElementContainerInteraction()
    }
}
