import CryptoKit
import Foundation

/// Classifies an `incoming_sms` push against the stored E2E SMS keys (issue #24). The app decides
/// what to save from the outcome and the Notification Service Extension what to show.
enum E2ESMSPush {
    enum Outcome: Equatable {
        case notSMS
        /// A plaintext push from an agent without a key: handled exactly as before.
        case plaintext
        case decrypted(E2ESMS.Plaintext)
        /// The keychain cannot be read before the first unlock after a restart.
        case locked(encrypted: Bool)
        case undecryptable
        /// A plaintext push naming an agent whose SMS arrive encrypted: forged or replayed by
        /// whoever can send APNs pushes, so it is neither stored nor shown as an SMS.
        case unencryptedFromEncryptedAgent
    }

    struct Notification: Equatable {
        let title: String
        /// nil keeps the subtitle the push arrived with.
        var subtitle: String? = nil
        let body: String
        /// nil keeps the thread the push arrived with.
        let threadIdentifier: String?
    }

    static func open(_ userInfo: [AnyHashable: Any], store: any E2EKeyStoring) -> Outcome {
        guard userInfo["event"] as? String == "incoming_sms" else { return .notSMS }
        let agentID = nonEmpty(userInfo["agent_id"])
        guard userInfo.keys.contains("e2e") else {
            guard let agentID else { return .plaintext }
            do {
                return try store.record(agentID: agentID) == nil ? .plaintext : .unencryptedFromEncryptedAgent
            } catch E2EKeyStoreError.locked {
                return .locked(encrypted: false)
            } catch E2EKeyStoreError.unconfigured {
                return .plaintext
            } catch {
                // A corrupt/unreadable key is not proof that encryption was never enabled.
                return .undecryptable
            }
        }
        // No key can open these, locked keychain or not.
        guard let agentID, let deliveryID = nonEmpty(userInfo["delivery_id"]),
              let envelope = E2ESMS.Envelope(userInfo["e2e"]) else { return .undecryptable }
        let records: [E2EKeyRecord]
        do {
            records = try store.decryptionRecords(agentID: agentID)
        } catch E2EKeyStoreError.locked {
            return .locked(encrypted: true)
        } catch {
            return .undecryptable
        }
        for record in records {
            if let sms = try? E2ESMS.open(envelope, key: SymmetricKey(data: record.key), deviceID: record.deviceID,
                                         agentID: agentID, deliveryID: deliveryID) { return .decrypted(sms) }
        }
        return .undecryptable
    }

    static func notification(for outcome: Outcome) -> Notification? {
        switch outcome {
        case .decrypted(let sms):
            let sender = displaySender(sms.sender)
            return Notification(title: sender, subtitle: simSlot(sms.simSlot).map { "接收于 \($0)" } ?? "SIM 未知",
                                body: sms.content, threadIdentifier: thread(for: sender))
        case .undecryptable:
            return Notification(title: "AirSIM", body: "这条加密短信暂时无法解密。请更新两端后，在同一 Wi-Fi 下重新配对，并关闭「仅本次配对不写入云端」。",
                                threadIdentifier: nil)
        case .locked(encrypted: true):
            return Notification(title: "AirSIM", body: "解锁 iPhone 后，在 AirSIM 中查看这条短信", threadIdentifier: nil)
        case .unencryptedFromEncryptedAgent:
            return Notification(title: "AirSIM", body: "收到一条未加密的短信推送，已忽略", threadIdentifier: nil)
        case .notSMS, .plaintext, .locked(encrypted: false):
            return nil
        }
    }

    /// The Relay's sender rule for plaintext pushes.
    static func displaySender(_ sender: String) -> String {
        nonEmpty(sender) ?? "未知号码"
    }

    /// The Relay's SIM slot rule for plaintext pushes: "SIM 1"…"SIM 99", otherwise unknown.
    static func simSlot(_ value: String?) -> String? {
        guard let slot = nonEmpty(value),
              slot.range(of: #"^SIM [1-9][0-9]?$"#, options: .regularExpression) != nil else { return nil }
        return slot
    }

    /// The Relay's thread rule for plaintext pushes ("airsim-sms-<sender>", at most 64 UTF-16
    /// units), so decrypted and plaintext SMS from one sender share a thread.
    private static func thread(for sender: String) -> String {
        var thread = String.UnicodeScalarView()
        var units = 0
        for scalar in "airsim-sms-\(sender)".unicodeScalars {
            units += scalar.utf16.count
            guard units <= 64 else { break }
            thread.append(scalar)
        }
        return String(thread)
    }

    private static func nonEmpty(_ value: Any?) -> String? {
        guard let text = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty else { return nil }
        return text
    }
}

/// Shared by the app and Notification Service Extension. Do not deduplicate by
/// sender/body: two real messages can contain identical text or verification codes.
enum SMSNotificationIdentity {
    static func matches(_ info: [AnyHashable: Any], other: [AnyHashable: Any], identifier: String) -> Bool {
        guard info["event"] as? String == "incoming_sms",
              let delivery = info["delivery_id"] as? String, !delivery.isEmpty else { return false }
        let agent = info["agent_id"] as? String ?? ""
        let raw = "\(agent)\u{0}\(delivery)"
        let hash = SHA256.hash(data: Data(raw.utf8)).map { String(format: "%02x", $0) }.joined()
        // Also recognizes local notifications already delivered by older builds.
        if identifier == "airsim.sms.\(hash.prefix(40))" { return true }
        guard other["event"] as? String == "incoming_sms",
              other["delivery_id"] as? String == delivery else { return false }
        let otherAgent = other["agent_id"] as? String ?? ""
        return agent == otherAgent || agent.isEmpty || otherAgent.isEmpty
    }
}
