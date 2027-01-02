import CryptoKit
import Foundation
import Security

enum PrivateRelayError: LocalizedError {
    case invalidInvite, expired, wrongServer, wrongBundle, unavailable, missingAgent, wrongAgent, locked, busy, wakeUnavailable, pending
    case sameOrigin, addressMismatch, replacementUnavailable, replacementPending, replacementWakePending
    case invalidGateway, gatewayConflict, gatewayMismatch, gatewayRevocationPending
    var errorDescription: String? {
        switch self {
        case .invalidInvite: return "请扫描自建 Relay 生成的配置二维码。"
        case .expired: return "二维码已过期或已使用，请在服务器重新生成。"
        case .wrongServer: return "服务器地址或版本不匹配，请核对 HTTPS 地址。"
        case .wrongBundle: return "服务器配置的 App 标识与本机不一致。请核对 ALLOWED_BUNDLE_ID 后重试。"
        case .unavailable: return "无法连接自建 Relay，请检查网络、证书和服务器。"
        case .missingAgent: return "请先通过同一 Wi-Fi 连接已配对的新版 Android Standalone，并开启云端服务。"
        case .wrongAgent: return "安卓设备未确认配置，请检查版本、网络和通话状态。"
        case .locked: return "无法访问设备密钥，请解锁后重试。"
        case .busy: return "请在通话结束且设备同步完成后再操作。"
        case .wakeUnavailable: return "唤醒尚不可用，请确认通知权限、网关服务与 Apple 推送配置。前台收取不受影响。"
        case .invalidGateway: return "请填写唤醒网关的 HTTPS 域名或 IPv4，可带端口。不要填写路径、账号或参数。"
        case .gatewayConflict: return "请使用你部署的自建 Relay 地址，勿将它填作唤醒网关。官方唤醒由 AirSIM 开发者维护。"
        case .gatewayMismatch: return "网关地址与自建 Relay 的 WAKE_GATEWAY_URL 不一致，请核对域名和端口。"
        case .gatewayRevocationPending: return "尚未确认原唤醒通道停用，地址未更改。请恢复网络后重试。"
        case .pending: return "安卓回执未确认。请保持两台设备在同一 Wi-Fi，重试同步或撤销本次配置。"
        case .sameOrigin: return "这已经是当前的自建 Relay 地址。"
        case .addressMismatch: return "配置码和填写的服务器地址不一致，请核对域名与端口。"
        case .replacementUnavailable: return "安卓未确认更换。请确保所有关联手机已更新 Standalone、连接同一 Wi-Fi，且短信加密已就绪。"
        case .replacementWakePending: return "旧唤醒通道暂未确认关闭。新配置已保存，恢复网络后可继续更换，无需重新扫码。"
        case .replacementPending: return "部分设备尚未确认。请保持所有关联手机在同一 Wi-Fi，继续更换或退回上一个自建 Relay。"
        }
    }
}

enum PrivateRelayFormat {
    /// Normalise typed input only. Server, invite and persisted values must
    /// already be exact origins and must never choose the phone's destination.
    static func enteredOrigin(_ raw: String) -> String? {
        var host = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if host.hasPrefix("https://") { host.removeFirst(8) }
        if host.hasSuffix("/") { host.removeLast() }
        if host.hasSuffix(":443"), host.filter({ $0 == ":" }).count == 1 { host.removeLast(4) }
        return origin("https://" + host)
    }

    static func enteredGateway(_ raw: String) -> String? {
        guard let value = enteredOrigin(raw), let host = URLComponents(string: value)?.host,
              host.contains("."), !host.hasSuffix(".localhost") else { return nil }
        if host.allSatisfy({ $0.isNumber || $0 == "." }),
           let first = UInt8(host.prefix(while: { $0 != "." })),
           first == 0 || first == 127 || first >= 224 { return nil }
        return value
    }

