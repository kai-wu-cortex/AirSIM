import Combine
import Foundation
import CoreBluetooth
import UIKit

@MainActor
final class VoBLEDeviceSession {
    let central: VoBLECentralController
    let media: VoBLEGATTMediaTransport
    let audio: VoBLEAudioEngine
    let calls: VoBLECallCoordinator

    init(central: VoBLECentralController) {
        self.central = central
        media = VoBLEGATTMediaTransport(writer: central)
        audio = VoBLEAudioEngine(transport: media)
        calls = VoBLECallCoordinator(central: central, media: media, audio: audio)
    }
}

enum VoBLEAutoReconnectPolicy {
    static func delay(forAttempt attempt: Int) -> TimeInterval {
        let exponent = min(5, max(0, attempt - 1))
        return min(30, pow(2, Double(exponent)))
    }

    static func shouldReconnect(
        enabled: Bool, known: Bool, selected: Bool,
        state: VoBLEConnectionState
    ) -> Bool {
        guard enabled, known, selected else { return false }
        switch state {
        case .stopped, .failed, .scanning: return true
        default: return false
        }
    }
}

/// Bound discovery probes per window, rather than permanently blacklisting
/// an address after one interrupted authentication.
struct VoBLEAddressRecoveryBudget {
    private var attempted: Set<UUID> = []
    private var resetAt = Date.distantPast
    mutating func admit(_ id: UUID, now: Date) -> Bool {
        if now.timeIntervalSinceReferenceDate >= resetAt.timeIntervalSinceReferenceDate {
            attempted.removeAll()
            resetAt = now.addingTimeInterval(60)
        }
        guard attempted.count < 3, !attempted.contains(id) else { return false }
        attempted.insert(id)
        return true
    }
}

@MainActor
final class VoBLEDeviceHub: ObservableObject, VoBLECentralControlling {
    let radio: VoBLERadioController
    let placeholder: VoBLEDeviceSession
    @Published private(set) var selectedPeripheralID: UUID?
    private(set) var sessions: [UUID: VoBLEDeviceSession] = [:]
    var onSessionCreated: ((VoBLEDeviceSession) -> Void)?
    var onCallEvent: ((DeviceCallEvent) -> Void)?
    private let pairingStore: any VoBLEPairingStoring
    private let knownPeripheral: (UUID) -> Bool
    private let knownRecoveryAgent: (String) -> Bool
    private var observations: [UUID: Set<AnyCancellable>] = [:]
    private var radioObservation: AnyCancellable?
    @Published private var enabled = false
    private var handshake: UUID?
    private var pending: [VoBLEDiscoveredPeer] = []
    private var reconnectTasks: [UUID: Task<Void, Never>] = [:]
    private var reconnectAttempts: [UUID: Int] = [:]
    private var callActive = false
    private var recoveryAgentID: String?
    private var recoveryCandidates: [UUID: String] = [:]
    private var recoveryBudget = VoBLEAddressRecoveryBudget()
    private let now: () -> Date
    private let sleep: @MainActor (TimeInterval) async throws -> Void

    init(radio: VoBLERadioController? = nil, pairingStore: any VoBLEPairingStoring = VoBLEPairingStore(),
         knownPeripheral: ((UUID) -> Bool)? = nil,
         knownRecoveryAgent: @escaping (String) -> Bool = { id in
             PairedAndroidDeviceStore.records().contains { $0.id == id }
         }, now: @escaping () -> Date = Date.init,
         sleep: @escaping @MainActor (TimeInterval) async throws -> Void = {
             try await Task.sleep(for: .seconds($0))
         }) {
        self.radio = radio ?? VoBLERadioController()
        self.pairingStore = pairingStore
        self.knownRecoveryAgent = knownRecoveryAgent
        self.now = now
        self.sleep = sleep
        self.knownPeripheral = knownPeripheral ?? { id in
            PairedAndroidDeviceStore.records().contains { PairedAndroidDeviceStore.peripheralID(for: $0.id) == id }
        }
        placeholder = VoBLEDeviceSession(central: VoBLECentralController(radio: self.radio, pairingStore: pairingStore))
        radioObservation = self.radio.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
        self.radio.onDiscovered = { [weak self] peer in self?.discover(peer) }
        self.radio.onPoweredOn = { [weak self] in
            guard let self, self.enabled, let id = self.selectedPeripheralID else { return }
            // A connect requested during CBCentralManager initialization must
            // not be lost until the next 10s backoff or advertisement.
            self.attemptReconnect(id)
        }
        self.radio.onRestored = { [weak self] id in
            guard let self, self.isKnown(id) else { return }
            // The radio forwards the actual OS peripheral immediately after
            // this callback; cached IDs alone never mark a session ready.
            self.prepare(peripheralID: id).central.start()
        }
    }
    var selected: VoBLEDeviceSession { selectedPeripheralID.flatMap { sessions[$0] } ?? placeholder }
    /// Discovery UI only: the placeholder is not an authenticated peer/session.
    var pairingState: VoBLEConnectionState {
        if selectedPeripheralID != nil, selected.central.state != .stopped { return selected.central.state }
        guard enabled else { return .stopped }
        return radio.poweredOn ? .scanning : .bluetoothUnavailable
    }
    func start() {
        if !enabled { enabled = true }
        if recoveryAgentID == nil { recoveryAgentID = AndroidAgentBindingPreference.selected() }
        // A foreground transition retries promptly instead of waiting out backoff.
        reconnectTasks.values.forEach { $0.cancel() }
        reconnectTasks.removeAll()
        reconnectAttempts.removeAll()
        for value in sessions.values { value.central.start() }
        radio.start()
        if let selectedPeripheralID { attemptReconnect(selectedPeripheralID) }
        syncMediaScanPolicy()
        // Existing scan entries may precede the PushKit target selection.
        for peer in radio.discoveredPeers.suffix(3).reversed() { discover(peer) }
    }

