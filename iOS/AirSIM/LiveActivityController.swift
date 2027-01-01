import ActivityKit
import UIKit

enum LiveActivityCreationPolicy {
    static func pushType(localModeEnabled: Bool) -> PushType? {
        localModeEnabled ? nil : .token
    }

    static func shouldCreate(
        appIsActive: Bool,
        moduleOnline: Bool,
        hasActivity: Bool
    ) -> Bool {
        !hasActivity && appIsActive
    }
}

enum LiveActivityAgentOrder {
    static let orderKey = "airsim.live-activity-agent-order"
    static let pinnedKey = "airsim.live-activity-pinned-agents"

    static func ordered(
        _ agents: [AndroidAgentPresentation],
        defaults: UserDefaults = .standard
    ) -> [AndroidAgentPresentation] {
        let pinned = Set(defaults.stringArray(forKey: pinnedKey) ?? [])
        let order = defaults.stringArray(forKey: orderKey) ?? []
        let rank = Dictionary(uniqueKeysWithValues: order.enumerated().map { ($1, $0) })
        return agents.sorted { left, right in
            let leftPinned = pinned.contains(left.id)
            let rightPinned = pinned.contains(right.id)
            if leftPinned != rightPinned { return leftPinned }
            let leftRank = rank[left.id] ?? Int.max
            let rightRank = rank[right.id] ?? Int.max
            if leftRank != rightRank { return leftRank < rightRank }
            return left.deviceName.localizedCaseInsensitiveCompare(right.deviceName) == .orderedAscending
        }
    }

    static func onlineFirst(_ agents: [AndroidAgentPresentation]) -> [AndroidAgentPresentation] {
        let online: (AndroidAgentPresentation) -> Bool = { $0.vowlanOnline || $0.bluetoothOnline || $0.cloudOnline }
        return agents.filter(online) + agents.filter { !online($0) }
    }

    static func isPinned(_ id: String, defaults: UserDefaults = .standard) -> Bool {
        Set(defaults.stringArray(forKey: pinnedKey) ?? []).contains(id)
    }

    static func togglePin(_ id: String, defaults: UserDefaults = .standard) {
        var pinned = Set(defaults.stringArray(forKey: pinnedKey) ?? [])
        if pinned.contains(id) { pinned.remove(id) } else { pinned.insert(id) }
        defaults.set(Array(pinned).sorted(), forKey: pinnedKey)
    }

    /// Moves one row within the currently visible order and persists the full
    /// normalized order so later additions append instead of reshuffling.
    static func move(
        _ id: String,
        by delta: Int,
        agents: [AndroidAgentPresentation],
        defaults: UserDefaults = .standard
    ) {
        var ids = ordered(agents, defaults: defaults).map(\.id)
        guard let index = ids.firstIndex(of: id) else { return }
        let target = index + delta
        guard ids.indices.contains(target) else { return }
        ids.swapAt(index, target)
        defaults.set(ids, forKey: orderKey)
    }
}

struct LiveActivityAgentSnapshot: Equatable {
    let deviceName: String?
    let deviceBrandID: String?
    let phoneNumber: String?
    let agentKind: String?
    let pairedAgentCount: Int
    let vowlanOnline: Bool
    let bluetoothOnline: Bool
    let cloudOnline: Bool
    let agents: [AirSIMCallActivityAttributes.ContentState.AgentSummary]
    let page: Int
    let pageSize: Int
    let currentSIMSignals: [SIMSignalSummary]?
    let signalAgentCount: Int

