import Foundation

struct AndroidBatteryReading: Codable, Equatable, Sendable {
    let percent: Int
    let charging: Bool
    let observedAtMS: Double
    enum CodingKeys: String, CodingKey { case percent, charging; case observedAtMS = "observed_at_ms" }
    init(percent: Int, charging: Bool, observedAtMS: Double) {
        self.percent = percent; self.charging = charging; self.observedAtMS = observedAtMS
    }
    init(from decoder: Decoder) throws {
        let values = try? decoder.container(keyedBy: CodingKeys.self)
        percent = (try? values?.decode(Int.self, forKey: .percent)) ?? -1
        charging = (try? values?.decode(Bool.self, forKey: .charging)) ?? false
        observedAtMS = (try? values?.decode(Double.self, forKey: .observedAtMS)) ?? 0
    }
    var observedAt: Date { Date(timeIntervalSince1970: observedAtMS / 1000) }
    func isFresh(at now: Date) -> Bool {
        let age = now.timeIntervalSince(observedAt)
        return (0...100).contains(percent) && observedAtMS.isFinite && observedAtMS > 0
            && age >= -60 && age < AirSIMWidgetSnapshot.freshness
    }
    var symbol: String {
        if charging { return "battery.100percent.bolt" }
        if percent <= 10 { return "battery.0percent" }
        if percent <= 35 { return "battery.25percent" }
        if percent <= 60 { return "battery.50percent" }
        if percent <= 85 { return "battery.75percent" }
        return "battery.100percent"
    }
}

/// Subscription-scoped signal sample. Missing or stale values are not zero bars.
struct AndroidSIMSignal: Codable, Equatable, Hashable, Sendable {
    let level: Int
    let observedAtMS: Double
    enum CodingKeys: String, CodingKey { case level; case observedAtMS = "observed_at_ms" }
    init(level: Int, observedAtMS: Double) {
        self.level = level; self.observedAtMS = observedAtMS
    }
    init(from decoder: Decoder) throws {
        let values = try? decoder.container(keyedBy: CodingKeys.self)
        level = (try? values?.decode(Int.self, forKey: .level)) ?? -1
        observedAtMS = (try? values?.decode(Double.self, forKey: .observedAtMS)) ?? 0
    }
    var expiresAt: Date { Date(timeIntervalSince1970: observedAtMS / 1000 + 300) }
    /// Retained display evidence, never proof of a currently live radio or route.
    /// A real unknown/removed sample still replaces it; do not fabricate zero bars.
    func lastKnownLevel(at date: Date) -> Int? {
        (0...4).contains(level) && observedAtMS.isFinite && observedAtMS > 0
            && date.timeIntervalSince1970 * 1000 - observedAtMS >= -60_000 ? level : nil
    }

    func freshLevel(at date: Date) -> Int? {
        let age = date.timeIntervalSince1970 * 1000 - observedAtMS
        return (0...4).contains(level) && observedAtMS.isFinite && observedAtMS > 0
            && age >= -60_000 && age < 300_000 ? level : nil
    }
}

/// Display-only SIM identity; never exports subscription IDs or Telecom handles.
struct SIMSignalSummary: Codable, Equatable, Hashable, Identifiable, Sendable {
    let id: Int
    let title: String
    let signal: AndroidSIMSignal?
    var phoneNumber: String? = nil
    var carrierName: String? = nil

    init(id: Int, title: String, signal: AndroidSIMSignal?, phoneNumber: String? = nil, carrierName: String? = nil) {
        self.id = id; self.title = title; self.signal = signal; self.phoneNumber = phoneNumber
        let carrier = carrierName?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.carrierName = carrier.flatMap { $0.isEmpty ? nil : String($0.prefix(24)) }
    }

