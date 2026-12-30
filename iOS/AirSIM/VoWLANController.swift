import Foundation
import Network

struct VoWLANEndpoint: Equatable, Hashable, Sendable {
    let host: String
    let controlPort: UInt16
    let pcmPort: UInt16
    let usesTLS: Bool

    init(host: String, controlPort: UInt16, pcmPort: UInt16, usesTLS: Bool = false) throws {
        let validHost = usesTLS ? RemoteDirectHost.isValid(host) : Self.permitsDirectIPv4(host)
        let minimumPort: UInt16 = usesTLS ? 1 : 1024
        guard validHost, controlPort >= minimumPort, pcmPort >= minimumPort else {
            throw VoWLANControllerError.invalidAdvertisement
        }
        self.host = host
        self.controlPort = controlPort
        self.pcmPort = pcmPort
        self.usesTLS = usesTLS
    }

    var controlBaseURL: URL { URL(string: "\(usesTLS ? "https" : "http")://\(host):\(controlPort)/")! }

    static func permitsDirectIPv4(_ host: String) -> Bool {
        VoWLANNetworkRoutePolicy.permitsDirectIPv4(host)
    }
}

struct VoWLANManualRoute: Codable, Equatable, Sendable {
    let agentID: String
    let host: String
    let controlPort: UInt16
    let pcmPort: UInt16
    // Optional for compatibility with routes saved by older releases.
    var tls: Bool? = nil
    var isRemote: Bool { tls == true }
    var endpoint: VoWLANEndpoint? {
        try? .init(host: host, controlPort: controlPort, pcmPort: pcmPort, usesTLS: isRemote)
    }
}

enum RemoteDirectConfiguration {
    static func route(agentID: String, host: String, controlPort: String, pcmPort: String) throws -> VoWLANManualRoute {
        let host = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        func port(_ text: String) -> UInt16? {
            let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty, value.utf8.allSatisfy({ (48...57).contains($0) }),
                  let result = UInt16(value), result > 0 else { return nil }
            return result
        }
        guard !agentID.isEmpty, RemoteDirectHost.isValid(host),
              let control = port(controlPort), let pcm = port(pcmPort) else {
            throw RemoteDirectError.invalidAddress
        }
        return VoWLANManualRoute(agentID: agentID, host: host, controlPort: control, pcmPort: pcm, tls: true)
    }
}

enum RemoteDirectError: LocalizedError {
    case invalidAddress, callInProgress
    var errorDescription: String? {
        switch self {
        case .invalidAddress: return "请填写有效域名（不含 https:// 或路径）及 1–65535 的控制、音频端口"
        case .callInProgress: return "请先结束当前通话，再更改自建域名直连"
        }
    }
}

enum VoWLANManualRouteStore {
    private static let key = "AirSIM.manualDirectRoutes.v1"
    static func routes(defaults: UserDefaults = .standard) -> [VoWLANManualRoute] {
        guard let data = defaults.data(forKey: key),
              let routes = try? JSONDecoder().decode([VoWLANManualRoute].self, from: data) else { return [] }
        return routes.filter { route in
            !route.agentID.isEmpty && route.endpoint.map {
                !VoWLANPairingRecordStore.isExcluded(agentID: route.agentID, endpoint: $0, defaults: defaults)
            } == true
        }
    }
    static func save(_ route: VoWLANManualRoute, defaults: UserDefaults = .standard) throws {
        guard !route.agentID.isEmpty, route.endpoint != nil else { throw VoWLANControllerError.invalidAdvertisement }
        var values = routes(defaults: defaults).filter { $0.agentID != route.agentID || $0.isRemote != route.isRemote }
        values.append(route)
        defaults.set(try JSONEncoder().encode(values), forKey: key)
    }
    static func remove(agentID: String, defaults: UserDefaults = .standard) {
        let values = routes(defaults: defaults).filter { $0.agentID != agentID }
        defaults.set(try? JSONEncoder().encode(values), forKey: key)
    }
    static func removeEndpoint(agentID: String, endpoint: VoWLANEndpoint, defaults: UserDefaults = .standard) {
        let target = VoWLANPairingRecord.Endpoint(endpoint)
        let values = routes(defaults: defaults).filter {
            $0.agentID != agentID || $0.endpoint.map { !VoWLANPairingRecord.Endpoint($0).matches(target) } == true
        }
        defaults.set(try? JSONEncoder().encode(values), forKey: key)
    }
    static func removeRemote(agentID: String, defaults: UserDefaults = .standard) {
        let values = routes(defaults: defaults).filter { $0.agentID != agentID || !$0.isRemote }
        defaults.set(try? JSONEncoder().encode(values), forKey: key)
    }
    static func selected(defaults: UserDefaults = .standard) -> VoWLANManualRoute? {
        let bound = AndroidAgentBindingPreference.selected(defaults: defaults)
        let candidates = routes(defaults: defaults).filter {
            PairedAndroidDeviceStore.permits($0.agentID, defaults: defaults) && (bound == nil || $0.agentID == bound)
        }
        return candidates.last(where: { !$0.isRemote }) ?? candidates.last
    }
}

struct VoWLANDiscoveredAgent: Equatable, Identifiable, Sendable {
    let id: String
    let endpoint: VoWLANEndpoint
    let deviceName: String
    let manufacturer: String?
    let model: String?
    let phoneNumber: String?
    let agentKind: String?
    /// Android advertises an additional Tailscale/overlay listener in the same Bonjour
    /// record. It is used only after the LAN endpoint fails a signed health probe.
    let alternateEndpoint: VoWLANEndpoint?

    init(id: String, endpoint: VoWLANEndpoint, deviceName: String,
         manufacturer: String?, model: String?, phoneNumber: String?, agentKind: String?,
         alternateEndpoint: VoWLANEndpoint? = nil) {
        self.id = id
        self.endpoint = endpoint
        self.deviceName = deviceName
        self.manufacturer = manufacturer
        self.model = model
        self.phoneNumber = phoneNumber
        self.agentKind = agentKind
        self.alternateEndpoint = alternateEndpoint
    }

    func refreshed(with identity: VoWLANHealthIdentity) -> Self {
        Self(id: identity.agentID?.isEmpty == false ? identity.agentID! : id,
             endpoint: endpoint,
             deviceName: identity.deviceName?.isEmpty == false ? identity.deviceName! : deviceName,
             manufacturer: identity.manufacturer ?? manufacturer, model: identity.model ?? model,
             phoneNumber: identity.phoneNumber?.isEmpty == false ? identity.phoneNumber : nil,
             agentKind: identity.agentKind ?? agentKind,
             alternateEndpoint: alternateEndpoint)
    }
}

struct VoWLANHealthIdentity: Decodable {
    var battery: AndroidBatteryReading? = nil
    let ok: Bool
    let agentID: String?
    let agentKind: String?
    let deviceName: String?
    let manufacturer: String?
    let model: String?
    let phoneNumber: String?
    var identityProof: String? = nil
    var canonicalCallIDs: Bool? = nil
    var callScopedPCMVersion: Int? = nil
    var simSlots: [AndroidSIMSlot]? = nil

    enum CodingKeys: String, CodingKey {
        case battery
        case ok
        case agentID = "agent_id"
        case agentKind = "agent_kind"
        case deviceName = "device_name"
        case manufacturer, model
        case phoneNumber = "phone_number"
        case identityProof = "identity_proof"
        case canonicalCallIDs = "canonical_call_ids"
        case callScopedPCMVersion = "call_scoped_pcm_version"
        case simSlots = "sim_slots"
    }
}

enum VoWLANNetworkChangePolicy {
    /// A PushKit ringing notification is not a locked media route. Recovery
    /// must still discover/authenticate the gateway before the user can answer.
    static func preservesCallRoute(state: CallLifecycleState, transportLocked: Bool, cloudCallActive: Bool) -> Bool {
        state == .active || (transportLocked && state.representsCall) || cloudCallActive
    }

    /// A network change invalidates cached LAN liveness, not saved pairing
    /// candidates: RFC1918 addresses can also belong to a VPN.
    static func discardsLocalRoute(host: String, isLocalSubnet: Bool, callInProgress: Bool) -> Bool {
        // After DHCP changes subnet, the old 192.168/10 address is no longer in
        // the current local subnet; usesSystemRouting would call it a "system"
        // route and preserve a dead LAN IP. Only 100.64/10 overlay routes are
        // recognisable as overlay routes without additional route metadata.
        // All other direct routes need their cached liveness invalidated.
        !callInProgress && !VoWLANNetworkRoutePolicy.isOverlayHost(host)
    }

    /// Invalidating online state must not delete a paired route candidate. Other
    /// VPNs use RFC1918 addresses too; there may be no Bonjour on the new path.
    /// Every restored candidate still needs a fresh signed identity check.
    static func manualCandidates(_ routes: [VoWLANManualRoute]) -> [VoWLANManualRoute] {
        routes.filter { !$0.agentID.isEmpty && $0.endpoint != nil }
    }
}

