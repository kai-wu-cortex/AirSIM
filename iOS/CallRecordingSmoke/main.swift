import AVFoundation
import Foundation

private struct Failure: Error, CustomStringConvertible {
    let description: String
    init(_ reason: String, line: Int = #line) { description = "line \(line): \(reason)" }
}

private func check(_ condition: Bool, _ reason: String, line: Int = #line) throws {
    if !condition { throw Failure(reason, line: line) }
}

@MainActor
private final class Completion {
    private(set) var results: [Result<CallRecordingItem, Error>] = []

    func receive(_ result: Result<CallRecordingItem, Error>) { results.append(result) }

    func wait() async throws -> Result<CallRecordingItem, Error> {
        let deadline = ProcessInfo.processInfo.systemUptime + 5
        while results.isEmpty {
            guard ProcessInfo.processInfo.systemUptime < deadline else { throw Failure("completion timed out") }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        try check(results.count == 1, "completion invoked more than once")
        return results[0]
    }
}

@main @MainActor
struct CallRecordingSmoke {
    static func main() async {
        do {
            guard CommandLine.arguments.count == 2 else { throw Failure("test directory required") }
            try await run(directory: URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true))
            print("CallRecordingSmoke passed: WAV, duplex, mute, empty/stale input, backpressure, hangup, restart, isolation, streaming, gaps, reload, private WAV export, cleanup, single and batch deletion")
        } catch {
            print("CallRecordingSmoke failed: \(error)")
            exit(1)
        }
    }

    private static func pcm(_ samples: [Int16]) -> Data {
        samples.map(\.littleEndian).withUnsafeBytes { Data($0) }
    }

    private static func readWAV(_ item: CallRecordingItem) throws -> [Int16] {
        let bytes = [UInt8](try Data(contentsOf: item.url))
        try check(bytes.count > 44 && bytes.count.isMultiple(of: 2), "empty or truncated WAV")
        func tag(_ i: Int) -> String { String(decoding: bytes[i..<(i + 4)], as: UTF8.self) }
        func u16(_ i: Int) -> Int { Int(bytes[i]) | (Int(bytes[i + 1]) << 8) }
        func u32(_ i: Int) -> Int { u16(i) | (u16(i + 2) << 16) }
        try check(tag(0) == "RIFF" && tag(8) == "WAVE" && tag(12) == "fmt " && tag(36) == "data", "bad WAV tags")
        try check(u32(4) == bytes.count - 8 && u32(40) == bytes.count - 44, "unfinalized WAV lengths")
        try check(u32(16) == 16 && u16(20) == 1 && u16(22) == 1 && u32(24) == 8000, "expected mono 8 kHz PCM")
        try check(u32(28) == 16000 && u16(32) == 2 && u16(34) == 16, "incorrect PCM stride or sample width")
        let samples = stride(from: 44, to: bytes.count, by: 2).map { Int16(bitPattern: UInt16(u16($0))) }
        try check(abs(item.duration - Double(samples.count) / 8000) < 0.001, "duration differs from WAV")
        return samples
    }