    /// Show the host and any nonstandard port, never credentials, paths or queries.
    static func diagnosticAddress(_ raw: String) -> String? {
        guard let url = URLComponents(string: raw),
              let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = url.host, !host.isEmpty, url.user == nil, url.password == nil else { return nil }
        guard let port = url.port, port != (scheme == "https" ? 443 : 80) else { return host }
        let address = host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
        return "\(address):\(port)"
    }

    static func hex(_ value: String, count: Int) -> Bool {
        value.utf8.count == count && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    static func random(_ count: Int) throws -> String {
        var bytes = [UInt8](repeating: 0, count: count)
        guard SecRandomCopyBytes(kSecRandomDefault, count, &bytes) == errSecSuccess else { throw PrivateRelayError.locked }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    // Require the exact canonical origin printed by the server. No user info, redirects,
    // query, path, URL tricks, or non-canonical IPv4 spelling is accepted.
    static func origin(_ value: String) -> String? {
        guard value.utf8.count <= 268, value.hasPrefix("https://"),
              let parts = URLComponents(string: value), let host = parts.host, host.utf8.count <= 253,
              value == "https://" + host + (parts.port.map { ":\($0)" } ?? ""),
              parts.port.map({ (1...65535).contains($0) && $0 != 443 }) ?? true else { return nil }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        for label in labels {
            guard (1...63).contains(label.utf8.count), label.first != "-", label.last != "-",
                  label.utf8.allSatisfy({ (48...57).contains($0) || (97...122).contains($0) || $0 == 45 }) else { return nil }
        }
        if let last = labels.last, Int(last) != nil || last.hasPrefix("0x") {
            guard labels.count == 4, labels.allSatisfy({ UInt8($0).map { String($0) } == String($0) }) else { return nil }
        }
        return value
    }
}

struct PrivateRelayInvite: Equatable {
    let origin: String
    let invite: String
    let expires: Int64

    func validateDestination(_ address: String = "", replacing current: String? = nil, now: Date = Date()) throws {
        let expected = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard expected.isEmpty || expected == origin else { throw PrivateRelayError.addressMismatch }
        guard current != origin else { throw PrivateRelayError.sameOrigin }
        guard expires > Int64(now.timeIntervalSince1970 * 1000) else { throw PrivateRelayError.expired }
    }

    init(_ raw: String, now: Date = Date()) throws {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.utf8.count <= 1024, text.hasPrefix("airsim://relay/v1?"),
              let parts = URLComponents(string: text), parts.fragment == nil,
              let fields = parts.queryItems, fields.count == 3,
              let host = fields.first(where: { $0.name == "origin" })?.value,
              let origin = PrivateRelayFormat.origin(host),
              let invite = fields.first(where: { $0.name == "invite" })?.value,
              PrivateRelayFormat.hex(invite, count: 64),
              let timestamp = fields.first(where: { $0.name == "expires" })?.value,
              let expires = Int64(timestamp) else { throw PrivateRelayError.invalidInvite }
        let current = Int64(now.timeIntervalSince1970 * 1000)
        guard expires > current, expires <= current + 360_000 else { throw PrivateRelayError.expired }
        self.origin = origin
        self.invite = invite
        self.expires = expires
    }
}

struct PrivateRelayProfile: Codable, Equatable, Sendable {
    let origin: String
    let deviceID: String
    let deviceSecret: String
    var wake: WakeGrant?
    var pending = true
    // Keep a partially restored set of phones out of automatic registration,
    // including after a crash. Missing on configurations created before this flag.
    var restoring: Bool?
    // An explicitly disabled Relay keeps only its device identity in the
    // existing device-only keychain slot. It is never an inbox or push owner.
    var suspended: Bool?
    var previousSignaling: Bool?
    var agents = [String]()
    // Only the paired iPhone can re-use or restore its previous SMS keys.
    var previousKeys: [String: E2EKeyRecord] = [:]
    // Only present while switching. Keep both per-phone keys stable across lost
    // acknowledgements and restarts, independently of the original standard backup.
    struct Replacement: Codable, Equatable, Sendable {
        let origin: String
        let deviceID: String
        let deviceSecret: String
        var oldKeys: [String: Data] = [:]
        var newKeys: [String: Data] = [:]
    }
    var replacement: Replacement?
    struct WakeGrant: Codable, Equatable, Sendable {
        let gateway: String
        let route: String
        let ticket: String
        let owner: String
        var refreshedAt: Date?
        var tokenFingerprint: String?
        var retiring = false
    }

    var identity: [String: String] { ["device_id": deviceID, "device_secret": deviceSecret] }
    var wakeEnabled: Bool { wake?.retiring == false && wake?.refreshedAt != nil }
    var ready: Bool { !pending && restoring != true && suspended != true && replacement == nil }

    var identityOnly: Self {
        Self(origin: origin, deviceID: deviceID, deviceSecret: deviceSecret)
    }

    func acceptsAgent(_ id: String) -> Bool {
        ready && agents.contains(id)
    }

    func open(_ envelope: PrivateRelayEnvelope, now: Date = Date()) throws -> [AnyHashable: Any] {
        guard envelope.v == 1, envelope.exp > Int64(now.timeIntervalSince1970 * 1000),
              PrivateRelayFormat.hex(envelope.id, count: 64),
              let expected = ["call":"incoming_call", "owner":"call_owner", "sms":"incoming_sms"][envelope.kind],
              let encoded = envelope.box, encoded.utf8.count <= 32_768 else { throw PrivateRelayError.wrongServer }
        let base64 = encoded.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        guard let data = Data(base64Encoded: base64 + String(repeating: "=", count: (4 - base64.utf8.count % 4) % 4)) else {
            throw PrivateRelayError.wrongServer
        }
        let key = HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: Data(deviceSecret.utf8)),
                                        salt: Data(deviceID.utf8), info: Data("AirSIM/private-events/v1".utf8),
                                        outputByteCount: 32)
        let aad = Data("1|\(envelope.kind)|\(envelope.id)|\(envelope.exp)".utf8)
        let plaintext = try AES.GCM.open(AES.GCM.SealedBox(combined: data), using: key, authenticating: aad)
        guard let payload = try JSONSerialization.jsonObject(with: plaintext) as? [String: Any],
              payload["event"] as? String == expected, let agent = payload["agent_id"] as? String, !agent.isEmpty
        else { throw PrivateRelayError.wrongServer }
        if envelope.kind == "call" {
            guard let uuid = payload["call_uuid"] as? String, UUID(uuidString: uuid) != nil,
                  payload["media_url"] as? String == "wss" + origin.dropFirst(5) + "/v1/calls/\(uuid)/connect",
                  payload["call_secret"] is String else { throw PrivateRelayError.wrongServer }
        }
        return payload
    }
}

