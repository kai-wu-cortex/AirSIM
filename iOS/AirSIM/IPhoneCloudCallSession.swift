import AVFoundation
import CallKit
import Foundation
import UIKit
import UserNotifications

enum IPhoneCloudCallError: LocalizedError {
    case mediaUnavailable
    case microphonePermissionDenied
    case microphoneUnavailable
    case invalidAudioFormat
    case connectionClosed

    var errorDescription: String? {
        switch self {
        case .mediaUnavailable: return "来电没有可用的云端媒体凭证"
        case .microphonePermissionDenied: return "需要麦克风权限才能进行云端通话"
        case .microphoneUnavailable: return "当前没有可用的麦克风输入"
        case .invalidAudioFormat: return "无法建立云端通话音频格式"
        case .connectionClosed: return "模块云端语音连接已经断开"
        }
    }
}

enum CloudCallAudioState: Equatable, Sendable {
    case idle
    case connecting(attempt: Int, maximumAttempts: Int)
    case connected
    case degraded(String)
    case failed(String)

    var isConnected: Bool { self == .connected }
}

enum CloudAudioGraphMode: Equatable {
    case stopped, receiveOnly, duplex

    static func running(engine: Bool, receiveOnly: Bool, capture: Bool, sender: Bool) -> Self {
        guard engine else { return .stopped }
        if receiveOnly { return .receiveOnly }
        return capture && sender ? .duplex : .stopped
    }
}

enum CloudCallAudioStartupPolicy {
    static func target(outgoing: Bool, state: CallLifecycleState, earlyReady: Bool) -> CloudAudioGraphMode {
        if state == .active || (!outgoing && state == .connecting) { return .duplex }
        if outgoing && state == .connecting && earlyReady { return .receiveOnly }
        return .stopped
    }

    static func shouldMonitorMedia(answered: Bool, lifecycleState: CallLifecycleState,
                                   isOutgoing: Bool) -> Bool {
        // An accepted incoming call can lose its active ACK along with PCM.
        // Keep bounded recovery alive; outgoing early media may legitimately be absent.
        answered && (lifecycleState == .active || (!isOutgoing && lifecycleState == .connecting))
    }

    static func shouldStart(
        answered: Bool,
        mediaPrepared: Bool,
        lifecycleState: CallLifecycleState,
        isOutgoing: Bool,
        managedByCallKit: Bool,
        callKitAudioSessionActive: Bool
    ) -> Bool {
        guard answered, mediaPrepared else { return false }
        // Incoming answer already means the user accepted the call. Waiting for a
        // separate Agent "active" control can leave the call silent forever when
        // that frame is delayed or lost; start audio once CallKit is active.
        guard lifecycleState == .active || lifecycleState == .connecting else {
            return false
        }
        return !managedByCallKit || callKitAudioSessionActive
    }
}

enum CloudMediaHealthIssue: String, Equatable, Sendable {
    case connectionLost = "connection_lost"
    case downlinkStalled = "downlink_stalled"
    case downlinkSilent = "downlink_silent"
    case uplinkStalled = "uplink_stalled"
    case uplinkSilent = "uplink_silent"
    case uplinkSparse = "uplink_sparse"
}

enum CloudMediaHealthDecision: Equatable, Sendable {
    case none
    case rebuild(CloudMediaHealthIssue)
    case failed(CloudMediaHealthIssue)
}

struct CloudMediaHealthSnapshot: Equatable, Sendable {
    var firstDownlinkAt: Date?
    var lastDownlinkAt: Date?
    var lastUplinkAt: Date?
    var downlinkBytes: UInt64 = 0
    var downlinkFrames: UInt64 = 0
    var downlinkPeak: Int = 0
    var uplinkBytes: UInt64 = 0
    var uplinkFrames: UInt64 = 0
    var uplinkPeak: Int = 0
    var droppedFrames: UInt64 = 0
    var jitterBufferHighWatermark: Int = 0
    var rebuildCount: Int = 0
    var audioRoute = "unknown"
    var lastIssue: CloudMediaHealthIssue?
}

struct CloudMediaHealthTracker: Sendable {
    fileprivate static let stallInterval: TimeInterval = 2
    private static let silentFrameThreshold = 50
    private static let audiblePeakThreshold = 32

    private var windowStartedAt: Date
    private var uplinkStartedAt: Date
    private var uplinkFailureAt: Date?
    private var lastSignalAt: Date?
    // Half-second counters only. Never retain samples or use a lifetime peak
    // to judge a microphone that became silent part way through the call.
    private var recentUplink: [(bucket: Int, frames: Int)] = []
    private(set) var uplinkWarning: CloudMediaHealthIssue?
    private var consecutiveSilentFrames = 0
    private let maximumRebuilds: Int
    private(set) var snapshot = CloudMediaHealthSnapshot()

    init(startedAt: Date, maximumRebuilds: Int = 3) {
        windowStartedAt = startedAt
        uplinkStartedAt = startedAt
        self.maximumRebuilds = max(0, maximumRebuilds)
    }

    mutating func recordDownlink(
        bytes: Int,
        peak: Int,
        at timestamp: Date,
        jitterBufferFrames: Int,
        droppedFrames: Int = 0
    ) {
        guard bytes > 0 else { return }
        snapshot.firstDownlinkAt = snapshot.firstDownlinkAt ?? timestamp
        snapshot.lastDownlinkAt = timestamp
        snapshot.downlinkBytes &+= UInt64(bytes)
        snapshot.downlinkFrames &+= UInt64(max(1, bytes / 320))
        snapshot.downlinkPeak = max(snapshot.downlinkPeak, peak)
        snapshot.droppedFrames &+= UInt64(max(0, droppedFrames))
        snapshot.jitterBufferHighWatermark = max(
            snapshot.jitterBufferHighWatermark,
            max(0, jitterBufferFrames)
        )
        consecutiveSilentFrames = peak < Self.audiblePeakThreshold
            ? consecutiveSilentFrames + max(1, bytes / 320)
            : 0
    }

    mutating func recordUplink(bytes: Int, peak: Int, at timestamp: Date) {
        // Compare scalars to avoid the Date.>= runtime import on early iOS 27.2.
        let sentAt = timestamp.timeIntervalSinceReferenceDate
        guard bytes > 0, sentAt >= uplinkStartedAt.timeIntervalSinceReferenceDate,
              sentAt >= (snapshot.lastUplinkAt ?? uplinkStartedAt).timeIntervalSinceReferenceDate else { return }
        let bucket = Int(timestamp.timeIntervalSince(uplinkStartedAt) * 2)
        if recentUplink.last?.bucket != bucket {
            recentUplink.removeAll { $0.bucket < bucket - 8 }
            recentUplink.append((bucket, 0))
        }
        recentUplink[recentUplink.count - 1].frames += max(1, bytes / 320)
        if peak > 0 {
            lastSignalAt = timestamp
            if let failure = uplinkFailureAt, timestamp > failure { uplinkFailureAt = nil }
        }
        snapshot.lastUplinkAt = timestamp
        snapshot.uplinkBytes &+= UInt64(bytes)
        snapshot.uplinkFrames &+= UInt64(max(1, bytes / 320))
        snapshot.uplinkPeak = max(snapshot.uplinkPeak, peak)
    }

    mutating func markUplinkFailed(at timestamp: Date) -> Bool {
        guard uplinkFailureAt == nil else { return false }
        uplinkFailureAt = timestamp
        snapshot.lastIssue = .uplinkStalled
        return true
    }

    func presentation(_ transport: CloudCallAudioState, muted: Bool = false, held: Bool = false) -> CloudCallAudioState {
        guard transport == .connected else { return transport }
        if held { return .degraded("通话保持中") }
        if uplinkFailureAt != nil { return .failed("云端上行未恢复，已停止自动重试") }
        if muted { return transport }
        if snapshot.lastUplinkAt == nil { return .degraded("正在确认云端上行") }
        switch uplinkWarning {
        case .uplinkSilent: return .degraded("上行持续无声，请检查麦克风")
        case .uplinkSparse: return .degraded("上行音频帧不足，声音可能断续")
        default: return transport
        }
    }

    mutating func updateUplinkQuality(at now: Date, muted: Bool = false, held: Bool = false) {
        uplinkWarning = nil
        guard !muted, !held, let last = snapshot.lastUplinkAt,
              now.timeIntervalSince(last) < Self.stallInterval,
              now.timeIntervalSince(uplinkStartedAt) >= 4 else { return }
        let bucket = Int(now.timeIntervalSince(uplinkStartedAt) * 2)
        let frames = recentUplink.reduce(0) { count, item in
            count + (item.bucket >= bucket - 8 && item.bucket < bucket ? item.frames : 0)
        }
        // Four complete seconds of 20ms frames. Silence alone is advisory,
        // never a reason to rebuild a live call or change the mute state.
        if frames < 150 { uplinkWarning = .uplinkSparse }
        else if now.timeIntervalSince(lastSignalAt ?? uplinkStartedAt) >= 4 { uplinkWarning = .uplinkSilent }
    }

    mutating func recordRoute(_ route: String) {
        let normalized = route.trimmingCharacters(in: .whitespacesAndNewlines)
        snapshot.audioRoute = normalized.isEmpty ? "unknown" : normalized
    }

    func evaluate(at timestamp: Date, muted: Bool = false, held: Bool = false) -> CloudMediaHealthDecision {
        guard !held else { return .none }
        let issue: CloudMediaHealthIssue?
        let lastDownlink = snapshot.lastDownlinkAt ?? windowStartedAt
        if timestamp.timeIntervalSince(lastDownlink) >= Self.stallInterval {
            issue = .downlinkStalled
        } else {
            let lastUplink = snapshot.lastUplinkAt ?? uplinkStartedAt
            issue = !muted && snapshot.lastDownlinkAt != nil &&
                timestamp.timeIntervalSince(lastUplink) >= Self.stallInterval
                ? .uplinkStalled
                : nil
        }
        guard let issue else { return .none }
        return snapshot.rebuildCount < maximumRebuilds ? .rebuild(issue) : .failed(issue)
    }

    // Ringback and socket setup can take much longer than the stall interval.
    // Keep cumulative diagnostics and the retry budget, but never time a new
    // duplex graph from dial, or count ringback as its first received frame.
    mutating func beginDuplexWindow(at timestamp: Date) {
        windowStartedAt = timestamp
        consecutiveSilentFrames = 0
        snapshot.lastDownlinkAt = nil
        beginUplinkWindow(at: timestamp)
    }

    mutating func beginUplinkWindow(at timestamp: Date) {
        uplinkStartedAt = timestamp
        recentUplink.removeAll(keepingCapacity: true)
        lastSignalAt = nil
        uplinkWarning = nil
        snapshot.lastUplinkAt = nil
    }

    @discardableResult
    mutating func beginRebuild(for issue: CloudMediaHealthIssue, at timestamp: Date) -> Bool {
        guard snapshot.rebuildCount < maximumRebuilds else { return false }
        snapshot.rebuildCount += 1
        snapshot.lastIssue = issue
        beginDuplexWindow(at: timestamp)
        return true
    }
}

/// Scoped to a single call attempt. A completed socket write does not prove
/// delivery to the remote handset. Recover the smallest affected layer first.
struct CloudUplinkRecovery {
    enum Action: Equatable { case ignore, restartAudio, rebind, reconnect }
    private var previous: TimeInterval?
    private var attempts = 0
    private var duplexStarted: TimeInterval?
    var exhausted: Bool { attempts >= 3 }

    mutating func startedDuplex(at now: TimeInterval) { duplexStarted = now }

    mutating func next(at now: TimeInterval, remote: Bool, sentRecently: Bool,
                       graph: CloudAudioGraphMode) -> Action {
        guard !exhausted, previous.map({ now - $0 >= 4 }) ?? true else { return .ignore }
        // An ACTIVE replay may just have promoted a receive-only graph. Do not
        // immediately tear it down in response to the accompanying old report.
        if remote, graph == .duplex, let duplexStarted, now - duplexStarted < 2 { return .ignore }
        let persistent = previous.map { now - $0 < 15 } ?? false
        previous = now
        attempts += 1
        if graph != .duplex { return .restartAudio }
        if persistent { return .reconnect }
        return remote && sentRecently ? .rebind : .restartAudio
    }
}

enum CloudMediaTransport: String, Codable, CaseIterable, Sendable {
    case legacyPCM = "legacy_pcm"
    case webRTC = "webrtc"
}

enum CloudMediaTransportNegotiator {
    static func resolve(
        requested: CloudMediaTransport,
        appSupported: Set<CloudMediaTransport>,
        agentSupported: Set<CloudMediaTransport>,
        forceLegacy: Bool
    ) -> CloudMediaTransport {
        if forceLegacy { return .legacyPCM }
        if appSupported.contains(requested), agentSupported.contains(requested) {
            return requested
        }
        return .legacyPCM
    }
}

enum CloudMediaTransportPreference {
    static let requestedKey = "airsim.cloud-media-requested-transport"
    static let forceLegacyKey = "airsim.cloud-media-force-legacy-pcm"

    static func requested(defaults: UserDefaults = .standard) -> CloudMediaTransport {
        guard let rawValue = defaults.string(forKey: requestedKey) else { return .legacyPCM }
        return CloudMediaTransport(rawValue: rawValue) ?? .legacyPCM
    }

    static func forceLegacy(defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: forceLegacyKey)
    }
}

struct CloudPCMPlaybackWindow {
    static let completionType: AVAudioPlayerNodeCompletionCallbackType = .dataRendered
    private(set) var scheduledPackets = 0
    var availablePackets: Int { max(0, 2 - scheduledPackets) }
    mutating func schedulePacket() { scheduledPackets += 1 }
    mutating func didRenderPacket() { scheduledPackets = max(0, scheduledPackets - 1) }
}

