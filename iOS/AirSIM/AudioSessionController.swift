import AVFoundation
import Network

/// Keep the codec's 8 kHz rate out of VoiceProcessingIO's hardware bus.
enum CallAudioGraph {
    static func connectPlayback(_ player: AVAudioPlayerNode, engine: AVAudioEngine,
                                format: AVAudioFormat) throws {
        let hardware = engine.outputNode.inputFormat(forBus: 0)
        guard hardware.sampleRate > 0, hardware.channelCount > 0 else {
            throw VoiceAudioError.microphoneUnavailable
        }
        engine.connect(engine.mainMixerNode, to: engine.outputNode, format: hardware)
        engine.connect(player, to: engine.mainMixerNode, format: format)
    }

    static func installCapture(_ input: AVAudioInputNode, format: AVAudioFormat?,
                               block: @escaping AVAudioNodeTapBlock) throws {
        let rate = input.outputFormat(forBus: 0).sampleRate
        guard rate > 0, input.outputFormat(forBus: 0).channelCount > 0 else {
            throw VoiceAudioError.microphoneUnavailable
        }
        // The native tap preserves the I/O format. Never reapply a stale format
        // after VoiceProcessingIO replaces/configures its buses.
        if #available(iOS 27.0, *) {
            try input.__installTap(onBus: 0, bufferSize: AVAudioFrameCount(max(1024, rate * 0.1)),
                                   format: nil, error: (), block: block)
        } else {
            input.installTap(onBus: 0, bufferSize: 1024, format: nil, block: block)
        }
    }
}

@MainActor
protocol CallToneOutput: AnyObject {
    var isPlaying: Bool { get }
    func play(_ data: Data, looping: Bool, volume: Float, configureSession: Bool) throws
    func stop(deactivateSession: Bool)
}

@MainActor
final class SystemCallToneOutput: CallToneOutput {
    private var player: AVAudioPlayer?
    var isPlaying: Bool { player?.isPlaying == true }
    func play(_ data: Data, looping: Bool, volume: Float, configureSession: Bool) throws {
        let session = AVAudioSession.sharedInstance()
        if configureSession {
            try session.setCategory(.playback, mode: .default, options: [.duckOthers])
            try session.setActive(true)
        }
        let player = try AVAudioPlayer(data: data)
        player.numberOfLoops = looping ? -1 : 0; player.volume = volume
        player.prepareToPlay()
        guard player.play() else { throw VoiceAudioError.tonePlaybackFailed }
        self.player = player
    }
    func stop(deactivateSession: Bool) {
        player?.stop(); player = nil
        guard deactivateSession, !CallKitController.shared.audioSessionIsActive else { return }
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}

/// Both ends bound recovery: iOS stops at 30 s; Android retains a 45 s orphan guard.
enum VoWLANCallRecoveryPolicy {
    static let window: TimeInterval = 30
    static func isPermanent(_ error: Error) -> Bool {
        if case VoWLANControllerError.authenticationFailed = error { return true }
        if case VoWLANControllerError.notPaired = error { return true }
        if case let APIError.http(status, _) = error { return [401, 403, 404, 409, 410].contains(status) }
        return false
    }
}

struct CallPCMBinding: Equatable, Sendable {
    let agentID: String
    let backendID: String
    let androidID: String
    var isValid: Bool {
        [agentID, backendID, androidID].allSatisfy {
            !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.utf8.count <= 128
                && !$0.contains("\n") && !$0.contains("\r") && !$0.contains("\0")
        }
    }
    var body: Data { Data("\(agentID)\n\(backendID)\n\(androidID)".utf8) }
}

enum PCMRoute: Equatable, Sendable {
    case vowlan(endpoint: VoWLANEndpoint, credential: VoWLANCredential)

    var host: String {
        switch self {
        case let .vowlan(endpoint, _): return endpoint.host
        }
    }

    var port: UInt16 {
        switch self {
        case let .vowlan(endpoint, _): return endpoint.pcmPort
        }
    }

    var usesTLS: Bool {
        if case let .vowlan(endpoint, _) = self { return endpoint.usesTLS }
        return false
    }

    var requiresWiFi: Bool {
        if case let .vowlan(endpoint, _) = self { return !VoWLANNetworkRoutePolicy.usesSystemRouting(host: endpoint.host) }
        return false
    }

    var usesSystemRouting: Bool {
        if case let .vowlan(endpoint, _) = self { return VoWLANNetworkRoutePolicy.usesSystemRouting(host: endpoint.host) }
        return false
    }

    /// VPN wording is reserved for tailnet/CGNAT addresses, not every private LAN.
    var isOverlayHost: Bool {
        if case let .vowlan(endpoint, _) = self { return VoWLANNetworkRoutePolicy.isOverlayHost(endpoint.host) }
        return false
    }

    func earlyMediaHandshake(_ grant: EarlyMediaGrant) throws -> Data {
        guard case let .vowlan(_, credential) = self,
              grant.permits(agentID: grant.agentID, callID: grant.callID,
                  now: Int64(Date().timeIntervalSince1970 + credential.clockOffset)) else {
            throw VoWLANAuthError.invalidSecret
        }
        let binding = "\(grant.agentID)\n\(grant.callID)\n\(grant.sessionID)\n\(grant.expiresAt)\nrecvonly\ns16le-8000-mono"
        let signed = try VoWLANRequestSigner(credential: credential).sign(
            method: "PCM", path: "/v1/pcm/early-media", body: Data(binding.utf8))
        let payload = Data(binding.utf8).base64EncodedString()
        return Data("AIRSIMEM1 \(signed.timestamp) \(signed.nonce) \(signed.signature) \(payload)\n".utf8)
    }

    func handshake(binding: CallPCMBinding? = nil) throws -> Data {
        if let binding, case let .vowlan(_, credential) = self {
            return try VoWLANPCMHandshake.makeCall(binding: binding, credential: credential)
        }
        switch self {
        case let .vowlan(_, credential): return try VoWLANPCMHandshake.make(credential: credential)
        }
    }
}

enum VoWLANPCMHandshake {
    static func makeCall(binding: CallPCMBinding, credential: VoWLANCredential,
                         timestamp: Int64? = nil, nonce: String = VoWLANRequestSigner.makeNonce()) throws -> Data {
        guard binding.isValid else { throw VoWLANAuthError.invalidSecret }
        let signed = try VoWLANRequestSigner(credential: credential).sign(
            method: "PCM", path: "/v2/pcm/call", body: binding.body, timestamp: timestamp, nonce: nonce)
        return Data("AIRSIMVWL2 \(signed.timestamp) \(signed.nonce) \(signed.signature) \(binding.body.base64EncodedString())\n".utf8)
    }
    static func make(
        credential: VoWLANCredential,
        timestamp: Int64? = nil,
        nonce: String = VoWLANRequestSigner.makeNonce()
    ) throws -> Data {
        let signed = try VoWLANRequestSigner(credential: credential).sign(
            method: "PCM", path: "/v1/pcm", body: Data(), timestamp: timestamp, nonce: nonce
        )
        return Data("AIRSIMVWL1 \(signed.timestamp) \(signed.nonce) \(signed.signature)\n".utf8)
    }
}

final class PCMHandshakeSequence {
    private let makeHandshake: () throws -> Data

    init(makeHandshake: @escaping () throws -> Data) {
        self.makeHandshake = makeHandshake
    }

    func next() throws -> Data {
        try makeHandshake()
    }
}

enum SpeakerRoutePolicy {
    static let retryDelays: [TimeInterval] = [0, 0.15, 0.35, 0.7, 1.2]
    static let routeVerificationDelay: TimeInterval = 0.08