struct PrivateRelayEnvelope: Codable, Sendable {
    let v: Int
    let kind: String
    let id: String
    let exp: Int64
    let box: String?
}

struct PrivateRelayBox: Codable, Sendable {
    let v: Int
    let box: Data

    private static func context(_ secret: Data, reply: Bool) throws -> (SymmetricKey, Data) {
        guard secret.count >= 32 else { throw PrivateRelayError.wrongAgent }
        let label = Data(("AirSIM/private-config/v1/" + (reply ? "reply" : "request")).utf8)
        let key = HMAC<SHA256>.authenticationCode(for: label, using: SymmetricKey(data: secret))
        return (SymmetricKey(data: Data(key)), label)
    }

    static func seal(_ data: Data, secret: Data, reply: Bool = false) throws -> PrivateRelayBox {
        let (key, label) = try context(secret, reply: reply)
        guard let box = try AES.GCM.seal(data, using: key, authenticating: label).combined else { throw PrivateRelayError.locked }
        return PrivateRelayBox(v: 1, box: box)
    }

    func open(secret: Data, reply: Bool = true) throws -> [String: Any] {
        guard v == 1, box.count <= 24_576 else { throw PrivateRelayError.wrongAgent }
        let (key, label) = try Self.context(secret, reply: reply)
        let data = try AES.GCM.open(AES.GCM.SealedBox(combined: box), using: key, authenticating: label)
        guard let result = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw PrivateRelayError.wrongAgent }
        return result
    }
}