struct VoWLANProbeAttempts {
    private var visited = Set<VoWLANEndpoint>()

    mutating func begin(_ endpoint: VoWLANEndpoint) -> Bool {
        visited.insert(endpoint).inserted
    }

    func permits(_ endpoint: VoWLANEndpoint) -> Bool { !visited.contains(endpoint) }
}

enum VoWLANRouteCandidates {
    /// Two different Android hotspots can reuse the same private IP and ports.
    /// Array order cannot decide which device's credential to use.
    static func ownerID(candidates: Set<String>, bound: String?, verified: String?) -> String? {
        if let verified {
            guard bound == nil || bound == verified,
                  candidates.isEmpty || candidates.contains(verified) else { return nil }
            return verified
        }
        if let bound { return candidates.contains(bound) ? bound : nil }
        return candidates.count == 1 ? candidates.first : nil
    }

    /// One Android service can have two local listeners with different port pairs.
    /// Keep both until subnet selection, retaining the overlay as a separate fallback.
    static func advertisedAgents(_ field: (String) -> String?) -> [VoWLANDiscoveredAgent] {
        func endpoint(_ prefix: String) -> VoWLANEndpoint? {
            guard let host = field(prefix + "host"),
                  let control = field(prefix + "control_port").flatMap(UInt16.init),
                  let pcm = field(prefix + "pcm_port").flatMap(UInt16.init) else { return nil }
            return try? VoWLANEndpoint(host: host, controlPort: control, pcmPort: pcm)
        }
        guard field("v") == "1", let primary = endpoint("") else { return [] }
        let id = field("agent_id").flatMap { $0.isEmpty ? nil : $0 }
        let name = field("device_name")?.trimmingCharacters(in: .whitespacesAndNewlines)
        let overlay = endpoint("alt_").flatMap { $0.host != primary.host ? $0 : nil }
        var listeners = [primary]
        // A legacy synthetic ID is bound to one address. Never merge other
        // advertised LAN addresses into it without a stable Android agent ID.
        if id != nil, let lan = endpoint("lan_"), lan.host != primary.host, lan.host != overlay?.host,
           !VoWLANNetworkRoutePolicy.isOverlayHost(lan.host) {
            listeners.append(lan)
        }
        return listeners.map {
            VoWLANDiscoveredAgent(
                id: id ?? "vowlan-\(primary.host)-\(primary.controlPort)",
                endpoint: $0, deviceName: name?.isEmpty == false ? name! : "Android 手机",
                manufacturer: field("manufacturer"), model: field("model"), phoneNumber: nil,
                agentKind: field("agent_kind"), alternateEndpoint: overlay)
        }
    }

    /// Use the same order for a just-failed probe and for a route already in
    /// backoff. A TXT record only supplies candidates, never a verified route.
    static func fallback(agentID: String?, advertised: [VoWLANDiscoveredAgent],
                         manual: [VoWLANManualRoute], permits: (VoWLANEndpoint) -> Bool,
                         canProbeLAN: (VoWLANEndpoint) -> Bool) -> VoWLANDiscoveredAgent? {
        guard let agentID, !agentID.isEmpty else { return nil }
        let samePhone = advertised.filter { $0.id == agentID }
        let overlays = samePhone.compactMap(\.alternateEndpoint).filter(permits).map {
            VoWLANManualRoute(agentID: agentID, host: $0.host, controlPort: $0.controlPort, pcmPort: $0.pcmPort)
        }
        let saved = manual.filter { $0.agentID == agentID && $0.endpoint.map(permits) == true }
        return merge(discovered: samePhone.filter { permits($0.endpoint) }, manual: overlays + saved,
                     live: [], preferred: nil, canProbeLAN: canProbeLAN).first
    }

    /// The legacy manual store keeps only one plaintext address per agent.
    /// Recover every saved private address too, including older Tailnet pairings.
    /// Historical TLS entries are not enabled unless explicitly configured.
    static func savedRoutes(manual: [VoWLANManualRoute], pairings: [VoWLANPairingRecord],
                            permitsAgent: (String) -> Bool,
                            permitsEndpoint: (String, VoWLANEndpoint) -> Bool) -> [VoWLANManualRoute] {
        var result: [VoWLANManualRoute] = []
        func append(_ route: VoWLANManualRoute) {
            guard permitsAgent(route.agentID), let endpoint = route.endpoint,
                  permitsEndpoint(route.agentID, endpoint),
                  !result.contains(where: { $0.agentID == route.agentID && $0.endpoint == endpoint }) else { return }
            result.append(route)
        }
        for route in manual { append(route) }
        for record in pairings {
            for endpoint in record.endpoints.reversed().compactMap(\.endpoint) where !endpoint.usesTLS {
                append(.init(agentID: record.agentID, host: endpoint.host,
                    controlPort: endpoint.controlPort, pcmPort: endpoint.pcmPort))
            }
        }
        return result
    }

    private static func priority(_ endpoint: VoWLANEndpoint,
                                 canProbeLAN: (VoWLANEndpoint) -> Bool) -> Int {
        if endpoint.usesTLS { return 3 }
        if VoWLANNetworkRoutePolicy.isOverlayHost(endpoint.host) { return 1 }
        return canProbeLAN(endpoint) ? 0 : 2
    }

    static func orderedRoutes(_ routes: [VoWLANManualRoute],
                              canProbeLAN: (VoWLANEndpoint) -> Bool) -> [VoWLANManualRoute] {
        routes.enumerated().filter { $0.element.endpoint != nil }.sorted {
            let lhs = priority($0.element.endpoint!, canProbeLAN: canProbeLAN)
            let rhs = priority($1.element.endpoint!, canProbeLAN: canProbeLAN)
            return lhs == rhs ? $0.offset < $1.offset : lhs < rhs
        }.map(\.element)
    }

    /// A saved route for the same phone at a different address (typically Tailscale)
    /// is the fallback when the current LAN route stops responding.
    static func alternateManualRoute(
        _ routes: [VoWLANManualRoute], agentID: String?, failed: VoWLANEndpoint,
        attempted: Set<VoWLANEndpoint> = []
    ) -> VoWLANManualRoute? {
        guard let agentID else { return nil }
        return routes.first {
            $0.agentID == agentID && $0.endpoint != nil && $0.endpoint != failed
                && $0.endpoint.map { !attempted.contains($0) } == true
        }
    }

    static func cachedLANAgents(pairings: [VoWLANPairingRecord], manual: [VoWLANManualRoute],
                                canProbeLAN: (VoWLANEndpoint) -> Bool) -> [VoWLANDiscoveredAgent] {
        let agentsWithTailnet = Set(manual.filter { VoWLANNetworkRoutePolicy.isOverlayHost($0.host) }.map(\.agentID))
        return pairings.compactMap { pairing in
            guard agentsWithTailnet.contains(pairing.agentID),
                  let endpoint = pairing.endpoints.compactMap(\.endpoint).last(where: {
                      !$0.usesTLS && !VoWLANNetworkRoutePolicy.isOverlayHost($0.host) && canProbeLAN($0)
                  }) else { return nil }
            return VoWLANDiscoveredAgent(id: pairing.agentID, endpoint: endpoint,
                deviceName: pairing.deviceName ?? "Android 手动直连",
                manufacturer: nil, model: nil, phoneNumber: nil, agentKind: nil)
        }
    }

    static func merge(discovered: [VoWLANDiscoveredAgent], manual: [VoWLANManualRoute],
                      live: [VoWLANDiscoveredAgent], preferred: VoWLANEndpoint?,
                      canProbeLAN: (VoWLANEndpoint) -> Bool = { LocalWiFiSubnet.contains($0.host) }) -> [VoWLANDiscoveredAgent] {
        var agents = Dictionary(discovered.map { ($0.id, $0) }, uniquingKeysWith: { first, next in
            // Bonjour comes first, but a stale/off-subnet or backed-off address
            // must not hide an eligible same-device LAN address from pairing history.
            canProbeLAN(first.endpoint) || !canProbeLAN(next.endpoint) ? first : next
        })
        for route in orderedRoutes(manual, canProbeLAN: canProbeLAN) {
            guard let endpoint = route.endpoint else { continue }
            if let existing = agents[route.agentID], preferred != endpoint {
                // Multiple saved endpoints must not make a stale LAN address
                // hide Tailnet, or make Tailnet hide a currently reachable LAN.
                guard existing.endpoint != preferred,
                      priority(endpoint, canProbeLAN: canProbeLAN)
                        < priority(existing.endpoint, canProbeLAN: canProbeLAN) else { continue }
            }
            agents[route.agentID] = live.first { $0.id == route.agentID && $0.endpoint == endpoint }
                ?? VoWLANDiscoveredAgent(id: route.agentID, endpoint: endpoint, deviceName: "Android 手动直连",
                    manufacturer: nil, model: nil, phoneNumber: nil, agentKind: nil)
        }
        // A verified/locked cached LAN address need not be in the manual store.
        // Preserve it across newer Bonjour results, without resurrecting an agent
        // that no longer has any permitted candidate in this merge.
        if let preferred, let active = live.first(where: { $0.endpoint == preferred }),
           agents[active.id] != nil {
            agents[active.id] = active
        }
        return agents.values.sorted { $0.id < $1.id }
    }
}

