import AVFoundation
import CallKit

enum CallKitSynchronizationPolicy {
    static func mayFinishEndedHistory(currentBackendID: String?, endedID: String) -> Bool {
        currentBackendID == endedID
    }
}
import Foundation

/// A system filtering decision is not a broken CallKit presentation. Keep the
/// call tracked, but never bypass Focus/blocking with an app ringtone or alert.
enum CallKitIncomingReportPolicy {
    static func filterReason(for error: Error) -> String? {
        let error = error as NSError
        guard error.domain == CXErrorDomainIncomingCall else { return nil }
        switch error.code {
        case CXErrorCodeIncomingCallError.Code.filteredByDoNotDisturb.rawValue:
            return "勿扰／专注模式"
        case CXErrorCodeIncomingCallError.Code.filteredByBlockList.rawValue:
            return "系统阻止名单"
        default:
            return nil
        }
    }
}

/// History facts survive the UI handler and media session being torn down.
/// No routing credentials or media URLs are retained in this snapshot.
private struct SystemCallHistorySession {
    let uuid: UUID
    let direction: String
    var number: String?
    var startedAt = Date()
    var backendID: String?
    var androidID: String?
    var agentID: String?
    var slotIndex: Int?
    var slotID: Int?
    var connectedAt: Date?
    var cloudUUID: UUID?
    var cloudCallID: String?
    var cloudGeneration: UInt64?
    var isVirtual = false

    /// Capture the chosen device before preflight/network work can fail. This
    /// records an attempted route, never infers one from a later UI selection.
    mutating func bindOutgoingTarget(agentID source: String, slotIndex index: Int?) {
        guard direction == "outgoing", !source.isEmpty,
              agentID == nil || agentID == source else { return }
        agentID = source
        if let index, index >= 0 { slotIndex = index }
    }

    mutating func observe(_ record: CallRecord, agentID source: String?) {
        if let agentID, let source, agentID != source { return }
        agentID = source ?? agentID
        backendID = record.sourceCallID ?? record.id
        androidID = record.androidID ?? androidID
        number = record.number ?? number
        startedAt = min(startedAt, record.startedAt)
        slotIndex = record.physicalSIMSlotIndex ?? slotIndex
        slotID = record.slotID ?? slotID
        // Accept confirmed state/evidence only, never the system's answer tap.
        if connectedAt == nil {
            connectedAt = record.connectedAt
                ?? (["active", "held"].contains(record.state) ? record.updatedAt : nil)
        }
    }

    func ended(at date: Date, reason: CXCallEndedReason, answerAccepted: Bool) -> CallRecord {
        var record = CallRecord(id: backendID ?? "callkit:\(uuid.uuidString.lowercased())",
            index: 0, direction: direction, state: reason == .failed ? "failed" : "ended",
            number: number, startedAt: startedAt, updatedAt: date, endedAt: date,
            missed: direction == "incoming" && connectedAt == nil && !answerAccepted && reason != .answeredElsewhere,
            connectedAt: connectedAt, androidID: androidID, historyEstimated: true,
            slotIndex: slotIndex, slotID: slotID)
        if let agentID, !agentID.isEmpty { record = record.scopedHistory(to: agentID) }
        else {
            // An unknown device's backend IDs are not globally unique.
            record = CallRecord(id: "callkit:\(uuid.uuidString.lowercased())", index: record.index,
                direction: direction, state: record.state, number: number, startedAt: startedAt,
                updatedAt: date, endedAt: date, missed: record.missed, connectedAt: connectedAt,
                sourceCallID: backendID, historyEstimated: true, slotIndex: slotIndex, slotID: slotID)
        }
        return record
    }
}

/// 把系统 CallKit 操作转发给模块控制层，协议限定在主线程以保护 AppModel 状态。
@MainActor
protocol CallKitActionHandling: AnyObject {
    func callKitPrepareAudioSession() throws
    func callKitStart(number: String) async throws
    func callKitAnswer(origin: CallAnswerOrigin) async throws
    func callKitEnd() async throws
    func callKitSetMuted(_ muted: Bool) async
    func callKitPlayDTMF(_ digits: String) async throws
    func callKitAnswer(uuid: UUID, origin: CallAnswerOrigin) async throws
    func callKitEnd(uuid: UUID) async throws
    func callKitSetMuted(_ muted: Bool, uuid: UUID) async
    func callKitPlayDTMF(_ digits: String, uuid: UUID) async throws
    func callKitAudioSessionDidActivate() async
    func callKitAudioSessionDidDeactivate()
    func callKitProviderDidReset() async
    func callKitDidFail(_ message: String)
    func callKitDidReceiveIncoming(_ call: IncomingVoIPCall)
    func callKitCallDidEnd()
    /// CallKit accepted CXAnswerCallAction for this call, before any backend work.
    func callKitAnswerAccepted(uuid: UUID)
}

enum CallAnswerOrigin: Equatable, Sendable {
    case system
    case app
}

/// CallKit 的系统事务必须先于慢速 Agent/Relay I/O 完成，系统才会及时激活
/// AVAudioSession。后端错误单独返回，由调用方结束已建立的系统通话。
enum CallKitActionCoordinator {
    static func perform(
        prepare: () throws -> Void,
        fulfill: () -> Void,
        backend: () async throws -> Void
    ) async throws -> Error? {
        try prepare()
        fulfill()
        do {
            try await backend()
            return nil
        } catch {
            return error
        }
    }
}

enum CallKitEndActionPolicy {
    static func shouldForwardToBackend(systemCallWasCurrent: Bool) -> Bool {
        systemCallWasCurrent
    }
}

extension CallKitActionHandling {
    func callKitAnswer(uuid: UUID, origin: CallAnswerOrigin) async throws { try await callKitAnswer(origin: origin) }
    func callKitEnd(uuid: UUID) async throws { try await callKitEnd() }
    func callKitSetMuted(_ muted: Bool, uuid: UUID) async { await callKitSetMuted(muted) }
    func callKitPlayDTMF(_ digits: String, uuid: UUID) async throws { try await callKitPlayDTMF(digits) }
    func callKitPrepareAudioSession() throws {}
    func callKitDidReceiveIncoming(_ call: IncomingVoIPCall) {}
    func callKitCallDidEnd() {}
    func callKitAnswerAccepted(uuid: UUID) {}
}

/// 挂断后 PushKit、本地长轮询与系统回调可能乱序到达。短期保留已经结束的
/// call_id/UUID，避免同一通电话在 CallKit 关闭后被晚到事件重新拉起。
struct IncomingCallDeduplicator {
    let retention: TimeInterval
    private var endedCallIDs: [String: Date] = [:]
    private var endedUUIDs: [UUID: Date] = [:]

    init(retention: TimeInterval = 90) {
        self.retention = retention
    }