    // Compact internal snapshot encoding keeps all visible devices' SIM rows within
    // ActivityKit's budget. Android/Relay wire models are unchanged.
    private enum Keys: String, CodingKey { case id = "i", title = "t", phoneNumber = "n", level = "l", observedAtMS = "a", carrierName = "c" }
    private enum LegacyKeys: String, CodingKey { case id, title, signal, phoneNumber, carrierName }
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: Keys.self)
        if values.contains(.id) {
            id = try values.decode(Int.self, forKey: .id)
            title = try values.decode(String.self, forKey: .title)
            phoneNumber = try values.decodeIfPresent(String.self, forKey: .phoneNumber)
            carrierName = try values.decodeIfPresent(String.self, forKey: .carrierName)
            if let level = try? values.decode(Int.self, forKey: .level),
               let observed = try? values.decode(Double.self, forKey: .observedAtMS) {
                signal = .init(level: level, observedAtMS: observed)
            } else { signal = nil }
        } else {
            let old = try decoder.container(keyedBy: LegacyKeys.self)
            id = try old.decode(Int.self, forKey: .id)
            title = try old.decode(String.self, forKey: .title)
            phoneNumber = try old.decodeIfPresent(String.self, forKey: .phoneNumber)
            carrierName = try old.decodeIfPresent(String.self, forKey: .carrierName)
            signal = try old.decodeIfPresent(AndroidSIMSignal.self, forKey: .signal)
        }
    }
    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: Keys.self)
        try values.encode(id, forKey: .id)
        try values.encode(title, forKey: .title)
        try values.encodeIfPresent(phoneNumber, forKey: .phoneNumber)
        try values.encodeIfPresent(carrierName, forKey: .carrierName)
        if let signal {
            try values.encode(signal.level, forKey: .level)
            try values.encode(signal.observedAtMS, forKey: .observedAtMS)
        }
    }

    var withoutSignal: Self { .init(id: id, title: title, signal: nil, phoneNumber: phoneNumber, carrierName: carrierName) }

    /// Unknown row identities are not physical SIM numbers; omit their badge.
    var slotBadge: String? {
        guard title.hasPrefix("SIM "), let value = Int(title.dropFirst(4)),
              (1...99).contains(value) else { return nil }
        return String(value)
    }

    var carrierLabel: String? {
        switch carrierName {
        case "中国移动": return "移动"
        case "中国联通": return "联通"
        case "中国电信": return "电信"
        case "中国广电": return "广电"
        default: return carrierName
        }
    }

    /// A missing transport response is not SIM removal. An explicit empty roster is.
    static func displayRows(live: [Self]?, cached: [Self]?, allowCached: Bool = true) -> [Self] {
        live ?? (allowCached ? cached ?? [] : []).map(\.withoutSignal)
    }
}

/// A display snapshot with masked call numbers and bounded SMS previews.
/// Never contains pairing secrets or endpoints, or authorizes a carrier command.
struct AirSIMWidgetSnapshot: Codable, Equatable, Sendable {
    static let kind = "AirSIMDeviceWidget"
    static let statusKind = "AirSIMDeviceStatusWidget"
    static let freshness: TimeInterval = 300
    static let recentRecordLimit = 5
    static func badgeText(_ count: Int) -> String? {
        count > 0 ? (count > 99 ? "99+" : String(count)) : nil
    }
    var version = 1
    var generatedAt: Date
    var devices: [Device]
    var calls: [RecentCall]
    // Optional for compatibility with snapshots saved before SMS summaries.
    var messages: [RecentMessage]? = nil
    var controls: Controls? = nil

    struct Controls: Codable, Equatable, Sendable {
        let mode: String
        let modeTitle: String
        let nextMode: String
        let nextModeTitle: String
        let currentAgentID: String
        let nextAgentID: String?
        let nextAgentName: String?
        let blockedByCall: Bool
        // Older snapshots can still be displayed, but cannot change the mode.
        let modeSelectionID: String?
    }

    struct RecentMessage: Codable, Equatable, Sendable {
        let agentID: String?
        let date: Date
        let incoming: Bool
        var contentPreview: String? = nil
        var unread: Bool? = nil

