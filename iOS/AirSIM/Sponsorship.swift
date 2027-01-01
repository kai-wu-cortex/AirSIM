import Combine
import Foundation
import ImageIO
import Photos

/// Both display and export use the same file from the signed app bundle.
struct SponsorCode {
    let image: CGImage
    let url: URL

    static let bundled = SponsorCode(url: Bundle.main.url(forResource: "SponsorWeChat", withExtension: "jpg"))

    init?(url: URL?) {
        guard let url, url.isFileURL,
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              CGImageSourceGetCount(source) == 1,
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              CGImageSourceGetStatus(source) == .statusComplete else { return nil }
        self.url = url
        self.image = image
    }
}

@MainActor
final class SponsorPhotoSaver: ObservableObject {
    enum State { case idle, saving, saved, denied, failed }
    @Published private(set) var state: State = .idle

    private let authorize: () async -> PHAuthorizationStatus
    private let write: (URL) async throws -> Void

    init(authorize: @escaping () async -> PHAuthorizationStatus = {
        await PHPhotoLibrary.requestAuthorization(for: .addOnly)
    }, write: @escaping (URL) async throws -> Void = { url in
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetCreationRequest.forAsset().addResource(with: .photo, fileURL: url, options: nil)
        }
    }) {
        self.authorize = authorize
        self.write = write
    }

    func save(_ code: SponsorCode) async {
        guard state != .saving, state != .saved else { return }
        state = .saving
        switch await authorize() {
        case .authorized, .limited:
            do {
                try await write(code.url)
                state = .saved
            } catch {
                state = .failed
            }
        default:
            state = .denied
        }
    }
}
