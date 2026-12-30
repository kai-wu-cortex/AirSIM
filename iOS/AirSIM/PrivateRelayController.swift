import CryptoKit
import DeviceCheck
import Foundation
import UIKit

extension PrivateRelayProfile {
    var registration: AgentPushRegistration {
        AgentPushRegistration(cloudModeEnabled: true, deviceID: deviceID, deviceSecret: deviceSecret,
            token: "", alertToken: "", watchVoIPToken: "", watchBundleID: "", liveActivityPushToStartToken: "",
            bundleID: Bundle.main.bundleIdentifier ?? "com.example.airsim", environment: APNsEnvironment.current,
            relayURL: origin, privateRelay: true)
    }
}

@MainActor
final class PrivateRelayController: ObservableObject {
    static let shared = PrivateRelayController()
    private static let selection = "airsim.private-relay.selected"
    private static let retryKey = "airsim.private-relay.retry-revoke"
    private let client = PrivateRelayClient()
    private let keys = KeychainE2EKeyStore.shared
    private var listener: Task<Void, Never>?
    private var refreshing = false
    private var retryingRevocation = false
    private var operating = false
    private var sequence: UInt64 = 0
    weak var receiver: AirSIMNotificationDelegate?
    @Published private(set) var isSelected = UserDefaults.standard.bool(forKey: selection)
    @Published private(set) var hasDeferredRevocations = UserDefaults.standard.bool(forKey: retryKey)
    @Published private(set) var inboxState: RelayPathState.Inbox = .idle
    @Published private(set) var relayWakeConfirmed: Bool?
    @Published private(set) var wakeRefreshFailed = false
    @Published private(set) var profile: PrivateRelayProfile?
    var active: PrivateRelayProfile? { isSelected && profile?.ready == true ? profile : nil }
    var canConfigureBeforePairing: Bool {
        PairedAndroidDeviceStore.records().isEmpty &&
            (VoIPPushController.shared.registrationAPIs?() ?? []).isEmpty
    }

    private init() {
        if isSelected { profile = try? PrivateRelayVault.read() }
    }

    private func save(_ newValue: PrivateRelayProfile?) throws {
        try PrivateRelayVault.save(newValue)
        UserDefaults.standard.set(newValue != nil, forKey: Self.selection)
        profile = newValue
        isSelected = newValue != nil
    }

    private func validateChange(requireSignaling: Bool = true) throws {
        guard !VoIPPushController.shared.callInProgress(), !CallKitController.shared.currentCallIsAnswered
            else { throw PrivateRelayError.busy }
        guard (!requireSignaling || CloudSignalingPreference.isEnabled()), !RelayEgressGate.shared.isBlocked else {
            throw PrivateRelayError.missingAgent
        }
    }

    private func pairedCandidates() async throws -> [(AirSIMAPI, String)] {
        var list: [(AirSIMAPI, String)] = []
        for api in VoIPPushController.shared.registrationAPIs?() ?? [] where api.route.credential != nil {
            guard let status = try? await api.pushStatus(), !status.preservesLocalPairing,
                  let id = try? await api.privateRelayCommand("probe"), PairedAndroidDeviceStore.permits(id),
                  !list.contains(where: { $0.1 == id }) else { continue }
            list.append((api, id))
        }
        guard !list.isEmpty else { throw PrivateRelayError.missingAgent }
        return list
    }

    func install(_ invite: PrivateRelayInvite?, beforePairing: Bool = false) async throws {
        guard !operating, !refreshing, active == nil, profile?.restoring != true else { throw PrivateRelayError.busy }
        operating = true
        defer { operating = false }
        try await VoIPPushController.shared.withPrivateRelayChange {
            try self.validateChange(requireSignaling: false)
            guard self.keys.canStore() else { throw PrivateRelayError.locked }
            if beforePairing && (invite == nil || !self.canConfigureBeforePairing) { throw PrivateRelayError.missingAgent }
            let candidates = beforePairing ? [] : try await self.pairedCandidates()
            let candidate: PrivateRelayProfile
            if let invite {
                guard !self.isSelected else { throw PrivateRelayError.pending }
                _ = try await self.client.health(invite.origin, bundle: Bundle.main.bundleIdentifier)
                try self.validateChange(requireSignaling: false)
                var new = try PrivateRelayProfile(origin: invite.origin, deviceID: PrivateRelayFormat.random(16),
                                                  deviceSecret: PrivateRelayFormat.random(32))
                new.previousSignaling = CloudSignalingPreference.isEnabled()
                try await self.client.register(new, bundle: new.registration.bundleID,
                                               environment: new.registration.environment, invite: invite.invite)
                try self.validateChange(requireSignaling: false)
                new.pending = !beforePairing
                try self.save(new)
                candidate = new
            } else {
                guard let pending = self.profile, pending.pending else { throw PrivateRelayError.locked }
                candidate = pending
            }
            // No ordinary Relay registration may run between user confirmation and
            // committing the new identity, even on a phone with cloud signaling off.
            CloudSignalingPreference.set(true)
            if beforePairing { return }
            // Only one confirmed agent is needed for the initial transition. The normal
            // per-route sync subsequently covers other paired Standalone phones.
            guard let (api, id) = candidates.first(where: { candidate.agents.isEmpty || candidate.agents.contains($0.1) })
            else { throw PrivateRelayError.missingAgent }
            do {
                try await self.apply(api, agentID: id)
                guard var completed = self.profile else { throw PrivateRelayError.locked }
                completed.pending = false
                try self.save(completed)
            } catch { throw PrivateRelayError.pending }
        }
        foregroundChanged()
    }