/// A pending revocation can only remove an old wake route. It never retains
/// Apple tokens, delivery tickets, the previous Relay origin or any SMS keys.
struct PrivateRelayRevocation: Codable, Equatable, Sendable {
    let gateway: String
    let route: String
    let owner: String
    let discardAfter: Date

    init(_ grant: PrivateRelayProfile.WakeGrant, now: Date = Date()) {
        gateway = grant.gateway
        route = grant.route
        owner = grant.owner
        discardAfter = now.addingTimeInterval(31 * 86_400)
    }
}

enum PrivateRelayVault {
    private static func query(_ account: String) throws -> [String: Any] {
        guard let group = KeychainE2EKeyStore.shared.accessGroup, !group.contains("$(") else { throw PrivateRelayError.locked }
        return [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "airsim.private-relay.v1",
                kSecAttrAccount as String: account, kSecAttrAccessGroup as String: group]
    }

    static func read() throws -> PrivateRelayProfile? {
        try readData("profile").map { try JSONDecoder().decode(PrivateRelayProfile.self, from: $0) }
    }

    static func save(_ profile: PrivateRelayProfile?) throws {
        try writeData(profile.map { try JSONEncoder().encode($0) }, "profile")
    }

    // A local trust choice, independent of QR codes, Relay migrations and Android.
    static func gatewayOverride() throws -> String? {
        guard let data = try readData("wake-gateway") else { return nil }
        guard let value = String(data: data, encoding: .utf8),
              PrivateRelayFormat.enteredGateway(value) == value else { throw PrivateRelayError.invalidGateway }
        return value
    }

    static func saveGatewayOverride(_ value: String?) throws {
        try writeData(value.map { Data($0.utf8) }, "wake-gateway")
    }

    static func revocations() throws -> [PrivateRelayRevocation] {
        try readData("revocations").map { try JSONDecoder().decode([PrivateRelayRevocation].self, from: $0) } ?? []
    }

    static func saveRevocations(_ entries: [PrivateRelayRevocation]) throws {
        try writeData(entries.isEmpty ? nil : JSONEncoder().encode(entries), "revocations")
    }

    private static func readData(_ account: String) throws -> Data? {
        var lookup = try query(account)
        lookup[kSecReturnData as String] = true
        var entry: CFTypeRef?
        let result = SecItemCopyMatching(lookup as CFDictionary, &entry)
        if result == errSecItemNotFound { return nil }
        guard result == errSecSuccess, let data = entry as? Data else { throw PrivateRelayError.locked }
        return data
    }

    private static func writeData(_ data: Data?, _ account: String) throws {
        var query = try query(account)
        guard let data else {
            let result = SecItemDelete(query as CFDictionary)
            guard result == errSecSuccess || result == errSecItemNotFound else { throw PrivateRelayError.locked }
            return
        }
        let result = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if result == errSecItemNotFound {
            query[kSecValueData as String] = data
            query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            guard SecItemAdd(query as CFDictionary, nil) == errSecSuccess else { throw PrivateRelayError.locked }
        } else if result != errSecSuccess { throw PrivateRelayError.locked }
    }

    static func unpack(_ info: [AnyHashable: Any]) -> [AnyHashable: Any]? {
        guard let raw = info["airsim_private"] else { return info }
        guard let profile = try? read(), profile.ready, profile.wakeEnabled,
              let data = try? JSONSerialization.data(withJSONObject: raw, options: .fragmentsAllowed),
              let event = try? JSONDecoder().decode(PrivateRelayEnvelope.self, from: data)
        else { return nil }
        guard let payload = try? profile.open(event), let agent = payload["agent_id"] as? String,
              profile.acceptsAgent(agent) else { return nil }
        return payload
    }
}
