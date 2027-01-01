import ActivityKit
import AppIntents
import Foundation
import SwiftUI

/// 主 App 与灵动岛扩展共享的活动数据，字段必须保持精简且可编码。
struct AirSIMCallActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        enum Transport: String, Codable, Hashable {
            case vowlan
            case bluetooth
            case cloud

            var title: String {
                switch self {
                case .vowlan: return "VoWLAN"
                case .bluetooth: return "VoBLE"
                case .cloud: return "云端"
                }
            }

            var systemImage: String {
                switch self {
                case .vowlan: return "wifi"
                case .bluetooth: return "wave.3.right"
                case .cloud: return "icloud.fill"
                }
            }
        }

        let callID: String
        let number: String
        let displayName: String
        let phase: Phase
        let startedAt: Date
        let transport: Transport?
        /// 模块 SIM 的蜂窝状态；只在待机状态显示，离线与通话状态不携带旧快照。
        var signalDBM: Int?
        let signalObservedAt: Date?
        let operatorName: String?
        let networkMode: String?
        let radioBand: String?
        let downloadBytesPerSecond: Double?
        let uploadBytesPerSecond: Double?
        /// 当前用于拨号和媒体路由的 Android Agent。字段保持可选，以兼容旧版 Relay
        /// 推送的 ContentState，并避免升级时让已存在的 Live Activity 解码失败。
        let agentDeviceName: String?
        // The selected device can be off-page. Keep its identity independent of
        // the visible page and tolerate missing or newer IDs from other versions.
        let agentBrandID: String?
        var agentPhoneNumber: String?
        let agentKind: String?
        let pairedAgentCount: Int?
        let vowlanOnline: Bool?
        let bluetoothOnline: Bool?
        let cloudOnline: Bool?
        /// 当前页设备；旧版为完整列表，由 agentsArePage 区分。
        var agents: [AgentSummary]?
        /// 0-based 当前页；旧版没有该字段时按第 1 页处理。
        let agentPage: Int?
        var agentsArePage: Bool? = nil
        var agentPageSize: Int? = nil
        var agentSIMSignals: [SIMSignalSummary]? = nil
        var signalAgentCount: Int? = nil
        /// The publishing app owns these choices. A re-signed extension may not
        /// share its UserDefaults container and must not silently hide approved data.
        var simNumbersVisible: Bool? = nil
        var simSignalsVisible: Bool? = nil
        var simNumberPrivacyEnabled: Bool? = nil

        struct AgentSummary: Codable, Hashable, Identifiable {
            let id: String
            let name: String
            var phoneNumber: String?
            let agentKind: String?
            let vowlanOnline: Bool
            let bluetoothOnline: Bool
            let cloudOnline: Bool
            let isCurrent: Bool
            var simSignals: [SIMSignalSummary]? = nil
            var brandID: String? = nil

            var transport: Transport? {
                if vowlanOnline { return .vowlan }
                if bluetoothOnline { return .bluetooth }
                if cloudOnline { return .cloud }
                return nil
            }
        }

        init(
            callID: String,
            number: String,
            displayName: String,
            phase: Phase,
            startedAt: Date,
            transport: Transport? = nil,
            signalDBM: Int? = nil,
            signalObservedAt: Date? = nil,
            operatorName: String? = nil,
            networkMode: String? = nil,
            radioBand: String? = nil,
            downloadBytesPerSecond: Double? = nil,
            uploadBytesPerSecond: Double? = nil,
            agentDeviceName: String? = nil,
            agentBrandID: String? = nil,
            agentPhoneNumber: String? = nil,
            agentKind: String? = nil,
            pairedAgentCount: Int? = nil,
            vowlanOnline: Bool? = nil,
            bluetoothOnline: Bool? = nil,
            cloudOnline: Bool? = nil,
            agents: [AgentSummary]? = nil,
            agentPage: Int? = nil,
            agentsArePage: Bool? = nil,
            agentSIMSignals: [SIMSignalSummary]? = nil,
            signalAgentCount: Int? = nil,
            simNumbersVisible: Bool? = nil,
            simSignalsVisible: Bool? = nil,
            agentPageSize: Int? = nil,
            simNumberPrivacyEnabled: Bool? = nil
        ) {
            self.callID = callID
            self.number = number
            self.displayName = displayName
            self.phase = phase
            self.startedAt = startedAt
            self.transport = transport
            self.signalDBM = signalDBM
            self.signalObservedAt = signalObservedAt
            self.operatorName = operatorName
            self.networkMode = networkMode
            self.radioBand = radioBand
            self.downloadBytesPerSecond = downloadBytesPerSecond
            self.uploadBytesPerSecond = uploadBytesPerSecond
            self.agentDeviceName = agentDeviceName
            self.agentBrandID = agentBrandID
            self.agentPhoneNumber = agentPhoneNumber
            self.agentKind = agentKind
            self.pairedAgentCount = pairedAgentCount
            self.vowlanOnline = vowlanOnline
            self.bluetoothOnline = bluetoothOnline
            self.cloudOnline = cloudOnline
            self.agents = agents
            self.agentPage = agentPage
            self.agentsArePage = agentsArePage
            self.agentSIMSignals = agentSIMSignals
            self.signalAgentCount = signalAgentCount
            self.simNumbersVisible = simNumbersVisible
            self.simSignalsVisible = simSignalsVisible
            self.agentPageSize = agentPageSize
            self.simNumberPrivacyEnabled = simNumberPrivacyEnabled
        }

        enum Phase: String, Codable, Hashable {
            case standby
            case cloudStandby = "cloud_standby"
            case incoming
            case active
            case held
            case offline

            var title: String {
                switch self {
                case .standby: return "Agent 待机"
                case .cloudStandby: return "云端在线"
                case .incoming: return "Agent 来电"
                case .active: return "通话中"
                case .held: return "通话保持"
                case .offline: return "Agent 离线"
                }
            }
        }
    }

    let moduleName: String
}

