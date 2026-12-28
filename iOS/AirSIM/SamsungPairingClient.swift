import Foundation
import Network
import CryptoKit

struct SamsungManualPairingAddress: Equatable, Sendable {
    let host: String
    let port: UInt16
    let usesTLS: Bool
    let remoteControlPort: UInt16?
    let remotePCMPort: UInt16?
    init(host: String, port: String, usesTLS: Bool = false,
         controlPort: String? = nil, pcmPort: String? = nil) throws {
        let host = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let portText = port.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (usesTLS ? RemoteDirectHost.isValid(host) : VoWLANEndpoint.permitsDirectIPv4(host)), !portText.isEmpty,
              portText.utf8.allSatisfy({ (48...57).contains($0) }),
              let port = UInt16(portText), port > 0 else { throw SamsungPairingClientError.invalidAddress }
        self.host = host
        self.port = port
        self.usesTLS = usesTLS
        if usesTLS {
            let route = try RemoteDirectConfiguration.route(agentID: "pairing", host: host,
                controlPort: controlPort ?? "", pcmPort: pcmPort ?? "")
            remoteControlPort = route.controlPort
            remotePCMPort = route.pcmPort
        } else {
            remoteControlPort = nil
            remotePCMPort = nil
        }
    }
    var endpoint: NWEndpoint { .hostPort(host: .init(host), port: .init(rawValue: port)!) }
}

enum SamsungDirectRouteProof {
    static func verify(_ proof: String, secret: Data, sessionID: String, clientKey: String,
                       agentID: String, controlPort: UInt16, pcmPort: UInt16) -> Bool {
        guard secret.count >= 32, let mac = Data(base64URL: proof) else { return false }
        let canonical = "AIRSIM-DIRECT1\n\(sessionID)\n\(clientKey)\n\(agentID)\n\(controlPort)\n\(pcmPort)"
        return HMAC<SHA256>.isValidAuthenticationCode(mac, authenticating: Data(canonical.utf8),
                                                     using: SymmetricKey(data: secret))
    }
}

struct SamsungPairingService: Identifiable {
    let endpoint: NWEndpoint
    let sessionID: String
    let serverPublicKey: Data
    let expiresAt: Date
    /// Standalone accepts an end-to-end encrypted SMS key (TXT `e2e=1`, issue #24).
    var supportsE2ESMS = false
    var supportsPairingClientID = false

    var id: String { sessionID }
    var displayName: String {
        if case let .service(name, _, _, _) = endpoint { return name }
        return "Android Phone Bridge"
    }
}

protocol SamsungPairingBrowsing: AnyObject {
    var stateUpdateHandler: (@Sendable (NWBrowser.State) -> Void)? { get set }
    var browseResultsChangedHandler: (@Sendable (Set<NWBrowser.Result>, Set<NWBrowser.Result.Change>) -> Void)? { get set }
    func start(queue: DispatchQueue)
    func cancel()
}

extension NWBrowser: SamsungPairingBrowsing {}

#if DEBUG
private final class EmptyPairingBrowser: SamsungPairingBrowsing {
    var stateUpdateHandler: (@Sendable (NWBrowser.State) -> Void)?
    var browseResultsChangedHandler: (@Sendable (Set<NWBrowser.Result>, Set<NWBrowser.Result.Change>) -> Void)?
    func start(queue: DispatchQueue) {
        stateUpdateHandler?(.ready)
        browseResultsChangedHandler?([], [])
    }
    func cancel() {}
}
#endif

@MainActor
final class SamsungPairingBrowser: ObservableObject {
    @Published private(set) var services: [SamsungPairingService] = []
    @Published private(set) var stateText = ""
    @Published private(set) var offersManual = false
    var isScanning: Bool { browser != nil }

    private let queue = DispatchQueue(label: "com.airsim.samsung-pair.browser")
    private var browser: SamsungPairingBrowsing?
    private let makeBrowser: (NWParameters) -> SamsungPairingBrowsing
    private var scanID: UUID?
    private let timeout: Duration
    private let retryDelay: Duration
    private var timer: Task<Void, Never>?
    private var attempt = 0
    private static let maxAttempts = 3
    private var english: Bool { L10n.effectiveLanguage == .en }

    init(timeout: Duration = .seconds(6), retryDelay: Duration = .seconds(1),
         makeBrowser: @escaping (NWParameters) -> SamsungPairingBrowsing = {
        #if DEBUG
        if ProcessInfo.processInfo.environment["AIRSIM_UI_EMPTY_PAIRING"] == "1" {
            return EmptyPairingBrowser()
        }
        #endif
        return NWBrowser(for: .bonjourWithTXTRecord(type: "_airsim-pair._tcp", domain: nil), using: $0)
    }) {
        self.timeout = timeout
        self.retryDelay = retryDelay
        self.makeBrowser = makeBrowser
    }

    deinit {
        timer?.cancel()
        browser?.cancel()
    }

