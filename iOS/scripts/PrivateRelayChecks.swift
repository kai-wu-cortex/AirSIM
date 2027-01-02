import Foundation

@main
struct PrivateRelayChecks {
    struct Vector: Decodable {
        let request: PrivateRelayBox
        let reply: PrivateRelayBox
        let event: PrivateRelayEnvelope
        let secret: Data
        let device_id, device_secret, request_id, agent_id: String
    }

    static func rejects(_ op: () throws -> Void) {
        do { try op(); fatalError("Invalid input accepted") } catch {}
    }

    static func checkSharedGateway() async throws {
        let origin = "https://192.0.2.10"
        func mock(_ wakeStatus: Int, _ service: String = "airsim-push-relay",
                  privateRelay: Bool = false, expectFallback: Bool = false) -> PrivateRelayClient {
            PrivateRelayClient { request in
                let url = request.url!
                precondition(request.httpMethod == "GET" && request.httpBody == nil && !request.httpShouldHandleCookies)
                precondition(request.value(forHTTPHeaderField: "Authorization") == nil && url.query == nil)
                let wake = url.path == "/v1/wake/healthz"
                precondition(url.absoluteString == origin + (wake ? "/v1/wake/healthz" : "/healthz"))
                precondition(request.timeoutInterval == (wake ? 12 : 5))
                if !wake { precondition(expectFallback || wakeStatus == 200) }
                let code = wake ? wakeStatus : 200
                let name = wake && code == 200 ? "airsim-wake" : service
                let response: [String: Any] = ["ok": code == 200, "service": name,
                    "capabilities": privateRelay ? ["private_relay": 1] : [:]]
                return (try JSONSerialization.data(withJSONObject: response),
                        HTTPURLResponse(url: url, statusCode: code, httpVersion: nil, headerFields: nil)!)
            }
        }
        let shared = mock(200)
        let ordinary = await shared.relayService(origin)
        let wake = try await shared.wakeHealth(pinned: origin)
        precondition(ordinary == .standard && wake == .reachable)
        let dedicated = await mock(200, "airsim-wake").relayService(origin)
        let qr = await mock(200, privateRelay: true).relayService(origin)
        precondition(dedicated == .wakeOnly && qr == .privateRelay)
        for code in [404, 405] {
            let legacy = try await mock(code, "airsim-wake", expectFallback: true).wakeHealth(pinned: origin)
            let relayOnly = try await mock(code, expectFallback: true).wakeHealth(pinned: origin)
            precondition(legacy == .reachable && relayOnly == .wrongService)
        }
        for code in [302, 403, 429, 500, 503] {
            let outage = try await mock(code, "airsim-wake").wakeHealth(pinned: origin)
            precondition(outage == .unavailable)
        }
        let slow = PrivateRelayClient { request in
            precondition(request.url?.absoluteString == origin + "/v1/wake/healthz")
            precondition(request.httpMethod == "GET" && request.timeoutInterval == 12)
            throw URLError(.timedOut)
        }
        let timeout = try await slow.wakeHealth(pinned: origin)
        precondition(timeout == .timedOut && timeout.detail.contains("超时"))
        print("Shared origin checks passed: ordinary Relay, private QR, wake namespace, legacy fallback, timeout, outage")
    }