struct VoWLANProbeGeneration {
    private var value: UInt64 = 0
    mutating func begin() -> UInt64 { value &+= 1; return value }
    func accepts(_ generation: UInt64) -> Bool { generation == value }
}

/// Owns a health-probe operation independently of its UI/watchdog caller.
@MainActor
final class VoWLANProbeFlight {
    private struct Active {
        let id: UUID
        let epoch: UInt64
        let endpoint: VoWLANEndpoint
        let task: Task<Void, Never>
    }
    private var active: Active?
    var isRunning: Bool { active != nil }

    func cancel() {
        active?.task.cancel()
        active = nil
    }

    func run(epoch: UInt64, endpoint: VoWLANEndpoint, operation: @escaping @MainActor () async -> Void) async {
        if let active, active.epoch == epoch, active.endpoint == endpoint {
            await active.task.value
            return
        }
        cancel()
        let id = UUID()
        let task = Task { @MainActor in await operation() }
        active = Active(id: id, epoch: epoch, endpoint: endpoint, task: task)
        await task.value
        if active?.id == id { active = nil }
    }
}

enum VoWLANAvailability: Equatable, Sendable {
    case unpaired
    case discovering
    case discovered(VoWLANEndpoint, at: Date)
    case verified(VoWLANEndpoint, at: Date)
    case unavailable(String)

    var endpoint: VoWLANEndpoint? {
        switch self {
        case let .discovered(value, _), let .verified(value, _): return value
        default: return nil
        }
    }

    func isReady(at now: Date = Date()) -> Bool {
        guard case let .verified(_, verifiedAt) = self else { return false }
        return now.timeIntervalSince(verifiedAt) >= 0 && now.timeIntervalSince(verifiedAt) <= 10
    }

    var isOnlineForDisplay: Bool {
        if case .verified = self { return true }
        return false
    }

    /// 拨号动作会在真正发起前重新执行签名健康检查，因此 UI 只需确认该端点
    /// 曾验证成功；不能用 10 秒的严格建链时效永久禁用拨号按钮。
    var allowsCallAttempt: Bool { isOnlineForDisplay }
}

/// Rediscovery is not a disconnect. A verified endpoint stays online in the
/// UI while a stale health proof is refreshed; only a failed probe may revoke it.
enum VoWLANReprobeDisplayPolicy {
    static func preservesVerified(_ availability: VoWLANAvailability,
                                  for endpoint: VoWLANEndpoint,
                                  identityResolved: Bool) -> Bool {
        availability.endpoint == endpoint && availability.isOnlineForDisplay && identityResolved
    }
}

/// Coalesce empty Bonjour snapshots without extending the grace period.
/// Cancellation releases the slot synchronously, before another snapshot can arrive.
@MainActor
final class VoWLANDisappearanceCheck {
    private(set) var pending: Task<Void, Never>?

    func cancel() {
        pending?.cancel()
        pending = nil
    }

    func schedule(after delay: Duration = .seconds(8), check: @escaping @MainActor () async -> Void) {
        guard pending == nil else { return }
        pending = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: delay) } catch { return }
            guard !Task.isCancelled, let self else { return }
            // Clear before awaiting the probe. An older callback must never
            // remove a newer timer scheduled while its probe was in flight.
            self.pending = nil
            await check()
        }
    }
}

enum ConnectionStatusHeadline {
    static func title(summary: ModuleConnectionSummary, vowlanOnline: Bool) -> String {
        if vowlanOnline { return "VoWLAN 在线" }
        switch summary {
        case .localOnline: return L10n.t("在线")
        case .localOnlineNoService: return "在线 · 蜂窝无服务"
        case .cloudOnly: return "云端在线 · 网络重连中"
        case .offline: return L10n.t("离线")
        }
    }
}

enum ModuleConnectionPresentationLevel: Equatable {
    case online
    case warning
    case cloud
    case offline
}

struct ModuleConnectionPresentation: Equatable {
    let title: String
    let routeTitle: String
    let description: String
    let level: ModuleConnectionPresentationLevel
    let systemImage: String

    static func make(
        summary: ModuleConnectionSummary,
        vowlanOnline: Bool,
        reconnecting: Bool,
        message: String?
    ) -> Self {
        if vowlanOnline {
            return Self(
                title: "VoWLAN 在线",
                routeTitle: "同一 Wi-Fi / 三星热点",
                description: "VoWLAN 已连接，状态会自动刷新",
                level: .online,
                systemImage: "wifi"
            )
        }
        switch summary {
        case .localOnline:
            return Self(
                title: "模块在线", routeTitle: "局域网直连",
                description: message ?? "本地网络已连接，状态会自动刷新",
                level: .online, systemImage: "checkmark.circle.fill"
            )
        case .localOnlineNoService:
            return Self(
                title: "模块在线 · 无服务", routeTitle: "本地网络已连接",
                description: message ?? "本地网络已连接，蜂窝网络正在自动恢复",
                level: .warning, systemImage: "antenna.radiowaves.left.and.right.slash"
            )
        case .cloudOnly:
            return Self(
                title: "云端在线", routeTitle: "公网 Relay",
                description: message ?? "本地网络中断，模块仍可通过公网接收来电和短信",
                level: .cloud, systemImage: "icloud.fill"
            )
        case .offline:
            return Self(
                title: reconnecting ? "正在重新连接" : "模块离线",
                routeTitle: reconnecting ? "正在恢复连接" : "连接不可用",
                description: message ?? "请检查 Android 供电、蜂窝网络与局域网连接",
                level: reconnecting ? .warning : .offline,
                systemImage: reconnecting ? "arrow.triangle.2.circlepath" : "exclamationmark.triangle.fill"
            )
        }
    }
}

enum PushRegistrationRouteSelector {
    static func select<Route>(primary: Route, verifiedVoWLAN: Route?) -> Route {
        verifiedVoWLAN ?? primary
    }
}

enum VoWLANStatusCopy {
    static func text(for availability: VoWLANAvailability, activeCall: Bool = false) -> String {
        if activeCall { return "通话中（VoWLAN）" }
        switch availability {
        case .unpaired: return "未配对"
        case .discovering: return "正在发现"
        case .discovered: return "已发现，正在验证"
        case .verified: return "VoWLAN 就绪"
        case let .unavailable(reason):
            return reason.contains("局域网已断开") ? "局域网已断开 · 已回退云端（下一通）" : reason
        }
    }
}

enum VoWLANControllerError: LocalizedError {
    case invalidAdvertisement
    case notDiscovered
    case notPaired
    case authenticationFailed

    var errorDescription: String? {
        switch self {
        case .invalidAdvertisement: return "VoWLAN 广播内容无效"
        case .notDiscovered: return "尚未发现三星 VoWLAN"
        case .notPaired: return "VoWLAN 尚未配对"
        case .authenticationFailed: return "VoWLAN 鉴权失败"
        }
    }
}

@MainActor
enum VoWLANProbeRecovery {
    static func run<Value>(_ operation: () async throws -> Value) async throws -> Value {
        do {
            return try await operation()
        } catch {
            guard isDefunctConnection(error) else { throw error }
            try? await Task.sleep(for: .milliseconds(200))
            return try await operation()
        }
    }

    static func userFacingMessage(for error: Error) -> String {
        if isDefunctConnection(error) {
            return "VoWLAN 连接已失效，请保持 iPhone 与三星处于同一局域网"
        }
        return error.localizedDescription
    }

    private static func isDefunctConnection(_ error: Error) -> Bool {
        let message = error.localizedDescription.lowercased()
        return message.contains("defunctconnection")
            || message.contains("defunct connection")
            || message.contains("65569")
    }
}

struct VoWLANBrowserLifecycle {
    private(set) var generation: UInt64 = 0
    private(set) var isRunning = false

    mutating func startIfNeeded() -> UInt64? {
        guard !isRunning else { return nil }
        return begin()
    }

    mutating func restart() -> UInt64 { begin() }

    mutating func stop() {
        generation &+= 1
        isRunning = false
    }

    mutating func markFailed(_ candidate: UInt64) -> Bool {
        guard accepts(candidate) else { return false }
        isRunning = false
        return true
    }