    static func toggledTarget(
        currentRouteIsSpeaker: Bool,
        pendingTarget: Bool? = nil
    ) -> Bool {
        !(pendingTarget ?? currentRouteIsSpeaker)
    }

    static func routeMatches(requestedSpeaker: Bool, currentRouteIsSpeaker: Bool) -> Bool {
        requestedSpeaker == currentRouteIsSpeaker
    }

    static func requestedSpeakerAfterSystemRouteChange(
        requestedSpeaker: Bool,
        observedRouteIsSpeaker: Bool
    ) -> Bool {
        // observedRouteIsSpeaker is deliberately not adopted: CallKit can briefly expose the
        // previous playback route while activating a new call. Only the user's button changes
        // the requested override.
        _ = observedRouteIsSpeaker
        return requestedSpeaker
    }
}

/// 管理 iPhone/iPad 内置麦克风、扬声器与 VoWLAN 网络 PCM 之间的双向通话音频。
@MainActor
final class AudioSessionController: ObservableObject {
    @Published private(set) var active = false
    @Published private(set) var routeDescription = ""
    @Published private(set) var transportReady = false
    @Published private(set) var isPCMReconnecting = false
    var onPCMRecoveryFailure: ((String) -> Void)?
    @Published private(set) var hasReceivedEarlyMedia = false
    @Published private(set) var diagnosticDescription = ""
    @Published private(set) var moduleDiagnosticDescription = ""
    @Published private(set) var speakerEnabled = false
    @Published private(set) var speakerRoutePending = false
    @Published var errorMessage: String?

    private var engine: AVAudioEngine?
    private(set) var sessionOwner: UUID?
    private(set) var receiveOnly = false
    private var earlyMediaLease: EarlyMediaLeaseState?
    private var earlyMediaClockOffset: TimeInterval = 0
    private var captureInstalled = false
    private var player: AVAudioPlayerNode?
    private var transport: NetworkPCMTransport?
    var recordingTap: CallRecordingTap? {
        active && transportReady && !receiveOnly ? transport?.recordingTap : nil
    }
    private var encoder: VoicePCMEncoder?
    private let microphoneAccess: () async -> Bool
    private let toneOutput: any CallToneOutput
    private var currentCallTone: CallTone?
    private var endedToneTask: Task<Void, Never>?
    var hasCallTone: Bool { currentCallTone != nil }
    private var muted = false
    private var requestedSpeakerOverride = false
    private var speakerRouteRetryTask: Task<Void, Never>?
    private var speakerRouteRetryID = UUID()
    private let applySpeakerOverride: (Bool) throws -> Void
    private let observesSpeakerOutput: () -> Bool
    private var sessionActivationManagedByCallKit = false
    private var routeChangeObserver: NSObjectProtocol?
    private var playbackQueue = PlaybackQueueTracker(maximumFrames: 4_000)
    private var startupUptime: TimeInterval = 0
    private var recordedFirstDownlink = false

    private func recordStartup(_ phase: String) {
        let elapsed = Int(max(0, ProcessInfo.processInfo.systemUptime - startupUptime) * 1_000)
        Task { await AgentVerboseTraceRecorder.shared.recordAudioStartup(
            phase: phase, elapsedMilliseconds: elapsed
        ) }
    }