    mutating func recordEnded(callID: String?, uuid: UUID?, at date: Date = Date()) {
        purgeExpired(now: date)
        if let callID, !callID.isEmpty { endedCallIDs[callID] = date }
        if let uuid { endedUUIDs[uuid] = date }
    }

    mutating func shouldAccept(callID: String?, uuid: UUID?, now: Date = Date()) -> Bool {
        purgeExpired(now: now)
        if let callID, endedCallIDs[callID] != nil { return false }
        if let uuid, endedUUIDs[uuid] != nil { return false }
        return true
    }

    private mutating func purgeExpired(now: Date) {
        endedCallIDs = endedCallIDs.filter { now.timeIntervalSince($0.value) <= retention }
        endedUUIDs = endedUUIDs.filter { now.timeIntervalSince($0.value) <= retention }
    }
}

/// 维护模块通话与系统通话 UUID 的一一映射，并承接锁屏与系统通话界面的操作。
@MainActor
final class CallKitController: NSObject {
    static let shared = CallKitController()

    private let provider: CXProvider
    private let callController = CXCallController()
    private(set) var audioSessionIsActive = false
    private var entitlementAvailable = true
    private var featureEnabled = ConnectionModeRuntimePolicy(mode: ConnectionModePreference.selected()).usesCallKit
    weak var handler: (any CallKitActionHandling)?

    private var currentUUID: UUID?
    // An action can arrive after CXAnswerCallAction is fulfilled but before
    // automatic route selection has finished. Keep it scoped to that call.
    private var mutedSystemUUID: UUID?
    private var currentBackendID: String?
    private var currentAgentID: String?
    private var currentState: String?
    private var currentNumber: String?
    private var currentDirection: String?
    private var incomingReportRequested = false
    private var incomingReportFailed = false
    private var incomingReportError: Error?
    private var systemCallReported = false
    private var endActionFulfilled = false
    private var missingCallPolls = 0
    private var outgoingStartInFlight = false
    private var outgoingStartID = UUID()
    private var handledOutgoingActions: Set<ObjectIdentifier> = []
    private var dialedOutgoingUUIDs: Set<UUID> = []
    private var appAnswerRequestUUID: UUID?
    private var acceptedAnswerUUID: UUID?
    private var incomingReportCompletions: [(Error?) -> Void] = []
    private var incomingSystemReporter: RequiredSystemReporter?
    private let incomingCallReporter: RequiredSystemReporter?
    private let callerNameResolver: ((String) async -> String?)?
    private let callerDetailsReporter: ((UUID, CXCallUpdate) -> Void)?
    private var callerNameTask: Task<Void, Never>?
    private var incomingCallerName: String?
    private var reportedCallerName: String?
    private let historyStore: LocalHistoryStore?
    private var historySession: SystemCallHistorySession?
    private var incomingDeduplicator = IncomingCallDeduplicator()
    private(set) var currentIncomingPush: IncomingVoIPCall?

    override convenience init() {
        self.init(observesSystemCallbacks: true)
    }

    /// Synthetic report callbacks in unit tests must not race the simulator's
    /// unrelated provider reset. Production always observes the real provider.
    init(observesSystemCallbacks: Bool, incomingCallReporter: RequiredSystemReporter? = nil,
         historyStore: LocalHistoryStore? = nil,
         callerNameResolver: ((String) async -> String?)? = nil,
         callerDetailsReporter: ((UUID, CXCallUpdate) -> Void)? = nil) {
        self.incomingCallReporter = incomingCallReporter
        self.callerDetailsReporter = callerDetailsReporter
        if let callerNameResolver {
            self.callerNameResolver = callerNameResolver
        } else if observesSystemCallbacks {
            self.callerNameResolver = { number in
                await Task.detached(priority: .userInitiated) {
                    try? ContactFetcher().displayName(for: number)
                }.value
            }
        } else {
            self.callerNameResolver = nil
        }
        self.historyStore = historyStore ?? (observesSystemCallbacks ? LocalHistoryStore() : nil)
        let configuration = CXProviderConfiguration()
        configuration.maximumCallGroups = 1
        configuration.maximumCallsPerCallGroup = 1
        configuration.supportedHandleTypes = [.phoneNumber, .generic]
        configuration.supportsVideo = false
        configuration.includesCallsInRecents = true
        provider = CXProvider(configuration: configuration)
        super.init()
        if observesSystemCallbacks { provider.setDelegate(self, queue: .main) }
    }

    deinit {
        provider.invalidate()
    }

    var isAvailable: Bool { entitlementAvailable && featureEnabled }

    func setEnabled(_ enabled: Bool) {
        guard featureEnabled != enabled else { return }
        featureEnabled = enabled
        guard !enabled else { return }
        if let uuid = currentUUID, systemCallReported {
            provider.reportCall(with: uuid, endedAt: Date(), reason: .failed)
        }
        audioSessionIsActive = false
        resetCurrentCall()
#if DEBUG
        debugLog("本地模式已关闭 CallKit")
#endif
    }

    var managesCurrentCall: Bool {
        isAvailable && currentUUID != nil && (systemCallReported || currentDirection == "outgoing")
    }

    var currentCallIsAnswered: Bool {
        (currentUUID != nil && acceptedAnswerUUID == currentUUID)
            || ["active", "held"].contains(currentState)
    }

    /// 只公开不可变身份，生命周期状态由 CallLifecycleStore 统一管理。
    var currentSystemCallUUID: UUID? { currentUUID }

    func ownsCloudCall(_ call: IncomingVoIPCall) -> Bool {
        guard let uuid = currentUUID else { return false }
        if let pushed = currentIncomingPush,
           CloudAnswerProgressCoordinator.sameAttempt(pushed, call) { return true }
        // Outgoing calls use a local CXStartCallAction UUID until the Agent responds.
        guard let session = historySession, session.uuid == uuid else { return false }
        return session.cloudUUID == call.uuid && session.cloudCallID == call.callID
            && session.cloudGeneration == call.generation && session.agentID == call.agentID
    }

    func isMutedForCloudCall(_ call: IncomingVoIPCall) -> Bool {
        mutedSystemUUID != nil && mutedSystemUUID == currentUUID && ownsCloudCall(call)
    }

    /// Diagnostic evidence only: an allocated UUID is not a successful report.
    var incomingSystemReportState: String {
        if systemCallReported { return "reported" }
        if let error = incomingReportError {
            return CallKitIncomingReportPolicy.filterReason(for: error) == nil ? "failed" : "filtered"
        }
        return incomingReportRequested ? "pending" : "not_requested"
    }

    var suppressesInAppIncomingRingtone: Bool {
        incomingReportRequested && !incomingReportFailed
    }