    func accepts(_ candidate: UInt64) -> Bool {
        isRunning && generation == candidate
    }

    private mutating func begin() -> UInt64 {
        generation &+= 1
        isRunning = true
        return generation
    }
}

/// A transient VPN route change can invalidate a successful probe without changing
/// Bonjour's result set. Keep retrying the saved endpoint, but bound retries when
/// the phone is genuinely offline.
struct VoWLANRecoveryGate {
    private var nextAttemptAt = Date.distantPast

    mutating func shouldAttempt(for availability: VoWLANAvailability, at now: Date) -> Bool {
        // Compare scalar timestamps: Xcode 27.2 emits a weak Date.>= import
        // that resolves to null on some 27.2 beta runtimes (see crash-162 analysis).
        guard availability != .unpaired, !availability.isOnlineForDisplay,
              now.timeIntervalSinceReferenceDate >= nextAttemptAt.timeIntervalSinceReferenceDate else { return false }
        nextAttemptAt = now.addingTimeInterval(10)
        return true
    }

    mutating func reset() { nextAttemptAt = .distantPast }
}

/// Route observations are process-local, never stored as pairing identity.
struct VoWLANNetworkPathGate {
    private var observed = false
    private var previousAvailable = false
    private var previousRoute = ""

    /// The directory already authenticates saved routes in the background.
    /// On cellular, waiting for every off-LAN candidate can exceed CallKit's
    /// dial deadline. Verified VPN routes still participate in selection.
    func shouldAwaitDiscovery(mode: AirSIMConnectionMode, cloudTargetKnown: Bool) -> Bool {
        let policy = ConnectionModeRuntimePolicy(mode: mode)
        return policy.startsVoWLAN
            && !(policy.allowsCrossModeFallback && observed && !previousAvailable && cloudTargetKnown)
    }

    mutating func observe(available: Bool, route: String) -> Bool {
        let changed = observed && (previousAvailable != available
            || (available && previousRoute != route))
        observed = true
        previousAvailable = available
        previousRoute = route
        return changed
    }
}

struct VoWLANNetworkRecoveryPlan {
    private var generation: UInt64 = 0
    private var wifiAvailable = false
    mutating func changed(wifiAvailable: Bool) -> UInt64 {
        generation &+= 1
        self.wifiAvailable = wifiAvailable
        return generation
    }
    mutating func invalidate() { generation &+= 1; wifiAvailable = false }
    func isCurrent(_ token: UInt64) -> Bool { token == generation }
    func permits(_ token: UInt64, mode: AirSIMConnectionMode, paired: Bool, callInProgress: Bool) -> Bool {
        token == generation && wifiAvailable && paired && !callInProgress
            && ConnectionModeRuntimePolicy(mode: mode).startsVoWLAN
    }
}

@MainActor
final class VoWLANController: ObservableObject {
    @Published private(set) var availability: VoWLANAvailability =
        !VoWLANCredentialStore.hasAny() ? .unpaired : .discovering {
        didSet {
            onAvailabilityChange?(availability)
            switch availability {
            case let .discovered(endpoint, _):
                let resetsAttempts = watchdogEndpoint != endpoint
                watchdogEndpoint = endpoint
                armVerificationWatchdog(for: endpoint, resetAttempts: resetsAttempts)
            case .verified:
                cancelVerificationWatchdog()
            default:
                cancelVerificationWatchdog()
            }
        }
    }

    var onAvailabilityChange: ((VoWLANAvailability) -> Void)?
    var onNetworkPathChange: (() -> Void)?
    private var verifiedIdentity: (endpoint: VoWLANEndpoint, agentID: String)?
    func authenticatedAgentID(for endpoint: VoWLANEndpoint) -> String? {
        guard availability.isReady() else { return nil }
        return verifiedAgentIDForDisplay(at: endpoint)
    }

    func verifiedAgentIDForDisplay(at endpoint: VoWLANEndpoint) -> String? {
        guard availability.isOnlineForDisplay, availability.endpoint == endpoint,
              verifiedIdentity?.endpoint == endpoint else { return nil }
        return verifiedIdentity?.agentID
    }

    /// This selects a credential, not proof of liveness. Callers must still
    /// check availability or perform a signed health check before using it.
    func resolvedAgentID(for endpoint: VoWLANEndpoint) -> String? {
        var ids = Set(discoveredAgents.filter { $0.endpoint == endpoint }.map(\.id))
        if ids.isEmpty {
            ids = Set(permittedSavedRoutes.filter { $0.endpoint == endpoint }.map(\.agentID))
        }
        guard let id = VoWLANRouteCandidates.ownerID(candidates: ids,
            bound: AndroidAgentBindingPreference.selected(), verified: verifiedAgentIDForDisplay(at: endpoint)),
            PairedAndroidDeviceStore.permits(id),
            !VoWLANPairingRecordStore.isExcluded(agentID: id, endpoint: endpoint) else { return nil }
        return id
    }

    func allowsLegacyCredential(for endpoint: VoWLANEndpoint, agentID expectedID: String) -> Bool {
        !endpoint.usesTLS && !discoveredAgents.contains {
            $0.endpoint == endpoint && $0.id != expectedID
        } && !permittedSavedRoutes.contains { $0.endpoint == endpoint && $0.agentID != expectedID }
    }

    var callInProgress: () -> Bool = { false }
    var onNetworkRecoveryVerified: (() -> Void)?

    @Published private(set) var discoveredAgents: [VoWLANDiscoveredAgent] = [] {
        didSet { onDiscoveredAgentsChange?() }
    }
    var onDiscoveredAgentsChange: (() -> Void)?

    private let queue = DispatchQueue(label: "com.example.airsim.vowlan.discovery")
    private var browser: NWBrowser?
    private var browserLifecycle = VoWLANBrowserLifecycle()
    private var recoveryGate = VoWLANRecoveryGate()
    private var discoveredEndpoint: VoWLANEndpoint? {
        // Even reselecting the same endpoint ends its previous disappearance.
        didSet { disappearanceCheck.cancel() }
    }
    private var latestBonjourAgents: [VoWLANDiscoveredAgent] = []
    private let disappearanceCheck = VoWLANDisappearanceCheck()
    private var identityEpoch: UInt64 = 0 {
        didSet {
            disappearanceCheck.cancel()
            probeFlight.cancel()
            verifiedIdentity = nil
            endpointFailures.removeAll()
            preferredVerifiedEndpoint = nil
        }
    }
    private var endpointFailures: [VoWLANEndpoint: (count: Int, retry: Date)] = [:]
    private var preferredVerifiedEndpoint: VoWLANEndpoint?
    private var probeGeneration = VoWLANProbeGeneration()
    private let probeFlight = VoWLANProbeFlight()
    private var networkMonitor: NWPathMonitor?
    private var networkRecoveryTask: Task<Void, Never>?
    private var networkRecoveryPlan = VoWLANNetworkRecoveryPlan()
    private(set) var networkPathGate = VoWLANNetworkPathGate()
    private var samePathProbeTask: Task<Void, Never>?
    private var verificationWatchdogTask: Task<Void, Never>?
    private var verificationWatchdogAttempts = 0
    private var watchdogEndpoint: VoWLANEndpoint?
    private var remoteConfigurationGeneration: UInt64 = 0

    /// Validate without changing the active peer. Persist only after TLS and the
    /// existing nonce-bound Android identity proof both succeed.
    func configureRemoteRoute(agentID: String, route: VoWLANManualRoute?,
                              credentials: any LocalDeviceCredentialStoring = KeychainLocalDeviceCredentials(),
                              transport: LocalDeviceDirectory.HealthTransport? = nil) async throws {
        remoteConfigurationGeneration &+= 1
        let generation = remoteConfigurationGeneration
        guard !callInProgress() else { throw RemoteDirectError.callInProgress }
        if let route {
            guard route.agentID == agentID, route.isRemote, let endpoint = route.endpoint else {
                throw RemoteDirectError.invalidAddress
            }
            let credential = await Task.detached { credentials.load(agentID: agentID) }.value
            guard let credential, PairedAndroidDeviceStore.permits(agentID) else {
                throw VoWLANControllerError.notPaired
            }
            _ = try await VoWLANAuthenticatedHealth.fetch(agentID: agentID, endpoint: endpoint,
                credential: credential, transport: transport ?? { try await WiredHTTPTransport().send($0) })
            try Task.checkCancellation()
            guard generation == remoteConfigurationGeneration,
                  PairedAndroidDeviceStore.permits(agentID),
                  credentials.load(agentID: agentID) == credential else { throw CancellationError() }
            guard !callInProgress() else { throw RemoteDirectError.callInProgress }
            // Automatic Bonjour pairing has no manual LAN entry. Preserve its
            // last authenticated local address before adding the remote fallback.
            if !VoWLANManualRouteStore.routes().contains(where: { $0.agentID == agentID && !$0.isRemote }),
               let local = VoWLANPairingRecordStore.records().first(where: { $0.agentID == agentID })?
                .endpoints.compactMap({ $0.endpoint }).last(where: { !$0.usesTLS }) {
                try VoWLANManualRouteStore.save(.init(agentID: agentID, host: local.host,
                    controlPort: local.controlPort, pcmPort: local.pcmPort))
            }
            try VoWLANManualRouteStore.save(route)
            VoWLANPairingRecordStore.allowEndpoint(agentID: agentID, endpoint: endpoint)
            VoWLANPairingRecordStore.remember(agentID: agentID, credential: credential,
                endpoint: endpoint, deviceName: nil, replaceSameHost: true)
        } else {
            VoWLANManualRouteStore.removeRemote(agentID: agentID)
        }
        // Configuring a secondary phone must not change the user's binding or
        // start local networking in explicit Cloud/Bluetooth modes.
        if ConnectionModeRuntimePolicy(mode: ConnectionModePreference.selected()).startsVoWLAN {
            restartBrowsing()
        }
    }