        var displayText: String { contentPreview ?? "打开查看短信内容" }
    }

    static func messagePreview(_ content: String) -> String {
        let singleLine = content.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        return singleLine.isEmpty ? "（空短信）" : String(singleLine.prefix(120))
    }

    func latestCall(for agentID: String) -> RecentCall? {
        recentCalls(for: agentID).first
    }
    func latestMessage(for agentID: String) -> RecentMessage? {
        recentMessages(for: agentID).first
    }

    /// Limit per paired device, not globally: one busy phone must not evict another's history.
    static func recentRecords<T>(_ records: [T], for agentID: String,
                                 agent: KeyPath<T, String?>, date: KeyPath<T, Date>) -> [T] {
        records.enumerated().filter { $0.element[keyPath: agent] == agentID }
            .sorted {
                let left = $0.element[keyPath: date], right = $1.element[keyPath: date]
                return left == right ? $0.offset < $1.offset : left > right
            }.prefix(recentRecordLimit).map(\.element)
    }
    func recentCalls(for agentID: String) -> [RecentCall] {
        Self.recentRecords(calls, for: agentID, agent: \.agentID, date: \.date)
    }
    func recentMessages(for agentID: String) -> [RecentMessage] {
        Self.recentRecords(messages ?? [], for: agentID, agent: \.agentID, date: \.date)
    }

    // A Relay heartbeat, a LAN observation and an authenticated BLE session can
    // coexist. Expire each separately, never reconstruct all three from transport.
    struct StatusCard: Codable, Equatable, Sendable {
        enum State: String, Codable, Sendable {
            case online, lastOnline, offline, disabled, unknown
        }
        struct Link: Codable, Equatable, Sendable {
            let state: State
            let observedAt: Date?

            func value(at date: Date) -> State {
                if state == .disabled { return .disabled }
                guard let observedAt else { return .unknown }
                let age = date.timeIntervalSince(observedAt)
                return age >= -60 && age < AirSIMWidgetSnapshot.freshness ? state : .unknown
            }
        }

        let brand: String
        let agentTitle: String
        let wlan: Link
        let bluetooth: Link
        let cloud: Link
        // Only offsets in the accompanying sorted SIM display rows. No Telecom IDs.
        var callRow: Int? = nil
        var embeddedRows: [Int] = []

        var observations: [Date] { [wlan, bluetooth, cloud].compactMap(\.observedAt) }

        func hasSamePresentation(as other: Self, at date: Date) -> Bool {
            brand == other.brand && agentTitle == other.agentTitle &&
                callRow == other.callRow && embeddedRows == other.embeddedRows &&
                wlan.value(at: date) == other.wlan.value(at: date) &&
                bluetooth.value(at: date) == other.bluetooth.value(at: date) &&
                cloud.value(at: date) == other.cloud.value(at: date)
        }
    }

    struct Device: Codable, Equatable, Identifiable, Sendable {
        let id: String
        let name: String
        let transport: String
        let recentlyReachable: Bool
        let observedAt: Date?
        var simSignals: [SIMSignalSummary]? = nil
        var phoneNumber: String? = nil
        var batteryPercent: Int? = nil
        var battery: AndroidBatteryReading? = nil
        var unreadMessages: Int? = nil
        var unseenMissedCalls: Int? = nil
        var statusCard: StatusCard? = nil

        // Keep the calling SIM visible even on an eSIM device with many lines.
        func visibleLines(limit: Int) -> [SIMSignalSummary] {
            let lines = simSignals ?? []
            guard limit > 0 else { return [] }
            guard lines.count > limit, let selected = statusCard?.callRow,
                  let index = lines.firstIndex(where: { $0.id == selected }), index >= limit
            else { return Array(lines.prefix(limit)) }
            return Array(lines.prefix(limit - 1)) + [lines[index]]
        }