    private static func run(directory: URL) async throws {
        let store = CallRecordingStore(directory: directory)
        let tap = CallRecordingTap()
        let other = CallRecordingTap()
        let number = "2025550101"
        let up = pcm((0..<160).map { $0.isMultiple(of: 2) ? 12_000 : 0 })
        let down = pcm((0..<160).map { $0.isMultiple(of: 2) ? 0 : -8_000 })
        let silence = Data(repeating: 0, count: 320)
        let first = Completion()
        let id = try store.start(tap: tap, number: number, completion: first.receive)
        let t = ProcessInfo.processInfo.systemUptime
        do {
            _ = try store.start(tap: tap, number: nil) { _ in }
            throw Failure("duplicate start replaced the active session")
        } catch CallRecordingError.busy {}
        for i in 0..<10 {
            let time = t + Double(i) * 0.020
            // Arrival order must not change the mixing timeline.
            if i.isMultiple(of: 2) { tap.append(up, side: .uplink, at: time) }
            tap.append(down, side: .downlink, at: time)
            if !i.isMultiple(of: 2) { tap.append(up, side: .uplink, at: time) }
        }
        tap.finish() // Simulate a hangup racing the stop button.
        tap.finish(id: id)
        let firstItem = try await first.wait().get()
        try check(firstItem.id == id && firstItem.number == number, "incorrect recording identity")
        let mixed = try readWAV(firstItem)
        let audio = try AVAudioFile(forReading: firstItem.url)
        try check(audio.fileFormat.sampleRate == 8000 && audio.fileFormat.channelCount == 1
                  && audio.length == mixed.count, "AVFoundation rejected the PCM format")
        let player = try AVAudioPlayer(contentsOf: firstItem.url)
        try check(abs(player.duration - firstItem.duration) < 0.001, "player duration differs from library")
        try check((1599...1760).contains(mixed.count), "two 200 ms tracks must overlap")
        let pairs = zip(mixed, mixed.dropFirst()).filter { $0 > 0 && $1 < 0 }.count
        try check(pairs >= 750, "missing, offset or concatenated audio direction")

        let empty = Completion()
        let emptyID = try store.start(tap: tap, number: nil, completion: empty.receive)
        tap.append(up, side: .uplink, at: t - 1) // Last call's delayed microphone callback.
        tap.append(Data([0xFF]), side: .downlink) // An incomplete sample is not audio.
        tap.finish(id: emptyID)
        guard case .failure(CallRecordingError.noAudio) = try await empty.wait() else {
            throw Failure("empty, malformed or stale audio was accepted")
        }
        try check(store.recordings.map(\.id) == [id], "empty recording polluted library")

        let overload = Completion()
        _ = try store.start(tap: tap, number: nil, completion: overload.receive)
        tap.append(Data(repeating: 0, count: 256_002), side: .uplink)
        guard case .failure(CallRecordingError.writerBehind) = try await overload.wait() else {
            throw Failure("writer accepted more than the pending-byte limit")
        }
        try check(store.recordings.map(\.id) == [id], "writer failure polluted library")

        let second = Completion()
        let secondID = try store.start(tap: tap, number: nil, completion: second.receive)
        tap.append(up, side: .uplink)
        tap.finish(id: secondID)
        // Restart synchronously, before the first finalization callback can run.
        let third = Completion()
        let thirdID = try store.start(tap: tap, number: nil, completion: third.receive)
        tap.finish(id: secondID)
        other.append(up, side: .uplink)
        other.finish()
        let now = ProcessInfo.processInfo.systemUptime
        tap.append(silence, side: .uplink, at: now)
        tap.append(down, side: .downlink, at: now)
        tap.finish(id: thirdID)
        let secondItem = try await second.wait().get()
        let thirdItem = try await third.wait().get()
        try check(secondItem.id == secondID && thirdItem.id == thirdID && secondID != thirdID, "restart lost a recording")
        let local = try readWAV(secondItem)
        let remote = try readWAV(thirdItem)
        try check(local.contains { $0 > 0 } && !local.contains { $0 < 0 }, "single-sided uplink lost or contaminated")
        try check(remote.contains { $0 < 0 } && !remote.contains { $0 > 0 }, "muted uplink leaked or old stop affected new tap")

        let streaming = Completion()
        let streamID = try store.start(tap: other, number: nil, completion: streaming.receive)
        let base = ProcessInfo.processInfo.systemUptime
        for i in 0..<150 {
            let time = base + Double(i) * 0.040
            tap.append(up, side: .uplink, at: time) // Old device remains idle.
            other.append(down + down, side: .downlink, at: time)
        }
        other.finish()
        let stream = try readWAV(try await streaming.wait().get())
        try check((47_999...48_320).contains(stream.count), "streaming lost samples or changed cadence")
        try check(!stream.contains { $0 > 0 } && stream.filter { $0 < 0 }.count >= 23_900, "stream dropped or mixed across taps")
        // Keep a 1 s network gap, even when both callbacks are delivered in a burst.
        let gap = Completion()
        let gapID = try store.start(tap: other, number: nil, completion: gap.receive)
        let origin = ProcessInfo.processInfo.systemUptime
        other.append(up, side: .uplink, at: origin)
        other.append(up, side: .uplink, at: origin + 1.040)
        other.finish()
        let padded = try readWAV(try await gap.wait().get())
        try check((8319...8480).contains(padded.count), "gap shifted the audio timeline")
        try check(padded.prefix(160).contains { $0 > 0 } && padded.suffix(160).contains { $0 > 0 }
                  && padded[200..<8100].allSatisfy { $0 == 0 }, "gap did not become silence")

        try check([first, second, third, empty, overload, gap, streaming].allSatisfy { $0.results.count == 1 }, "duplicate finalization")

        let reopened = CallRecordingStore(directory: directory)
        let ids: Set<UUID> = [id, secondID, thirdID, streamID, gapID]
        try check(Set(reopened.recordings.map(\.id)) == ids, "reload lost a recording")
        guard let saved = reopened.recordings.first(where: { $0.id == id }) else { throw Failure("missing recording") }
        try check(saved.number == number && saved.url.standardizedFileURL.path == firstItem.url.standardizedFileURL.path, "reload lost metadata")
        let exported = try await verifyExports(saved, secondItem)
        try check(!FileManager.default.fileExists(atPath: exported.path), "export staging outlived the transfer")
        let beforeDelete = Set(reopened.recordings.map(\.id))
        let none = await reopened.delete(ids: [])
        try check(none.isEmpty && Set(reopened.recordings.map(\.id)) == beforeDelete, "empty selection deleted a recording")
        let failed = await reopened.delete(ids: [saved.id])
        try check(failed.isEmpty, "single deletion failed")
        try check(!FileManager.default.fileExists(atPath: saved.url.path), "delete left audio behind")
        let afterDelete = CallRecordingStore(directory: directory)
        try check(Set(afterDelete.recordings.map(\.id)) == ids.subtracting([id]), "delete was not durable or affected another recording")
        try await verifyPartialDelete(afterDelete, protected: secondItem, other: thirdItem)
        let selected: Set<UUID> = [secondID, thirdID, id, UUID()]
        let batchFailures = await afterDelete.delete(ids: selected)
        try check(batchFailures.isEmpty, "stale selection prevented batch deletion")
        for item in [secondItem, thirdItem] {
            try check(!FileManager.default.fileExists(atPath: item.url.deletingLastPathComponent().path), "batch left metadata or audio behind")
        }
        let remaining: Set<UUID> = [gapID, streamID]
        try check(Set(afterDelete.recordings.map(\.id)) == remaining, "batch changed an unrelated recording")
        let finalStore = CallRecordingStore(directory: directory)
        try check(Set(finalStore.recordings.map(\.id)) == remaining, "batch deletion did not persist")
        let finalFailures = await finalStore.delete(ids: remaining)
        try check(finalFailures.isEmpty && CallRecordingStore(directory: directory).recordings.isEmpty,
                  "select all left a recording behind")
    }

