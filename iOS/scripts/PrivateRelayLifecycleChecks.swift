// Platform seams for the production controller on macOS. No keychain entries,
// user defaults, Apple services, phone state or network interfaces are used.
import Foundation

enum Bundle {
    static let main = Fixture()
    static var builtInGateway: String? = "https://wake.example"
    struct Fixture {
        let bundleIdentifier: String? = "org.example.airsim"
        func object(forInfoDictionaryKey key: String) -> Any? {
            key == "AirSIMWakeGatewayURL" ? Bundle.builtInGateway : nil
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
    static var savedGateway: String?
    static var rejectGatewaySave = false
    static var locked = false
    static func gatewayOverride() throws -> String? {
        if locked { throw PrivateRelayError.locked }
        return savedGateway
    }
    static func saveGatewayOverride(_ value: String?) throws {
        if rejectGatewaySave { throw PrivateRelayError.locked }
        savedGateway = value
    }
    static var queue: [PrivateRelayRevocation] = []
    static func revocations() throws -> [PrivateRelayRevocation] { queue }
    static func saveRevocations(_ entries: [PrivateRelayRevocation]) throws { queue = entries }
    static func read() throws -> PrivateRelayProfile? {
        if locked { throw PrivateRelayError.locked }
        return try data.map { try JSONDecoder().decode(PrivateRelayProfile.self, from: $0) }
    }
    static func save(_ profile: PrivateRelayProfile?) throws { data = try profile.map { try JSONEncoder().encode($0) } }
}
final class RelayEgressGate: @unchecked Sendable {
    static let shared = RelayEgressGate()
    var isBlocked = false
    var requests = [String]()
    var gatewayCalls = [URL]()
    var failRelayHealth = false
    var failRevoke = false
    var failWake = false
    var refuseClaim = false
    var claims = [String]()
    var registrations = [String]()
    var refuseRegistration = false
    var advertised = "https://wake.example"
    var gatewayCode = 200
    var gatewayReady = true
    var gatewayService = "airsim-wake"
    func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
        let url = request.url!
        let path = url.path
        precondition(!isBlocked && url.scheme == "https")
        let isGateway = url.host == "wake.example" || url.host == "custom.example" ||
            (url.host == "standard.example" && path.hasPrefix("/v1/wake/"))
        if isGateway { gatewayCalls.append(url) }
        if isGateway, path == "/v1/wake/healthz" {
            precondition(request.httpMethod == "GET" && request.httpBody == nil && url.query == nil)
            precondition(request.value(forHTTPHeaderField: "Authorization") == nil)
            requests.append("wake/healthz")
            let health: [String: Any] = ["service": gatewayService, "ok": gatewayReady]
            return (try JSONSerialization.data(withJSONObject: health),
                    HTTPURLResponse(url: url, statusCode: gatewayCode, httpVersion: nil, headerFields: nil)!)
        }
        precondition(path.hasPrefix("/v1/wake/") ? isGateway :
            url.host == "self.example" || url.host == "next.example")
        requests.append(path)
        let json: [String: Any]
        switch path {
        case "/healthz":
            precondition(request.httpMethod == "GET" && request.httpBody == nil && url.query == nil)
            if failRelayHealth { throw URLError(.cannotConnectToHost) }
            json = ["ok": true, "service": "airsim-push-relay", "version": "0.2.1", "origin": "https://" + url.host!,
                    "private_bundle_id": "org.example.airsim", "wake_gateway": advertised,
                    "capabilities": ["private_relay": 1, "e2e_sms": 1, "agent_command_routing": 1]]
        case "/v1/devices/register":
            let body = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
            let id = body["device_id"] as! String
            precondition(claims.contains(id) && body["relay_mode"] as? String == "private_v1")
            precondition(body["invite"] == nil && body["voip_token"] == nil && body["e2e_key"] == nil)
            registrations.append(id)
            if refuseRegistration { return (Data(), HTTPURLResponse(url: url, statusCode: 403, httpVersion: nil, headerFields: nil)!) }
            json = ["registered": true]
        case "/v1/private/claim":
            let body = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
            precondition(body["voip_token"] == nil && body["e2e_key"] == nil && body["previous_device_id"] == nil)
            claims.append(body["device_id"] as! String)
            if refuseClaim { return (Data(), HTTPURLResponse(url: url, statusCode: 403, httpVersion: nil, headerFields: nil)!) }
            json = ["registered": true]
        case "/v1/wake/enroll":
            precondition(url.absoluteString == advertised + path)
            json = ["registered": true]
        case "/v1/wake/revoke":
            let body = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
            precondition(Set(body.keys) == ["route","owner"])
            if failRevoke { throw URLError(.timedOut) }
            json = ["revoked": true]
        case "/v1/private/wake":
            if failWake { throw URLError(.timedOut) }
            let body = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
            if body["enabled"] as? Bool == true { precondition(body["gateway"] as? String == advertised) }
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
    func standardRelayURL() -> String { "https://standard.example" }
    @MainActor func withPrivateRelayChange(_ operation: () async throws -> Void) async throws { try await operation() }
}
final class AirSIMAPI {
    struct Route: Equatable { let id: String; var credential: Bool? = true }
    struct Status { var preservesLocalPairing = false }
    let route: Route
    var local = false
    var loseAck = false
    var supportsReplacement = true
    var installedID: String?
    var installedKey: Data?
    var replacements = [Data]()
    var applied = [Data]()
    var restores = 0
    init(_ id: String) { route = Route(id: id) }
    func pushStatus() async throws -> Status { Status(preservesLocalPairing: local) }
    func privateRelayCommand(_ op: String, agentID: String? = nil, profile: PrivateRelayProfile? = nil,
                             registration: AgentPushRegistration? = nil, smsKey: Data? = nil,
                             previousDeviceID: String? = nil) async throws -> String {
        if op == "probe" { return route.id }
        precondition(route.id == agentID && profile != nil && !local)
        if op == "check_replace" {
            guard supportsReplacement, installedID == profile?.deviceID, registration == nil,
                  let smsKey, smsKey == installedKey else { throw PrivateRelayError.wrongAgent }
            return route.id
        } else if op == "apply" || op == "replace" {
            precondition(registration?.privateRelay == true && smsKey?.count == 32)
            precondition(KeychainE2EKeyStore.shared.items[route.id]?.key == smsKey)
            if op == "replace" {
                precondition(previousDeviceID != nil && previousDeviceID != profile?.deviceID)
                precondition(installedID == previousDeviceID || installedID == profile?.deviceID)
                replacements.append(smsKey!)
            } else { applied.append(smsKey!) }
            installedID = profile?.deviceID
            installedKey = smsKey
        } else { precondition(op == "restore"); restores += 1; installedID = nil; installedKey = nil }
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

    @MainActor static func checkReplacement(_ c: PrivateRelayController, _ qr: PrivateRelayInvite) async throws {
        let push = VoIPPushController.shared, wire = RelayEgressGate.shared, keys = KeychainE2EKeyStore.shared
        let first = AirSIMAPI("first"), second = AirSIMAPI("second")
        let backup = E2EKeyRecord(key: Data(repeating: 6, count: 32), deviceID: "standard")
        keys.items = ["first": backup]
        let next = try PrivateRelayInvite("airsim://relay/v1?origin=https://next.example&invite=" +
            String(repeating: "4", count: 64) + "&expires=\(Int64(Date().timeIntervalSince1970 * 1000)+300000)")
        push.apis = [first, second]
        PairedAndroidDeviceStore.current = ["first", "second"]
        CloudSignalingPreference.set(false)
        try await c.install(qr)
        try await c.sync(second)
        try await c.setWake(true)
        let original = c.active!, oldKeys = keys.items, count = wire.claims.count
        precondition(original.wakeEnabled && original.previousSignaling == false)
        await rejects { try await c.replace(qr, from: original.deviceID) }
        await rejects { try await c.replace(next, from: "stale-view") }
        push.apis = [first]
        await rejects { try await c.replace(next, from: original.deviceID) }
        push.apis.append(second)
        second.supportsReplacement = false
        await rejects { try await c.replace(next, from: original.deviceID) }
        second.supportsReplacement = true
        second.installedKey = Data(repeating: 1, count: 32)
        await rejects { try await c.replace(next, from: original.deviceID) }
        second.installedKey = oldKeys["second"]?.key
        wire.isBlocked = true
        await rejects { try await c.replace(next, from: original.deviceID) }
        wire.isBlocked = false
        push.busy = true
        await rejects { try await c.replace(next, from: original.deviceID) }
        push.busy = false
        precondition(wire.claims.count == count && c.active == original)
        wire.refuseClaim = true
        await rejects { try await c.replace(next, from: original.deviceID) }
        wire.refuseClaim = false
        precondition(c.active == original && keys.items == oldKeys && first.replacements.isEmpty)
        // Even a simultaneous outage of the old Relay and gateway must not waste a claimed QR.
        wire.failWake = true
        wire.failRevoke = true
        await rejects { try await c.replace(next, from: original.deviceID) }
        let claimed = wire.claims.count
        precondition(c.profile?.replacement?.origin == next.origin && c.profile?.wake?.retiring == true)
        precondition(c.conflictsWithPrivateRelay(next.origin) && c.conflictsWithPrivateRelay(qr.origin))
        precondition(keys.items == oldKeys && first.replacements.isEmpty && second.replacements.isEmpty)
        await rejects { try await c.resumeReplacement(undo: false) }
        precondition(wire.claims.count == claimed)
        wire.failWake = false
        wire.failRevoke = false
        // Lose the first ACK. Neither phone may auto-register until both agree again.
        first.loseAck = true
        await rejects { try await c.resumeReplacement(undo: false) }
        precondition(wire.claims.count == claimed)
        let pending = try PrivateRelayVault.read()!
        precondition(c.active == nil && pending == c.profile && pending.pending && !pending.ready)
        precondition(pending.wake == nil && pending.replacement?.origin == next.origin)
        precondition(first.installedID == pending.replacement?.deviceID && second.installedID == original.deviceID)
        precondition(wire.requests.suffix(2) == ["/v1/private/wake", "/v1/wake/revoke"])
        await rejects { try await c.sync(second) }
        await rejects { try await c.install(nil) }
        await rejects { try await c.restore() }
        first.loseAck = false
        try await c.resumeReplacement(undo: true)
        precondition(c.active?.deviceID == original.deviceID && c.active?.wake == nil && keys.items == oldKeys)
        precondition(first.installedID == original.deviceID && second.installedID == original.deviceID)
        second.loseAck = true
        await rejects { try await c.replace(next, from: original.deviceID) }
        let issue = wire.claims.count
        let switchedKeys = keys.items
        second.loseAck = false
        try await c.resumeReplacement(undo: false)
        let switched = c.active!
        precondition(switched.origin == next.origin && switched.deviceID != original.deviceID)
        precondition(switched.deviceSecret != original.deviceSecret && switched.replacement == nil && !switched.wakeEnabled)
        precondition(wire.claims.count == issue && keys.items == switchedKeys && first.restores == 0 && second.restores == 0)
        for id in ["first", "second"] {
            precondition(keys.items[id]?.deviceID == switched.deviceID && keys.items[id]?.key != oldKeys[id]?.key)
        }
        precondition(keys.items["first"]?.key != keys.items["second"]?.key)
        try await c.restore()
        precondition(keys.items == ["first": backup] && !CloudSignalingPreference.isEnabled())
        PairedAndroidDeviceStore.current = []
        push.apis = []
        try await c.install(qr, beforePairing: true)
        try await c.setWake(true)
        wire.failWake = true
        wire.failRevoke = true
        await rejects { try await c.replace(next, from: c.active!.deviceID) }
        try await c.resumeReplacement(undo: true)
        precondition(c.active?.origin == qr.origin && c.active?.wake?.retiring == true)
        wire.failWake = false
        wire.failRevoke = false
        try await c.replace(next, from: c.active!.deviceID)
        precondition(c.active?.origin == next.origin && c.active?.agents == [])
        try await c.restore()
        print("Private Relay replacement passed: blocked, stale, old client, multi-phone ACK loss, undo, fresh keys, restore, unpaired")
    }

    @MainActor static func checkGateway(_ c: PrivateRelayController) async throws {
        let client = PrivateRelayClient(), wire = RelayEgressGate.shared
        let host = "https://self.example", build = c.officialGateway
        let proofCount = DCDevice.current.generated
        func run(_ expected: PrivateRelayClient.GatewayCheck, _ pin: String?, _ calls: [String]) async throws {
            let before = wire.requests.count
            let result = try await client.checkGateway(pinned: pin, origin: host, bundle: Bundle.main.bundleIdentifier)
            precondition(result == expected && Array(wire.requests.dropFirst(before)) == calls)
        }
        try await run(.missing, nil, [])
        try await run(.missing, "http://insecure.example", [])
        try await run(.mismatch, host, [])
        wire.advertised = ""
        try await run(.notAdvertised, build, ["/healthz"])
        wire.advertised = "https://untrusted.example"
        try await run(.mismatch, build, ["/healthz"])
        wire.advertised = "https://wake.example"
        wire.gatewayCode = 503
        try await run(.unavailable, build, ["/healthz","wake/healthz"])
        wire.gatewayCode = 200
        try await run(.reachable, build, ["/healthz","wake/healthz"])
        precondition(proofCount == DCDevice.current.generated && !c.isSelected)
        print("Private Relay gateway diagnostics passed: pinned addresses, anonymous GET only, mismatch, service unavailable")
    }

    @MainActor static func checkIndependentServices(_ c: PrivateRelayController) async throws {
        let wire = RelayEgressGate.shared, push = VoIPPushController.shared
        let original = push.privateWakeTokens, proofs = DCDevice.current.generated
        let host = "https://self.example", gateway = "https://wake.example"
        let start = wire.requests.count
        wire.isBlocked = true
        let blocked = try await c.checkWakeService()
        precondition(blocked.service == .blocked && wire.requests.count == start)
        wire.isBlocked = false
        push.privateWakeTokens = nil
        DCDevice.current.isSupported = false
        wire.failRelayHealth = true
        await rejects { _ = try await PrivateRelayClient().health(host) }
        let independent = try await c.checkWakeService()
        precondition(independent.service == .reachable && independent.device.contains("未齐"))
        precondition(independent.device.contains("不支持") && wire.gatewayCalls.last?.absoluteString == gateway + "/v1/wake/healthz")
        precondition(Array(wire.requests.dropFirst(start)) == ["/healthz", "wake/healthz"])
        wire.failRelayHealth = false
        wire.gatewayService = "airsim-push-relay"
        let wrong = try await c.checkWakeService()
        precondition(wrong.service == .wrongService)
        wire.gatewayService = "airsim-wake"
        wire.gatewayCode = 503
        let down = try await c.checkWakeService()
        precondition(down.service == .unavailable)
        let calls = wire.gatewayCalls.count
        wire.advertised = "https://untrusted.example"
        let relay = try await PrivateRelayClient().health(host)
        precondition(relay.version == "0.2.1" && relay.wakeAgreement(pinned: gateway).contains("不匹配"))
        precondition(!relay.wakeAgreement(pinned: gateway).contains("untrusted"))
        precondition(relay.wakeAddressMismatch(pinned: gateway))
        wire.advertised = "https://wake.example:18444"
        let sameHost = try await PrivateRelayClient().health(host)
        let disagreement = sameHost.wakeAgreement(pinned: "https://wake.example")
        precondition(disagreement.contains("不匹配") && disagreement.contains("443") && disagreement.contains("18444"))
        precondition(!sameHost.wakeAddressMismatch(pinned: "https://wake.example:18444"))
        precondition(!sameHost.wakeAddressMismatch(pinned: nil))
        wire.advertised = "https://wake.example:18444/path?secret"
        let invalidHost = try await PrivateRelayClient().health(host)
        let notice = invalidHost.wakeAgreement(pinned: "https://wake.example")
        precondition(!notice.contains("secret") && !notice.contains("18444"))
        wire.advertised = ""
        let off = try await PrivateRelayClient().health(host)
        precondition(off.wakeAgreement(pinned: gateway).contains("未配置"))
        wire.advertised = gateway
        let matching = try await PrivateRelayClient().health(host)
        precondition(matching.wakeAgreement(pinned: gateway).contains("一致"))
        precondition(wire.gatewayCalls.count == calls && DCDevice.current.generated == proofs)
        wire.gatewayCode = 200
        DCDevice.current.isSupported = true
        push.privateWakeTokens = original
        print("Independent cloud diagnostics passed: separate hosts, either offline, wrong service, no tokens, local-only, no enrollment")
    }

    @MainActor static func checkCustomGateway(_ qr: PrivateRelayInvite) async throws {
        let wire = RelayEgressGate.shared, push = VoIPPushController.shared
        let original = "https://wake.example", custom = "https://custom.example:9443"
        let initialRequests = wire.requests.count
        let proofs = DCDevice.current.generated
        let gatewayRequests = wire.gatewayCalls.count
        UIApplication.shared.applicationState = .background
        Bundle.builtInGateway = nil
        let first = PrivateRelayController.relaunchedForTest()
        precondition(first.gatewayLoaded && first.wakeGateway == nil && !first.hasWakeGateway)
        for invalid in ["http://wake.example", "https://standard.example:0/", "wake.example/path"] {
            await rejects { try await first.changeWakeGateway(invalid, for: nil) }
        }
        wire.isBlocked = true
        await rejects { try await first.changeWakeGateway(custom, for: nil) }
        wire.isBlocked = false
        push.busy = true
        await rejects { try await first.changeWakeGateway(custom, for: nil) }
        push.busy = false
        PrivateRelayVault.rejectGatewaySave = true
        await rejects { try await first.changeWakeGateway(custom, for: nil) }
        PrivateRelayVault.rejectGatewaySave = false
        precondition(first.wakeGateway == nil && PrivateRelayVault.savedGateway == nil)
        try await first.changeWakeGateway(" HTTPS://Custom.Example:9443/ ", for: nil)
        precondition(first.wakeGateway == custom && PrivateRelayVault.savedGateway == custom)
        precondition(PrivateRelayController.relaunchedForTest().wakeGateway == custom)
        try await first.changeWakeGateway(nil, for: nil)
        precondition(first.wakeGateway == nil && PrivateRelayVault.savedGateway == nil)
        try await first.changeWakeGateway(custom, for: nil)
        Bundle.builtInGateway = original
        PrivateRelayVault.locked = true
        let app = PrivateRelayController.relaunchedForTest()
        precondition(!app.gatewayLoaded && app.wakeGateway == nil)
        await rejects { try await app.changeWakeGateway(nil, for: nil) }
        PrivateRelayVault.locked = false
        app.foregroundChanged()
        precondition(app.gatewayLoaded && app.wakeGateway == custom && app.officialGateway == original)
        precondition(app.isGateway(original) && app.isGateway(custom) && !app.isGateway(qr.origin))
        precondition(wire.requests.count == initialRequests && DCDevice.current.generated == proofs)

        try await app.install(qr, beforePairing: true)
        let id = app.active!.deviceID
        precondition(app.active?.wake == nil && app.wakeGateway == custom)
        await rejects { try await app.changeWakeGateway(qr.origin, for: id) }
        // The operator can host both services at the ordinary Relay's HTTPS origin.
        // This never changes or enrolls at the user's own QR Relay.
        try await app.changeWakeGateway("https://standard.example:443/", for: id)
        precondition(app.wakeGateway == push.standardRelayURL() && app.active?.origin == qr.origin)
        Bundle.builtInGateway = push.standardRelayURL()
        try await app.changeWakeGateway(nil, for: id)
        precondition(app.wakeGateway == push.standardRelayURL() && app.customGateway == nil)
        precondition(!app.conflictsWithPrivateRelay(push.standardRelayURL()))
        precondition(app.active?.wake == nil && wire.gatewayCalls.count == gatewayRequests)
        Bundle.builtInGateway = original
        try await app.changeWakeGateway(custom, for: id)
        await rejects { try await app.changeWakeGateway(nil, for: "stale-device") }
        wire.advertised = original
        do {
            try await app.setWake(true)
            preconditionFailure("Server advertisement must not replace the user's pin")
        } catch PrivateRelayError.gatewayMismatch {}
        precondition(wire.gatewayCalls.count == gatewayRequests && DCDevice.current.generated == proofs)
        wire.advertised = custom
        let status = try await PrivateRelayClient().checkGateway(pinned: app.wakeGateway, origin: qr.origin,
                                                                 bundle: Bundle.main.bundleIdentifier)
        precondition(status == .reachable && DCDevice.current.generated == proofs)
        precondition(wire.gatewayCalls.last?.absoluteString == custom + "/v1/wake/healthz")
        try await app.setWake(true)
        let grant = app.active!.wake!
        precondition(grant.gateway == custom && app.active?.wakeEnabled == true)
        precondition(wire.gatewayCalls.last?.absoluteString == custom + "/v1/wake/enroll")
        let beforeEdit = wire.requests.count
        try await app.changeWakeGateway("CUSTOM.example:9443/", for: id)
        precondition(app.active?.wake == grant && wire.requests.count == beforeEdit)

        // If neither side acknowledges the stop, don't commit the new address.
        wire.failWake = true
        wire.failRevoke = true
        await rejects { try await app.changeWakeGateway(nil, for: id) }
        precondition(app.active?.wake?.retiring == true && app.wakeGateway == custom)
        precondition(PrivateRelayVault.savedGateway == custom && !app.hasDeferredRevocations)
        wire.failWake = false
        try await app.changeWakeGateway(nil, for: id)
        precondition(app.wakeGateway == original && app.customGateway == nil && app.active?.wake == nil)
        precondition(app.hasDeferredRevocations && PrivateRelayVault.queue.map(\.gateway) == [custom])
        precondition(wire.gatewayCalls.last?.absoluteString == custom + "/v1/wake/revoke")
        wire.advertised = original
        try await app.setWake(true)
        let replacement = app.active!.wake!
        precondition(replacement.gateway == original && replacement.route != grant.route &&
                     replacement.ticket != grant.ticket && replacement.owner != grant.owner)
        wire.failRevoke = false
        try await app.retryRevocations()
        precondition(wire.gatewayCalls.last?.absoluteString == custom + "/v1/wake/revoke")
        precondition(app.active?.wake == replacement && !app.hasDeferredRevocations)
        try await app.changeWakeGateway(custom, for: id)
        precondition(wire.gatewayCalls.last?.absoluteString == original + "/v1/wake/revoke")
        precondition(app.wakeGateway == custom && app.active?.wake == nil && !app.hasDeferredRevocations)
        try await app.changeWakeGateway(nil, for: id)
        try await app.setWake(true)
        let oldGrant = app.active!.wake!
        let enrolled = wire.gatewayCalls.count
        // An upgrade that replaces the built-in test default must not transfer
        // existing grants or silently send enrollment credentials elsewhere.
        Bundle.builtInGateway = push.standardRelayURL()
        let upgraded = PrivateRelayController.relaunchedForTest()
        precondition(upgraded.wakeStatus == .unavailable && upgraded.active?.wake == oldGrant)
        precondition(upgraded.wakeGateway == push.standardRelayURL() && wire.gatewayCalls.count == enrolled)
        await rejects { try await upgraded.setWake(true) }
        try await upgraded.setWake(false)
        precondition(wire.gatewayCalls.last?.absoluteString == original + "/v1/wake/revoke")
        wire.advertised = push.standardRelayURL()
        try await upgraded.setWake(true)
        precondition(upgraded.active?.wake?.gateway == push.standardRelayURL())
        precondition(upgraded.active?.wake?.route != oldGrant.route)
        precondition(wire.gatewayCalls.suffix(2).map(\.absoluteString) ==
                     ["/v1/wake/healthz", "/v1/wake/enroll"].map { push.standardRelayURL() + $0 })
        try await upgraded.restore()
        precondition(wire.gatewayCalls.last?.absoluteString == push.standardRelayURL() + "/v1/wake/revoke")
        precondition(PrivateRelayVault.savedGateway == nil && !upgraded.isSelected)
        Bundle.builtInGateway = original
        wire.advertised = original
        print("Built-in wake migration passed: old grant stays pinned until revoked, shared HTTPS requires a fresh opt-in")
        print("Custom wake gateway passed: pre-scan, restart, locked storage, mismatch, opt-in, rotation, deferred revoke and reset")
    }

    @MainActor static func checkModeSwitch(_ qr: PrivateRelayInvite) async throws {
        let push = VoIPPushController.shared, wire = RelayEgressGate.shared, keys = KeychainE2EKeyStore.shared
        let phone = AirSIMAPI("switch-test"), other = AirSIMAPI("other")
        let original = E2EKeyRecord(key: Data(repeating: 3, count: 32), deviceID: "standard")
        push.apis = [phone, other]
        keys.items = [phone.route.id: original]
        PairedAndroidDeviceStore.current = [phone.route.id, other.route.id]
        CloudSignalingPreference.set(false)
        let c = PrivateRelayController.relaunchedForTest()
        precondition(!c.isSelected && c.savedOrigin == nil)
        try await c.install(qr)
        try await c.sync(other)
        try await c.setWake(true)
        let privateID = c.active!.deviceID, firstKey = phone.installedKey!
        let claims = wire.claims.count
        precondition(PrivateRelayController.relaunchedForTest().active?.deviceID == privateID)
        push.apis = [phone]
        await rejects { try await c.restore(keepingIdentity: true) }
        precondition(c.active?.wakeEnabled == true && phone.restores == 0)
        push.apis.append(other)
        other.loseAck = true
        await rejects { try await c.restore(keepingIdentity: true) }
        let retry = PrivateRelayController.relaunchedForTest()
        precondition(retry.isSelected && retry.active == nil && retry.profile?.restoring == true)
        other.loseAck = false
        try await retry.restore(keepingIdentity: true)
        precondition(!retry.isSelected && retry.profile == nil && retry.savedOrigin == qr.origin)
        precondition(!CloudSignalingPreference.enabled && keys.items == [phone.route.id: original])
        let saved = try PrivateRelayVault.read()!
        precondition(saved.suspended == true && !saved.ready && saved.wake == nil)
        precondition(saved.agents.isEmpty && saved.previousKeys.isEmpty && saved.previousSignaling == nil)
        precondition(saved.deviceID == privateID && phone.installedID == nil && other.installedID == nil)

        PrivateRelayVault.locked = true
        let restart = PrivateRelayController.relaunchedForTest()
        precondition(!restart.isSelected && restart.savedOrigin == nil)
        PrivateRelayVault.locked = false
        restart.foregroundChanged()
        precondition(restart.savedOrigin == qr.origin && restart.inboxState == .idle)
        let requests = wire.requests.count
        push.busy = true
        await rejects { try await restart.resumeSavedRelay() }
        push.busy = false
        wire.isBlocked = true
        await rejects { try await restart.resumeSavedRelay() }
        wire.isBlocked = false
        precondition(wire.requests.count == requests)
        wire.refuseRegistration = true
        await rejects { try await restart.resumeSavedRelay() }
        wire.refuseRegistration = false
        precondition(!restart.isSelected && restart.savedOrigin == qr.origin && !CloudSignalingPreference.enabled)
        precondition(keys.items == [phone.route.id: original] && phone.installedID == nil)
        // A new standard registration while the switch is off must be restored
        // next time, not the backup from the first QR claim.
        let updated = E2EKeyRecord(key: Data(repeating: 8, count: 32), deviceID: "updated")
        keys.items = [phone.route.id: updated]
        phone.loseAck = true
        await rejects { try await restart.resumeSavedRelay() }
        precondition(restart.isSelected && restart.active == nil && restart.profile?.pending == true)
        phone.loseAck = false
        try await restart.install(nil)
        try await restart.sync(other)
        precondition(wire.claims.count == claims && wire.registrations.last == privateID)
        precondition(restart.active?.deviceID == privateID && restart.active?.wakeEnabled == false)
        precondition(restart.savedOrigin == nil && phone.installedID == privateID && phone.installedKey != firstKey)
        precondition(restart.active?.previousKeys[phone.route.id] == updated && CloudSignalingPreference.enabled)
        do { try restart.forgetSavedRelay(); fatalError("cannot forget active relay") } catch {}
        try await restart.restore(keepingIdentity: true)
        precondition(keys.items == [phone.route.id: updated] && !CloudSignalingPreference.enabled)
        push.apis = []
        PairedAndroidDeviceStore.current.removeAll()
        try await restart.resumeSavedRelay()
        precondition(restart.active?.deviceID == privateID && restart.active?.agents.isEmpty == true)
        try await restart.restore(keepingIdentity: true)
        try restart.forgetSavedRelay()
        precondition(PrivateRelayVault.data == nil && PrivateRelayController.relaunchedForTest().savedOrigin == nil)
        await rejects { try await restart.resumeSavedRelay() }
        print("Relay switch passed: default, restore retry, inactive keychain, no second QR, fresh SMS keys, separate wake, forget")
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
        try await checkGateway(c)
        try await checkIndependentServices(c)
        try await checkReplacement(c, qr)
        try await checkCustomGateway(qr)
        try await checkModeSwitch(qr)
    }
}