extension AirSIMCallActivityAttributes.ContentState {
    var simSignalExpirationDate: Date? {
        let rows = (agentSIMSignals ?? []) + (agents ?? []).flatMap { $0.simSignals ?? [] }
        let radioExpiry = signalDBM == nil ? nil : signalObservedAt?.addingTimeInterval(60)
        return (rows.compactMap { $0.signal?.expiresAt } + [radioExpiry].compactMap { $0 }).min()
    }

    func freshSignalDBM(at date: Date) -> Int? {
        guard let signalDBM, (-140 ... -20).contains(signalDBM), let signalObservedAt,
              (0..<60).contains(date.timeIntervalSince(signalObservedAt)) else { return nil }
        return signalDBM
    }

    func lastKnownSignalDBM(at date: Date) -> Int? {
        guard let signalDBM, (-140 ... -20).contains(signalDBM), let signalObservedAt,
              signalObservedAt.timeIntervalSince1970 > 0,
              date.timeIntervalSince(signalObservedAt) >= -60 else { return nil }
        return signalDBM
    }

    func hidingPhoneNumbers() -> Self {
        var display = self
        display.simNumbersVisible = false
        display.agentPhoneNumber = nil
        display.agentSIMSignals = agentSIMSignals?.map { sim in
            .init(id: sim.id, title: sim.title, signal: sim.signal, carrierName: sim.carrierName)
        }
        display.agents = agents?.map { agent in
            var row = agent
            row.phoneNumber = nil
            row.simSignals = agent.simSignals?.map { sim in
                .init(id: sim.id, title: sim.title, signal: sim.signal, carrierName: sim.carrierName)
            }
            return row
        }
        return display
    }