    init(
        agent: AndroidAgentPresentation?,
        pairedAgentCount: Int,
        agents: [AndroidAgentPresentation] = [],
        currentID: String? = nil,
        page: Int = 0,
        revealingAgentID: String? = nil,
        signals: [String: [SIMSignalSummary]] = [:],
        showNumbers: Bool = true,
        brandID: (AndroidAgentPresentation) -> String? = { _ in nil }
    ) {
        let current = agent
            ?? agents.first(where: { $0.id == currentID })
            ?? agents.first(where: \.isCurrent)
            ?? agents.first
        deviceName = current?.deviceName
        deviceBrandID = current.flatMap(brandID)
        phoneNumber = current?.phoneNumber
        agentKind = current?.agentKind
        self.pairedAgentCount = pairedAgentCount
        vowlanOnline = current?.vowlanOnline == true
        bluetoothOnline = current?.bluetoothOnline == true
        cloudOnline = current?.cloudOnline == true
        let now = Date()
        signalAgentCount = agents.filter { agent in
            (agent.vowlanOnline || agent.bluetoothOnline || agent.cloudOnline)
                && (signals[agent.id] ?? []).contains { $0.signal?.lastKnownLevel(at: now) != nil }
        }.count
        let currentSignals: [SIMSignalSummary]? = current.flatMap { signals[$0.id] }?.map { sim in
            .init(id: sim.id, title: sim.title,
                  signal: sim.signal?.lastKnownLevel(at: now) != nil ? sim.signal : nil,
                  phoneNumber: sim.phoneNumber, carrierName: sim.carrierName)
        }
        let capacity = LiveActivityAgentPaging.capacity(showNumbers: showNumbers,
            signals: agents.map { value in
                let rows = signals[value.id] ?? []
                return rows.contains { $0.phoneNumber?.isEmpty == false } || value.phoneNumber == nil ? rows
                    : rows + [.init(id: -1, title: "号码", signal: nil, phoneNumber: value.phoneNumber)]
            })
        pageSize = capacity
        let requestedPage = revealingAgentID.flatMap { id in agents.firstIndex { $0.id == id } }
            .map { $0 / capacity } ?? page
        self.page = LiveActivityAgentPaging.pageIndex(requestedPage, for: agents.count, pageSize: pageSize)
        // Only the visible page enters ActivityKit; the complete directory stays in the app.
        self.agents = LiveActivityAgentPaging.slice(agents, requestedPage: self.page, pageSize: pageSize).map { value in
            AirSIMCallActivityAttributes.ContentState.AgentSummary(
                id: value.id,
                name: value.deviceName,
                phoneNumber: value.phoneNumber,
                agentKind: value.agentKind,
                vowlanOnline: value.vowlanOnline,
                bluetoothOnline: value.bluetoothOnline,
                cloudOnline: value.cloudOnline,
                isCurrent: value.id == current?.id,
                simSignals: signals[value.id]?.map { sim in
                    sim.signal?.lastKnownLevel(at: now) == nil ? sim.withoutSignal : sim
                },
                brandID: brandID(value)
            )
        }
        // The visible current row already supplies the compact island's SIMs.
        // Avoid duplicating those numbers in the size-limited ActivityKit payload.
        currentSIMSignals = self.agents.contains(where: \.isCurrent) ? nil : currentSignals
    }
}

enum LiveActivityStateBuilder {
    static func make(
        call: CallRecord?,
        callerName: String?,
        moduleOnline: Bool,
        cloudOnline: Bool = false,
        transport: AirSIMCallActivityAttributes.ContentState.Transport? = nil,
        radio: ModemStatus?,
        radioObservedAt: Date? = nil,
        agent: LiveActivityAgentSnapshot? = nil,
        idleStartedAt: Date,
        downloadBytesPerSecond: Double? = nil,
        uploadBytesPerSecond: Double? = nil
    ) -> AirSIMCallActivityAttributes.ContentState {
        // VoWLAN 本地控制、Relay 心跳、VoBLE 任一路可达即视为 Agent 在线。
        // 双通道下 Wi-Fi 断开但 BLE 仍连着时，不能把整个 Agent 误报成离线。
        // When a paired device is selected, its verified channels are authoritative.
        // A global/previous-device flag must not contradict the device rows.
        let localOnline = agent.map { $0.vowlanOnline || $0.bluetoothOnline } ?? moduleOnline
        let relayOnline = agent?.cloudOnline ?? cloudOnline
        guard localOnline || relayOnline else {
            return .init(
                callID: "",
                number: "",
                displayName: "Agent 离线",
                phase: .offline,
                startedAt: idleStartedAt,
                agentDeviceName: agent?.deviceName,
                agentBrandID: agent?.deviceBrandID,
                agentPhoneNumber: agent?.phoneNumber,
                agentKind: agent?.agentKind,
                pairedAgentCount: agent?.pairedAgentCount,
                vowlanOnline: agent?.vowlanOnline,
                bluetoothOnline: agent?.bluetoothOnline,
                cloudOnline: agent?.cloudOnline,
                agents: agent?.agents,
                agentPage: agent?.page,
                agentsArePage: agent == nil ? nil : true,
                agentSIMSignals: agent?.currentSIMSignals,
                signalAgentCount: agent?.signalAgentCount,
                agentPageSize: agent?.pageSize
            )
        }
        // Calls are managed exclusively by CallKit; the Live Activity is an Agent-status
        // surface only. Never publish incoming/active/held phases or call action buttons.
        let cloudOnly = relayOnline && !localOnline
        return .init(
            callID: "",
            number: "",
            displayName: cloudOnly ? "公网中继已连接" : "等待 Agent 来电",
            phase: cloudOnly ? .cloudStandby : .standby,
            startedAt: idleStartedAt,
            transport: cloudOnly ? .cloud : transport,
            signalDBM: cloudOnly ? nil : radio?.signalDBM,
            signalObservedAt: cloudOnly || radio?.signalDBM == nil ? nil : radioObservedAt,
            operatorName: radio?.operatorName,
            networkMode: radio?.networkMode,
            radioBand: radio?.radioBand,
            downloadBytesPerSecond: nil,
            uploadBytesPerSecond: nil,
            agentDeviceName: agent?.deviceName,
            agentBrandID: agent?.deviceBrandID,
            agentPhoneNumber: agent?.phoneNumber,
            agentKind: agent?.agentKind,
            pairedAgentCount: agent?.pairedAgentCount,
            vowlanOnline: agent?.vowlanOnline,
            bluetoothOnline: agent?.bluetoothOnline,
            cloudOnline: agent?.cloudOnline,
            agents: agent?.agents,
            agentPage: agent?.page,
            agentsArePage: agent == nil ? nil : true,
            agentSIMSignals: agent?.currentSIMSignals,
            signalAgentCount: agent?.signalAgentCount,
            agentPageSize: agent?.pageSize
        )
    }
}