    func start() {
        guard browser == nil else { return }
        attempt = 0
        offersManual = false
        scan()
    }

    private func scan() {
        timer?.cancel()
        attempt += 1
        let scanID = UUID()
        self.scanID = scanID
        stateText = english ? "Scanning the local network…" : "正在扫描 VoWLAN 局域网…"
        let parameters = NWParameters.tcp
        parameters.includePeerToPeer = true
        let active = makeBrowser(parameters)
        active.stateUpdateHandler = { [weak self] state in
            Task { @MainActor in
                guard let self, self.scanID == scanID else { return }
                switch state {
                case .ready:
                    if self.services.isEmpty { self.stateText = self.waitingText }
                case .waiting(let error):
                    self.stateText = self.english ? "Connect both devices to the same Wi-Fi or Android hotspot."
                        : "请确认 iPhone 与安卓处于同一 Wi-Fi 或安卓热点"
                    self.trace("waiting", fields: ["reason": Self.errorCode(error)])
                case .failed(let error):
                    self.retry(reason: Self.errorCode(error))
                case .cancelled:
                    self.retry(reason: "cancelled")
                default: break
                }
            }
        }
        active.browseResultsChangedHandler = { [weak self] results, _ in
            let parsed = results.compactMap(Self.parse)
            Task { @MainActor in
                guard let self, self.scanID == scanID else { return }
                self.updateServices(parsed)
                self.trace("results", fields: ["received": String(results.count), "usable": String(self.services.count)])
            }
        }
        browser = active
        scheduleTimeout()
        trace("start")
        active.start(queue: queue)
    }

    private var waitingText: String {
        english ? "Waiting for Android pairing announcements…" : "正在等待安卓配对广播…"
    }

    private func scheduleTimeout() {
        timer?.cancel()
        timer = Task { [weak self, timeout] in
            do { try await Task.sleep(for: timeout) } catch { return }
            guard !Task.isCancelled, let self, self.services.isEmpty else { return }
            self.retry(reason: "timeout")
        }
    }

    private func retry(reason: String) {
        cancelScan()
        offersManual = true
        let failed = reason != "timeout"
        let retry = attempt < Self.maxAttempts
        let notice = failed ? (english ? "Local network scan failed." : "局域网扫描失败。")
            : (english ? "No pairing devices found." : "未发现待配对设备。")
        stateText = notice + (retry ? (english ? " Trying again…" : "正在自动重试…")
            : (english ? " Check Local Network access and reopen the Android pairing window."
                       : "请检查本地网络权限，并在安卓重新打开一次性配对窗口。"))
        trace(failed ? "failed" : "timeout", fields: ["reason": reason, "retry": String(retry)], failure: true)
        guard retry else { return }
        timer = Task { [weak self, retryDelay] in
            do { try await Task.sleep(for: retryDelay) } catch { return }
            guard !Task.isCancelled else { return }
            self?.scan()
        }
    }

    private static func errorCode(_ error: NWError) -> String {
        switch error {
        case .dns(let code): return "dns_\(code)"
        case .posix(let code): return "posix_\(code.rawValue)"
        case .tls(let code): return "tls_\(code)"
        default: return "unknown"
        }
    }