    func applyingSIMVisibility(showNumbers: Bool, showSignals: Bool, privacyMode: Bool = false) -> Self {
        var display = showNumbers ? self : hidingPhoneNumbers()
        display.simNumbersVisible = showNumbers
        display.simSignalsVisible = showSignals
        display.simNumberPrivacyEnabled = privacyMode
        if showNumbers, privacyMode {
            display.agentPhoneNumber = LiveActivityNumberPrivacyPreference.mask(display.agentPhoneNumber)
            display.agentSIMSignals = display.agentSIMSignals?.map { sim in
                var row = sim; row.phoneNumber = LiveActivityNumberPrivacyPreference.mask(sim.phoneNumber)
                return row
            }
            display.agents = display.agents?.map { agent in
                var row = agent
                row.phoneNumber = LiveActivityNumberPrivacyPreference.mask(agent.phoneNumber)
                row.simSignals = agent.simSignals?.map { sim in
                    var value = sim; value.phoneNumber = LiveActivityNumberPrivacyPreference.mask(sim.phoneNumber)
                    return value
                }
                return row
            }
        }
        if !showSignals {
            display.signalDBM = nil
            display.signalAgentCount = 0
            display.agentSIMSignals = display.agentSIMSignals?.map { sim in
                .init(id: sim.id, title: sim.title, signal: nil, phoneNumber: sim.phoneNumber, carrierName: sim.carrierName)
            }
            display.agents = display.agents?.map { agent in
                var row = agent
                row.simSignals = agent.simSignals?.map { sim in
                    .init(id: sim.id, title: sim.title, signal: nil, phoneNumber: sim.phoneNumber, carrierName: sim.carrierName)
                }
                return row
            }
        }
        return display
    }

    /// New activities carry the user's choice with the already-filtered data.
    /// Shared defaults are only a fallback for older or server-created activities.
    func resolvingSIMVisibility(fallbackNumbers: Bool, fallbackSignals: Bool, fallbackPrivacy: Bool = true) -> Self {
        applyingSIMVisibility(showNumbers: simNumbersVisible ?? fallbackNumbers,
                              showSignals: simSignalsVisible ?? fallbackSignals,
                              privacyMode: simNumberPrivacyEnabled ?? fallbackPrivacy)
    }

    func compactCurrentSIMSignals(at date: Date) -> [SIMSignalSummary] {
        guard simSignalsVisible != false else { return [] }
        if let current = agents?.first(where: \.isCurrent) {
            guard current.transport != nil else { return [] }
            return (current.simSignals ?? agentSIMSignals ?? [])
                .filter { $0.signal?.lastKnownLevel(at: date) != nil }
        }
        guard vowlanOnline == true || bluetoothOnline == true || cloudOnline == true else { return [] }
        return (agentSIMSignals ?? []).filter { $0.signal?.lastKnownLevel(at: date) != nil }
    }

    var hasCurrentSIMRoster: Bool {
        agents?.first(where: \.isCurrent)?.simSignals != nil || agentSIMSignals != nil
    }

    /// System suspension is not a zero signal measurement. Retain the last valid
    /// sample; views dim it and name it "最近信号" after its freshness expires.
    func liveActivityDisplayState(isStale: Bool, at date: Date = Date()) -> Self {
        var display = self
        display.signalDBM = lastKnownSignalDBM(at: date)
        if isStale {
            display.agentSIMSignals = agentSIMSignals?.map { $0.signal?.lastKnownLevel(at: date) == nil ? $0.withoutSignal : $0 }
            display.agents = agents?.map { agent in
                var row = agent
                row.simSignals = agent.simSignals?.map { $0.signal?.lastKnownLevel(at: date) == nil ? $0.withoutSignal : $0 }
                return row
            }
        }
        // CallKit owns the in-call UI, including activities restored from older builds.
        guard phase == .incoming || phase == .active || phase == .held else { return display }
        return Self(
            callID: "",
            number: "",
            displayName: "等待 Agent 来电",
            phase: .standby,
            startedAt: startedAt,
            transport: transport,
            agentDeviceName: display.agentDeviceName,
            agentBrandID: display.agentBrandID,
            agentPhoneNumber: display.agentPhoneNumber,
            agentKind: display.agentKind,
            pairedAgentCount: pairedAgentCount,
            vowlanOnline: vowlanOnline,
            bluetoothOnline: bluetoothOnline,
            cloudOnline: cloudOnline,
            agents: display.agents,
            agentPage: agentPage,
            agentsArePage: agentsArePage,
            agentSIMSignals: display.agentSIMSignals,
            signalAgentCount: display.signalAgentCount,
            simNumbersVisible: display.simNumbersVisible,
            simSignalsVisible: display.simSignalsVisible,
            agentPageSize: agentPageSize,
            simNumberPrivacyEnabled: display.simNumberPrivacyEnabled
        )
    }
}

