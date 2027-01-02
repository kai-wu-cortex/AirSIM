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
    private static let savedSelection = "airsim.private-relay.saved"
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
    @Published private(set) var savedOrigin: String?
    @Published private(set) var customGateway: String?
    @Published private(set) var gatewayLoaded = false
    var active: PrivateRelayProfile? { isSelected && profile?.ready == true ? profile : nil }
    var canConfigureBeforePairing: Bool {
        PairedAndroidDeviceStore.records().isEmpty &&
            (VoIPPushController.shared.registrationAPIs?() ?? []).isEmpty
    }

    private init() {
        loadGateway()
        loadProfile()
    }

    private func loadProfile() {
        // Never adopt credentials left by an earlier install. The ordinary
        // selection stays active if an inactive bookmark cannot be read.
        guard isSelected || UserDefaults.standard.bool(forKey: Self.savedSelection),
              let stored = try? PrivateRelayVault.read() else { return }
        if stored.suspended == true {
            savedOrigin = stored.origin
            isSelected = false
        } else if isSelected {
            profile = stored
        }
    }

    private func save(_ newValue: PrivateRelayProfile?) throws {
        try PrivateRelayVault.save(newValue)
        let saved = newValue?.suspended == true
        let selected = newValue != nil && !saved
        UserDefaults.standard.set(saved, forKey: Self.savedSelection)
        UserDefaults.standard.set(selected, forKey: Self.selection)
        savedOrigin = saved ? newValue?.origin : nil
        profile = selected ? newValue : nil
        isSelected = selected
    }

    func forgetSavedRelay() throws {
        guard !operating, !isSelected, let savedOrigin,
              let stored = try PrivateRelayVault.read(), stored.suspended == true,
              stored.origin == savedOrigin else { throw PrivateRelayError.busy }
        try save(nil)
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
        try await activate(invite.map(Activation.claim), beforePairing: beforePairing)
    }

    func resumeSavedRelay() async throws {
        guard !isSelected, let savedOrigin else { throw PrivateRelayError.busy }
        try await activate(.resume(savedOrigin), beforePairing: canConfigureBeforePairing)
    }

    private enum Activation {
        case claim(PrivateRelayInvite)
        case resume(String)
    }

    private func resumeIdentity(at origin: String) async throws -> PrivateRelayProfile {
        guard gatewayLoaded, let saved = try PrivateRelayVault.read(),
              saved.suspended == true, saved.origin == origin else { throw PrivateRelayError.locked }
        guard !isGateway(origin) else { throw PrivateRelayError.gatewayConflict }
        let identity = saved.identityOnly
        _ = try await client.health(origin, bundle: identity.registration.bundleID)
        try validateChange(requireSignaling: false)
        try await client.register(identity, bundle: identity.registration.bundleID,
                                  environment: identity.registration.environment)
        try validateChange(requireSignaling: false)
        return identity
    }

    // A nil source retries a previously committed, unacknowledged installation.
    private func activate(_ source: Activation?, beforePairing: Bool) async throws {
        guard !operating, !refreshing, active == nil, profile?.restoring != true, profile?.replacement == nil
        else { throw PrivateRelayError.busy }
        operating = true
        defer { operating = false }
        try await VoIPPushController.shared.withPrivateRelayChange {
            try self.validateChange(requireSignaling: false)
            guard self.keys.canStore() else { throw PrivateRelayError.locked }
            if beforePairing && !self.canConfigureBeforePairing { throw PrivateRelayError.missingAgent }
            let candidates = beforePairing ? [] : try await self.pairedCandidates()
            let candidate: PrivateRelayProfile
            if let source {
                guard !self.isSelected else { throw PrivateRelayError.pending }
                var new: PrivateRelayProfile
                switch source {
                case .claim(let invite): new = try await self.claim(invite)
                case .resume(let origin): new = try await self.resumeIdentity(at: origin)
                }
                guard !beforePairing || self.canConfigureBeforePairing else { throw PrivateRelayError.missingAgent }
                new.previousSignaling = CloudSignalingPreference.isEnabled()
                new.pending = !beforePairing
                try self.save(new)
                candidate = new
            } else {
                guard !beforePairing, let pending = self.profile, pending.pending else { throw PrivateRelayError.locked }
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

    private func claim(_ invite: PrivateRelayInvite, replacing: String? = nil) async throws -> PrivateRelayProfile {
        try invite.validateDestination(replacing: replacing)
        guard gatewayLoaded else { throw PrivateRelayError.locked }
        guard !isGateway(invite.origin) else { throw PrivateRelayError.gatewayConflict }
        _ = try await client.health(invite.origin, bundle: Bundle.main.bundleIdentifier)
        try validateChange(requireSignaling: replacing != nil)
        try invite.validateDestination(replacing: replacing)
        let new = try PrivateRelayProfile(origin: invite.origin, deviceID: PrivateRelayFormat.random(16),
                                          deviceSecret: PrivateRelayFormat.random(32))
        try await client.register(new, bundle: new.registration.bundleID,
                                  environment: new.registration.environment, invite: invite.invite)
        try validateChange(requireSignaling: replacing != nil)
        return new
    }

    /// During a replacement, the original standard backup is never activated. Keep
    /// the old private identity until all associated phones acknowledge one side.
    func replace(_ invite: PrivateRelayInvite, from deviceID: String) async throws {
        guard !operating, !refreshing, let current = active, current.deviceID == deviceID else { throw PrivateRelayError.busy }
        try invite.validateDestination(replacing: current.origin)
        operating = true
        defer { operating = false }
        try await VoIPPushController.shared.withPrivateRelayChange {
            try self.validateChange()
            guard self.keys.canStore() else { throw PrivateRelayError.locked }
            let routes = try await self.associatedRoutes(current)
            var oldKeys = [String: Data]()
            var newKeys = [String: Data]()
            for (api, id) in routes {
                try self.validateChange()
                guard let old = try self.keys.record(agentID: id), old.deviceID == current.deviceID,
                      old.key.count == 32 else { throw PrivateRelayError.locked }
                do { _ = try await api.privateRelayCommand("check_replace", agentID: id, profile: current, smsKey: old.key) }
                catch { throw PrivateRelayError.replacementUnavailable }
                oldKeys[id] = old.key
                newKeys[id] = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
            }
            try self.validateChange()
            guard self.active == current else { throw PrivateRelayError.wrongAgent }
            let new = try await self.claim(invite, replacing: current.origin)
            guard self.active == current else { throw PrivateRelayError.wrongAgent }
            // The invitation has now been consumed. Persist its result before the next network hop.
            var pending = current
            pending.pending = true
            pending.replacement = .init(origin: new.origin, deviceID: new.deviceID, deviceSecret: new.deviceSecret,
                                        oldKeys: oldKeys, newKeys: newKeys)
            try self.save(pending)
            self.stop()
            try await self.finishReplacement(pending, routes: routes, undo: false)
        }
        foregroundChanged()
    }

    func resumeReplacement(undo: Bool) async throws {
        guard !operating, !refreshing, let pending = profile, pending.replacement != nil else { throw PrivateRelayError.busy }
        operating = true
        defer { operating = false }
        try await VoIPPushController.shared.withPrivateRelayChange {
            try self.validateChange()
            // An outstanding old grant means no phone has been touched yet.
            let routes = undo && pending.wake != nil ? [] : try await self.associatedRoutes(pending)
            try await self.finishReplacement(pending, routes: routes, undo: undo)
        }
        foregroundChanged()
    }

    private func associatedRoutes(_ current: PrivateRelayProfile) async throws -> [(AirSIMAPI, String)] {
        let needed = current.agents.filter { PairedAndroidDeviceStore.permits($0) }
        let routes = needed.isEmpty ? [] : try await pairedCandidates().filter { needed.contains($0.1) }
        guard routes.count == needed.count else { throw PrivateRelayError.missingAgent }
        return routes
    }

    private func finishReplacement(_ saved: PrivateRelayProfile, routes: [(AirSIMAPI, String)], undo: Bool) async throws {
        try validateChange()
        guard profile == saved, let change = saved.replacement else { throw PrivateRelayError.busy }
        var pending = saved
        if pending.wake != nil {
            if undo {
                pending.replacement = nil
                pending.pending = false
                try save(pending)
                return
            }
            do { try await revokeWake(restoring: true) }
            catch { throw PrivateRelayError.replacementWakePending }
            guard let latest = profile, latest.wake == nil, latest.deviceID == saved.deviceID,
                  latest.replacement == change, latest.agents == saved.agents else { throw PrivateRelayError.wrongAgent }
            pending = latest
        }
        let previousID = undo ? change.deviceID : pending.deviceID
        var target = undo ? pending : PrivateRelayProfile(origin: change.origin, deviceID: change.deviceID,
                                                          deviceSecret: change.deviceSecret)
        target.previousSignaling = pending.previousSignaling
        target.previousKeys = pending.previousKeys
        target.agents = pending.agents
        target.replacement = nil
        target.pending = false
        do {
            for (api, id) in routes {
                try validateChange()
                guard profile == pending, PairedAndroidDeviceStore.permits(id),
                      VoIPPushController.shared.registrationAPIs?().contains(where: { $0.route == api.route }) == true,
                      let key = (undo ? change.oldKeys : change.newKeys)[id] else { throw PrivateRelayError.wrongAgent }
                try keys.save(E2EKeyRecord(key: key, deviceID: target.deviceID), agentID: id)
                _ = try await api.privateRelayCommand("replace", agentID: id, profile: target,
                    registration: target.registration, smsKey: key, previousDeviceID: previousID)
            }
            try validateChange()
            guard profile == pending else { throw PrivateRelayError.wrongAgent }
            try save(target)
        } catch { throw PrivateRelayError.replacementPending }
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
        current.replacement?.oldKeys.removeValue(forKey: id)
        current.replacement?.newKeys.removeValue(forKey: id)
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
        guard let source = active, !operating, !refreshing else { throw PrivateRelayError.busy }
        let id = try await api.privateRelayCommand("probe")
        guard active?.deviceID == source.deviceID, !operating, !refreshing else { throw PrivateRelayError.busy }
        try await apply(api, agentID: id)
    }

    func restore(keepingIdentity: Bool = false) async throws {
        guard !operating, !refreshing, let current = profile, current.replacement == nil else { throw PrivateRelayError.busy }
        operating = true
        defer { operating = false }
        try await VoIPPushController.shared.withPrivateRelayChange {
            try self.validateChange(requireSignaling: false)
            let needed = current.agents.filter { PairedAndroidDeviceStore.permits($0) }
            let routes = try await self.associatedRoutes(current)
            try self.validateChange(requireSignaling: false)
            guard self.profile == current else { throw PrivateRelayError.wrongAgent }
            if current.wake != nil { try await self.revokeWake(restoring: true) }
            // A successful restore can lose its response. Freeze automatic sync
            // before the first write and retry every idempotent restore on demand.
            guard var restoring = self.profile, restoring.deviceID == current.deviceID else { throw PrivateRelayError.locked }
            restoring.restoring = true
            try self.save(restoring)
            self.stop()
            for (api, id) in routes {
                try self.validateChange(requireSignaling: false)
                guard self.profile == restoring, PairedAndroidDeviceStore.permits(id),
                      VoIPPushController.shared.registrationAPIs?().contains(where: { $0.route == api.route }) == true
                else { throw PrivateRelayError.wrongAgent }
                _ = try await api.privateRelayCommand("restore", agentID: id, profile: current)
            }
            try self.validateChange(requireSignaling: false)
            guard self.profile == restoring else { throw PrivateRelayError.wrongAgent }
            for id in needed where try self.keys.record(agentID: id)?.deviceID == current.deviceID {
                if let previous = current.previousKeys[id] { try self.keys.save(previous, agentID: id) }
                else { self.keys.remove(agentID: id) }
            }
            var saved = current.identityOnly
            saved.suspended = true
            try self.save(keepingIdentity ? saved : nil)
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
        if !gatewayLoaded { loadGateway() }
        if hasDeferredRevocations, UIApplication.shared.applicationState == .active,
           CloudSignalingPreference.isEnabled(), !RelayEgressGate.shared.isBlocked {
            Task { try? await retryRevocations() }
        }
        if profile == nil && savedOrigin == nil { loadProfile() }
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

    var officialGateway: String? {
        (Bundle.main.object(forInfoDictionaryKey: "AirSIMWakeGatewayURL") as? String)
            .flatMap(PrivateRelayFormat.origin)
    }
    var wakeGateway: String? { gatewayLoaded ? (customGateway ?? officialGateway) : nil }
    var hasWakeGateway: Bool { wakeGateway.map { $0 != active?.origin } ?? false }
    var wakeTitle: String { customGateway == nil ? "官方唤醒" : "自定义唤醒" }
    var wakeStatus: RelayPathState.Wake {
        let p = active
        if let grant = p?.wake, grant.retiring != true, grant.gateway != wakeGateway { return .unavailable }
        return RelayPathState.wakeStatus(enabled: p?.wakeEnabled == true, hasGrant: p?.wake != nil,
            configured: hasWakeGateway, confirmed: relayWakeConfirmed, renewalFailed: wakeRefreshFailed,
            age: p?.wake?.refreshedAt.map { Date().timeIntervalSince($0) })
    }

    struct WakeReport: Equatable {
        let service: PrivateRelayClient.WakeHealth
        let device: String
        let checkedAt: Date
    }

    /// This test never registers, renews, revokes or sends an Apple proof.
    /// It must work even when the user's own Relay is unreachable.
    func checkWakeService() async throws -> WakeReport {
        let pinned = wakeGateway, deviceID = active?.deviceID
        let health = try await client.wakeHealth(pinned: pinned)
        try Task.checkCancellation()
        guard pinned == wakeGateway, deviceID == active?.deviceID else { throw CancellationError() }
        let readiness = VoIPPushController.shared.privateWakeTokens == nil ? "推送令牌未齐" : "推送令牌就绪"
        let proof = DCDevice.current.isSupported ? "支持 DeviceCheck" : "不支持 DeviceCheck"
        return WakeReport(service: health, device: readiness + " · " + proof, checkedAt: Date())
    }

    func isGateway(_ origin: String) -> Bool {
        origin == officialGateway || origin == customGateway || origin == profile?.wake?.gateway
    }

    func conflictsWithPrivateRelay(_ gateway: String) -> Bool {
        // The developer's ordinary Relay and wake service can share HTTPS.
        // Never enroll a phone at a user's active or pending QR Relay.
        gateway == profile?.origin || gateway == profile?.replacement?.origin
    }

    private func loadGateway() {
        do {
            customGateway = try PrivateRelayVault.gatewayOverride()
            gatewayLoaded = true
        } catch {
            // A locked keychain must not silently switch a custom pin to the default.
            gatewayLoaded = false
        }
    }

    /// A local edit never opts into push. It can precede the very first QR scan.
    /// Revoke a prior opt-in at its original address before committing a new pin.
    func changeWakeGateway(_ input: String?, for deviceID: String?) async throws {
        guard gatewayLoaded else { throw PrivateRelayError.locked }
        guard !operating, !refreshing, !isSelected || active != nil, active?.deviceID == deviceID
        else { throw PrivateRelayError.busy }
        try validateChange(requireSignaling: false)
        let next: String?
        if let input {
            guard let value = PrivateRelayFormat.enteredGateway(input) else { throw PrivateRelayError.invalidGateway }
            next = value == officialGateway ? nil : value
        } else { next = nil }
        guard next != customGateway else { return }
        if let resolved = next ?? officialGateway, conflictsWithPrivateRelay(resolved) { throw PrivateRelayError.gatewayConflict }
        operating = true
        defer { operating = false }
        if active?.wake != nil {
            do { try await revokeWake(restoring: true) }
            catch { throw PrivateRelayError.gatewayRevocationPending }
            guard active?.deviceID == deviceID, active?.wake == nil else { throw PrivateRelayError.busy }
        }
        try PrivateRelayVault.saveGatewayOverride(next)
        customGateway = next
        relayWakeConfirmed = nil
        wakeRefreshFailed = false
    }

    func setWake(_ enabled: Bool) async throws {
        guard !operating, !refreshing, let p = active else { throw PrivateRelayError.busy }
        try validateChange(requireSignaling: enabled)
        operating = true
        defer { operating = false }
        if !enabled { try await revokeWake(); return }
        wakeRefreshFailed = false
        guard p.wake == nil, hasWakeGateway else { throw PrivateRelayError.wakeUnavailable }
        do { try await refreshWake(force: true) }
        catch {
            if active?.wake?.retiring == true { try? await revokeWake() }
            if case PrivateRelayError.gatewayMismatch = error { throw PrivateRelayError.gatewayMismatch }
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
        guard let pinned = wakeGateway, pinned != p.origin, p.wake == nil || p.wake?.gateway == pinned,
              DCDevice.current.isSupported,
              let tokens = VoIPPushController.shared.privateWakeTokens else { throw PrivateRelayError.wakeUnavailable }
        let fingerprint = Data(SHA256.hash(data: Data((tokens.voip + "|" + tokens.alert).utf8))).base64EncodedString()
        if !force, p.wake?.tokenFingerprint == fingerprint, let refreshed = p.wake?.refreshedAt,
           (0..<86_400).contains(Date().timeIntervalSince(refreshed)) {
            wakeRefreshFailed = false
            completed = true
            return
        }
        let health = try await client.health(p.origin, bundle: p.registration.bundleID)
        let gateway = try await client.readyGateway(pinned: pinned, advertised: health.wake_gateway, origin: p.origin)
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
        try await client.enroll(grant, pinned: pinned, profile: p, proof: proof, voip: tokens.voip,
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
        guard isSelected, var p = profile, p.ready || (restoring && p.replacement != nil),
              var grant = p.wake else { return }
        guard grant.gateway != p.origin else { throw PrivateRelayError.gatewayConflict }
        grant.retiring = true
        p.wake = grant
        try save(p)
        // Block local acceptance immediately and attempt both sides even when one is down.
        let stopped: Void? = try? await client.setWake(p, grant: nil)
        let revoked: Void? = try? await client.revoke(PrivateRelayRevocation(grant))
        // If the self-hosted server was lost, an acknowledged gateway revocation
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
        guard var latest = profile, latest.deviceID == p.deviceID, latest.wake == grant else { throw PrivateRelayError.wrongAgent }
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
        var failed = false
        for entry in saved {
            if entry.discardAfter > Date() {
                guard !RelayEgressGate.shared.isBlocked, !Task.isCancelled else { return }
                do { try await client.revoke(entry) }
                catch { failed = true; continue }
            }
            // A different route may have been queued while the HTTP request ran.
            try saveRevocations(PrivateRelayVault.revocations().filter { $0 != entry })
        }
        if saved.isEmpty { try saveRevocations([]) }
        if failed { throw PrivateRelayError.unavailable }
    }
}