struct LiveActivityEntry {
    let id: String
    let state: AirSIMCallActivityAttributes.ContentState
    let isRunning: Bool
}

enum IslandShortcutError: LocalizedError {
    case activitiesDisabled
    case limitReached
    case foregroundRequired
    case startFailed
    case interrupted

    var errorDescription: String? {
        switch self {
        case .activitiesDisabled:
            return "请在 iPhone 系统设置中允许 AirSIM 使用实时活动。"
        case .limitReached:
            return "实时活动数量已达系统上限，请先关闭不需要的活动再重试。"
        case .foregroundRequired:
            return "系统暂未允许在后台启动实时活动，请打开 AirSIM 后重试。"
        case .startFailed:
            return "新的实时活动未能启动，请稍后重试。"
        case .interrupted:
            return "灵动岛操作已被中断，请重试。"
        }
    }
}

/// Keep the system boundary injectable so restart, duplicate and suspended-update
/// races can be exercised without creating real lock-screen activities in tests.
@MainActor
protocol LiveActivityStore: AnyObject {
    var allowsActivities: Bool { get }
    var available: Bool { get }
    var onActivityAdded: (() -> Void)? { get set }
    func entries() -> [LiveActivityEntry]
    func create(_ state: AirSIMCallActivityAttributes.ContentState) throws -> String
    func update(_ id: String, state: AirSIMCallActivityAttributes.ContentState) async
    func end(_ id: String) async
}

@MainActor
final class SystemLiveActivityStore: LiveActivityStore {
    var onActivityAdded: (() -> Void)?
    private var handles: [String: Activity<AirSIMCallActivityAttributes>] = [:]
    private var observation: Task<Void, Never>?
    var allowsActivities: Bool {
        UIDevice.current.userInterfaceIdiom == .phone && ActivityAuthorizationInfo().areActivitiesEnabled
    }
    var available: Bool {
        UIApplication.shared.applicationState == .active && allowsActivities
    }

    init() {
        observation = Task { @MainActor [weak self] in
            for await activity in Activity<AirSIMCallActivityAttributes>.activityUpdates {
                guard !Task.isCancelled, let self else { return }
                self.handles[activity.id] = activity
                self.onActivityAdded?()
            }
        }
    }

    deinit { observation?.cancel() }

    func entries() -> [LiveActivityEntry] {
        for activity in Activity<AirSIMCallActivityAttributes>.activities { handles[activity.id] = activity }
        return handles.values.map {
            .init(id: $0.id, state: $0.content.state,
                  isRunning: $0.activityState == .active || $0.activityState == .stale)
        }
    }