    init(toneOutput: (any CallToneOutput)? = nil,
         microphoneAccess: @escaping () async -> Bool = AudioSessionController.systemMicrophoneAccess,
         applySpeakerOverride: @escaping (Bool) throws -> Void = {
             try AVAudioSession.sharedInstance().overrideOutputAudioPort($0 ? .speaker : .none)
         }, observesSpeakerOutput: @escaping () -> Bool = {
             AVAudioSession.sharedInstance().currentRoute.outputs.contains { $0.portType == .builtInSpeaker }
         }) {
        self.microphoneAccess = microphoneAccess
        self.toneOutput = toneOutput ?? SystemCallToneOutput()
        self.applySpeakerOverride = applySpeakerOverride
        self.observesSpeakerOutput = observesSpeakerOutput
        // CallKit、蓝牙或系统控制中心都可能改变输出路由，按钮状态必须跟随真实会话。
        routeChangeObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] notification in
            // Snapshot at notification delivery, before an async hop or standby
            // activation changes the shared session again. Port types only: no
            // headset names, identifiers or audio are collected.
            let session = AVAudioSession.sharedInstance()
            let previous = notification.userInfo?[AVAudioSessionRouteChangePreviousRouteKey] as? AVAudioSessionRouteDescription
            let fields: [String: String] = [
                "reason": String((notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt) ?? 0),
                "previous_outputs": previous?.outputs.map { $0.portType.rawValue }.joined(separator: ",") ?? "none",
                "outputs": session.currentRoute.outputs.map { $0.portType.rawValue }.joined(separator: ","),
                "inputs": session.currentRoute.inputs.map { $0.portType.rawValue }.joined(separator: ","),
                "category": session.category.rawValue,
                "mode": session.mode.rawValue,
                "category_options": String(session.categoryOptions.rawValue)
            ]
            Task { @MainActor [weak self] in
                self?.handleRouteChange(notification)
                await AgentVerboseTraceRecorder.shared.recordEvent(source: "APP", category: "audio-route",
                    phase: "route_changed", title: "系统音频路由变化", fields: fields)
            }
        }
    }

    deinit {
        if let routeChangeObserver {
            NotificationCenter.default.removeObserver(routeChangeObserver)
        }
    }

    var microphonePermissionIsUndetermined: Bool {
        if #available(iOS 17.0, *) {
            return AVAudioApplication.shared.recordPermission == .undetermined
        }
        return AVAudioSession.sharedInstance().recordPermission == .undetermined
    }

    func requestMicrophonePermission() async -> Bool { await microphoneAccess() }

    private static func systemMicrophoneAccess() async -> Bool {
        if #available(iOS 17.0, *) {
            return await AVAudioApplication.requestRecordPermission()
        }
        // iOS 16 仍通过 AVAudioSession 的回调接口请求录音权限。
        return await withCheckedContinuation { continuation in
            AVAudioSession.sharedInstance().requestRecordPermission { granted in
                continuation.resume(returning: granted)
            }
        }
    }

    @discardableResult
    func activateForCall(
        route: PCMRoute,
        sessionAlreadyActive: Bool = false,
        owner: UUID = UUID(),
        earlyMedia: EarlyMediaGrant? = nil,
        authorizeRecovery: NetworkPCMTransport.RecoveryAuthorization? = nil,
        callBinding: CallPCMBinding? = nil,
        isCurrent: () -> Bool = { true }
    ) async -> Bool {
        guard !Task.isCancelled, isCurrent() else { return false }
        guard !active else { return true }
        startupUptime = ProcessInfo.processInfo.systemUptime
        recordedFirstDownlink = false
        hasReceivedEarlyMedia = false
        recordStartup("phone_start")
        let receiveOnly = earlyMedia != nil
        let permission: Bool
        if receiveOnly { permission = true }
        else { permission = await requestMicrophonePermission() }
        // Authorization may outlive the call that asked for it.
        guard !Task.isCancelled, isCurrent() else { return false }
        guard permission else {
            recordStartup("failed")
            errorMessage = "需要麦克风权限才能进行双向通话"
            return false
        }

        var startupPhase = "configure_session"
        do {
            let session = AVAudioSession.sharedInstance()
            sessionActivationManagedByCallKit = sessionAlreadyActive
            if receiveOnly {
                if !sessionAlreadyActive { try session.setCategory(.playback, mode: .default) }
            } else { try configureCallAudioSession() }
            if !sessionAlreadyActive {
                try session.setActive(true, options: .notifyOthersOnDeactivation)
            }
            // 每次通话默认使用听筒；仅在用户主动开启扬声器后覆盖输出路由。
            if !receiveOnly || sessionAlreadyActive {
                try session.overrideOutputAudioPort(requestedSpeakerOverride ? .speaker : .none)
            }
            refreshRouteDescription()

            let engine = AVAudioEngine()
            let player = AVAudioPlayerNode()
            let encoder = VoicePCMEncoder()
            // 用户可能在权限弹窗或音频启动期间切换静音，新编码器必须继承期望状态。
            encoder.setMuted(muted)
            let earlyLease = earlyMedia.map(EarlyMediaLeaseState.init)
            let handshakeSequence = PCMHandshakeSequence {
                if let earlyLease { return try route.earlyMediaHandshake(earlyLease.current()) }
                return try route.handshake(binding: callBinding)
            }
            let transport = NetworkPCMTransport(
                host: route.host,
                port: NWEndpoint.Port(rawValue: route.port)!,
                handshakeSequence: handshakeSequence,
                usesTLS: route.usesTLS,
                isOverlayHost: route.isOverlayHost,
                receiveOnly: receiveOnly,
                authorizeRecovery: authorizeRecovery,
                onPCM: { [weak self] pcm in
                    Task { @MainActor [weak self] in
                        guard self?.sessionOwner == owner else { return }
                        self?.schedulePlayback(pcm)
                    }
                },
                onEvent: { [weak self] event in
                    Task { @MainActor [weak self] in
                        guard self?.sessionOwner == owner else { return }
                        self?.handleTransportEvent(event)
                    }
                }
            )

            engine.attach(player)
            startupPhase = "enable_voice_processing"
            // Switching I/O must precede all fixed-rate graph connections.
            if !receiveOnly { try engine.inputNode.setVoiceProcessingEnabled(true) }
            guard let playbackFormat = AVAudioFormat(
                commonFormat: .pcmFormatFloat32,
                sampleRate: 8_000,
                channels: 1,
                interleaved: false
            ) else {
                throw VoiceAudioError.invalidPlaybackFormat
            }
            startupPhase = "connect_playback"
            try CallAudioGraph.connectPlayback(player, engine: engine, format: playbackFormat)

            if !receiveOnly {
            let input = engine.inputNode
            // Read the final input format only after enabling VoiceProcessingIO.
            let inputFormat = input.outputFormat(forBus: 0)
            guard inputFormat.channelCount > 0, inputFormat.sampleRate >= 8_000 else {
                throw VoiceAudioError.microphoneUnavailable
            }
            startupPhase = "install_capture_tap"
            try CallAudioGraph.installCapture(input, format: nil) {
                buffer, _ in
                let pcm = encoder.encode(buffer)
                if !pcm.isEmpty { transport.sendPCM(pcm) }
            }

                captureInstalled = true
            }

            startupPhase = "start_engine"
            engine.prepare()
            try engine.start()
            player.play()
            recordStartup("engine_ready")

            self.engine = engine
            self.receiveOnly = receiveOnly
            self.earlyMediaLease = earlyLease
            if case let .vowlan(_, credential) = route { earlyMediaClockOffset = credential.clockOffset }
            sessionOwner = owner
            self.player = player
            self.encoder = encoder
            self.transport = transport
            playbackQueue.reset()
            active = true
            transportReady = false
            routeDescription = route.isOverlayHost ? "正在连接 VPN 直连语音…"
                : (route.requiresWiFi ? "正在连接 VoWLAN 语音…" : "正在连接模块网络语音…")
            diagnosticDescription = "\(DeviceContext.displayName) PCM 尚未握手"
            moduleDiagnosticDescription = ""
            errorMessage = nil
            if !receiveOnly { retryRequestedSpeakerRoute() }
            transport.start()
            return true
        } catch {
            let phase = startupPhase
            Task { await AgentVerboseTraceRecorder.shared.recordFailure(category: "vowlan", phase: phase, error: error) }
            recordStartup("failed")
            deactivate()
            errorMessage = "无法启用通话音频：\(error.localizedDescription)"
            return false
        }
    }

    /// CallKit 执行动作前先声明语音类别，真正激活由系统随后回调 didActivate。
    func prepareForCallKit() throws {
        resetSpeakerPreferenceForNewCall()
        try configureCallAudioSession()
        try AVAudioSession.sharedInstance().overrideOutputAudioPort(.none)
        sessionActivationManagedByCallKit = true
    }

    func callKitDidActivate() {
        sessionActivationManagedByCallKit = true
        retryRequestedSpeakerRoute()
    }

    func setMuted(_ muted: Bool) {
        self.muted = muted
        encoder?.setMuted(muted)
    }

    /// 根据模块通话状态播放来电铃声或呼出等待音，接通后立即让位给网络 PCM。
    func updateCallTone(for call: CallRecord?) {
        guard !active else {
            // Keep the existing waiting tone until the early stream actually
            // delivers PCM. A lease/ACK alone is not an audible announcement.
            if receiveOnly, !hasReceivedEarlyMedia { return }
            stopCallTone()
            return
        }
        guard let call else {
            // 设置页试听不属于通话状态，空闲轮询不能提前将它停止。
            if case .preview? = currentCallTone { return }
            if case .outgoingEnded? = currentCallTone { return }
            stopCallTone()
            return
        }

        if call.direction == "incoming", ["incoming", "waiting"].contains(call.state) {
            let ringtone = UserDefaults.standard.string(forKey: "airsim.ringtone") ?? "Hero"
            playCallTone(.incoming(ringtone), looping: true)
        } else if call.direction != "incoming", ["dialing", "alerting"].contains(call.state) {
            playCallTone(.outgoingWaiting, looping: true)
        } else {
            stopCallTone()
        }
    }

    /// The caller already verified the nonce-bound response proof. Renewal may
    /// only update this exact receive-only audio owner and its pinned session.
    func renewEarlyMedia(_ grant: EarlyMediaGrant, owner: UUID) -> Bool {
        guard active, receiveOnly, sessionOwner == owner, let earlyMediaLease else { return false }
        return earlyMediaLease.renew(grant, now: Int64(Date().timeIntervalSince1970 + earlyMediaClockOffset))
    }

    /// 设置页只试听一遍，不能像真实来电一样无限循环。
    func previewRingtone(named ringtone: String) {
        guard !active else { return }
        playCallTone(.preview(ringtone), looping: false)
    }

    func stopRingtonePreview() {
        guard case .preview? = currentCallTone else { return }
        stopCallTone()
    }

    func playOutgoingEndedTone() {
        guard !active else { return }
        playCallTone(.outgoingEnded, looping: false)
        endedToneTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .milliseconds(650)) } catch { return }
            guard let self, case .outgoingEnded? = self.currentCallTone else { return }
            self.stopCallTone() // release playback/ducking after the finite cue
        }
    }

    func stopCallTone(deactivateSession: Bool = true) {
        endedToneTask?.cancel(); endedToneTask = nil
        let hadTone = currentCallTone != nil
        currentCallTone = nil
        // 空闲轮询会反复调用本方法；没有铃声时绝不能停用后台待机正在使用的会话。
        // CallKit 的 didActivate 回调之后，音频会话也只能由系统释放。
        toneOutput.stop(deactivateSession: hadTone && deactivateSession && !active && !sessionActivationManagedByCallKit)
    }

    /// 切换当前通话的输出路由；关闭扬声器时交还给系统选择听筒或已连接的蓝牙设备。
    func setSpeakerEnabled(_ enabled: Bool) {
        requestedSpeakerOverride = enabled
        recordSpeakerRoute("requested")
        speakerRoutePending = !SpeakerRoutePolicy.routeMatches(
            requestedSpeaker: enabled,
            currentRouteIsSpeaker: speakerEnabled
        )
        retryRequestedSpeakerRoute()
    }

    func toggleSpeakerRoute() {
        let pendingTarget = speakerRoutePending ? requestedSpeakerOverride : nil
        setSpeakerEnabled(SpeakerRoutePolicy.toggledTarget(
            currentRouteIsSpeaker: speakerEnabled,
            pendingTarget: pendingTarget
        ))
    }

    func resetSpeakerPreferenceForNewCall() {
        speakerRouteRetryTask?.cancel()
        speakerRouteRetryTask = nil
        requestedSpeakerOverride = false
        speakerRoutePending = false
        refreshRouteDescription()
    }

    /// CallKit 的 didActivate 与 AVAudioEngine 真正启动之间存在短暂窗口。
    /// 在窗口内切换会得到 OSStatus -50，因此把用户选择保留并做有界重试。
    func retryRequestedSpeakerRoute() {
        let requested = requestedSpeakerOverride
        speakerRouteRetryTask?.cancel()
        let retryID = UUID()
        speakerRouteRetryID = retryID
        speakerRouteRetryTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if speakerRouteRetryID == retryID {
                    speakerRoutePending = false
                    speakerRouteRetryTask = nil
                }
            }
            for delay in SpeakerRoutePolicy.retryDelays {
                guard !Task.isCancelled, requestedSpeakerOverride == requested else { return }
                if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
                guard !Task.isCancelled, requestedSpeakerOverride == requested else { return }
                do {
                    try applySpeakerOverride(requested)
                    // API 返回只表示系统接受了请求；currentRoute 的切换是异步的。
                    // 等待一个很短的确认窗口，再以真实输出端口决定按钮高亮。
                    try? await Task.sleep(for: .seconds(SpeakerRoutePolicy.routeVerificationDelay))
                    guard !Task.isCancelled, requestedSpeakerOverride == requested else { return }
                    refreshRouteDescription()
                    if SpeakerRoutePolicy.routeMatches(
                        requestedSpeaker: requested,
                        currentRouteIsSpeaker: speakerEnabled
                    ) {
                        recordSpeakerRoute("confirmed")
                        return
                    }
                } catch {
                    // 音频会话还没由 CallKit 激活时保留选择，等待下一次短重试。
                    recordSpeakerRoute("retry_failed", error: error as NSError)
                }
            }
            refreshRouteDescription()
        }
    }

    private func recordSpeakerRoute(_ phase: String, error: NSError? = nil) {
        let session = AVAudioSession.sharedInstance()
        var fields = ["requested_speaker": String(requestedSpeakerOverride),
                      "observed_speaker": String(observesSpeakerOutput()),
                      "category": session.category.rawValue, "mode": session.mode.rawValue]
        if let error { fields["error_domain"] = error.domain; fields["error_code"] = String(error.code) }
        Task { await AgentVerboseTraceRecorder.shared.recordEvent(source: "APP", category: "call-audio",
            phase: "speaker_" + phase, title: "通话输出切换", fields: fields, isFailure: error != nil) }
    }

    /// 合并模块侧 D5/D6 统计，避免把 TCP 连通误判为实际存在语音。
    func updateModuleDiagnostics(_ config: MaVoAudioHostConfig) {
        var details: [String] = []
        if let routeError = config.routeError, !routeError.isEmpty {
            details.append("模块语音桥错误：\(routeError)")
        } else if config.routeRunning != true {
            details.append("模块 PCM 未启动")
        } else if config.routeSessionReady == false || config.routeReady == false {
            details.append("模块语音路由尚未就绪")
        }
        if let statistics = config.statistics, config.statisticsAvailable == true {
            details.append("D5 ↑\(statistics.uplinkBytes)B 峰值\(statistics.uplinkPeak) · D6 ↓\(statistics.downlinkBytes)B 峰值\(statistics.downlinkPeak)")
        } else if config.routeRunning == true {
            details.append("模块 PCM 已启动，等待首个统计周期")
        }
        // 只显示最后一条日志，保留真正的启动失败原因，同时避免通话页被日志刷屏。
        if let lastLog = config.logTail?.last, !lastLog.isEmpty {
            details.append("日志：\(lastLog)")
        }
        moduleDiagnosticDescription = details.joined(separator: "；")
    }

    func deactivate(preservingSharedSession: Bool = false) {
        if active { recordStartup("stopped") }
        sessionOwner = nil
        let callKitManagedSession = sessionActivationManagedByCallKit
        sessionActivationManagedByCallKit = false
        muted = false
        requestedSpeakerOverride = false
        speakerRouteRetryTask?.cancel()
        speakerRouteRetryTask = nil
        speakerRoutePending = false
        stopCallTone(deactivateSession: !preservingSharedSession)
        transport?.stop()
        transport = nil
        encoder = nil
        if let engine {
            if captureInstalled { engine.inputNode.removeTap(onBus: 0) }
            engine.stop()
        }
        captureInstalled = false
        receiveOnly = false
        earlyMediaLease = nil
        earlyMediaClockOffset = 0
        hasReceivedEarlyMedia = false
        player?.stop()
        player = nil
        engine = nil
        playbackQueue.reset()
        if !preservingSharedSession {
            do {
                let session = AVAudioSession.sharedInstance()
                // 清除本次通话的外放覆盖，避免影响下一次通话或其他 App。
                try session.overrideOutputAudioPort(.none)
                if !callKitManagedSession, !CallKitController.shared.audioSessionIsActive {
                    try session.setActive(false, options: .notifyOthersOnDeactivation)
                }
            } catch {
                errorMessage = error.localizedDescription
            }
        }
        active = false
        transportReady = false
        isPCMReconnecting = false
        routeDescription = ""
        diagnosticDescription = ""
        moduleDiagnosticDescription = ""
        refreshRouteDescription()
    }

    private func playCallTone(_ tone: CallTone, looping: Bool) {
        guard currentCallTone != tone || !toneOutput.isPlaying else { return }
        stopCallTone()

        do {
            try toneOutput.play(SynthesizedCallTone.wavData(for: tone), looping: looping, volume: tone.volume,
                                configureSession: !sessionActivationManagedByCallKit)
            currentCallTone = tone
        } catch {
            toneOutput.stop(deactivateSession: !sessionActivationManagedByCallKit)
            currentCallTone = nil
            errorMessage = "无法播放通话提示音：\(error.localizedDescription)"
        }
    }

    private func configureCallAudioSession() throws {
        let session = AVAudioSession.sharedInstance()
        // voiceChat 使用 VoiceProcessingIO，为听筒和扬声器通话提供系统回声消除。
        try session.setCategory(
            .playAndRecord,
            mode: .voiceChat,
            options: [.allowBluetoothHFP]
        )
        try session.setPreferredSampleRate(48_000)
        try session.setPreferredIOBufferDuration(0.02)
    }

    private func handleTransportEvent(_ event: NetworkPCMTransport.Event) {
        switch event {
        case .reconnecting:
            transportReady = false
            isPCMReconnecting = !receiveOnly
            diagnosticDescription = "\(DeviceContext.displayName) PCM 正在重连"
        case .connected:
            recordStartup("pcm_ready")
            transportReady = true
            isPCMReconnecting = false
            diagnosticDescription = "\(DeviceContext.displayName) PCM 已握手，等待语音数据"
            refreshRouteDescription()
            errorMessage = nil
        case let .statistics(statistics):
            let fields = ["engine_running": String(engine?.isRunning == true),
                "player_playing": String(player?.isPlaying == true),
                "uplink_bytes": String(statistics.uplinkBytes), "uplink_peak": String(statistics.uplinkPeak),
                "downlink_bytes": String(statistics.downlinkBytes), "downlink_peak": String(statistics.downlinkPeak),
                "capture_buffers": String(encoder?.capturedBuffers ?? 0),
                "input_format": receiveOnly ? "recvonly (no input node)" : (engine?.inputNode.outputFormat(forBus: 0).description ?? "none"),
                "output_format": engine?.outputNode.inputFormat(forBus: 0).description ?? "none",
                "system_output_volume": String(AVAudioSession.sharedInstance().outputVolume),
                "player_volume": String(player?.volume ?? 0),
                "player_render_sample": String(player?.lastRenderTime?.sampleTime ?? -1),
                "input_route": AVAudioSession.sharedInstance().currentRoute.inputs.map(\.portType.rawValue).joined(separator: ","),
                "output_route": AVAudioSession.sharedInstance().currentRoute.outputs.map(\.portType.rawValue).joined(separator: ",")]
            Task { await AgentVerboseTraceRecorder.shared.recordEvent(source: "APP", category: "vowlan",
                phase: "media_statistics", title: "VoWLAN 实际音频状态", fields: fields) }
            let handshakeState = transportReady ? "PCM 已握手" : "PCM 尚未握手"
            let playbackDrops = playbackQueue.droppedFrames > 0
                ? " · 播放丢弃\(playbackQueue.droppedFrames)帧"
                : ""
            diagnosticDescription = "\(DeviceContext.displayName) \(handshakeState) ↑\(statistics.uplinkBytes)B 峰值\(statistics.uplinkPeak) · ↓\(statistics.downlinkBytes)B 峰值\(statistics.downlinkPeak)\(playbackDrops)"
            refreshRouteDescription()
        case let .status(message):
            // 连接状态单独显示，避免把“尚未握手”误读成模块已经拒绝握手。
            diagnosticDescription = "\(DeviceContext.displayName) PCM：\(message)"
        case let .failed(message):
            let wasRecovering = isPCMReconnecting
            recordStartup("failed")
            transportReady = false
            isPCMReconnecting = false
            routeDescription = "网络语音未连接"
            diagnosticDescription = "\(DeviceContext.displayName) PCM 连接失败：\(message)"
            errorMessage = message
            if wasRecovering { onPCMRecoveryFailure?(message) }
        case .closed:
            transportReady = false
            isPCMReconnecting = false
        }
    }

    private func refreshRouteDescription() {
        let session = AVAudioSession.sharedInstance()
        let input = session.currentRoute.inputs.map { "\($0.portName)[\($0.portType.rawValue)]" }.joined(separator: ", ")
        let output = session.currentRoute.outputs.map { "\($0.portName)[\($0.portType.rawValue)]" }.joined(separator: ", ")
        let inputs = session.availableInputs?.map(\.portName).joined(separator: ", ") ?? "无"
        let routedToSpeaker = observesSpeakerOutput()
        if speakerEnabled != routedToSpeaker {
            speakerEnabled = routedToSpeaker
        }
        speakerRoutePending = speakerRouteRetryTask != nil && !SpeakerRoutePolicy.routeMatches(
            requestedSpeaker: requestedSpeakerOverride,
            currentRouteIsSpeaker: routedToSpeaker
        )
        routeDescription = receiveOnly ? "仅接收 → \(output.isEmpty ? "无输出" : output)"
            : "\(input.isEmpty ? "无输入" : input) ↔ 网络 PCM ↔ \(output.isEmpty ? "无输出" : output)（可用输入：\(inputs)）"
        IPhoneCloudCallSession.shared.recordAudioRoute(output.isEmpty ? "unknown" : output)
    }

    private func handleRouteChange(_ notification: Notification) {
        refreshRouteDescription()
        guard speakerRouteRetryTask == nil else { return }
        requestedSpeakerOverride = SpeakerRoutePolicy.requestedSpeakerAfterSystemRouteChange(
            requestedSpeaker: requestedSpeakerOverride,
            observedRouteIsSpeaker: speakerEnabled
        )
        speakerRoutePending = false
    }

    private func schedulePlayback(_ pcm: Data) {
        guard active, let player, !pcm.isEmpty else { return }
        let frames = pcm.count / MemoryLayout<Int16>.size
        guard frames > 0, playbackQueue.reserve(frames: frames) else { return }
        guard let format = AVAudioFormat(
                  commonFormat: .pcmFormatFloat32,
                  sampleRate: 8_000,
                  channels: 1,
                  interleaved: false
              ),
              let buffer = AVAudioPCMBuffer(
                  pcmFormat: format,
                  frameCapacity: AVAudioFrameCount(frames)
              ),
              let output = buffer.floatChannelData?[0] else {
            playbackQueue.complete(frames: frames)
            return
        }

        buffer.frameLength = AVAudioFrameCount(frames)
        if !recordedFirstDownlink {
            recordedFirstDownlink = true
            if receiveOnly {
                stopCallTone(deactivateSession: false)
                hasReceivedEarlyMedia = true
            }
            recordStartup("first_downlink")
        }
        pcm.withUnsafeBytes { rawBuffer in
            let bytes = rawBuffer.bindMemory(to: UInt8.self)
            for frame in 0 ..< frames {
                let bits = UInt16(bytes[frame * 2]) |
                    UInt16(bytes[frame * 2 + 1]) << 8
                output[frame] = Float(Int16(bitPattern: bits)) / 32_768
            }
        }
        if !receiveOnly { transport?.recordingTap.append(pcm, side: .downlink) }
        player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) {
            [weak self] _ in
            Task { @MainActor [weak self] in
                self?.playbackQueue.complete(frames: frames)
            }
        }
        if !player.isPlaying { player.play() }
    }
}