    func removeSavedEndpoint(agentID: String, endpoint: VoWLANEndpoint) throws {
        guard !callInProgress() else { throw RemoteDirectError.callInProgress }
        // Invalidate all outstanding probes/configuration before removing candidates.
        identityEpoch &+= 1
        remoteConfigurationGeneration &+= 1
        VoWLANPairingRecordStore.removeEndpoint(agentID: agentID, endpoint: .init(endpoint))
        VoWLANManualRouteStore.removeEndpoint(agentID: agentID, endpoint: endpoint)
        discoveredAgents.removeAll { $0.id == agentID && $0.endpoint == endpoint }
        latestBonjourAgents.removeAll { $0.id == agentID && $0.endpoint == endpoint }
        if discoveredEndpoint == endpoint {
            discoveredEndpoint = nil
            availability = .discovering
        }
        if ConnectionModeRuntimePolicy(mode: ConnectionModePreference.selected()).startsVoWLAN { restartBrowsing() }
    }

    func forget(_ agentID: String) {
        identityEpoch &+= 1
        remoteConfigurationGeneration &+= 1
        VoWLANManualRouteStore.remove(agentID: agentID)
        let removingActive = discoveredAgents.contains { $0.id == agentID && $0.endpoint == discoveredEndpoint }
        discoveredAgents.removeAll { $0.id == agentID }
        if removingActive {
            discoveredEndpoint = nil
            availability = .discovering
        }
        restartBrowsing()
    }

    func bind(to agentID: String?) {
        AndroidAgentBindingPreference.set(agentID)
        guard !callInProgress() else { return }
        // The caller can already have updated the preference. Invalidate even
        // if both phones have the same endpoint and the previous probe is live.
        identityEpoch &+= 1
        let selected = agentID.flatMap { id in discoveredAgents.first(where: { $0.id == id }) }
        if let selected {
            discoveredEndpoint = selected.endpoint
            availability = .discovered(selected.endpoint, at: Date())
            Task { await probeNow() }
        } else if agentID != nil {
            discoveredEndpoint = nil
            availability = .discovering
        }
    }

    func startBrowsing() {
        startNetworkMonitorIfNeeded()
        guard let generation = browserLifecycle.startIfNeeded() else { return }
        restoreManualRoutes()
        beginBrowsing(generation: generation)
        if discoveredEndpoint != nil { Task { await probeNow() } }
    }

    /// Foreground recovery should not tear down a working Bonjour browser just
    /// because CallKit/ActivityKit briefly backgrounded the app. Probe the known
    /// endpoint first; only start a new browser when the old one is gone.
    func refreshAfterForeground() async {
        startNetworkMonitorIfNeeded()
        if browserLifecycle.isRunning {
            if discoveredEndpoint != nil {
                await probeNow()
            }
            return
        }
        startBrowsing()
        await probeNow()
    }

    func restartBrowsing() {
        samePathProbeTask?.cancel()
        samePathProbeTask = nil
        identityEpoch &+= 1
        startNetworkMonitorIfNeeded()
        let generation = browserLifecycle.restart()
        stopCurrentBrowser()
        discoveredEndpoint = nil
        discoveredAgents = []
        latestBonjourAgents = []
        restoreManualRoutes()
        beginBrowsing(generation: generation)
        if discoveredEndpoint != nil { Task { await probeNow() } }
        Task {
            await AgentVerboseTraceRecorder.shared.recordEvent(
                source: "ios", category: "vowlan", phase: "browser_restarted",
                title: "VoWLAN 浏览器已重建",
                fields: ["generation": String(generation)]
            )
        }
    }

    private func beginBrowsing(generation: UInt64) {
        availability = discoveredEndpoint.map { .discovered($0, at: Date()) } ?? .discovering
        let parameters = NWParameters.tcp
        parameters.includePeerToPeer = true
        let active = NWBrowser(
            for: .bonjourWithTXTRecord(type: "_airsim-vowlan._tcp", domain: nil),
            using: parameters
        )
        active.browseResultsChangedHandler = { [weak self] results, _ in
            let parsed = results.flatMap(Self.parseAgents)
            Task { @MainActor [weak self] in
                guard let self else { return }
                guard self.browserLifecycle.accepts(generation) else { return }
                self.latestBonjourAgents = parsed.filter { PairedAndroidDeviceStore.permits($0.id) }
                // The active call is pinned to its authenticated listener even
                // when Android adds a second interface or withdraws the first.
                if self.callInProgress(), self.discoveredEndpoint != nil { return }
                let agents = self.mergingManualRoutes(with: self.latestBonjourAgents)
                let endpoints = Set(agents.map(\.endpoint))
                self.discoveredAgents = agents.sorted {
                    if $0.deviceName == $1.deviceName { return $0.id < $1.id }
                    return $0.deviceName.localizedCaseInsensitiveCompare($1.deviceName) == .orderedAscending
                }
                let bound = AndroidAgentBindingPreference.selected()
                let endpoint = self.preferredVerifiedEndpoint.flatMap { candidate in
                    agents.contains(where: { $0.endpoint == candidate && (bound == nil || $0.id == bound) }) ? candidate : nil
                } ?? agents.first(where: { $0.id == bound })?.endpoint
                    ?? (bound == nil ? self.discoveredEndpoint.flatMap { endpoints.contains($0) ? $0 : nil } : nil)
                    ?? (bound == nil ? agents.first?.endpoint : nil)
                if let endpoint {
                    self.discoveredEndpoint = endpoint
                    if VoWLANReprobeDisplayPolicy.preservesVerified(
                        self.availability, for: endpoint,
                        identityResolved: self.resolvedAgentID(for: endpoint) != nil) {
                        // A repeated Bonjour result is not a disconnect. Preserve
                        // verified UI state while refreshing an old health proof.
                        if !self.availability.isReady() { await self.probeNow() }
                        return
                    }
                    self.availability = .discovered(endpoint, at: Date())
                    await AgentVerboseTraceRecorder.shared.recordEvent(
                        source: "ios", category: "vowlan", phase: "discovered",
                        title: "VoWLAN 已发现",
                        fields: ["host": endpoint.host, "control_port": String(endpoint.controlPort), "pcm_port": String(endpoint.pcmPort)]
                    )
                    await self.probeNow()
                } else if self.discoveredEndpoint != nil {
                    // Bonjour frequently publishes an empty intermediate result while VPN,
                    // hotspot, or Wi-Fi routes settle. Preserve the verified endpoint and
                    // verify it after a grace period instead of tearing down an active route.
                    self.scheduleDisappearanceCheck(generation: generation)
                } else if !self.availability.isReady() {
                    self.availability = .discovering
                }
            }
        }
        active.stateUpdateHandler = { [weak self] state in
            if case let .failed(error) = state {
                Task { @MainActor [weak self] in
                    guard let self, self.browserLifecycle.markFailed(generation) else { return }
                    self.stopCurrentBrowser()
                    if let endpoint = self.discoveredEndpoint {
                        let manual = self.permittedSavedRoutes
                        if manual.contains(where: { $0.endpoint == endpoint })
                            || self.cachedLANAgents(manual: manual).contains(where: { $0.endpoint == endpoint }) {
                            await self.probeNow()
                            return
                        }
                    }
                    self.discoveredEndpoint = nil
                    self.availability = .unavailable(
                        VoWLANProbeRecovery.userFacingMessage(for: error)
                    )
                    await AgentVerboseTraceRecorder.shared.recordEvent(
                        source: "ios", category: "vowlan", phase: "browser_failed",
                        title: "VoWLAN 浏览器失效", detail: error.localizedDescription,
                        fields: ["generation": String(generation)], isFailure: true
                    )
                }
            }
        }
        browser = active
        active.start(queue: queue)
    }

