import Foundation
import Combine

enum CallRecordingSide { case uplink, downlink }

struct CallRecordingItem: Identifiable, Sendable {
    let id: UUID
    let startedAt: Date
    let number: String?
    let duration: TimeInterval
    let url: URL

    fileprivate struct Metadata: Codable {
        let startedAt: Date
        let number: String?
    }

    fileprivate init(id: UUID, folder: URL, metadata: Metadata, samples: Int) {
        self.id = id
        startedAt = metadata.startedAt
        number = metadata.number
        duration = Double(samples) / 8_000
        url = folder.appendingPathComponent("audio.wav")
    }
}

enum CallRecordingError: Error {
    case busy, noAudio, writerBehind, sizeLimit, cannotCreateFile
}

/// One tap belongs to one media path. Callbacks only enqueue immutable PCM.
/// The writer never runs on a microphone, playback, or networking thread.
final class CallRecordingTap: @unchecked Sendable {
    private let lock = NSLock()
    private let queue = DispatchQueue(label: "AirSIM.call-recording", qos: .utility)
    private var active: Session?
    private var pendingBytes = 0

    private final class Session: @unchecked Sendable {
        let writer: CallRecordingWriter
        let completion: @Sendable (Result<CallRecordingItem, Error>) -> Void
        var error: Error? // writer queue only
        init(_ writer: CallRecordingWriter,
             _ completion: @escaping @Sendable (Result<CallRecordingItem, Error>) -> Void) {
            self.writer = writer
            self.completion = completion
        }
    }

    fileprivate func attach(_ writer: CallRecordingWriter,
                            completion: @escaping @Sendable (Result<CallRecordingItem, Error>) -> Void) throws {
        lock.lock()
        defer { lock.unlock() }
        guard active == nil else { throw CallRecordingError.busy }
        active = Session(writer, completion)
    }

    func append(_ pcm: Data, side: CallRecordingSide,
                at uptime: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        guard !pcm.isEmpty, pcm.count.isMultiple(of: 2) else { return }
        lock.lock()
        defer { lock.unlock() }
        guard let session = active, uptime >= session.writer.origin else { return }
        // Bound the backlog to about eight seconds of duplex audio even on a
        // stalled filesystem. Failure only stops recording, never the call.
        guard pcm.count <= 256_000 - pendingBytes else {
            finishLocked(session, error: CallRecordingError.writerBehind)
            return
        }
        pendingBytes += pcm.count
        queue.async { [self] in
            defer {
                lock.lock()
                pendingBytes -= pcm.count
                lock.unlock()
            }
            guard session.error == nil else { return }
            do {
                try session.writer.append(pcm, side: side, at: uptime)
            } catch {
                session.error = error
                finish(id: session.writer.id)
            }
        }
    }

    func finish(id: UUID? = nil) {
        lock.lock()
        defer { lock.unlock() }
        guard let session = active, id == nil || session.writer.id == id else { return }
        finishLocked(session)
    }

    private func finishLocked(_ session: Session, error: Error? = nil) {
        active = nil
        queue.async {
            do {
                if let error = session.error ?? error { throw error }
                session.completion(.success(try session.writer.finish()))
            } catch {
                session.writer.discard()
                session.completion(.failure(error))
            }
        }
    }
}

/// Signed 16-bit little-endian mono at 8 kHz is common to all three call paths.
/// Use a cursor per direction so a burst of packets cannot double the duration.
/// Only the recent overlap window is held in memory, even on a long call.
private final class CallRecordingWriter {
    let id: UUID
    let origin: TimeInterval
    private let folder: URL
    private let staging: URL
    private let metadata: CallRecordingItem.Metadata
    private let file: FileHandle
    private var mixed = [Int32]()
    private var written = 0
    private var up = 0
    private var down = 0
    private static let block = 2_000 // 250 ms