    func watchCallUUID(for backendID: String?) -> UUID? {
        guard backendID == nil || backendID == currentBackendID else { return nil }
        return currentUUID
    }

    func matchesCurrentCall(callID: String?, uuid: UUID?, agentID: String? = nil,
                            generation: UInt64? = nil) -> Bool {
        guard currentUUID != nil else { return false }
        guard callID != nil || uuid != nil else { return false }
        if let agentID, agentID != (currentAgentID ?? currentIncomingPush?.agentID) { return false }
        if let generation, let pushed = currentIncomingPush,
           generation != pushed.generation { return false }
        let backendMatches = callID == nil || callID == currentBackendID
        let uuidMatches = uuid == nil || uuid == currentUUID
        return backendMatches && uuidMatches
    }

    /// 配对设备接管同一通电话后，立即结束本机 CallKit，避免双端同时响铃或抢占媒体。
    func reportCurrentCallEnded(reason: CXCallEndedReason) {
        finishCurrentCall(previous: nil, reason: reason)
    }
    func withdrawLocalPresentation(uuid: UUID, reason: CXCallEndedReason = .unanswered) {
        guard currentUUID == uuid, currentState == "incoming" else { return }
        if systemCallReported { provider.reportCall(with: uuid, endedAt: Date(), reason: reason) }
        resetCurrentCall(endPhoneAnswer: reason != .answeredElsewhere) // No backend command or global ended handler.
    }

    func reportCurrentOutgoingConnected() {
        if currentDirection == "outgoing", historySession?.connectedAt == nil {
            historySession?.connectedAt = Date()
        }
        guard currentDirection == "outgoing", let uuid = currentUUID,
              currentState != "active", systemCallReported else { return }
        currentState = "active"
        provider.reportOutgoingCall(with: uuid, connectedAt: Date())
    }
    func synchronizeOwnedCall(_ call: CallRecord, uuid: UUID, agentID: String) {
        guard currentUUID == uuid else { return }
        currentAgentID = agentID
        synchronize(call: call, previous: nil, callerName: nil)
    }

    func bindOutgoingHistory(systemUUID: UUID, agentID: String, slotIndex: Int? = nil) {
        guard currentUUID == systemUUID, historySession?.uuid == systemUUID else { return }
        historySession?.bindOutgoingTarget(agentID: agentID, slotIndex: slotIndex)
    }

    /// A cloud call UUID can differ from the original CXStartCallAction UUID.
    /// Bind them while the initiating request still owns that exact system call.
    func bindCloudHistory(_ call: IncomingVoIPCall, systemUUID: UUID, slotIndex: Int? = nil) {
        guard currentUUID == systemUUID, var session = historySession, session.uuid == systemUUID,
              session.direction == (call.isOutgoing ? "outgoing" : "incoming"),
              session.agentID == nil || call.agentID == session.agentID else { return }
        session.cloudUUID = call.uuid
        session.cloudCallID = call.callID
        session.cloudGeneration = call.generation
        session.backendID = call.callID
        session.agentID = call.agentID ?? session.agentID
        session.number = call.number ?? session.number
        session.slotIndex = slotIndex ?? call.slotIndex ?? session.slotIndex
        session.isVirtual = call.isVirtual
        historySession = session
    }

    func observeCloudHistory(_ call: IncomingVoIPCall, state: CallLifecycleState, at date: Date) {
        guard historySession?.uuid == currentUUID,
              historySession?.cloudUUID == call.uuid, historySession?.cloudCallID == call.callID,
              historySession?.cloudGeneration == call.generation,
              historySession?.agentID == call.agentID else { return }
        if state == .active, historySession?.connectedAt == nil { historySession?.connectedAt = date }
    }

    /// Enrich history after first incoming presentation without re-running CallKit routing.
    func observeCallHistory(_ call: CallRecord, systemUUID: UUID) {
        guard currentUUID == systemUUID else { return }
        observeHistory(call)
    }

    private func observeHistory(_ call: CallRecord) {
        guard let uuid = currentUUID else { return }
        if historySession == nil {
            historySession = SystemCallHistorySession(uuid: uuid,
                direction: currentDirection ?? call.direction, number: currentNumber)
        }
        historySession?.observe(call, agentID: call.sourceAgentID ?? currentAgentID ?? currentIncomingPush?.agentID)
    }

    private func persistCurrentHistory(previous: CallRecord? = nil, reason: CXCallEndedReason) {
        let matchingPrevious = previous.flatMap { $0.id == currentBackendID ? $0 : nil }
        if let matchingPrevious { observeHistory(matchingPrevious) }
        guard let historyStore, let session = historySession, session.uuid == currentUUID,
              !session.isVirtual else { return }
        let record = session.ended(at: matchingPrevious?.endedAt ?? Date(), reason: reason,
            answerAccepted: acceptedAnswerUUID == session.uuid)
        if historyStore.ingestCallHistory([record]) == nil {
            debugLog("保存系统通话历史失败，等待设备历史同步补全")
        } else {
            historyStore.notifyCallHistoryChanged()
        }
    }

    /// PushKit 冷启动必须立即把同一通真实来电交给系统。后续本地状态同步会复用
    /// call_id/UUID，不会再生成第二个系统来电。
    func reportIncomingPush(
        _ call: IncomingVoIPCall,
        systemReport: RequiredSystemReporter? = nil,
        completion: @escaping (Error?) -> Void
    ) {
        guard isAvailable else {
            completion(CallKitBridgeError.unavailable)
            return
        }
        guard incomingDeduplicator.shouldAccept(callID: call.callID, uuid: call.uuid) else {
            debugLog("忽略已结束通话的晚到 PushKit 事件")
            completion(nil)
            return
        }
        if currentUUID != nil {
            guard call.matches(backendID: currentBackendID, uuid: currentUUID) else {
                completion(CallKitBridgeError.callInProgress)
                return
            }
            currentIncomingPush = call
            currentBackendID = call.callID
            currentNumber = call.number ?? currentNumber
            bindCloudHistory(call, systemUUID: currentUUID!)
            if systemCallReported {
                updateIncomingCallerName(call.callerName, uuid: currentUUID!, number: currentNumber)
                handler?.callKitDidReceiveIncoming(call)
                completion(nil)
                return
            }
            if let error = incomingReportError {
                // A local re-observation must not retry a filtered call or leave
                // its completion pending. Genuine PushKit redeliveries still use
                // reportRequiredVoIPPush and fulfil their mandatory system report.
                handler?.callKitDidReceiveIncoming(call)
                completion(error)
                return
            }
            incomingReportCompletions.append(completion)
            reportIncomingIfNeeded(number: currentNumber, callerName: call.callerName,
                                   source: "PushKit 重投", genericHandle: call.isVirtual)
            handler?.callKitDidReceiveIncoming(call)
            return
        }

        incomingSystemReporter = systemReport
        currentUUID = call.uuid
        currentBackendID = call.callID
        currentIncomingPush = call
        currentDirection = "incoming"
        currentState = "incoming"
        currentNumber = call.number
        historySession = SystemCallHistorySession(uuid: call.uuid, direction: "incoming", number: call.number)
        bindCloudHistory(call, systemUUID: call.uuid)
        missingCallPolls = 0
        endActionFulfilled = false
        incomingReportCompletions.append(completion)
        reportIncomingIfNeeded(number: call.number, callerName: call.callerName,
                               source: "PushKit", genericHandle: call.isVirtual)
        handler?.callKitDidReceiveIncoming(call)
    }