    private func updateServices(_ candidates: [SamsungPairingService]) {
        let wasEmpty = services.isEmpty
        let now = Date()
        services = Self.activeServices(candidates, now: now)
        guard let first = services.first else {
            // Repeated empty or malformed TXT updates must not extend the deadline.
            if !wasEmpty {
                stateText = waitingText
                attempt = 1
                scheduleTimeout()
            }
            return
        }
        timer?.cancel()
        offersManual = false
        stateText = english ? "Found \(services.count) devices" : "已发现 \(services.count) 台待配对设备"
        // Bonjour can cache a service beyond its one-time pairing window.
        let delay = min(first.expiresAt.timeIntervalSince(now), 120)
        timer = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            guard !Task.isCancelled, let self else { return }
            self.updateServices(self.services)
        }
    }

    nonisolated static func activeServices(_ candidates: [SamsungPairingService], now: Date) -> [SamsungPairingService] {
        // NSD and interface-specific publishers advertise the same one-time session.
        let groups = Dictionary(grouping: candidates.filter { $0.expiresAt > now }, by: \.sessionID)
        return groups.values.compactMap { group -> SamsungPairingService? in
            guard let first = group.first, group.allSatisfy({ $0.serverPublicKey == first.serverPublicKey }) else { return nil }
            var preferred = group.min {
                let left = $0.displayName.hasPrefix("AirSIM-Hotspot-")
                let right = $1.displayName.hasPrefix("AirSIM-Hotspot-")
                return left != right ? left : $0.displayName < $1.displayName
            } ?? first
            // Earlier interface publishers omitted capability bits present in NSD.
            preferred.supportsE2ESMS = group.contains(where: \.supportsE2ESMS)
            preferred.supportsPairingClientID = group.contains(where: \.supportsPairingClientID)
            return preferred
        }.sorted { ($0.expiresAt, $0.sessionID) < ($1.expiresAt, $1.sessionID) }
    }

    private func trace(_ phase: String, fields: [String: String] = [:], failure: Bool = false) {
        var fields = fields
        fields["attempt"] = String(attempt)
        Task {
            await AgentVerboseTraceRecorder.shared.recordEvent(source: "ios", category: "pairing",
                phase: phase, title: "Bonjour discovery", fields: fields, isFailure: failure)
        }
    }

    private func cancelScan() {
        // Invalidate before cancel: Network.framework can deliver callbacks after cancellation.
        scanID = nil
        timer?.cancel()
        timer = nil
        browser?.cancel()
        browser = nil
        services = []
    }

    func stop() {
        cancelScan()
        offersManual = false
        stateText = english ? "Scan stopped" : "扫描已停止"
    }

    func restart() {
        stop()
        start()
    }

    private nonisolated static func parse(_ result: NWBrowser.Result) -> SamsungPairingService? {
        guard case let .bonjour(record) = result.metadata else { return nil }
        return service(endpoint: result.endpoint, record: record)
    }

    nonisolated static func service(endpoint: NWEndpoint, record: NWTXTRecord) -> SamsungPairingService? {
        guard record["v"] == "1",
              let sessionID = record["session"], !sessionID.isEmpty, sessionID.count <= 128,
              let keyText = record["key"],
              let serverPublicKey = Data(base64URL: keyText),
              serverPublicKey.count == 32,
              let expiresText = record["expires"],
              let expiresMillis = Double(expiresText), expiresMillis.isFinite else { return nil }
        return SamsungPairingService(
            endpoint: endpoint,
            sessionID: sessionID,
            serverPublicKey: serverPublicKey,
            expiresAt: Date(timeIntervalSince1970: expiresMillis / 1_000),
            supportsE2ESMS: record["e2e"] == "1",
            supportsPairingClientID: record["pcid"] == "1"
        )
    }
}

@MainActor
final class SamsungPairingRegistrationGate {
    private var activeAgentWrites = 0
    private var pairing = false

    func beginAgentWrite() -> Bool {
        guard !pairing else { return false }
        activeAgentWrites += 1
        return true
    }

    func endAgentWrite() { activeAgentWrites -= 1 }

    func withPairing<T>(_ operation: () async throws -> T) async throws -> T {
        guard !pairing else { throw SamsungPairingClientError.pairingBusy }
        pairing = true
        defer { pairing = false }
        // Wait only for local Agent writes, never for an unrelated Relay request.
        while activeAgentWrites > 0 { try await Task.sleep(nanoseconds: 20_000_000) }
        try Task.checkCancellation()
        return try await operation()
    }
}

enum SamsungPairingRegistrationPolicy {
    static func registration(
        localOnly: Bool,
        vowlanSecret: String,
        notificationForwarding: NotificationForwardingConfig? = nil,
        cloudRegistration: () -> AgentPushRegistration?
    ) throws -> AgentPushRegistration {
        if localOnly {
            return .local(
                vowlanSecret: vowlanSecret,
                notificationForwarding: notificationForwarding
            )
        }
        guard var registration = cloudRegistration(), !registration.localMode else {
            throw SamsungPairingClientError.registrationUnavailable
        }
        registration.vowlanSecret = vowlanSecret
        return registration
    }
}

/// Installation-scoped, unrelated to push identity. Only sent inside a sealed
/// claim when Android can consume the field before forwarding the registration.
enum PairingClientIdentity {
    static func value(defaults: UserDefaults = .standard) -> String {
        let key = "airsim.local-pairing-client-id.v1"
        if let stored = defaults.string(forKey: key), UUID(uuidString: stored) != nil { return stored }
        let id = UUID().uuidString.lowercased()
        defaults.set(id, forKey: key)
        return id
    }
}

