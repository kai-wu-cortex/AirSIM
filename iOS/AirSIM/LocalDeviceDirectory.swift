import Combine
import Foundation

enum VoWLANAuthenticatedHealth {
    static func fetch(agentID: String, endpoint: VoWLANEndpoint, credential: VoWLANCredential,
                      timeout: TimeInterval = 8, transport: LocalDeviceDirectory.HealthTransport) async throws -> VoWLANHealthIdentity {
        let signature = try VoWLANRequestSigner(credential: credential).sign(method: "GET", path: "/v1/health", body: Data())
        var request = URLRequest(url: endpoint.controlBaseURL.appendingPathComponent("v1/health"))
        // Tailscale/VPN round trips can exceed the old 4s budget even when the
        // gateway is healthy; the encrypted route proof already bound this peer.
        request.timeoutInterval = timeout
        request.cachePolicy = .reloadIgnoringLocalCacheData
        VoWLANController.apply(signature, to: &request)
        let response = try await transport(request)
        if response.statusCode == 429 || (500...599).contains(response.statusCode) {
            throw APIError.http(response.statusCode, nil)
        }
        guard response.statusCode == 200,
              let identity = try? JSONDecoder().decode(VoWLANHealthIdentity.self, from: response.body),
              identity.ok, identity.agentID == agentID,
              VoWLANHealthProof.verify(identity.identityProof, nonce: signature.nonce,
                agentID: agentID, credential: credential) else { throw VoWLANControllerError.authenticationFailed }
        return identity
    }
}

struct LocalDeviceRoutes: Equatable, Sendable {
    let agentID: String
    let vowlan: VoWLANEndpoint?
    let bluetoothReady: Bool
}

protocol LocalDeviceCredentialStoring: Sendable {
    func load(agentID: String) -> VoWLANCredential?
    func save(_ credential: VoWLANCredential, agentID: String) throws
    func remove(agentID: String)
    func legacy() -> VoWLANCredential?
}

/// Display-only grace for a failed long poll. It never authorizes a call/API route.
enum LocalDeviceDisplayPolicy {
    static let recoveryGrace: TimeInterval = 90
    static func isTransient(_ error: Error) -> Bool {
        if let error = error as? URLError {
            return [.timedOut, .networkConnectionLost, .notConnectedToInternet,
                    .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed].contains(error.code)
        }
        if case let APIError.http(status, _) = error { return status == 429 || (500...599).contains(status) }
        return false
    }
    static func isOnline(verified: Bool, trustRevoked: Bool, lastObservation: Date, now: Date) -> Bool {
        guard !trustRevoked else { return false }
        return verified || (0..<recoveryGrace).contains(now.timeIntervalSince(lastObservation))
    }
}