    func create(_ state: AirSIMCallActivityAttributes.ContentState) throws -> String {
        let activity: Activity<AirSIMCallActivityAttributes>
        do {
            activity = try Activity.request(attributes: AirSIMCallActivityAttributes(moduleName: "AirSIM"),
                content: ActivityContent(state: state, staleDate: state.simSignalExpirationDate),
                pushType: LiveActivityCreationPolicy.pushType(localModeEnabled: !CloudModePreference.isEnabled()))
        } catch ActivityAuthorizationError.denied {
            throw IslandShortcutError.activitiesDisabled
        } catch ActivityAuthorizationError.targetMaximumExceeded, ActivityAuthorizationError.globalMaximumExceeded {
            throw IslandShortcutError.limitReached
        } catch ActivityAuthorizationError.visibility {
            throw IslandShortcutError.foregroundRequired
        }
        handles[activity.id] = activity
        VoIPPushController.shared.observeLiveActivity(activity)
        return activity.id
    }

    func update(_ id: String, state: AirSIMCallActivityAttributes.ContentState) async {
        guard let activity = handles[id] else { return }
        VoIPPushController.shared.observeLiveActivity(activity)
        await activity.update(ActivityContent(state: state, staleDate: state.simSignalExpirationDate))
    }

    func end(_ id: String) async {
        guard let activity = handles[id] else { return }
        await activity.end(nil, dismissalPolicy: .immediate)
        handles.removeValue(forKey: id)
    }
}

/// One aggregate status activity for all paired devices. Serialize ActivityKit
/// mutations: @MainActor alone does not prevent reentrancy across await.
@MainActor
final class LiveActivityController {
    private typealias State = AirSIMCallActivityAttributes.ContentState
    private struct Request {
        let state: State
        let appIsActive: Bool
        let force: Bool
    }
    private let store: any LiveActivityStore
    private var selectedID: String?
    private var desired: Request?
    private var revision = 0
    private var stopGeneration = 0
    private var needsSync = false
    private var syncing = false
    private var syncWaiters: [CheckedContinuation<Void, Never>] = []
    private let idleStartedAt = Date()
    private var enabled = true
    var currentAgentSnapshot: (() -> LiveActivityAgentSnapshot?)?

    init(store: (any LiveActivityStore)? = nil) {
        self.store = store ?? SystemLiveActivityStore()
        self.store.onActivityAdded = { [weak self] in
            guard let self, self.desired != nil || !self.enabled else { return }
            self.needsSync = true
            Task { await self.drain() }
        }
    }

    /// 用户关闭开关时立即清理系统活动；重新开启后由下一轮模块状态同步按需创建。
    func setEnabled(_ enabled: Bool) {
        self.enabled = enabled
        if !enabled {
            stopGeneration &+= 1
            desired = nil
            revision &+= 1
            needsSync = true
            Task { [weak self] in await self?.drain() }
        }
    }

    /// Only a user-invoked LiveActivityIntent may request a replacement in the
    /// background. Activity.update and staleDate never reset the eight-hour limit.
    func setVisibilityFromShortcut(_ visible: Bool, defaults: UserDefaults = .standard) async throws {
        let key = LiveActivityVisibilityPreference.key
        guard visible else {
            defaults.set(false, forKey: key)
            setEnabled(false)
            await drain()
            return
        }

        // Keep request() inside perform()'s task, after any suspended ActivityKit
        // mutation. An intervening stop must win over a queued renewal.
        let generation = stopGeneration
        while syncing {
            await withCheckedContinuation { syncWaiters.append($0) }
        }
        try Task.checkCancellation()
        guard generation == stopGeneration else { throw IslandShortcutError.interrupted }
        guard store.allowsActivities else { throw IslandShortcutError.activitiesDisabled }

        let entries = store.entries()
        let state = desired?.state ?? recoveredStatus(from: entries)
        let wasVisible = LiveActivityVisibilityPreference.isEnabled(defaults: defaults)
        // The push-token observer checks this preference synchronously at creation.
        if !wasVisible { defaults.set(true, forKey: key) }
        let replacementID: String
        do {
            replacementID = try store.create(visibleState(state))
            guard !entries.contains(where: { $0.id == replacementID }),
                  store.entries().contains(where: { $0.id == replacementID && $0.isRunning })
            else { throw IslandShortcutError.startFailed }
        } catch {
            if !wasVisible { defaults.set(false, forKey: key) }
            throw error as? IslandShortcutError ?? .startFailed
        }

        // Select the new handle before removing any previous card. A rejected
        // request leaves a working activity and the previous selection intact.
        enabled = true
        selectedID = replacementID
        desired = Request(state: state, appIsActive: false, force: false)
        revision &+= 1
        needsSync = true
        await drain()
        guard enabled, generation == stopGeneration else { throw IslandShortcutError.interrupted }
        guard store.entries().contains(where: { $0.id == replacementID && $0.isRunning })
        else { throw IslandShortcutError.startFailed }
        defaults.set(Date().timeIntervalSince1970, forKey: LiveActivityVisibilityPreference.lastShortcutRenewalKey)
    }

