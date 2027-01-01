import Foundation

/// Facts used by the status drawing. No addresses, push tokens or credentials are
/// carried into the view or its local examples.
struct RelayPathState: Equatable {
    enum Inbox: Equatable { case idle, connecting, listening, retrying, deferred }
    enum Link: Equatable { case unknown, checking, available, warning, failed, off }
    enum Agent: Equatable { case unpaired, unconfirmed, online, offline }
    enum Probe: Equatable { case idle, checking, received(Agent), unconfigured, failed }
    enum Mode: Equatable { case standard, hosted, pending, replacing, restoring, locked, local, paused }
    enum Wake: Equatable {
        case off, unsupported, revoking, unavailable, waiting, authorized, expired
        case standard, missingTokens, paused

        var label: String {
            switch self {
            case .off: return "已关闭"
            case .paused: return "已暂停"
            case .unsupported: return "未配置"
            case .revoking: return "待撤销"
            case .unavailable: return "不可用"
            case .waiting: return "待确认"
            case .authorized: return "已授权"
            case .expired: return "待续期"
            case .standard: return "令牌就绪"
            case .missingTokens: return "令牌未齐"
            }
        }
    }
    enum Scenario: String, CaseIterable, Identifiable {
        case live = "实时状态"
        case normal = "各服务正常"
        case noAgent = "安卓无心跳"
        case noRelay = "中继不可达"
        case noWake = "唤醒不可用"
        var id: Self { self }
    }

    var mode: Mode
    var probe: Probe
    var inbox: Inbox
    var wake: Wake
    var isPrivate: Bool
    var channels: Channels? = nil

    enum Media: String {
        case idle = "无通话", unknown = "未确认", waiting = "等待接听", connecting = "连接中"
        case preparing = "等待音频", uplink = "仅上行", downlink = "仅下行", duplex = "双向有数据"
        case failed = "连接失败", degraded = "音频异常"
        var link: Link {
            switch self {
            case .duplex: return .available
            case .failed: return .failed
            case .downlink, .uplink, .degraded: return .warning
            case .idle: return .off
            default: return .unknown
            }
        }
    }

    struct Channels: Equatable {
        let id: String
        let ageMS: Int?
        let control: Bool?
        var ageSeconds: Int? { ageMS.flatMap { $0 >= 0 ? $0 / 1000 : nil } }

        func media(agentID: String?, inCall: Bool, up: Bool, down: Bool) -> Media {
            guard inCall else { return .idle }
            guard let agentID, !agentID.isEmpty else { return .unknown }
            guard id == agentID else { return .idle }
            if up && down { return .duplex }
            return up ? .uplink : down ? .downlink : .preparing
        }
    }

    /// Never combine a heartbeat, a socket and audio from different handsets.
    static func channels(selected: String?, allowed: Set<String>?, rows: [Channels]) -> Channels? {
        let matches = rows.filter { row in
            !row.id.isEmpty && (selected == nil || selected == row.id) && (allowed?.contains(row.id) ?? true)
        }
        return matches.count == 1 ? matches.first : nil
    }

    static func wakeStatus(enabled: Bool, hasGrant: Bool, configured: Bool, confirmed: Bool?,
                           renewalFailed: Bool, age: TimeInterval?) -> Wake {
        if hasGrant && !enabled { return .revoking }
        if !configured { return .unsupported }
        if renewalFailed { return .unavailable }
        guard enabled else { return .off }
        guard let age, age >= 0, age < 30 * 86_400 else { return .expired }
        guard let confirmed else { return .waiting }
        return confirmed ? .authorized : .unavailable
    }

    static func heartbeat(selected: String?, allowed: Set<String>?,
                          agents: [(id: String, online: Bool)], active: String?, online: Bool) -> Agent {
        // A different handset's top-level heartbeat must never light the selected path.
        if let allowed, allowed.isEmpty || selected.map({ !allowed.contains($0) }) == true { return .unpaired }
        if !agents.isEmpty {
            let matching = agents.filter { row in
                (selected == nil || selected == row.id) && (allowed?.contains(row.id) ?? true)
            }
            if matching.isEmpty { return .unconfirmed }
            return matching.contains(where: { $0.online }) ? .online : .offline
        }
        if let selected, active != selected { return .unconfirmed }
        if let allowed, active.map(allowed.contains) != true { return .unconfirmed }
        return online ? .online : .offline
    }

    static func example(_ scenario: Scenario, wakeEnabled: Bool) -> Self? {
        guard scenario != .live else { return nil }
        return Self(mode: .hosted, probe: scenario == .noRelay ? .failed :
                        .received(scenario == .noAgent ? .offline : .online),
                    inbox: scenario == .noRelay ? .retrying : .listening,
                    wake: !wakeEnabled ? .off : scenario == .noWake ? .unavailable : .authorized,
                    isPrivate: true)
    }