@MainActor
final class LocalDeviceDirectory: ObservableObject {
    typealias HealthTransport = @Sendable (URLRequest) async throws -> WiredHTTPResponse
    private let credentials: any LocalDeviceCredentialStoring
    private let healthTransport: HealthTransport
    private let telemetryInterval: Duration
    private let legacyBinding: () -> String?
    private let bluetoothReady: (String) -> Bool
    private let apiFactory: @Sendable (LocalAgentRoute) -> AirSIMAPI
    private let e2eKeys: any E2EKeyStoring
    private final class Peer {
        let endpoint: VoWLANEndpoint
        let api: AirSIMAPI
        let credential: VoWLANCredential
        let epoch: UInt64
        var metadata: VoWLANHealthIdentity
        var simSlotsReceivedAt = Date()
        var telemetry: Task<Void, Never>?
        func cancelPolling() {
            poll?.cancel(); poll = nil
            telemetry?.cancel(); telemetry = nil
        }
        var verified = true
        var displayTrustRevoked = false
        var lastObservation = Date()
        var revision: UInt64 = AgentEventCursor.initial
        var poll: Task<Void, Never>?
        init(endpoint: VoWLANEndpoint, api: AirSIMAPI, credential: VoWLANCredential, epoch: UInt64,
             metadata: VoWLANHealthIdentity) {
            self.endpoint = endpoint; self.credential = credential; self.epoch = epoch; self.metadata = metadata
            self.api = api
        }
    }
    private var peers: [String: Peer] = [:]
    private var verification: [String: UUID] = [:]
    private var pendingCredentials: [String: VoWLANCredential] = [:]
    /// The E2E SMS key change of a claim, committed with the credential it arrived with.
    private var pendingE2E: [String: (credential: VoWLANCredential, change: E2EPairingKeyChange)] = [:]
    private var epoch: UInt64 = 0
    private var enabled = false
    private var forgotten = Set<String>()
    var onCallEvent: ((DeviceCallEvent) -> Void)?
    var onCallSnapshot: ((String, CallStatus) -> Void)?
    var onHistory: (([CallRecord], String) -> Bool)?
    var onVerified: ((AirSIMAPI) -> Void)?
    init(credentials: any LocalDeviceCredentialStoring = KeychainLocalDeviceCredentials(),
         legacyBinding: @escaping () -> String? = { AndroidAgentBindingPreference.selected() },
         bluetoothReady: @escaping (String) -> Bool = { _ in false },
         apiFactory: @escaping @Sendable (LocalAgentRoute) -> AirSIMAPI = { AirSIMAPI(route: $0) },
         e2eKeys: any E2EKeyStoring = KeychainE2EKeyStore.shared,
         telemetryInterval: Duration = .seconds(60),
         healthTransport: @escaping HealthTransport = { request in
             try await WiredHTTPTransport().send(request)
         }) {
        self.credentials = credentials; self.legacyBinding = legacyBinding
        self.bluetoothReady = bluetoothReady; self.healthTransport = healthTransport
        self.apiFactory = apiFactory
        self.e2eKeys = e2eKeys
        self.telemetryInterval = telemetryInterval
    }
    var agentIDs: [String] { Array(peers.keys).sorted() }
    func lastObservation(for agentID: String) -> Date? { peers[agentID]?.lastObservation }
    func transportEpoch(for agentID: String) -> UInt64 { peers[agentID]?.epoch ?? 0 }
    func isOnlineForDisplay(_ agentID: String, at now: Date = Date()) -> Bool {
        guard let peer = peers[agentID] else { return false }
        return LocalDeviceDisplayPolicy.isOnline(verified: peer.verified,
            trustRevoked: peer.displayTrustRevoked, lastObservation: peer.lastObservation, now: now)
    }
    func presentationMetadata(for agentID: String) -> VoWLANHealthIdentity? {
        isOnlineForDisplay(agentID) ? peers[agentID]?.metadata : nil
    }
    func presentationRoute(for agentID: String) -> LocalAgentRoute? {
        isOnlineForDisplay(agentID) ? peers[agentID]?.api.route : nil
    }
    func metadata(for agentID: String) -> VoWLANHealthIdentity? { peers[agentID]?.verified == true ? peers[agentID]?.metadata : nil }
    func simTelemetry(for agentID: String, forDisplay: Bool = false) -> (slots: [AndroidSIMSlot], receivedAt: Date)? {
        guard let peer = peers[agentID], (forDisplay ? isOnlineForDisplay(agentID) : peer.verified),
              let slots = peer.metadata.simSlots else { return nil }
        return (slots, peer.simSlotsReceivedAt)
    }
    func routes(for agentID: String) -> LocalDeviceRoutes? {
        let bluetooth = bluetoothReady(agentID)
        guard peers[agentID] != nil || bluetooth else { return nil }
        return LocalDeviceRoutes(agentID: agentID,
            vowlan: peers[agentID]?.verified == true ? peers[agentID]?.endpoint : nil,
            bluetoothReady: bluetooth)
    }
    func api(for agentID: String) -> AirSIMAPI? { peers[agentID]?.verified == true ? peers[agentID]?.api : nil }
    func stagePairing(agentID: String, credential: VoWLANCredential, e2e: E2EPairingKeyChange? = nil) {
        forgotten.remove(agentID)
        pendingCredentials[agentID] = credential
        pendingE2E[agentID] = e2e.map { (credential, $0) }
    }

    /// The claim reply is not authenticated, so its E2E SMS key change waits until the credential
    /// it arrived with is proven (route proof or signed health), like the credential itself.
    /// Synchronous on purpose: verifyPairing must not suspend between its token check and the
    /// peer update.
    private func commitStagedE2E(agentID: String, credential: VoWLANCredential) throws {
        guard let staged = pendingE2E[agentID], staged.credential == credential else { return }
        switch staged.change {
        case .save(let record): try e2eKeys.save(record, agentID: agentID)
        case .remove: e2eKeys.remove(agentID: agentID)
        }
        pendingE2E.removeValue(forKey: agentID)
    }

