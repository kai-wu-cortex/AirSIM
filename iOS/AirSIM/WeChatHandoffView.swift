import AVFoundation
import CallKit
import SwiftUI

/// Foreground only. Deliberately outside carrier ownership, recording and call history.
@MainActor
final class WeChatAudioSession: ObservableObject {
    enum Phase { case idle, requesting, connecting, talking }
    @Published private(set) var phase = Phase.idle
    @Published private(set) var message = ""
    @Published private(set) var levels = WeChatLevels()
    @Published private(set) var muted = false
    private var owner: UUID?
    private var connection: WeChatTransport?
    private var engine: AVAudioEngine?
    private var player: AVAudioPlayerNode?
    private var encoder: VoicePCMEncoder?
    private var installed = false
    private var ownsAudioSession = false
    private var playback = PlaybackQueueTracker(maximumFrames: 1600)
    private let calls = CXCallObserver()
    private var monitor: Task<Void, Never>?
    private var previousIdleSetting: Bool?
    private weak var model: AppModel?

    private func busy(_ model: AppModel) -> Bool {
        model.vowlan.callInProgress() || model.activeCall != nil || model.pendingOutgoingCall != nil
            || model.remoteCall != nil || model.audio.active || CallKitController.shared.audioSessionIsActive
            || calls.calls.contains(where: { !$0.hasEnded })
    }

    static func destination(_ model: AppModel) -> (VoWLANEndpoint, String)? {
        guard let endpoint = model.vowlan.availability.endpoint,
              let id = model.vowlan.authenticatedAgentID(for: endpoint),
              WeChatRequest.matchesDevice(endpoint, verified: id, selected: model.currentAndroidAgent?.id)
        else { return nil }
        return (endpoint, id)
    }

    func start(model: AppModel, pin: String) {
        guard phase == .idle else { return }
        guard !busy(model) else { message = WeChatFailure.busy.localizedDescription; return }
        guard let (endpoint, id) = Self.destination(model),
              let credential = VoWLANCredentialStore.load(agentID: id) else {
            message = WeChatFailure.unavailable.localizedDescription
            return
        }
        self.model = model
        let token = UUID()
        owner = token
        message = ""
        levels = WeChatLevels()
        phase = .requesting
        Task { [weak self] in
            let granted = await model.audio.requestMicrophonePermission()
            guard let self, owner == token else { return }
            guard granted else { stop(.microphone); return }
            guard !busy(model) else { stop(.busy); return }
            guard let (current, selected) = Self.destination(model), current == endpoint, selected == id,
                  UIApplication.shared.applicationState == .active else { stop(.unavailable); return }
            do {
                let transport = try WeChatTransport(endpoint: endpoint, credential: credential, pin: pin) {
                    [weak self] event in
                    Task { @MainActor [weak self] in
                        guard let self, self.owner == token else { return }
                        self.handle(event, token: token)
                    }
                }
                phase = .connecting
                connection = transport
                previousIdleSetting = UIApplication.shared.isIdleTimerDisabled
                UIApplication.shared.isIdleTimerDisabled = true
                transport.start()
                monitor = Task { [weak self] in
                    var tick = 0
                    while !Task.isCancelled {
                        try? await Task.sleep(nanoseconds: 400_000_000)
                        guard let self, self.owner == token else { return }
                        if self.busy(model) { self.stop(.busy); return }
                        if tick.isMultiple(of: 4) {
                            guard model.currentAndroidAgent?.id == id,
                                  VoWLANCredentialStore.load(agentID: id)?.secret == credential.secret
                            else { self.stop(.unavailable); return }
                        }
                        tick += 1
                    }
                }
            } catch { stop(error as? WeChatFailure ?? .unavailable) }
        }
    }

    private func handle(_ event: WeChatTransport.Event, token: UUID) {
        switch event {
        case .ready:
            guard phase == .connecting, let connection, let model, !busy(model) else { stop(.busy); return }
            do {
                try activate(connection)
                phase = .talking
            } catch {
                stop(.microphone)
            }
        case let .pcm(frame):
            guard phase == .talking else { return }
            play(frame, token: token)
        case let .levels(stats): levels = stats
        case let .ended(reason): stop(reason)
        }
    }

