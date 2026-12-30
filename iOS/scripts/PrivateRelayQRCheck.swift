import Foundation
import CryptoKit
import Vision

// Decode the actual CLI terminal cells with the same Apple barcode engine
// used for the iPhone preview. Only test input from your own local container.
let data = String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self)
let rows = data.split(separator: "\n").filter { $0.contains("\u{1b}[30;107m") }
    .map { Array($0.replacingOccurrences(of: "\u{1b}[30;107m", with: "").replacingOccurrences(of: "\u{1b}[0m", with: "")) }
guard let width = rows.first?.count, width > 20, rows.allSatisfy({ $0.count == width }) else {
    fatalError("No QR cells")
}
let scale = 10
var pixels = Data()
for row in rows {
    for half in ["▀█", "▄█"] {
        let line = row.flatMap { [UInt8](repeating: half.contains($0) ? 0 : 255, count: scale) }
        for _ in 0..<scale { pixels.append(contentsOf: line) }
    }
}
let image = CGImage(width: width*scale, height: rows.count*2*scale, bitsPerComponent: 8, bitsPerPixel: 8,
                    bytesPerRow: width*scale, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: [],
                    provider: CGDataProvider(data: pixels as CFData)!, decode: nil,
                    shouldInterpolate: false, intent: .defaultIntent)!
let detector = VNDetectBarcodesRequest()
detector.symbologies = [.qr]
try VNImageRequestHandler(cgImage: image).perform([detector])
guard let text = detector.results?.first?.payloadStringValue else { fatalError("QR undecodable") }
let qr = try PrivateRelayInvite(text)
precondition(qr.origin == CommandLine.arguments[1], "wrong server")
print("Vision verified the terminal QR and the production parser accepted its origin and expiration.")

if CommandLine.arguments.count == 3 {
    guard qr.origin == "https://relay.example:8443", let port = UInt16(CommandLine.arguments[2]), port >= 1024
    else { fatalError("Use only the isolated test project") }
    try await integration(qr, port: port)
}

// Execute AirSIMAPI.privateRelayCommand unchanged with a JVM peer instead of
// Wi-Fi. Only test-generated keys pass over the two anonymous pipes.
struct TestAndroidTransport {
    struct Credential { let secret: Data }
    struct Route { let credential: Credential? }
    let route: Route
    let port: UInt16

    func postDecoded(_ path: String, _ box: PrivateRelayBox, timeout: Int) async throws -> PrivateRelayBox {
        precondition(path == "api/push/private" && timeout == 20)
        let process = Process(), input = Pipe(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: ProcessInfo.processInfo.environment["JAVA_BIN"]!)
        process.arguments = ["-ea", "com.airsim.phonecontrol.PrivateRelayDockerPeer", String(port)]
        process.standardInput = input
        process.standardOutput = output
        let data = try JSONSerialization.data(withJSONObject: [
            "secret": route.credential!.secret.base64EncodedString(),
            "envelope": try JSONSerialization.jsonObject(with: JSONEncoder().encode(box))
        ])
        try process.run()
        input.fileHandleForWriting.write(data)
        input.fileHandleForWriting.closeFile()
        let reply = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw PrivateRelayError.wrongAgent }
        return try JSONDecoder().decode(PrivateRelayBox.self, from: reply)
    }
}

func integration(_ qr: PrivateRelayInvite, port: UInt16) async throws {
    let origin = qr.origin
    let client = PrivateRelayClient { request in
        let original = request.url!
        precondition(original.absoluteString.hasPrefix("https://relay.example:8443/"))
        var local = request
        local.url = URL(string: "http://127.0.0.1:\(port)" + original.path)!
        let (body, reply) = try await RelayEgressGate.shared.send(local)
        guard let http = reply as? HTTPURLResponse, http.url == local.url else { throw PrivateRelayError.wrongServer }
        return (body, HTTPURLResponse(url: original, statusCode: http.statusCode, httpVersion: nil, headerFields: nil)!)
    }
    let health = try await client.health(origin)
    precondition(health.wake_gateway.isEmpty)
    let profile = try PrivateRelayProfile(origin: origin, deviceID: PrivateRelayFormat.random(16),
                                          deviceSecret: PrivateRelayFormat.random(32))
    let registration = AgentPushRegistration(cloudModeEnabled: true, deviceID: profile.deviceID,
        deviceSecret: profile.deviceSecret, token: "", alertToken: "", watchVoIPToken: "", watchBundleID: "",
        liveActivityPushToStartToken: "", bundleID: "com.eric3u.airsim", environment: "sandbox",
        relayURL: origin, privateRelay: true)
    try await client.register(profile, bundle: registration.bundleID, environment: "sandbox", invite: qr.invite)
    let secret = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
    let key = E2ESMS.newKey()
    let transport = TestAndroidTransport(route: .init(credential: .init(secret: secret)), port: port)
    let id = try await transport.privateRelayCommand("apply", agentID: "test-standalone", profile: profile,
                registration: registration, smsKey: key.withUnsafeBytes { Data($0) })
    let events = try await client.poll(profile, ack: [], wait: 0)
    precondition(!events.wake_enabled && events.events.map(\.kind) == ["call","sms"])
    let call = try profile.open(events.events[0])
    precondition(call["call_id"] as? String == "synthetic-call")
    let sms = try profile.open(events.events[1])
    let envelope = E2ESMS.Envelope(sms["e2e"])!
    let message = try E2ESMS.open(envelope, key: key, deviceID: profile.deviceID, agentID: id,
                                  deliveryID: sms["delivery_id"] as! String)
    precondition(!message.truncated && message.content == String(repeating: "双卡短信测试",count: 220)
                 && message.simSlot == "SIM 2" && message.simSubID == 42)
    let cleared = try await client.poll(profile, ack: events.events.map(\.id), wait: 0)
    precondition(cleared.events.isEmpty)
    print("Swift / Android JVM / Docker passed: actual QR, sealed configuration, call envelope, SIM 2 SMS decryption and ACK.")
}