    static func main() async throws {
        try await checkSharedGateway()
        // The clipboard template must work before pairing and contain only public examples.
        let bundle = "org.example.airsim"
        let prompt = PrivateRelayDeploymentPrompt.make(bundleID: bundle)!
        for fragment in ["直接部署", "--branch v0.9.14 https://github.com/kai-wu-cortex/AirSIM",
                         "push-relay-worker/self-hosted", "PRIVATE-RELAY.md", "Docker Engine", "Compose v2",
                         "ALLOWED_BUNDLE_ID=org.example.airsim ./start.sh \"$HOST\" >/dev/null",
                         "./start.sh --external", "./start.sh status", "/healthz", "WSS", "private_bundle_id",
                         "private_relay", "agent_command_routing", "wake_gateway", "./start.sh pair", "5 分钟",
                         "默认不配置官方唤醒", "生产", "持久卷", "匹配且健康就复用", "未实测项", "私密终端",
                         "设置 → 设备 → 云端 Relay → 使用自建 Relay → 服务器配置", "更换自建 Relay", "非交互", "私钥"] {
            precondition(prompt.contains(fragment), "Missing deployment step: " + fragment)
        }
        for forbidden in ["airsim://", "device_secret", "Bearer ", "BEGIN PRIVATE KEY",
                          "down -v", "docker system prune", ":18443", ":18444", "https://wake.example"] {
            precondition(!prompt.contains(forbidden), "Unsafe deployment template")
        }
        precondition(prompt.count < 1100, "Too long: \(prompt.count)")
        let custom = PrivateRelayDeploymentPrompt.make(bundleID: bundle, address: " https://Relay.example:443/ ")!
        precondition(custom.contains("./start.sh relay.example >/dev/null") && !custom.contains("$HOST"))
        let withWake = PrivateRelayDeploymentPrompt.make(bundleID: bundle, address: "relay.example:8443",
                                                         gateway: "https://wake.example", includeGateway: true)!
        precondition(withWake.contains("./start.sh --external relay.example:8443 https://wake.example >/dev/null"))
        let pin = PrivateRelayFormat.enteredGateway("  HTTPS://Custom.Example:9443/ \n")
        precondition(pin == "https://custom.example:9443")
        precondition(PrivateRelayFormat.diagnosticAddress("https://192.0.2.15:18443") == "192.0.2.15:18443")
        precondition(PrivateRelayFormat.diagnosticAddress("https://192.0.2.15:18444") == "192.0.2.15:18444")
        precondition(PrivateRelayFormat.diagnosticAddress("https://wake.example/api?key=secret") == "wake.example")
        precondition(PrivateRelayFormat.diagnosticAddress("https://wake.example:443/") == "wake.example")
        precondition(PrivateRelayFormat.diagnosticAddress("https://192.0.2.15:443") == "192.0.2.15")
        precondition(PrivateRelayFormat.diagnosticAddress("https://[2001:db8::1]:9443") == "[2001:db8::1]:9443")
        precondition(PrivateRelayFormat.diagnosticAddress("http://relay.example:80") == "relay.example")
        precondition(PrivateRelayFormat.diagnosticAddress("http://relay.example:443") == "relay.example:443")
        precondition(PrivateRelayFormat.diagnosticAddress("https://user:pass@wake.example") == nil)
        precondition(PrivateRelayFormat.diagnosticAddress("") == nil)
        precondition(PrivateRelayFormat.enteredGateway("Wake.Example:443/") == "https://wake.example")
        precondition(PrivateRelayFormat.enteredGateway("192.0.2.10:8443") == "https://192.0.2.10:8443")
        for bad in ["", "http://wake.example", "https://localhost", "127.0.0.1", "0.0.0.0", "127.1",
                    "https://user:pass@wake.example", "https://wake.example:65536", "https://wake.example:0",
                    "https://wake.example/healthz", "https://wake.example?token=x", "https://wake.example#x",
                    "wake.example:44:443", "wake.example;echo", "wake.example\ncommand", "wake.example%2ftest"] {
            precondition(PrivateRelayFormat.enteredGateway(bad) == nil, bad)
        }
        let withCustom = PrivateRelayDeploymentPrompt.make(bundleID: bundle, address: "relay.example",
                                                            gateway: pin, includeGateway: true)!
        precondition(withCustom.contains("./start.sh relay.example https://custom.example:9443 >/dev/null"))
        precondition(withCustom.contains("WAKE_GATEWAY_URL") && withCustom.contains("airsim-wake"))
        precondition(withCustom.contains("/v1/wake/healthz") && withCustom.contains("404 或 405"))
        precondition(!withCustom.contains("https://wake.example"))
        precondition(PrivateRelayDeploymentPrompt.make(bundleID: bundle, address: "relay.example", gateway: pin) == custom)
        precondition(PrivateRelayDeploymentPrompt.make(bundleID: bundle, address: "CUSTOM.example:9443/",
                                                      gateway: pin, includeGateway: true) == nil)
        for bad in ["https://", "127.0.0.1", "10.1.2.3", "192.168.1.2", "host", "http://test.example",
                    "0.0.0.0", "224.0.0.1", "255.255.255.255", "nas.local", "agent.localhost",
                    "test.example/?a=b", "host.example:80:443", "host.example:0", "relay.example/path",
                    "user:pass@relay.example", "test.example\nnew line", "test.example; echo", "$(test).example"] {
            precondition(PrivateRelayDeploymentPrompt.make(bundleID: bundle, address: bad) == nil)
        }
        for bad in [nil, "", "x.y\n", "app.abc && run", "x.y;"] as [String?] {
            precondition(PrivateRelayDeploymentPrompt.make(bundleID: bad) == nil)
        }
        precondition(PrivateRelayDeploymentPrompt.make(bundleID: bundle, address: "relay.example",
                                                       gateway: "https://relay.example") == nil)
        precondition(PrivateRelayDeploymentPrompt.make(bundleID: bundle, gateway: "https://wake.example") == prompt)
        precondition(PrivateRelayDeploymentPrompt.make(bundleID: bundle, includeGateway: true) == nil)
        precondition(PrivateRelayDeploymentPrompt.make(bundleID: bundle, gateway: "https://wake.example/x", includeGateway: true) == nil)
        if CommandLine.arguments.count == 3 {
            let output = URL(fileURLWithPath: CommandLine.arguments[2])
            try JSONEncoder().encode([prompt, custom, withWake, withCustom]).write(to: output)
            let standard = PrivateRelayDeploymentPrompt.make(bundleID: "com.eric3u.airsim")!
            try (standard + "\n").write(to: output.deletingLastPathComponent().appendingPathComponent("DEPLOY-PROMPT.txt"),
                                       atomically: true, encoding: .utf8)
        }
        print("Private Relay deployment prompt passed: automatic host, explicit host, optional gateway, safe input")
        let data = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))
        let v = try JSONDecoder().decode(Vector.self, from: data)
        let id = String(repeating: "a", count: 64)
        let origin = "https://relay.example:8443"
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let uri = "airsim://relay/v1?origin=https%3A%2F%2Frelay.example%3A8443&invite=\(id)&expires=1800000299999"
        let qr = try PrivateRelayInvite(uri, now: now)
        precondition(qr.origin == origin && qr.invite == id)
        try qr.validateDestination("  \(origin)\n", replacing: "https://old.example", now: now)
        rejects { try qr.validateDestination("https://relay.example", now: now) }
        rejects { try qr.validateDestination(replacing: origin, now: now) }
        rejects { try qr.validateDestination(now: now.addingTimeInterval(300)) }
        for bad in [uri + "&wake=https://wrong.invalid", uri + "&invite=\(id)", uri + "#x",
                    uri.replacingOccurrences(of: "https", with: "http"),
                    uri.replacingOccurrences(of: "8443", with: "8443%2Fadmin"),
                    uri.replacingOccurrences(of: id, with: "123"), uri.replacingOccurrences(of: "relay/v1", with: "evil/v1")] {
            rejects { _ = try PrivateRelayInvite(bad, now: now) }
        }
        rejects { _ = try PrivateRelayInvite(uri, now: now.addingTimeInterval(301)) }
        for value in ["https://127.1","https://0x7f000001","https://a.invalid?","https://a.invalid:0","https://a.invalid:65536",
                      "https://name@host","https://a.invalid.","https://abc#foo","https://a.invalid/a","https://abc:443"] {
            precondition(PrivateRelayFormat.origin(value) == nil, value)
        }
        precondition(PrivateRelayFormat.origin("https://192.0.2.10") != nil)
        let request = try v.request.open(secret: v.secret, reply: false)
        let reply = try v.reply.open(secret: v.secret)
        precondition(request["request_id"] as? String == v.request_id && reply["agent_id"] as? String == v.agent_id)
        rejects { _ = try v.reply.open(secret: v.secret, reply: false) }
        rejects { _ = try v.request.open(secret: Data(repeating: 8, count: 32), reply: false) }
        let box = try PrivateRelayBox.seal(JSONSerialization.data(withJSONObject: request), secret: v.secret)
        let opened = try box.open(secret: v.secret, reply: false)
        precondition(opened["op"] as? String == "probe")
        let p = PrivateRelayProfile(origin: origin, deviceID: v.device_id, deviceSecret: v.device_secret)
        precondition(p.pending && !p.wakeEnabled)
        let payload = try p.open(v.event, now: now)
        precondition(payload["event"] as? String == "incoming_sms" && payload["agent_id"] as? String == v.agent_id)
        rejects { _ = try p.open(v.event, now: Date(timeIntervalSince1970: 1_924_992_001)) }
        rejects { _ = try p.open(PrivateRelayEnvelope(v: 1, kind: "call", id: v.event.id, exp: v.event.exp, box: v.event.box), now: now) }
        let other = PrivateRelayProfile(origin: origin, deviceID: String(repeating: "1",count:32), deviceSecret: v.device_secret)
        rejects { _ = try other.open(v.event, now: now) }
        let trusted = "https://wake.example"
        rejects { _ = try PrivateRelayClient.trustedGateway(pinned: nil, advertised: trusted, origin: origin) }
        rejects { _ = try PrivateRelayClient.trustedGateway(pinned: trusted, advertised: origin, origin: origin) }
        let actual = try PrivateRelayClient.trustedGateway(pinned: trusted, advertised: trusted, origin: origin)
        precondition(actual == trusted)
        var registration = AgentPushRegistration(cloudModeEnabled: true, deviceID: p.deviceID, deviceSecret: p.deviceSecret,
            token: "forbidden", alertToken: "forbidden", watchVoIPToken: "forbidden", watchBundleID: "forbidden",
            liveActivityPushToStartToken: "forbidden", bundleID: "com.example.airsim", environment: "sandbox", relayURL: origin)
        let normal = try JSONEncoder().encode(registration)
        precondition(String(decoding: normal, as: UTF8.self).contains("voip_token"))
        registration.privateRelay = true
        let android = String(decoding: try JSONEncoder().encode(registration), as: UTF8.self)
        precondition(android.contains("private_v1") && !android.contains("forbidden"))
        let client = PrivateRelayClient { request in
            let url = request.url!
            precondition(url.absoluteString.hasPrefix(origin + "/"))
            let body = try JSONSerialization.jsonObject(with: request.httpBody ?? Data("{}".utf8)) as! [String: Any]
            precondition(body["alert_token"] == nil && body["relay_url"] == nil && body["voip_token"] == nil)
            let response: [String: Any]
            switch url.path {
            case "/healthz":
                response = ["ok":true, "service":"airsim-push-relay", "origin":origin, "wake_gateway":"",
                    "private_bundle_id":"com.example.airsim",
                    "capabilities":["private_relay":1,"agent_command_routing":1,"e2e_sms":1]]
            case "/v1/private/claim":
                precondition(body["invite"] as? String == id && body["relay_mode"] as? String == "private_v1")
                response = ["registered":true]
            case "/v1/private/events":
                precondition(body["wait_ms"] as? Int == 20_000 && body["ack"] as? [String] == [id])
                response = ["events":[], "wake_enabled":false]
            case "/v1/private/wake":
                precondition(body["owner"] == nil && body["ticket"] == nil)
                response = ["enabled":false]
            default: fatalError("unexpected route")
            }
            return (try JSONSerialization.data(withJSONObject: response), HTTPURLResponse(url: url, statusCode: 200,
                httpVersion: nil, headerFields: nil)!)
        }
        _ = try await client.health(origin)
        do { _ = try await client.health(origin,bundle:"wrong.app"); fatalError("wrong bundle accepted") }
        catch PrivateRelayError.wrongBundle {}
        try await client.register(p, bundle: registration.bundleID, environment: "sandbox", invite: id)
        _ = try await client.poll(p, ack: [id])
        try await client.setWake(p, grant: nil)

        let grant = PrivateRelayProfile.WakeGrant(gateway: trusted, route: String(repeating:"b",count:32),
                    ticket: String(repeating:"c",count:64), owner: String(repeating:"d",count:64))
        var stored = p
        stored.agents = ["agent"]
        precondition(!stored.acceptsAgent("agent"))
        stored.pending = false
        precondition(stored.acceptsAgent("agent") && !stored.acceptsAgent("stranger"))
        stored.wake = grant
        precondition(!stored.wakeEnabled)
        stored.wake?.refreshedAt = now
        precondition(stored.wakeEnabled)
        stored.wake?.retiring = true
        precondition(!stored.wakeEnabled)
        let tokens = ["voip_token":"phone-only","alert_token":"alert-only"]
        let wakeClient = PrivateRelayClient { req in
            let url = req.url!
            let body = try JSONSerialization.jsonObject(with: req.httpBody!) as! [String:Any]
            let result: [String:Bool]
            switch url.path {
            case "/v1/wake/enroll", "/v1/wake/revoke":
                precondition(url.absoluteString == trusted + url.path)
                precondition(body["device_secret"] == nil && body["device_id"] == nil && body["relay_url"] == nil)
                precondition(body["owner"] as? String == grant.owner && body["route"] as? String == grant.route)
                if url.path.hasSuffix("enroll") {
                    for (key, value) in tokens { precondition(body[key] as? String == value) }
                    result = ["registered":true]
                } else {
                    precondition(Set(body.keys) == ["route","owner"])
                    result = ["revoked":true]
                }
            case "/v1/private/wake":
                precondition(url.absoluteString == origin + url.path)
                precondition(Set(body.keys) == ["enabled","device_id","device_secret","route","ticket","gateway"])
                precondition(body["ticket"] as? String == grant.ticket)
                result = ["enabled":true]
            default: fatalError("unexpected route")
            }
            return (try JSONSerialization.data(withJSONObject: result), HTTPURLResponse(url:url,statusCode:200,
                    httpVersion:nil,headerFields:nil)!)
        }
        for pin in [nil,"https://changed.example",origin] {
            do {
                try await wakeClient.enroll(grant, pinned: pin, profile: p, proof: Data(), voip:"", alert:"",
                                            environment:"sandbox", bundle:"com.example.test")
                fatalError("pin mismatch accepted")
            } catch PrivateRelayError.wakeUnavailable where pin == nil {
            } catch PrivateRelayError.gatewayMismatch where pin == "https://changed.example" {
            } catch PrivateRelayError.gatewayConflict where pin == origin {}
        }
        try await wakeClient.enroll(grant, pinned: trusted, profile: p, proof: Data(repeating:8,count:96),
                voip:tokens["voip_token"]!, alert:tokens["alert_token"]!, environment:"sandbox", bundle:"com.example.test")
        try await wakeClient.setWake(p, grant: grant)
        try await wakeClient.revoke(PrivateRelayRevocation(grant))

        let rejected = PrivateRelayClient { req in
            (Data(), HTTPURLResponse(url: URL(string: trusted + req.url!.path)!,statusCode:200,
                                     httpVersion:nil,headerFields:nil)!)
        }
        do { _ = try await rejected.request(origin, "/healthz"); fatalError("cross-origin reply accepted") }
        catch PrivateRelayError.wrongServer {}

        let started = AsyncStream.makeStream(of: Bool.self)
        let gate = RelayEgressGate(blocked:false) { _ in
            started.continuation.yield(true)
            try await Task.sleep(nanoseconds: 5_000_000_000)
            fatalError("long poll not canceled")
        }
        let polling = Task { try await gate.poll(URLRequest(url:URL(string:origin)!)) }
        for await _ in started.stream { break }
        polling.cancel()
        do { _ = try await polling.value; fatalError("cancel returned success") } catch is CancellationError {}
        let drained = await gate.disableAndDrain(timeoutNanoseconds: 250_000_000)
        precondition(drained)
        print("PrivateRelayChecks passed: QR, origin, AES-GCM, expiry, agent admission, wake opt-in / isolation / revoke, HTTP, long-poll cancellation")
    }
}