    /// Called directly on PushKit's main queue, before returning from its delegate.
    @discardableResult
    func receiveVoIPPush(_ payload: [AnyHashable: Any],
        systemReport: RequiredSystemReporter? = nil, systemEnd: ((UUID) -> Void)? = nil,
        completion: @escaping () -> Void) -> IncomingVoIPCall? {
        let report: RequiredSystemReporter = systemReport ?? { [provider] uuid, update, done in
            provider.reportNewIncomingCall(with: uuid, update: update, completion: done)
        }
        let end = systemEnd ?? { [provider] uuid in
            provider.reportCall(with: uuid, endedAt: Date(), reason: .failed)
        }
        return VoIPPushDelivery.receive(payload: payload,
            parse: { try IncomingVoIPCall(userInfo: $0) },
            report: { call, done in
                self.reportRequiredVoIPPush(call, systemReport: report, systemEnd: systemEnd) { error in
                    PushDiagnostics.record("PushKit 系统来电上报完成", error: error)
                    done()
                }
            }, reportRejected: { uuid, done in
                let update = CallKitNumberPresentation.update(number: nil, callerName: nil, fallback: "AirSIM")
                update.supportsHolding = false
                update.supportsGrouping = false
                update.supportsUngrouping = false
                update.supportsDTMF = false
                report(uuid, update, done)
            }, endRejected: end, rejected: { error in
                PushDiagnostics.record("PushKit 无效或过期来电已交由系统收尾", error: error)
            }, completion: completion)
    }

    typealias RequiredSystemReporter = (UUID, CXCallUpdate, @escaping (Error?) -> Void) -> Void
    /// A genuine VoIP push is still reported even if local mode is selected or
    /// another device owns the primary call. Never reset/retarget that primary.
    func reportRequiredVoIPPush(_ call: IncomingVoIPCall,
        systemReport: RequiredSystemReporter? = nil, systemEnd: ((UUID) -> Void)? = nil,
        completion: @escaping (Error?) -> Void) {
        // Watch may own the shared route without an iPhone CallKit UUID.
        // Native presentation state alone is therefore not an admission gate.
        let model = handler as? AppModel
        let conflictingAgent = (currentAgentID ?? currentIncomingPush?.agentID).flatMap { current in
            call.agentID.map { $0 != current }
        } ?? false
        if currentUUID != nil,
           (currentUUID == call.uuid
                || (call.agentID != nil && currentIncomingPush?.agentID == call.agentID
                    && currentIncomingPush?.callID == call.callID)
                || model?.ownsSystemPresentation(for: call) == true) {
            // This real call is already reported. Reporting and then ending the
            // duplicate UUID would otherwise end the active CallKit surface.
            PushDiagnostics.record("PushKit 复用已有通话会话", fields: ["call_uuid": currentUUID!.uuidString])
            let report: RequiredSystemReporter = systemReport ?? { [provider] uuid, update, done in
                provider.reportNewIncomingCall(with: uuid, update: update, completion: done)
            }
            // Fulfil the mandatory PushKit report using the existing system identity.
            // Never send an end for that identity, even if CallKit accepts the report.
            // A colliding UUID from another device must neither replace the
            // caller details nor end the existing system call.
            if !conflictingAgent {
                updateIncomingCallerName(call.callerName, uuid: currentUUID!, number: call.number)
            }
            report(currentUUID!, update(number: conflictingAgent ? currentNumber : call.number,
                callerName: incomingCallerName ?? (conflictingAgent ? nil : call.callerName),
                genericHandle: call.isVirtual), completion)
            return
        }
        let localOwnerBusy = model?.ownsLocalCallPresentation == true
            || model?.cloudCallOwnsPrimaryPresentation == true
            || model?.deviceCallContext.admissionReservation != nil
        if isAvailable, CloudSignalingPreference.isEnabled(),
           !localOwnerBusy,
           currentUUID == nil || currentUUID == call.uuid,
           incomingDeduplicator.shouldAccept(callID: call.callID, uuid: call.uuid) {
            reportIncomingPush(call, systemReport: systemReport, completion: completion)
            return
        }
        let report: RequiredSystemReporter = systemReport ?? { [provider] uuid, update, done in
            provider.reportNewIncomingCall(with: uuid, update: update, completion: done)
        }
        let end = systemEnd ?? { [provider] uuid in
            provider.reportCall(with: uuid, endedAt: Date(), reason: .unanswered)
        }
        PushDiagnostics.record("PushKit 来电未进入主通话展示", fields: [
            "callkit_available": String(isAvailable),
            "signaling_enabled": String(CloudSignalingPreference.isEnabled()),
            "local_owner_busy": String(localOwnerBusy),
            "system_call_exists": String(currentUUID != nil)])
        report(call.uuid, update(number: call.number, callerName: call.callerName,
                                 genericHandle: call.isVirtual)) { error in
            Task { @MainActor in
                if error == nil { end(call.uuid) }
                completion(error)
            }
        }
    }

    /// 先让系统接管呼出事务；真正的模块 ATD 只能在 CXProvider delegate 回调中执行。
    func startOutgoingCall(number: String, intentID: UUID = UUID(),
        systemStart: ((CXStartCallAction) async throws -> Void)? = nil) async throws {
        guard isAvailable else { throw CallKitBridgeError.unavailable }
        guard currentUUID == nil else { throw CallKitBridgeError.callInProgress }

        let uuid = intentID
        currentUUID = uuid
        currentDirection = "outgoing"
        currentNumber = number
        currentState = "dialing"
        historySession = SystemCallHistorySession(uuid: uuid, direction: "outgoing", number: number)
        missingCallPolls = 0
        endActionFulfilled = false

        do {
            let handle = CallKitNumberPresentation.handle(number: number)
            let action = CXStartCallAction(call: uuid, handle: handle)
            if let systemStart { try await systemStart(action) } else { try await request(action) }
        } catch {
            let unavailable = disableCallKitIfUnentitled(error)
            resetCurrentCall()
            if unavailable { throw CallKitBridgeError.unavailable }
            throw error
        }
    }