    /// Pause the shared scanner only during a BLE call. An idle authenticated
    /// link must remain discoverable/reconnectable; pausing merely because a
    /// session is ready breaks multi-Agent discovery and existing tests.
    private func syncMediaScanPolicy() {
        if callActive || sessions.values.contains(where: { $0.audio.running }) {
            radio.pauseScanForMedia()
        } else {
            radio.resumeScanAfterMedia()
        }
    }

    func setCallActive(_ active: Bool) {
        guard callActive != active else { return }
        callActive = active
        syncMediaScanPolicy()
    }
    func restoreInBackgroundIfAuthorized() {
        guard UIApplication.shared.applicationState == .background,
              CBManager.authorization == .allowedAlways else { return }
        setApplicationIsBackground(true)
        start()
    }
    func setApplicationIsBackground(_ value: Bool) {
        for session in sessions.values { session.central.setApplicationIsBackground(value) }
    }
    func stop() { stop(except: nil) }
    func stop(except agentID: String?) {
        if enabled { enabled = false }
        pending.removeAll(); handshake = nil
        recoveryCandidates.removeAll(); recoveryAgentID = nil
        recoveryBudget = VoBLEAddressRecoveryBudget()
        reconnectTasks.values.forEach { $0.cancel() }
        reconnectTasks.removeAll()
        reconnectAttempts.removeAll()
        for (id, value) in sessions where value.central.authenticatedIdentity != agentID || agentID == nil {
            value.central.stop()
            radio.cancel(peripheralID: id)
        }
        if agentID == nil { radio.stop() }
    }
    func select(peripheralID: UUID) {
        guard sessions[peripheralID] != nil else { return }
        selectedPeripheralID = peripheralID
    }