    private func activate(_ transport: WeChatTransport) throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .voiceChat, options: [.allowBluetoothHFP])
        try session.setPreferredIOBufferDuration(0.02)
        try session.setActive(true)
        ownsAudioSession = true
        try session.overrideOutputAudioPort(.none)
        let engine = AVAudioEngine()
        self.engine = engine
        let player = AVAudioPlayerNode()
        self.player = player
        engine.attach(player)
        try engine.inputNode.setVoiceProcessingEnabled(true)
        guard let format = AVAudioFormat(standardFormatWithSampleRate: 8_000, channels: 1) else {
            throw WeChatFailure.unsupported
        }
        try CallAudioGraph.connectPlayback(player, engine: engine, format: format)
        let encoder = VoicePCMEncoder()
        self.encoder = encoder
        try CallAudioGraph.installCapture(engine.inputNode, format: nil) { buffer, _ in
            transport.sendPCM(encoder.encode(buffer))
        }
        installed = true
        engine.prepare()
        try engine.start()
    }

    private func play(_ frame: Data, token: UUID) {
        let frames = frame.count / 2
        guard let player, let engine, engine.isRunning else { stop(.disconnected); return }
        guard playback.reserve(frames: frames) else { return }
        guard let buffer = AVAudioPCMBuffer(pcmFormat: player.outputFormat(forBus: 0),
                                             frameCapacity: AVAudioFrameCount(frames)),
              let samples = buffer.floatChannelData?[0] else { stop(.unsupported); return }
        buffer.frameLength = AVAudioFrameCount(frames)
        frame.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            for i in 0..<frames {
                let sample = UInt16(bytes[2*i]) | (UInt16(bytes[2*i+1]) << 8)
                samples[i] = Float(Int16(bitPattern: sample)) / 32768
            }
        }
        player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.owner == token else { return }
                self.playback.complete(frames: frames)
            }
        }
        if !player.isPlaying { player.play() }
    }

    func toggleMute() {
        muted.toggle()
        encoder?.setMuted(muted)
    }

    func stop(_ reason: WeChatFailure? = nil) {
        guard owner != nil else { return }
        owner = nil
        monitor?.cancel()
        monitor = nil
        connection?.stop()
        connection = nil
        if installed { engine?.inputNode.removeTap(onBus: 0) }
        installed = false
        player?.stop()
        engine?.stop()
        engine = nil
        player = nil
        encoder = nil
        playback.reset()
        if ownsAudioSession, let model, !busy(model) {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
        ownsAudioSession = false
        if let previousIdleSetting { UIApplication.shared.isIdleTimerDisabled = previousIdleSetting }
        previousIdleSetting = nil
        phase = .idle
        muted = false
        message = reason?.localizedDescription ?? "接力已停止。微信通话仍由安卓控制。"
    }
}

struct WeChatHandoffView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject var discovery: VoWLANController
    @StateObject private var session = WeChatAudioSession()
    @State private var pin = ""
    @FocusState private var editing: Bool

    private var available: Bool { WeChatAudioSession.destination(model) != nil }

    var body: some View {
        Form {
            Section {
                LabeledContent("当前设备", value: model.currentAndroidAgent?.deviceName ?? "未选择")
                HStack {
                    Label("VoWLAN", systemImage: "wifi")
                    Spacer()
                    Text(available ? "本地已验证" : "等待同一 Wi-Fi 连接")
                        .foregroundStyle(.secondary)
                }
            } footer: {
                Text("仅限 Android 13 及以上的 AirSIM 独立版和 Shizuku。仅接力已接通的微信语音，每次需要重新允许。")
            }
            if session.phase == .idle {
                Section {
                    SecureField("6 位接力码", text: $pin)
                        .keyboardType(.numberPad)
                        .textContentType(.oneTimeCode)
                        .focused($editing)
                        .onChange(of: pin) { value in
                            pin = String(value.filter { $0.isASCII && $0.isNumber }.prefix(6))
                        }
                        .accessibilityIdentifier("wechat.code")
                    Button {
                        editing = false
                        session.start(model: model, pin: pin)
                        pin = ""
                    } label: {
                        Label("接到此 iPhone", systemImage: "phone.arrow.down.left")
                    }
                    .disabled(!available || !WeChatRequest.validPIN(pin))
                    .accessibilityIdentifier("wechat.start")
                } header: {
                    Text("本次通话")
                } footer: {
                    Text("请在安卓微信接通语音并告知对方，再打开安卓 AirSIM → 设置 → 微信语音接力，点「允许本次通话」。")
                }
                if !session.message.isEmpty {
                    Section { Label(session.message, systemImage: "info.circle") }
                }
            } else {
                Section {
                    switch session.phase {
                    case .requesting: ProgressView("等待麦克风授权")
                    case .connecting: ProgressView("正在确认微信和安卓音频路由")
                    case .talking:
                        Label("已接到 iPhone", systemImage: "waveform.circle.fill")
                            .foregroundStyle(.green)
                        Button { session.toggleMute() } label: {
                            Label(session.muted ? "打开麦克风" : "静音麦克风",
                                  systemImage: session.muted ? "mic.slash.fill" : "mic.fill")
                        }
                    case .idle: EmptyView()
                    }
                    Button(role: .destructive) { session.stop() } label: {
                        Label("停止接力", systemImage: "stop.circle")
                    }
                    .accessibilityIdentifier("wechat.stop")
                } footer: {
                    Text("请保持两端页面在前台，确认安卓听筒和扬声器无声。停止接力后声音会回到安卓，微信通话保持接通。")
                }
            }
            if session.levels.down > 0 {
                Section {
                    counts("下行 · 微信到 iPhone", total: session.levels.down, signal: session.levels.downSignal)
                    counts("上行 · iPhone 到微信", total: session.levels.up, signal: session.levels.upSignal)
                } header: {
                    Text("本次音频")
                } footer: {
                    Text("帧数用于检查传输。请双方轮流说话，确认彼此听得见。接力不保存音频。")
                }
            }
        }
        .navigationTitle("微信语音接力")
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("settings.page.weChat")
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("完成") { editing = false }
            }
        }
        .onChange(of: scenePhase) { phase in
            if phase == .background || (phase == .inactive && session.phase != .requesting) {
                pin = ""
                session.stop()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) { note in
            if let value = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
               value == AVAudioSession.InterruptionType.began.rawValue { session.stop(.busy) }
        }
        .onDisappear { pin = ""; session.stop() }
    }

    private func counts(_ label: String, total: Int, signal: Int) -> some View {
        LabeledContent(label) {
            Text("\(total) 帧 · 有信号 \(signal)").monospacedDigit().foregroundStyle(.secondary)
        }
    }
}