enum LiveActivityAgentPaging {
    static func capacity(showNumbers: Bool, signals: [[SIMSignalSummary]]) -> Int {
        // Two rows: three columns for signals, two columns for readable numbers.
        let hasNumbers = signals.contains { $0.contains { $0.phoneNumber?.isEmpty == false } }
        let preferred = showNumbers && hasNumbers ? 4 : 6
        guard signals.contains(where: { $0.count > 3 }) else { return preferred }

        // Dense multi-SIM rosters can exceed ActivityKit's 4 KiB limit. Use
        // one page size for the entire directory so changing the current
        // device never skips rows. An off-page selection carries its own SIMs.
        let encoder = JSONEncoder()
        let sizes = signals.map { rows in
            let visible = showNumbers ? rows : rows.map { row in
                var copy = row
                copy.phoneNumber = nil
                return copy
            }
            return (try? encoder.encode(visible).count) ?? 4096
        }.sorted(by: >)
        // Reserve space for the activity metadata and per-device labels.
        for size in stride(from: preferred, through: 4, by: -2) {
            let rows = sizes.prefix(size + 1).reduce(0, +)
            if rows + 650 + 250 * min(size, sizes.count) < 4096 { return size }
        }
        return 2
    }

    static func normalizedSize(_ size: Int?) -> Int {
        guard let size, (2...6).contains(size) else { return 2 }
        return size
    }

    static func columns(pageSize: Int, count: Int) -> Int {
        let preferred = pageSize >= 6 ? 3 : pageSize >= 4 ? 2 : 1
        return max(1, min(preferred, count))
    }

    static func pageCount(for total: Int, pageSize: Int = 2) -> Int {
        let size = normalizedSize(pageSize)
        return max(1, (max(0, total) + size - 1) / size)
    }

    static func pageIndex(_ requested: Int?, for total: Int, pageSize: Int = 2) -> Int {
        min(max(0, requested ?? 0), pageCount(for: total, pageSize: pageSize) - 1)
    }

    static func slice<T>(_ values: [T], requestedPage: Int?, pageSize: Int = 2) -> [T] {
        let size = normalizedSize(pageSize)
        let page = pageIndex(requestedPage, for: values.count, pageSize: size)
        let start = page * size
        guard start < values.count else { return [] }
        return Array(values[start..<min(values.count, start + size)])
    }
}

enum LiveActivityVisualPolicy {
    static func usesGlass(
        for phase: AirSIMCallActivityAttributes.ContentState.Phase
    ) -> Bool {
        switch phase {
        case .standby, .cloudStandby, .incoming, .active, .held, .offline:
            return true
        }
    }
}

extension AirSIMCallActivityAttributes.ContentState {
    var currentDeviceBrand: DeviceBrand? {
        let id = agentBrandID ?? agents?.first(where: \.isCurrent)?.brandID
        return id.flatMap(DeviceBrand.init(rawValue:))
    }
}

/// Shared by the expanded island and lock screen; each device remains a full tap target.
struct AirSIMAgentGrid: View {
    let agents: [AirSIMCallActivityAttributes.ContentState.AgentSummary]
    let pageSize: Int
    var totalDeviceCount: Int? = nil