/// Bounds network backlog and sends one 20 ms PCM packet at a time.
struct CloudPCMUplinkSendQueue {
    private var pending: [(pcm: Data, capturedAt: TimeInterval)] = []
    private var lastSendAt: TimeInterval?
    private var nextDeadline: TimeInterval?
    private var slowCompletion = false
    private(set) var inFlightAt: TimeInterval?
    private(set) var droppedPackets: UInt64 = 0
    var pendingPackets: Int { pending.count }

    mutating func enqueue(_ pcm: Data, at now: TimeInterval) {
        guard pcm.count == 320 else { return }
        pending.append((pcm, now))
        if pending.count > 12 {
            pending.removeFirst()
            droppedPackets &+= 1
        }
    }

    mutating func next(at now: TimeInterval, maximumFrames: Int = 1) -> Data? {
        guard inFlightAt == nil else { return nil }
        while let first = pending.first, now - first.capturedAt > 0.25 {
            pending.removeFirst()
            droppedPackets &+= 1
        }
        // A late tick followed by an on-time tick is still two audio periods.
        // Keep a 20 ms cadence without draining a backlog in a burst.
        guard !pending.isEmpty, lastSendAt.map({ now - $0 >= 0.016 }) ?? true else { return nil }
        let deadline = nextDeadline ?? now
        guard now >= deadline - 0.003 else { return nil }
        nextDeadline = (now - deadline > 0.003 ? now : deadline) + 0.020
        lastSendAt = now
        inFlightAt = now
        // Only a peer that advertises a paced PCM receiver may receive
        // multiple frames. A fast connection keeps sending 20 ms packets.
        let count = slowCompletion ? min(pending.count, max(1, min(maximumFrames, 4))) : 1
        var data = pending.removeFirst().pcm
        for _ in 1..<count { data.append(pending.removeFirst().pcm) }
        return data
    }

    mutating func complete(at now: TimeInterval? = nil) {
        if let now, let start = inFlightAt { slowCompletion = now - start >= 0.020 }
        inFlightAt = nil
    }

    mutating func discardPending() {
        droppedPackets &+= UInt64(pending.count)
        pending.removeAll(keepingCapacity: true)
    }
}

struct CloudPCMBufferedFrame {
    let sequence: UInt32
    let pcm: Data
}

enum CloudAudioBufferMode: String, CaseIterable {
    case automatic, stable, manual
    var title: String {
        switch self { case .automatic: return "自动（默认）"; case .stable: return "稳定优先"; case .manual: return "手动" }
    }
}

struct CloudAudioBufferPolicy: Equatable {
    static let modeKey = "airsim.cloud-audio-buffer-mode"
    static let millisecondsKey = "airsim.cloud-audio-buffer-ms"
    static let manualChoices = [240, 480, 720, 960]
    let mode: CloudAudioBufferMode
    let milliseconds: Int
    init(mode: CloudAudioBufferMode = .automatic, milliseconds: Int = 720) {
        self.mode = mode
        self.milliseconds = Self.manualChoices.contains(milliseconds) ? milliseconds : 720
    }
    static func current(defaults: UserDefaults = .standard) -> Self {
        Self(mode: CloudAudioBufferMode(rawValue: defaults.string(forKey: modeKey) ?? "") ?? .automatic,
             milliseconds: defaults.integer(forKey: millisecondsKey))
    }
    var minimumFrames: Int { mode == .manual ? milliseconds / 20 : mode == .stable ? 12 : 4 }
    var maximumTargetFrames: Int { mode == .manual ? minimumFrames : mode == .stable ? 36 : 12 }
    var capacity: Int { mode == .automatic ? 12 : maximumTargetFrames + 2 }
    var adaptive: Bool { mode != .manual }
}

/// Raw AirSIM PCM has no wire sequence, so callers assign monotonic arrival
/// numbers. The reserve absorbs relay bursts without ever growing unbounded.
struct CloudPCMAdaptiveJitterBuffer {
    let policy: CloudAudioBufferPolicy
    init(policy: CloudAudioBufferPolicy = .init()) {
        self.policy = policy
        targetFrameCount = policy.minimumFrames
    }
    private var frames: [UInt32: CloudPCMBufferedFrame] = [:]
    private var expectedSequence: UInt32?
    private var lastArrivalAt: Date?
    private var estimatedJitter: TimeInterval = 0
    private var stableFrames = 0
    private var missingFrames = 0
    private var lastGoodPCM: Data?
    private(set) var targetFrameCount = 4
    private(set) var isPrimed = false
    private(set) var droppedFrameCount: UInt64 = 0
    private(set) var underrunCount: UInt64 = 0
    private(set) var concealedFrameCount: UInt64 = 0
    var bufferedFrameCount: Int { frames.count }

    mutating func enqueue(sequence: UInt32, pcm: Data, arrivedAt: Date) {
        guard pcm.count == 320 else { return }
        if let expectedSequence, Int32(bitPattern: sequence &- expectedSequence) < 0 {
            droppedFrameCount &+= 1
            return
        }
        guard frames[sequence] == nil else { droppedFrameCount &+= 1; return }
        if let previous = lastArrivalAt {
            let delta = arrivedAt.timeIntervalSince(previous)
            if delta >= 0 {
                estimatedJitter += (abs(delta - 0.02) - estimatedJitter) / 16
                if policy.adaptive {
                    targetFrameCount = max(targetFrameCount, min(policy.maximumTargetFrames, policy.minimumFrames + Int(estimatedJitter / 0.02)))
                }
                stableFrames = (0.015...0.025).contains(delta) ? stableFrames + 1 : 0
                if policy.adaptive, stableFrames >= 100 {
                    targetFrameCount = max(policy.minimumFrames, targetFrameCount - 1)
                    stableFrames = 0
                    trim(to: targetFrameCount + 2)
                }
            }
        }
        lastArrivalAt = arrivedAt
        frames[sequence] = CloudPCMBufferedFrame(sequence: sequence, pcm: pcm)
        trim(to: policy.capacity)
        if !isPrimed, frames.count >= targetFrameCount { isPrimed = true }
    }

    private mutating func trim(to maximum: Int) {
        while frames.count > maximum, let oldest = frames.keys.min() {
            frames.removeValue(forKey: oldest)
            droppedFrameCount &+= 1
            if let expectedSequence, Int32(bitPattern: oldest &- expectedSequence) >= 0 {
                self.expectedSequence = oldest &+ 1
            }
        }
    }

    mutating func dequeue(maxFrames: Int) -> [CloudPCMBufferedFrame] {
        guard isPrimed, maxFrames > 0 else { return [] }
        if expectedSequence == nil { expectedSequence = frames.keys.min() }
        var ready: [CloudPCMBufferedFrame] = []
        while ready.count < maxFrames, !frames.isEmpty {
            guard let expected = expectedSequence else { break }
            if let frame = frames.removeValue(forKey: expected) {
                var pcm = frame.pcm
                if missingFrames > 0, let lastGoodPCM {
                    // Five-millisecond crossfade avoids a hard edge after concealment.
                    let previous = Self.sample(lastGoodPCM, 159) / 4
                    for i in 0..<40 {
                        Self.put(&pcm, i, (previous * (40 - i) + Self.sample(pcm, i) * i) / 40)
                    }
                }
                missingFrames = 0
                lastGoodPCM = pcm
                ready.append(CloudPCMBufferedFrame(sequence: frame.sequence, pcm: pcm))
                expectedSequence = expected &+ 1
            } else if let next = frames.keys.min(), next > expected {
                let gap = Int(next - expected)
                guard gap <= 3, let lastGoodPCM else {
                    // A long outage must resynchronise instead of replaying stale speech.
                    droppedFrameCount &+= UInt64(gap)
                    expectedSequence = next
                    continue
                }
                // Short cellular packet loss: conceal each missing 20 ms frame
                // instead of jumping the playout clock and producing a click.
                var cursor = expected
                for _ in 0..<gap where ready.count < maxFrames {
                    missingFrames += 1
                    concealedFrameCount &+= 1
                    ready.append(CloudPCMBufferedFrame(
                        sequence: cursor,
                        pcm: Self.concealmentFrame(from: lastGoodPCM, missing: missingFrames)
                    ))
                    cursor &+= 1
                }
                expectedSequence = cursor > expected ? cursor : next
            } else { break }
        }
        if ready.isEmpty, frames.isEmpty {
            underrunCount &+= 1
            missingFrames += 1
            stableFrames = 0
            if missingFrames <= 2, let lastGoodPCM, let expectedSequence {
                concealedFrameCount &+= 1
                // Arrival ordinals aren't wire sequence numbers: do not advance on concealment.
                ready.append(CloudPCMBufferedFrame(
                    sequence: expectedSequence,
                    pcm: Self.concealmentFrame(from: lastGoodPCM, missing: missingFrames)
                ))
            } else {
                notePlaybackUnderrun()
            }
        }
        return ready
    }

    private static func concealmentFrame(from lastGoodPCM: Data, missing: Int) -> Data {
        var pcm = Data(repeating: 0, count: 320)
        let gain = missing <= 1 ? 0.5 : (missing == 2 ? 0.2 : 0.1)
        for i in 0..<160 {
            Self.put(&pcm, i, Int(Double(Self.sample(lastGoodPCM, i)) * gain * (1 - Double(i) / 320)))
        }
        return pcm
    }

    mutating func notePlaybackUnderrun() {
        if policy.adaptive { targetFrameCount = min(policy.maximumTargetFrames, targetFrameCount + 1) }
        stableFrames = 0
        isPrimed = false
    }

    private static func sample(_ pcm: Data, _ index: Int) -> Int {
        Int(Int16(bitPattern: UInt16(pcm[index * 2]) | UInt16(pcm[index * 2 + 1]) << 8))
    }
    private static func put(_ pcm: inout Data, _ index: Int, _ value: Int) {
        let bits = UInt16(bitPattern: Int16(clamping: value))
        pcm[index * 2] = UInt8(truncatingIfNeeded: bits)
        pcm[index * 2 + 1] = UInt8(truncatingIfNeeded: bits >> 8)
    }

    mutating func reset() { self = CloudPCMAdaptiveJitterBuffer(policy: policy) }
}

enum CloudCallRetryPolicy {
    /// CallKit 激活音频会话与 AVAudioEngine 可用之间会有短暂竞争；覆盖约 12 秒，
    /// 同时限制重试次数，避免真实权限错误形成后台空转。
    static let audioDelays: [TimeInterval] = [0, 0.35, 0.8, 1.5, 3, 6]
    static let reconnectDelays: [TimeInterval] = [0.4, 1, 2, 4]

    static func shouldRetryAudio(after error: Error) -> Bool {
        if case IPhoneCloudCallError.microphonePermissionDenied = error { return false }
        return true
    }
}

@MainActor
enum CloudCallRecoveryCoordinator {
    static func run(delays: [TimeInterval], isCurrent: () -> Bool,
                    connect: (Int) async throws -> Void,
                    connected: () -> Void, failed: (Error) -> Void) async {
        var lastError: Error = IPhoneCloudCallError.connectionClosed
        for (index, delay) in delays.enumerated() {
            guard !Task.isCancelled, isCurrent() else { return }
            if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
            guard !Task.isCancelled, isCurrent() else { return }
            do {
                try await connect(index)
                guard !Task.isCancelled, isCurrent() else { return }
                connected()
                return
            } catch {
                guard !Task.isCancelled, isCurrent() else { return }
                lastError = error
            }
        }
        guard !Task.isCancelled, isCurrent() else { return }
        failed(lastError)
    }
}

enum CloudCallAnswerPolicy {
    // Agent 的 ATA 最长会等待约 5 秒；重发间隔不能形成高频控制帧风暴。
    // The initial in-band answer is sent synchronously when the socket opens.
    static let confirmationDelays: [TimeInterval] = [3, 3, 4, 5]

    static func isAcknowledged(status: String) -> Bool {
        status == "answer_ok" || status == "active"
    }
}

/// One authenticated call attempt. The carrier can be active before the iPhone
/// owns its new media socket, and an Agent reconnect drops its old PCM pump.
/// Reuse the original command ID for both paths, including after a socket reset.
@MainActor
final class CloudCallMediaBinding {
    enum Trigger { case socketReady, agentReady, uplinkRebind, retry }
    let answer: CloudCallControlEnvelope
    let recordingTap = CallRecordingTap()
    var isMuted: Bool
    var carrierHeld = false
    var uplinkRecovery = CloudUplinkRecovery()
    var acknowledged = false
    var abandoned = false
    private var sentOnSocket = false

    init(answer: CloudCallControlEnvelope, initiallyMuted: Bool = false) {
        self.answer = answer
        isMuted = initiallyMuted
    }

    func beginSocket() {
        sentOnSocket = false
        acknowledged = false
    }

    func takeAnswer(for trigger: Trigger) -> CloudCallControlEnvelope? {
        guard !abandoned else { return nil }
        switch trigger {
        case .socketReady where sentOnSocket, .retry where acknowledged: return nil
        default: break
        }
        sentOnSocket = true
        return answer
    }
}

enum CloudCallTerminationCoordinator {
    static func finish(
        closeMedia: () async -> Void,
        enqueuePersistentControl: () async -> Void
    ) async {
        await closeMedia()
        await enqueuePersistentControl()
    }
}

struct CloudPCMControlMessage: Equatable, Sendable {
    func reportsUplinkStall(for answer: CloudCallControlEnvelope, state: CallLifecycleState) -> Bool {
        status == "uplink_stalled" && state == .active && action == nil &&
            callID == answer.callID && callUUID?.lowercased() == answer.callUUID.lowercased() &&
            generation == answer.generation
    }

    // Released U30Air R21 uses early_media; v1-capable agents use the new name.
    // Both must prove the same complete call identity and neither means ACTIVE.
    func authorizesEarlyMedia(callID: String, uuid: UUID, generation: UInt64,
                              outgoing: Bool, state: CallLifecycleState) -> Bool {
        ["early_media", "early_media_ready_v1"].contains(status)
            && outgoing && state == .connecting
            && exactlyMatches(callID: callID, uuid: uuid, generation: generation)
    }

