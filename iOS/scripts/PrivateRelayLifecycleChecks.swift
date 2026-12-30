// Platform seams for the production controller on macOS. No keychain entries,
// user defaults, Apple services, phone state or network interfaces are used.
import Foundation

enum Bundle {
    static let main = Fixture()
    struct Fixture {
        let bundleIdentifier: String? = "org.example.airsim"
        func object(forInfoDictionaryKey key: String) -> Any? {
            key == "AirSIMWakeGatewayURL" ? "https://wake.example" : nil
        }
    }
}
final class UserDefaults {
    static let standard = UserDefaults()
    private var flags = [String: Bool]()
    func bool(forKey key: String) -> Bool { flags[key] ?? false }
    func set(_ value: Bool, forKey key: String) { flags[key] = value }
}
final class UIApplication {
    enum State { case active, background }
    static let shared = UIApplication()
    var applicationState = State.background
}
final class DCDevice {
    static let current = DCDevice()
    var isSupported = true
    var generated = 0
    func generateToken() async throws -> Data {
        generated += 1
        return Data(repeating: 1, count: 32)
    }
}
enum CloudSignalingPreference {
    static var enabled = false
    static func isEnabled() -> Bool { enabled }
    static func set(_ flag: Bool) { enabled = flag }
}
final class KeychainE2EKeyStore {
    static let shared = KeychainE2EKeyStore()
    var items = [String: E2EKeyRecord]()
    var available = true
    func canStore() -> Bool { available }
    func record(agentID: String) throws -> E2EKeyRecord? { items[agentID] }
    func save(_ record: E2EKeyRecord, agentID: String) throws { items[agentID] = record }
    func remove(agentID: String) { items.removeValue(forKey: agentID) }
}
enum PrivateRelayVault {
    static var data: Data?
    static var queue: [PrivateRelayRevocation] = []
    static func revocations() throws -> [PrivateRelayRevocation] { queue }
    static func saveRevocations(_ entries: [PrivateRelayRevocation]) throws { queue = entries }
    static func read() throws -> PrivateRelayProfile? {
        try data.map { try JSONDecoder().decode(PrivateRelayProfile.self, from: $0) }
    }
    static func save(_ profile: PrivateRelayProfile?) throws { data = try profile.map { try JSONEncoder().encode($0) } }
}
final class RelayEgressGate: @unchecked Sendable {
    static let shared = RelayEgressGate()
    var isBlocked = false
    var requests = [String]()
    var failRevoke = false
    var failWake = false
    var gatewayCode = 200
    var gatewayReady = true
    var gatewayService = "airsim-wake"
    func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
        let url = request.url!
        let path = url.path
        precondition(!isBlocked && url.scheme == "https")
        if url.host == "wake.example", path == "/healthz" {
            precondition(request.httpMethod == "GET" && request.httpBody == nil && url.query == nil)
            precondition(request.value(forHTTPHeaderField: "Authorization") == nil)
            requests.append("wake/healthz")
            let health: [String: Any] = ["service": gatewayService, "ok": gatewayReady]
            return (try JSONSerialization.data(withJSONObject: health),
                    HTTPURLResponse(url: url, statusCode: gatewayCode, httpVersion: nil, headerFields: nil)!)
        }
        precondition(url.host == (path.hasPrefix("/v1/wake/") ? "wake.example" : "self.example"))
        requests.append(path)
        let json: [String: Any]
        switch path {
        case "/healthz":
            json = ["ok": true, "service": "airsim-push-relay", "origin": "https://self.example",
                    "private_bundle_id": "org.example.airsim", "wake_gateway": "https://wake.example",
                    "capabilities": ["private_relay": 1, "e2e_sms": 1, "agent_command_routing": 1]]
        case "/v1/private/claim", "/v1/wake/enroll": json = ["registered": true]
        case "/v1/wake/revoke":
            if failRevoke { throw URLError(.timedOut) }
            json = ["revoked": true]
        case "/v1/private/wake":
            if failWake { throw URLError(.timedOut) }
            let body = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
            json = ["enabled": body["enabled"]!]
        default: fatalError("Unexpected HTTP request")
        }
        return (try JSONSerialization.data(withJSONObject: json),
                HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }
    @MainActor var pollWaits = [Int]()
    @MainActor var rejectNextPoll = false
    @MainActor func poll(_ request: URLRequest) async throws -> (Data, URLResponse) {
        precondition(!isBlocked && UIApplication.shared.applicationState == .active)
        let json = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String:Any]
        let wait = json["wait_ms"] as! Int
        pollWaits.append(wait)
        if rejectNextPoll {
            rejectNextPoll = false
            throw URLError(.timedOut)
        }
        if wait > 0 { try await Task.sleep(nanoseconds: 20_000_000_000) }
        let data = try JSONSerialization.data(withJSONObject: ["events": [], "wake_enabled": true])
        return (data, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }
}
final class AirSIMNotificationDelegate {
    func acceptPrivateEvent(_ info: [AnyHashable: Any]) async -> Bool { true }
}
final class CallKitController {
    static let shared = CallKitController()
    var currentCallIsAnswered = false
}
enum PairedAndroidDeviceStore {
    static var current = Set<String>()
    static func records() -> Set<String> { current }
    static func permits(_ id: String) -> Bool { current.contains(id) }
}
final class VoIPPushController {
    static let shared = VoIPPushController()
    var busy = false
    var apis = [AirSIMAPI]()
    var registrationAPIs: (() -> [AirSIMAPI])? { { self.apis } }
    var privateWakeTokens: (voip: String, alert: String)? = (String(repeating: "a", count: 64), String(repeating: "b", count: 64))
    func callInProgress() -> Bool { busy }
    @MainActor func withPrivateRelayChange(_ operation: () async throws -> Void) async throws { try await operation() }
}
final class AirSIMAPI {
    struct Route: Equatable { let id: String; var credential: Bool? = true }
    struct Status { var preservesLocalPairing = false }
    let route: Route
    var local = false
    var loseAck = false
    var applied = [Data]()
    var restores = 0
    init(_ id: String) { route = Route(id: id) }
    func pushStatus() async throws -> Status { Status(preservesLocalPairing: local) }
    func privateRelayCommand(_ op: String, agentID: String? = nil, profile: PrivateRelayProfile? = nil,
                             registration: AgentPushRegistration? = nil, smsKey: Data? = nil) async throws -> String {
        if op == "probe" { return route.id }
        precondition(route.id == agentID && profile != nil && !local)
        if op == "apply" {
            precondition(registration?.privateRelay == true && smsKey?.count == 32)
            precondition(KeychainE2EKeyStore.shared.items[route.id]?.key == smsKey)
            applied.append(smsKey!)
        } else { precondition(op == "restore"); restores += 1 }
        if loseAck { throw URLError(.timedOut) }
        return route.id
    }
}