    /// Persists a pairing whose encrypted route proof already verified. A
    /// transient Tailscale health timeout must not discard the pairing before a
    /// later probe can authenticate it.
    func persistPairing(
        agentID: String,
        credential: VoWLANCredential,
        endpoint: VoWLANEndpoint,
        deviceName: String?
    ) async throws {
        guard !agentID.isEmpty, PairedAndroidDeviceStore.permits(agentID) else {
            throw VoWLANControllerError.notPaired
        }
        let store = credentials
        try await Task.detached { try store.save(credential, agentID: agentID) }.value
        VoWLANPairingRecordStore.remember(
            agentID: agentID, credential: credential, endpoint: endpoint,
            deviceName: deviceName)
        try commitStagedE2E(agentID: agentID, credential: credential)
        pendingCredentials.removeValue(forKey: agentID)
    }
    func verify(agentID: String, endpoint: VoWLANEndpoint) async throws {
        guard !forgotten.contains(agentID) else { throw VoWLANControllerError.notPaired }
        let store = credentials
        let binding = legacyBinding()
        // Upgrades can have a valid legacy pairing but no explicit default
        // device. The nonce-bound proof below, not the advertisement, binds it.
        let mayMigrate = binding == nil || binding == agentID
        let staged = pendingCredentials[agentID]
        let credential = await Task.detached {
            staged ?? store.load(agentID: agentID) ?? (mayMigrate && !endpoint.usesTLS ? store.legacy() : nil)
        }.value
        guard let credential else { throw VoWLANControllerError.notPaired }
        // A directory refresh may still hold an old candidate after the user
        // disabled/replaced its remote route while Keychain loading was in flight.
        if endpoint.usesTLS {
            guard VoWLANManualRouteStore.routes().contains(where: {
                $0.agentID == agentID && $0.isRemote && $0.endpoint == endpoint
            }) else { throw CancellationError() }
        }
        try await verifyPairing(agentID: agentID, endpoint: endpoint, credential: credential)
    }

    func verifyCandidates(_ candidates: [VoWLANDiscoveredAgent]) async {
        await withTaskGroup(of: Void.self) { group in
            for candidate in candidates where PairedAndroidDeviceStore.permits(candidate.id) {
                if routes(for: candidate.id)?.vowlan == candidate.endpoint { continue }
                group.addTask { [self] in
                    guard !Task.isCancelled else { return }
                    try? await verify(agentID: candidate.id, endpoint: candidate.endpoint)
                }
            }
        }
    }
    func verifyPairing(agentID: String, endpoint: VoWLANEndpoint, credential: VoWLANCredential) async throws {
        guard !agentID.isEmpty, PairedAndroidDeviceStore.permits(agentID),
              !VoWLANPairingRecordStore.isExcluded(agentID: agentID, endpoint: endpoint) else { throw VoWLANControllerError.notPaired }
        let token = UUID()
        verification[agentID] = token
        let identity: VoWLANHealthIdentity
        do { identity = try await authenticatedHealth(agentID: agentID, endpoint: endpoint, credential: credential) }
        catch {
            if !Task.isCancelled, verification[agentID] == token, peers[agentID]?.endpoint == endpoint {
                peers[agentID]?.verified = false
                peers[agentID]?.displayTrustRevoked = (peers[agentID]?.displayTrustRevoked ?? false) || !LocalDeviceDisplayPolicy.isTransient(error)
                objectWillChange.send()
            }
            throw error
        }
        try Task.checkCancellation()
        guard verification[agentID] == token, PairedAndroidDeviceStore.permits(agentID) else { throw CancellationError() }
        let store = credentials
        try await Task.detached { try store.save(credential, agentID: agentID) }.value
        guard verification[agentID] == token,
              !VoWLANPairingRecordStore.isExcluded(agentID: agentID, endpoint: endpoint) else { throw CancellationError() }
        VoWLANPairingRecordStore.remember(
            agentID: agentID, credential: credential, endpoint: endpoint,
            deviceName: identity.deviceName, replaceSameHost: true)
        try commitStagedE2E(agentID: agentID, credential: credential)
        pendingCredentials.removeValue(forKey: agentID)
        if let old = peers[agentID], old.endpoint == endpoint, old.credential == credential {
            // The address can stay identical across VPN -> Wi-Fi. A successful
            // new proof must supersede the old path's long poll as well, or its
            // delayed failure can mark this freshly verified peer offline.
            old.cancelPolling()
            old.revision = AgentEventCursor.initial
            old.metadata = identity; old.verified = true; old.displayTrustRevoked = false
            old.simSlotsReceivedAt = Date()
            old.lastObservation = Date()
        } else {
            peers[agentID]?.cancelPolling()
            epoch &+= 1
            peers[agentID] = Peer(endpoint: endpoint,
                api: apiFactory(.vowlan(endpoint: endpoint, credential: credential)),
                credential: credential, epoch: epoch, metadata: identity)
        }
        objectWillChange.send()
        if let api = api(for: agentID) { onVerified?(api) }
        if enabled { subscribe(agentID: agentID) }
    }
    func invalidateEndpoint(agentID: String, endpoint: VoWLANEndpoint) {
        verification[agentID] = UUID()
        if peers[agentID]?.endpoint == endpoint {
            peers.removeValue(forKey: agentID)?.cancelPolling()
            objectWillChange.send()
        }
    }
    func invalidateRemoteRoute(agentID: String) {
        verification[agentID] = UUID()
        if peers[agentID]?.endpoint.usesTLS == true {
            peers.removeValue(forKey: agentID)?.cancelPolling()
            objectWillChange.send()
        }
    }

