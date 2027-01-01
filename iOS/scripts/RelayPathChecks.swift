import Foundation

enum RelayPathChecks {
    static func run() {
        typealias State = RelayPathState
        let two = [(id: "first", online: false), (id: "second", online: true)]
        func heartbeat(_ id: String?, _ allowed: Set<String>?, roster: [(id: String, online: Bool)]? = nil) -> State.Agent {
            State.heartbeat(selected: id, allowed: allowed, agents: roster ?? two, active: "second", online: true)
        }
        precondition(heartbeat("first", ["first","second"]) == .offline)
        precondition(heartbeat("first", ["first"], roster: []) == .unconfirmed)
        precondition(heartbeat("second", ["first"]) == .unpaired)
        precondition(heartbeat(nil, ["first"]) == .offline)
        precondition(heartbeat(nil, []) == .unpaired)
        precondition(heartbeat(nil, nil) == .online)
        precondition(heartbeat("second", ["second"]) == .online)
        precondition(heartbeat("first", nil) == .offline)
        precondition(State.heartbeat(selected: nil, allowed: ["first"], agents: [],
                                   active: nil, online: true) == .unconfirmed)

        let rows = [State.Channels(id: "first", ageMS: 280_000, control: true),
                    State.Channels(id: "second", ageMS: 3_900, control: false)]
        precondition(State.channels(selected: nil, allowed: nil, rows: rows) == nil)
        precondition(State.channels(selected: "first", allowed: ["second"], rows: rows) == nil)
        precondition(State.channels(selected: "first", allowed: nil, rows: rows)?.control == true)
        precondition(State.channels(selected: nil, allowed: ["second"], rows: rows)?.ageSeconds == 3)
        precondition(State.channels(selected: "second", allowed: ["second"], rows: rows)?.control == false)
        precondition(State.Channels(id: "legacy", ageMS: -1, control: nil).ageSeconds == nil)
        precondition(rows[1].media(agentID: "first", inCall: true, up: true, down: true) == .idle)
        precondition(rows[1].media(agentID: nil, inCall: true, up: true, down: true) == .unknown)
        precondition(rows[1].media(agentID: "second", inCall: true, up: true, down: true) == .duplex)
        precondition(rows[1].media(agentID: "second", inCall: true, up: false, down: true) == .downlink)
        precondition(rows[1].media(agentID: "second", inCall: false, up: true, down: true) == .idle)

        var p = State(mode: .hosted, probe: .received(.online), inbox: .listening,
                      wake: .off, isPrivate: true)
        precondition(p.agent == .available && p.phone == .available && p.notification == .off)
        p.channels = rows[1]
        precondition(p.guidance.contains("控制"))
        p.channels = nil
        let standard = State(mode: .standard, probe: .unconfigured, inbox: .idle, wake: .missingTokens, isPrivate: false)
        precondition(standard.relay == .off && standard.agent == .unknown && standard.relayText == "待配置")
        precondition(!standard.guidance.contains("连接失败"))
        p.wake = .unavailable
        precondition(p.notification == .failed && p.phone == .available && p.relay == .available)
        p.probe = .failed
        precondition(p.agent == .unknown && p.relay == .warning && p.phone == .available)
        p.inbox = .retrying
        precondition(p.relay == .failed && p.phone == .failed)
        p.inbox = .deferred
        precondition(p.phone == .warning)
        p.wake = .authorized
        p.probe = .received(.online)
        for mode in [State.Mode.local, .paused, .locked, .pending, .replacing, .restoring] {
            p.mode = mode
            precondition(!p.usable && [p.relay, p.phone, p.agent, p.notification].allSatisfy { $0 == .off })
            if mode == .replacing {
                precondition(p.relayText == "更换中" && p.guidance.contains("继续更换") && p.guidance.contains("退回"))
            }
        }
        precondition(State.wakeStatus(enabled: true, hasGrant: true, configured: true, confirmed: false,
                                      renewalFailed: false, age: 100) == .unavailable)
        precondition(State.wakeStatus(enabled: true, hasGrant: true, configured: true, confirmed: true,
                                      renewalFailed: true, age: 100) == .unavailable)
        precondition(State.wakeStatus(enabled: true, hasGrant: true, configured: true, confirmed: nil,
                                      renewalFailed: false, age: 100) == .waiting)
        precondition(State.wakeStatus(enabled: true, hasGrant: true, configured: true, confirmed: true,
                                      renewalFailed: false, age: 30 * 86400) == .expired)
        precondition(State.wakeStatus(enabled: false, hasGrant: true, configured: true, confirmed: true,
                                      renewalFailed: true, age: 1) == .revoking)
        precondition(State.example(.live, wakeEnabled: true) == nil)
        precondition(State.example(.noWake, wakeEnabled: true)?.phone == .available)
        let sleeping = State.example(.noAgent, wakeEnabled: true)!
        precondition(sleeping.agent == .failed && sleeping.guidance.contains("点亮安卓屏幕"))
        precondition(sleeping.relay == .available && sleeping.phone == .available && sleeping.notification == .available)
        precondition(!State.example(.noRelay, wakeEnabled: true)!.guidance.contains("省电"))
        precondition(!State.example(.normal, wakeEnabled: true)!.guidance.contains("省电"))
        precondition(State.example(.noRelay, wakeEnabled: true)?.agent == .unknown)
        for scenario in State.Scenario.allCases where scenario != .live {
            precondition(State.example(scenario, wakeEnabled: false)?.notification == .off)
        }
        print("RelayPathChecks passed: selected heartbeat, inactive modes, notification grants and independent scenarios")
    }
}