enum SamsungPairingClient {
    typealias Transport = @Sendable (NWEndpoint, Data, String, String, TimeInterval) async throws -> Data
    static let networkTransport: Transport = { endpoint, body, method, path, timeout in
        try await exchange(endpoint: endpoint, body: body, method: method, path: path, timeout: timeout)
    }
    static let tlsNetworkTransport: Transport = { endpoint, body, method, path, timeout in
        guard case let .hostPort(host, port) = endpoint,
              RemoteDirectHost.isValid("\(host)"),
              let url = URL(string: "https://\(host):\(port.rawValue)\(path)") else {
            throw SamsungPairingClientError.invalidAddress
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.httpBody = body
        request.timeoutInterval = timeout
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        // Network.framework performs system trust/hostname validation. This
        // transport neither follows redirects nor retries a TLS failure in HTTP.
        let response = try await WiredHTTPTransport().send(request)
        guard response.body.count <= 65_536 else { throw SamsungPairingClientError.responseTooLarge }
        switch response.statusCode {
        case 200: return response.body
        case 403: throw SamsungPairingClientError.networkNotAllowed
        case 409: throw SamsungPairingClientError.callInProgress
        case 410: throw SamsungPairingClientError.expired
        case 404 where path == "/pair/v1/info": throw SamsungPairingClientError.manualUnsupported
        default: throw SamsungPairingClientError.rejected
        }
    }
    private struct SessionInfo: Decodable {
        let product: String
        let version: Int
        let sessionID: String
        let serverPublicKey: String
        let expiresAt: Double
        let serverTime: Double?
        let capabilities: CapabilityFlags?
        enum CodingKeys: String, CodingKey {
            case product, version
            case sessionID = "session_id", serverPublicKey = "server_public_key", expiresAt = "expires_at"
            case serverTime = "server_time"
            case capabilities
        }
    }

    /// The claim's plaintext: the registration exactly as encoded elsewhere, plus `e2e_key`. The key
    /// never becomes part of the registration, which is also sent unsealed after pairing.
    private struct SealedRegistration: Encodable {
        let registration: AgentPushRegistration
        let e2eKey: SymmetricKey?
        let pairingClientID: String?
        enum CodingKeys: String, CodingKey {
            case e2eKey = "e2e_key"
            case pairingClientID = "pairing_client_id"
        }

        func encode(to encoder: Encoder) throws {
            try registration.encode(to: encoder)
            var values = encoder.container(keyedBy: CodingKeys.self)
            try values.encodeIfPresent(pairingClientID, forKey: .pairingClientID)
            try values.encodeIfPresent(e2eKey.map { key in E2ESMS.base64URL(key.withUnsafeBytes { Data($0) }) },
                                       forKey: .e2eKey)
        }
    }
    private struct Claim: Encodable {
        let version = 1
        let sessionID: String
        let clientPublicKey: String
        let sealedRegistration: String
        let wantDirectRoute: Bool
        var nearby: Bool? = nil

        enum CodingKeys: String, CodingKey {
            case version
            case sessionID = "session_id"
            case clientPublicKey = "client_public_key"
            case sealedRegistration = "sealed_registration"
            case wantDirectRoute = "want_direct_route"
            case nearby
        }
    }

    fileprivate struct Response: Decodable {
        let configured: Bool
        let deviceName: String?
        let agentID: String?
        let controlPort: UInt16?
        let pcmPort: UInt16?
        let routeProof: String?
        let registrationProof: String?
        enum CodingKeys: String, CodingKey {
            case configured
            case deviceName = "device_name"
            case agentID = "agent_id"
            case controlPort = "control_port", pcmPort = "pcm_port", routeProof = "route_proof"
            case registrationProof = "registration_proof"
        }

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            configured = try fields.decode(Bool.self, forKey: .configured)
            agentID = try fields.decodeIfPresent(String.self, forKey: .agentID)
            registrationProof = try fields.decodeIfPresent(String.self, forKey: .registrationProof)
            // Optional presentation and gateway data cannot invalidate an independent receipt.
            deviceName = try? fields.decode(String.self, forKey: .deviceName)
            controlPort = try? fields.decode(UInt16.self, forKey: .controlPort)
            pcmPort = try? fields.decode(UInt16.self, forKey: .pcmPort)
            routeProof = try? fields.decode(String.self, forKey: .routeProof)
        }
    }

    struct PairedDeviceResult {
        let agentID: String
        let deviceNameHint: String?
        let registrationConfirmed: Bool
        let e2eKey: SymmetricKey?
        let route: VoWLANManualRoute?
        let clockOffset: TimeInterval

        fileprivate init(response: Response, e2eKey: SymmetricKey?,
                         route: VoWLANManualRoute? = nil, clockOffset: TimeInterval = 0) throws {
            guard let agentID = response.agentID, !agentID.isEmpty else {
                throw SamsungPairingClientError.directGatewayUnavailable
            }
            self.agentID = agentID
            // claim() has already checked the proof against the exact encrypted registration.
            registrationConfirmed = response.registrationProof != nil
            self.e2eKey = e2eKey
            self.route = route
            self.clockOffset = clockOffset
            // Presentation hint only. Never use it as identity, a route, or a verified alias.
            deviceNameHint = response.deviceName.map {
                String($0.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ").prefix(64))
            }
        }
    }

    static func pairDevice(service: SamsungPairingService, code: String, registration: AgentPushRegistration,
                           offerE2E: Bool = false, transport: Transport = networkTransport) async throws -> PairedDeviceResult {
        let e2eKey = offerE2E && service.supportsE2ESMS ? E2ESMS.newKey() : nil
        let (response, _) = try await claim(service: service, code: code, registration: registration,
                                            e2eKey: e2eKey, direct: false, transport: transport)
        return try PairedDeviceResult(response: response, e2eKey: e2eKey)
    }

