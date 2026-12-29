import CryptoKit
import Foundation
import Network

enum WeChatFailure: LocalizedError {
    case unavailable, invalidCode, denied, unsupported, invalidFrame, disconnected, timeout, busy, microphone

    var errorDescription: String? {
        switch self {
        case .unavailable: return "请让当前已配对设备和 iPhone 接入同一 Wi-Fi，等待 VoWLAN 在线。"
        case .invalidCode: return "请输入安卓端显示的 6 位接力码。"
        case .denied: return "接力码无效或已过期，请在安卓端重新允许本次通话。"
        case .unsupported: return "未能确认安卓双向音频与静音路由。请查看安卓端提示。"
        case .invalidFrame: return "接力音频验证失败，已断开。"
        case .disconnected: return "连接已断开，接力已停止。"
        case .timeout: return "未持续收到双向音频，请检查 Wi-Fi 和微信通话状态。"
        case .busy: return "其他通话正在使用音频，微信接力已停止。"
        case .microphone: return "需要允许 AirSIM 使用麦克风才能双向通话。"
        }
    }
}

struct WeChatRequest: Sendable {
    static let upgrade = Data("HTTP/1.1 101 Switching Protocols\r\nConnection: Upgrade\r\nUpgrade: airsim-wechat-v1\r\n\r\n".utf8)
    let secret: SymmetricKey
    let nonce: String
    let bytes: Data

    static func matchesDevice(_ endpoint: VoWLANEndpoint, verified: String?, selected: String?) -> Bool {
        guard let verified, !verified.isEmpty, verified == selected else { return false }
        return !endpoint.usesTLS && endpoint.controlPort >= 1024 && privateAddress(endpoint.host)
    }

    static func privateAddress(_ host: String) -> Bool {
        guard let address = IPv4Address(host), address.rawValue.map({ String($0) }).joined(separator: ".") == host else { return false }
        let parts = address.rawValue
        return parts[0] == 10 || parts[0] == 172 && (16...31).contains(parts[1])
            || parts[0] == 192 && parts[1] == 168
    }

    static func validPIN(_ text: String) -> Bool {
        text.utf8.count == 6 && text.utf8.allSatisfy { (48...57).contains($0) }
    }

    init(_ endpoint: VoWLANEndpoint, credential: VoWLANCredential, pin: String) throws {
        guard !endpoint.usesTLS, endpoint.controlPort >= 1024, Self.privateAddress(endpoint.host) else {
            throw WeChatFailure.unavailable
        }
        guard Self.validPIN(pin) else { throw WeChatFailure.invalidCode }
        secret = SymmetricKey(data: credential.secret)
        nonce = VoWLANRequestSigner.makeNonce()
        let claim = HMAC<SHA256>.authenticationCode(
            for: Data("AirSIM-WeChat-v1/claim\n\(nonce)\n\(pin)".utf8), using: secret)
        let body = Data(Data(claim).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "").utf8)
        let path = "/api/wechat/audio"
        let signed = try VoWLANRequestSigner(credential: credential)
            .sign(method: "POST", path: path, body: body, nonce: nonce)
        let headers = [
            "POST \(path) HTTP/1.1", "Host: \(endpoint.host):\(endpoint.controlPort)",
            "Connection: Upgrade", "Upgrade: airsim-wechat-v1", "Content-Length: \(body.count)",
            "X-AirSIM-VoWLAN-Version: 1", "X-AirSIM-VoWLAN-Timestamp: \(signed.timestamp)",
            "X-AirSIM-VoWLAN-Nonce: \(nonce)", "X-AirSIM-VoWLAN-Signature: \(signed.signature)", "", ""
        ]
        bytes = Data(headers.joined(separator: "\r\n").utf8) + body
    }
}

/// Single transport queue. Each direction has a separate key and monotonic frame number.
final class WeChatWire {
    static let frameSize = 320
    static let packetSize = frameSize + 16
    private let up: SymmetricKey
    private let down: SymmetricKey
    private var sent: UInt64 = 0
    private var received: UInt64 = 0

    init(request: WeChatRequest, challenge: Data) throws {
        guard challenge.count == 32, challenge.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) })
        else { throw WeChatFailure.invalidFrame }
        func key(_ direction: String) -> SymmetricKey {
            let input = Data("AirSIM-WeChat-v1/\(direction)\n\(request.nonce)\n".utf8) + challenge
            return SymmetricKey(data: HMAC<SHA256>.authenticationCode(for: input, using: request.secret))
        }
        up = key("up")
        down = key("down")
    }

    private func nonce(_ counter: UInt64) throws -> AES.GCM.Nonce {
        let bytes = withUnsafeBytes(of: counter.bigEndian) { Data($0) }
        return try AES.GCM.Nonce(data: Data(repeating: 0, count: 4) + bytes)
    }

    func seal(_ pcm: Data) throws -> Data {
        guard pcm.count == Self.frameSize else { throw WeChatFailure.invalidFrame }
        let box = try AES.GCM.seal(pcm, using: up, nonce: nonce(sent))
        sent += 1
        return box.ciphertext + box.tag
    }

    func open(_ packet: Data) throws -> Data {
        guard packet.count == Self.packetSize else { throw WeChatFailure.invalidFrame }
        let box = try AES.GCM.SealedBox(nonce: nonce(received), ciphertext: packet.prefix(Self.frameSize),
                                       tag: packet.suffix(16))
        let pcm = try AES.GCM.open(box, using: down)
        received += 1
        return pcm
    }

    static func hasSignal(_ pcm: Data) -> Bool {
        pcm.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            for i in stride(from: 1, to: bytes.count, by: 2) {
                let sample = Int(Int8(bitPattern: bytes[i])) * 256 + Int(bytes[i - 1])
                if abs(sample) >= 128 { return true }
            }
            return false
        }
    }
}
