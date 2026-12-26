import CryptoKit
import Foundation

/// End-to-end encrypted cloud SMS (issue #24, phase 1). The iPhone creates the key at pairing and
/// sends it only inside the sealed pairing claim; Android encrypts each SMS with a subkey of it and
/// the Relay forwards the envelope without being able to read it.
///
/// Compiled into the app and the Notification Service Extension, so Foundation and CryptoKit only.
enum E2ESMS {
    /// The `e2e` field of an encrypted `incoming_sms` push, accepted exactly as the Relay accepts it.
    struct Envelope: Equatable {
        let v: Int
        let kid: String
        let n: String
        let ct: String

        init?(_ value: Any?) {
            guard let object = value as? [String: Any],
                  let version = object["v"] as? NSNumber,
                  CFGetTypeID(version) != CFBooleanGetTypeID(), version.doubleValue == 1,
                  let kid = object["kid"] as? String, kid.utf8.count == 8, kid.utf8.allSatisfy(Self.isLowerHex),
                  let n = object["n"] as? String, n.utf8.count == 16, E2ESMS.data(base64URL: n)?.count == 12,
                  let ct = object["ct"] as? String, (23...8192).contains(ct.utf8.count),
                  let sealed = E2ESMS.data(base64URL: ct), sealed.count >= 17 else { return nil }
            v = 1
            self.kid = kid
            self.n = n
            self.ct = ct
        }

        private static func isLowerHex(_ byte: UInt8) -> Bool {
            (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte) || (UInt8(ascii: "a")...UInt8(ascii: "f")).contains(byte)
        }
    }

    /// What Android sealed. The display time comes from the push, not from `timestamp`.
    struct Plaintext: Decodable, Equatable {
        let sender: String
        let content: String
        let timestamp: String
        let truncated: Bool
        /// The receiving SIM ("SIM 1"), which plaintext pushes carry in clear. Older Android
        /// builds leave it out.
        var simSlot: String? = nil
        var simSubID: Int? = nil
        var simNumber: String? = nil
        var simCarrier: String? = nil

        enum CodingKeys: String, CodingKey {
            case sender, content, timestamp, truncated
        }
    }

    enum Failure: Error, Equatable {
        /// The envelope was sealed with another key (one side re-paired).
        case keyMismatch
        case undecryptable
    }

    private static let label = "AirSIM-E2E/v1"

    static func newKey() -> SymmetricKey {
        SymmetricKey(size: .bits256)
    }

