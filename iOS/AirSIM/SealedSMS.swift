import CryptoKit
import Foundation

private extension Data {
    var smsEncoded: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
}

struct SealedSMS {
    let deviceID: String
    let agentID: String
    private let root: SymmetricKey

    init(deviceID: String, agentID: String, smsKey: Data, localKey: Data) throws {
        guard !deviceID.isEmpty, !agentID.isEmpty, smsKey.count == 32, localKey.count == 32 else {
            throw CloudSMSError.key
        }
        self.deviceID = deviceID
        self.agentID = agentID
        root = SymmetricKey(data: smsKey + localKey)
    }

    private func derive(salt: Data, info: Data) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: root, salt: salt, info: info, outputByteCount: 32)
    }

    struct Intent: Encodable {
        let number: String
        let body: String
        let account: String
        let slot: Int
        let subscription: Int
        let time: Int64
    }
    struct Roster<Slot: Decodable>: Decodable {
        let time: Int64
        let slots: [Slot]
    }
    struct Receipt: Decodable {
        let digest: String
        let code: String
        let segments: Int
    }
    struct Envelope: Codable {
        let id: UUID
        let box: String
        let digest: String

        func command(agent: String) -> [String: String] {
            ["command_id": id.uuidString.lowercased(), "target_agent_id": agent,
             "type": "sms_out_v1", "box": box]
        }
    }

    private func context(_ purpose: String, _ id: String) -> Data {
        var data = Data("AirSIM/SMS-Out/v1".utf8)
        for field in [purpose, deviceID, agentID, id] {
            withUnsafeBytes(of: UInt32(field.utf8.count).bigEndian) { data.append(contentsOf: $0) }
            data.append(contentsOf: field.utf8)
        }
        return data
    }

    func seal(_ intent: Intent, id: UUID) throws -> Envelope {
        guard intent.number.range(of: #"^\+?[0-9]{1,80}$"#, options: .regularExpression) != nil,
              !intent.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              intent.body.unicodeScalars.count <= 2000, !intent.account.isEmpty,
              (0..<8).contains(intent.slot), (0..<Int(Int32.max)).contains(intent.subscription)
        else { throw CloudSMSError.invalid }
        let aad = context("send", id.uuidString.lowercased())
        let salt = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
        let key = derive(salt: salt, info: aad)
        let encoded = try JSONEncoder().encode(intent)
        // Fresh per-envelope key, independent CryptoKit nonce, pad to a size bucket.
        let plain = encoded + Data(repeating: 32, count: (512 - encoded.count % 512) % 512)
        let sealed = try AES.GCM.seal(plain, using: key, authenticating: aad)
        guard let combined = sealed.combined else { throw CloudSMSError.invalid }
        let wire = salt + combined
        guard wire.smsEncoded.count <= 24576 else { throw CloudSMSError.invalid }
        return Envelope(id: id, box: wire.smsEncoded, digest: Data(SHA256.hash(data: wire)).smsEncoded)
    }

    private func open<T: Decodable>(_ box: String, _ purpose: String, _ id: String) throws -> T {
        guard (81...24576).contains(box.utf8.count) else { throw CloudSMSError.invalid }
        let base = box.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        guard let wire = Data(base64Encoded: base + String(repeating: "=", count: (4 - base.count % 4) % 4)),
              wire.smsEncoded == box else { throw CloudSMSError.invalid }
        let aad = context(purpose, id)
        let key = derive(salt: wire.prefix(32), info: aad)
        let sealed = try AES.GCM.SealedBox(combined: wire.dropFirst(32))
        let data = try AES.GCM.open(sealed, using: key, authenticating: aad)
        return try JSONDecoder().decode(T.self, from: data)
    }

    func roster<Slot: Decodable>(_ box: String, as: Slot.Type, now: Int64) throws -> [Slot] {
        let roster: Roster<Slot> = try open(box, "roster", "")
        guard roster.time >= now - 180, roster.time <= now + 30, roster.slots.count <= 8
        else { throw CloudSMSError.invalid }
        return roster.slots
    }

    func receipt(_ box: String, for request: Envelope) throws -> Receipt {
        let result: Receipt = try open(box, "receipt", request.id.uuidString.lowercased())
        guard box.utf8.count == 294, result.digest == request.digest,
              result.code == "sent" ? (1...2000).contains(result.segments) : result.segments == 0
        else { throw CloudSMSError.invalid }
        return result
    }
}

/// Serialize all composers on the main actor. A crash or transport failure can
/// leave a pending request, never an instruction to send again on another route.
@MainActor
enum SMSAttempts {
    struct Attempt: Codable {
        var id: UUID
        var date: Date
        var agent: String?
        var envelope: SealedSMS.Envelope?
        var line: String?
        var confirmed = false
    }
    private static var active = Set<String>()

    static func key(_ number: String, _ body: String) -> String {
        Data(SHA256.hash(data: Data((number + "\0" + body).utf8))).smsEncoded
    }

    static func enter(_ key: String) -> Bool { active.insert(key).inserted }
    static func leave(_ key: String) { active.remove(key) }

    private static func file() throws -> URL {
        try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                    appropriateFor: nil, create: true).appendingPathComponent("sms-attempts-v1")
    }
    private static func entries() throws -> [String: Attempt] {
        let url = try file()
        let data: Data
        do { data = try Data(contentsOf: url) }
        catch CocoaError.fileReadNoSuchFile { return [:] }
        let records = try JSONDecoder().decode([String: Attempt].self, from: data)
        return records.filter { -$0.value.date.timeIntervalSinceNow < ($0.value.confirmed ? 5 : 600) }
    }
    static func pending(_ key: String) throws -> Attempt? { try entries()[key] }

    static func save(_ attempt: Attempt?, key: String) throws {
        var records = try entries()
        records[key] = attempt
        guard records.count <= 512 else { throw CloudSMSError.storage }
        var url = try file()
        try JSONEncoder().encode(records).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try url.setResourceValues(values)
    }
}

enum CloudSMSError: LocalizedError {
    case notAllowed, unknown, key, host, line, invalid, queued, submitted, uncertain, permission, failed, unavailable, duplicate, storage

    var errorDescription: String? {
        switch self {
        case .notAllowed: return "服务器不支持加密发信，请更新 Relay。"
        case .unknown: return "无法验证加密发信能力，正文未提交。请检查网络。"
        case .key: return "请解锁设备，并在可信网络重新进行云端配对。"
        case .host: return "未验证发送卡。请更新安卓独立版，重新配对并等待心跳。"
        case .line: return "短信卡已变化或无法确认，请刷新设备并重新选卡。"
        case .invalid: return "请检查收件号码和短信长度。"
        case .submitted: return "安卓已提交系统，最终结果未知。请先核实，勿重复发送。"
        case .queued: return "中继已受理，未确认手机发送结果。请先核实，勿重复发送。"
        case .uncertain: return "短信可能已发出，请先核实。十分钟内不会重复提交相同短信。"
        case .permission: return "请在安卓上允许短信发送权限。"
        case .failed: return "安卓报告系统发送失败。长短信可能部分发出，请先核实，十分钟内不会重复提交。"
        case .unavailable: return "安卓短信服务不可用，请检查手机。"
        case .duplicate: return "这条短信正在处理或刚刚发出，请勿重复提交。"
        case .storage: return "无法保存发送状态，已停止提交。请解锁并检查存储空间。"
        }
    }
}