    static func pairManually(address: SamsungManualPairingAddress, code: String,
                             registration: AgentPushRegistration, offerE2E: Bool = false,
                             transport: Transport? = nil) async throws -> PairedDeviceResult {
        let transport = transport ?? (address.usesTLS ? tlsNetworkTransport : networkTransport)
        let (info, publicKey) = try await sessionInfo(address, timeout: 8, transport: transport)
        let service = SamsungPairingService(endpoint: address.endpoint, sessionID: info.sessionID,
            serverPublicKey: publicKey, expiresAt: Date(timeIntervalSince1970: info.expiresAt / 1_000),
            supportsE2ESMS: info.capabilities?.e2eSMS == true,
            supportsPairingClientID: info.capabilities?.values["pairing_client_id"] == 1)
        let offset = info.serverTime.map { $0 / 1_000 - Date().timeIntervalSince1970 } ?? 0
        return try await pairDirect(address, service: service, code: code, registration: registration,
                                    offerE2E: offerE2E, clockOffset: offset, transport: transport)
    }

    private static func sessionInfo(_ address: SamsungManualPairingAddress, timeout: TimeInterval,
                                    transport: Transport) async throws -> (SessionInfo, Data) {
        let data = try await transport(address.endpoint, Data(), "GET", "/pair/v1/info", timeout)
        let info: SessionInfo
        do { info = try JSONDecoder().decode(SessionInfo.self, from: data) }
        catch { throw SamsungPairingClientError.manualUnsupported }
        guard info.product == "airsim-pair", info.version == 1, !info.sessionID.isEmpty,
              info.sessionID.count <= 128, let publicKey = Data(base64URL: info.serverPublicKey), publicKey.count == 32,
              info.expiresAt.isFinite else { throw SamsungPairingClientError.manualUnsupported }
        return (info, publicKey)
    }

    private static func pairDirect(_ address: SamsungManualPairingAddress, service: SamsungPairingService,
                                   code: String, registration: AgentPushRegistration, offerE2E: Bool,
                                   clockOffset: TimeInterval, nearbyKey: Data? = nil,
                                   transport: Transport) async throws -> PairedDeviceResult {
        let e2eKey = offerE2E && service.supportsE2ESMS ? E2ESMS.newKey() : nil
        let (response, clientKey) = try await claim(service: service, code: code, registration: registration,
            e2eKey: e2eKey, direct: true, nearbyKey: nearbyKey, transport: transport)
        if nearbyKey != nil && response.registrationProof == nil { throw SamsungPairingClientError.rejected }
        // A signed registration can succeed while PCM is starting. Never install
        // unverified ports, including a user-supplied external TLS mapping.
        func withoutRoute() throws -> PairedDeviceResult {
            guard response.registrationProof != nil else { throw SamsungPairingClientError.directGatewayUnavailable }
            return try PairedDeviceResult(response: response, e2eKey: e2eKey, clockOffset: clockOffset)
        }
        guard let agentID = response.agentID, !agentID.isEmpty,
              let controlPort = response.controlPort, let pcmPort = response.pcmPort,
              let proof = response.routeProof, let encodedSecret = registration.vowlanSecret,
              let secret = Data(base64URL: encodedSecret),
              SamsungDirectRouteProof.verify(proof, secret: secret, sessionID: service.sessionID,
                clientKey: clientKey, agentID: agentID, controlPort: controlPort, pcmPort: pcmPort) else {
            return try withoutRoute()
        }
        // Verify the Android's signed *internal* ports above, then use the
        // explicit external port mapping supplied by the gateway owner. Never
        // persist Android's private ports as public endpoints by accident.
        let route = VoWLANManualRoute(agentID: agentID, host: address.host,
            controlPort: address.remoteControlPort ?? controlPort,
            pcmPort: address.remotePCMPort ?? pcmPort, tls: address.usesTLS ? true : nil)
        guard route.endpoint != nil else { return try withoutRoute() }
        return try PairedDeviceResult(response: response, e2eKey: e2eKey, route: route, clockOffset: clockOffset)
    }

    private static func claim(service: SamsungPairingService, code: String,
                              registration: AgentPushRegistration, e2eKey: SymmetricKey?, direct: Bool,
                              nearbyKey: Data? = nil, transport: Transport = networkTransport) async throws -> (Response, String) {
        guard code.range(of: #"^[0-9]{6}$"#, options: .regularExpression) != nil else {
            throw SamsungPairingClientError.invalidCode
        }
        guard service.expiresAt > Date() else { throw SamsungPairingClientError.expired }
        let registrationData = try JSONEncoder().encode(SealedRegistration(
            registration: registration, e2eKey: e2eKey,
            pairingClientID: service.supportsPairingClientID ? PairingClientIdentity.value() : nil))
        let sealed = try SamsungPairingCrypto.seal(
            registration: registrationData,
            serverPublicKey: service.serverPublicKey,
            sessionID: service.sessionID,
            code: code, privateKey: nearbyKey
        )
        let body = try JSONEncoder().encode(Claim(
            sessionID: service.sessionID,
            clientPublicKey: sealed.clientPublicKey.base64URL,
            sealedRegistration: sealed.combined.base64URL,
            wantDirectRoute: direct, nearby: nearbyKey == nil ? nil : true
        ))
        try Task.checkCancellation()
        let responseData = try await transport(service.endpoint, body, "POST", "/pair/v1/claim", 25)
        let response = try JSONDecoder().decode(Response.self, from: responseData)
        guard response.configured else { throw SamsungPairingClientError.rejected }
        if let proof = response.registrationProof {
            guard let agentID = response.agentID, let encodedSecret = registration.vowlanSecret,
                  let secret = Data(base64URL: encodedSecret),
                  E2EPairingAcknowledgement.verify(proof, secret: secret, sessionID: service.sessionID,
                    clientKey: sealed.clientPublicKey.base64URL, agentID: agentID, registration: registrationData) else {
                throw SamsungPairingClientError.rejected
            }
        }
        return (response, sealed.clientPublicKey.base64URL)
    }