    static func subkey(_ key: SymmetricKey, purpose: String) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: key, salt: Data(count: 32),
                               info: Data("\(label)/\(purpose)".utf8), outputByteCount: 32)
    }

    static func kid(of key: SymmetricKey) -> String {
        subkey(key, purpose: "kid").withUnsafeBytes { bytes in
            bytes.prefix(4).map { String(format: "%02x", $0) }.joined()
        }
    }

    static func open(_ envelope: Envelope, key: SymmetricKey, deviceID: String, agentID: String,
                     deliveryID: String) throws -> Plaintext {
        guard envelope.kid == kid(of: key) else { throw Failure.keyMismatch }
        guard let nonce = data(base64URL: envelope.n), let sealed = data(base64URL: envelope.ct),
              sealed.count > 16 else { throw Failure.undecryptable }
        // Binds the ciphertext to this iPhone, this Android and this message.
        let aad = Data("\(label)|incoming_sms|\(deviceID)|\(agentID)|\(deliveryID)".utf8)
        do {
            let box = try AES.GCM.SealedBox(nonce: AES.GCM.Nonce(data: nonce),
                                            ciphertext: sealed.dropLast(16), tag: sealed.suffix(16))
            let plaintext = try AES.GCM.open(box, using: subkey(key, purpose: "sms-in"), authenticating: aad)
            return try JSONDecoder().decode(Plaintext.self, from: plaintext)
        } catch {
            throw Failure.undecryptable
        }
    }

    static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    /// Decodes canonical unpadded base64url only. Other alphabets, padding, impossible lengths and
    /// nonzero unused bits are rejected, as the Relay rejects them.
    static func data(base64URL text: String) -> Data? {
        guard text.utf8.allSatisfy(isBase64URL) else { return nil }
        let standard = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        let padded = standard + String(repeating: "=", count: (4 - standard.utf8.count % 4) % 4)
        guard let data = Data(base64Encoded: padded), base64URL(data) == text else { return nil }
        return data
    }

    private static func isBase64URL(_ byte: UInt8) -> Bool {
        (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains(byte) || (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(byte)
            || (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte) || byte == UInt8(ascii: "-") || byte == UInt8(ascii: "_")
    }
}

extension E2ESMS.Plaintext {
    init(from decoder: Decoder) throws {
        let data = try decoder.container(keyedBy: CodingKeys.self)
        let line = try SMSLineSnapshot(from: decoder)
        self.init(sender: try data.decode(String.self, forKey: .sender),
                  content: try data.decode(String.self, forKey: .content),
                  timestamp: try data.decode(String.self, forKey: .timestamp),
                  truncated: try data.decode(Bool.self, forKey: .truncated),
                  simSlot: E2ESMSPush.simSlot(line.slot), simSubID: line.subID,
                  simNumber: line.number, simCarrier: line.carrier)
    }
}

/// The Android line at delivery time. An invalid optional field must never
/// prevent opening a valid SMS or loading the rest of the inbox.
struct SMSLineSnapshot: Decodable, Equatable, Sendable {
    let slot: String?
    let subID: Int?
    let number: String?
    let carrier: String?

    private enum CodingKeys: String, CodingKey {
        case slot = "sim_slot"
        case subID = "sim_sub_id"
        case number = "sim_number"
        case carrier = "sim_carrier"
    }

    init(from decoder: Decoder) throws {
        let data = try decoder.container(keyedBy: CodingKeys.self)
        self.init(slot: try? data.decode(String.self, forKey: .slot),
                  subID: try? data.decode(Int.self, forKey: .subID),
                  number: try? data.decode(String.self, forKey: .number),
                  carrier: try? data.decode(String.self, forKey: .carrier))
    }

    init(slot: String?, subID: Int?, number: String?, carrier: String?) {
        self.slot = slot // preserve opaque legacy labels on disk
        self.subID = subID.flatMap { (0..<Int(Int32.max)).contains($0) ? $0 : nil }
        self.number = Self.numberKey(number) == nil ? nil : number?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.carrier = carrier.flatMap {
            let label = $0.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !label.isEmpty, label.utf8.count <= 256,
                  label.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
            return label
        }
    }

    /// Compare a complete line number, never a suffix or a masked placeholder.
    static func numberKey(_ number: String?) -> String? {
        guard let raw = number?.trimmingCharacters(in: .whitespacesAndNewlines),
              raw.utf8.count <= 64 else { return nil }
        let digits = raw.filter { !" ()-.".contains($0) }
        let value = digits.hasPrefix("+") ? digits.dropFirst() : digits[...]
        guard (7...20).contains(value.utf8.count), value.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
        if digits.range(of: #"^(?:\+86|0086|86)1[3-9][0-9]{9}$"#, options: .regularExpression) != nil {
            return String(value.suffix(11))
        }
        return digits
    }

    func conflicts(with other: Self) -> Bool {
        if let subID, let peer = other.subID, subID != peer { return true }
        if let key = Self.numberKey(number), let peer = Self.numberKey(other.number), key != peer { return true }
        if let label = E2ESMSPush.simSlot(slot), let peer = E2ESMSPush.simSlot(other.slot), label != peer { return true }
        return false
    }

    /// A late slot-only APNs copy must not replace a confirmed number or
    /// subscription. Never assemble a line from conflicting observations.
    func enriched(with other: Self) -> Self {
        if conflicts(with: other) {
            return other.evidence > evidence ? other : self
        }
        let label = E2ESMSPush.simSlot(slot) ?? E2ESMSPush.simSlot(other.slot)
        let previous = slot?.trimmingCharacters(in: .whitespacesAndNewlines)
        return Self(slot: label ?? (previous?.isEmpty == false ? previous : other.slot),
                    subID: subID ?? other.subID, number: number ?? other.number, carrier: carrier ?? other.carrier)
    }

    private var evidence: Int {
        (number == nil ? 0 : 4) + (subID == nil ? 0 : 2) + (E2ESMSPush.simSlot(slot) == nil ? 0 : 1)
    }
}