struct PlaybackQueueTracker {
    let maximumFrames: Int
    private(set) var scheduledFrames = 0
    private(set) var droppedFrames = 0

    mutating func reserve(frames: Int) -> Bool {
        guard frames > 0 else { return false }
        guard scheduledFrames + frames <= maximumFrames else {
            droppedFrames += frames
            return false
        }
        scheduledFrames += frames
        return true
    }

    mutating func complete(frames: Int) {
        scheduledFrames = max(0, scheduledFrames - max(0, frames))
    }

    mutating func reset() {
        scheduledFrames = 0
        droppedFrames = 0
    }
}

struct PCMFrameAccumulator {
    let frameBytes: Int
    private var bytes = Data()

    init(frameBytes: Int) {
        self.frameBytes = frameBytes
    }

    var pendingByteCount: Int { bytes.count }

    mutating func append(_ data: Data) -> Data? {
        guard frameBytes > 0, !data.isEmpty else { return nil }
        bytes.append(data)
        let completeByteCount = (bytes.count / frameBytes) * frameBytes
        guard completeByteCount > 0 else { return nil }
        let batch = Data(bytes.prefix(completeByteCount))
        bytes.removeFirst(completeByteCount)
        return batch
    }

    mutating func reset() {
        bytes.removeAll(keepingCapacity: false)
    }
}