    var body: some View {
        let count = LiveActivityAgentPaging.columns(pageSize: pageSize, count: agents.count)
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 5), count: count), spacing: 5) {
            ForEach(agents) { agent in
                if #available(iOS 17.0, *) {
                    Button(intent: SelectAirSIMAgentIntent(agentID: agent.id)) { tile(agent) }
                        .buttonStyle(.plain)
                } else {
                    tile(agent)
                }
            }
        }
    }

    private func tile(_ agent: AirSIMCallActivityAttributes.ContentState.AgentSummary) -> some View {
        let mark = LiveActivityConnectionMark.resolve(agent)
        let rows = agent.simSignals ?? []
        let hasNumbers = rows.contains { $0.phoneNumber?.isEmpty == false }
        let hasCarriers = rows.contains { $0.carrierName?.isEmpty == false }
        let singleDevice = (totalDeviceCount ?? agents.count) == 1
        return VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 4) {
                DeviceBrandMark(brand: agent.brandID.flatMap(DeviceBrand.init(rawValue:)) ?? .phone, size: 16)
                Text(agent.name)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(agent.transport == nil ? Color.white.opacity(0.55) : .white)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 0)
                LiveActivityConnectionIcon(mark: mark, size: 12)
                    .accessibilityHidden(true)
            }
            SIMSignalStrip(signals: rows, date: Date(), available: agent.transport != nil,
                           usesSlotBadge: true, inline: singleDevice || (!hasNumbers && !hasCarriers),
                           retainsLastKnown: true, showsCarrier: true, equalColumns: singleDevice)
                .foregroundStyle(.white)
            if !hasNumbers, let number = agent.phoneNumber, !number.isEmpty {
                Text(LiveActivityNumberFormatter.display(number))
                    .font(.system(size: 10).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.85))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .privacySensitive()
            }
        }
        .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(agent.isCurrent ? Color.green.opacity(0.12) : Color.white.opacity(0.045),
                    in: RoundedRectangle(cornerRadius: 9))
        .overlay {
            RoundedRectangle(cornerRadius: 9)
                .strokeBorder(agent.isCurrent ? Color.green.opacity(0.38) : Color.clear, lineWidth: 0.7)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(agent.name)，\(mark.title)\(agent.isCurrent ? "，当前设备" : "")")
    }
}

enum LiveActivitySIMNumberPreference {
    static let key = "airsim.live-activity-show-sim-numbers"

    static let defaults: UserDefaults = {
        guard let group = Bundle.main.object(forInfoDictionaryKey: "AirSIMWidgetAppGroup") as? String,
              group.hasPrefix("group."), !group.contains("$("),
              let shared = UserDefaults(suiteName: group) else { return .standard }
        return shared
    }()

    static var isEnabled: Bool { defaults.bool(forKey: key) }
}

enum LiveActivityNumberPrivacyPreference {
    static let key = "airsim.live-activity-number-privacy"
    static var isEnabled: Bool { isEnabled(defaults: LiveActivitySIMNumberPreference.defaults) }
    static func isEnabled(defaults: UserDefaults) -> Bool {
        defaults.object(forKey: key) as? Bool ?? true
    }
    /// Idempotent, and applied before ActivityKit publication, including accessibility data.
    static func mask(_ value: String?) -> String? {
        guard let value else { return nil }
        let digits = value.filter { $0.isASCII && $0.isNumber }
        guard !digits.isEmpty else { return nil }
        return "•••• " + digits.suffix(4)
    }
}

enum LiveActivitySIMSignalPreference {
    static let key = "airsim.live-activity-show-sim-signals"

    static var isEnabled: Bool {
        LiveActivitySIMNumberPreference.defaults.object(forKey: key) as? Bool ?? true
    }
}

enum LiveActivityVisibilityPreference {
    static let key = "airsim.live-activity-enabled"
    static let lastShortcutRenewalKey = "airsim.live-activity-last-shortcut-renewal"

    static func isEnabled(defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: key) as? Bool ?? true
    }

    static func registrationToken(
        _ storedToken: String,
        defaults: UserDefaults = .standard
    ) -> String {
        isEnabled(defaults: defaults) ? storedToken : ""
    }
}

enum IslandActionLayout {
    static let buttonSide: CGFloat = 44
    static let buttonSpacing: CGFloat = 8

    static func reservedWidth(for phase: AirSIMCallActivityAttributes.ContentState.Phase) -> CGFloat {
        switch phase {
        case .incoming: return buttonSide * 2 + buttonSpacing
        case .active, .held: return buttonSide
        case .standby, .cloudStandby, .offline: return 0
        }
    }
}

enum AirSIMLiveActivityAction: String, Equatable, Sendable {
    case answer
    case reject
    case hangup
    case switchAgent
}

enum AirSIMLiveActivityActionRouting {
    static func opensApp(for transport: AirSIMCallActivityAttributes.ContentState.Transport?) -> Bool {
        transport == .bluetooth || transport == .vowlan
    }
}

enum AirSIMLiveActivityActionURL {
    static func make(action: AirSIMLiveActivityAction, callID: String) -> URL? {
        guard !callID.isEmpty else { return nil }
        var components = URLComponents()
        components.scheme = "airsim"
        components.host = "call"
        components.path = "/\(action.rawValue)"
        components.queryItems = [URLQueryItem(name: "call_id", value: callID)]
        return components.url
    }