    func exactlyMatches(callID: String, uuid: UUID, generation: UInt64) -> Bool {
        self.callID == callID && self.callUUID?.lowercased() == uuid.uuidString.lowercased()
            && self.generation == generation
    }
    /// Whether a failure status is about this call's answer: full identity, and no other
    /// action. The AVF agent answers Relay events it cannot attribute with an
    /// identity-less `action_error`, which must not fail the answer.
    func identifiesAnswer(callID: String, uuid: UUID, generation: UInt64) -> Bool {
        exactlyMatches(callID: callID, uuid: uuid, generation: generation) && (action == nil || action == "answer")
    }
    func matches(callID: String, uuid: UUID, generation: UInt64) -> Bool {
        (self.callID == nil || self.callID == callID)
            && (callUUID == nil || callUUID?.lowercased() == uuid.uuidString.lowercased())
            && (self.generation == nil || self.generation == generation)
    }
    let status: String
    let message: String?
    let action: String?
    let callID: String?
    let callUUID: String?
    let generation: UInt64?
    let commandID: String?
    let traceID: String?
    let downlinkBytes: UInt64?
    let downlinkFrames: UInt64?
    let downlinkPeak: UInt64?
    /// Which side a Relay `peer_connected` event is about ("agent" is Android).
    var role: String? = nil
    var carrierState: String? = nil
    var uplinkBundleFrames: Int? = nil

    func uplinkFrameLimit(callID: String, uuid: UUID, generation: UInt64) -> Int {
        guard status == "active", action == nil,
              exactlyMatches(callID: callID, uuid: uuid, generation: generation),
              let count = uplinkBundleFrames, (1...4).contains(count) else { return 1 }
        return count
    }

    private struct Payload: Decodable {
        let carrierState: String?
        let uplinkBundleFrames: Int?
        let status: String?
        let event: String?
        let role: String?
        let message: String?
        let action: String?
        let callID: String?
        let callUUID: String?
        let generation: UInt64?
        let commandID: String?
        let traceID: String?
        let downlinkBytes: UInt64?
        let downlinkFrames: UInt64?
        let downlinkPeak: UInt64?

        enum CodingKeys: String, CodingKey {
            case status, event, message, role
            case carrierState = "carrier_state"
            case uplinkBundleFrames = "uplink_bundle_frames"
            case action, generation
            case callID = "call_id"
            case callUUID = "call_uuid"
            case commandID = "command_id"
            case traceID = "trace_id"
            case downlinkBytes = "downlink_bytes"
            case downlinkFrames = "downlink_frames"
            case downlinkPeak = "downlink_peak"
        }
    }

    static func decode(_ text: String) throws -> CloudPCMControlMessage? {
        guard let data = text.data(using: .utf8) else { return nil }
        let payload = try JSONDecoder().decode(Payload.self, from: data)
        guard let status = payload.status ?? payload.event else { return nil }
        return CloudPCMControlMessage(
            status: status,
            message: payload.message,
            action: payload.action,
            callID: payload.callID,
            callUUID: payload.callUUID,
            generation: payload.generation,
            commandID: payload.commandID,
            traceID: payload.traceID,
            downlinkBytes: payload.downlinkBytes,
            downlinkFrames: payload.downlinkFrames,
            downlinkPeak: payload.downlinkPeak,
            role: payload.role,
            carrierState: payload.carrierState,
            uplinkBundleFrames: payload.uplinkBundleFrames
        )
    }

    var traceFields: [String: String] {
        var fields: [String: String] = [:]
        if let action { fields["action"] = action }
        if let callID { fields["call_id"] = callID }
        if let callUUID { fields["call_uuid"] = callUUID }
        if let generation { fields["generation"] = String(generation) }
        if let commandID { fields["command_id"] = commandID }
        if let traceID { fields["trace_id"] = traceID }
        return fields
    }
}

struct CloudCallControlEnvelope: Codable, Equatable, Sendable {
    let action: String
    let callID: String
    let callUUID: String
    let generation: UInt64
    let commandID: String
    let traceID: String
    var earlyMediaVersion: Int? = 1
    var audioBufferVersion: Int? = nil
    var audioBufferMode: String? = nil
    var audioBufferMilliseconds: Int? = nil

    enum CodingKeys: String, CodingKey {
        case earlyMediaVersion = "early_media_version"
        case audioBufferVersion = "audio_buffer_version"
        case audioBufferMode = "audio_buffer_mode"
        case audioBufferMilliseconds = "audio_buffer_ms"
        case action, generation
        case callID = "call_id"
        case callUUID = "call_uuid"
        case commandID = "command_id"
        case traceID = "trace_id"
    }
}

struct CloudCallControlCredentials: Equatable, Sendable {
    let relayURL: String
    let deviceID: String
    let deviceSecret: String
}

struct CloudCallControlReceipt: Decodable, Equatable, Sendable {
    struct Result: Decodable, Equatable, Sendable {
        let ended: Bool?
        let modemConfirmed: Bool?
        let androidConfirmed: Bool?
        let clccAttempts: Int?
        let lastCLCC: String?

        enum CodingKeys: String, CodingKey {
            case ended
            case modemConfirmed = "modem_confirmed"
            case androidConfirmed = "android_confirmed"
            case clccAttempts = "clcc_attempts"
            case lastCLCC = "last_clcc"
        }
    }

    let accepted: Bool?
    let commandID: String
    let status: String
    let agentConnected: Bool?
    let rescueCommandID: String?
    let result: Result?
    let error: String?

    enum CodingKeys: String, CodingKey {
        case accepted, status, result, error
        case commandID = "command_id"
        case agentConnected = "agent_connected"
        case rescueCommandID = "rescue_command_id"
    }

    var isFinal: Bool {
        status == "completed" || status == "failed" || status == "expired"
    }

    var terminationConfirmed: Bool {
        status == "completed" && result?.ended == true
            && (result?.modemConfirmed == true || result?.androidConfirmed == true)
    }

    var confirmationPhase: String {
        let backend = result?.modemConfirmed == true ? "modem_confirmed" : "android_confirmed"
        return rescueCommandID == nil ? backend : "rescue_\(backend)"
    }
}

enum CloudCallControlClientError: LocalizedError {
    case invalidRelayURL
    case invalidResponse
    case rejected(String)
    case timeout
    /// HTTP 429 or 5xx: the Relay itself is out of capacity or failing, not this request.
    case relayUnavailable(status: Int, detail: String?)

    static func from(statusCode: Int, detail: String?) -> CloudCallControlClientError {
        if statusCode == 429 || statusCode >= 500 { return .relayUnavailable(status: statusCode, detail: detail) }
        return .rejected(detail ?? rejectionMessage(statusCode))
    }

    private static func rejectionMessage(_ statusCode: Int) -> String {
        "Relay 拒绝了通话控制（HTTP \(statusCode)）"
    }

    var errorDescription: String? {
        switch self {
        case .invalidRelayURL: return "Relay 地址无效"
        case .invalidResponse: return "Relay 返回了无效的通话控制响应"
        case let .rejected(message): return message
        case .timeout: return "等待 Agent 确认通话控制超时"
        case let .relayUnavailable(status, detail): return detail ?? Self.rejectionMessage(status)
        }
    }
}

enum CloudCallControlClient {
    private struct Submission: Encodable {
        let action: String
        let callID: String
        let callUUID: String
        let generation: UInt64
        let commandID: String
        let traceID: String
        let owner = "iphone"
        let deviceID: String
        let deviceSecret: String

        enum CodingKeys: String, CodingKey {
            case action, generation, owner
            case callID = "call_id"
            case callUUID = "call_uuid"
            case commandID = "command_id"
            case traceID = "trace_id"
            case deviceID = "device_id"
            case deviceSecret = "device_secret"
        }
    }

    static func submissionRequest(
        envelope: CloudCallControlEnvelope,
        credentials: CloudCallControlCredentials
    ) throws -> URLRequest {
        guard let url = RelayEndpoint.url(
            base: credentials.relayURL,
            path: "/v2/calls/\(envelope.callUUID)/actions"
        ) else { throw CloudCallControlClientError.invalidRelayURL }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 8
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(Submission(
            action: envelope.action,
            callID: envelope.callID,
            callUUID: envelope.callUUID,
            generation: envelope.generation,
            commandID: envelope.commandID,
            traceID: envelope.traceID,
            deviceID: credentials.deviceID,
            deviceSecret: credentials.deviceSecret
        ))
        return request
    }

    static func resultRequest(
        envelope: CloudCallControlEnvelope,
        credentials: CloudCallControlCredentials
    ) throws -> URLRequest {
        guard let url = RelayEndpoint.url(
            base: credentials.relayURL,
            path: "/v2/calls/\(envelope.callUUID)/actions/\(envelope.commandID)"
        ) else { throw CloudCallControlClientError.invalidRelayURL }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 8
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("Bearer \(credentials.deviceSecret)", forHTTPHeaderField: "Authorization")
        request.setValue(credentials.deviceID, forHTTPHeaderField: "X-AirSIM-Device-ID")
        return request
    }

    static func submit(
        envelope: CloudCallControlEnvelope,
        credentials: CloudCallControlCredentials,
        session: URLSession = URLSession(configuration: .ephemeral)
    ) async throws -> CloudCallControlReceipt {
        try await execute(
            submissionRequest(envelope: envelope, credentials: credentials),
            session: session,
            acceptedStatusCodes: 200...202
        )
    }

    static func awaitFinalReceipt(
        envelope: CloudCallControlEnvelope,
        credentials: CloudCallControlCredentials,
        session: URLSession = URLSession(configuration: .ephemeral),
        timeout: TimeInterval = 30
    ) async throws -> CloudCallControlReceipt {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let receipt: CloudCallControlReceipt = try await execute(
                resultRequest(envelope: envelope, credentials: credentials),
                session: session,
                acceptedStatusCodes: 200...200
            )
            if receipt.isFinal { return receipt }
            try await Task.sleep(for: .milliseconds(250))
        }
        throw CloudCallControlClientError.timeout
    }

    private static func execute<T: Decodable>(
        _ request: URLRequest,
        session: URLSession,
        acceptedStatusCodes: ClosedRange<Int>
    ) async throws -> T {
        let (data, response) = try await RelayEgressGate.shared.send(request, using: session)
        guard let http = response as? HTTPURLResponse else {
            throw CloudCallControlClientError.invalidResponse
        }
        guard acceptedStatusCodes.contains(http.statusCode) else {
            let detail = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["error"] as? String
            throw CloudCallControlClientError.from(statusCode: http.statusCode, detail: detail)
        }
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw CloudCallControlClientError.invalidResponse
        }
    }
}

/// Progress belongs to an actual cloud session, not to a CallKit presentation.
/// It never rewrites caller names and fences all callbacks by the complete attempt.
@MainActor
final class CloudAnswerProgressCoordinator {
    var onProgress: ((CloudAnswerProgress?) -> Void)?
    var onFailure: ((CloudAnswerFailure, IncomingVoIPCall) -> Void)?
    var onFailureDecided: ((CloudAnswerFailure, IncomingVoIPCall) -> Void)?
    var isCurrent: (IncomingVoIPCall) -> Bool = { _ in true }
    private let history: UserDefaults
    private let failureHold: Duration
    private(set) var progress: CloudAnswerProgress?
    private var call: IncomingVoIPCall?
    private var lastAttempt: IncomingVoIPCall?
    private var ticker: Task<Void, Never>?
    private var failureTask: Task<Void, Never>?
    private var operationID = UUID()

    init(history: UserDefaults = .standard, failureHold: Duration = .seconds(2)) {
        self.history = history
        self.failureHold = failureHold
    }

    static func sameAttempt(_ left: IncomingVoIPCall, _ right: IncomingVoIPCall) -> Bool {
        left.uuid == right.uuid && left.callID == right.callID
            && left.generation == right.generation && left.agentID == right.agentID
    }

    /// Called only after IPhoneCloudCallSession owns an incoming cloud answer.
    func begin(for incoming: IncomingVoIPCall, at now: Date = Date()) {
        guard incoming.authenticatedMediaURL != nil, !incoming.isVirtual, !incoming.isOutgoing,
              isCurrent(incoming) else { return }
        if let lastAttempt, Self.sameAttempt(lastAttempt, incoming) { return }
        cancel()
        lastAttempt = incoming
        call = incoming
        var value = CloudAnswerProgress(startedAt: now)
        value.apply(.cloudAnswerStarted, at: now)
        progress = value
        onProgress?(value)
        let operation = operationID
        ticker = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self, self.operationID == operation else { return }
                self.tick(at: Date())
            }
        }
    }

    func cancel() {
        clear()
        lastAttempt = nil
    }

    func apply(_ signal: CloudAnswerSignal, for incoming: IncomingVoIPCall, at now: Date = Date()) {
        guard let call, Self.sameAttempt(call, incoming), isCurrent(call),
              var value = progress, !value.isFinished else { return }
        value.apply(signal, at: now)
        progress = value
        resolve(at: now)
    }

    func tick(at now: Date) {
        guard let call, var value = progress, !value.isFinished else { return }
        guard isCurrent(call) else { cancel(); return }
        value.tick(at: now)
        progress = value
        resolve(at: now)
    }

    private func resolve(at now: Date) {
        guard let value = progress, let call else { return }
        if let connectedAt = value.connectedAt {
            CloudAnswerDurationHistory.record(connectedAt.timeIntervalSince(value.startedAt), defaults: history)
            clear()
        } else if let failure = value.failure {
            ticker?.cancel(); ticker = nil
            if failure == .answeredElsewhere { clear(); return }
            onFailureDecided?(failure, call)
            onProgress?(value)
            let operation = operationID
            failureTask = Task { @MainActor [weak self, failureHold] in
                try? await Task.sleep(for: failureHold)
                guard !Task.isCancelled, let self, self.operationID == operation,
                      self.isCurrent(call) else { return }
                self.clear()
                self.onFailure?(failure, call)
            }
        } else {
            onProgress?(value)
        }
    }

    private func clear() {
        operationID = UUID()
        ticker?.cancel(); ticker = nil
        failureTask?.cancel(); failureTask = nil
        progress = nil
        call = nil
        onProgress?(nil)
    }
}