    func forget(agentID: String) async throws {
        forgotten.insert(agentID)
        verification[agentID] = UUID()
        peers.removeValue(forKey: agentID)?.cancelPolling()
        pendingCredentials.removeValue(forKey: agentID)
        pendingE2E.removeValue(forKey: agentID)
        let store = credentials
        await Task.detached { store.remove(agentID: agentID) }.value
        objectWillChange.send()
    }
    func start() {
        enabled = true
        for id in peers.keys { subscribe(agentID: id) }
    }
    func stop(except agentID: String? = nil) {
        enabled = false
        for (id, peer) in peers where id != agentID { peer.cancelPolling() }
    }

    /// Do not wait for a suspended long poll or its exponential backoff on wake.
    /// Restart with an immediate authenticated snapshot; late old results are
    /// still rejected by the subscription's cancellation/peer identity checks.
    func refreshAfterForeground() {
        guard enabled else { return }
        for (id, peer) in peers {
            peer.cancelPolling()
            peer.revision = AgentEventCursor.initial
            subscribe(agentID: id)
        }
    }

    /// Re-authenticate every peer on the recovered network. Keep device/call
    /// epochs intact: a network route change is not a new Android call session.
    /// AppModel defers this while a call owns the route.
    func refreshAfterNetworkRecovery() {
        guard enabled else { return }
        for (id, peer) in peers {
            verification[id] = UUID()
            peer.cancelPolling()
            peer.verified = false
            peer.revision = AgentEventCursor.initial
            subscribe(agentID: id)
        }
        objectWillChange.send()
    }

    func verifyCallRoute(agentID: String, route: LocalAgentRoute, timeout: TimeInterval) async throws {
        switch route {
        case let .vowlan(endpoint, credential):
            _ = try await VoWLANAuthenticatedHealth.fetch(agentID: agentID, endpoint: endpoint,
                credential: credential, timeout: timeout, transport: healthTransport)
        }
    }

    func resumeCallEvents(agentID: String, on route: LocalAgentRoute) {
        guard let peer = peers[agentID], peer.api.route == route,
              enabled || peer.poll != nil else { return }
        peer.cancelPolling()
        peer.revision = AgentEventCursor.initial
        subscribe(agentID: agentID)
    }

    private func authenticatedHealth(agentID: String, endpoint: VoWLANEndpoint,
                                     credential: VoWLANCredential) async throws -> VoWLANHealthIdentity {
        try await VoWLANAuthenticatedHealth.fetch(agentID: agentID, endpoint: endpoint,
            credential: credential, transport: healthTransport)
    }

    /// Supplementary telemetry never waits in the call-event loop. A timeout does
    /// not declare an otherwise responsive call connection offline.
    func refreshSIMTelemetry(agentID: String) async {
        guard let peer = peers[agentID], peer.verified else { return }
        let generation = verification[agentID]
        let requestedAt = Date()
        do {
            let identity = try await authenticatedHealth(agentID: agentID,
                endpoint: peer.endpoint, credential: peer.credential)
            guard !Task.isCancelled, peers[agentID] === peer, peer.verified,
                  verification[agentID] == generation,
                  requestedAt.timeIntervalSinceReferenceDate >= peer.simSlotsReceivedAt.timeIntervalSinceReferenceDate,
                  let slots = identity.simSlots else { return }
            // nil means unsupported; [] is an authenticated SIM removal.
            peer.metadata.simSlots = slots
            peer.simSlotsReceivedAt = requestedAt
            objectWillChange.send()
        } catch { /* Preserve the last sample's original expiry; retry on the next tick. */ }
    }