    var agent: Link {
        guard usable else { return .off }
        switch probe {
        case .checking: return .checking
        case .received(.online): return .available
        case .received(.offline): return .failed
        case .received(.unpaired): return .off
        default: return .unknown
        }
    }
    var relay: Link {
        guard usable else { return .off }
        switch probe {
        case .received: return .available
        case .unconfigured: return .off
        case .failed: return isPrivate && [.listening, .deferred].contains(inbox) ? .warning : .failed
        case .checking: return .checking
        case .idle: return .unknown
        }
    }
    var phone: Link {
        guard usable else { return .off }
        guard isPrivate else { return relay }
        switch inbox {
        case .listening: return .available
        case .deferred: return .warning
        case .retrying: return .failed
        case .connecting: return .checking
        case .idle: return .unknown
        }
    }
    var notification: Link {
        guard usable else { return .off }
        switch wake {
        case .standard, .authorized: return .available
        case .unavailable, .expired: return .failed
        case .waiting, .missingTokens, .revoking: return .warning
        case .off, .unsupported, .paused: return .off
        }
    }

    var usable: Bool { mode == .standard || mode == .hosted }
    var agentText: String {
        switch mode {
        case .local, .paused, .locked: return "未检查"
        case .pending, .replacing, .restoring: return "待同步"
        default: break
        }
        switch probe {
        case .received(.unpaired): return "待配对"
        case .received(.online): return "心跳正常"
        case .received(.offline): return "心跳超时"
        case .checking: return "检查中"
        default: return "未确认"
        }
    }
    var relayText: String {
        switch mode {
        case .pending: return "待确认"
        case .replacing: return "更换中"
        case .restoring: return "恢复中"
        case .locked: return "待解锁"
        case .local, .paused: return "已暂停"
        default: break
        }
        if probe == .unconfigured { return "待配置" }
        switch relay {
        case .available: return "可达"
        case .checking: return "检查中"
        case .warning: return "查询失败"
        case .failed: return "连接失败"
        default: return "待检查"
        }
    }
    var phoneText: String {
        guard usable else { return "已暂停" }
        if !isPrivate { return relay == .available ? "已验证" : relay == .checking ? "检查中" : "未确认" }
        switch inbox {
        case .listening: return "前台在线"
        case .connecting: return "连接中"
        case .retrying: return "重连中"
        case .deferred: return "待补收"
        case .idle: return "等待连接"
        }
    }
    var wakeText: String {
        guard usable else { return "已暂停" }
        return wake.label
    }

    var guidance: String {
        switch mode {
        case .local: return "纯本地模式已开启。不会访问 Relay 或唤醒网关。"
        case .paused: return "云端通知已关闭。恢复连接后再检查收取状态。"
        case .locked: return "请解锁 iPhone 后重新打开此页。"
        case .pending: return "等待安卓确认配置。请连接同一 Wi-Fi 后重试同步。"
        case .replacing: return "更换尚未完成。请在「服务器配置」继续更换或退回上一个自建 Relay。"
        case .restoring: return "正在恢复原来的 Relay，已暂停自动同步。"
        default: break
        }
        if probe == .unconfigured { return "尚未取得可用的云端配置。请先检查设备配对和推送设置。" }
        if relay == .failed { return "暂时无法确认中继连接，请检查网络和服务器配置。" }
        if relay == .warning { return "前台收取仍在运行，暂时查不到安卓心跳。" }
        if probe == .received(.unpaired) {
            return isPrivate ? "请先为当前安卓设备配对并同步自建 Relay。" : "请先配对一台安卓设备。"
        }
        if agent == .failed {
            return "安卓心跳超时。请点亮安卓屏幕后刷新。若心跳恢复，请检查 AirSIM 的后台联网和省电限制。"
        }
        if probe == .received(.unconfirmed) { return "还未收到匹配的安卓心跳，请确认两端使用同一台 Relay。" }
        if channels?.control == false {
            return "安卓心跳正常，控制连接尚未恢复。接听和挂断指令可能延迟。"
        }
        if isPrivate {
            switch inbox {
            case .retrying: return "正在重连前台收件箱。连接恢复后会补收离线短信。"
            case .deferred: return "部分事件尚未保存，AirSIM 会自动重试。"
            case .connecting, .idle: return "正在等待前台收件箱确认连接。"
            case .listening: break
            }
        }
        switch wake {
        case .unavailable, .expired: return "唤醒暂不可用。请保持 AirSIM 在前台接听和收信。"
        case .revoking: return "本机已停用唤醒，仍需确认服务端撤销。"
        case .off, .unsupported: return "保持 AirSIM 在前台接听。离线短信会在下次打开时补收。"
        case .waiting: return "正在等待中继确认唤醒授权。"
        case .missingTokens: return "等待 iPhone 推送令牌，请检查通知权限。"
        case .authorized: return "锁屏时可接收来电和短信提醒。通话音频仍走自建 Relay。"
        case .standard: return "推送令牌已就绪。请通过实际来电或短信确认后台送达。"
        case .paused: return "唤醒已暂停。"
        }
    }
}