/// Tells the user why a cloud answer failed once the system call screen is gone.
enum CloudAnswerFailureNotifier {
    static let identifier = "airsim.cloud-answer-failure"
    static let event = "cloud_answer_failed"

    static func content(for failure: CloudAnswerFailure) -> UNMutableNotificationContent {
        let content = UNMutableNotificationContent()
        content.title = "通话未接通"
        content.body = failure.advice.map { "\(failure.title)：\($0)" } ?? failure.title
        content.sound = .default
        content.userInfo = ["event": event]
        return content
    }

    /// The app hides notifications it does not know while it is open. This one carries
    /// the reason and the advice, which the call screen no longer shows by then.
    static func presentsInForeground(_ userInfo: [AnyHashable: Any]) -> Bool {
        userInfo["event"] as? String == event
    }

    static func post(_ failure: CloudAnswerFailure) {
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: identifier, content: content(for: failure), trigger: nil))
    }
}

/// iPhone 的公网 PCM 回退会话。PushKit 媒体密钥只保存在内存中；
/// CallKit 激活 AVAudioSession 后才启动麦克风和播放，控制 WebSocket 可提前接听模块来电。
@MainActor
final class IPhoneCloudCallSession {
    static let shared = IPhoneCloudCallSession()

    private let media = IPhoneCloudCallMediaBridge()
    private(set) var call: IncomingVoIPCall?
    private(set) var answered = false
    private(set) var lifecycleState: CallLifecycleState = .idle
    // Playback and Agent stats describe RX only. Every path to the status
    // badge (including an already-running graph) goes through the TX gate.
    private var transportAudioState: CloudCallAudioState = .idle {
        didSet { refreshAudioState() }
    }
    private var carrierHeld: Bool { mediaBinding?.carrierHeld == true }
    private func refreshAudioState() {
        let state = mediaHealthTracker?.presentation(transportAudioState, muted: isMuted, held: carrierHeld)
            ?? transportAudioState
        if audioState != state { audioState = state }
    }
    private(set) var audioState: CloudCallAudioState = .idle {
        didSet {
            guard audioState != oldValue else { return }
            onAudioStateChange?(audioState)
        }
    }
    private(set) var mediaHealthSnapshot = CloudMediaHealthSnapshot() {
        didSet { onMediaHealthChange?(mediaHealthSnapshot) }
    }
    var onAudioStateChange: ((CloudCallAudioState) -> Void)?
    var onMediaHealthChange: ((CloudMediaHealthSnapshot) -> Void)?
    var onLifecycleEvent: ((CallLifecycleEvent) -> Void)?
    private var audioRetryTask: Task<Void, Never>?
    private var audioRetryID = UUID()
    private var reconnectTask: Task<Void, Never>?
    private var reconnectID = UUID()
    private var mediaHealthTask: Task<Void, Never>?
    private var mediaHealthID = UUID()
    private var mediaHealthTracker: CloudMediaHealthTracker?
    private var answerRetryTask: Task<Void, Never>?
    private var answerRetryGeneration = 0
    private var mediaBinding: CloudCallMediaBinding?
    var isMuted: Bool { mediaBinding?.isMuted ?? false }
    var recordingTap: CallRecordingTap? {
        hasActiveCall && media.graphMode == .duplex ? mediaBinding?.recordingTap : nil
    }
    private var carrierEarlyMediaEnabled = true
    private var earlyMediaReady = false
    private var earlyPlaybackNotified = false
    private(set) var earlyMediaUnavailable = false
    var isReceivingEarlyMedia: Bool { call?.isOutgoing == true && lifecycleState == .connecting && earlyMediaReady }
    var earlyMediaAudible: Bool { isReceivingEarlyMedia && media.isAudioRunning && media.hasReceivedDownlink }
    var onEarlyPlayback: (() -> Void)?
    var onAudioEngineStarted: (() -> Void)?
    /// Progress after selecting the cloud route, presented inside the app.
    let answerProgress: CloudAnswerProgressCoordinator
    var onAnswerProgress: ((CloudAnswerProgress?) -> Void)? {
        get { answerProgress.onProgress }
        set { answerProgress.onProgress = newValue }
    }

    var isPrepared: Bool { call != nil && media.isConnected }
    var hasActiveCall: Bool { call != nil && answered && lifecycleState == .active }
    private var targetGraph: CloudAudioGraphMode {
        CloudCallAudioStartupPolicy.target(outgoing: call?.isOutgoing == true, state: lifecycleState,
                                           earlyReady: carrierEarlyMediaEnabled && earlyMediaReady)
    }
    private var canAttemptAudio: Bool {
        guard let call, mediaBinding?.abandoned == false,
              !WatchCallCoordinator.shared.ownsMedia(callID: call.callID) else { return false }
        let callKit = CallKitController.shared
        return CloudCallAudioStartupPolicy.shouldStart(
            answered: answered, mediaPrepared: isPrepared, lifecycleState: lifecycleState,
            isOutgoing: call.isOutgoing, managedByCallKit: callKit.managesCurrentCall,
            callKitAudioSessionActive: callKit.audioSessionIsActive)
    }
    var isRecovering: Bool { reconnectTask != nil }
    var isAudioRunning: Bool { media.isAudioRunning }

    private init() {
        answerProgress = CloudAnswerProgressCoordinator()
        answerProgress.isCurrent = { [weak self] incoming in
            guard let self, let call = self.call, self.answered else { return false }
            return CloudAnswerProgressCoordinator.sameAttempt(call, incoming)
        }
        answerProgress.onFailure = { [weak self] failure, incoming in
            self?.finishFailedAnswer(failure, for: incoming)
        }
        answerProgress.onFailureDecided = { [weak self] _, incoming in
            self?.abandonAnswer(for: incoming.uuid)
        }
        media.onConnectionLost = { connection in
            Task { @MainActor in
                let session = IPhoneCloudCallSession.shared
                guard session.call != nil, session.media.isCurrentConnection(connection) else { return }
                session.requestMediaRebuild(.connectionLost)
            }
        }
        media.onControl = { control, connection in
            Task { @MainActor in
                let session = IPhoneCloudCallSession.shared
                let status = control.status
                let relayStatuses = ["action_queued", "action_forwarded", "peer_connected", "owner_claimed"]
                // Never suspend between receiving a control and promoting the audio graph.
                Task {
                    await AgentVerboseTraceRecorder.shared.recordEvent(
                        source: relayStatuses.contains(status) ? "RELAY" : "AGENT",
                        category: relayStatuses.contains(status) ? "relay" : "cloud-call-control",
                        phase: status,
                        title: control.action.map { "通话控制 · \($0)" } ?? "云端通话状态",
                        detail: control.message ?? "",
                        fields: control.traceFields,
                        isFailure: status == "action_error"
                    )
                }
                guard let call = session.call, session.media.isCurrentConnection(connection),
                      control.matches(callID: call.callID, uuid: call.uuid, generation: call.generation) else { return }
                session.answerProgress.apply(.control(
                    status: status, role: control.role,
                    identified: control.identifiesAnswer(callID: call.callID, uuid: call.uuid, generation: call.generation)
                ), for: call)
                switch status {
                case "early_media", "early_media_ready_v1":
                    // New capability requires all identity fields (legacy controls
                    // without them cannot authorize pre-connect media).
                    guard CarrierRingbackPreference.allowsReceiveOnly(enabled: session.carrierEarlyMediaEnabled,
                        outgoing: call.isOutgoing, state: session.lifecycleState), control.authorizesEarlyMedia(callID: call.callID, uuid: call.uuid,
                        generation: call.generation, outgoing: call.isOutgoing, state: session.lifecycleState) else { return }
                    session.earlyMediaReady = true
                    session.earlyMediaUnavailable = false
                    if CallKitController.shared.audioSessionIsActive { session.startAudioWithRetry() }
                case "early_media_unavailable":
                    guard call.isOutgoing, session.lifecycleState == .connecting,
                          control.exactlyMatches(callID: call.callID, uuid: call.uuid, generation: call.generation) else { return }
                    session.earlyMediaReady = false
                    session.earlyMediaUnavailable = true
                    session.stopAudio()
                case _ where CloudCallAnswerPolicy.isAcknowledged(status: status):
                    guard session.answered, session.mediaBinding?.abandoned == false,
                          session.lifecycleState == .connecting || session.lifecycleState == .active else { return }
                    session.confirmAnswer()
                    if status == "active" {
                        if control.exactlyMatches(callID: call.callID, uuid: call.uuid, generation: call.generation),
                           control.action == nil {
                            session.media.configureUplink(limit: control.uplinkFrameLimit(
                                callID: call.callID, uuid: call.uuid, generation: call.generation), connection: connection)
                            let held = control.carrierState == "held"
                            if session.carrierHeld != held {
                                session.mediaBinding?.carrierHeld = held
                                session.media.setMuted(held || session.isMuted)
                                session.mediaHealthTracker?.beginDuplexWindow(at: Date())
                                session.publishMediaHealth()
                            }
                        }
                        session.earlyMediaReady = false
                        if session.lifecycleState != .active {
                            // Fence any pending ringback retry, not an incoming call's existing duplex graph.
                            if call.isOutgoing { session.stopAudio() }
                            session.emitLifecycle(.active, source: .agent, traceID: control.traceID)
                        }
                        session.startAudioWithRetry()
                    }
                case "uplink_stalled":
                    guard let binding = session.mediaBinding,
                          control.reportsUplinkStall(for: binding.answer, state: session.lifecycleState) else { return }
                    session.recoverUplink(remote: true)
                case "agent_ready":
                    session.media.configureUplink(limit: 1, connection: connection)
                    if session.answered, let answer = session.mediaBinding?.takeAnswer(for: .agentReady) {
                        session.media.sendControl(answer)
                    }
                case "ownership_lost":
                    session.emitLifecycle(.ended, source: .relay, traceID: control.traceID)
                    CallKitController.shared.reportCurrentCallEnded(reason: .answeredElsewhere)
                    session.stop()
                case "rejected", "ended", "remote_ended":
                    session.emitLifecycle(
                        .ended,
                        source: status == "remote_ended" ? .relay : .agent,
                        traceID: control.traceID
                    )
                    CallKitController.shared.reportCurrentCallEnded(reason: .remoteEnded)
                    session.stop()
                case "pcm_recovering":
                    session.transportAudioState = .connecting(
                        attempt: 1,
                        maximumAttempts: CloudCallRetryPolicy.reconnectDelays.count
                    )
                case "pcm_stats":
                    if (control.downlinkBytes ?? 0) > 0, session.media.graphMode == .duplex {
                        session.transportAudioState = .connected
                    }
                default:
                    break
                }
            }
        }
        media.onDownlinkPlayback = { connection in
            Task { @MainActor in
                let session = IPhoneCloudCallSession.shared
                if session.media.isCurrentConnection(connection), session.earlyMediaAudible, !session.earlyPlaybackNotified {
                    session.earlyPlaybackNotified = true
                    session.onEarlyPlayback?()
                }
                if session.media.isCurrentConnection(connection), session.hasActiveCall, session.media.graphMode == .duplex {
                    session.transportAudioState = .connected
                }
                // Voice arriving is proof of connection even if ACTIVE was lost in a reconnect.
                if session.media.isCurrentConnection(connection), let call = session.call {
                    session.answerProgress.apply(.downlinkAudio, for: call)
                }
            }
        }
        media.onDownlinkFrame = { bytes, peak, jitterBufferFrames, droppedFrames, connection in
            Task { @MainActor in
                let session = IPhoneCloudCallSession.shared
                guard session.call != nil, session.media.isCurrentConnection(connection) else { return }
                session.mediaHealthTracker?.recordDownlink(
                    bytes: bytes,
                    peak: peak,
                    at: Date(),
                    jitterBufferFrames: jitterBufferFrames,
                    droppedFrames: droppedFrames
                )
                session.publishMediaHealth()
            }
        }
        media.onUplinkFrame = { bytes, peak, connection, generation, completedAt in
            Task { @MainActor in
                let session = IPhoneCloudCallSession.shared
                guard session.call != nil, session.media.isCurrentUplink(connection, generation: generation) else { return }
                session.mediaHealthTracker?.recordUplink(bytes: bytes, peak: peak, at: completedAt)
                session.publishMediaHealth()
            }
        }
    }

