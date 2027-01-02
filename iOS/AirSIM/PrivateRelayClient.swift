import Foundation

/// Only the authenticated self-hosted data plane and a locally pinned wake origin are supported.
struct PrivateRelayClient: Sendable {
    typealias Transport = @Sendable (URLRequest) async throws -> (Data, URLResponse)
    let transport: Transport

    init(transport: @escaping Transport = { request in
        if request.url?.path == "/v1/private/events" { return try await RelayEgressGate.shared.poll(request) }
        return try await RelayEgressGate.shared.send(request)
    }) {
        self.transport = transport
    }

    struct Health: Decodable {
        let ok: Bool
        let service: String
        let version: String?
        let origin: String
        let wake_gateway: String
        let private_bundle_id: String?
        let capabilities: [String: Int]

        // Compare exactly, but never use the server's advertisement as the
        // destination of an iPhone diagnostic or registration request.
        func wakeAddressMismatch(pinned: String?) -> Bool {
            guard let pinned, !wake_gateway.isEmpty else { return false }
            return wake_gateway != pinned || pinned == origin
        }

        func wakeAgreement(pinned: String?) -> String {
            guard let pinned else { return "iPhone 尚未配置唤醒网关" }
            guard !wake_gateway.isEmpty else { return "自建 Relay 未配置唤醒转发" }
            guard wakeAddressMismatch(pinned: pinned) else { return "自建 Relay 的唤醒地址与本机一致" }
            // Only expose numeric ports for the already trusted host. Do not
            // present an untrusted advertisement as an address to copy or tap.
            if PrivateRelayFormat.origin(wake_gateway) != nil,
               let local = URLComponents(string: pinned), let announced = URLComponents(string: wake_gateway),
               let host = local.host, host == announced.host, (local.port ?? 443) != (announced.port ?? 443) {
                return "唤醒端口不匹配。本机使用 \(local.port ?? 443)，自建 Relay 配置为 \(announced.port ?? 443)。请核对推送环境和 WAKE_GATEWAY_URL。"
            }
            return "唤醒地址不匹配，请核对 WAKE_GATEWAY_URL"
        }
    }

    struct Events: Decodable {
        let events: [PrivateRelayEnvelope]
        let wake_enabled: Bool
    }

    private static let wakeHealthPath = "/v1/wake/healthz"
    private enum MissingRoute: Error { case wakeHealth }
    private struct ServiceIdentity: Decodable {
        let ok: Bool
        let service: String
        let capabilities: [String: Int]?
    }