/// 通话等待阶段使用的声音类型；关联值同时用于检测用户是否切换了来电铃声。
private enum CallTone: Equatable {
    case incoming(String)
    case outgoingWaiting
    case outgoingEnded
    case preview(String)

    var ringtoneName: String {
        switch self {
        case let .incoming(name), let .preview(name): return name
        case .outgoingWaiting: return "呼出等待"
        case .outgoingEnded: return "呼叫结束"
        }
    }

    var volume: Float {
        switch self {
        case .outgoingWaiting, .outgoingEnded: return 0.55
        case .incoming, .preview: return 0.85
        }
    }
}

/// 运行时合成短促、无版权依赖的 PCM 铃声，并封装为 AVAudioPlayer 可读取的 WAV。
private enum SynthesizedCallTone {
    private struct Segment {
        let frequencies: [Double]
        let duration: Double
        let amplitude: Double

        static func silence(_ duration: Double) -> Segment {
            Segment(frequencies: [], duration: duration, amplitude: 0)
        }
    }

    private static let sampleRate = 16_000

    static func wavData(for tone: CallTone) -> Data {
        let segments = pattern(for: tone)
        var samples = [Int16]()
        samples.reserveCapacity(Int(segments.reduce(0) { $0 + $1.duration } * Double(sampleRate)))

        for segment in segments {
            let sampleCount = max(1, Int(segment.duration * Double(sampleRate)))
            let envelopeSamples = min(sampleCount / 2, sampleRate / 100)
            for index in 0..<sampleCount {
                guard !segment.frequencies.isEmpty else {
                    samples.append(0)
                    continue
                }
                let time = Double(index) / Double(sampleRate)
                let wave = segment.frequencies.reduce(0.0) {
                    $0 + sin(2 * .pi * $1 * time)
                } / Double(segment.frequencies.count)
                // 每段两端加入 10 ms 淡入淡出，避免波形截断产生爆音。
                let edge = min(index, sampleCount - index - 1)
                let envelope = envelopeSamples > 0
                    ? min(1, Double(edge) / Double(envelopeSamples))
                    : 1
                let value = max(-1, min(1, wave * segment.amplitude * envelope))
                samples.append(Int16(value * Double(Int16.max)))
            }
        }
        return encodeWAV(samples)
    }

