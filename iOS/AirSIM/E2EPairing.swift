import CryptoKit
import Foundation

/// When a pairing creates an end-to-end encrypted SMS key (issue #24).
enum E2EPairingPolicy {
    /// Only a cloud pairing whose Relay forwards encrypted SMS, and whose keychain group the
    /// Notification Service Extension can read, gets a key. The Android must also advertise
    /// support before the key goes into the claim.
    static func offer(localOnly: Bool, relaySupports: Bool, keychainReady: Bool) -> Bool {
        !localOnly && relaySupports && keychainReady
    }

    /// Android keeps one key per (iPhone, Relay) and sends plaintext through a Relay it has no key
    /// for. A key kept here would refuse that plaintext as forged, so a Relay change drops the keys
    /// until a pairing through the new Relay sends a fresh one.
    static func relayChanged(from old: String, to new: String, store: any E2EKeyStoring) {
        guard canonicalRelay(old) != canonicalRelay(new) else { return }
        store.removeAll()
    }
    private static func canonicalRelay(_ value: String) -> String {
        guard var url = URLComponents(string: value.trimmingCharacters(in: .whitespacesAndNewlines)) else { return value }
        url.scheme = url.scheme?.lowercased()
        url.host = url.host?.lowercased()
        if url.scheme == "https", url.port == 443 { url.port = nil }
        while url.path.hasSuffix("/") { url.path.removeLast() }
        return url.string ?? value
    }

}

/// Key changes require Android identity proof: either its authenticated registration
/// acknowledgement, or (for legacy peers) the existing signed route/health proof.
enum E2EPairingKeyChange: Equatable, Sendable {
    case save(E2EKeyRecord)
    case remove

    /// nil for a local-only pairing, which leaves the cloud key alone. Android replaces its key on
    /// every cloud pairing and deletes it when a cloud pairing carries none, so the iPhone does too.
    static func after(localOnly: Bool, sentKey: SymmetricKey?, deviceID: String) -> E2EPairingKeyChange? {
        guard !localOnly else { return nil }
        guard let sentKey else { return .remove }
        return .save(E2EKeyRecord(key: sentKey.withUnsafeBytes { Data($0) }, deviceID: deviceID))
    }

    /// The pairing result names a committed change: the key that was sent is the one stored, or a
    /// cloud pairing without a key removed the one this Android had (never silently).
    func resultSuffix(agentID: String, hadKey: Bool, store: any E2EKeyStoring = KeychainE2EKeyStore.shared) -> String {
        let stored = try? store.record(agentID: agentID)
        switch self {
        case .save(let record): return stored == record ? "，云端短信已加密" : ""
        case .remove: return hadKey && stored == nil ? "，云端短信加密已关闭" : ""
        }
    }

    /// Legacy peers keep the key pending until signed health succeeds. Updated peers
    /// acknowledge the registration independently of call/PCM readiness.
    static func waitingMessage(keySent: Bool, keyCommitted: Bool = false) -> String {
        "加密配对已写入安卓，正在等待通话网关身份验证；暂未建立可用路由。"
            + (keySent ? (keyCommitted ? "短信密钥已确认并保存，通话网关尚未就绪不影响云端短信解密。"
                : "短信钥匙会在验证通过后保存，期间请保持 AirSIM 打开。") : "")
    }
}

/// A `capabilities` object from `/pair/v1/info` or the Relay's `/healthz`. Values that are not
/// integers are ignored, and an unexpected shape never fails the response that carries it.
struct CapabilityFlags: Decodable, Equatable {
    let values: [String: Int]

    var e2eSMS: Bool { values["e2e_sms"] == 1 }

    init(from decoder: Decoder) throws {
        guard let container = try? decoder.container(keyedBy: Key.self) else {
            values = [:]
            return
        }
        var values: [String: Int] = [:]
        for key in container.allKeys {
            if let value = try? container.decode(Int.self, forKey: key) { values[key.stringValue] = value }
        }
        self.values = values
    }

    private struct Key: CodingKey {
        let stringValue: String
        var intValue: Int? { nil }
        init(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }
}

/// The reply confirms the exact sealed registration independently of control/PCM readiness.
/// This cannot grant a working call route; only its existing route proof/health check can.
enum E2EPairingAcknowledgement {
    static func confirm(_ proof: String, secret: Data, sessionID: String, clientKey: String,
                        agentID: String, registration: Data, change: E2EPairingKeyChange?,
                        store: any E2EKeyStoring = KeychainE2EKeyStore.shared) throws -> Bool {
        guard verify(proof, secret: secret, sessionID: sessionID, clientKey: clientKey,
                     agentID: agentID, registration: registration) else { return false }
        // This confirms SMS registration only, never a working control/PCM route.
        switch change {
        case .save(let record): try store.save(record, agentID: agentID)
        case .remove: store.remove(agentID: agentID)
        case nil: break
        }
        return true
    }

    static func verify(_ proof: String, secret: Data, sessionID: String, clientKey: String,
                       agentID: String, registration: Data) -> Bool {
        guard secret.count == 32, !sessionID.isEmpty, !clientKey.isEmpty, !agentID.isEmpty,
              let signature = E2ESMS.data(base64URL: proof) else { return false }
        let digest = SHA256.hash(data: registration).map { String(format: "%02x", $0) }.joined()
        let canonical = "AIRSIM-PAIR-ACK1\n\(sessionID)\n\(clientKey)\n\(agentID)\n\(digest)"
        return HMAC<SHA256>.isValidAuthenticationCode(signature, authenticating: Data(canonical.utf8),
                                                     using: SymmetricKey(data: secret))
    }
}