    private static func exchange(endpoint: NWEndpoint, body: Data, method: String = "POST",
                                  path: String = "/pair/v1/claim", timeout: TimeInterval = 25, wifiOnly: Bool = false) async throws -> Data {
        let cancellation = PairingExchangeCancellation()
        return try await withTaskCancellationHandler {
          try await withCheckedThrowingContinuation { continuation in
            let parameters = NWParameters.tcp
            if wifiOnly { parameters.requiredInterfaceType = .wifi }
            let connection = NWConnection(to: endpoint, using: parameters)
            let state = PairingExchangeState(connection: connection, continuation: continuation)
            guard cancellation.install(state) else { return }
            connection.stateUpdateHandler = { newState in
                switch newState {
                case .ready: state.send(body: body, method: method, path: path)
                case .failed(let error): state.finish(.failure(error))
                case .cancelled: state.finish(.failure(SamsungPairingClientError.connectionClosed))
                default: break
                }
            }
            connection.start(queue: DispatchQueue(label: "com.airsim.samsung-pair.claim"))
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { [weak state] in
                state?.finish(.failure(SamsungPairingClientError.timedOut))
            }
          }
        } onCancel: { cancellation.cancel() }
    }
}

private final class PairingExchangeCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var state: PairingExchangeState?
    private var cancelled = false
    func install(_ state: PairingExchangeState) -> Bool {
        lock.lock()
        let wasCancelled = cancelled
        if !wasCancelled { self.state = state }
        lock.unlock()
        if wasCancelled { state.finish(.failure(CancellationError())) }
        return !wasCancelled
    }
    func cancel() {
        lock.lock()
        cancelled = true
        let active = state
        lock.unlock()
        active?.finish(.failure(CancellationError()))
    }
}

@MainActor
enum SamsungPairingCompletionCoordinator {
    static func complete(
        performPairing: () async throws -> String,
        refreshVoWLAN: () async -> Void
    ) async rethrows -> String {
        let message = try await performPairing()
        await refreshVoWLAN()
        return message
    }
}

private final class PairingExchangeState: @unchecked Sendable {
    private let connection: NWConnection
    private let continuation: CheckedContinuation<Data, Error>
    private var received = Data()
    private var finished = false
    private let lock = NSLock()
    private var metadata = false

    init(connection: NWConnection, continuation: CheckedContinuation<Data, Error>) {
        self.connection = connection
        self.continuation = continuation
    }

    func send(body: Data, method: String, path: String) {
        metadata = method == "GET" && path == "/pair/v1/info"
        var request = Data("\(method) \(path) HTTP/1.1\r\nHost: airsim-pair.local\r\nContent-Type: application/json\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n".utf8)
        request.append(body)
        connection.send(content: request, completion: .contentProcessed { [weak self] error in
            if let error { self?.finish(.failure(error)); return }
            self?.receive()
        })
    }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] content, _, isComplete, error in
            guard let self else { return }
            if let content { self.received.append(content) }
            if let error { self.finish(.failure(error)); return }
            if self.received.count > 65_536 { self.finish(.failure(SamsungPairingClientError.responseTooLarge)); return }
            if isComplete { self.finish(self.parseResponse()); return }
            self.receive()
        }
    }

    private func parseResponse() -> Result<Data, Error> {
        Result { try SamsungPairingHTTPResponse.decode(received, metadata: metadata) }
    }

    func finish(_ result: Result<Data, Error>) {
        lock.lock()
        guard !finished else { lock.unlock(); return }
        finished = true
        lock.unlock()
        connection.stateUpdateHandler = nil
        connection.cancel()
        continuation.resume(with: result)
    }
}