    private static func verifyPartialDelete(_ store: CallRecordingStore, protected: CallRecordingItem,
                                            other: CallRecordingItem) async throws {
        let manager = FileManager.default
        let folder = protected.url.deletingLastPathComponent().path
        let permissions = try manager.attributesOfItem(atPath: folder)[.posixPermissions] as! NSNumber
        try manager.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder)
        defer { try? manager.setAttributes([.posixPermissions: permissions], ofItemAtPath: folder) }
        // A root test runner can still remove items in a read-only directory.
        guard !manager.isWritableFile(atPath: folder) else { return }
        let failures = await store.delete(ids: [protected.id, other.id])
        try check(failures == [protected.id], "partial deletion did not report only failed items")
        try check(store.recordings.contains { $0.id == protected.id } && manager.fileExists(atPath: protected.url.path),
                  "failed deletion lost the original recording")
        try check(!store.recordings.contains { $0.id == other.id }, "failed deletion blocked other selected recordings")
    }

    private static func verifyExports(_ first: CallRecordingItem, _ second: CallRecordingItem) async throws -> URL {
        do {
            _ = try await CallRecordingExport.prepare([])
            throw Failure("exported an empty selection")
        } catch CallRecordingError.noAudio {}
        let single = try await CallRecordingExport.prepare([first])
        defer { withExtendedLifetime(single) {} }
        try check(single.urls.count == 1 && single.urls[0] != first.url, "single export exposed the library file")
        let export = try await CallRecordingExport.prepare([first, second])
        let folder = export.urls[0].deletingLastPathComponent()
        let manager = FileManager.default
        let files = try manager.contentsOfDirectory(atPath: folder.path)
        try check(files.count == 2 && Set(files) == Set(export.urls.map(\.lastPathComponent)),
                  "extra files in export or a filename collision")
        for (url, item) in zip(export.urls, [first, second]) {
            try check(url.pathExtension == "wav" && !url.lastPathComponent.contains(first.number ?? "missing"),
                      "unexpected format or phone number in filename")
            try check(try Data(contentsOf: item.url) == Data(contentsOf: url), "export changed WAV data")
            _ = try AVAudioFile(forReading: url)
        }
        try Data([0]).write(to: single.urls[0])
        try check(try Data(contentsOf: first.url) == Data(contentsOf: export.urls[0]),
                  "changing a shared file modified the recording")
        let parent = folder.deletingLastPathComponent()
        let originalFolders = try manager.contentsOfDirectory(atPath: parent.path).sorted()
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await CallRecordingExport.prepare([first, second])
        }
        do {
            _ = try await cancelled.value
            throw Failure("export ignored cancellation")
        } catch is CancellationError {}
        try check(try manager.contentsOfDirectory(atPath: parent.path).sorted() == originalFolders,
                  "cancelled export left a partial copy behind")
        let hidden = second.url.appendingPathExtension("hidden")
        try manager.moveItem(at: second.url, to: hidden)
        defer { try? manager.moveItem(at: hidden, to: second.url) }
        do {
            _ = try await CallRecordingExport.prepare([first, second])
            throw Failure("incomplete export presented as a success")
        } catch is CocoaError {}
        try check(try manager.contentsOfDirectory(atPath: parent.path).sorted() == originalFolders,
                  "failed export left a partial copy behind")
        return folder
    }
}
