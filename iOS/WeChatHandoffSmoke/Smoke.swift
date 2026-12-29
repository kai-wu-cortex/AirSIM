import AVFoundation
import Foundation
import Network

@main enum Smoke {
    static func check(_ value: Bool, _ label: String) {
        if !value { fatalError(label) }
    }

    static func runWireChecks() throws {
        let secret = Data(repeating: 0, count: 32)
        let credential = try VoWLANCredential(secret: secret)
        let endpoint = try VoWLANEndpoint(host: "192.168.1.8", controlPort: 8080, pcmPort: 7580, usesTLS: false)
        for host in ["100.68.0.1", "127.0.0.1", "::1", "10.2.3", "172.32.1.1", "8.8.8.8", "example.test", "10.012.0.1"] {
            check(!WeChatRequest.privateAddress(host), "invalid network \(host)")
        }
        for host in ["10.0.1.23", "172.16.1.8", "172.31.255.1", "192.168.2.1"] {
            check(WeChatRequest.privateAddress(host), "valid LAN")
        }
        for pin in ["12", "1234567", "123a45", "１２３４５６", "123 45"] {
            check((try? WeChatRequest(endpoint, credential: credential, pin: pin)) == nil, "PIN format")
        }
        let tls = try VoWLANEndpoint(host: "peer.example.test", controlPort: 443, pcmPort: 7580, usesTLS: true)
        check((try? WeChatRequest(tls, credential: credential, pin: "012345")) == nil, "remote direct disabled")
        check(WeChatRequest.matchesDevice(endpoint, verified: "A", selected: "A"), "selected verified phone")
        check(!WeChatRequest.matchesDevice(endpoint, verified: "A", selected: "B"), "different device")
        check(!WeChatRequest.matchesDevice(endpoint, verified: nil, selected: nil), "no verification")
        check(!WeChatRequest.matchesDevice(tls, verified: "A", selected: "A"), "no TLS remote route")
        let request = try WeChatRequest(endpoint, credential: credential, pin: "012345")
        let text = String(decoding: request.bytes, as: UTF8.self)
        check(text.hasPrefix("POST /api/wechat/audio HTTP/1.1\r\n"), "request path")
        check(text.components(separatedBy: "\r\n\r\n").last?.count == 43, "signed PIN proof")
        check(!text.contains("\r\n\r\n012345"), "PIN isn't sent")
        let hello = Data(repeating: 48, count: 32)
        let up = try WeChatWire(request: request, challenge: hello)
        check((try? WeChatWire(request: request, challenge: Data([1]))) == nil, "invalid server challenge")
        check((try? up.seal(Data([1]))) == nil, "short PCM rejected")
        let down = try WeChatWire(request: request, challenge: hello)
        let packet = try up.seal(Data(repeating: 24, count: 320))
        check(packet.count == 336, "GCM record size")
        check((try? down.open(packet)) == nil, "reflection rejected")
        check(!WeChatWire.hasSignal(Data(repeating: 0, count: 320)), "silence")
        check(WeChatWire.hasSignal(Data([0, 128])), "full negative signal")
        print("iOS WeChat LAN policy, authenticated framing and PCM signal checks passed")
    }

    static func checkMicrophoneEncoder() {
        let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4_800)!
        buffer.frameLength = buffer.frameCapacity
        let samples = buffer.floatChannelData![0]
        for index in 0..<4_800 { samples[index] = 0.3 * sin(Float(index) * .pi / 24) }
        let encoder = VoicePCMEncoder()
        let pcm = encoder.encode(buffer)
        check(pcm.count == 5 * WeChatWire.frameSize && WeChatWire.hasSignal(pcm), "48 kHz to 8 kHz")
        encoder.setMuted(true)
        check(encoder.encode(buffer) == Data(repeating: 0, count: pcm.count), "muting preserves framing")
        encoder.setMuted(false)
        check(WeChatWire.hasSignal(encoder.encode(buffer)), "unmuting restores uplink")
        print("AVFoundation synthetic microphone: resampling, mute, unmute passed")
    }

    static func main() throws {
        try runWireChecks()
        checkMicrophoneEncoder()
        guard let line = readLine() else { fatalError("missing test peer") }
        let parts = line.split(separator: " ").map(String.init)
        guard parts.count == 4, let port = UInt16(parts[1]), let secret = Data(base64Encoded: parts[3]) else {
            fatalError("invalid test peer")
        }
        let local = parts[0] == "127.0.0.1"
        let credential = try VoWLANCredential(secret: secret)
        let endpoint = try VoWLANEndpoint(host: local ? "192.168.1.8" : parts[0], controlPort: port,
                                     pcmPort: 7580, usesTLS: false)
        let done = DispatchSemaphore(value: 0)
        let probe = Probe()
        let handler: @Sendable (WeChatTransport.Event) -> Void = { event in
            switch event {
            case .ready:
                check(!probe.ready, "no second session")
                probe.ready = true
            case .pcm(let frame):
                check(probe.ready, "no voice before ready")
                if probe.received == 640 && frame == Data(repeating: 0, count: 320) {
                    done.signal()
                    return
                }
                check(frame == Probe.signal(period: 16), "downlink must match Android test signal")
                if probe.received < 640 { probe.received += 1 }
            case .levels(let meters):
                check(meters.downSignal > 0 && meters.upSignal > 0, "both signal meters")
                probe.levels = meters
            case .ended(let reason):
                if probe.received < 640 { fatalError("early close \(reason)") }
            }
        }
        let link: WeChatTransport
        if local {
            let request = try WeChatRequest(endpoint, credential: credential, pin: parts[2])
            let peer = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
            link = WeChatTransport(connection: peer, request: request, handler: handler)
        } else {
            link = try WeChatTransport(endpoint: endpoint, credential: credential, pin: parts[2], handler: handler)
        }
        probe.link = link
        link.start()
        check(done.wait(timeout: .now() + 22) == .success, "test timeout")
        check(probe.levels.down > 600 && probe.levels.up > 600, "uplink and downlink counters")
        link.stop()
        print("Swift ↔ Java live TCP: 640 verified downlink frames, 12.8 seconds of synthetic PCM")
    }
}


private final class Probe: @unchecked Sendable {
    var link: WeChatTransport?
    var ready = false
    var levels = WeChatLevels()
    var received = 0 {
        didSet {
            // Split uplink across tap callbacks to exercise frame accumulation.
            let data = Self.signal(period: 8)
            link?.sendPCM(data.prefix(74))
            link?.sendPCM(data.dropFirst(74))
        }
    }
    static func signal(period: Int) -> Data {
        var bytes = Data()
        for sample in 0..<160 {
            var word = Int16(sample % period < period / 2 ? 1024 : -1024).littleEndian
            withUnsafeBytes(of: &word) { bytes.append(contentsOf: $0) }
        }
        return bytes
    }
}