enum SamsungPairingHTTPResponse {
    static func decode(_ received: Data, metadata: Bool) throws -> Data {
        guard received.count <= 65_536,
              let range = received.range(of: Data("\r\n\r\n".utf8)), range.lowerBound <= 8_192,
              let header = String(data: received[..<range.lowerBound], encoding: .utf8) else {
            throw SamsungPairingClientError.rejected
        }
        let lines = header.components(separatedBy: "\r\n")
        let status = lines[0].split(separator: " ")
        guard status.count >= 2, status[0] == "HTTP/1.1" || status[0] == "HTTP/1.0" else {
            throw SamsungPairingClientError.rejected
        }
        guard status[1] == "200" else {
            if status[1] == "403" { throw SamsungPairingClientError.networkNotAllowed }
            if status[1] == "409" { throw SamsungPairingClientError.callInProgress }
            if status[1] == "410" { throw SamsungPairingClientError.expired }
            if status[1] == "404", metadata { throw SamsungPairingClientError.manualUnsupported }
            throw SamsungPairingClientError.rejected
        }
        let lengths = lines.dropFirst().filter { $0.lowercased().hasPrefix("content-length:") }
        let body = Data(received[range.upperBound...])
        guard lengths.count == 1,
              let length = Int(lengths[0].dropFirst(15).trimmingCharacters(in: .whitespaces)),
              length == body.count,
              !lines.dropFirst().contains(where: { $0.lowercased().hasPrefix("transfer-encoding:") }) else {
            throw SamsungPairingClientError.rejected
        }
        return body
    }
}

enum SamsungPairingClientError: LocalizedError, Equatable {
    case invalidCode, expired, rejected, responseTooLarge, connectionClosed, registrationUnavailable, pairingBusy, callInProgress, invalidAddress
    case manualUnsupported, directGatewayUnavailable, timedOut, networkNotAllowed
    var errorDescription: String? {
        switch self {
        case .invalidCode: return "请输入安卓屏幕上的 6 位验证码"
        case .expired: return "安卓配对窗口已过期，请重新开始"
        case .rejected: return "安卓拒绝了配对，请核对验证码后重试"
        case .networkNotAllowed: return "安卓拒绝当前网络来源，尚未校验验证码。请更新安卓 App，并确认两端处于同一 Wi-Fi／热点或允许互访的 Tailscale 网络。"
        case .responseTooLarge: return "安卓返回的数据异常"
        case .connectionClosed: return "与安卓的局域网连接已断开"
        case .registrationUnavailable: return "Relay／推送配置未就绪。请先在设置完成云端配置；若只需本地连接，请打开‘本地模式配对’。"
        case .callInProgress: return "安卓手机正在通话，请在挂断后重新配对。"
        case .pairingBusy: return "另一个配对正在进行，请稍后重试"
        case .invalidAddress: return "请按所选方式填写私网 IPv4 或 HTTPS 域名，以及 1–65535 的端口；域名不含协议、路径或 IP 地址。"
        case .manualUnsupported: return "该地址未返回 AirSIM 配对信息。请更新安卓 App，并填写当前一次性配对端口，而非 ADB、Relay 或通话端口。"
        case .directGatewayUnavailable: return "配对已写入，但直连通话网关未就绪或认证失败。请检查安卓默认电话角色及 PCM 桥，再开启新的配对窗口重试。"
        case .timedOut: return "连接超时。请检查 IP、当前配对端口、局域网隔离或 Tailscale 两端连接及访问规则。"
        }
    }
}

private extension Data {
    init?(base64URL: String) {
        var value = base64URL.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        value += String(repeating: "=", count: (4 - value.count % 4) % 4)
        self.init(base64Encoded: value)
    }

    var base64URL: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
}

// MARK: - Proximity-assisted VoWLAN pairing

extension SamsungPairingClient {
    struct NearbyChallenge: Identifiable, Sendable {
        let digits: String
        let tag: String
        fileprivate let address: SamsungManualPairingAddress
        fileprivate let service: SamsungPairingService
        fileprivate let client: Curve25519.KeyAgreement.PrivateKey
        fileprivate let clockOffset: TimeInterval
        let deadline: ContinuousClock.Instant
        var id: String { service.sessionID }
    }

    private struct NearbyReply: Decodable {
        let server_public_key: String?
        let status: String?
    }

    static let nearbyTransport: Transport = { endpoint, body, method, path, timeout in
        try await exchange(endpoint: endpoint, body: body, method: method, path: path,
                           timeout: timeout, wifiOnly: true)
    }

    private static func nearbyRequest(_ endpoint: NWEndpoint, session: String, step: String,
                                      field: String, value: Data, transport: Transport) async throws -> NearbyReply {
        try Task.checkCancellation()
        let body = try JSONSerialization.data(withJSONObject: [
            "version": 1, "session_id": session, field: value.base64URL
        ])
        let response = try await transport(endpoint, body, "POST", "/pair/v1/nearby/" + step, 4)
        return try JSONDecoder().decode(NearbyReply.self, from: response)
    }