    private func recoveredStatus(from entries: [LiveActivityEntry]) -> State {
        // A locked cold launch may have only the system card. Never resurrect
        // old call controls, caller details or a terminated activity.
        let status = entries.filter {
            $0.isRunning && $0.state.callID.isEmpty && $0.state.number.isEmpty
                && [.standby, .cloudStandby, .offline].contains($0.state.phase)
        }
        if let previous = status.first(where: { $0.id == selectedID }) ?? status.first {
            return previous.state
        }
        return LiveActivityStateBuilder.make(call: nil, callerName: nil, moduleOnline: false,
            radio: nil, agent: currentAgentSnapshot?(), idleStartedAt: idleStartedAt)
    }

    private func visibleState(_ state: State) -> State {
        state.applyingSIMVisibility(
            showNumbers: LiveActivitySIMNumberPreference.isEnabled,
            showSignals: LiveActivitySIMSignalPreference.isEnabled,
            privacyMode: LiveActivityNumberPrivacyPreference.isEnabled)
    }

    func update(
        call: CallRecord?,
        callerName: String?,
        moduleOnline: Bool,
        cloudOnline: Bool = false,
        transport: AirSIMCallActivityAttributes.ContentState.Transport? = nil,
        radio: ModemStatus?,
        radioObservedAt: Date? = nil,
        agent: LiveActivityAgentSnapshot? = nil,
        appIsActive: Bool,
        downloadBytesPerSecond: Double? = nil,
        uploadBytesPerSecond: Double? = nil,
        force: Bool = false
    ) async {
        guard enabled else { return }
        let state = LiveActivityStateBuilder.make(
            call: call, callerName: callerName, moduleOnline: moduleOnline, cloudOnline: cloudOnline,
            transport: transport, radio: radio, radioObservedAt: radioObservedAt, agent: agent, idleStartedAt: idleStartedAt,
            downloadBytesPerSecond: downloadBytesPerSecond, uploadBytesPerSecond: uploadBytesPerSecond)
        desired = Request(state: state, appIsActive: appIsActive, force: force)
        revision &+= 1
        needsSync = true
        await drain()
    }

    func markOffline(agent: LiveActivityAgentSnapshot? = nil, appIsActive: Bool) async {
        await update(
            call: nil,
            callerName: nil,
            moduleOnline: false,
            radio: nil,
            agent: agent,
            appIsActive: appIsActive
        )
    }

    func stop() async {
        stopGeneration &+= 1
        desired = nil
        revision &+= 1
        needsSync = true
        await drain()
    }

    private func drain() async {
        if syncing {
            // LiveActivityIntent must not finish while its display update is
            // still queued behind a suspended ActivityKit write. The active
            // drain coalesces requests and releases callers after the latest
            // state (or a subsequent stop/disable) has reached the store.
            await withCheckedContinuation { syncWaiters.append($0) }
            return
        }
        syncing = true
        defer {
            syncing = false
            let waiters = syncWaiters
            syncWaiters.removeAll()
            for waiter in waiters { waiter.resume() }
        }
        while needsSync {
            needsSync = false
            let currentRevision = revision
            let entries = store.entries()
            guard enabled, let request = desired else {
                selectedID = nil
                for entry in entries {
                    guard revision == currentRevision else { break }
                    await store.end(entry.id)
                }
                continue
            }
            let state = visibleState(request.state)
            let running = entries.filter(\.isRunning).sorted { $0.id < $1.id }
            let selected = running.first { $0.id == selectedID } ?? running.first
            selectedID = selected?.id
            // End both duplicates and lingering ended cards immediately. Never
            // update only the first entry and leave the rest on the lock screen.
            for entry in entries where entry.id != selectedID {
                guard revision == currentRevision else { break }
                await store.end(entry.id)
            }
            guard revision == currentRevision else { continue }
            if let selected {
                // Compare actual ActivityKit content, not a cache of our last write:
                // a remote update or a recovered handle may have changed it.
                if request.force || selected.state != state {
                    await store.update(selected.id, state: state)
                }
            } else if request.appIsActive, store.available {
                do { selectedID = try store.create(state) }
                catch {
#if DEBUG
                    print("[AirSIM LiveActivity] create_failed error=\(error)")
#endif
                }
            }
        }
    }

}