@main
struct PrivateRelayLifecycleChecks {
    @MainActor static func rejects(_ operation: () async throws -> Void) async {
        do { try await operation(); fatalError("Unexpected successful operation") }
        catch {}
    }

    @MainActor static func checkForeground(_ c: PrivateRelayController, _ wire: RelayEgressGate) async throws {
        func waitUntil(_ condition: () -> Bool) async throws {
            for _ in 0..<150 {
                if condition() { return }
                try await Task.sleep(nanoseconds: 10_000_000)
            }
            preconditionFailure("Timed out waiting for a real poll response")
        }

        c.stop()
        c.ensureForegroundInbox()
        precondition(wire.pollWaits.isEmpty && c.inboxState == .idle)
        UIApplication.shared.applicationState = .active
        wire.isBlocked = true
        c.ensureForegroundInbox()
        wire.isBlocked = false
        CloudSignalingPreference.set(false)
        c.ensureForegroundInbox()
        precondition(wire.pollWaits.isEmpty && c.inboxState == .idle)
        CloudSignalingPreference.set(true)

        c.foregroundChanged()
        c.ensureForegroundInbox()
        precondition(c.inboxState == .connecting)
        try await waitUntil { wire.pollWaits.count >= 2 }
        precondition(wire.pollWaits == [0, 20_000] && c.inboxState == .listening)
        precondition(c.relayWakeConfirmed == true && c.active?.wakeEnabled == true)
        let grant = c.active?.wake
        // A rapid resign/activate must start one fresh short poll. The cancelled
        // long poll cannot clear the state or authorization of the newer one.
        for i in 2...3 {
            c.stop()
            precondition(c.inboxState == .idle && c.relayWakeConfirmed == nil)
            c.ensureForegroundInbox()
            c.ensureForegroundInbox()
            try await waitUntil { wire.pollWaits.count >= 2 * i }
            precondition(wire.pollWaits.count == 2 * i && wire.pollWaits.suffix(2) == [0, 20_000])
            precondition(c.inboxState == .listening && c.relayWakeConfirmed == true)
        }
        c.stop()
        wire.rejectNextPoll = true
        c.ensureForegroundInbox()
        try await waitUntil { c.inboxState == .retrying }
        precondition(c.relayWakeConfirmed == nil)
        try await waitUntil { wire.pollWaits.count >= 9 }
        precondition(wire.pollWaits.suffix(3) == [0, 0, 20_000] && c.inboxState == .listening)
        precondition(c.active?.wake == grant && c.relayWakeConfirmed == true)
        UIApplication.shared.applicationState = .background
        c.foregroundChanged()
        precondition(c.inboxState == .idle && c.relayWakeConfirmed == nil)
        print("PrivateRelayForegroundChecks passed: resume, gating, one listener, no stale poll, timeout recovery")
    }