    init(id: UUID, directory: URL, number: String?) throws {
        self.id = id
        let manager = FileManager.default
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        var root = directory
        var resources = URLResourceValues()
        resources.isExcludedFromBackup = true
        try root.setResourceValues(resources)
        folder = root.appendingPathComponent(id.uuidString, isDirectory: true)
        staging = root.appendingPathComponent("." + id.uuidString, isDirectory: true)
        metadata = .init(startedAt: Date(), number: number)
        try manager.createDirectory(at: staging, withIntermediateDirectories: false)
        do {
            let audio = staging.appendingPathComponent("audio.wav")
            let info = staging.appendingPathComponent("info.json")
            var attributes = [FileAttributeKey: Any]()
            #if os(iOS)
            attributes[.protectionKey] = FileProtectionType.completeUnlessOpen
            #endif
            guard manager.createFile(atPath: audio.path, contents: Self.header(samples: 0), attributes: attributes),
                  manager.createFile(atPath: info.path, contents: try JSONEncoder().encode(metadata), attributes: attributes)
            else { throw CallRecordingError.cannotCreateFile }
            file = try FileHandle(forWritingTo: audio)
            try file.seekToEnd()
            origin = ProcessInfo.processInfo.systemUptime
        } catch {
            try? manager.removeItem(at: staging)
            throw error
        }
    }

    func append(_ pcm: Data, side: CallRecordingSide, at uptime: TimeInterval) throws {
        let count = pcm.count / 2
        let cursor = side == .uplink ? up : down
        let elapsed = uptime - origin
        let limit = Int((UInt32.max - 36) / 2)
        guard elapsed.isFinite, elapsed < Double(limit) / 8_000 else { throw CallRecordingError.sizeLimit }
        let nominal = max(0, Int(elapsed * 8_000) - count)
        // Ignore normal callback jitter. Re-anchor after an actual gap rather
        // than moving the other speaker's audio earlier in the recording.
        let start = max(written, cursor == 0 || nominal > cursor + 960 ? nominal : cursor)
        let end = start + count
        guard end <= limit else { throw CallRecordingError.sizeLimit }
        while start - written >= 2 * Self.block {
            try flush(Self.block)
        }
        if mixed.count < end - written {
            mixed.append(contentsOf: repeatElement(0, count: end - written - mixed.count))
        }
        pcm.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            for i in 0..<count {
                let bits = UInt16(bytes[i * 2]) | UInt16(bytes[i * 2 + 1]) << 8
                mixed[start - written + i] += Int32(Int16(bitPattern: bits))
            }
        }
        if side == .uplink { up = end } else { down = end }
        while mixed.count >= 2 * Self.block { try flush(Self.block) }
    }

    private func flush(_ count: Int) throws {
        var data = Data(count: count * 2)
        let available = min(count, mixed.count)
        data.withUnsafeMutableBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            for i in 0..<available {
                let value = UInt16(bitPattern: Int16(clamping: mixed[i] / 2))
                bytes[2 * i] = UInt8(truncatingIfNeeded: value)
                bytes[2 * i + 1] = UInt8(value >> 8)
            }
        }
        try file.write(contentsOf: data)
        mixed.removeFirst(available)
        written += count
    }

    func finish() throws -> CallRecordingItem {
        guard written > 0 || !mixed.isEmpty else { throw CallRecordingError.noAudio }
        try flush(mixed.count)
        try file.seek(toOffset: 0)
        try file.write(contentsOf: Self.header(samples: written))
        try file.close()
        // Publish metadata and audio together, only after the WAV is complete.
        try FileManager.default.moveItem(at: staging, to: folder)
        return .init(id: id, folder: folder, metadata: metadata, samples: written)
    }

    func discard() {
        try? file.close()
        try? FileManager.default.removeItem(at: staging)
    }

    private static func header(samples: Int) -> Data {
        var data = Data("RIFF".utf8)
        func append<T: FixedWidthInteger>(_ n: T) {
            var le = n.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }
        append(UInt32(36 + samples * 2))
        data.append(Data("WAVEfmt ".utf8))
        append(UInt32(16))
        append(UInt16(1))
        append(UInt16(1))
        append(UInt32(8_000))
        append(UInt32(16_000))
        append(UInt16(2))
        append(UInt16(16))
        data.append(Data("data".utf8))
        append(UInt32(samples * 2))
        return data
    }
}

/// Give the system a copy of the WAV only. The original and info.json stay
/// private, including when a share extension modifies its input in place.
final class CallRecordingExport: Sendable {
    private static let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("AirSIM-RecordingExports", isDirectory: true)
    private let folder: URL
    let urls: [URL]