    func notePairing(_ id: String, registration: AgentPushRegistration) throws {
        guard registration.privateRelay, var current = active, current.deviceID == registration.deviceID,
              !current.agents.contains(id) else { return }
        if let key = try keys.record(agentID: id), key.deviceID != current.deviceID {
            current.previousKeys[id] = key
        }
        current.agents.append(id)
        try save(current)
    }

    func forget(_ id: String) {
        guard var current = profile else { return }
        current.agents.removeAll { $0 == id }
        current.previousKeys.removeValue(forKey: id)
        try? save(current)
    }

    private func apply(_ api: AirSIMAPI, agentID: String) async throws {
        try validateChange()
        guard var p = profile, PairedAndroidDeviceStore.permits(agentID),
              VoIPPushController.shared.registrationAPIs?().contains(where: { $0.route == api.route }) == true
        else { throw PrivateRelayError.wrongAgent }
        let current = try keys.record(agentID: agentID)
        if !p.agents.contains(agentID) {
            if let current, current.deviceID != p.deviceID { p.previousKeys[agentID] = current }
            p.agents.append(agentID)
            try save(p) // Crash recovery: remember the affected phone before the first write.
        }
        let smsKey: Data
        if let current, current.deviceID == p.deviceID {
            smsKey = current.key
        } else {
            smsKey = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
            try keys.save(E2EKeyRecord(key: smsKey, deviceID: p.deviceID), agentID: agentID)
        }
        _ = try await api.privateRelayCommand("apply", agentID: agentID, profile: p, registration: p.registration, smsKey: smsKey)
        try validateChange()
    }

    func sync(_ api: AirSIMAPI) async throws {
        guard active != nil, !operating, !refreshing else { throw PrivateRelayError.busy }
        let id = try await api.privateRelayCommand("probe")
        try await apply(api, agentID: id)
    }

    func restore() async throws {
        guard !operating, !refreshing, let current = profile else { throw PrivateRelayError.busy }
        operating = true
        defer { operating = false }
        try await VoIPPushController.shared.withPrivateRelayChange {
            try self.validateChange(requireSignaling: false)
            let needed = current.agents.filter { PairedAndroidDeviceStore.permits($0) }
            let routes = needed.isEmpty ? [] : try await self.pairedCandidates()
            guard needed.allSatisfy({ id in routes.contains { $0.1 == id } }) else { throw PrivateRelayError.missingAgent }
            if current.wake != nil { try await self.revokeWake(restoring: true) }
            // A successful restore can lose its response. Freeze automatic sync
            // before the first write and retry every idempotent restore on demand.
            guard var restoring = self.profile, restoring.deviceID == current.deviceID else { throw PrivateRelayError.locked }
            restoring.restoring = true
            try self.save(restoring)
            self.stop()
            for (api, id) in routes where needed.contains(id) {
                _ = try await api.privateRelayCommand("restore", agentID: id, profile: current)
            }
            for id in needed where try self.keys.record(agentID: id)?.deviceID == current.deviceID {
                if let previous = current.previousKeys[id] { try self.keys.save(previous, agentID: id) }
                else { self.keys.remove(agentID: id) }
            }
            try self.save(nil)
            if let enabled = current.previousSignaling { CloudSignalingPreference.set(enabled) }
        }
    }

    func stop() {
        sequence &+= 1
        listener?.cancel()
        listener = nil
        inboxState = .idle
        relayWakeConfirmed = nil
        wakeRefreshFailed = false
    }