    private static func pattern(for tone: CallTone) -> [Segment] {
        if case .outgoingEnded = tone {
            // A neutral local two-note cue, never a simulated carrier announcement.
            return [Segment(frequencies: [660], duration: 0.12, amplitude: 0.3),
                    .silence(0.08), Segment(frequencies: [440], duration: 0.2, amplitude: 0.3)]
        }
        if case .outgoingWaiting = tone {
            // 425 Hz、1 秒响 4 秒停，接近国内常见呼叫等待节奏。
            return [
                Segment(frequencies: [425], duration: 1.0, amplitude: 0.34),
                .silence(4.0),
            ]
        }

        switch tone.ringtoneName {
        case "Signal":
            return [
                Segment(frequencies: [880], duration: 0.16, amplitude: 0.38), .silence(0.12),
                Segment(frequencies: [880], duration: 0.16, amplitude: 0.38), .silence(0.12),
                Segment(frequencies: [1_176], duration: 0.3, amplitude: 0.34), .silence(1.5),
            ]
        case "Beacon":
            return [
                Segment(frequencies: [523, 784], duration: 0.32, amplitude: 0.38), .silence(0.16),
                Segment(frequencies: [659, 988], duration: 0.32, amplitude: 0.38), .silence(0.16),
                Segment(frequencies: [784, 1_046], duration: 0.48, amplitude: 0.34), .silence(1.5),
            ]
        case "系统默认":
            return [
                Segment(frequencies: [440, 480], duration: 0.8, amplitude: 0.38), .silence(0.35),
                Segment(frequencies: [440, 480], duration: 0.8, amplitude: 0.38), .silence(2.0),
            ]
        default:
            return [
                Segment(frequencies: [523, 659], duration: 0.3, amplitude: 0.38), .silence(0.1),
                Segment(frequencies: [659, 784], duration: 0.3, amplitude: 0.38), .silence(0.1),
                Segment(frequencies: [784, 1_046], duration: 0.45, amplitude: 0.34), .silence(0.18),
                Segment(frequencies: [659, 784], duration: 0.3, amplitude: 0.34), .silence(1.6),
            ]
        }
    }

    private static func encodeWAV(_ samples: [Int16]) -> Data {
        let pcmByteCount = UInt32(samples.count * MemoryLayout<Int16>.size)
        var data = Data()
        data.reserveCapacity(44 + Int(pcmByteCount))
        data.append(contentsOf: "RIFF".utf8)
        append(UInt32(36) + pcmByteCount, to: &data)
        data.append(contentsOf: "WAVEfmt ".utf8)
        append(UInt32(16), to: &data)
        append(UInt16(1), to: &data)
        append(UInt16(1), to: &data)
        append(UInt32(sampleRate), to: &data)
        append(UInt32(sampleRate * 2), to: &data)
        append(UInt16(2), to: &data)
        append(UInt16(16), to: &data)
        data.append(contentsOf: "data".utf8)
        append(pcmByteCount, to: &data)
        for sample in samples { append(UInt16(bitPattern: sample), to: &data) }
        return data
    }

    private static func append<T: FixedWidthInteger>(_ value: T, to data: inout Data) {
        var littleEndian = value.littleEndian
        withUnsafeBytes(of: &littleEndian) { data.append(contentsOf: $0) }
    }
}

/// 维护低延迟 TCP 字节流；每次连接尝试都生成新的认证握手。
final class NetworkPCMTransport: @unchecked Sendable {
    let recordingTap = CallRecordingTap()
    enum Event: Sendable {
        case connected
        case reconnecting
        case statistics(NetworkPCMStatistics)
        case status(String)
        case failed(String)
        case closed
    }

    enum RecoveryPermission: Sendable { case allowed, retry, stop }
    typealias RecoveryAuthorization = @MainActor @Sendable (_ beforeHandshake: Bool) async -> RecoveryPermission

    private let host: String
    private let port: NWEndpoint.Port
    private let handshakeSequence: PCMHandshakeSequence
    private let authorizeRecovery: RecoveryAuthorization?
    private let usesTLS: Bool
    private let receiveOnly: Bool
    private let isOverlayHost: Bool
    private let queue = DispatchQueue(label: "com.jieden.airsim.network-pcm")
    private let uptime: @Sendable () -> TimeInterval
    private let onPCM: @Sendable (Data) -> Void
    private let onEvent: @Sendable (Event) -> Void
    private var connection: NWConnection?
    private var generation = 0
    private var stopped = false
    private var readyForPCM = false
    private var pcmAccumulator = PCMFrameAccumulator(frameBytes: 320)
    private var retryDeadline: TimeInterval?
    private var retryDelay: TimeInterval = 0.25
    private var recovering = false
    private var authorizationTask: Task<Void, Never>?
    private var uplinkBytes: UInt64 = 0
    private var uplinkPeak = 0
    private var downlinkBytes: UInt64 = 0
    private var downlinkPeak = 0
    private var nextStatisticsEmission: UInt64 = 0
    private var fallbackAttempted = false

    private static let acknowledgement = Data("AIRSIMREADY".utf8)
    // 模块首次加载语音驱动、ACDB 校准和 D4 route session 最坏需要约 35 秒。
    private static let coldStartRetryWindow: TimeInterval = 45
    private static let earlyMediaRecoveryWindow: TimeInterval = 15

    private var retryTimeRemaining: TimeInterval {
        retryDeadline.map { $0 - uptime() } ?? .infinity
    }

    init(
        host: String,
        port: NWEndpoint.Port,
        handshakeSequence: PCMHandshakeSequence,
        usesTLS: Bool,
        isOverlayHost: Bool,
        receiveOnly: Bool = false,
        authorizeRecovery: RecoveryAuthorization? = nil,
        uptime: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        onPCM: @escaping @Sendable (Data) -> Void,
        onEvent: @escaping @Sendable (Event) -> Void
    ) {
        self.host = host
        self.port = port
        self.handshakeSequence = handshakeSequence
        self.authorizeRecovery = authorizeRecovery
        self.usesTLS = usesTLS
        self.isOverlayHost = isOverlayHost
        self.receiveOnly = receiveOnly
        self.uptime = uptime
        self.onPCM = onPCM
        self.onEvent = onEvent
    }

    func start() {
        queue.async { [self] in
            stopped = false
            uplinkBytes = 0
            uplinkPeak = 0
            downlinkBytes = 0
            downlinkPeak = 0
            nextStatisticsEmission = 0
            fallbackAttempted = false
            recovering = false
            retryDeadline = uptime() + Self.coldStartRetryWindow
            retryDelay = 0.25
            startAttempt()
        }
    }