    static func parse(_ url: URL) -> (action: AirSIMLiveActivityAction, callID: String)? {
        guard url.scheme?.lowercased() == "airsim",
              url.host?.lowercased() == "call",
              let action = AirSIMLiveActivityAction(
                rawValue: url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased()
              ),
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let callID = components.queryItems?.first(where: { $0.name == "call_id" })?.value,
              !callID.isEmpty else { return nil }
        return (action, callID)
    }
}

/// The Live Activity intent runs in the app process. AppModel installs this
/// handler so cloud/VoBLE/VoWLAN calls use the same authoritative path as the
/// in-app buttons instead of a hard-coded module address.
@MainActor
enum LiveActivityActionBridge {
    static var handler: ((AirSIMLiveActivityAction, String) async -> Bool)?
    static var agentSelectionHandler: ((String) async -> Bool)?

    static func perform(_ action: AirSIMLiveActivityAction, callID: String) async -> Bool {
        // A cold launch may still be initializing AppModel; give it a short window.
        for _ in 0..<20 {
            if let handler { return await handler(action, callID) }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return false
    }

    static func selectAgent(_ agentID: String) async -> Bool {
        guard !agentID.isEmpty else { return false }
        for _ in 0..<20 {
            if let agentSelectionHandler { return await agentSelectionHandler(agentID) }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return false
    }
}

/// 灵动岛动作只走 App 内统一处理，不再保存或猜测 Android 的控制地址。

@available(iOS 17.0, *)
struct AnswerAirSIMCallIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "接听模块来电"
    static var openAppWhenRun = false

    @Parameter(title: "通话 ID") var callID: String

    init() { callID = "" }
    init(callID: String) { self.callID = callID }

    func perform() async throws -> some IntentResult {
        guard await LiveActivityActionBridge.perform(.answer, callID: callID) else {
            throw LiveActivityActionError.appUnavailable
        }
        return .result()
    }
}

@available(iOS 17.0, *)
struct RejectAirSIMCallIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "拒绝模块来电"
    static var openAppWhenRun = false

    @Parameter(title: "通话 ID") var callID: String

    init() { callID = "" }
    init(callID: String) { self.callID = callID }

    func perform() async throws -> some IntentResult {
        guard await LiveActivityActionBridge.perform(.reject, callID: callID) else {
            throw LiveActivityActionError.appUnavailable
        }
        return .result()
    }
}

/// 待机态翻到下一页 Android Agent；通话中不翻页，避免媒体/控制会话
/// 跨设备漂移。单台设备仍可通过行内点击选择。
@available(iOS 17.0, *)
struct SwitchAirSIMAgentIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "下一页 Android Agent"
    static var openAppWhenRun = false

    init() {}

    func perform() async throws -> some IntentResult {
        guard await LiveActivityActionBridge.perform(.switchAgent, callID: "") else {
            throw LiveActivityActionError.appUnavailable
        }
        return .result()
    }
}

@available(iOS 17.0, *)
struct SelectAirSIMAgentIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "切换到这台 Android Agent"
    static var openAppWhenRun = false

    @Parameter(title: "Agent ID") var agentID: String

    init() { agentID = "" }
    init(agentID: String) { self.agentID = agentID }

    func perform() async throws -> some IntentResult {
        guard await LiveActivityActionBridge.selectAgent(agentID) else {
            throw LiveActivityActionError.appUnavailable
        }
        return .result()
    }
}

@available(iOS 17.0, *)
struct HangUpAirSIMCallIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "挂断模块通话"
    static var openAppWhenRun = false

    @Parameter(title: "通话 ID") var callID: String

    init() { callID = "" }
    init(callID: String) { self.callID = callID }

    func perform() async throws -> some IntentResult {
        guard await LiveActivityActionBridge.perform(.hangup, callID: callID) else {
            throw LiveActivityActionError.appUnavailable
        }
        return .result()
    }
}

/// Background intents use the host's existing connection/binding paths. The
/// extension never changes preferences or establishes a transport on its own.
@MainActor
enum AirSIMWidgetControlBridge {
    static var handler: ((String, String, String) async -> Bool)?
    /// Installed by the app entry point, without requiring a visible scene.
    static var bootstrap: (() -> Void)?