    func foregroundChanged() {
        if hasDeferredRevocations, UIApplication.shared.applicationState == .active,
           CloudSignalingPreference.isEnabled(), !RelayEgressGate.shared.isBlocked {
            Task { try? await retryRevocations() }
        }
        if isSelected && profile == nil { profile = try? PrivateRelayVault.read() }
        guard let p = active, CloudSignalingPreference.isEnabled(), !RelayEgressGate.shared.isBlocked,
              UIApplication.shared.applicationState == .active else { stop(); return }
        if p.wake != nil { Task { try? await refreshWake() } }
        ensureForegroundInbox()
    }

    /// Idempotent on foreground entry or a live status refresh. Does not enroll,
    /// register a device, change the selected server or change wake preferences.
    func ensureForegroundInbox() {
        guard listener == nil, let p = active, CloudSignalingPreference.isEnabled(),
              !RelayEgressGate.shared.isBlocked, UIApplication.shared.applicationState == .active else { return }
        sequence &+= 1
        let epoch = sequence
        inboxState = .connecting
        listener = Task { [weak self] in await self?.listen(p, epoch: epoch) }
    }

    private func listen(_ p: PrivateRelayProfile, epoch: UInt64) async {
        defer {
            if sequence == epoch {
                listener = nil
                inboxState = .idle
                relayWakeConfirmed = nil
            }
        }
        var ack: [String] = []
        var retry: [String] = []
        var retries = 0
        var initial = true
        while !Task.isCancelled && epoch == sequence && active?.deviceID == p.deviceID &&
                UIApplication.shared.applicationState == .active && CloudSignalingPreference.isEnabled() {
            do {
                let requestedWake = active?.wake
                let response = try await client.poll(p, ack: ack, retry: retry, wait: initial ? 0 : 20_000)
                initial = false
                guard sequence == epoch, !Task.isCancelled, active?.deviceID == p.deviceID,
                      CloudSignalingPreference.isEnabled(), UIApplication.shared.applicationState == .active else { return }
                ack.removeAll()
                retry.removeAll()
                // The poll can straddle a toggle. Ignore an answer about an older grant.
                if let requestedWake, !requestedWake.retiring, requestedWake == active?.wake,
                   !operating, !refreshing {
                    relayWakeConfirmed = response.wake_enabled
                }
                for envelope in response.events {
                    guard sequence == epoch, let receiver else { return }
                    if let payload = try? p.open(envelope), await receiver.acceptPrivateEvent(payload) {
                        ack.append(envelope.id)
                    } else if envelope.kind == "sms", PrivateRelayFormat.hex(envelope.id, count: 64) {
                        retry.append(envelope.id)
                    }
                }
                guard sequence == epoch else { return }
                if ack.count < response.events.count {
                    inboxState = .deferred
                    if retry.isEmpty { try await Task.sleep(nanoseconds: 1_000_000_000) }
                } else {
                    inboxState = .listening
                }
                retries = 0
            } catch {
                guard !Task.isCancelled, sequence == epoch else { return }
                inboxState = .retrying
                initial = true
                retries = min(retries + 1, 5)
                try? await Task.sleep(nanoseconds: UInt64(1 << retries) * 500_000_000)
            }
        }
    }

    private var buildGateway: String? {
        Bundle.main.object(forInfoDictionaryKey: "AirSIMWakeGatewayURL") as? String
    }
    var hasOfficialGateway: Bool {
        guard let gateway = buildGateway else { return false }
        return PrivateRelayFormat.origin(gateway) == gateway && gateway != active?.origin
    }

    func setWake(_ enabled: Bool) async throws {
        guard !operating, !refreshing, let p = active else { throw PrivateRelayError.busy }
        try validateChange(requireSignaling: enabled)
        operating = true
        defer { operating = false }
        if !enabled { try await revokeWake(); return }
        wakeRefreshFailed = false
        guard p.wake == nil, hasOfficialGateway else { throw PrivateRelayError.wakeUnavailable }
        do { try await refreshWake(force: true) }
        catch {
            if active?.wake?.retiring == true { try? await revokeWake() }
            throw PrivateRelayError.wakeUnavailable
        }
    }

