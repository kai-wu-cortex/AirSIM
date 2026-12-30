import Foundation

/// Only the authenticated self-hosted data plane and a build-pinned wake origin are supported.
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
        let origin: String
        let wake_gateway: String
        let private_bundle_id: String?
        let capabilities: [String: Int]
    }

    struct Events: Decodable {
        let events: [PrivateRelayEnvelope]
        let wake_enabled: Bool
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
        guard (200...299).contains(http.statusCode) else { throw PrivateRelayError.unavailable }
        return data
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

    static func trustedGateway(build: String?, advertised: String, origin: String) throws -> String {
        guard let build, !build.isEmpty, build != origin, build == advertised, PrivateRelayFormat.origin(build) == build
        else { throw PrivateRelayError.wakeUnavailable }
        return build
    }

    /// Only called after an explicit opt-in or when renewing an existing grant.
    /// Check the pinned service without identifying the phone before sending any tokens.
    func readyGateway(build: String?, advertised: String, origin: String) async throws -> String {
        let gateway = try Self.trustedGateway(build: build, advertised: advertised, origin: origin)
        struct Status: Decodable { let ok: Bool; let service: String }
        let data = try await request(gateway, "/healthz", timeout: 5)
        guard let status = try? JSONDecoder().decode(Status.self, from: data),
              status.ok, status.service == "airsim-wake" else { throw PrivateRelayError.wakeUnavailable }
        return gateway
    }

    func enroll(_ grant: PrivateRelayProfile.WakeGrant, build: String?, profile: PrivateRelayProfile,
                proof: Data, voip: String, alert: String, environment: String, bundle: String) async throws {
        let gateway = try Self.trustedGateway(build: build, advertised: grant.gateway, origin: profile.origin)
        let response = try await request(gateway, "/v1/wake/enroll", body: [
            "route": grant.route, "ticket": grant.ticket, "owner": grant.owner,
            "device_token": proof.base64EncodedString(), "voip_token": voip, "alert_token": alert,
            "environment": environment, "bundle_id": bundle
        ])
        guard let result = try JSONSerialization.jsonObject(with: response) as? [String: Any],
              result["registered"] as? Bool == true else { throw PrivateRelayError.wakeUnavailable }
    }

    func revoke(_ grant: PrivateRelayProfile.WakeGrant, build: String?, profile: PrivateRelayProfile) async throws {
        guard grant.gateway != profile.origin else { throw PrivateRelayError.wakeUnavailable }
        try await revoke(PrivateRelayRevocation(grant), build: build)
    }

    func revoke(_ grant: PrivateRelayRevocation, build: String?) async throws {
        guard let gateway = build, gateway == grant.gateway, PrivateRelayFormat.origin(gateway) == gateway,
              grant.discardAfter > Date() else { throw PrivateRelayError.wakeUnavailable }
        let response = try await request(gateway, "/v1/wake/revoke", body: ["route": grant.route, "owner": grant.owner])
        guard let result = try JSONSerialization.jsonObject(with: response) as? [String: Any],
              result["revoked"] as? Bool == true else { throw PrivateRelayError.wakeUnavailable }
    }
}