    func answerCurrentCall(presentInApp: Bool = false) async throws {
        guard let uuid = currentUUID, systemCallReported else {
            throw CallKitBridgeError.noSystemCall
        }
        if presentInApp { appAnswerRequestUUID = uuid }
        do {
            try await requestSystemAction(CXAnswerCallAction(call: uuid))
        } catch {
            if appAnswerRequestUUID == uuid { appAnswerRequestUUID = nil }
            throw error
        }
    }

    func endCurrentCall() async throws {
        guard let uuid = currentUUID, systemCallReported || currentDirection == "outgoing" else {
            throw CallKitBridgeError.noSystemCall
        }
        try await requestSystemAction(CXEndCallAction(call: uuid))
    }

    func setMuted(_ muted: Bool) async throws {
        guard let uuid = currentUUID, systemCallReported else {
            throw CallKitBridgeError.noSystemCall
        }
        try await requestSystemAction(CXSetMutedCallAction(call: uuid, muted: muted))
    }

    /// App 内键盘也走 CallKit 事务，保证系统通话页和 App 页不会各自维护一套 DTMF 状态。
    func playDTMF(_ digits: String) async throws {
        guard let uuid = currentUUID, systemCallReported else {
            throw CallKitBridgeError.noSystemCall
        }
        let validDigits = digits.filter { "0123456789*#".contains($0) }
        guard !validDigits.isEmpty else { return }
        try await requestSystemAction(
            CXPlayDTMFCallAction(call: uuid, digits: validDigits, type: .singleTone)
        )
    }

    /// 每次模块轮询后把呼入与呼出生命周期同步给系统。
    func synchronize(call: CallRecord?, previous: CallRecord?, callerName: String?) {
        // CallKit 权限被系统拒绝后只保留 App 内状态机，不能继续伪造系统通话 UUID。
        guard isAvailable else {
            if call == nil { resetCurrentCall() }
            return
        }
        guard let call else {
            // 模块已把同一 ID 写入带 ended_at 的 history，这是明确的结束事件，
            // 必须立即关闭系统通话，不再等待空 CLCC 防抖。
            if previous?.endedAt != nil {
                guard let previous,
                      CallKitSynchronizationPolicy.mayFinishEndedHistory(
                        currentBackendID: currentBackendID, endedID: previous.id
                      ) else { return }
                finishCurrentCall(previous: previous)
                return
            }
            // AT+CLCC 偶发空响应不等于电话已挂断；保留 UUID，避免系统扬声器/静音事务变成未知 UUID。
            if currentDirection == "outgoing", outgoingStartInFlight { return }
            if currentUUID != nil, systemCallReported || currentDirection == "outgoing" {
                missingCallPolls += 1
                guard missingCallPolls >= 3 else { return }
            }
            finishCurrentCall(previous: previous)
            return
        }

        if call.direction == "outgoing" {
            // 只同步由 startOutgoingCall 建立的系统呼出；不为外部 ATD 伪造 UUID。
            guard currentDirection == "outgoing", let uuid = currentUUID else { return }
            if let backendID = currentBackendID, backendID != call.id {
                finishCurrentCall(previous: previous, reason: .failed)
                return
            }
            currentBackendID = call.id
            currentNumber = call.number ?? currentNumber
            missingCallPolls = 0
            if call.state == "active", currentState != "active", systemCallReported {
                provider.reportOutgoingCall(with: uuid, connectedAt: call.updatedAt)
            }
            observeHistory(call)
            currentState = call.state
            return
        }

        if currentDirection == "outgoing" {
            finishCurrentCall(previous: previous, reason: .failed)
        }

        missingCallPolls = 0
        outgoingStartInFlight = false

        if let backendID = currentBackendID, backendID != call.id {
            finishCurrentCall(previous: previous, reason: .failed)
        }
        if currentUUID == nil,
           !incomingDeduplicator.shouldAccept(callID: call.id, uuid: nil) {
            debugLog("忽略已结束通话的晚到模块状态")
            return
        }
        if currentUUID == nil { currentUUID = UUID() }
        currentDirection = "incoming"
        currentBackendID = call.id
        currentNumber = call.number
        observeHistory(call)

        if ["incoming", "waiting"].contains(call.state) {
            reportIncomingIfNeeded(number: call.number, callerName: callerName, source: "模块状态")
        } else if let uuid = currentUUID {
            updateIncomingCallerName(callerName, uuid: uuid, number: call.number)
        }
        currentState = call.state
    }

    private func reportIncomingIfNeeded(number: String?, callerName: String?, source: String,
                                        genericHandle: Bool = false) {
        guard let uuid = currentUUID else { return }
        if !genericHandle {
            // A warm launch can use the already loaded address book immediately.
            // Never perform Contacts I/O before the mandatory PushKit report.
            let cachedName = number.flatMap { (handler as? AppModel)?.contacts.contact(for: $0)?.name }
            updateIncomingCallerName(cachedName ?? callerName, uuid: uuid, number: number)
        }
        guard !incomingReportRequested, !systemCallReported else { return }
        incomingReportRequested = true
        debugLog("请求系统来电界面；来源=\(source)")
        PushDiagnostics.record("CallKit 请求系统来电", fields: ["call_uuid": uuid.uuidString, "source": source])
        let report: RequiredSystemReporter = incomingSystemReporter ?? incomingCallReporter ?? { [provider] uuid, update, done in
            provider.reportNewIncomingCall(with: uuid, update: update, completion: done)
        }
        let initialName = genericHandle ? callerName : (incomingCallerName ?? callerName)
        reportedCallerName = initialName
        report(uuid, update(number: number, callerName: initialName, genericHandle: genericHandle)) { [weak self] error in
            Task { @MainActor [weak self] in
                guard let self else { return }
                guard self.currentUUID == uuid, !self.systemCallReported,
                      self.incomingReportError == nil else { return }
                if let error {
                    self.incomingReportError = error
                    if let reason = CallKitIncomingReportPolicy.filterReason(for: error) {
                        PushDiagnostics.record("CallKit 来电已被系统静默过滤", fields: [
                            "reason": reason, "call_uuid": uuid.uuidString])
                        self.debugLog("系统已过滤来电；原因=\(reason)")
                        // Keep incomingReportRequested=true and failed=false:
                        // fallback notifications/tones must remain suppressed.
                        // Only a real terminal event retires this call/history.
                        self.finishIncomingReport(error)
                        return
                    }
                    PushDiagnostics.record("CallKit 系统来电上报失败", error: error,
                                           fields: ["call_uuid": uuid.uuidString])
                    let diagnosticError = error as NSError
                    self.debugLog(
                        "系统来电上报失败；domain=\(diagnosticError.domain) code=\(diagnosticError.code) "
                            + "message=\(diagnosticError.localizedDescription)"
                    )
                    if self.disableCallKitIfUnentitled(error) {
                        self.finishIncomingReport(error)
                        self.resetCurrentCall()
                        return
                    }
                    self.systemCallReported = false
                    self.incomingReportFailed = true
                    self.handler?.callKitDidFail("系统来电界面启动失败：\(error.localizedDescription)")
                    self.finishIncomingReport(error)
                } else {
                    PushDiagnostics.record("CallKit 系统来电上报成功", fields: ["call_uuid": uuid.uuidString])
                    self.debugLog("系统来电上报成功")
                    self.systemCallReported = true
                    self.publishIncomingCallerNameIfNeeded()
                    self.finishIncomingReport(nil)
                }
            }
        }
        guard !genericHandle, let number, !ContactStore.normalized(number).isEmpty,
              let resolver = callerNameResolver else { return }
        callerNameTask = Task { [weak self] in
            let name = await resolver(number)
            guard !Task.isCancelled else { return }
            self?.updateIncomingCallerName(name, uuid: uuid, number: number)
        }
    }