    static func perform(action: String, expected: String, target: String) async -> Bool {
        for _ in 0..<50 {
            guard !Task.isCancelled else { return false }
            if handler == nil { bootstrap?() }
            if let handler { return await handler(action, expected, target) }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return false
    }
}

@available(iOS 17.0, *)
struct AirSIMWidgetSwitchIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "切换 AirSIM 连接"
    static var openAppWhenRun = false
    @available(iOS 26.0, *)
    static var supportedModes: IntentModes { .background }
    @Parameter(title: "操作") var action: String
    @Parameter(title: "当前值") var expected: String
    @Parameter(title: "目标值") var target: String

    init() { action = ""; expected = ""; target = "" }
    init(action: String, expected: String, target: String) {
        self.action = action; self.expected = expected; self.target = target
    }
    func perform() async throws -> some IntentResult {
        guard await AirSIMWidgetControlBridge.perform(action: action, expected: expected, target: target) else {
            throw AirSIMWidgetSwitchError.unavailable
        }
        return .result()
    }
}

private enum AirSIMWidgetSwitchError: LocalizedError {
    case unavailable
    var errorDescription: String? { "当前不能切换。请结束通话或等待小组件刷新后重试。" }
}

private enum LiveActivityActionError: LocalizedError {
    case appUnavailable

    var errorDescription: String? {
        switch self {
        case .appUnavailable: return "请在 AirSIM App 内处理该通话"
        }
    }
}

enum LiveActivityNumberFormatter {
    private static let twoDigitCountryCodes: Set<String> = [
        "20", "27", "30", "31", "32", "33", "34", "36", "39", "40", "41", "43", "44", "45", "46", "47", "48", "49",
        "51", "52", "53", "54", "55", "56", "57", "58", "60", "61", "62", "63", "64", "65", "66", "81", "82", "84",
        "86", "90", "91", "92", "93", "94", "95", "98",
    ]
    private static let threeDigitCountryCodes: Set<String> = [
        "211", "212", "213", "216", "218", "220", "221", "222", "223", "224", "225", "226", "227", "228", "229",
        "230", "231", "232", "233", "234", "235", "236", "237", "238", "239", "240", "241", "242", "243", "244",
        "245", "246", "247", "248", "249", "250", "251", "252", "253", "254", "255", "256", "257", "258", "260",
        "261", "262", "263", "264", "265", "266", "267", "268", "269", "290", "291", "297", "298", "299",
        "350", "351", "352", "353", "354", "355", "356", "357", "358", "359", "370", "371", "372", "373", "374",
        "375", "376", "377", "378", "379", "380", "381", "382", "383", "385", "386", "387", "389",
        "420", "421", "423", "500", "501", "502", "503", "504", "505", "506", "507", "508", "509",
        "590", "591", "592", "593", "594", "595", "596", "597", "598", "599",
        "670", "672", "673", "674", "675", "676", "677", "678", "679", "680", "681", "682", "683", "685",
        "686", "687", "688", "689", "690", "691", "692", "850", "852", "853", "855", "856", "880", "886", "960",
        "961", "962", "963", "964", "965", "966", "967", "968", "970", "971", "972", "973", "974", "975", "976",
        "977", "992", "993", "994", "995", "996", "998",
    ]

    /// Show the full synced phone number. The Live Activity is the user's own
    /// active-call surface, so a masked suffix is not useful and caused wrong
    /// country-code/last-four displays.
    static func display(_ raw: String?) -> String {
        let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !trimmed.isEmpty else { return "未配置" }
        var digits = String(trimmed.filter(\.isNumber))
        guard digits.count >= 7 else { return trimmed }
        if trimmed.hasPrefix("00"), digits.hasPrefix("00") { digits.removeFirst(2) }
        return trimmed.hasPrefix("+") || trimmed.hasPrefix("00") ? "+\(digits)" : digits
    }

    private static func countryCode(_ digits: String) -> String {
        if digits.hasPrefix("1") || digits.hasPrefix("7") { return String(digits.prefix(1)) }
        let two = String(digits.prefix(2))
        if twoDigitCountryCodes.contains(two) { return two }
        let three = String(digits.prefix(3))
        if threeDigitCountryCodes.contains(three) { return three }
        return two
    }
}