    func stopBrowsing() {
        stopBrowserSession()
        if VoWLANCredentialStore.hasAny() { availability = .discovering }
    }

    private func stopBrowserSession() {
        networkRecoveryTask?.cancel()
        networkRecoveryTask = nil
        samePathProbeTask?.cancel()
        samePathProbeTask = nil
        networkPathGate = VoWLANNetworkPathGate()
        networkRecoveryPlan.invalidate()
        networkMonitor?.pathUpdateHandler = nil
        networkMonitor?.cancel()
        networkMonitor = nil
        identityEpoch &+= 1
        browserLifecycle.stop()
        stopCurrentBrowser()
        discoveredEndpoint = nil
        discoveredAgents = []
    }

    private func scheduleDisappearanceCheck(generation: UInt64) {
        disappearanceCheck.schedule { [weak self] in
            guard let self, self.browserLifecycle.accepts(generation),
                  !self.callInProgress(), let endpoint = self.discoveredEndpoint else { return }
            if !VoWLANReprobeDisplayPolicy.preservesVerified(
                self.availability, for: endpoint, identityResolved: self.resolvedAgentID(for: endpoint) != nil) {
                self.availability = .discovered(endpoint, at: Date())
            }
            await self.probeNow()
        }
    }

    private func stopCurrentBrowser() {
        disappearanceCheck.cancel()
        let active = browser
        browser = nil
        active?.browseResultsChangedHandler = nil
        active?.stateUpdateHandler = nil
        active?.cancel()
    }

    func refreshAfterPairing() async {
        guard !callInProgress() else { return }
        remoteConfigurationGeneration &+= 1
        guard ConnectionModeRuntimePolicy(mode: ConnectionModePreference.selected()).startsVoWLAN else {
            stopBrowsing()
            return
        }
        restartBrowsing()
        // restartBrowsing starts the new probe itself. Waiting for an unrelated
        // saved device to time out must not block the pairing confirmation.
    }

    func installManualRoute(_ route: VoWLANManualRoute) async throws {
        guard !callInProgress() else { throw RemoteDirectError.callInProgress }
        if let endpoint = route.endpoint { VoWLANPairingRecordStore.allowEndpoint(agentID: route.agentID, endpoint: endpoint) }
        try VoWLANManualRouteStore.save(route)
        // An explicit pairing is an explicit target selection. Without this,
        // a previous binding makes selected() keep probing the old address and
        // the freshly paired Tailscale gateway looks unreachable.
        AndroidAgentBindingPreference.set(route.agentID)
        guard ConnectionModeRuntimePolicy(mode: ConnectionModePreference.selected()).startsVoWLAN else {
            stopBrowsing()
            return
        }
        restartBrowsing()
        await probeNow()
        if !availability.isOnlineForDisplay {
            // Tailscale/userspace proxies can need a moment after the pairing
            // socket closes before the control/PCM listeners accept again.
            try? await Task.sleep(for: .milliseconds(600))
            await probeNow()
        }
    }

    private func manualRoute(for endpoint: VoWLANEndpoint, agentID: String? = nil) -> VoWLANManualRoute? {
        permittedSavedRoutes.first {
            $0.endpoint == endpoint && (agentID == nil || $0.agentID == agentID)
        }
    }

    private var permittedLiveAgents: [VoWLANDiscoveredAgent] {
        discoveredAgents.filter { !VoWLANPairingRecordStore.isExcluded(agentID: $0.id, endpoint: $0.endpoint) }
    }

    private var permittedSavedRoutes: [VoWLANManualRoute] {
        VoWLANRouteCandidates.savedRoutes(manual: VoWLANManualRouteStore.routes(),
            pairings: VoWLANPairingRecordStore.records(),
            permitsAgent: { !$0.isEmpty && PairedAndroidDeviceStore.permits($0) },
            permitsEndpoint: { !VoWLANPairingRecordStore.isExcluded(agentID: $0, endpoint: $1) })
    }

    private func canProbeLAN(_ endpoint: VoWLANEndpoint) -> Bool {
        // Compare scalar timestamps to avoid Date.<= weak imports on early iOS runtimes.
        LocalWiFiSubnet.contains(endpoint.host)
            && (endpointFailures[endpoint]?.retry ?? .distantPast).timeIntervalSinceReferenceDate
                <= Date().timeIntervalSinceReferenceDate
    }

    private func cachedLANAgents(manual: [VoWLANManualRoute]) -> [VoWLANDiscoveredAgent] {
        VoWLANRouteCandidates.cachedLANAgents(
            pairings: VoWLANPairingRecordStore.records(), manual: manual, canProbeLAN: canProbeLAN)
    }

    private func mergingManualRoutes(with discovered: [VoWLANDiscoveredAgent]) -> [VoWLANDiscoveredAgent] {
        let manual = permittedSavedRoutes
        return VoWLANRouteCandidates.merge(discovered: (discovered + cachedLANAgents(manual: manual)).filter {
                !VoWLANPairingRecordStore.isExcluded(agentID: $0.id, endpoint: $0.endpoint)
            },
            manual: manual,
            live: permittedLiveAgents,
            // A cached pairing-time IP is not a healthy route. Let fresh Bonjour
            // for the same paired agent replace it until it actually verifies.
            // Keep an established call's route stable; never mid-call hand over.
            preferred: (availability.isOnlineForDisplay || callInProgress()) ? discoveredEndpoint : nil,
            canProbeLAN: canProbeLAN).filter {
                !VoWLANPairingRecordStore.isExcluded(agentID: $0.id, endpoint: $0.endpoint)
            }
    }

    private func restoreManualRoutes() {
        let routes = permittedSavedRoutes
        let cachedLAN = cachedLANAgents(manual: routes)
        // Cold launch must probe saved authenticated addresses immediately,
        // rather than wait for Bonjour to advertise again. They remain unverified.
        discoveredAgents = VoWLANRouteCandidates.merge(
            discovered: cachedLAN, manual: routes, live: permittedLiveAgents, preferred: nil,
            canProbeLAN: canProbeLAN)
        // Select from the merged candidate list, not the raw manual store:
        // after leaving Wi-Fi those may name different addresses for this phone.
        let bound = AndroidAgentBindingPreference.selected()
        let agent = discoveredAgents.first(where: { $0.id == bound })
            ?? (bound == nil ? discoveredAgents.first : nil)
        if let endpoint = agent?.endpoint {
            discoveredEndpoint = endpoint
            availability = .discovered(endpoint, at: Date())
        } else if discoveredEndpoint != nil {
            discoveredEndpoint = nil
            availability = .discovering
        }
    }

    /// Called by the existing local status loop when no verified route remains.
    /// A VPN disconnect doesn't necessarily emit a new Bonjour result, so a
    /// failed health probe must not wait for Android to advertise again.
    func recoverIfNeeded() async {
        guard ConnectionModeRuntimePolicy(mode: ConnectionModePreference.selected()).startsVoWLAN,
              !callInProgress(), VoWLANCredentialStore.hasAny(),
              recoveryGate.shouldAttempt(for: availability, at: Date()) else { return }
        let browserWasRunning = browserLifecycle.isRunning
        startBrowsing()
        await probeNow()
        if availability.isOnlineForDisplay {
            recoveryGate.reset()
        } else if browserWasRunning {
            restartBrowsing()
        }
    }

    private func startNetworkMonitorIfNeeded() {
        guard networkMonitor == nil,
              ConnectionModeRuntimePolicy(mode: ConnectionModePreference.selected()).startsVoWLAN else { return }
        let monitor = NWPathMonitor(requiredInterfaceType: .wifi)
        networkPathGate = VoWLANNetworkPathGate()
        networkMonitor = monitor
        monitor.pathUpdateHandler = { [weak self, weak monitor] path in
            let available = path.status == .satisfied
            // No SSID/location permission or persistent address/identity cache.
            // Equal status can still describe a different local gateway/interface.
            let route = path.availableInterfaces.map { "\($0.index):\($0.name)" }.sorted().joined(separator: ",")
                + "|" + path.gateways.map { String(describing: $0) }.sorted().joined(separator: ",")
                + "|local:" + LocalWiFiSubnet.localIPv4Addresses().joined(separator: ",")
            Task { @MainActor [weak self, weak monitor] in
                guard let self, let monitor, self.networkMonitor === monitor else { return }
                self.networkChanged(wifiAvailable: available, route: route)
            }
        }
        monitor.start(queue: queue)
    }