    /// Called when the user switches Android Agent. Selecting a session is not
    /// enough: a stopped/never-connected session must be started and reconnected.
    func ensureConnected(agentID: String) {
        guard let peripheralID = PairedAndroidDeviceStore.peripheralID(for: agentID) else { return }
        recoveryAgentID = agentID
        selectedPeripheralID = peripheralID
        start()
    }
    func session(for agentID: String) -> VoBLECentralController? { bundle(for: agentID)?.central }
    func bundle(for agentID: String) -> VoBLEDeviceSession? {
        sessions.values.first { $0.central.state == .ready && $0.central.authenticatedIdentity == agentID }
    }
    func retainedBundle(for agentID: String) -> VoBLEDeviceSession? {
        sessions.values.first { $0.central.authenticatedIdentity == agentID || $0.central.recoverableIdentity == agentID }
    }
    func connect(_ peer: VoBLEDiscoveredPeer) {
        start()
        let value = prepare(peripheralID: peer.id)
        selectedPeripheralID = peer.id
        value.central.start()
        value.central.connect(peer)
    }
    func forget(agentID: String) async throws {
        guard let pair = sessions.first(where: {
            $0.value.central.authenticatedIdentity == agentID || $0.value.central.recoverableIdentity == agentID
        }) else {
            try await VoBLEPairingWorker(store: pairingStore).revoke(identity: agentID)
            return
        }
        let (id, value) = pair
        try await value.central.forgetDevice(agentID)
        value.central.stop()
        radio.cancel(peripheralID: id)
        sessions.removeValue(forKey: id)
        observations.removeValue(forKey: id)
        pending.removeAll { $0.id == id }
        reconnectTasks.removeValue(forKey: id)?.cancel()
        reconnectAttempts.removeValue(forKey: id)
        if selectedPeripheralID == id { selectedPeripheralID = nil }
        if handshake == id { handshake = nil; nextHandshake() }
        syncMediaScanPolicy()
        objectWillChange.send()
    }
    @discardableResult
    func prepare(peripheralID: UUID) -> VoBLEDeviceSession {
        if let existing = sessions[peripheralID] { return existing }
        let value = VoBLEDeviceSession(central: VoBLECentralController(radio: radio,
            peripheralID: peripheralID, pairingStore: pairingStore))
        sessions[peripheralID] = value
        value.calls.mediaPermission = { _ in false }
        onSessionCreated?(value)
        value.central.onHandshakeSettled = { [weak self, weak value] in
            guard let self, let value, self.enabled else { return }
            if self.handshake == peripheralID { self.handshake = nil }
            let failedRecovery = value.central.state != .ready
                && self.recoveryCandidates.removeValue(forKey: peripheralID) != nil
            // Observe the terminal event synchronously: failed -> scanning may
            // coalesce before the UI publisher delivers either state.
            if VoBLEAutoReconnectPolicy.shouldReconnect(enabled: self.enabled,
                known: self.isKnown(peripheralID), selected: self.isReconnectTarget(peripheralID),
                state: value.central.state) {
                self.scheduleReconnect(peripheralID)
            }
            // Do not start another central reentrantly from a disconnect callback.
            // The delayed task only drains the queue; it never clears ownership.
            Task { @MainActor [weak self, weak value] in
                guard let self else { return }
                // Rotating advertisers must not accumulate sessions indefinitely
                // now that the probe budget renews instead of stopping forever.
                if failedRecovery, let value, self.sessions[peripheralID] === value,
                   self.handshake != peripheralID, self.selectedPeripheralID != peripheralID,
                   value.central.state != .ready, !self.isKnown(peripheralID) {
                    value.central.stop()
                    self.sessions.removeValue(forKey: peripheralID)
                    self.observations.removeValue(forKey: peripheralID)
                }
                self.nextHandshake()
                if self.handshake == nil, let selected = self.selectedPeripheralID,
                   self.reconnectTasks[selected] == nil, self.sessions[selected]?.central.state != .ready {
                    self.scheduleReconnect(selected)
                }
            }
        }
        var subscriptions = Set<AnyCancellable>()
        value.central.$state.dropFirst().receive(on: DispatchQueue.main).sink { [weak self, weak value] state in
            guard let self, let value, value.central.state == state else { return }
            self.objectWillChange.send()
            if state == .ready, let expected = self.recoveryCandidates[peripheralID],
               self.recoveryAgentID == expected,
               value.central.authenticatedIdentity == expected {
                let oldID = self.selectedPeripheralID
                self.selectedPeripheralID = peripheralID
                if let oldID, oldID != peripheralID {
                    self.reconnectTasks.removeValue(forKey: oldID)?.cancel()
                    self.sessions[oldID]?.central.stop()
                }
                self.pending.removeAll { self.recoveryCandidates[$0.id] == expected }
                self.recoveryCandidates.removeAll()
                self.recoveryBudget = VoBLEAddressRecoveryBudget()
                Task { await AgentVerboseTraceRecorder.shared.recordEvent(source: "ios", category: "voble",
                    phase: "address_recovery_authenticated", title: "蓝牙新地址已通过原配对密钥验证") }
            }
            if state == .ready {
                self.reconnectAttempts[peripheralID] = 0
                self.reconnectTasks.removeValue(forKey: peripheralID)?.cancel()
            }
            if state == .ready, self.selectedPeripheralID == nil { self.selectedPeripheralID = peripheralID }
            if VoBLEAutoReconnectPolicy.shouldReconnect(
                enabled: self.enabled,
                known: self.isKnown(peripheralID),
                selected: self.isReconnectTarget(peripheralID),
                state: state
            ) {
                self.scheduleReconnect(peripheralID)
            }
        }.store(in: &subscriptions)
        value.central.$deviceInformation.dropFirst().sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &subscriptions)
        // The pairing sheet reads pendingSAS/errorMessage directly from the
        // selected central. Those @Published fields are not mirrored by $state,
        // so without this forward the six-digit code appears only after another
        // tap changes selectedPeripheralID and forces a re-render.
        value.central.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &subscriptions)
        value.audio.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
            self?.syncMediaScanPolicy()
        }.store(in: &subscriptions)
        observations[peripheralID] = subscriptions
        return value
    }

    private func isKnown(_ id: UUID) -> Bool {
        knownPeripheral(id)
    }

    private func isReconnectTarget(_ id: UUID) -> Bool {
        if let handshake, recoveryCandidates[handshake] != nil, handshake != id { return false }
        if selectedPeripheralID == id { return true }
        return selectedPeripheralID == nil && sessions.count == 1
    }

    private func scheduleReconnect(_ id: UUID) {
        guard enabled, isKnown(id), isReconnectTarget(id) else { return }
        // Keep a low-frequency recovery path after a long absence. Five failed
        // attempts used to leave the peer offline until manual selection/start.
        guard reconnectTasks[id] == nil, sessions[id]?.central.state != .ready else { return }
        let attempt = min(6, (reconnectAttempts[id] ?? 0) + 1)
        reconnectAttempts[id] = attempt
        let delay = VoBLEAutoReconnectPolicy.delay(forAttempt: attempt)
        let sleep = self.sleep
        reconnectTasks[id] = Task { [weak self] in
            do { try await sleep(delay) } catch { return }
            guard !Task.isCancelled, let self else { return }
            self.reconnectTasks.removeValue(forKey: id)
            self.attemptReconnect(id)
        }
    }

    private func attemptReconnect(_ id: UUID) {
        guard enabled, isKnown(id), isReconnectTarget(id) else { return }
        let value = prepare(peripheralID: id)
        guard value.central.state != .ready else { return }
        value.central.start()
        let mediaActive = callActive || sessions.values.contains(where: { $0.audio.running })
        if !mediaActive { radio.start() }
        // Do not attach a disconnected peripheral while the radio is unknown:
        // its connect would be dropped, yet the session would look connecting.
        guard radio.poweredOn else { return }
        reconnectTasks.removeValue(forKey: id)?.cancel()
        // Do not cancel discovery/authentication (or CoreBluetooth's pending
        // reconnect) merely because the hub's retry timer fired.
        let idle = VoBLEAutoReconnectPolicy.shouldReconnect(enabled: enabled, known: true,
            selected: true, state: value.central.state)
        if !mediaActive, idle, let peer = radio.discoveredPeers.first(where: { $0.id == id }) {
            value.central.connect(peer)
        } else if !mediaActive, idle, let peripheral = radio.peripheral(id) {
            value.central.connect(VoBLEDiscoveredPeer(
                id: id,
                name: peripheral.name ?? "AirSIM Android",
                signal: 0
            ))
        }
        // A powered-off radio or an RPA change may leave us scanning. Retry with
        // capped backoff; a ready state cancels this task from the state sink.
        let sleep = self.sleep
        reconnectTasks[id] = Task { [weak self] in
            do { try await sleep(10) } catch { return }
            guard !Task.isCancelled, let self else { return }
            self.reconnectTasks.removeValue(forKey: id)
            guard self.enabled, self.isKnown(id), self.isReconnectTarget(id) else { return }
            if self.sessions[id]?.central.state != .ready {
                self.scheduleReconnect(id)
            }
        }
    }
    private func discover(_ peer: VoBLEDiscoveredPeer) {
        let known = isKnown(peer.id), selected = selectedPeripheralID == peer.id
        Task { await AgentVerboseTraceRecorder.shared.recordEvent(source: "ios", category: "voble",
            phase: "discovered_peer_routing", title: "蓝牙发现目标匹配",
            fields: ["known_peer": String(known), "selected_peer": String(selected)]) }
        guard enabled, !pending.contains(where: { $0.id == peer.id }),
              sessions[peer.id]?.central.state != .ready, handshake != peer.id else { return }
        if !known {
            // Names/RSSI are discovery hints, never identities. Probe at most 3 per minute
            // rotated addresses, without granting media or permitting new pairing.
            guard !callActive, !sessions.values.contains(where: { $0.audio.running }),
                  recoveryCandidates[peer.id] == nil, recoveryCandidates.count < 3,
                  let agent = recoveryAgentID, bundle(for: agent) == nil,
                  knownRecoveryAgent(agent), recoveryBudget.admit(peer.id, now: now()) else { return }
            recoveryCandidates[peer.id] = agent
        }
        pending.append(peer)
        nextHandshake()
    }
    private func nextHandshake() {
        guard enabled, handshake == nil, !pending.isEmpty else { return }
        let peer = pending.removeFirst()
        if let expected = recoveryCandidates[peer.id],
           expected != recoveryAgentID || bundle(for: expected) != nil {
            // Ready arrives before the deferred selection sink. Never start
            // another probe in that gap and displace the authenticated link.
            nextHandshake()
            return
        }
        handshake = peer.id
        let value = prepare(peripheralID: peer.id)
        value.central.start()
        if let expected = recoveryCandidates[peer.id] {
            guard expected == recoveryAgentID else {
                handshake = nil
                nextHandshake()
                return
            }
            if let old = selectedPeripheralID, old != peer.id, sessions[old]?.central.state != .ready {
                reconnectTasks.removeValue(forKey: old)?.cancel()
                sessions[old]?.central.stop()
            }
            value.central.connectRecovered(peer, expectedIdentity: expected)
        } else {
            value.central.connect(peer)
        }
    }
}