        func statusTimelineDates(from now: Date) -> [Date] {
            var dates = (statusCard?.observations ?? []).map { $0.addingTimeInterval(AirSIMWidgetSnapshot.freshness) }
            if let battery { dates.append(battery.observedAt.addingTimeInterval(AirSIMWidgetSnapshot.freshness)) }
            dates += (simSignals ?? []).compactMap { $0.signal?.expiresAt }
            // Coalesce subsecond samples and cross the expiry boundary even
            // after converting millisecond timestamps to Foundation dates.
            let expirations = dates.filter { $0 > now && $0.timeIntervalSince(now) <= 360 }
                .map { Date(timeIntervalSince1970: ceil($0.timeIntervalSince1970)) }
            return [now] + Set(expirations).sorted()
        }

        func hasSameCard(as old: Self, at now: Date) -> Bool {
            guard id == old.id, name == old.name, phoneNumber == old.phoneNumber,
                  simSignals?.map(\.withoutSignal) == old.simSignals?.map(\.withoutSignal),
                  simSignals?.map({ $0.signal?.freshLevel(at: now) }) == old.simSignals?.map({ $0.signal?.freshLevel(at: now) }),
                  battery?.percent == old.battery?.percent, battery?.charging == old.battery?.charging,
                  battery?.isFresh(at: now) == old.battery?.isFresh(at: now) else { return false }
            if let statusCard, let previous = old.statusCard {
                return statusCard.hasSamePresentation(as: previous, at: now)
            }
            return statusCard == old.statusCard
        }

        func isFresh(at date: Date) -> Bool {
            guard let observedAt else { return false }
            return date.timeIntervalSince(observedAt) >= -60
                && date.timeIntervalSince(observedAt) < AirSIMWidgetSnapshot.freshness
        }
        func status(at date: Date) -> String {
            guard isFresh(at: date) else { return "状态待刷新" }
            return recentlyReachable ? "最近在线" : "未连接"
        }
    }
    struct RecentCall: Codable, Equatable, Identifiable, Sendable {
        let id: String
        let agentID: String?
        let maskedNumber: String
        let date: Date
        let incoming: Bool
        let missed: Bool
        var unseen: Bool? = nil
    }
    static var empty: Self { .init(generatedAt: .distantPast, devices: [], calls: []) }
    func statusDevice() -> Device? {
        guard let id = controls?.currentAgentID, !id.isEmpty else { return devices.first }
        return devices.first { $0.id == id }
    }