    /// Feed the same path observations from NWPathMonitor and deterministic tests.
    func networkChanged(wifiAvailable: Bool, route: String) {
        // A duplicate snapshot must not advance recovery's generation: otherwise
        // it invalidates the one-second delayed task for the actual Wi-Fi change.
        guard networkPathGate.observe(available: wifiAvailable, route: route) else {
            if wifiAvailable { verifyUnchangedPathIfNeeded() }
            return
        }
        let token = networkRecoveryPlan.changed(wifiAvailable: wifiAvailable)
        networkRecoveryTask?.cancel()
        samePathProbeTask?.cancel()
        samePathProbeTask = nil
        let deferred = callInProgress()
        if !deferred { invalidateIdlePath() }
        onNetworkPathChange?()
        networkRecoveryTask = Task { @MainActor [weak self] in
            defer {
                if let self, self.networkRecoveryPlan.isCurrent(token) { self.networkRecoveryTask = nil }
            }
            await AgentVerboseTraceRecorder.shared.recordEvent(source: "ios", category: "vowlan",
                phase: "network_changed", title: "VoWLAN 网络变化",
                fields: ["wifi_available": String(wifiAvailable), "revision": String(token),
                         "mode": ConnectionModePreference.selected().rawValue, "deferred": String(deferred)])
            do {
                if wifiAvailable { try await Task.sleep(for: .seconds(1)) }
                // Both loss and return must be reconciled after a locked call.
                // Only the most recent path may resume the idle routing decision.
                while let self, self.callInProgress() {
                    try Task.checkCancellation()
                    try await Task.sleep(for: .seconds(2))
                }
                try Task.checkCancellation()
                guard let self, self.networkRecoveryPlan.isCurrent(token),
                      ConnectionModeRuntimePolicy(mode: ConnectionModePreference.selected()).startsVoWLAN else { return }
                if deferred {
                    self.invalidateIdlePath()
                    self.onNetworkPathChange?()
                }
                if !wifiAvailable {
                    // Cellular + VPN may still reach an authenticated manual route.
                    self.restoreManualRoutes()
                    await self.probeNow()
                    guard !Task.isCancelled, self.networkRecoveryPlan.isCurrent(token),
                          !self.callInProgress(), self.availability.isOnlineForDisplay else { return }
                    self.onNetworkRecoveryVerified?()
                    return
                }
                guard self.mayRecoverNetwork(token) else { return }
                self.recoveryGate.reset()
                self.restartBrowsing()
                for delay in [0, 2, 5] {
                    if delay > 0 { try await Task.sleep(for: .seconds(delay)) }
                    try Task.checkCancellation()
                    guard self.mayRecoverNetwork(token) else { return }
                    await self.probeNow()
                    guard self.mayRecoverNetwork(token) else { return }
                    if self.availability.isOnlineForDisplay {
                        self.onNetworkRecoveryVerified?()
                        await AgentVerboseTraceRecorder.shared.recordEvent(source: "ios", category: "vowlan",
                            phase: "network_recovered", title: "VoWLAN 已通过认证恢复",
                            fields: ["revision": String(token)])
                        return
                    }
                }
                await AgentVerboseTraceRecorder.shared.recordEvent(source: "ios", category: "vowlan",
                    phase: "network_recovery_pending", title: "VoWLAN 尚未恢复，保留其他可用链路",
                    fields: ["revision": String(token)])
            } catch { /* Cancellation is normal on another network/mode transition. */ }
        }
    }

    private func invalidateIdlePath() {
        // Do not let an old Bonjour snapshot or health response re-select the
        // previous LAN. A saved VPN endpoint remains eligible for a fresh proof.
        identityEpoch &+= 1
        latestBonjourAgents = []
        discoveredAgents.removeAll { !VoWLANNetworkRoutePolicy.isOverlayHost($0.endpoint.host) }
        if let endpoint = discoveredEndpoint,
           !VoWLANNetworkChangePolicy.discardsLocalRoute(host: endpoint.host,
                isLocalSubnet: LocalWiFiSubnet.contains(endpoint.host), callInProgress: false) {
            availability = .discovered(endpoint, at: Date())
        } else {
            discoveredEndpoint = nil
            if availability != .unpaired { availability = .discovering }
        }
    }