    func answer(_ incoming: IncomingVoIPCall) async throws {
        guard let url = incoming.authenticatedMediaURL else {
            throw IPhoneCloudCallError.mediaUnavailable
        }
        // CallKit owns the shared AVAudioSession after didActivate. Re-setting its
        // category from the cloud answer backend makes iOS deactivate the system
        // call audio a moment after answer. Configure only before CallKit activates.
        if !CallKitController.shared.audioSessionIsActive {
            try media.prepareForCallKit()
        }
        let callChanged = call.map { !CloudAnswerProgressCoordinator.sameAttempt($0, incoming) } ?? true
        if callChanged {
            if call != nil { stop() }
            media.configureAudioBuffer(CloudAudioBufferPolicy.current())
            guard let answer = media.controlEnvelope(action: "answer", call: incoming) else {
                throw IPhoneCloudCallError.mediaUnavailable
            }
            mediaBinding = CloudCallMediaBinding(answer: answer,
                initiallyMuted: CallKitController.shared.isMutedForCloudCall(incoming))
        }
        guard let binding = mediaBinding, !binding.abandoned else { return }
        if !callChanged, hasActiveCall {
            if media.isConnected { startAudioWithRetry() }
            else { requestMediaRebuild(.connectionLost) }
            return
        }
        call = incoming
        answered = true
        emitLifecycle(.connecting, source: .callKit)
        transportAudioState = .connecting(attempt: 1, maximumAttempts: CloudCallRetryPolicy.audioDelays.count)
        if callChanged { carrierEarlyMediaEnabled = CarrierRingbackPreference.isEnabled(); earlyMediaReady = false; earlyPlaybackNotified = false; earlyMediaUnavailable = false }
        if callChanged || mediaHealthTracker == nil {
            mediaHealthTracker = CloudMediaHealthTracker(startedAt: Date(), maximumRebuilds: 3)
            mediaHealthTracker?.recordRoute(media.audioRouteDescription)
            publishMediaHealth()
        }
        // The cloud's time limit starts here, not while a local route was tried first.
        answerProgress.begin(for: incoming)
        // Submitting answer must not wait for the media WebSocket. Relay can
        // forward the answer while the PCM socket is still connecting; otherwise
        // CallKit sits with an active audio session for tens of seconds and iOS
        // eventually deactivates it.
        submitEarlyAnswer(incoming, binding: binding)
        if callChanged || !media.isConnected {
            binding.beginSocket()
            media.stop()
            do {
                try await media.connect(to: url)
            } catch {
                // 系统接听动作不能因为第一次 WebSocket 建连抖动而直接失败。
                // 保留同一通话并在后台有界重连，成功后再补发 answer 控制帧。
                guard mediaBinding === binding, answered else { return }
                requestMediaRebuild(.connectionLost)
                return
            }
        }
        guard mediaBinding === binding, answered else { return }
        scheduleAnswerConfirmation()
    }

    /// Ends a failed cloud answer. Android ends the carrier call only when the failure
    /// says so (a refused call keeps ringing; another device's answer is never ended).
    private func finishFailedAnswer(_ failure: CloudAnswerFailure, for incoming: IncomingVoIPCall) {
        let uuid = incoming.uuid
        guard let call, answered, CloudAnswerProgressCoordinator.sameAttempt(call, incoming) else { return }
        let callKit = CallKitController.shared
        guard CloudAnswerProgressPolicy.mayEnd(failed: uuid, systemCall: callKit.currentSystemCallUUID,
                                               sessionCall: call.uuid) else { return }
        let envelope = failure.endsAndroidCall ? media.controlEnvelope(action: "end", call: call) : nil
        let credentials = envelope == nil ? nil : VoIPPushController.shared.cloudCallControlCredentials()
        emitLifecycle(.failed, source: .agent, failure: failure.title)
        if callKit.currentSystemCallUUID == uuid { callKit.reportCurrentCallEnded(reason: .failed) }
        stop()
        if let envelope, let credentials { submitPersistentControl(envelope, credentials: credentials) }
        if failure.notifies { CloudAnswerFailureNotifier.post(failure) }
    }

    func reject(_ incoming: IncomingVoIPCall) async throws {
        call = incoming
        answered = false
        guard let envelope = media.controlEnvelope(action: "reject", call: incoming),
              let credentials = VoIPPushController.shared.cloudCallControlCredentials() else {
            stop()
            throw IPhoneCloudCallError.mediaUnavailable
        }
        stop()
        submitPersistentControl(envelope, credentials: credentials)
    }

    func end() async {
        guard let call else {
            stop()
            return
        }
        let action = answered ? "end" : "reject"
        let envelope = media.controlEnvelope(action: action, call: call)
        let credentials = VoIPPushController.shared.cloudCallControlCredentials()
        await CloudCallTerminationCoordinator.finish(
            closeMedia: { [weak self] in self?.stop() },
            enqueuePersistentControl: { [weak self] in
                guard let self else { return }
                guard let envelope, let credentials else {
                    await self.tracePersistentControlUnavailable(action: action, call: call)
                    return
                }
                self.submitPersistentControl(envelope, credentials: credentials)
            }
        )
    }

    /// A cancelled dial can return a cloud identity after its UI is gone. End
    /// exactly that remote call without replacing/stopping a newer media session.
    func endUnadoptedOutgoing(_ outgoing: IncomingVoIPCall) {
        guard let envelope = media.controlEnvelope(action: "end", call: outgoing),
              let credentials = VoIPPushController.shared.cloudCallControlCredentials() else {
            Task { await tracePersistentControlUnavailable(action: "end", call: outgoing) }
            return
        }
        submitPersistentControl(envelope, credentials: credentials)
    }