    func stop() {
        recordingTap.finish()
        queue.async { [self] in
            guard !stopped else { return }
            stopped = true
            readyForPCM = false
            cancelAttempt()
            onEvent(.closed)
        }
    }

    func sendPCM(_ pcm: Data, capturedAt: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        guard !receiveOnly, !pcm.isEmpty else { return }
        queue.async { [self] in
            guard readyForPCM, let connection else { return }
            let attempt = generation
            recordingTap.append(pcm, side: .uplink, at: capturedAt)
            connection.send(content: pcm, completion: .contentProcessed { [weak self] error in
                guard let self else { return }
                self.queue.async {
                    guard !self.stopped, self.generation == attempt else { return }
                    if let error {
                        self.retryOrFail("麦克风上行发送失败：\(error.localizedDescription)", attempt: attempt)
                        return
                    }
                    self.uplinkBytes += UInt64(pcm.count)
                    self.uplinkPeak = max(self.uplinkPeak, Self.peak(of: pcm))
                    self.emitStatisticsIfNeeded()
                }
            })
        }
    }

    private func startAttempt() {
        guard !stopped else { return }
        guard retryTimeRemaining > 0 else {
            fail()
            return
        }
        generation += 1
        let attempt = generation
        let usesWiFi = !usesTLS && !fallbackAttempted && LocalWiFiSubnet.contains(host)
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 2
        tcp.keepaliveInterval = 2
        tcp.keepaliveCount = 3
        let parameters = NWParameters(tls: usesTLS ? NWProtocolTLS.Options() : nil, tcp: tcp)
        if usesWiFi { parameters.requiredInterfaceType = .wifi }
        let connection = NWConnection(host: NWEndpoint.Host(host), port: port, using: parameters)
        self.connection = connection
        readyForPCM = false
        onEvent(.status(usesTLS ? "正在通过自建 TLS 网关连接音频" : isOverlayHost ? "正在通过 VPN 直连 PCM" : (usesWiFi ? "正在通过 VoWLAN 连接 PCM" : "正在通过系统路由连接 PCM")))
        connection.pathUpdateHandler = { [weak self, weak connection] path in
            guard let self, connection != nil else { return }
            self.queue.async {
                guard !self.stopped, self.generation == attempt else { return }
                let interfaces = path.availableInterfaces.map { String(describing: $0.type) }.joined(separator: ",")
                let route = path.status == .satisfied ? "可用" : "不可用"
                self.onEvent(.status("PCM 网络路径\(route)：\(interfaces.isEmpty ? "未知接口" : interfaces)"))
                if self.readyForPCM, path.status != .satisfied {
                    self.retryOrFail("PCM 网络路径已失效", attempt: attempt)
                }
            }
        }
        connection.viabilityUpdateHandler = { [weak self] viable in
            guard let self, !viable, self.readyForPCM else { return }
            self.retryOrFail("PCM 连接已失去可用性", attempt: attempt)
        }
        connection.stateUpdateHandler = { [weak self, weak connection] state in
            guard let self, let connection else { return }
            self.queue.async {
                guard !self.stopped, self.generation == attempt else { return }
                switch state {
                case .ready:
                    self.withRecoveryPermission(attempt: attempt, beforeHandshake: true) { [weak self] in
                        self?.sendHandshake(connection, attempt: attempt)
                    }
                case let .waiting(error):
                    // NWConnection 在模块 helper 冷启动时会短暂报告 POSIX 61；
                    // 这是可恢复状态，不能把底层错误原样暴露成通话失败。
                    if self.readyForPCM {
                        self.retryOrFail(error.localizedDescription, attempt: attempt)
                    } else {
                        self.onEvent(.status(self.transientStatus(for: error)))
                    }
                case let .failed(error):
                    self.retryOrFail(error.localizedDescription, attempt: attempt, allowFallback: usesWiFi)
                case .cancelled:
                    break
                default:
                    break
                }
            }
        }
        connection.start(queue: queue)
        let timeout = min(8, max(0, retryTimeRemaining))
        queue.asyncAfter(deadline: .now() + timeout) { [weak self] in
            guard let self, !self.stopped, self.generation == attempt,
                  !self.readyForPCM else { return }
            self.retryOrFail("连接 VoWLAN PCM 超时", attempt: attempt, allowFallback: usesWiFi)
        }
    }

    private func sendHandshake(_ connection: NWConnection, attempt: Int) {
        let handshake: Data
        do {
            handshake = try handshakeSequence.next()
        } catch {
            retryOrFail("PCM 认证握手生成失败：\(error.localizedDescription)", attempt: attempt)
            return
        }
        connection.send(content: handshake, completion: .contentProcessed {
            [weak self, weak connection] error in
            guard let self, let connection else { return }
            self.queue.async {
                guard !self.stopped, self.generation == attempt else { return }
                if let error {
                    self.retryOrFail(error.localizedDescription, attempt: attempt, allowFallback: true)
                } else {
                    self.receiveAcknowledgement(connection, attempt: attempt)
                }
            }
        })
    }

    private func receiveAcknowledgement(_ connection: NWConnection, attempt: Int) {
        connection.receive(
            minimumIncompleteLength: Self.acknowledgement.count,
            maximumLength: 4_096
        ) { [weak self, weak connection] data, _, isComplete, error in
            guard let self, let connection else { return }
            self.queue.async {
                guard !self.stopped, self.generation == attempt else { return }
                if let error {
                    self.retryOrFail(error.localizedDescription, attempt: attempt, allowFallback: true)
                    return
                }
                guard var data, data.count >= Self.acknowledgement.count,
                      data.prefix(Self.acknowledgement.count) == Self.acknowledgement else {
                    self.retryOrFail("模块网络 PCM 握手无效", attempt: attempt, allowFallback: true)
                    return
                }
                data.removeFirst(Self.acknowledgement.count)
                let firstPCM = data
                self.withRecoveryPermission(attempt: attempt, beforeHandshake: false) { [weak self] in
                    guard let self else { return }
                    guard !isComplete else {
                        self.retryOrFail("模块网络 PCM 已断开", attempt: attempt)
                        return
                    }
                    self.readyForPCM = true
                    self.recovering = false
                    self.retryDelay = 0.25
                    self.onEvent(.connected)
                    self.emitStatisticsIfNeeded(force: true)
                    if !firstPCM.isEmpty { self.consumeDownlink(firstPCM) }
                    self.receiveLoop(connection, attempt: attempt)
                }
            }
        }
    }