    private func subscribe(agentID: String) {
        guard let peer = peers[agentID], peer.poll == nil else { return }
        let telemetryInterval = self.telemetryInterval
        peer.telemetry = Task { [weak self, weak peer] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: telemetryInterval) } catch { return }
                guard let self, let peer, self.peers[agentID] === peer else { return }
                await self.refreshSIMTelemetry(agentID: agentID)
            }
        }
        peer.poll = Task { [weak self, weak peer] in
            guard let peer else { return }
            var legacy = false
            var backoff = 2
            var ended = Set<String>()
            var acknowledged = Set<String>()
            while !Task.isCancelled {
                do {
                    if !peer.verified {
                        guard let self else { return }
                        let identity = try await self.authenticatedHealth(agentID: agentID,
                            endpoint: peer.endpoint, credential: peer.credential)
                        guard self.peers[agentID] === peer, !Task.isCancelled else { return }
                        peer.metadata = identity; peer.verified = true; peer.displayTrustRevoked = false
                        peer.simSlotsReceivedAt = Date()
                        peer.lastObservation = Date()
                        peer.revision = AgentEventCursor.initial
                        self.objectWillChange.send()
                        self.onVerified?(peer.api)
                    }
                    let status: CallStatus
                    do {
                        status = legacy ? try await peer.api.callStatus()
                            : try await peer.api.waitForCallEvent(after: peer.revision, timeout: 25)
                    } catch APIError.http(404, _) { legacy = true; continue }
                    guard let self, self.peers[agentID] === peer, !Task.isCancelled else { return }
                    self.onCallSnapshot?(agentID, status)
                    backoff = 2
                    peer.lastObservation = Date()
                    peer.revision = AgentEventCursor.advanced(from: peer.revision, to: status.revision ?? 0)
                    let history = (status.history ?? []).filter { $0.isTerminal && !acknowledged.contains($0.id) }
                    if let call = status.active {
                        self.onCallEvent?(Self.event(agentID: agentID, call: call, epoch: peer.epoch))
                    }
                    for call in status.history ?? [] where call.isTerminal && ended.insert(call.id).inserted {
                        self.onCallEvent?(Self.event(agentID: agentID, call: call, epoch: peer.epoch, terminal: true))
                    }
                    if ended.count > 256 { ended.removeAll() }
                    // Current call events must not wait for supplemental ACK I/O.
                    let shouldAcknowledge = !history.isEmpty && self.onHistory?(history, agentID) == true
                    if shouldAcknowledge {
                        do {
                            try await peer.api.acknowledgeCallHistory(ids: history.map(\.id))
                            guard self.peers[agentID] === peer, !Task.isCancelled else { return }
                            acknowledged.formUnion(history.map(\.id))
                        } catch { /* Keep undelivered history for the next authenticated snapshot. */ }
                    }
                    // A broken/old server can return an unchanged response immediately.
                    // Bound the loop even when the peer ignores its long-poll timeout.
                    try await Task.sleep(for: legacy ? .seconds(2) : .milliseconds(150))
                } catch {
                    guard let self, self.peers[agentID] === peer, !Task.isCancelled else { return }
                    if error is CancellationError || (error as? URLError)?.code == .cancelled {
                        try? await Task.sleep(for: .milliseconds(150)); continue
                    }
                    peer.verified = false
                    peer.displayTrustRevoked = peer.displayTrustRevoked || !LocalDeviceDisplayPolicy.isTransient(error)
                    self.objectWillChange.send()
                    do {
                        try await Task.sleep(for: .seconds(backoff))
                        backoff = min(10, backoff * 2)
                    } catch { if Task.isCancelled { return } }
                }
            }
        }
    }

    private static func event(agentID: String, call: CallRecord, epoch: UInt64, terminal: Bool = false) -> DeviceCallEvent {
        let state: CallLifecycleState
        switch call.state {
        case "incoming", "waiting": state = .ringing
        case "active", "held": state = .active
        case "ended": state = .ended
        case "failed": state = .failed
        default: state = .connecting
        }
        return DeviceCallEvent(agentID: agentID, callID: call.androidID ?? call.id, state: terminal ? .ended : state,
            transport: .vowlan, transportEpoch: epoch, number: call.number, direction: call.direction, backendCallID: call.id, slotIndex: call.slotIndex)
    }
}