    private func submitPersistentControl(
        _ envelope: CloudCallControlEnvelope,
        credentials: CloudCallControlCredentials
    ) {
        let backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "AirSIMCallControl")
        Task { @MainActor in
            defer {
                if backgroundTask != .invalid {
                    UIApplication.shared.endBackgroundTask(backgroundTask)
                }
            }
            do {
                await tracePersistentControl(envelope, phase: "submitting")
                let receipt = try await CloudCallControlClient.submit(
                    envelope: envelope,
                    credentials: credentials
                )
                await tracePersistentControl(
                    envelope,
                    phase: receipt.agentConnected == true ? "forwarded" : "persisted",
                    detail: receipt.status
                )
                let final = receipt.isFinal ? receipt : try await CloudCallControlClient.awaitFinalReceipt(
                    envelope: envelope,
                    credentials: credentials,
                    timeout: envelope.action == "answer" ? 30 : 8
                )
                guard final.terminationConfirmed else {
                    throw CloudCallControlClientError.rejected(
                        final.error ?? "Agent 未确认蜂窝通话已经结束"
                    )
                }
                await tracePersistentControl(
                    envelope,
                    phase: final.confirmationPhase,
                    detail: [
                        final.result?.modemConfirmed == true
                            ? "CLCC 检查 \(final.result?.clccAttempts ?? 0) 次"
                            : "Android Telecom 已确认通话结束",
                        final.rescueCommandID.map { "救援命令 \($0)" },
                    ].compactMap { $0 }.joined(separator: " · ")
                )
                emitLifecycle(from: envelope, state: .ended, source: .relay)
            } catch {
                await tracePersistentControl(
                    envelope,
                    phase: "failed",
                    detail: error.localizedDescription,
                    isFailure: true
                )
                // Hanging up is local-first. If the Android/Relay receipt is late
                // or lost, do not surface a false "call failed" alert; the user
                // already ended the call on iPhone.
                if envelope.action == "end" || envelope.action == "reject" {
                    emitLifecycle(from: envelope, state: .ended, source: .relay)
                } else {
                    emitLifecycle(
                        from: envelope,
                        state: .failed,
                        source: .relay,
                        failure: error.localizedDescription
                    )
                }
            }
        }
    }

    private func emitLifecycle(
        _ state: CallLifecycleState,
        source: CallLifecycleSource,
        traceID: String? = nil,
        failure: String? = nil
    ) {
        guard let call else { return }
        lifecycleState = state
        CallKitController.shared.observeCloudHistory(call, state: state, at: Date())
        onLifecycleEvent?(CallLifecycleEvent(
            callID: call.callID,
            callUUID: call.uuid,
            generation: call.generation,
            state: state,
            source: source,
            timestamp: Date(),
            traceID: traceID,
            failure: failure
        ))
    }

    private func emitLifecycle(
        from envelope: CloudCallControlEnvelope,
        state: CallLifecycleState,
        source: CallLifecycleSource,
        failure: String? = nil
    ) {
        guard let uuid = UUID(uuidString: envelope.callUUID) else { return }
        // A delayed receipt still goes to the lifecycle merger, but must never
        // overwrite the media state of a subsequent call.
        if call?.uuid == uuid { lifecycleState = state }
        onLifecycleEvent?(CallLifecycleEvent(
            callID: envelope.callID,
            callUUID: uuid,
            generation: envelope.generation,
            state: state,
            source: source,
            timestamp: Date(),
            traceID: envelope.traceID,
            failure: failure
        ))
    }

    private func tracePersistentControlUnavailable(action: String, call: IncomingVoIPCall) async {
        await AgentVerboseTraceRecorder.shared.recordEvent(
            source: "APP",
            category: "cloud-call-control",
            phase: "credentials_unavailable",
            title: "通话控制 · \(action)",
            detail: "缺少 Relay 设备凭证",
            fields: [
                "action": action,
                "call_id": call.callID,
                "call_uuid": call.uuid.uuidString.lowercased(),
                "generation": String(call.generation),
            ],
            isFailure: true
        )
    }

    private func tracePersistentControl(
        _ envelope: CloudCallControlEnvelope,
        phase: String,
        detail: String = "",
        isFailure: Bool = false
    ) async {
        await AgentVerboseTraceRecorder.shared.recordEvent(
            source: "APP",
            category: "cloud-call-control",
            phase: phase,
            title: "通话控制 · \(envelope.action)",
            detail: detail,
            fields: [
                "action": envelope.action,
                "call_id": envelope.callID,
                "call_uuid": envelope.callUUID,
                "generation": String(envelope.generation),
                "command_id": envelope.commandID,
                "trace_id": envelope.traceID,
            ],
            isFailure: isFailure
        )
    }

    func prepareAudioForCallKit() throws {
        try media.prepareForCallKit()
    }

    func startAudio() throws {
        guard isPrepared else { throw IPhoneCloudCallError.connectionClosed }
        let target = targetGraph
        guard canAttemptAudio, target != .stopped, media.graphMode != target else { return }
        Task { await AgentVerboseTraceRecorder.shared.recordAudioStartup(phase: "phone_start") }
        let receiveOnly = target == .receiveOnly
        try media.startAudio(receiveOnly: receiveOnly, muted: isMuted || carrierHeld,
                             recordingTap: receiveOnly ? nil : mediaBinding?.recordingTap)
        if !receiveOnly {
            mediaHealthTracker?.beginDuplexWindow(at: Date())
            mediaBinding?.uplinkRecovery.startedDuplex(at: ProcessInfo.processInfo.systemUptime)
        }
        onAudioEngineStarted?()
        Task { await AgentVerboseTraceRecorder.shared.recordAudioStartup(phase: "engine_ready") }
        mediaHealthTracker?.recordRoute(media.audioRouteDescription)
        publishMediaHealth()
        if !receiveOnly { startMediaHealthMonitoring() }
    }

    func startAudioWithRetry() {
        guard canAttemptAudio, targetGraph != .stopped else { return }
        if media.graphMode == targetGraph {
            // An engine can run with zero received PCM. Do not erase a pending
            // answer failure or claim connected merely because the graph exists.
            if targetGraph == .duplex {
                if media.hasReceivedDownlink { transportAudioState = .connected }
                startMediaHealthMonitoring()
            }
            traceAudio(phase: "already_running", title: "iPhone 云端音频已在运行")
            return
        }
        guard audioRetryTask == nil else { return }
        let id = UUID()
        audioRetryID = id
        audioRetryTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { if audioRetryID == id { audioRetryTask = nil } }
            let delays = CloudCallRetryPolicy.audioDelays
            for (index, delay) in delays.enumerated() {
                guard !Task.isCancelled, canAttemptAudio, targetGraph != .stopped else { return }
                if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
                guard !Task.isCancelled, canAttemptAudio, targetGraph != .stopped else { return }
                transportAudioState = .connecting(attempt: index + 1, maximumAttempts: delays.count)
                guard isPrepared else { continue }
                traceAudio(
                    phase: "start_attempt",
                    title: "启动 iPhone 云端音频",
                    attempt: index + 1
                )
                do {
                    try startAudio()
                    transportAudioState = media.graphMode == .duplex && media.hasReceivedDownlink
                        ? .connected
                        : .connecting(attempt: index + 1, maximumAttempts: delays.count)
                    traceAudio(
                        phase: "started",
                        title: "iPhone 云端音频已启动",
                        attempt: index + 1
                    )
                    return
                } catch {
                    let nsError = error as NSError
                    traceAudio(
                        phase: "start_failed",
                        title: "iPhone 云端音频启动失败",
                        detail: "\(nsError.domain) \(nsError.code) · \(error.localizedDescription)",
                        attempt: index + 1,
                        isFailure: true
                    )
                    guard CloudCallRetryPolicy.shouldRetryAudio(after: error),
                          index + 1 < delays.count else {
                        transportAudioState = .failed(error.localizedDescription)
                        return
                    }
                }
            }
            transportAudioState = .failed("云端 PCM 多次启动失败，请检查麦克风与网络")
        }
    }

    private func traceAudio(
        phase: String,
        title: String,
        detail: String = "",
        attempt: Int? = nil,
        isFailure: Bool = false
    ) {
        guard let call else { return }
        var fields = [
            "call_id": call.callID,
            "call_uuid": call.uuid.uuidString.lowercased(),
            "generation": String(call.generation),
            "audio_route": media.audioRouteDescription,
            "downlink_received": String(media.hasReceivedDownlink),
            "target_graph": String(describing: targetGraph),
            "running_graph": String(describing: media.graphMode),
            "tx_frames": String(mediaHealthSnapshot.uplinkFrames),
        ]
        if let attempt { fields["attempt"] = String(attempt) }
        Task {
            await AgentVerboseTraceRecorder.shared.recordEvent(
                source: "APP",
                category: "cloud-call-audio",
                phase: phase,
                title: title,
                detail: detail,
                fields: fields,
                isFailure: isFailure
            )
        }
    }

    func stopAudio() {
        audioRetryTask?.cancel()
        audioRetryTask = nil
        mediaHealthTask?.cancel()
        mediaHealthTask = nil
        media.stopAudio()
        transportAudioState = hasActiveCall
            ? .connecting(attempt: 1, maximumAttempts: CloudCallRetryPolicy.audioDelays.count)
            : .idle
    }
    @discardableResult
    func setMuted(_ muted: Bool) -> Bool {
        guard answered, let binding = mediaBinding else { return false }
        guard binding.isMuted != muted else { return true }
        binding.isMuted = muted
        media.setMuted(muted || carrierHeld)
        mediaHealthTracker?.beginUplinkWindow(at: Date())
        publishMediaHealth()
        return true
    }

    func recordAudioRoute(_ route: String) {
        guard call != nil else { return }
        mediaHealthTracker?.recordRoute(route)
        publishMediaHealth()
    }

    func stop() {
        answerProgress.cancel()
        answerRetryGeneration &+= 1
        answerRetryTask?.cancel()
        answerRetryTask = nil
        audioRetryTask?.cancel()
        audioRetryTask = nil
        reconnectTask?.cancel()
        reconnectTask = nil
        mediaHealthTask?.cancel()
        mediaHealthTask = nil
        media.stop()
        call = nil
        answered = false
        lifecycleState = .idle
        earlyMediaReady = false
        earlyPlaybackNotified = false; earlyMediaUnavailable = false
        mediaBinding?.recordingTap.finish()
        mediaBinding = nil
        transportAudioState = .idle
        mediaHealthTracker = nil
        mediaHealthSnapshot = CloudMediaHealthSnapshot()
    }

    /// Best-effort HTTP answer before the media socket is ready. The in-band
    /// confirmation loop remains authoritative and retries if this request races.
    private func submitEarlyAnswer(_ incoming: IncomingVoIPCall, binding: CloudCallMediaBinding) {
        guard let credentials = VoIPPushController.shared.cloudCallControlCredentials() else { return }
        let envelope = binding.answer
        Task { @MainActor [weak self] in
            guard let self, self.mediaBinding === binding, !binding.abandoned else { return }
            await self.tracePersistentControl(envelope, phase: "early_submitting")
            guard self.mediaBinding === binding, !binding.abandoned else { return }
            do {
                let receipt = try await CloudCallControlClient.submit(
                    envelope: envelope, credentials: credentials
                )
                guard self.mediaBinding === binding, self.answered else { return }
                self.answerProgress.apply(.earlyReceipt(agentConnected: receipt.agentConnected == true),
                                          for: incoming)
                await self.tracePersistentControl(
                    envelope,
                    phase: receipt.agentConnected == true ? "early_forwarded" : "early_persisted",
                    detail: receipt.status
                )
            } catch {
                guard self.mediaBinding === binding, self.answered else { return }
                if case .relayUnavailable = error as? CloudCallControlClientError {
                    self.answerProgress.apply(.relayUnavailable, for: incoming)
                }
                await self.tracePersistentControl(
                    envelope, phase: "early_failed",
                    detail: error.localizedDescription, isFailure: true
                )
            }
        }
    }

    private func scheduleAnswerConfirmation() {
        guard answered, let binding = mediaBinding, !binding.abandoned else { return }
        // A fast active/answer_ok can precede the WebSocket ping response.
        // It cancels retries, but must not skip binding this socket to the call.
        if let answer = binding.takeAnswer(for: .socketReady) { media.sendControl(answer) }
        guard !binding.acknowledged else { return }
        answerRetryGeneration &+= 1
        let generation = answerRetryGeneration
        answerRetryTask?.cancel()
        answerRetryTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if answerRetryGeneration == generation { answerRetryTask = nil }
            }
            for delay in CloudCallAnswerPolicy.confirmationDelays {
                do { try await Task.sleep(for: .seconds(delay)) } catch { return }
                guard !Task.isCancelled, answered, mediaBinding === binding,
                      let answer = binding.takeAnswer(for: .retry) else { return }
                media.sendControl(answer)
            }
            guard answered, !binding.acknowledged, mediaBinding === binding else { return }
            transportAudioState = .failed("模块未确认接听，正在等待 Agent 控制通道恢复")
        }
    }

    /// The answer failed and the failure is on screen: stop asking Android to pick up.
    /// A retry that succeeded now (for example once Shizuku is back) would connect the
    /// caller to nobody.
    private func abandonAnswer(for uuid: UUID) {
        guard call?.uuid == uuid else { return }
        mediaBinding?.abandoned = true
        answerRetryGeneration &+= 1
        answerRetryTask?.cancel()
        answerRetryTask = nil
    }

    private func confirmAnswer() {
        mediaBinding?.acknowledged = true
        answerRetryGeneration &+= 1
        answerRetryTask?.cancel()
        answerRetryTask = nil
    }

    private func recoverUplink(remote: Bool) {
        guard canAttemptAudio, shouldMonitorMedia, !isMuted, !carrierHeld, let binding = mediaBinding,
              audioRetryTask == nil, reconnectTask == nil else { return }
        let sentRecently = mediaHealthSnapshot.lastUplinkAt.map {
            Date().timeIntervalSince($0) < CloudMediaHealthTracker.stallInterval
        } ?? false
        let action = binding.uplinkRecovery.next(at: ProcessInfo.processInfo.systemUptime,
            remote: remote, sentRecently: sentRecently, graph: media.graphMode)
        guard action != .ignore else { return }
        traceAudio(phase: "uplink_\(action)", title: "恢复云端通话上行",
                   detail: remote ? "agent_no_rx" : "phone_no_tx")
        switch action {
        case .restartAudio:
            stopAudio()
            startAudioWithRetry()
        case .rebind:
            // Keep the working downlink. Replay the same idempotent ownership
            // envelope, never a dial command or a new call identity.
            if let answer = binding.takeAnswer(for: .uplinkRebind) { media.sendControl(answer) }
        case .reconnect:
            requestMediaRebuild(.uplinkStalled)
        case .ignore: break
        }
    }

    private func requestMediaRebuild(_ issue: CloudMediaHealthIssue) {
        guard reconnectTask == nil, let call, answered, mediaBinding?.abandoned == false else { return }
        if mediaHealthTracker == nil {
            mediaHealthTracker = CloudMediaHealthTracker(startedAt: Date(), maximumRebuilds: 3)
        }
        guard mediaHealthTracker?.beginRebuild(for: issue, at: Date()) == true else {
            transportAudioState = .failed("云端媒体已完成 3 次重建，停止自动重试")
            publishMediaHealth()
            traceMediaHealth(issue: issue, phase: "rebuild_exhausted", call: call, isFailure: true)
            return
        }
        publishMediaHealth()
        traceMediaHealth(issue: issue, phase: "rebuilding", call: call)
        recoverConnectionIfNeeded(issue: issue)
    }

    private var shouldMonitorMedia: Bool {
        CloudCallAudioStartupPolicy.shouldMonitorMedia(answered: answered,
            lifecycleState: lifecycleState, isOutgoing: call?.isOutgoing == true)
    }

    private func startMediaHealthMonitoring() {
        guard mediaHealthTask == nil, shouldMonitorMedia else { return }
        let id = UUID()
        mediaHealthID = id
        mediaHealthTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { if mediaHealthID == id { mediaHealthTask = nil } }
            while !Task.isCancelled, shouldMonitorMedia {
                try? await Task.sleep(for: .milliseconds(500))
                let now = Date()
                guard !Task.isCancelled, mediaHealthID == id, shouldMonitorMedia, canAttemptAudio,
                      let decision = mediaHealthTracker?.evaluate(at: now, muted: isMuted, held: carrierHeld) else { continue }
                let warning = mediaHealthTracker?.uplinkWarning
                mediaHealthTracker?.updateUplinkQuality(at: now, muted: isMuted, held: carrierHeld)
                if warning != mediaHealthTracker?.uplinkWarning {
                    refreshAudioState()
                    if let issue = mediaHealthTracker?.uplinkWarning, let call {
                        traceMediaHealth(issue: issue, phase: "uplink_quality", call: call)
                    }
                }
                switch decision {
                case .none:
                    continue
                case .rebuild(.uplinkStalled), .failed(.uplinkStalled):
                    if mediaBinding?.uplinkRecovery.exhausted == true || decision == .failed(.uplinkStalled) {
                        guard mediaHealthTracker?.markUplinkFailed(at: now) == true else { continue }
                        publishMediaHealth()
                        if let call {
                            traceMediaHealth(issue: .uplinkStalled, phase: "uplink_exhausted", call: call, isFailure: true)
                        }
                        continue
                    }
                    recoverUplink(remote: false)
                    // If still cooling down, check again on the next tick.
                    continue
                case let .rebuild(issue):
                    requestMediaRebuild(issue)
                    return
                case let .failed(issue):
                    transportAudioState = .failed("云端媒体质量异常：\(issue.rawValue)")
                    if let call {
                        traceMediaHealth(issue: issue, phase: "failed", call: call, isFailure: true)
                    }
                    return
                }
            }
        }
    }

    private func publishMediaHealth() {
        refreshAudioState()
        mediaHealthSnapshot = mediaHealthTracker?.snapshot ?? CloudMediaHealthSnapshot()
    }

    private func traceMediaHealth(
        issue: CloudMediaHealthIssue,
        phase: String,
        call: IncomingVoIPCall,
        isFailure: Bool = false
    ) {
        let snapshot = mediaHealthSnapshot
        Task {
            await AgentVerboseTraceRecorder.shared.recordEvent(
                source: "APP",
                category: "cloud-media-health",
                phase: phase,
                title: "云端媒体自愈",
                detail: issue.rawValue,
                fields: [
                    "call_id": call.callID,
                    "call_uuid": call.uuid.uuidString.lowercased(),
                    "generation": String(call.generation),
                    "rebuild_count": String(snapshot.rebuildCount),
                    "downlink_frames": String(snapshot.downlinkFrames),
                    "uplink_frames": String(snapshot.uplinkFrames),
                    "audio_route": snapshot.audioRoute,
                ],
                isFailure: isFailure
            )
        }
    }

    private func recoverConnectionIfNeeded(issue: CloudMediaHealthIssue) {
        guard reconnectTask == nil, let call, answered,
              let url = call.authenticatedMediaURL else { return }
        stopAudio()
        transportAudioState = .connecting(attempt: 1, maximumAttempts: CloudCallRetryPolicy.reconnectDelays.count)
        let id = UUID()
        reconnectID = id
        reconnectTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { if reconnectID == id { reconnectTask = nil } }
            let delays = CloudCallRetryPolicy.reconnectDelays
            await CloudCallRecoveryCoordinator.run(
                delays: delays,
                isCurrent: { self.call?.uuid == call.uuid && self.answered && self.reconnectID == id
                    && self.mediaBinding?.abandoned == false },
                connect: { index in
                    self.transportAudioState = .connecting(attempt: index + 1, maximumAttempts: delays.count)
                    self.answerRetryTask?.cancel()
                    self.mediaBinding?.beginSocket()
                    self.media.stop()
                    try await self.media.connect(to: url)
                }, connected: {
                    self.scheduleAnswerConfirmation()
                    self.startAudioWithRetry()
                }, failed: { error in
                    self.transportAudioState = .failed(error.localizedDescription)
                    if issue == .uplinkStalled {
                        self.media.stop()
                        self.traceMediaHealth(issue: issue, phase: "uplink_reconnect_failed", call: call, isFailure: true)
                        return
                    }
                    self.emitLifecycle(.failed, source: .relay, traceID: nil, failure: error.localizedDescription)
                    CallKitController.shared.reportCurrentCallEnded(reason: .failed)
                    self.stop()
                }
            )
        }
    }
}

private struct CloudCallControlOperationIdentity {
    let commandID: String
    let traceID: String
}

/// URLSession ping cancellation can race the explicit stopped/identity check.
/// A CheckedContinuation must be resumed exactly once, otherwise Swift traps.
private final class OneShotThrowingContinuation {
    private let lock = NSLock()
    private var finished = false
    private let continuation: CheckedContinuation<Void, Error>

    init(_ continuation: CheckedContinuation<Void, Error>) {
        self.continuation = continuation
    }

    func resume() { resume(with: .success(())) }

    func resume(throwing error: Error) { resume(with: .failure(error)) }

    private func resume(with result: Result<Void, Error>) {
        lock.lock()
        guard !finished else {
            lock.unlock()
            return
        }
        finished = true
        lock.unlock()
        continuation.resume(with: result)
    }
}

/// Confined to the media queue. Coalesces route notifications and bounds local
/// engine recovery; it never reconnects signaling, sends answer, or dials.
final class CloudAudioRouteRecovery {
    private let schedule: (TimeInterval, @escaping () -> Void) -> Void
    private let eligible: () -> Bool
    private let rebuild: () throws -> Void
    private let completed: (Error?) -> Void
    private var generation = UUID()
    private let delays: [TimeInterval] = [0.15, 0.35, 0.75]

    init(schedule: @escaping (TimeInterval, @escaping () -> Void) -> Void,
         eligible: @escaping () -> Bool, rebuild: @escaping () throws -> Void,
         completed: @escaping (Error?) -> Void) {
        self.schedule = schedule; self.eligible = eligible
        self.rebuild = rebuild; self.completed = completed
    }
    func request() {
        guard eligible() else { return }
        generation = UUID()
        enqueue(generation, attempt: 0)
    }
    func invalidate() { generation = UUID() }
    private func enqueue(_ token: UUID, attempt: Int) {
        schedule(delays[attempt]) { [weak self] in
            guard let self, self.generation == token, self.eligible() else { return }
            do { try self.rebuild(); self.completed(nil) }
            catch {
                guard self.generation == token, self.eligible() else { return }
                if attempt + 1 < self.delays.count { self.enqueue(token, attempt: attempt + 1) }
                else { self.completed(error) }
            }
        }
    }
}

/// Counts completed socket writes in one trace interval. No audio is retained.
struct CloudUplinkWindow {
    private(set) var maximumCompletionMS = 0
    private(set) var slowCompletions = 0
    private(set) var maximumBacklog = 0
    mutating func completed(seconds: TimeInterval, backlog: Int) {
        maximumCompletionMS = max(maximumCompletionMS, Int(seconds * 1000))
        if seconds > 0.020 { slowCompletions += 1 }
        maximumBacklog = max(maximumBacklog, backlog)
    }
    private(set) var capturedFrames = 0
    private(set) var frames = 0
    private(set) var nonzeroFrames = 0
    private(set) var peak = 0