    /// Same gateway/interface can occur on different Wi-Fi networks. Use the
    /// existing signed health request, never SSID or IP alone, to decide liveness.
    /// Event-bound single task; no polling loop or new periodic timer.
    private func verifyUnchangedPathIfNeeded() {
        guard networkRecoveryTask == nil, samePathProbeTask == nil,
              !callInProgress(), VoWLANCredentialStore.hasAny(),
              ConnectionModeRuntimePolicy(mode: ConnectionModePreference.selected()).startsVoWLAN else { return }
        let epoch = identityEpoch
        samePathProbeTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { if epoch == self.identityEpoch { self.samePathProbeTask = nil } }
            await self.probeNow()
            guard !Task.isCancelled, epoch == self.identityEpoch,
                  self.networkMonitor != nil, !self.callInProgress(),
                  ConnectionModeRuntimePolicy(mode: ConnectionModePreference.selected()).startsVoWLAN,
                  !self.availability.isOnlineForDisplay else { return }
            self.samePathProbeTask = nil
            self.recoveryGate.reset()
            self.restartBrowsing()
        }
    }

    private func mayRecoverNetwork(_ token: UInt64) -> Bool {
        networkRecoveryPlan.permits(token, mode: ConnectionModePreference.selected(),
            paired: VoWLANCredentialStore.hasAny(), callInProgress: callInProgress())
    }

    private func armVerificationWatchdog(for endpoint: VoWLANEndpoint, resetAttempts: Bool) {
        guard !callInProgress() else { return }
        verificationWatchdogTask?.cancel()
        if resetAttempts { verificationWatchdogAttempts = 0 }
        verificationWatchdogTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(6)) } catch { return }
            guard let self, !Task.isCancelled,
                  self.discoveredEndpoint == endpoint,
                  self.availability.endpoint == endpoint,
                  !self.availability.isOnlineForDisplay,
                  !self.callInProgress(),
                  ConnectionModeRuntimePolicy(mode: ConnectionModePreference.selected()).startsVoWLAN
            else { return }
            self.verificationWatchdogAttempts += 1
            await self.probeNow()
            guard !Task.isCancelled,
                  self.discoveredEndpoint == endpoint,
                  self.availability.endpoint == endpoint,
                  !self.availability.isOnlineForDisplay else { return }
            if self.verificationWatchdogAttempts >= 3 {
                self.availability = .unavailable("VoWLAN 验证超时，请确认 iPhone 与安卓处于同一 Wi-Fi")
                self.verificationWatchdogTask = nil
                return
            }
            self.armVerificationWatchdog(for: endpoint, resetAttempts: false)
        }
    }

    private func cancelVerificationWatchdog() {
        verificationWatchdogTask?.cancel()
        verificationWatchdogTask = nil
        verificationWatchdogAttempts = 0
        watchdogEndpoint = nil
    }

    func probeInBackground() {
        guard !probeFlight.isRunning else { return }
        Task { @MainActor [weak self] in await self?.probeNow() }
    }

    func probeNow() async {
        guard let endpoint = availability.endpoint ?? discoveredEndpoint, !Task.isCancelled else { return }
        await probeFlight.run(epoch: identityEpoch, endpoint: endpoint) { [weak self] in
            await self?.probeNow(attempts: VoWLANProbeAttempts(), expectedAgentID: nil)
        }
    }

    private func probeNow(attempts: VoWLANProbeAttempts, expectedAgentID: String?) async {
        guard let endpoint = availability.endpoint ?? discoveredEndpoint else { return }
        var attempts = attempts
        guard !Task.isCancelled, attempts.begin(endpoint) else { return }
        let epoch = identityEpoch
        guard let expectedID = expectedAgentID ?? resolvedAgentID(for: endpoint),
              AndroidAgentBindingPreference.permits(expectedID), PairedAndroidDeviceStore.permits(expectedID),
              !VoWLANPairingRecordStore.isExcluded(agentID: expectedID, endpoint: endpoint) else { return }
        if let failure = endpointFailures[endpoint],
           failure.retry.timeIntervalSinceReferenceDate > Date().timeIntervalSinceReferenceDate {
            if selectFallback(agentID: expectedID, attempts: attempts) {
                await probeNow(attempts: attempts, expectedAgentID: expectedID)
            }
            return
        }
        let allowLegacy = allowsLegacyCredential(for: endpoint, agentID: expectedID)
        let credential = await Task.detached {
            // Never borrow a global key for TLS or a shared hotspot address.
            VoWLANCredentialStore.load(agentID: expectedID) ?? (allowLegacy ? VoWLANCredentialStore.load() : nil)
        }.value
        guard !Task.isCancelled, epoch == identityEpoch, discoveredEndpoint == endpoint else { return }
        guard let credential else {
            availability = .unpaired
            return
        }
        let probe = probeGeneration.begin()
        do {
            let (data, status, nonce) = try await VoWLANProbeRecovery.run {
                let signer = VoWLANRequestSigner(credential: credential)
                var signed = try signer.sign(
                    method: "GET", path: "/v1/health", body: Data()
                )
                var request = URLRequest(url: endpoint.controlBaseURL.appendingPathComponent("v1/health"))
                // Tailscale/VPN health probes can exceed the old 3s budget even
                // when the authenticated control APIs are healthy. Keep the probe
                // bounded, but do not turn normal VPN latency into a failure storm.
                request.timeoutInterval = 6
                request.cachePolicy = .reloadIgnoringLocalCacheData
                Self.apply(signed, to: &request)
                // NWConnection-based transport: ATS does not apply to the
                // 100.64/10 tailnet address, and the system route is used.
                var response = try await WiredHTTPTransport().send(request)
                if response.statusCode == 401 {
                    // First probe after a Tailscale/route wake can be signed just
                    // outside Android's 30s window. Re-sign once before declaring
                    // the pairing/recovery failed.
                    signed = try signer.sign(
                        method: "GET", path: "/v1/health", body: Data()
                    )
                    request = URLRequest(url: endpoint.controlBaseURL.appendingPathComponent("v1/health"))
                    request.timeoutInterval = 6
                    request.cachePolicy = .reloadIgnoringLocalCacheData
                    Self.apply(signed, to: &request)
                    response = try await WiredHTTPTransport().send(request)
                }
                return (response.body, response.statusCode, signed.nonce)
            }
            guard status == 200,
                  let identity = try? JSONDecoder().decode(VoWLANHealthIdentity.self, from: data),
                  identity.ok else {
                throw VoWLANControllerError.authenticationFailed
            }
            guard !Task.isCancelled, epoch == identityEpoch, discoveredEndpoint == endpoint, probeGeneration.accepts(probe) else {
                // A successful health response can become stale when a newer
                // browser/network probe starts. Do not leave the UI in
                // "discovered, verifying" forever; the watchdog will issue a
                // fresh probe if this endpoint is still the active one.
                if discoveredEndpoint == endpoint, availability.endpoint == endpoint,
                   !availability.isOnlineForDisplay {
                    await AgentVerboseTraceRecorder.shared.recordEvent(
                        source: "ios", category: "vowlan", phase: "probe_stale",
                        title: "VoWLAN 验证结果已过期，等待新探针",
                        fields: ["host": endpoint.host,
                                 "generation": String(probe),
                                 "epoch": String(epoch)]
                    )
                }
                return
            }
            // A fresh pairing can rotate the credential while this request is
            // in flight, including when the same host and ports are reused.
            guard AndroidAgentBindingPreference.permits(expectedID) else { return }
            let current = VoWLANCredentialStore.load(agentID: expectedID)
            if let current, current != credential { return }
            if !allowLegacy || current != nil || expectedAgentID != nil {
                guard identity.agentID == expectedID,
                      VoWLANHealthProof.verify(identity.identityProof, nonce: nonce,
                        agentID: expectedID, credential: credential) else { throw VoWLANControllerError.authenticationFailed }
            } else if let id = identity.agentID, id != expectedID,
                      expectedID != "vowlan-\(endpoint.host)-\(endpoint.controlPort)" {
                // Only a pre-agent-ID Bonjour record may acquire its real ID.
                throw VoWLANControllerError.authenticationFailed
            }
            if let route = manualRoute(for: endpoint, agentID: expectedID), identity.agentID != route.agentID {
                throw VoWLANControllerError.authenticationFailed
            }
            if let id = identity.agentID, !PairedAndroidDeviceStore.permits(id)
                || VoWLANPairingRecordStore.isExcluded(agentID: id, endpoint: endpoint) {
                discoveredAgents.removeAll { $0.endpoint == endpoint }
                discoveredEndpoint = nil
                availability = .discovering
                return
            }
            if let index = discoveredAgents.firstIndex(where: { $0.endpoint == endpoint && $0.id == expectedID }) {
                let previous = discoveredAgents[index]
                discoveredAgents[index] = previous.refreshed(with: identity)
            }
            if let id = identity.agentID,
               VoWLANHealthProof.verify(identity.identityProof, nonce: nonce, agentID: id, credential: credential) {
                verifiedIdentity = (endpoint, id)
                // A successful, signed overlay fallback can be reused away from
                // this LAN. Never persist a route based on an advertisement alone.
                if latestBonjourAgents.contains(where: { $0.id == id && $0.alternateEndpoint == endpoint }) {
                    VoWLANPairingRecordStore.remember(agentID: id, credential: credential,
                        endpoint: endpoint, deviceName: identity.deviceName, replaceSameHost: true)
                }
            } else { verifiedIdentity = nil }
            endpointFailures.removeValue(forKey: endpoint)
            preferredVerifiedEndpoint = endpoint
            availability = .verified(endpoint, at: Date())
            await AgentVerboseTraceRecorder.shared.recordEvent(
                source: "ios", category: "vowlan", phase: "verified",
                title: "VoWLAN 签名健康检查通过",
                fields: ["host": endpoint.host, "control_port": String(endpoint.controlPort)]
            )
        } catch {
            guard !Task.isCancelled, epoch == identityEpoch, discoveredEndpoint == endpoint, probeGeneration.accepts(probe) else { return }
            guard !(error is CancellationError), (error as? URLError)?.code != .cancelled else { return }
            let failures = min(5, (endpointFailures[endpoint]?.count ?? 0) + 1)
            endpointFailures[endpoint] = (failures, Date().addingTimeInterval(min(120, 5 * pow(2, Double(failures)))))
            await AgentVerboseTraceRecorder.shared.recordEvent(
                source: "ios", category: "vowlan", phase: "probe_failed",
                title: "VoWLAN 端点验证失败", detail: error.localizedDescription,
                fields: ["host": endpoint.host, "control_port": String(endpoint.controlPort),
                         "pcm_port": String(endpoint.pcmPort)], isFailure: true)
            guard !Task.isCancelled, epoch == identityEpoch, discoveredEndpoint == endpoint,
                  probeGeneration.accepts(probe), !callInProgress() else { return }
            if selectFallback(agentID: expectedID, attempts: attempts) {
                await probeNow(attempts: attempts, expectedAgentID: expectedID)
                return
            }
            // Only exhaust the phone's candidate routes before publishing a
            // global unavailable state. An endpoint timeout alone is not offline.
            availability = .unavailable(VoWLANProbeRecovery.userFacingMessage(for: error))
            await AgentVerboseTraceRecorder.shared.recordEvent(
                source: "ios", category: "vowlan", phase: "failed",
                title: "VoWLAN 健康检查失败", detail: error.localizedDescription,
                isFailure: true
            )
        }
    }

    private func selectFallback(agentID: String?, attempts: VoWLANProbeAttempts) -> Bool {
        guard !callInProgress(), let agentID, PairedAndroidDeviceStore.permits(agentID) else { return false }
        let now = Date().timeIntervalSinceReferenceDate
        guard let next = VoWLANRouteCandidates.fallback(agentID: agentID, advertised: latestBonjourAgents,
            manual: permittedSavedRoutes, permits: { endpoint in
                attempts.permits(endpoint)
                    && (endpointFailures[endpoint]?.retry ?? .distantPast).timeIntervalSinceReferenceDate <= now
                    && !VoWLANPairingRecordStore.isExcluded(agentID: agentID, endpoint: endpoint)
            }, canProbeLAN: canProbeLAN) else { return false }
        // Publish one unverified candidate for this peer only. Never copy a phone
        // number or online state from the failed listener to its replacement.
        discoveredEndpoint = next.endpoint
        availability = .discovered(next.endpoint, at: Date())
        if let index = discoveredAgents.firstIndex(where: { $0.id == agentID }) {
            discoveredAgents[index] = next
        } else {
            discoveredAgents.append(next)
        }
        Task {
            await AgentVerboseTraceRecorder.shared.recordEvent(
                source: "ios", category: "vowlan", phase: "fallback",
                title: "VoWLAN 正在验证同一设备的其他地址",
                fields: ["host": next.endpoint.host, "control_port": String(next.endpoint.controlPort)]
            )
        }
        return true
    }

    nonisolated static func apply(_ signed: VoWLANSignedRequest, to request: inout URLRequest) {
        request.setValue("1", forHTTPHeaderField: "X-AirSIM-VoWLAN-Version")
        request.setValue(String(signed.timestamp), forHTTPHeaderField: "X-AirSIM-VoWLAN-Timestamp")
        request.setValue(signed.nonce, forHTTPHeaderField: "X-AirSIM-VoWLAN-Nonce")
        request.setValue(signed.signature, forHTTPHeaderField: "X-AirSIM-VoWLAN-Signature")
    }

    private nonisolated static func parseAgents(_ result: NWBrowser.Result) -> [VoWLANDiscoveredAgent] {
        guard case let .bonjour(record) = result.metadata else { return [] }
        return VoWLANRouteCandidates.advertisedAgents { record[$0] }
    }
}
