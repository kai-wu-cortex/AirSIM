import CryptoKit
import Foundation
import Photos
import Vision

/// Read-only fixture verification. Never contacts WeChat or the user's Photos library.
@main
struct SponsorshipChecks {
    @MainActor private static var count = 0
    @MainActor private static func check(_ ok: @autoclosure () -> Bool, _ message: String) {
        guard ok() else { fatalError(message) }
        count += 1
    }

    private static func payload(in image: CGImage) throws -> String {
        let request = VNDetectBarcodesRequest()
        request.symbologies = [.qr]
        // Keep this offline fixture independent of the host's ANE model cache.
        if #available(macOS 14, *) {
            for (stage, devices) in try request.supportedComputeStageDevices {
                for case .cpu(let cpu) in devices {
                    request.setComputeDevice(.cpu(cpu), for: stage)
                    break
                }
            }
        } else {
            request.usesCPUOnly = true
        }
        try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        guard let results = request.results, results.count == 1,
              let text = results.first?.payloadStringValue, !text.isEmpty
        else { fatalError("Expected one readable QR code") }
        return text
    }

    @MainActor static func main() async throws {
        let urls = CommandLine.arguments.dropFirst().map { URL(fileURLWithPath: $0) }
        guard let asset = urls.first, let code = SponsorCode(url: asset) else {
            fatalError("Bundled sponsor image missing or invalid")
        }
        let bytes = try Data(contentsOf: asset)
        let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        check(digest == "f66fa8dc37bb73cbd72ff5876e0160f18a688bcb5f30de9f9c164c6177046fab",
              "Unexpected sponsor image. Verify the recipient before replacing the approved resource.")
        check(code.url == asset, "The displayed file must be the file offered for export")
        check(SponsorCode(url: nil) == nil, "Missing resource must not offer payment")
        check(SponsorCode(url: URL(string: "https://example.invalid/qr.jpg")) == nil,
              "Remote resources must be ignored")
        check(SponsorCode(url: URL(fileURLWithPath: #filePath)) == nil, "Invalid image must be ignored")
        let original = try payload(in: code.image)
        check(!original.isEmpty, "Missing sponsor code")
        for other in urls.dropFirst() {
            guard let displayed = SponsorCode(url: other) else { fatalError("Unreadable comparison image") }
            let result = try payload(in: displayed.image)
            check(result == original, "Rendered code did not match the approved code")
        }

        for unavailable in [PHAuthorizationStatus.denied, .restricted, .notDetermined] {
            let denied = SponsorPhotoSaver(authorize: { unavailable }, write: { _ in
                fatalError("An unauthorized write was attempted")
            })
            check(denied.state == .idle, "Opening support should be passive")
            await denied.save(code)
            check(denied.state == .denied, "Should show the alternative sharing path")
        }

        var requests = 0
        var writes: [URL] = []
        let saver = SponsorPhotoSaver(authorize: {
            requests += 1
            await Task.yield()
            return .authorized
        }, write: { url in
            writes.append(url)
            if writes.count == 1 { throw CocoaError(.fileWriteUnknown) }
        })
        check(requests == 0 && writes.isEmpty, "Never ask for access on launch")
        await saver.save(code)
        check(saver.state == .failed, "Write errors must be visible")
        await saver.save(code)
        check(saver.state == .saved, "Failed writes can be retried")
        await saver.save(code)
        check(requests == 2 && writes == [asset, asset], "Prevent duplicate saves and preserve original file")

        var attempts = 0
        let tappedTwice = SponsorPhotoSaver(authorize: { .limited }, write: { _ in
            attempts += 1
            await Task.yield()
        })
        async let first: Void = tappedTwice.save(code)
        async let second: Void = tappedTwice.save(code)
        _ = await (first, second)
        check(tappedTwice.state == .saved && attempts == 1, "Rapid taps must not create duplicate photos")
        print("Sponsorship: \(count) checks passed")
    }
}