    func request(_ origin: String, _ path: String, body: [String: Any]? = nil, timeout: TimeInterval = 10) async throws -> Data {
        guard PrivateRelayFormat.origin(origin) == origin, let url = URL(string: origin + path) else {
            throw PrivateRelayError.wrongServer
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        request.httpShouldHandleCookies = false
        if let body {
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let (data, response) = try await transport(request)
        guard let http = response as? HTTPURLResponse, http.url == url, data.count <= 512 * 1024 else {
            throw PrivateRelayError.wrongServer
        }
        if http.statusCode == 403 && path == "/v1/private/claim" { throw PrivateRelayError.expired }
        if body == nil, path == Self.wakeHealthPath, [404, 405].contains(http.statusCode) {
            throw MissingRoute.wakeHealth
        }
        guard (200...299).contains(http.statusCode) else { throw PrivateRelayError.unavailable }
        return data
    }

    enum RelayService: Equatable { case standard, privateRelay, wakeOnly, unverified }

    /// A shared HTTPS origin can serve the ordinary Relay at /healthz and
    /// the developer's wake service at /v1/wake/*. Never probe with tokens.
    func relayService(_ origin: String) async -> RelayService {
        guard !RelayEgressGate.shared.isBlocked,
              let data = try? await request(origin, "/healthz", timeout: 5),
              let identity = try? JSONDecoder().decode(ServiceIdentity.self, from: data)
        else { return .unverified }
        if identity.service == "airsim-wake" { return .wakeOnly }
        guard identity.service == "airsim-push-relay" else { return .unverified }
        if identity.capabilities?["private_relay"] == 1 { return .privateRelay }
        return identity.ok ? .standard : .unverified
    }

    func health(_ origin: String, bundle: String? = nil) async throws -> Health {
        let data = try await request(origin, "/healthz")
        guard let health = try? JSONDecoder().decode(Health.self, from: data), health.ok,
              health.service == "airsim-push-relay", health.origin == origin,
              health.capabilities["private_relay"] == 1, health.capabilities["e2e_sms"] == 1,
              health.capabilities["agent_command_routing"] == 1 else { throw PrivateRelayError.wrongServer }
        if let bundle, let allowed = health.private_bundle_id, allowed != bundle { throw PrivateRelayError.wrongBundle }
        return health
    }

    func register(_ profile: PrivateRelayProfile, bundle: String, environment: String, invite: String? = nil) async throws {
        var body: [String: Any] = profile.identity
        body["bundle_id"] = bundle
        body["environment"] = environment
        body["relay_mode"] = "private_v1"
        body["media_transport"] = "legacy_pcm"
        body["force_legacy_pcm"] = true
        body["app_media_capabilities"] = ["legacy_pcm"]
        body["live_activity_presentation"] = "agent_status"
        body["invite"] = invite
        let data = try await request(profile.origin, invite == nil ? "/v1/devices/register" : "/v1/private/claim", body: body)
        guard let response = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              response["registered"] as? Bool == true else { throw PrivateRelayError.wrongServer }
    }

    func poll(_ profile: PrivateRelayProfile, ack: [String], retry: [String] = [], wait: Int = 20_000) async throws -> Events {
        var body: [String: Any] = profile.identity
        body["ack"] = ack
        if !retry.isEmpty { body["retry_later"] = retry }
        body["wait_ms"] = wait
        let data = try await request(profile.origin, "/v1/private/events", body: body, timeout: 28)
        let events = try JSONDecoder().decode(Events.self, from: data)
        guard events.events.count <= 20 else { throw PrivateRelayError.wrongServer }
        return events
    }

    func setWake(_ profile: PrivateRelayProfile, grant: PrivateRelayProfile.WakeGrant?) async throws {
        var body: [String: Any] = profile.identity
        body["enabled"] = grant != nil
        if let grant {
            body["route"] = grant.route
            body["ticket"] = grant.ticket
            body["gateway"] = grant.gateway
        }
        let data = try await request(profile.origin, "/v1/private/wake", body: body)
        guard let response = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              response["enabled"] as? Bool == (grant != nil) else { throw PrivateRelayError.wakeUnavailable }
    }

    static func trustedGateway(pinned: String?, advertised: String, origin: String) throws -> String {
        guard let pinned, PrivateRelayFormat.origin(pinned) == pinned else { throw PrivateRelayError.wakeUnavailable }
        guard pinned != origin else { throw PrivateRelayError.gatewayConflict }
        guard pinned == advertised else { throw PrivateRelayError.gatewayMismatch }
        return pinned
    }

    enum GatewayCheck: Equatable {
        case missing, relayUnavailable, notAdvertised, mismatch, unavailable, reachable
    }

    enum WakeHealth: Equatable, Sendable {
        case unconfigured, blocked, timedOut, unavailable, wrongService, reachable

        var detail: String {
            switch self {
            case .unconfigured: return "未配置唤醒网关"
            case .blocked: return "纯本地模式已阻止联网"
            case .timedOut: return "唤醒检查超时，暂时无法确认网关状态。请稍后重试。"
            case .unavailable: return "网关不可达或服务未就绪，请核对网络、地址和服务状态"
            case .wrongService: return "此地址未提供唤醒服务，请核对网关配置"
            case .reachable: return "唤醒网关可达 · airsim-wake"
            }
        }
    }

    /// Anonymous, user-initiated check of the locally chosen gateway. Works
    /// before pairing and independently of the Relay or device token state.
    func wakeHealth(pinned: String?) async throws -> WakeHealth {
        guard let pinned, PrivateRelayFormat.origin(pinned) == pinned else { return .unconfigured }
        try Task.checkCancellation()
        guard !RelayEgressGate.shared.isBlocked else { return .blocked }
        do {
            let data: Data
            do {
                // The shared endpoint allows 10 s for its IP origin. Let the
                // read-only probe receive that response without retrying.
                data = try await request(pinned, Self.wakeHealthPath, timeout: 12)
            } catch MissingRoute.wakeHealth {
                // Older dedicated gateways only expose /healthz. Never retry
                // a provider outage, a redirect or a mismatched response.
                try Task.checkCancellation()
                guard !RelayEgressGate.shared.isBlocked else { return .blocked }
                data = try await request(pinned, "/healthz", timeout: 5)
            }
            try Task.checkCancellation()
            guard let status = try? JSONDecoder().decode(ServiceIdentity.self, from: data),
                  status.service == "airsim-wake" else { return .wrongService }
            return status.ok ? .reachable : .unavailable
        } catch let error as URLError where error.code == .timedOut {
            try Task.checkCancellation()
            return .timedOut
        } catch {
            try Task.checkCancellation()
            return .unavailable
        }
    }

    /// Manual connectivity diagnostics. Only the two public health endpoints
    /// are read. Never contact a gateway supplied solely by the private Relay.
    func checkGateway(pinned: String?, origin: String, bundle: String?) async throws -> GatewayCheck {
        guard let pinned, PrivateRelayFormat.origin(pinned) == pinned else { return .missing }
        guard pinned != origin else { return .mismatch }
        try Task.checkCancellation()
        guard let relay = try? await health(origin, bundle: bundle) else { return .relayUnavailable }
        try Task.checkCancellation()
        guard !relay.wake_gateway.isEmpty else { return .notAdvertised }
        guard relay.wake_gateway == pinned else { return .mismatch }
        do {
            _ = try await readyGateway(pinned: pinned, advertised: relay.wake_gateway, origin: origin)
            return .reachable
        } catch { return .unavailable }
    }

    /// Check the pinned service without identifying the phone before sending any tokens.
    func readyGateway(pinned: String?, advertised: String, origin: String) async throws -> String {
        let gateway = try Self.trustedGateway(pinned: pinned, advertised: advertised, origin: origin)
        guard try await wakeHealth(pinned: gateway) == .reachable else { throw PrivateRelayError.wakeUnavailable }
        return gateway
    }

    func enroll(_ grant: PrivateRelayProfile.WakeGrant, pinned: String?, profile: PrivateRelayProfile,
                proof: Data, voip: String, alert: String, environment: String, bundle: String) async throws {
        let gateway = try Self.trustedGateway(pinned: pinned, advertised: grant.gateway, origin: profile.origin)
        let response = try await request(gateway, "/v1/wake/enroll", body: [
            "route": grant.route, "ticket": grant.ticket, "owner": grant.owner,
            "device_token": proof.base64EncodedString(), "voip_token": voip, "alert_token": alert,
            "environment": environment, "bundle_id": bundle
        ])
        guard let result = try JSONSerialization.jsonObject(with: response) as? [String: Any],
              result["registered"] as? Bool == true else { throw PrivateRelayError.wakeUnavailable }
    }

    /// A grant is created locally only after explicit opt-in. Its original
    /// destination stays pinned even after changing the local or bundled URL.
    func revoke(_ grant: PrivateRelayRevocation) async throws {
        let gateway = grant.gateway
        guard PrivateRelayFormat.origin(gateway) == gateway, grant.discardAfter > Date(),
              PrivateRelayFormat.hex(grant.route, count: 32), PrivateRelayFormat.hex(grant.owner, count: 64)
        else { throw PrivateRelayError.wakeUnavailable }
        let response = try await request(gateway, "/v1/wake/revoke", body: ["route": grant.route, "owner": grant.owner])
        guard let result = try JSONSerialization.jsonObject(with: response) as? [String: Any],
              result["revoked"] as? Bool == true else { throw PrivateRelayError.wakeUnavailable }
    }
}