    mutating func captured() { capturedFrames += 1 }

    mutating func record(peak sample: Int) {
        frames += 1
        if sample > 0 { nonzeroFrames += 1 }
        peak = max(peak, sample)
    }
}

private final class IPhoneCloudCallMediaBridge: @unchecked Sendable {
    var onConnectionLost: ((UUID) -> Void)?
    var onControl: ((CloudPCMControlMessage, UUID) -> Void)?
    var onDownlinkPlayback: ((UUID) -> Void)?
    var onDownlinkFrame: ((_ bytes: Int, _ peak: Int, _ jitterBufferFrames: Int, _ droppedFrames: Int, _ connection: UUID) -> Void)?
    var onUplinkFrame: ((_ bytes: Int, _ peak: Int, _ connection: UUID, _ generation: UUID, _ completedAt: Date) -> Void)?

    private let queue = DispatchQueue(label: "com.example.airsim.iphone-cloud-media", qos: .userInteractive)
    private var webSocket: URLSessionWebSocketTask?
    private var relayLease: RelayEgressGate.Lease?
    private var connectionID = UUID()
    func isCurrentConnection(_ id: UUID) -> Bool { queue.sync { connectionID == id } }
    func isCurrentUplink(_ id: UUID, generation: UUID) -> Bool {
        queue.sync { !stopped && connectionID == id && uplinkGeneration == generation }
    }
    func configureUplink(limit: Int, connection: UUID) {
        queue.async { [weak self] in
            guard let self, connectionID == connection else { return }
            uplinkFrameLimit = limit
        }
    }
    private var uplinkFrameLimit = 1
    private var previousDroppedPackets: UInt64 = 0
    private var engine: AVAudioEngine?
    private var player: AVAudioPlayerNode?
    private var encoder: IPhoneCloudVoicePCMEncoder?
    private var uplinkBuffer = Data()
    private var uplinkSender = CloudPCMUplinkSendQueue()
    private var uplinkTimer: DispatchSourceTimer?
    private var playbackTimer: DispatchSourceTimer?
    private var uplinkGeneration = UUID()
    private var jitterBuffer = CloudPCMAdaptiveJitterBuffer()
    // Per-call snapshot survives socket/audio-route rebuilds; never delays capture.
    func configureAudioBuffer(_ policy: CloudAudioBufferPolicy) {
        queue.sync { jitterBuffer = CloudPCMAdaptiveJitterBuffer(policy: policy) }
    }
    private var playbackWindow = CloudPCMPlaybackWindow()
    private var playbackGeneration = UUID()
    private var downlinkSequence: UInt32 = 0
    private var receivedDownlink = false
    private var muted = false
    private var stopped = true
    private var controlOperations: [String: CloudCallControlOperationIdentity] = [:]
    private var lastQualityTraceAt: TimeInterval = 0
    private var uplinkWindow = CloudUplinkWindow()
    private var recordingTap: CallRecordingTap?
    private var engineConfigurationObserver: NSObjectProtocol?
    private var routeObserver: NSObjectProtocol?
    private var audioRecoveryDesired = false
    private var audioRouteSignature = ""
    private lazy var routeRecovery = CloudAudioRouteRecovery(
        schedule: { [weak self] delay, work in
            self?.queue.asyncAfter(deadline: .now() + delay, execute: DispatchWorkItem(block: work))
        }, eligible: { [weak self] in
            guard let self else { return false }
            return !self.stopped && self.webSocket != nil && self.audioRecoveryDesired
        }, rebuild: { [weak self] in
            guard let self else { return }
            // Keep receiveOnly and mute intent, but discard stale engine buffers,
            // capture callbacks and format. No shared AVAudioSession reconfiguration.
            self.stopAudioLocked(invalidateRecovery: false)
            try self.startAudioLocked()
        }, completed: { [weak self] error in
            guard let self else { return }
            let fields = ["route": self.audioRouteDescription, "receive_only": String(self.receiveOnly),
                          "engine_running": String(self.engine?.isRunning == true),
                          "error_code": error.map { String(($0 as NSError).code) } ?? "0"]
            Task { await AgentVerboseTraceRecorder.shared.recordEvent(source: "APP", category: "cloud-call-audio",
                phase: error == nil ? "route_recovered" : "route_recovery_failed",
                    title: "云端音频路由恢复", fields: fields, isFailure: error != nil) }
        })

    init() {
        routeObserver = NotificationCenter.default.addObserver(forName: AVAudioSession.routeChangeNotification,
            object: AVAudioSession.sharedInstance(), queue: nil) { [weak self] _ in
            self?.queue.async { [weak self] in
                guard let self, self.audioRecoveryDesired, !self.stopped else { return }
                let signature = self.currentAudioRouteSignature()
                guard signature != self.audioRouteSignature else { return }
                self.audioRouteSignature = signature
                self.routeRecovery.request()
            }
        }
    }
    deinit {
        if let routeObserver { NotificationCenter.default.removeObserver(routeObserver) }
        if let engineConfigurationObserver { NotificationCenter.default.removeObserver(engineConfigurationObserver) }
    }
    private func currentAudioRouteSignature() -> String {
        let session = AVAudioSession.sharedInstance()
        let route = session.currentRoute
        let output = route.outputs.map { $0.uid + ":" + $0.portType.rawValue }.joined(separator: ",")
        let playback = "\(output):\(session.sampleRate):\(session.outputNumberOfChannels)"
        guard !receiveOnly else { return playback }
        // A microphone can change without any change to the speaker.
        let input = route.inputs.map { $0.uid + ":" + $0.portType.rawValue }.joined(separator: ",")
        return "\(playback)|\(input):\(session.inputNumberOfChannels)"
    }

    var isConnected: Bool {
        queue.sync { webSocket != nil && !stopped }
    }

    private var graphModeLocked: CloudAudioGraphMode {
        CloudAudioGraphMode.running(engine: engine?.isRunning == true, receiveOnly: receiveOnly,
                                    capture: captureInstalled, sender: uplinkTimer != nil)
    }
    var graphMode: CloudAudioGraphMode { queue.sync { graphModeLocked } }
    var isAudioRunning: Bool { graphMode != .stopped }
    var hasReceivedDownlink: Bool { queue.sync { receivedDownlink } }

    var audioRouteDescription: String {
        let outputs = AVAudioSession.sharedInstance().currentRoute.outputs
            .map { $0.portType.rawValue }
        return outputs.isEmpty ? "unknown" : outputs.joined(separator: ",")
    }