    /// A late name lookup only enriches the same incoming call; it cannot report
    /// another call, change its route, or resurrect a filtered/ended call.
    func updateIncomingCallerName(_ name: String?, uuid: UUID, number: String?) {
        guard currentUUID == uuid, currentDirection == "incoming",
              currentIncomingPush?.isVirtual != true,
              ContactStore.normalized(number ?? "") == ContactStore.normalized(currentNumber ?? ""),
              let name = name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty,
              let number, !ContactStore.normalized(number).isEmpty,
              name != "未知号码", name != CallerNumber.display(number),
              CallerNumber.display(name).contains(where: { $0.isLetter })
                || ContactStore.normalized(name) != ContactStore.normalized(number) else { return }
        incomingCallerName = name
        publishIncomingCallerNameIfNeeded()
    }

    private func publishIncomingCallerNameIfNeeded() {
        guard systemCallReported, incomingReportError == nil,
              let uuid = currentUUID, let name = incomingCallerName,
              name != reportedCallerName else { return }
        let details = update(number: currentNumber, callerName: name, genericHandle: false)
        if let callerDetailsReporter { callerDetailsReporter(uuid, details) }
        else { provider.reportCall(with: uuid, updated: details) }
        reportedCallerName = name
        if let call = currentIncomingPush, ["incoming", "waiting"].contains(currentState ?? "") {
            WatchCallCoordinator.shared.publishIncoming(call, callerName: name)
        }
    }

    private func finishIncomingReport(_ error: Error?) {
        let completions = incomingReportCompletions
        incomingReportCompletions.removeAll()
        completions.forEach { $0(error) }
    }

    private func finishCurrentCall(
        previous: CallRecord?,
        reason explicitReason: CXCallEndedReason? = nil
    ) {
        guard let uuid = currentUUID else { return }
        let finishReason = explicitReason ?? endedReason(for: previous)
        Task { @MainActor in
            await AgentVerboseTraceRecorder.shared.recordEvent(
                source: "APP", category: "callkit", phase: "finish",
                title: "CallKit 通话结束",
                fields: [
                    "call_uuid": uuid.uuidString.lowercased(),
                    "state": self.currentState ?? "none",
                    "reason": String(finishReason.rawValue),
                    "system_reported": String(self.systemCallReported),
                ]
            )
        }
        if systemCallReported, !endActionFulfilled {
            let reason = explicitReason ?? endedReason(for: previous)
            provider.reportCall(with: uuid, endedAt: previous?.endedAt ?? Date(), reason: reason)
        }
        incomingDeduplicator.recordEnded(
            callID: currentBackendID ?? previous?.id,
            uuid: uuid,
            at: previous?.endedAt ?? Date()
        )
        persistCurrentHistory(previous: previous, reason: finishReason)
        handler?.callKitCallDidEnd()
        resetCurrentCall(endPhoneAnswer: finishReason != .answeredElsewhere)
    }

    private func endedReason(for call: CallRecord?) -> CXCallEndedReason {
        guard let call else { return .failed }
        return call.state == "active" || call.state == "held" ? .remoteEnded : .unanswered
    }

    private func update(number: String?, callerName: String?, genericHandle: Bool) -> CXCallUpdate {
        let update = CallKitNumberPresentation.update(number: number, callerName: callerName)
        let value = number?.isEmpty == false ? number! : "未知号码"
        if genericHandle {
            // Dashboard virtual calls use a title, not a phone number. A
            // .phoneNumber handle can be rejected/blank for non-numeric text.
            let title = callerName?.isEmpty == false ? callerName! : value
            update.remoteHandle = CXHandle(type: .generic, value: title)
            update.localizedCallerName = title
        }
        update.supportsHolding = false
        update.supportsGrouping = false
        update.supportsUngrouping = false
        update.supportsDTMF = true
        update.hasVideo = false
        return update
    }

    private func request(_ action: CXAction) async throws {
        try await withCheckedThrowingContinuation {
            (continuation: CheckedContinuation<Void, Error>) in
            callController.request(CXTransaction(action: action)) { error in
                if let error { continuation.resume(throwing: error) }
                else { continuation.resume() }
            }
        }
    }

    /// CallKit 可能在系统界面重建期间短暂丢失 UUID；转换成业务层可恢复错误，
    /// 不让错误 4 直接传播成“通话已结束”。
    private func requestSystemAction(_ action: CXAction) async throws {
        do {
            try await request(action)
        } catch {
            let nsError = error as NSError
            if nsError.domain == CXErrorDomainRequestTransaction,
               nsError.code == CXErrorCodeRequestTransactionError.Code.unknownCallUUID.rawValue {
                throw CallKitBridgeError.staleSystemCall
            }
            throw error
        }
    }

    /// 个人签名或受限设备可能返回 requesttransaction/unentitled；此时自动使用 App 内通话。
    private func disableCallKitIfUnentitled(_ error: Error) -> Bool {
        let error = error as NSError
        guard error.domain == CXErrorDomainRequestTransaction,
              error.code == CXErrorCodeRequestTransactionError.Code.unentitled.rawValue else {
            return false
        }
        entitlementAvailable = false
        audioSessionIsActive = false
        debugLog("CallKit 被系统判定为无权限，已降级到 App 内通话")
        return true
    }

    /// 真机联调只记录状态与系统错误码，避免把电话号码写入设备日志。
    private func debugLog(_ message: String) {
#if DEBUG
        print("[AirSIM CallKit] \(message)")
#endif
    }