    private func refreshWake(force: Bool = false) async throws {
        guard !refreshing, !operating || force, let p = active, force || p.wake != nil,
              CloudSignalingPreference.isEnabled(), !RelayEgressGate.shared.isBlocked else { return }
        refreshing = true
        var completed = false
        let epoch = sequence
        defer {
            refreshing = false
            if epoch == sequence, active?.deviceID == p.deviceID, !completed, !Task.isCancelled {
                wakeRefreshFailed = true
            }
        }
        if !force, !p.wakeEnabled {
            try await revokeWake()
            completed = true
            return
        }
        guard hasOfficialGateway, DCDevice.current.isSupported,
              let tokens = VoIPPushController.shared.privateWakeTokens else { throw PrivateRelayError.wakeUnavailable }
        let fingerprint = Data(SHA256.hash(data: Data((tokens.voip + "|" + tokens.alert).utf8))).base64EncodedString()
        if !force, p.wake?.tokenFingerprint == fingerprint, let refreshed = p.wake?.refreshedAt,
           (0..<86_400).contains(Date().timeIntervalSince(refreshed)) {
            wakeRefreshFailed = false
            completed = true
            return
        }
        let health = try await client.health(p.origin)
        let gateway = try await client.readyGateway(build: buildGateway, advertised: health.wake_gateway, origin: p.origin)
        guard !Task.isCancelled, !RelayEgressGate.shared.isBlocked, CloudSignalingPreference.isEnabled(),
              active?.deviceID == p.deviceID else { throw PrivateRelayError.wakeUnavailable }
        var grant = try p.wake ?? .init(gateway: gateway, route: PrivateRelayFormat.random(16),
                                        ticket: PrivateRelayFormat.random(32), owner: PrivateRelayFormat.random(32))
        guard grant.gateway == gateway else { throw PrivateRelayError.wakeUnavailable }
        let proof = try await DCDevice.current.generateToken()
        guard var current = active, current.deviceID == p.deviceID, CloudSignalingPreference.isEnabled()
        else { throw PrivateRelayError.wakeUnavailable }
        if force {
            // A crash or an ambiguous network reply may leave a remote grant.
            // On restart only revoke it. An incomplete opt-in can never auto-enroll.
            grant.retiring = true
            current.wake = grant
            try save(current)
        }
        try await client.enroll(grant, build: buildGateway, profile: p, proof: proof, voip: tokens.voip,
                                alert: tokens.alert, environment: p.registration.environment, bundle: p.registration.bundleID)
        guard active?.deviceID == p.deviceID, CloudSignalingPreference.isEnabled() else { throw PrivateRelayError.wakeUnavailable }
        try await client.setWake(p, grant: grant)
        guard var latest = active, latest.deviceID == p.deviceID else { throw PrivateRelayError.wrongAgent }
        grant.retiring = false
        grant.tokenFingerprint = fingerprint
        grant.refreshedAt = Date()
        latest.wake = grant
        try save(latest)
        completed = true
        relayWakeConfirmed = true
        wakeRefreshFailed = false
    }

    private func revokeWake(restoring: Bool = false) async throws {
        guard var p = active, var grant = p.wake else { return }
        grant.retiring = true
        p.wake = grant
        try save(p)
        // Block local acceptance immediately and attempt both sides even when one is down.
        let stopped: Void? = try? await client.setWake(p, grant: nil)
        let revoked: Void? = try? await client.revoke(grant, build: buildGateway, profile: p)
        // If the self-hosted server was lost, an acknowledged official revocation
        // still prevents all future deliveries. Never strand a user on a dead Relay.
        if restoring, stopped != nil, revoked == nil {
            // A down optional gateway must not block the user from leaving a
            // private Relay which has already confirmed that delivery is off.
            var saved = try PrivateRelayVault.revocations().filter { $0.discardAfter > Date() && $0.route != grant.route }
            saved.append(PrivateRelayRevocation(grant))
            try saveRevocations(saved)
        } else if revoked == nil || (stopped == nil && !restoring) {
            throw PrivateRelayError.unavailable
        }
        guard var latest = active, latest.deviceID == p.deviceID else { throw PrivateRelayError.wrongAgent }
        latest.wake = nil
        try save(latest)
        relayWakeConfirmed = nil
        wakeRefreshFailed = false
    }

    private func saveRevocations(_ entries: [PrivateRelayRevocation]) throws {
        try PrivateRelayVault.saveRevocations(entries)
        hasDeferredRevocations = !entries.isEmpty
        UserDefaults.standard.set(hasDeferredRevocations, forKey: Self.retryKey)
    }

    func retryRevocations() async throws {
        guard hasDeferredRevocations, !retryingRevocation, !RelayEgressGate.shared.isBlocked else { return }
        retryingRevocation = true
        defer { retryingRevocation = false }
        let saved = try PrivateRelayVault.revocations()
        for entry in saved {
            if entry.discardAfter > Date() {
                guard entry.gateway == buildGateway, !RelayEgressGate.shared.isBlocked else { continue }
                try await client.revoke(entry, build: buildGateway)
            }
            // A different route may have been queued while the HTTP request ran.
            try saveRevocations(PrivateRelayVault.revocations().filter { $0 != entry })
        }
        if saved.isEmpty { try saveRevocations([]) }
    }
}