    private func receiveLoop(_ connection: NWConnection, attempt: Int) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 4_096) {
            [weak self, weak connection] data, _, isComplete, error in
            guard let self, let connection else { return }
            self.queue.async {
                guard !self.stopped, self.generation == attempt else { return }
                if let data, !data.isEmpty { self.consumeDownlink(data) }
                if let error {
                    self.retryOrFail(error.localizedDescription, attempt: attempt, allowFallback: true)
                } else if isComplete {
                    self.retryOrFail("模块网络 PCM 已断开", attempt: attempt, allowFallback: true)
                } else {
                    self.receiveLoop(connection, attempt: attempt)
                }
            }
        }
    }

    private func consumeDownlink(_ data: Data) {
        downlinkBytes += UInt64(data.count)
        downlinkPeak = max(downlinkPeak, Self.peak(of: data))
        emitStatisticsIfNeeded()
        // 一次 Network.framework 回调中的完整 20 ms 帧合并后再跨到主线程，
        // 避免每个小帧各创建一个 MainActor task 造成播放调度抖动。
        if let batch = pcmAccumulator.append(data) { onPCM(batch) }
    }

    private func emitStatisticsIfNeeded(force: Bool = false) {
        let now = DispatchTime.now().uptimeNanoseconds
        guard force || now >= nextStatisticsEmission else { return }
        nextStatisticsEmission = now + 1_000_000_000
        onEvent(.statistics(NetworkPCMStatistics(
            uplinkBytes: uplinkBytes,
            uplinkPeak: uplinkPeak,
            downlinkBytes: downlinkBytes,
            downlinkPeak: downlinkPeak
        )))
    }

    private static func peak(of pcm: Data) -> Int {
        pcm.withUnsafeBytes { rawBuffer in
            let bytes = rawBuffer.bindMemory(to: UInt8.self)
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

    /// Revalidate the original call around the authenticated, call-bound handshake.
    /// Hold both directions until the second check succeeds.
    private func withRecoveryPermission(attempt: Int, beforeHandshake: Bool, proceed: @escaping @Sendable () -> Void) {
        guard recovering, let authorizeRecovery else { proceed(); return }
        authorizationTask = Task { [weak self] in
            let permission = await authorizeRecovery(beforeHandshake)
            guard !Task.isCancelled, let self else { return }
            self.queue.async {
                guard self.generation == attempt, !self.stopped else { return }
                self.authorizationTask = nil
                switch permission {
                case .allowed: proceed()
                case .retry: self.retryOrFail("等待原通话恢复", attempt: attempt)
                case .stop:
                    self.stopped = true
                    self.cancelAttempt()
                    self.onEvent(.closed)
                }
            }
        }
    }

    private func cancelAttempt() {
        generation += 1
        authorizationTask?.cancel()
        authorizationTask = nil
        connection?.cancel()
        connection = nil
        pcmAccumulator.reset()
    }

    private func retryOrFail(_ message: String, attempt: Int, allowFallback: Bool = false) {
        guard !stopped, generation == attempt else { return }
        if readyForPCM {
            recovering = true
            retryDeadline = uptime() + (receiveOnly ? Self.earlyMediaRecoveryWindow : VoWLANCallRecoveryPolicy.window)
            fallbackAttempted = false
            onEvent(.reconnecting)
        }
        readyForPCM = false
        cancelAttempt()
        guard retryTimeRemaining > 0 else { fail(); return }
        if allowFallback && !fallbackAttempted && !usesTLS && LocalWiFiSubnet.contains(host) {
            fallbackAttempted = true
        }
        if !recovering { onEvent(.status(transientStatus(for: message))) }
        let retry = generation
        queue.asyncAfter(deadline: .now() + retryDelay) { [weak self] in
            guard let self, self.generation == retry else { return }
            self.startAttempt()
        }
        if recovering, !receiveOnly { retryDelay = min(4, retryDelay * 2) }
    }

    private func fail() {
        guard !stopped else { return }
        stopped = true
        readyForPCM = false
        cancelAttempt()
        let message = recovering
            ? (receiveOnly ? "接通前音频重连超时" : "音频连接恢复超时，通话已结束，请重新拨号")
            : "等待 Android 语音桥就绪超时，请保持 Android 在线后重试通话"
        onEvent(.failed(message))
    }

    /// 将启动阶段的底层连接错误压缩为用户可理解的可恢复状态。
    private func transientStatus(for error: NWError) -> String {
        transientStatus(for: error.localizedDescription)
    }

    private func transientStatus(for message: String) -> String {
        let normalized = message.lowercased()
        if normalized.contains("connection refused") || normalized.contains("错误 61") {
            return "模块语音桥启动中，正在重试连接…"
        }
        return "模块语音桥启动中，正在重试网络 PCM…"
    }
}

struct NetworkPCMStatistics: Sendable {
    let uplinkBytes: UInt64
    let uplinkPeak: Int
    let downlinkBytes: UInt64
    let downlinkPeak: Int
}

/// 对麦克风做语音带限与线性降采样，输出模块需要的 8 kHz PCM16LE。
final class VoicePCMEncoder: @unchecked Sendable {
    private let lock = NSLock()
    private var conditioner = VoiceCaptureConditioner()
    private var samples: [Float] = []
    private var position = 0.0
    private var sampleRate = 0.0
    private var muted = false
    private var bufferCount: UInt64 = 0
    var capturedBuffers: UInt64 { lock.withLock { bufferCount } }

    func setMuted(_ muted: Bool) {
        lock.lock()
        self.muted = muted
        lock.unlock()
    }

    func encode(_ buffer: AVAudioPCMBuffer) -> Data {
        lock.withLock { bufferCount &+= 1 }
        guard let input = buffer.floatChannelData?[0] else { return Data() }
        let frameCount = Int(buffer.frameLength)
        let copied = Array(UnsafeBufferPointer(start: input, count: frameCount))
        let rate = buffer.format.sampleRate

        lock.lock()
        defer { lock.unlock() }
        if sampleRate != rate {
            sampleRate = rate
            samples.removeAll(keepingCapacity: true)
            position = 0
            conditioner.reset(sampleRate: rate)
        }
        samples.append(contentsOf: conditioner.process(copied, sampleRate: rate))
        let step = rate / 8_000
        var pcm = Data()
        pcm.reserveCapacity(frameCount / max(1, Int(step)) * 2 + 4)

        while position + 1 < Double(samples.count) {
            let lower = Int(position)
            let fraction = Float(position - Double(lower))
            let value = samples[lower] * (1 - fraction) + samples[lower + 1] * fraction
            let scaled = muted ? Int16(0) : Int16(max(-1, min(1, value)) * 32_767)
            var littleEndian = scaled.littleEndian
            withUnsafeBytes(of: &littleEndian) { pcm.append(contentsOf: $0) }
            position += step
        }
        let consumed = max(0, min(Int(position), samples.count - 1))
        if consumed > 0 {
            samples.removeFirst(consumed)
            position -= Double(consumed)
        }
        return pcm
    }
}

/// 两级低通避免降采样混叠，高通去除直流与桌面低频振动。
private struct VoiceCaptureConditioner {
    private var sampleRate = 0.0
    private var previousInput: Float = 0
    private var highPassOutput: Float = 0
    private var lowPassStage1: Float = 0
    private var lowPassStage2: Float = 0

    mutating func process(_ samples: [Float], sampleRate: Double) -> [Float] {
        guard sampleRate > 0, !samples.isEmpty else { return [] }
        if self.sampleRate != sampleRate { reset(sampleRate: sampleRate) }
        let timeStep = 1 / sampleRate
        let highPassRC = 1 / (2 * Double.pi * 80)
        let highPassAlpha = Float(highPassRC / (highPassRC + timeStep))
        let lowPassCutoff = min(3_400, sampleRate * 0.45)
        let lowPassAlpha = Float(1 - exp(-2 * Double.pi * lowPassCutoff / sampleRate))
        return samples.map { sample in
            highPassOutput = highPassAlpha * (highPassOutput + sample - previousInput)
            previousInput = sample
            lowPassStage1 += lowPassAlpha * (highPassOutput - lowPassStage1)
            lowPassStage2 += lowPassAlpha * (lowPassStage1 - lowPassStage2)
            return max(-1, min(1, lowPassStage2))
        }
    }

    mutating func reset(sampleRate: Double = 0) {
        self.sampleRate = sampleRate
        previousInput = 0
        highPassOutput = 0
        lowPassStage1 = 0
        lowPassStage2 = 0
    }
}

enum VoiceAudioError: LocalizedError {
    case microphoneUnavailable
    case invalidPlaybackFormat
    case tonePlaybackFailed

    var errorDescription: String? {
        switch self {
        case .microphoneUnavailable: return "没有可用的麦克风输入设备"
        case .invalidPlaybackFormat: return "无法创建 8 kHz 通话播放格式"
        case .tonePlaybackFailed: return "系统拒绝启动提示音播放器"
        }
    }
}