// Presentation only: these cases are never encoded into an ActivityKit/APNs payload.
// “Dual local” means both local links are available, not simultaneous audio routing.
enum LiveActivityConnectionMark: CaseIterable {
    case vowlan, bluetooth, dualLocal, cloud, offline, unknown

    var title: String {
        switch self {
        case .vowlan: return "VoWLAN"
        case .bluetooth: return "VoBLE"
        case .dualLocal: return "VoWLAN + VoBLE"
        case .cloud: return "云端"
        case .offline: return "离线"
        case .unknown: return "连接方式未知"
        }
    }

    var color: Color {
        switch self {
        case .vowlan, .dualLocal: return .green
        case .bluetooth: return Color(red: 0.30, green: 0.66, blue: 1)
        case .cloud: return .cyan
        case .offline, .unknown: return .gray
        }
    }

    static func resolve(_ state: AirSIMCallActivityAttributes.ContentState) -> Self {
        if state.phase == .offline { return .offline }
        if state.phase == .cloudStandby || state.transport == .cloud { return .cloud }
        if state.vowlanOnline == true && state.bluetoothOnline == true { return .dualLocal }
        // The selected transport remains authoritative; optional flags may be absent
        // in older pushes. Never infer a selected cloud route from availability alone.
        switch state.transport {
        case .vowlan: return .vowlan
        case .bluetooth: return .bluetooth
        case .cloud: return .cloud
        case nil:
            if state.vowlanOnline == true { return .vowlan }
            if state.bluetoothOnline == true { return .bluetooth }
            if state.cloudOnline == true { return .cloud }
            return .unknown
        }
    }

    static func resolve(_ agent: AirSIMCallActivityAttributes.ContentState.AgentSummary) -> Self {
        if agent.vowlanOnline && agent.bluetoothOnline { return .dualLocal }
        if agent.vowlanOnline { return .vowlan }
        if agent.bluetoothOnline { return .bluetooth }
        if agent.cloudOnline { return .cloud }
        return .offline
    }
}

/// Shared by compact/minimal islands, the expanded badge and the device list.
/// Fixed optical bounds avoid layout jumps; shape and accessibility labels also
/// distinguish modes when color is unavailable. No animation or extra glass layer.
struct LiveActivityConnectionIcon: View {
    let mark: LiveActivityConnectionMark
    var size: CGFloat = 18

    var body: some View {
        Group {
            switch mark {
            case .vowlan:
                symbol("wifi")
            case .bluetooth:
                bluetooth(height: size)
            case .dualLocal:
                HStack(spacing: size * 0.13) {
                    Image(systemName: "wifi")
                        .font(.system(size: size * 0.72, weight: .semibold))
                    bluetooth(height: size * 0.88)
                }
            case .cloud:
                symbol("cloud")
            case .offline:
                symbol("wifi.slash")
            case .unknown:
                symbol("antenna.radiowaves.left.and.right")
            }
        }
        .foregroundStyle(mark.color)
        .frame(width: size * (mark == .dualLocal ? 1.55 : 1.25), height: size * 1.15)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(mark == .dualLocal ? "VoWLAN 与蓝牙均在线" : mark.title)
    }

    private func symbol(_ name: String) -> some View {
        Image(systemName: name)
            .font(.system(size: size, weight: .semibold))
    }

    private func bluetooth(height: CGFloat) -> some View {
        BluetoothConnectionShape()
            .stroke(style: StrokeStyle(lineWidth: max(1, height * 0.115), lineCap: .round, lineJoin: .round))
            .frame(width: height * 0.52, height: height)
    }
}

/// Bluetooth rune, drawn rather than using an unrelated radio/speaker SF Symbol.
private struct BluetoothConnectionShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.minX + rect.width * x, y: rect.minY + rect.height * y)
        }
        path.move(to: point(0.08, 0.25))
        path.addLine(to: point(0.92, 0.75))
        path.addLine(to: point(0.44, 0.98))
        path.addLine(to: point(0.44, 0.02))
        path.addLine(to: point(0.92, 0.25))
        path.addLine(to: point(0.08, 0.75))
        return path
    }
}
