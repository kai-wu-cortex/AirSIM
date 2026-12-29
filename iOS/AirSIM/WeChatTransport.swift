import Foundation
import Network

struct WeChatLevels: Equatable, Sendable {
    var up = 0, down = 0
    var upSignal = 0, downSignal = 0
}

/// One foreground, non-reconnecting channel. All wire state belongs to the serial queue.
final class WeChatTransport: @unchecked Sendable {
    enum Event {
        case ready
        case pcm(Data)
        case levels(WeChatLevels)
        case ended(WeChatFailure)
    }
    private let queue = DispatchQueue(label: "AirSIM.WeChatAudio", qos: .userInitiated)
    private let connection: NWConnection
    private let request: WeChatRequest
    private let notify: @Sendable (Event) -> Void
    private var wire: WeChatWire?
    private var stopped = false
    private var active = false
    private var pending = Data()
    private var inFlight = 0
    private var lastDown = 0.0
    private var lastUp = 0.0
    private var levels = WeChatLevels()
    private var timeout: DispatchSourceTimer?

    convenience init(endpoint: VoWLANEndpoint, credential: VoWLANCredential, pin: String,
                     handler: @escaping @Sendable (Event) -> Void) throws {
        let request = try WeChatRequest(endpoint, credential: credential, pin: pin)
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        let parameters = NWParameters(tls: nil, tcp: tcp)
        parameters.requiredInterfaceType = .wifi
        guard let port = NWEndpoint.Port(rawValue: endpoint.controlPort) else { throw WeChatFailure.unavailable }
        self.init(connection: NWConnection(host: .init(endpoint.host), port: port, using: parameters),
                  request: request, handler: handler)
    }

    init(connection: NWConnection, request: WeChatRequest, handler: @escaping @Sendable (Event) -> Void) {
        self.connection = connection
        self.request = request
        notify = handler
    }

    func start() {
        queue.async { [weak self] in
            guard let self, !stopped, timeout == nil else { return }
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timeout = timer
            lastDown = ProcessInfo.processInfo.systemUptime
            lastUp = lastDown
            timer.schedule(deadline: .now() + 0.5, repeating: 0.5)
            timer.setEventHandler { [weak self] in
                guard let self else { return }
                let limit = active ? 3.0 : 7.0
                if ProcessInfo.processInfo.systemUptime - min(lastDown, lastUp) > limit { finish(.timeout) }
            }
            timer.resume()
            connection.stateUpdateHandler = { [weak self] state in
                guard let self, !stopped else { return }
                switch state {
                case .ready: handshake()
                case .waiting, .failed, .cancelled: finish(.disconnected)
                default: break
                }
            }
            connection.viabilityUpdateHandler = { [weak self] viable in
                if !viable && self?.active == true { self?.finish(.disconnected) }
            }
            connection.start(queue: queue)
        }
    }

    func stop() {
        queue.async { self.finish(nil) }
    }

    private func finish(_ reason: WeChatFailure?) {
        guard !stopped else { return }
        stopped = true
        active = false
        pending = Data()
        wire = nil
        timeout?.cancel()
        timeout = nil
        connection.cancel()
        if let reason { notify(.ended(reason)) }
    }

    private func receive(_ size: Int, failure: WeChatFailure = .disconnected,
                         _ next: @escaping (WeChatTransport, Data) throws -> Void) {
        guard !stopped else { return }
        connection.receive(minimumIncompleteLength: size, maximumLength: size) { [weak self] data, _, _, error in
            guard let self, !stopped else { return }
            guard error == nil, let data, data.count == size else { finish(failure); return }
            do { try next(self, data) }
            catch let reason as WeChatFailure { finish(reason) }
            catch { finish(.invalidFrame) }
        }
    }

    private func send(_ data: Data, audio: Bool = false, signal: Bool = false) {
        if audio { inFlight += 1 }
        connection.send(content: data, completion: .contentProcessed { [weak self] error in
            guard let self, !stopped else { return }
            if error != nil { finish(.disconnected); return }
            if audio {
                inFlight -= 1
                levels.up += 1
                if signal { levels.upSignal += 1 }
                lastUp = ProcessInfo.processInfo.systemUptime
            }
        })
    }

    private func handshake() {
        send(request.bytes)
        receive(12) { link, status in
            guard status == WeChatRequest.upgrade.prefix(12) else {
                throw status == Data("HTTP/1.1 403".utf8) ? WeChatFailure.denied : .unavailable
            }
            link.receive(WeChatRequest.upgrade.count - 12 + 32) { link, reply in
                guard reply.dropLast(32) == WeChatRequest.upgrade.dropFirst(12) else {
                    throw WeChatFailure.invalidFrame
                }
                let wire = try WeChatWire(request: link.request, challenge: reply.suffix(32))
                link.wire = wire
                let silence = Data(repeating: 0, count: WeChatWire.frameSize)
                link.send(try wire.seal(silence))
                link.receive(WeChatWire.packetSize, failure: .unsupported) { link, packet in
                    guard try wire.open(packet) == silence else { throw WeChatFailure.invalidFrame }
                    link.lastDown = ProcessInfo.processInfo.systemUptime
                    link.lastUp = link.lastDown
                    link.active = true
                    link.notify(.ready)
                    link.receiveVoice()
                }
            }
        }
    }

    private func receiveVoice() {
        receive(WeChatWire.packetSize) { link, packet in
            guard let wire = link.wire else { return }
            let pcm = try wire.open(packet)
            link.lastDown = ProcessInfo.processInfo.systemUptime
            link.levels.down += 1
            if WeChatWire.hasSignal(pcm) { link.levels.downSignal += 1 }
            if link.levels.down.isMultiple(of: 25) { link.notify(.levels(link.levels)) }
            link.notify(.pcm(pcm))
            link.receiveVoice()
        }
    }

    func sendPCM(_ pcm: Data) {
        queue.async { [weak self] in
            guard let self, active, !stopped, let wire, !pcm.isEmpty else { return }
            pending.append(pcm)
            while pending.count >= WeChatWire.frameSize {
                let frame = pending.prefix(WeChatWire.frameSize)
                pending.removeFirst(WeChatWire.frameSize)
                // Drop excess PCM before encryption to preserve the shared sequence.
                guard inFlight < 12 else { continue }
                do { send(try wire.seal(frame), audio: true, signal: WeChatWire.hasSignal(frame)) }
                catch { finish(.invalidFrame); return }
            }
        }
    }

    deinit {
        timeout?.cancel()
        connection.cancel()
    }
}