    func prepareForCallKit() throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .voiceChat, options: [.allowBluetoothHFP])
        try session.setPreferredSampleRate(48_000)
        try session.setPreferredIOBufferDuration(0.02)
        // The shared controller resets routing once per new CallKit call.
        // Reconnection/preparation must not erase a later speaker selection.
    }

    func connect(to url: URL) async throws {
        let lease = try RelayEgressGate.shared.admitSocket { [weak self] in
            self?.queue.async { self?.webSocket?.cancel(with: .goingAway, reason: nil) }
        }
        try await withCheckedThrowingContinuation {
            (continuation: CheckedContinuation<Void, Error>) in
            let gate = OneShotThrowingContinuation(continuation)
            queue.async { [weak self] in
                guard let self else {
                    gate.resume(throwing: IPhoneCloudCallError.connectionClosed)
                    return
                }
                stopped = false
                relayLease = lease
                connectionID = UUID()
                uplinkFrameLimit = 1
                // Bound each attempt: the default 60 s handshake timeout kept a dead
                // Relay looking like "connecting" for minutes.
                let socket = URLSession(configuration: .ephemeral)
                    .webSocketTask(with: URLRequest(url: url, timeoutInterval: 8))
                webSocket = socket
                socket.resume()
                receiveNext(socket)
                socket.sendPing { error in
                    self.queue.async {
                        if self.stopped || self.webSocket !== socket {
                            gate.resume(throwing: IPhoneCloudCallError.connectionClosed)
                        } else if let error {
                            gate.resume(throwing: error)
                        } else {
                            gate.resume()
                        }
                    }
                }
            }
        }
    }

    func sendControl(_ envelope: CloudCallControlEnvelope) {
        queue.async { [weak self] in
            guard let self, let socket = webSocket,
                  let data = try? JSONEncoder().encode(envelope),
                  let text = String(data: data, encoding: .utf8) else { return }
            traceControl(envelope, phase: "sending")
            socket.send(.string(text)) { [weak self, weak socket] error in
                guard let self, let socket, let error else { return }
                self.traceControl(envelope, phase: "send_failed",
                                  detail: error.localizedDescription, isFailure: true)
                self.queue.async { self.failSocket(socket) }
            }
        }
    }

    func sendControlAndWait(_ action: String, call: IncomingVoIPCall) async {
        await withCheckedContinuation { continuation in
            queue.async { [weak self] in
                guard let self, !stopped, let socket = webSocket else {
                    continuation.resume()
                    return
                }
                guard let (text, envelope) = controlText(action: action, call: call) else {
                    continuation.resume()
                    return
                }
                traceControl(envelope, phase: "sending")
                socket.send(.string(text)) { [weak self] error in
                    if let error {
                        self?.traceControl(envelope, phase: "send_failed", detail: error.localizedDescription, isFailure: true)
                    } else {
                        self?.traceControl(envelope, phase: "socket_sent")
                    }
                    continuation.resume()
                }
            }
        }
    }

    func controlEnvelope(action: String, call: IncomingVoIPCall) -> CloudCallControlEnvelope? {
        queue.sync { controlEnvelopeLocked(action: action, call: call) }
    }

    private func controlText(
        action: String,
        call: IncomingVoIPCall
    ) -> (String, CloudCallControlEnvelope)? {
        guard let envelope = controlEnvelopeLocked(action: action, call: call) else { return nil }
        guard let data = try? JSONEncoder().encode(envelope),
              let text = String(data: data, encoding: .utf8) else { return nil }
        return (text, envelope)
    }

    private func controlEnvelopeLocked(
        action: String,
        call: IncomingVoIPCall
    ) -> CloudCallControlEnvelope? {
        let operationKey = "\(call.uuid.uuidString.lowercased()):\(action)"
        let identity: CloudCallControlOperationIdentity
        if let existing = controlOperations[operationKey] {
            identity = existing
        } else {
            let commandID = UUID().uuidString.lowercased()
            identity = CloudCallControlOperationIdentity(
                commandID: commandID,
                traceID: String(commandID.prefix(8))
            )
            controlOperations[operationKey] = identity
        }
        var envelope = CloudCallControlEnvelope(
            action: action,
            callID: call.callID,
            callUUID: call.uuid.uuidString.lowercased(),
            generation: call.generation,
            commandID: identity.commandID,
            traceID: identity.traceID
        )
        if action == "answer" {
            envelope.audioBufferVersion = 1
            envelope.audioBufferMode = jitterBuffer.policy.mode.rawValue
            envelope.audioBufferMilliseconds = jitterBuffer.policy.milliseconds
        }
        return envelope
    }

    private func traceControl(
        _ envelope: CloudCallControlEnvelope,
        phase: String,
        detail: String = "",
        isFailure: Bool = false
    ) {
        Task {
            await AgentVerboseTraceRecorder.shared.recordEvent(
                source: "APP",
                category: "cloud-call-control",
                phase: phase,
                title: "通话控制 · \(envelope.action)",
                detail: detail,
                fields: [
                    "action": envelope.action,
                    "call_id": envelope.callID,
                    "call_uuid": envelope.callUUID,
                    "generation": String(envelope.generation),
                    "command_id": envelope.commandID,
                    "trace_id": envelope.traceID,
                ],
                isFailure: isFailure
            )
        }
    }

    func setMuted(_ muted: Bool) {
        queue.async { [weak self] in
            guard let self, self.muted != muted else { return }
            self.muted = muted
            encoder?.setMuted(muted)
            uplinkBuffer.removeAll(keepingCapacity: true)
            uplinkSender.discardPending()
        }
    }

    private var receiveOnly = false
    private var captureInstalled = false
    func startAudio(receiveOnly: Bool, muted: Bool, recordingTap: CallRecordingTap?) throws {
        try queue.sync {
            self.recordingTap = recordingTap
            self.muted = muted
            if self.receiveOnly != receiveOnly { stopAudioLocked() }
            self.receiveOnly = receiveOnly
            try startAudioLocked()
        }
    }

    private func startAudioLocked() throws {
        if graphModeLocked == (receiveOnly ? .receiveOnly : .duplex) { return }
        // A foreground/health retry can win the race with a route notification.
        // Dispose its stopped graph and pending recovery before replacing it.
        if engine != nil { stopAudioLocked() }
        if !receiveOnly {
        if #available(iOS 17.0, *) {
            guard AVAudioApplication.shared.recordPermission == .granted else {
                throw IPhoneCloudCallError.microphonePermissionDenied
            }
        } else if AVAudioSession.sharedInstance().recordPermission != .granted {
            throw IPhoneCloudCallError.microphonePermissionDenied
        }

        }
        let engine = AVAudioEngine()
        let player = AVAudioPlayerNode()
        let encoder = IPhoneCloudVoicePCMEncoder()
        encoder.setMuted(muted)
        engine.attach(player)
        guard let playbackFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: 8_000,
            channels: 1,
            interleaved: false
        ) else { throw IPhoneCloudCallError.invalidAudioFormat }
        // Configure VoiceProcessingIO before wiring playback; it replaces IO nodes.
        if !receiveOnly { try engine.inputNode.setVoiceProcessingEnabled(true) }
        try CallAudioGraph.connectPlayback(player, engine: engine, format: playbackFormat)

        if !receiveOnly {
        let input = engine.inputNode
        let inputFormat = input.outputFormat(forBus: 0)
        guard inputFormat.channelCount > 0, inputFormat.sampleRate >= 8_000 else {
            throw IPhoneCloudCallError.microphoneUnavailable
        }
        let generation = uplinkGeneration
        try CallAudioGraph.installCapture(input, format: inputFormat) { [weak self] buffer, _ in
            guard let self else { return }
            let pcm = encoder.encode(buffer)
            if !pcm.isEmpty { enqueueUplink(pcm, generation: generation) }
        }
        captureInstalled = true
        }
        do {
            engine.prepare()
            try engine.start()
        } catch {
            if captureInstalled { engine.inputNode.removeTap(onBus: 0); captureInstalled = false }
            player.stop()
            engine.stop()
            throw error
        }
        player.play()
        self.engine = engine
        self.player = player
        self.encoder = encoder
        audioRecoveryDesired = true
        audioRouteSignature = currentAudioRouteSignature()
        engineConfigurationObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil) { [weak self, weak engine] _ in
                self?.queue.async { [weak self, weak engine] in
                    guard let self, let engine, self.engine === engine, self.audioRecoveryDesired else { return }
                    self.routeRecovery.request()
                }
            }
        if !receiveOnly {
            let generation = uplinkGeneration
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now(), repeating: .milliseconds(20), leeway: .milliseconds(1))
            timer.setEventHandler { [weak self] in
                guard let self, self.uplinkGeneration == generation else { return }
                self.pumpUplink()
            }
            uplinkTimer = timer
            timer.resume()
        }
        let playbackTimer = DispatchSource.makeTimerSource(queue: queue)
        playbackTimer.schedule(deadline: .now(), repeating: .milliseconds(20), leeway: .milliseconds(1))
        playbackTimer.setEventHandler { [weak self] in self?.drainPlayback() }
        self.playbackTimer = playbackTimer
        playbackTimer.resume()
    }

    func stopAudio() { queue.sync { stopAudioLocked() } }

    private func stopAudioLocked(invalidateRecovery: Bool = true) {
        if invalidateRecovery {
            audioRecoveryDesired = false
            routeRecovery.invalidate()
        }
        if let engineConfigurationObserver {
            NotificationCenter.default.removeObserver(engineConfigurationObserver)
            self.engineConfigurationObserver = nil
        }
        playbackGeneration = UUID()
        uplinkGeneration = UUID()
        uplinkTimer?.cancel()
        uplinkTimer = nil
        playbackTimer?.cancel()
        playbackTimer = nil
        uplinkSender = CloudPCMUplinkSendQueue()
        previousDroppedPackets = 0
        uplinkBuffer.removeAll(keepingCapacity: false)
        if captureInstalled { engine?.inputNode.removeTap(onBus: 0) }
        captureInstalled = false
        player?.stop()
        engine?.stop()
        engine = nil
        player = nil
        encoder = nil
        playbackWindow = CloudPCMPlaybackWindow()
        jitterBuffer.reset()
        downlinkSequence = 0
        receivedDownlink = false
        lastQualityTraceAt = 0
        uplinkWindow = CloudUplinkWindow()
    }

    func stop() {
        queue.async { [weak self] in
            guard let self else { return }
            stopped = true
            connectionID = UUID()
            webSocket?.cancel(with: .normalClosure, reason: nil)
            webSocket = nil
            relayLease?.close()
            relayLease = nil
            uplinkBuffer.removeAll(keepingCapacity: false)
            controlOperations.removeAll(keepingCapacity: false)
            stopAudioLocked()
            recordingTap = nil
            muted = false
        }
    }

    // Media queue only. A delayed error from an old socket must never tear
    // down its replacement. All failures share the same bounded recovery.
    private func failSocket(_ socket: URLSessionWebSocketTask) {
        guard !stopped, webSocket === socket else { return }
        stopped = true
        webSocket = nil
        relayLease?.close()
        relayLease = nil
        socket.cancel(with: .goingAway, reason: nil)
        onConnectionLost?(connectionID)
    }

    private func receiveNext(_ socket: URLSessionWebSocketTask) {
        socket.receive { [weak self, weak socket] result in
            guard let self, let socket else { return }
            queue.async {
                guard !self.stopped, self.webSocket === socket else { return }
                switch result {
                case let .success(.data(data)):
                    self.schedulePlayback(data)
                    self.receiveNext(socket)
                case let .success(.string(text)):
                    self.consumeControl(text)
                    self.receiveNext(socket)
                case .success:
                    self.receiveNext(socket)
                case .failure:
                    self.failSocket(socket)
                }
            }
        }
    }

    private func consumeControl(_ text: String) {
        guard let control = try? CloudPCMControlMessage.decode(text) else { return }
        onControl?(control, connectionID)
    }

    private func enqueueUplink(_ data: Data, generation: UUID) {
        let capturedAt = ProcessInfo.processInfo.systemUptime
        queue.async { [weak self] in
            guard let self, !stopped, !receiveOnly, uplinkGeneration == generation else { return }
            // A congested socket can still have frames from before the user tapped Record.
            // A capture callback may have been encoded just before the user muted.
            let pcm = muted ? Data(count: data.count) : data
            recordingTap?.append(pcm, side: .uplink, at: capturedAt)
            uplinkBuffer.append(pcm)
            while uplinkBuffer.count >= 320 {
                let frame = Data(uplinkBuffer.prefix(320))
                uplinkBuffer.removeFirst(320)
                uplinkWindow.captured()
                uplinkSender.enqueue(frame, at: capturedAt)
            }
            if uplinkBuffer.count > 2_560 {
                uplinkBuffer = Data(uplinkBuffer.suffix(320))
            }
        }
    }

    private func pumpUplink() {
        guard !stopped, !receiveOnly, let socket = webSocket else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if now - lastQualityTraceAt >= 5 {
            lastQualityTraceAt = now
            let inputs = AVAudioSession.sharedInstance().currentRoute.inputs.map { $0.portType.rawValue }
            let fields = [
                "input_route": inputs.isEmpty ? "none" : inputs.joined(separator: ","),
                "muted": String(muted),
                "capture_frames": String(uplinkWindow.capturedFrames),
                "tx_frames": String(uplinkWindow.frames),
                "tx_nonzero_frames": String(uplinkWindow.nonzeroFrames),
                "tx_peak": String(uplinkWindow.peak),
                "tx_queue": String(uplinkSender.pendingPackets),
                "tx_drop": String(uplinkSender.droppedPackets),
                "tx_drop_delta": String(uplinkSender.droppedPackets &- previousDroppedPackets),
                "tx_slow_completions": String(uplinkWindow.slowCompletions),
                "tx_max_completion_ms": String(uplinkWindow.maximumCompletionMS),
                "tx_max_backlog": String(uplinkWindow.maximumBacklog),
                "tx_bundle_limit": String(uplinkFrameLimit),
                "rx_queue": String(jitterBuffer.bufferedFrameCount),
                "rx_target_ms": String(jitterBuffer.targetFrameCount * 20),
                "rx_drop": String(jitterBuffer.droppedFrameCount),
                "underruns": String(jitterBuffer.underrunCount),
                "concealed": String(jitterBuffer.concealedFrameCount),
            ]
            previousDroppedPackets = uplinkSender.droppedPackets
            uplinkWindow = CloudUplinkWindow()
            Task {
                await AgentVerboseTraceRecorder.shared.recordEvent(
                    source: "APP", category: "cloud-call-audio", phase: "quality",
                    title: "云端 PCM 缓冲统计", detail: "", fields: fields, isFailure: false
                )
            }
        }
        if let inFlight = uplinkSender.inFlightAt, now - inFlight >= 6 {
            failSocket(socket)
            return
        }
        guard let frame = uplinkSender.next(at: now, maximumFrames: uplinkFrameLimit) else { return }
        let generation = uplinkGeneration
        let sentMuted = muted
        socket.send(.data(frame)) { [weak self, weak socket] error in
            guard let self, let socket else { return }
            self.queue.async {
                guard !self.stopped, self.webSocket === socket,
                      self.uplinkGeneration == generation else { return }
                guard error == nil else {
                    self.failSocket(socket)
                    return
                }
                let completed = ProcessInfo.processInfo.systemUptime
                self.uplinkSender.complete(at: completed)
                self.uplinkWindow.completed(seconds: completed - now, backlog: self.uplinkSender.pendingPackets)
                var peak = 0
                for offset in stride(from: 0, to: frame.count, by: 320) {
                    let value = Self.peak(of: frame[offset..<(offset + 320)])
                    self.uplinkWindow.record(peak: value)
                    peak = max(peak, value)
                }
                if sentMuted == self.muted {
                    self.onUplinkFrame?(frame.count, peak, self.connectionID, generation, Date())
                }
                // Completion can miss a 20ms tick by only 1ms. Try immediately;
                // next() still enforces pacing, expiry, and one ordered send at a time.
                if self.uplinkSender.pendingPackets > 0 { self.pumpUplink() }
            }
        }
    }

    private func schedulePlayback(_ pcm: Data) {
        guard !pcm.isEmpty, pcm.count.isMultiple(of: 320) else { return }
        receivedDownlink = true
        let droppedBefore = jitterBuffer.droppedFrameCount
        let now = Date(timeIntervalSince1970: ProcessInfo.processInfo.systemUptime)
        for offset in stride(from: 0, to: pcm.count, by: 320) {
            jitterBuffer.enqueue(sequence: downlinkSequence,
                                 pcm: Data(pcm[offset..<(offset + 320)]), arrivedAt: now)
            downlinkSequence &+= 1
        }
        onDownlinkFrame?(pcm.count, Self.peak(of: pcm),
                         jitterBuffer.bufferedFrameCount + playbackWindow.scheduledPackets,
                         Int(jitterBuffer.droppedFrameCount - droppedBefore), connectionID)
    }

    private func drainPlayback() {
        guard let player, engine?.isRunning == true else { return }
        let ready = jitterBuffer.dequeue(maxFrames: playbackWindow.availablePackets)
        for frame in ready { schedulePacket(frame.pcm, player: player) }
        if !ready.isEmpty, !player.isPlaying { player.play() }
    }

    private func schedulePacket(_ pcm: Data, player: AVAudioPlayerNode) {
        let frames = pcm.count / 2
        guard
              let format = AVAudioFormat(
                  commonFormat: .pcmFormatFloat32,
                  sampleRate: 8_000,
                  channels: 1,
                  interleaved: false
              ),
              let buffer = AVAudioPCMBuffer(
                  pcmFormat: format,
                  frameCapacity: AVAudioFrameCount(frames)
              ), let output = buffer.floatChannelData?[0] else { return }
        buffer.frameLength = AVAudioFrameCount(frames)
        pcm.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            for frame in 0..<frames {
                let bits = UInt16(bytes[frame * 2]) | UInt16(bytes[frame * 2 + 1]) << 8
                output[frame] = Float(Int16(bitPattern: bits)) / 32_768
            }
        }
        playbackWindow.schedulePacket()
        if !receiveOnly { recordingTap?.append(pcm, side: .downlink) }
        let generation = playbackGeneration
        player.scheduleBuffer(buffer, completionCallbackType: CloudPCMPlaybackWindow.completionType) { [weak self] _ in
            self?.queue.async {
                guard let self, self.playbackGeneration == generation else { return }
                self.playbackWindow.didRenderPacket()
                self.onDownlinkPlayback?(self.connectionID)
                // Only the playout clock consumes the jitter buffer. A callback/network
                // burst must not drain the reserve or prematurely declare an underrun.
            }
        }
    }

    private static func peak(of pcm: Data) -> Int {
        pcm.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            var peak = 0
            var offset = 0
            while offset + 1 < bytes.count {
                let bits = UInt16(bytes[offset]) | UInt16(bytes[offset + 1]) << 8
                let sample = Int(Int16(bitPattern: bits))
                peak = max(peak, sample == -32_768 ? 32_768 : abs(sample))
                offset += 2
            }
            return peak
        }
    }
}

struct CloudPCMResampler {
    private var samples: [Float] = []
    private var position = 0.0
    private var sampleRate = 0.0

    mutating func encode(samples input: [Float], sampleRate rate: Double, muted: Bool) -> Data {
        guard !input.isEmpty, rate >= 8_000 else { return Data() }
        if sampleRate != rate {
            sampleRate = rate
            samples.removeAll(keepingCapacity: true)
            position = 0
        }
        samples.append(contentsOf: input)
        let step = rate / 8_000
        var output = Data()
        output.reserveCapacity(input.count / max(1, Int(step)) * 2 + 4)
        while position + 1 < Double(samples.count) {
            let index = Int(position)
            let fraction = Float(position - Double(index))
            let value = samples[index] + (samples[index + 1] - samples[index]) * fraction
            let scaled = muted ? Int16(0) : Int16(max(-1, min(1, value)) * 32_767)
            var littleEndian = scaled.littleEndian
            withUnsafeBytes(of: &littleEndian) { output.append(contentsOf: $0) }
            position += step
        }
        let consumed = max(0, min(Int(position), samples.count - 1))
        if consumed > 0 {
            samples.removeFirst(consumed)
            position -= Double(consumed)
        }
        if samples.count > Int(rate) {
            samples = Array(samples.suffix(max(2, Int(rate / 10))))
            position = 0
        }
        return output
    }
}

private final class IPhoneCloudVoicePCMEncoder: @unchecked Sendable {
    private let lock = NSLock()
    private var resampler = CloudPCMResampler()
    private var muted = false

    func setMuted(_ muted: Bool) {
        lock.lock(); self.muted = muted; lock.unlock()
    }

    func encode(_ buffer: AVAudioPCMBuffer) -> Data {
        guard let channel = buffer.floatChannelData?[0] else { return Data() }
        let input = Array(UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
        let rate = buffer.format.sampleRate
        lock.lock()
        defer { lock.unlock() }
        return resampler.encode(samples: input, sampleRate: rate, muted: muted)
    }
}