    @MainActor static func main() async throws {
        RelayPathChecks.run()
        let c = PrivateRelayController.shared, push = VoIPPushController.shared
        let wire = RelayEgressGate.shared, keys = KeychainE2EKeyStore.shared
        let host = "https://self.example"
        let qr = try PrivateRelayInvite("airsim://relay/v1?origin=\(host)&invite=" + String(repeating:"2",count:64)
             + "&expires=\(Int64(Date().timeIntervalSince1970 * 1000)+300000)")
        let first = AirSIMAPI("first"), other = AirSIMAPI("second")
        let original = E2EKeyRecord(key: Data(repeating: 4, count: 32), deviceID: "before")
        keys.items[first.route.id] = original
        push.apis = [first]
        PairedAndroidDeviceStore.current = ["first", "second"]
        await rejects { try await c.install(qr, beforePairing: true) }
        push.busy = true
        await rejects { try await c.install(qr) }
        push.busy = false
        wire.isBlocked = true
        await rejects { try await c.install(qr) }
        wire.isBlocked = false
        keys.available = false
        await rejects { try await c.install(qr) }
        keys.available = true
        first.local = true
        await rejects { try await c.install(qr) }
        first.local = false
        precondition(!c.isSelected && wire.requests.isEmpty)
        first.loseAck = true
        await rejects { try await c.install(qr) }
        precondition(c.isSelected && c.active == nil && first.applied.count == 1)
        precondition(c.profile?.previousKeys["first"] == original && c.profile?.pending == true)
        let persisted = try PrivateRelayVault.read()
        precondition(persisted == c.profile)
        first.loseAck = false
        try await c.install(nil)
        precondition(c.active?.agents == ["first"] && c.active?.wake == nil)
        precondition(first.applied.count == 2 && first.applied[0] == first.applied[1])
        precondition(wire.requests == ["/healthz", "/v1/private/claim"])
        push.apis.append(other)
        try await c.sync(other)
        precondition(other.applied.count == 1 && other.applied[0] != first.applied[0])
        precondition(c.active?.agents == ["first", "second"])
        // Unprovisioned or misrouted gateway must not see a DeviceCheck token or
        // leave a half-saved grant that would require a later online revocation.
        for (code, ready, service) in [(503, true, "airsim-wake"), (200, false, "airsim-wake"),
                                       (200, true, "airsim-push-relay")] {
            wire.gatewayCode = code
            wire.gatewayReady = ready
            wire.gatewayService = service
            let previous = wire.requests.count
            await rejects { try await c.setWake(true) }
            precondition(c.active?.wake == nil && DCDevice.current.generated == 0 && c.wakeRefreshFailed)
            precondition(wire.requests.dropFirst(previous) == ["/healthz", "wake/healthz"])
        }
        wire.gatewayCode = 200
        wire.gatewayReady = true
        wire.gatewayService = "airsim-wake"
        wire.failWake = true
        await rejects { try await c.setWake(true) }
        precondition(c.active?.wakeEnabled == false && wire.requests.suffix(2) == ["/v1/private/wake","/v1/wake/revoke"])
        wire.failWake = false
        try await c.setWake(false)
        try await c.setWake(true)
        precondition(c.active?.wakeEnabled == true && c.relayWakeConfirmed == true && !c.wakeRefreshFailed)
        try await checkForeground(c, wire)
        wire.failRevoke = true
        await rejects { try await c.setWake(false) }
        precondition(c.active?.wakeEnabled == false && c.active?.wake?.retiring == true)
        wire.failRevoke = false
        try await c.setWake(false)
        precondition(c.active?.wake == nil && c.relayWakeConfirmed == nil && !c.wakeRefreshFailed)
        push.apis = [first]
        await rejects { try await c.restore() }
        precondition(c.active != nil && first.restores == 0)
        push.apis.append(other)
        other.loseAck = true
        await rejects { try await c.restore() }
        precondition(c.isSelected && c.active == nil && keys.items["first"]?.deviceID == c.profile?.deviceID)
        let duringRestore = try PrivateRelayVault.read()
        precondition(duringRestore?.acceptsAgent("first") == false)
        await rejects { try await c.sync(first) }
        await rejects { try await c.install(nil) }
        precondition(first.applied.count == 2)
        other.loseAck = false
        try await c.restore()
        precondition(!c.isSelected && keys.items == ["first": original] && !CloudSignalingPreference.isEnabled())
        precondition(first.restores == 2 && other.restores == 2)
        push.apis = []
        PairedAndroidDeviceStore.current = []
        try await c.install(qr, beforePairing: true)
        precondition(c.active?.agents.isEmpty == true && c.active?.wake == nil)
        let registration = c.active!.registration
        try c.notePairing("pairedLater", registration: registration)
        precondition(c.active?.acceptsAgent("pairedLater") == true)
        c.forget("pairedLater")
        precondition(c.active?.acceptsAgent("pairedLater") == false)
        try await c.setWake(true)
        wire.failRevoke = true
        wire.failWake = true
        await rejects { try await c.restore() }
        precondition(c.active != nil && !c.hasDeferredRevocations)
        wire.failWake = false
        try await c.restore()
        precondition(!c.isSelected && PrivateRelayVault.data == nil)
        precondition(c.hasDeferredRevocations && PrivateRelayVault.queue.count == 1)
        let pendingData = try JSONSerialization.jsonObject(with: JSONEncoder().encode(PrivateRelayVault.queue[0])) as! [String:Any]
        precondition(Set(pendingData.keys) == ["route", "owner", "gateway", "discardAfter"])
        wire.failRevoke = false
        wire.isBlocked = true
        try await c.retryRevocations()
        precondition(c.hasDeferredRevocations)
        wire.isBlocked = false
        try await c.retryRevocations()
        precondition(!c.hasDeferredRevocations && PrivateRelayVault.queue.isEmpty && wire.requests.last == "/v1/wake/revoke")
        print("PrivateRelayLifecycleChecks passed: blocked states, lost ACK, retry, two agents, wake rollback, restore and setup before pairing")
    }
}