    private init(folder: URL, urls: [URL]) {
        self.folder = folder
        self.urls = urls
    }

    // Called once when the app opens its library after a previous process exit.
    static func clearAbandonedFiles() {
        try? FileManager.default.removeItem(at: root)
    }

    static func prepare(_ items: [CallRecordingItem]) async throws -> CallRecordingExport {
        guard !items.isEmpty else { throw CallRecordingError.noAudio }
        let manager = FileManager.default
        let folder = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let timestamp = DateFormatter()
        timestamp.locale = Locale(identifier: "en_US_POSIX")
        timestamp.dateFormat = "yyyyMMdd-HHmmss"
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        do {
            var urls: [URL] = []
            for item in items {
                try Task.checkCancellation()
                let source = try item.url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
                guard source.isRegularFile == true, let size = source.fileSize,
                      size > 44, size.isMultiple(of: 2) else { throw CallRecordingError.noAudio }
                let name = "AirSIM-\(timestamp.string(from: item.startedAt))-\(item.id.uuidString.prefix(8)).wav"
                let target = folder.appendingPathComponent(name)
                try manager.copyItem(at: item.url, to: target)
                urls.append(target)
            }
            try Task.checkCancellation()
            return CallRecordingExport(folder: folder, urls: urls)
        } catch {
            try? manager.removeItem(at: folder)
            throw error
        }
    }

    deinit { try? FileManager.default.removeItem(at: folder) }
}

@MainActor
final class CallRecordingStore: ObservableObject {
    static let shared: CallRecordingStore = {
        CallRecordingExport.clearAbandonedFiles()
        return CallRecordingStore(directory: FileManager.default.urls(
            for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("CallRecordings", isDirectory: true))
    }()
    private let directory: URL
    @Published private(set) var recordings: [CallRecordingItem]

    init(directory: URL) {
        self.directory = directory
        let manager = FileManager.default
        let folders = (try? manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        recordings = folders.compactMap { folder -> CallRecordingItem? in
            let name = folder.lastPathComponent
            if name.hasPrefix("."), UUID(uuidString: String(name.dropFirst())) != nil {
                // A previous process ended before closing its WAV.
                try? manager.removeItem(at: folder)
                return nil
            }
            guard let id = UUID(uuidString: name),
                  let data = try? Data(contentsOf: folder.appendingPathComponent("info.json")),
                  let info = try? JSONDecoder().decode(CallRecordingItem.Metadata.self, from: data),
                  let bytes = try? folder.appendingPathComponent("audio.wav").resourceValues(forKeys: [.fileSizeKey]).fileSize,
                  bytes > 44, bytes.isMultiple(of: 2) else { return nil }
            return CallRecordingItem(id: id, folder: folder, metadata: info, samples: (bytes - 44) / 2)
        }.sorted { $0.startedAt > $1.startedAt }
    }

    @discardableResult
    func start(id: UUID = UUID(), tap: CallRecordingTap, number: String?,
               completion: @escaping @MainActor (Result<CallRecordingItem, Error>) -> Void) throws -> UUID {
        let writer = try CallRecordingWriter(id: id, directory: directory, number: number)
        do {
            try tap.attach(writer) { [self] result in
                Task { @MainActor in
                    if case .success(let item) = result {
                        recordings.insert(item, at: 0)
                    }
                    completion(result)
                }
            }
        } catch {
            writer.discard()
            throw error
        }
        return writer.id
    }

    /// Resolve only IDs confirmed by the user. A recording added during deletion
    /// must survive even if the original selection was "Select All".
    func delete(ids: Set<UUID>) async -> Set<UUID> {
        let items = recordings.filter { ids.contains($0.id) }
        let failures = await Self.removeFiles(for: items)
        let deleted = Set(items.map(\.id)).subtracting(failures)
        recordings.removeAll { deleted.contains($0.id) }
        return failures
    }

    private nonisolated static func removeFiles(for items: [CallRecordingItem]) async -> Set<UUID> {
        var failures = Set<UUID>()
        for item in items {
            do {
                try FileManager.default.removeItem(at: item.url.deletingLastPathComponent())
            } catch CocoaError.fileNoSuchFile {
                // The recording was already deleted.
            } catch {
                failures.insert(item.id)
            }
        }
        return failures
    }
}
