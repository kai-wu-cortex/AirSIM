import CryptoKit
import Foundation

/// Classifies an `incoming_sms` push against the stored E2E SMS keys (issue #24). The app decides
/// what to save from the outcome and the Notification Service Extension what to show.
enum E2ESMSPush {
    /// Presentation hint only. Never use it to accept content or identify a delivery.
    static let deferredPreviewKey = "airsim_sms_preview_deferred"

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

        var readable: Bool {
            switch self {
            case .decrypted, .plaintext: return true
            default: return false
            }
        }
    }

    struct Notification: Equatable {
        let title: String
        /// nil clears the subtitle on a failed preview.
        var subtitle: String? = nil
        let body: String
        /// nil keeps the thread the push arrived with.
        let threadIdentifier: String?
    }

    static func open(_ userInfo: [AnyHashable: Any], store: any E2EKeyStoring) -> Outcome {
        var retry = false
        return open(userInfo, store: store, retry: &retry)
    }

    /// A push can race a Keychain update by the host app. Give the extension one
    /// bounded, local retry. Never wait for a network path or retry invalid data.
    static func openForNotification(_ userInfo: [AnyHashable: Any], store: any E2EKeyStoring,
                                    completion: @escaping (Outcome) -> Void) {
        var retry = false
        let first = open(userInfo, store: store, retry: &retry)
        guard retry else { return completion(first) }
        let retryOnce = DispatchWorkItem { completion(open(userInfo, store: store)) }
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 0.35, execute: retryOnce)
    }

    private static func open(_ userInfo: [AnyHashable: Any], store: any E2EKeyStoring,
                             retry: inout Bool) -> Outcome {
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
            retry = true
            return .locked(encrypted: true)
        } catch E2EKeyStoreError.unavailable {
            retry = true
            return .undecryptable
        } catch {
            return .undecryptable
        }
        retry = true
        for record in records {
            do {
                let sms = try E2ESMS.open(envelope, key: SymmetricKey(data: record.key), deviceID: record.deviceID,
                                          agentID: agentID, deliveryID: deliveryID)
                retry = false
                return .decrypted(sms)
            } catch E2ESMS.Failure.keyMismatch {
                continue
            } catch {
                // A matching key with invalid authentication is not a Keychain race.
                retry = false
            }
        }
        return .undecryptable
    }

    static func notification(for outcome: Outcome) -> Notification? {
        switch outcome {
        case .decrypted(let sms):
            let sender = displaySender(sms.sender)
            return Notification(title: sender, subtitle: simSlot(sms.simSlot).map { "接收于 \($0)" } ?? "SIM 未知",
                                body: SMSCarrierDelivery.unpadded(sms.content), threadIdentifier: thread(for: sender))
        case .undecryptable:
            return Notification(title: "AirSIM", body: "暂时无法显示短信预览，请打开 AirSIM 查看。",
                                threadIdentifier: nil)
        case .locked(encrypted: true):
            return Notification(title: "AirSIM", body: "解锁 iPhone 后，在 AirSIM 中查看这条短信", threadIdentifier: nil)
        case .unencryptedFromEncryptedAgent:
            return Notification(title: "AirSIM", body: "收到一条未加密的短信推送，已忽略", threadIdentifier: nil)
        case .notSMS, .plaintext, .locked(encrypted: false):
            return nil
        }
    }

    /// Agent timestamps may include fractional seconds.
    static func parseTimestamp(_ value: String) -> Date? {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fractional.date(from: value) ?? ISO8601DateFormatter().date(from: value)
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

/// Backfilled messages still belong in history. Only recent receipts should
/// interrupt the user, even when a relay or local transport reconnects later.
enum SMSAlertFreshness {
    static func receiptDate(timestamp: Date, receivedAtMS: Int64?) -> Date {
        // A new delivery can have a much older carrier send time.
        guard let receivedAtMS, receivedAtMS > 0 else { return timestamp }
        return Date(timeIntervalSince1970: Double(receivedAtMS) / 1_000)
    }

    static func shouldAlert(timestamp: Date, receivedAtMS: Int64?, now: Date = Date()) -> Bool {
        now.timeIntervalSince(receiptDate(timestamp: timestamp, receivedAtMS: receivedAtMS)) <= 15 * 60
    }

    static func shouldAlert(userInfo: [AnyHashable: Any], now: Date = Date()) -> Bool {
        let receivedAtMS = (userInfo["received_at_ms"] as? NSNumber)?.int64Value
        // Leave older pushes without any timing evidence on their existing path.
        let timestamp = (userInfo["timestamp"] as? String).flatMap(E2ESMSPush.parseTimestamp) ?? now
        return shouldAlert(timestamp: timestamp, receivedAtMS: receivedAtMS, now: now)
    }
}

/// Shared by the app and Notification Service Extension. Do not deduplicate by
/// sender/body: two real messages can contain identical text or verification codes.
enum SMSNotificationIdentity {
    /// A failed remote payload cannot claim a local fallback through a legacy
    /// wildcard. Both components must be present, and match exactly.
    static func sameDelivery(_ info: [AnyHashable: Any], _ other: [AnyHashable: Any]) -> Bool {
        guard info["event"] as? String == "incoming_sms", other["event"] as? String == "incoming_sms",
              let agent = info["agent_id"] as? String, !agent.isEmpty,
              let delivery = info["delivery_id"] as? String, !delivery.isEmpty else { return false }
        return agent == other["agent_id"] as? String && delivery == other["delivery_id"] as? String
    }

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

/// A MIUI notification preview and the carrier SMS can have different wire
/// IDs. Only compare a known carrier name with a verified numeric delivery.
/// This evidence is transient. No SMS text is written to the alert ledger.
struct SMSCarrierDelivery: Equatable, Sendable {
    private static let carriers = [
        "10000": "中国电信", "10001": "中国电信", "10086": "中国移动", "10010": "中国联通"
    ]
    struct Key: Hashable, Sendable {
        let agent: String
        let carrier: String
        let bodyDigest: Data
    }
    let key: Key
    let deliveryID: String
    let timestamp: Date
    let isPreview: Bool
    private let line: SMSLineSnapshot

    static func isPreview(_ sender: String, of number: String) -> Bool {
        carriers[number] == sender
    }

    static func unpadded(_ text: String) -> String {
        guard text.last == "\0" else { return text }
        var body = text[...]
        while body.last == "\0" { body.removeLast() }
        return String(body)
    }

    init?(agentID: String?, deliveryID: String?, sender: String, content: String,
          timestamp: Date, simSlot: String?, simSubID: Int? = nil, simNumber: String? = nil,
          truncated: Bool = false) {
        guard !truncated, let agentID, !agentID.isEmpty, let deliveryID, !deliveryID.isEmpty else { return nil }
        let carrier = Self.carriers[sender]
        guard carrier != nil || Self.carriers.values.contains(sender) else { return nil }
        isPreview = carrier == nil
        var body = Self.unpadded(content).trimmingCharacters(in: .whitespacesAndNewlines)
        if isPreview {
            body = body.replacingOccurrences(of: #"^[\[［]\s*[1-9][0-9]{0,5}\s*[条條]\s*[\]］]\s*"#,
                                             with: "", options: .regularExpression)
        }
        guard !body.isEmpty else { return nil }
        key = Key(agent: agentID, carrier: carrier ?? sender, bodyDigest: Data(SHA256.hash(data: Data(body.utf8))))
        self.deliveryID = deliveryID
        self.timestamp = timestamp
        line = SMSLineSnapshot(slot: E2ESMSPush.simSlot(simSlot), subID: simSubID, number: simNumber, carrier: nil)
    }

    init?(info: [AnyHashable: Any], outcome: E2ESMSPush.Outcome) {
        guard info["event"] as? String == "incoming_sms" else { return nil }
        let sender: String, body: String, time: String, slot: String?, truncated: Bool
        var subID: Int?
        var number: String?
        switch outcome {
        case .decrypted(let sms):
            (sender, body, time, slot, truncated) = (sms.sender, sms.content, sms.timestamp, sms.simSlot, sms.truncated)
            subID = sms.simSubID
            number = sms.simNumber
        case .plaintext:
            guard let from = info["sender"] as? String, let content = info["content"] as? String,
                  let date = info["timestamp"] as? String else { return nil }
            (sender, body, time) = (from, content, date)
            slot = info["sim_slot"] as? String
            truncated = info["content_truncated"] as? Bool ?? false
        default: return nil
        }
        guard Self.carriers[sender] != nil || Self.carriers.values.contains(sender) else { return nil }
        guard let date = E2ESMSPush.parseTimestamp(time) else { return nil }
        self.init(agentID: info["agent_id"] as? String, deliveryID: info["delivery_id"] as? String,
                  sender: sender, content: body, timestamp: date, simSlot: slot, simSubID: subID,
                  simNumber: number, truncated: truncated)
    }

    private func matches(_ other: Self) -> Bool {
        // Compare the original SMS times, not the order or delay of APNs.
        key == other.key && deliveryID != other.deliveryID && isPreview != other.isPreview
            && abs(timestamp.timeIntervalSince(other.timestamp)) <= 6
            && !line.conflicts(with: other.line)
    }

    /// Require a unique match in both directions, including dual-SIM bursts.
    func counterpart(in candidates: [Self]) -> Self? {
        let matches = candidates.lazy.filter { self.matches($0) }.prefix(2)
        guard matches.count == 1, let pair = matches.first,
              !candidates.contains(where: { $0.deliveryID != deliveryID && pair.matches($0) }) else { return nil }
        return pair
    }
}