    // Only contact the selected device's advertised Wi-Fi/hotspot addresses.
    // No registration, SMS key, or Relay configuration is sent here.
    static func prepareNearby(device: NearbyPairingDevice,
                              transport: @escaping Transport = nearbyTransport) async throws -> NearbyChallenge {
        var matched: (SamsungManualPairingAddress, SessionInfo)?
        for host in device.hosts.prefix(2) {
            try Task.checkCancellation()
            let address = try SamsungManualPairingAddress(host: host, port: String(device.port))
            guard let (info, _) = try? await sessionInfo(address, timeout: 3, transport: transport),
                  UUID(uuidString: info.sessionID) != nil,
                  info.sessionID.prefix(4).uppercased() == device.tag,
                  info.capabilities?.values["near"] == 1,
                  info.capabilities?.values["pairing_client_id"] == 1 else { continue }
            matched = (address, info)
            break
        }
        try Task.checkCancellation()
        guard let (address, info) = matched else { throw NearbyPairingError.unreachable }
        let offset = info.serverTime.map { $0 / 1_000 - Date().timeIntervalSince1970 } ?? 0
        let remaining = min(120, info.expiresAt / 1_000 - offset - Date().timeIntervalSince1970)
        guard remaining > 0 else { throw SamsungPairingClientError.expired }
        let deadline = ContinuousClock.now.advanced(by: .seconds(min(remaining, 45)))
        let client = Curve25519.KeyAgreement.PrivateKey()
        let raw = client.publicKey.rawRepresentation
        // Commit before the Android peer generates its fresh comparison key.
        let reply = try await nearbyRequest(address.endpoint, session: info.sessionID, step: "begin",
            field: "commitment", value: Data(SHA256.hash(data: raw)), transport: transport)
        if reply.status == "busy" { throw NearbyPairingError.busy }
        guard let encoded = reply.server_public_key, let server = Data(base64URL: encoded), server.count == 32
        else { throw SamsungPairingClientError.rejected }
        let peer = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: server)
        let shared = try client.sharedSecretFromKeyAgreement(with: peer)
        let input = Data(("AirSIMNearby/v1:" + info.sessionID).utf8) + server + raw
        let mac = HMAC<SHA256>.authenticationCode(for: input, using: SymmetricKey(data: shared))
        let value = Data(mac).prefix(4).reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        let digits = String(format: "%06u", value % 1_000_000)
        let service = SamsungPairingService(endpoint: address.endpoint, sessionID: info.sessionID,
            serverPublicKey: server, expiresAt: Date().addingTimeInterval(remaining),
            supportsE2ESMS: info.capabilities?.e2eSMS == true, supportsPairingClientID: true)
        let challenge = NearbyChallenge(digits: digits, tag: device.tag, address: address, service: service,
            client: client, clockOffset: offset, deadline: deadline)
        do {
            _ = try await approvalStatus(challenge, transport: transport)
            try Task.checkCancellation()
            return challenge
        } catch {
            if Task.isCancelled { cancelNearby(challenge, transport: transport) }
            throw error
        }
    }

    private static func approvalStatus(_ challenge: NearbyChallenge, transport: Transport) async throws -> Bool {
        guard ContinuousClock.now < challenge.deadline else { throw SamsungPairingClientError.expired }
        let reply = try await nearbyRequest(challenge.address.endpoint, session: challenge.id,
            step: "check", field: "client_public_key", value: challenge.client.publicKey.rawRepresentation,
            transport: transport)
        switch reply.status {
        case "approved": return true
        case "waiting": return false
        default: throw NearbyPairingError.declined
        }
    }

    static func cancelNearby(_ challenge: NearbyChallenge, transport: @escaping Transport = nearbyTransport) {
        let publicKey = challenge.client.publicKey.rawRepresentation
        let endpoint = challenge.address.endpoint, session = challenge.id
        Task {
            _ = try? await nearbyRequest(endpoint, session: session, step: "cancel",
                 field: "client_public_key", value: publicKey, transport: transport)
        }
    }

    // Called only after the user has confirmed the displayed digits on iPhone.
    static func pairNearby(_ challenge: NearbyChallenge, registration: AgentPushRegistration,
                           offerE2E: Bool = false, willSubmit: @MainActor () throws -> Void = {},
                           transport: Transport = nearbyTransport) async throws -> PairedDeviceResult {
        while try await !approvalStatus(challenge, transport: transport) {
            try await Task.sleep(for: .seconds(1))
        }
        try Task.checkCancellation()
        guard ContinuousClock.now < challenge.deadline else { throw SamsungPairingClientError.expired }
        try await willSubmit()
        return try await pairDirect(challenge.address, service: challenge.service, code: challenge.digits,
            registration: registration, offerE2E: offerE2E, clockOffset: challenge.clockOffset,
            nearbyKey: challenge.client.rawRepresentation, transport: transport)
    }
}

enum NearbyPairingError: LocalizedError {
    case unreachable, declined, busy
    var errorDescription: String? {
        switch self {
        case .unreachable: return "蓝牙已发现设备，但无法连接配对窗口。请确认两台手机在同一 Wi-Fi 或热点下，并保持安卓配对页面打开。"
        case .declined: return "安卓已拒绝或取消本次请求，请重新选择设备。"
        case .busy: return "安卓正在处理其他请求，或本次尝试次数已用完。请稍后重试或重新打开配对窗口。"
        }
    }
}