    static func statusPreview(at now: Date = Date()) -> Device {
        let stamp = now.timeIntervalSince1970 * 1000
        return .init(id: "preview-xiaomi", name: "Xiaomi M2004J19C", transport: "VoWLAN",
                     recentlyReachable: true, observedAt: now,
                     simSignals: [.init(id: 0, title: "SIM 1", signal: .init(level: 4, observedAtMS: stamp),
                                        phoneNumber: "+86 138 •••• 6028", carrierName: "中国电信")],
                     battery: .init(percent: 83, charging: false, observedAtMS: stamp),
                     statusCard: .init(brand: "xiaomi", agentTitle: "Standalone",
                                       wlan: .init(state: .online, observedAt: now),
                                       bluetooth: .init(state: .offline, observedAt: now),
                                       cloud: .init(state: .lastOnline, observedAt: now),
                                       callRow: 0))
    }
    static func mask(_ number: String?) -> String {
        let digits = (number ?? "").filter(\.isNumber)
        guard digits.count >= 7 else { return "号码已隐藏" }
        return "\(digits.prefix(3)) •••• \(digits.suffix(4))"
    }
    /// Future entries turn old observations neutral even when the app sleeps.
    func expirationDates(after now: Date) -> [Date] {
        Array(Set((devices.compactMap { $0.observedAt?.addingTimeInterval(Self.freshness) }
                   + devices.compactMap { $0.battery?.observedAt.addingTimeInterval(Self.freshness) }
                   + devices.flatMap { ($0.simSignals ?? []).compactMap { $0.signal?.expiresAt } })
            .filter { $0 > now })).sorted()
    }
    static func preview(at now: Date = Date()) -> Self {
        .init(generatedAt: now, devices: [
            .init(id: "preview-galaxy", name: "Galaxy", transport: "VoWLAN", recentlyReachable: true,
                  observedAt: now, simSignals: [
                    .init(id: 0, title: "SIM 1", signal: .init(level: 4, observedAtMS: now.timeIntervalSince1970 * 1000)),
                    .init(id: 1, title: "SIM 2", signal: .init(level: 2, observedAtMS: now.timeIntervalSince1970 * 1000))
                  ], batteryPercent: 82,
                  battery: .init(percent: 82, charging: false, observedAtMS: now.timeIntervalSince1970 * 1000)),
            .init(id: "preview-redmi", name: "Redmi", transport: "VoBLE", recentlyReachable: true,
                  observedAt: now.addingTimeInterval(-36000))
        ], calls: [
            .init(id: "example-1", agentID: "preview-galaxy", maskedNumber: "138 •••• 6028",
                  date: now.addingTimeInterval(-1500), incoming: false, missed: false),
            .init(id: "example-2", agentID: "preview-redmi", maskedNumber: "186 •••• 7720",
                  date: now.addingTimeInterval(-3600), incoming: true, missed: true)
        ], messages: [
            .init(agentID: "preview-galaxy", date: now.addingTimeInterval(-600), incoming: true,
                  contentPreview: "快递已送达，请及时查收。")
        ], controls: .init(mode: "vowlan", modeTitle: "VoWLAN", nextMode: "bluetooth",
                          nextModeTitle: "蓝牙", currentAgentID: "preview-galaxy",
                          nextAgentID: "preview-redmi", nextAgentName: "Redmi", blockedByCall: false,
                          modeSelectionID: "vowlan:preview"))
    }
}

struct AirSIMWidgetStore {
    let fileURL: URL?
    init(fileURL: URL? = nil) {
        if let fileURL { self.fileURL = fileURL; return }
        guard let group = Bundle.main.object(forInfoDictionaryKey: "AirSIMWidgetAppGroup") as? String,
              group.hasPrefix("group."), !group.contains("$("),
              let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)
        else { self.fileURL = nil; return }
        self.fileURL = container.appendingPathComponent("widget-snapshot-v1.json")
    }
    func load() -> AirSIMWidgetSnapshot {
        guard let fileURL, let data = try? Data(contentsOf: fileURL), data.count < 256_000,
              let snapshot = try? JSONDecoder().decode(AirSIMWidgetSnapshot.self, from: data),
              snapshot.version == 1 else { return .empty }
        return snapshot
    }
    @discardableResult
    func save(_ snapshot: AirSIMWidgetSnapshot) -> Bool {
        guard let fileURL else { return false }
        do {
            let data = try JSONEncoder().encode(snapshot)
            try data.write(to: fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            return true
        } catch { return false }
    }
}

enum AirSIMWidgetDestination: String, CaseIterable {
    case status, deviceInfo, dial, messages, contacts, recents
    func url(agentID: String? = nil) -> URL {
        var c = URLComponents()
        c.scheme = "airsim"; c.host = "widget"; c.path = "/" + rawValue
        if let agentID { c.queryItems = [.init(name: "agent", value: agentID)] }
        return c.url!
    }
    static func parse(_ url: URL) -> (destination: Self, agentID: String?)? {
        guard url.scheme?.lowercased() == "airsim", url.host == "widget",
              url.user == nil, url.password == nil, url.port == nil,
              let destination = Self(rawValue: String(url.path.dropFirst())),
              let c = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        let id = c.queryItems?.first(where: { $0.name == "agent" })?.value
        return (destination, id)
    }
}