    private func resetCurrentCall(endPhoneAnswer: Bool = true) {
        callerNameTask?.cancel()
        callerNameTask = nil
        incomingCallerName = nil
        reportedCallerName = nil
        if endPhoneAnswer, let uuid = currentUUID { WatchCallCoordinator.shared.endPhoneAnswer(uuid: uuid) }
        if !incomingReportCompletions.isEmpty {
            finishIncomingReport(CallKitBridgeError.staleSystemCall)
        }
        historySession = nil
        mutedSystemUUID = nil
        currentUUID = nil
        currentBackendID = nil
        currentAgentID = nil
        currentState = nil
        currentNumber = nil
        currentDirection = nil
        currentIncomingPush = nil
        incomingSystemReporter = nil
        incomingReportRequested = false
        incomingReportFailed = false
        incomingReportError = nil
        systemCallReported = false
        endActionFulfilled = false
        missingCallPolls = 0
        outgoingStartInFlight = false
        appAnswerRequestUUID = nil
        acceptedAnswerUUID = nil
    }

    func handleProviderReset() async {
        let resetUUID = currentUUID
        PushDiagnostics.record("CallKit 系统服务重置", fields: [
            "call_uuid": resetUUID?.uuidString ?? "none", "report_state": incomingSystemReportState])
        audioSessionIsActive = false
        persistCurrentHistory(reason: .failed)
        await handler?.callKitProviderDidReset()
        // The handler can suspend. A PushKit call arriving during that await
        // must not lose its new UUID, pending report or caller-name lookup.
        guard currentUUID == resetUUID else {
            PushDiagnostics.record("CallKit 重置收尾保留新通话", fields: [
                "reset_uuid": resetUUID?.uuidString ?? "none",
                "call_uuid": currentUUID?.uuidString ?? "none"])
            return
        }
        resetCurrentCall()
    }

    private func fail(_ action: CXAction, error: Error) {
        action.fail()
        handler?.callKitDidFail(error.localizedDescription)
    }

    private func performAnswer(_ action: CXAnswerCallAction) async {
        do {
            guard currentUUID == action.callUUID else { throw CallKitBridgeError.staleSystemCall }
            guard let handler else { throw CallKitBridgeError.handlerUnavailable }
            if acceptedAnswerUUID == action.callUUID { action.fulfill(); return }
            let origin: CallAnswerOrigin = appAnswerRequestUUID == action.callUUID ? .app : .system
            appAnswerRequestUUID = nil
            currentState = "connecting"
            // Configure the audio category before fulfilling the system answer
            // so CallKit can activate the session. A prepare failure must not
            // fail CXAnswerCallAction: the backend can still configure audio and
            // report a real transport error separately.
            do {
                try handler.callKitPrepareAudioSession()
            } catch {
                debugLog("接听前音频预配置失败，继续系统接听：\(error.localizedDescription)")
            }
            acceptedAnswerUUID = action.callUUID
            action.fulfill()
            // Other ringing surfaces (Watch) retire now, not when media reaches ACTIVE.
            handler.callKitAnswerAccepted(uuid: action.callUUID)
            do {
                try await handler.callKitAnswer(uuid: action.callUUID, origin: origin)
                guard currentUUID == action.callUUID else { return }
            } catch {
                guard currentUUID == action.callUUID else { return }
                PushDiagnostics.record("CallKit 接听事务失败", error: error, fields: [
                    "finish_source": "answer_backend_error", "failure_reason": String(describing: type(of: error)),
                    "call_id": currentBackendID ?? "none", "call_uuid": action.callUUID.uuidString,
                    "device_id": currentIncomingPush?.agentID ?? "none",
                    "generation": String(currentIncomingPush?.generation ?? 0),
                    "answer_source": origin == .system ? "callkit" : "app",
                    "previous_state": currentState ?? "none", "next_state": "failed"])
                finishCurrentCall(previous: nil, reason: .failed)
                handler.callKitDidFail(error.localizedDescription)
            }
        } catch {
            fail(action, error: error)
        }
    }

    private func performStart(_ action: CXStartCallAction) async {
        if action.isComplete { return }
        let actionIdentity = ObjectIdentifier(action)
        guard handledOutgoingActions.insert(actionIdentity).inserted else { return }
        if dialedOutgoingUUIDs.contains(action.callUUID) {
            action.fulfill()
            return
        }
        if outgoingStartInFlight { return }
        if systemCallReported, currentUUID == action.callUUID, currentDirection == "outgoing" {
            action.fulfill()
            return
        }
        outgoingStartInFlight = true
        let operationID = UUID()
        outgoingStartID = operationID
        defer { if outgoingStartID == operationID { outgoingStartInFlight = false } }
        do {
            guard let handler else { throw CallKitBridgeError.handlerUnavailable }
            // 除了 App 内提交的事务，系统也可能通过 Siri/联系人把呼出动作
            // 直接交给 provider；此时以系统 UUID 建立同一套状态。
            if currentUUID == nil {
                currentUUID = action.callUUID
                currentDirection = "outgoing"
                currentNumber = action.handle.value
                currentState = "dialing"
                historySession = SystemCallHistorySession(uuid: action.callUUID, direction: "outgoing", number: action.handle.value)
            }
            guard currentUUID == action.callUUID, currentDirection == "outgoing" else {
                throw CallKitBridgeError.staleSystemCall
            }
            dialedOutgoingUUIDs.insert(action.callUUID)
            trimOutgoingDeduplicationState(keeping: action)
            let backendError = try await CallKitActionCoordinator.perform(
                prepare: { try handler.callKitPrepareAudioSession() },
                fulfill: {
                    self.provider.reportOutgoingCall(with: action.callUUID, startedConnectingAt: Date())
                    self.systemCallReported = true
                    // 先让 CallKit 建立系统通话和音频会话；云端拨号轮询最长 25 秒，
                    // 不能占住 CXStartCallAction，否则系统 UI 和 didActivate 都会滞后。
                    action.fulfill()
                },
                backend: { try await handler.callKitStart(number: action.handle.value) }
            )
            // A completed backend request belongs to this CXCall only. The user
            // may have ended it and started another while the request was pending.
            guard currentUUID == action.callUUID else { return }
            if let backendError {
                // Capture now: finishCurrentCall resets the current session.
                let reason: String
                if backendError is SIMAccountSelection.SelectionError { reason = "sim_selection_unconfirmed" }
                else if let routing = backendError as? DeviceCallRoutingError { reason = "routing_\(routing)" }
                else if let recent = backendError as? RecentCallDialError { reason = "recent_\(recent)" }
                else { reason = "backend_error" }
                let fields = ["call_uuid": action.callUUID.uuidString.lowercased(), "reason": reason,
                    "error_type": String(reflecting: type(of: backendError)),
                    "error_domain": (backendError as NSError).domain,
                    "error_code": String((backendError as NSError).code),
                    "source_recorded": String(historySession?.agentID != nil),
                    "slot_recorded": String(historySession?.slotIndex != nil)]
                Task { await AgentVerboseTraceRecorder.shared.recordEvent(source: "IOS",
                    category: "callkit", phase: "outgoing_failed", title: "呼出失败", fields: fields) }
                finishCurrentCall(previous: nil, reason: .failed)
                handler.callKitDidFail(backendError.localizedDescription)
                return
            }
            if currentState == "active" {
                provider.reportOutgoingCall(with: action.callUUID, connectedAt: Date())
            }
        } catch {
            if currentUUID == action.callUUID { resetCurrentCall() }
            fail(action, error: error)
        }
    }

    private func trimOutgoingDeduplicationState(keeping action: CXStartCallAction) {
        guard handledOutgoingActions.count > 32 || dialedOutgoingUUIDs.count > 32 else { return }
        handledOutgoingActions = [ObjectIdentifier(action)]
        dialedOutgoingUUIDs = [action.callUUID]
    }

    private func performEnd(_ action: CXEndCallAction) async {
        let currentHandler = handler
        // reportCall(ended:) may be followed by a delayed CXEndCallAction after
        // the authoritative Agent state already cleared this UUID. That action
        // is cleanup, not a new user hangup whose missing transport needs an alert.
        let systemCallWasCurrent = currentUUID == action.callUUID
        guard systemCallWasCurrent else { action.fulfill(); return }
        WatchCallCoordinator.shared.endPhoneCall(uuid: action.callUUID)
        endActionFulfilled = true
        action.fulfill()
        var backendError: Error?
        if CallKitEndActionPolicy.shouldForwardToBackend(
            systemCallWasCurrent: systemCallWasCurrent
        ) {
            do {
                guard let currentHandler else { throw CallKitBridgeError.handlerUnavailable }
                try await currentHandler.callKitEnd(uuid: action.callUUID)
            } catch {
                backendError = error
            }
        }

        // CallKit owns the local system-call lifecycle. A temporarily missing
        // module must not leave the UUID registered after the user hangs up.
        guard currentUUID == action.callUUID else { return }
        incomingDeduplicator.recordEnded(
            callID: currentBackendID,
            uuid: currentUUID,
            at: Date()
        )
        persistCurrentHistory(reason: backendError == nil ? .remoteEnded : .failed)
        currentHandler?.callKitCallDidEnd()
        resetCurrentCall()

        if let backendError {
            currentHandler?.callKitDidFail(backendError.localizedDescription)
        }
    }
}

extension CallKitController: CXProviderDelegate {
    nonisolated func providerDidReset(_ provider: CXProvider) {
        Task { @MainActor [weak self] in
            await self?.handleProviderReset()
        }
    }

    nonisolated func provider(_ provider: CXProvider, perform action: CXStartCallAction) {
        Task { @MainActor [weak self] in await self?.performStart(action) }
    }

    nonisolated func provider(_ provider: CXProvider, perform action: CXAnswerCallAction) {
        Task { @MainActor [weak self] in await self?.performAnswer(action) }
    }

    nonisolated func provider(_ provider: CXProvider, perform action: CXEndCallAction) {
        Task { @MainActor [weak self] in await self?.performEnd(action) }
    }

    nonisolated func provider(_ provider: CXProvider, perform action: CXSetMutedCallAction) {
        Task { @MainActor [weak self] in
            guard let self, let handler = self.handler else {
                action.fail()
                return
            }
            guard self.currentUUID == action.callUUID else { action.fail(); return }
            self.mutedSystemUUID = action.isMuted ? action.callUUID : nil
            await handler.callKitSetMuted(action.isMuted, uuid: action.callUUID)
            action.fulfill()
        }
    }

    nonisolated func provider(_ provider: CXProvider, perform action: CXPlayDTMFCallAction) {
        Task { @MainActor [weak self] in
            do {
                guard let handler = self?.handler else { throw CallKitBridgeError.handlerUnavailable }
                guard self?.currentUUID == action.callUUID else { throw CallKitBridgeError.staleSystemCall }
                try await handler.callKitPlayDTMF(action.digits, uuid: action.callUUID)
                action.fulfill()
            } catch {
                self?.fail(action, error: error)
            }
        }
    }

    nonisolated func provider(
        _ provider: CXProvider,
        didActivate audioSession: AVAudioSession
    ) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.audioSessionIsActive = true
            await AgentVerboseTraceRecorder.shared.recordEvent(
                source: "APP",
                category: "callkit-audio",
                phase: "activated",
                title: "CallKit 音频会话已激活",
                fields: self.audioTraceFields(audioSession)
            )
            await self.handler?.callKitAudioSessionDidActivate()
        }
    }

    nonisolated func provider(
        _ provider: CXProvider,
        didDeactivate audioSession: AVAudioSession
    ) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.audioSessionIsActive = false
            await AgentVerboseTraceRecorder.shared.recordEvent(
                source: "APP",
                category: "callkit-audio",
                phase: "deactivated",
                title: "CallKit 音频会话已停用",
                fields: self.audioTraceFields(audioSession)
            )
            self.handler?.callKitAudioSessionDidDeactivate()
        }
    }

    private func audioTraceFields(_ audioSession: AVAudioSession) -> [String: String] {
        let inputs = audioSession.currentRoute.inputs.map { $0.portType.rawValue }.joined(separator: ",")
        let outputs = audioSession.currentRoute.outputs.map { $0.portType.rawValue }.joined(separator: ",")
        return [
            "call_uuid": currentUUID?.uuidString.lowercased() ?? "none",
            "state": currentState ?? "none",
            "input_route": inputs.isEmpty ? "none" : inputs,
            "output_route": outputs.isEmpty ? "none" : outputs,
            "sample_rate": String(Int(audioSession.sampleRate)),
            "io_buffer_ms": String(Int(audioSession.ioBufferDuration * 1_000)),
        ]
    }
}

enum CallKitBridgeError: LocalizedError {
    case noSystemCall
    case staleSystemCall
    case handlerUnavailable
    case unavailable
    case callInProgress
    case noReachableTransport
    case cloudMediaDisabled
    case bluetoothUnavailable

    var errorDescription: String? {
        switch self {
        case .noSystemCall: return "系统通话尚未建立"
        case .staleSystemCall: return "系统通话状态已刷新"
        case .handlerUnavailable: return "通话控制器尚未就绪"
        case .unavailable: return "系统 CallKit 当前不可用"
        case .callInProgress: return "当前已有进行中的系统通话"
        case .noReachableTransport: return "安卓本地链路和云端语音当前都不可达"
        case .bluetoothUnavailable: return "蓝牙通话链路尚未就绪，请确认安卓蓝牙和 AirSIM 蓝牙服务已开启；当前模式不会改用云端接听"
        case .cloudMediaDisabled: return "安卓本地链路不可达，云端语音中继已关闭"
        }
    }
}
