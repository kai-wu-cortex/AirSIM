import XCTest
import CallKit
import SwiftUI
import UIKit
@testable import AirSIM

@MainActor
final class FixtureToneOutput: CallToneOutput {
    private(set) var isPlaying = false
    private(set) var plays = 0
    private(set) var sessionConfigurations: [Bool] = []
    func play(_ data: Data, looping: Bool, volume: Float, configureSession: Bool) throws {
        plays += 1
        isPlaying = true; sessionConfigurations.append(configureSession)
    }
    func stop(deactivateSession: Bool) { isPlaying = false }
}

@MainActor
final class OtherDeviceCallReminderTests: XCTestCase {
    override func setUp() {
        super.setUp()
        // The test host uses the simulator SMS fixture to avoid startup networking.
        // Let each routing test choose its own mode after that startup completes.
        var arguments = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
        arguments.removeValue(forKey: ConnectionModePreference.key)
        UserDefaults.standard.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
    }

    func testCallNotificationRemovalRunsOffMainAndClearsPendingFirst() async {
        let pending = expectation(description: "pending removed")
        let delivered = expectation(description: "delivered removed")
        let notifier = IncomingCallNotifier(removePending: { ids in
            XCTAssertFalse(Thread.isMainThread)
            XCTAssertEqual(ids, ["incoming"])
            pending.fulfill()
        }, removeDelivered: { ids in
            XCTAssertFalse(Thread.isMainThread)
            XCTAssertEqual(ids, ["incoming"])
            delivered.fulfill()
        })
        notifier.removeNotifications(["incoming"], includingPending: true)
        await fulfillment(of: [pending, delivered], timeout: 2, enforceOrder: true)
    }

    func testResolvedPushBindsLANSessionWithoutRemovingRealCallWaiting() throws {
        let old = ConnectionModePreference.selected(); ConnectionModePreference.set(.cloud)
        defer { ConnectionModePreference.set(old) }
        let controller = CallKitController(observesSystemCallbacks: false); controller.setEnabled(false)
        let model = AppModel(audioController: AudioSessionController(toneOutput: FixtureToneOutput()),
            deviceBackend: { _, _ in ReminderBackend() }, callKitController: controller)
        controller.setEnabled(false)
        defer { model.stop() }
        let push = IncomingVoIPCall(bluetoothCallID: "cloud-independent-id", uuid: UUID(), generation: 41, number: nil, agentID: "A")
        model.callKitDidReceiveIncoming(push)
        ConnectionModePreference.set(.vowlan)
        _ = model.receiveOwnedCallEvent(.init(agentID: "A", callID: "telecom-id", state: .ringing,
            transport: .vowlan, transportEpoch: 1, backendCallID: "lan-id"))
        let key = try XCTUnwrap(model.deviceCalls.key(agentID: "A", callID: "telecom-id"))
        XCTAssertEqual(model.otherDeviceCallReminders.map(\.key), [key])
        let api = AirSIMAPI(route: .vowlan(endpoint: try VoWLANEndpoint(host: "10.0.0.19", controlPort: 7592, pcmPort: 7593), credential: try VoWLANCredential(secret: Data(repeating: 3, count: 32))))
        let call = CallRecord(id: "lan-id", index: 0, direction: "incoming", state: "incoming", number: nil,
            startedAt: Date(), updatedAt: Date(), endedAt: nil, missed: false, androidID: "telecom-id")
        let status = CallStatus(active: call, history: [], polling: true, eventDriven: true, pollIntervalSeconds: 2, lastPollError: "", revision: 9)
        XCTAssertTrue(model.reconcileResolvedPushedCall(push, status: status, key: key, api: api))
        XCTAssertTrue(model.otherDeviceCallReminders.isEmpty)
        XCTAssertEqual(model.deviceCallRouter.route(for: key)?.systemUUID, push.uuid)
        XCTAssertEqual(model.callLifecycleSnapshot.callUUID, push.uuid)
        XCTAssertEqual(model.callLifecycleSnapshot.callID, push.callID)
        _ = model.receiveOwnedCallEvent(.init(agentID: "A", callID: "real-second-call", state: .ringing, transport: .vowlan, transportEpoch: 1))
        XCTAssertEqual(model.otherDeviceCallReminders.count, 1)
        XCTAssertEqual(model.otherDeviceCallReminders.first?.key.callID, "real-second-call")
        model.callKitCallDidEnd()
        XCTAssertFalse(model.reconcileResolvedPushedCall(push, status: status, key: key, api: api), "Late proof cannot revive an ending call")
    }

    func testCallKitDismissalStopsFallbackRingtoneImmediately() {
        let old = ConnectionModePreference.selected(); ConnectionModePreference.set(.vowlan)
        defer { ConnectionModePreference.set(old) }
        let controller = CallKitController(observesSystemCallbacks: false); controller.setEnabled(false)
        let output = FixtureToneOutput()
        let model = AppModel(audioController: AudioSessionController(toneOutput: output),
            deviceBackend: { _, _ in ReminderBackend() }, callKitController: controller)
        controller.setEnabled(false)
        defer { model.stop() }
        _ = model.receiveOwnedCallEvent(.init(agentID: "A", callID: "ring", state: .ringing, transport: .vowlan, transportEpoch: 1))
        XCTAssertTrue(output.isPlaying)
        model.callKitCallDidEnd()
        XCTAssertFalse(output.isPlaying)
        XCTAssertFalse(model.audio.hasCallTone)
    }

    func testOwnedConnectedTimeSurvivesEndAndDiskReload() async throws {
        let old = ConnectionModePreference.selected(); ConnectionModePreference.set(.vowlan)
        defer { ConnectionModePreference.set(old) }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = LocalHistoryStore(directoryURL: directory)
        let controller = CallKitController(observesSystemCallbacks: false); controller.setEnabled(false)
        let model = AppModel(audioController: AudioSessionController(toneOutput: FixtureToneOutput()),
            deviceBackend: { _, _ in ReminderBackend() }, callKitController: controller, historyStore: store)
        controller.setEnabled(false)
        defer { model.stop() }
        let event = DeviceCallEvent(agentID: "A", callID: "duration", state: .ringing, transport: .vowlan, transportEpoch: 1)
        _ = model.receiveOwnedCallEvent(event)
        let key = try XCTUnwrap(model.deviceCalls.key(agentID: "A", callID: "duration"))
        XCTAssertTrue(model.activateDeviceCall(key))
        _ = model.receiveOwnedCallEvent(.init(agentID: "A", callID: "duration", state: .active, transport: .vowlan, transportEpoch: 1))
        _ = model.receiveOwnedCallEvent(.init(agentID: "A", callID: "duration", state: .ended, transport: .vowlan, transportEpoch: 1))
        let saved = try XCTUnwrap(store.loadCallHistory().first)
        XCTAssertNotNil(saved.connectedAt)
        XCTAssertNotNil(saved.connectedDuration)
        XCTAssertFalse(saved.missed)
    }

    func testDialToneQuickTapHasAudibleMinimumWithoutDelayingLongPressRelease() {
        XCTAssertEqual(DialToneTiming.releaseDelay(held: 0.02), 0.14, accuracy: 0.001)
        XCTAssertEqual(DialToneTiming.releaseDelay(held: 1), 0)
    }

    func testRepeatedPushReportsExistingIdentityWithoutEndingCurrentSystemCall() async throws {
        let controller = CallKitController(observesSystemCallbacks: false)
        controller.setEnabled(true)
        defer { controller.setEnabled(false) }
        let call = IncomingVoIPCall(bluetoothCallID: "same-real-call", uuid: UUID(), generation: 1, number: nil, agentID: "A")
        let reported = expectation(description: "reported")
        controller.reportIncomingPush(call, systemReport: { _, _, done in done(nil) }) { _ in reported.fulfill() }
        await fulfillment(of: [reported], timeout: 2)
        var reports = 0, ends = 0
        controller.reportRequiredVoIPPush(call, systemReport: { uuid, _, done in XCTAssertEqual(uuid, call.uuid); reports += 1; done(nil) },
            systemEnd: { _ in ends += 1 }) { error in XCTAssertNil(error) }
        XCTAssertEqual(reports, 1)
        XCTAssertEqual(ends, 0)
        XCTAssertEqual(controller.currentSystemCallUUID, call.uuid)
    }

    func testSameUUIDDifferentPresentationAliasDoesNotEndSystemCall() async throws {
        let controller = CallKitController(observesSystemCallbacks: false)
        controller.setEnabled(true)
        defer { controller.setEnabled(false) }
        let uuid = UUID()
        let local = IncomingVoIPCall(bluetoothCallID: "local-presentation", uuid: uuid,
            generation: 1, number: "5550100", agentID: "A")
        let reported = expectation(description: "local report")
        controller.reportIncomingPush(local, systemReport: { _, _, done in done(nil) }) { _ in reported.fulfill() }
        await fulfillment(of: [reported], timeout: 2)
        var reports = 0, ends = 0
        for agent in ["A", "B"] {
            let push = IncomingVoIPCall(bluetoothCallID: "telecom-backend", uuid: uuid,
                generation: 1, number: "5550199", agentID: agent)
            controller.reportRequiredVoIPPush(push, systemReport: { reportedID, update, done in
                XCTAssertEqual(reportedID, uuid)
                if agent == "B" { XCTAssertNotEqual(update.remoteHandle?.value, "5550199") }
                reports += 1; done(nil)
            }, systemEnd: { _ in ends += 1 }) { error in XCTAssertNil(error) }
        }
        XCTAssertEqual(reports, 2)
        XCTAssertEqual(ends, 0)
        XCTAssertEqual(controller.currentIncomingPush?.agentID, "A")
        XCTAssertEqual(controller.currentIncomingPush?.callID, "local-presentation")
    }

    func testLateTerminalCannotReplaceAnotherWatchPresentation() {
        let coordinator = WatchCallCoordinator.shared
        let a = UUID(), b = UUID()
        coordinator.publish(callID: "A", callUUID: a, phase: .active, number: nil, callerName: nil)
        coordinator.publish(callID: "B", callUUID: b, phase: .incoming, number: nil, callerName: nil)
        coordinator.publish(callID: "A", callUUID: a, phase: .ended, number: nil, callerName: nil)
        XCTAssertEqual(coordinator.lastPayload?.callUUID, b)
        XCTAssertEqual(coordinator.lastPayload?.phase, .incoming)
        coordinator.publish(callID: "B", callUUID: b, phase: .ended, number: nil, callerName: nil)
        XCTAssertEqual(coordinator.lastPayload?.phase, .ended)
    }

    func testDistinctCallWaitingOnSameAndroidRemainsAvailable() {
        let old = ConnectionModePreference.selected(); ConnectionModePreference.set(.bluetooth)
        defer { ConnectionModePreference.set(old) }
        let controller = CallKitController(observesSystemCallbacks: false); controller.setEnabled(false)
        let model = AppModel(audioController: AudioSessionController(toneOutput: FixtureToneOutput()),
            deviceBackend: { _, _ in ReminderBackend() }, callKitController: controller)
        defer { model.stop() }
        for id in ["primary", "waiting"] {
            _ = model.receiveOwnedCallEvent(.init(agentID: "A", callID: id, state: .ringing,
                transport: .bluetooth, transportEpoch: 1))
        }
        XCTAssertEqual(model.otherDeviceCallReminders.count, 1)
    }
    func testSystemAnswerIsOwnedBeforeBackendAcknowledgesAndSurvivesLateRinging() async throws {
        let controller = CallKitController(observesSystemCallbacks: false)
        controller.setEnabled(true)
        let handler = PendingSystemAnswerHandler()
        controller.handler = handler
        let call = IncomingVoIPCall(bluetoothCallID: "answer-race", uuid: UUID(), generation: 1,
                                   number: nil, agentID: "A")
        let reported = expectation(description: "incoming reported")
        controller.reportIncomingPush(call, systemReport: { _, _, done in done(nil) }) { error in
            XCTAssertNil(error); reported.fulfill()
        }
        await fulfillment(of: [reported], timeout: 2)
        XCTAssertFalse(controller.currentCallIsAnswered)
        let answering = expectation(description: "backend answer pending")
        handler.onAnswer = { answering.fulfill() }
        let provider = CXProvider(configuration: CXProviderConfiguration())
        defer { provider.invalidate(); handler.release(); controller.setEnabled(false) }
        controller.provider(provider, perform: CXAnswerCallAction(call: call.uuid))
        await fulfillment(of: [answering], timeout: 2)
        XCTAssertTrue(controller.currentCallIsAnswered,
            "A fulfilled system answer owns this call before Android's HTTP reply")
        let ringing = CallRecord(id: call.callID, index: 0, direction: "incoming", state: "incoming",
            number: nil, startedAt: Date(), updatedAt: Date(), endedAt: nil, missed: false)
        controller.synchronize(call: ringing, previous: nil, callerName: nil)
        XCTAssertTrue(controller.currentCallIsAnswered, "A delayed ringing poll must not undo local answer ownership")
        let active = DeviceCallEvent(agentID: "A", callID: call.callID, state: .active,
                                    transport: .vowlan, transportEpoch: 1)
        XCTAssertNil(PushedCallTerminationPolicy.action(event: active, call: call, state: .ringing,
            answered: false, systemAnswered: controller.currentCallIsAnswered),
            "Our own Android active receipt must not be treated as answered elsewhere")
        controller.reportCurrentCallEnded(reason: .remoteEnded)
        XCTAssertFalse(controller.currentCallIsAnswered)
        let next = IncomingVoIPCall(bluetoothCallID: "next-call", uuid: UUID(), generation: 2, number: nil, agentID: "A")
        controller.reportIncomingPush(next, systemReport: { _, _, done in done(nil) }) { _ in }
        XCTAssertFalse(controller.currentCallIsAnswered, "The next call must not inherit the previous answer")
    }


    // Use the same controller for the active route and the synthetic report.
    // Keep unrelated simulator provider resets and ActivityKit IPC out of the
    // two-second PushKit completion deadline.
    private func pushDuringCallFixture() -> (AppModel, CallKitController) {
        let controller = CallKitController(observesSystemCallbacks: false)
        let model = AppModel(audioController: AudioSessionController(toneOutput: FixtureToneOutput()),
            deviceBackend: { _, _ in ReminderBackend() }, callKitController: controller,
            liveActivityController: LiveActivityController(store: MemoryActivityStore([])))
        return (model, controller)
    }

    func testRealCloudPushCannotBecomePrimaryWhenOwnedWatchHasNoPhoneUUID() async throws {
        let old = ConnectionModePreference.selected(); ConnectionModePreference.set(.automatic)
        defer { ConnectionModePreference.set(old) }
        let (model, controller) = pushDuringCallFixture()
        let a = try await model.deviceCallRouter.dial(agentID: "A", number: "fixture", mode: .bluetooth)
        controller.setEnabled(true)
        var reported = [UUID](), retired = [UUID]()
        let b = IncomingVoIPCall(bluetoothCallID: "cloud-B", uuid: UUID(), generation: 1, number: nil, agentID: "B")
        let completed = expectation(description: "genuine PushKit completion")
        controller.reportRequiredVoIPPush(b, systemReport: { uuid, _, done in reported.append(uuid); done(nil) },
            systemEnd: { retired.append($0) }) { _ in completed.fulfill() }
        await fulfillment(of: [completed], timeout: 2)
        XCTAssertEqual(reported, [b.uuid]); XCTAssertEqual(retired, [b.uuid])
        XCTAssertNil(controller.currentSystemCallUUID)
        XCTAssertEqual(model.deviceCalls.active, a.key)
        await model.hangup()
    }
    func testWatchPendingAdmissionBlocksPhoneDialAndAnswerUntilReleased() async throws {
        let model = AppModel(audioController: AudioSessionController(toneOutput: FixtureToneOutput()), deviceBackend: { _, _ in ReminderBackend() })
        let request = UUID()
        XCTAssertTrue(model.deviceCallContext.reserveAdmission(request))
        do { _ = try await model.deviceCallRouter.dial(agentID: "B", number: "fixture", mode: .bluetooth); XCTFail("pending Watch must block dial") }
        catch { XCTAssertEqual(error as? DeviceCallRoutingError, .busy) }
        _ = model.receiveOwnedCallEvent(.init(agentID: "B", callID: "b", state: .ringing, transport: .bluetooth, transportEpoch: 1))
        XCTAssertNil(model.remoteCall)
        let reminder = try XCTUnwrap(model.otherDeviceCallReminders.first)
        do { try await model.answerOtherDeviceCall(reminder.key); XCTFail("pending Watch must block answer") }
        catch { XCTAssertEqual(error as? DeviceCallRoutingError, .busy) }
        model.deviceCallContext.releaseAdmission(request)
        try await model.answerOtherDeviceCall(reminder.key)
        XCTAssertEqual(model.deviceCalls.active?.agentID, "B")
        await model.hangup()
    }
    func testOwnedOutgoingBindsScopedCallKitAndWatchActionIdentity() async throws {
        let old = ConnectionModePreference.selected(); ConnectionModePreference.set(.localDual)
        defer { ConnectionModePreference.set(old) }
        let controller = CallKitController(); controller.setEnabled(true)
        let backend = ReminderBackend()
        let model = AppModel(audioController: AudioSessionController(toneOutput: FixtureToneOutput()), deviceBackend: { _, _ in backend }, callKitController: controller)
        try await controller.startOutgoingCall(number: "123", systemStart: { _ in })
        let uuid = try XCTUnwrap(controller.currentSystemCallUUID)
        model.deviceCallRouter.systemUUID = { uuid }
        _ = try await model.deviceCallRouter.dial(agentID: "A", number: "fixture", mode: .vowlan)
        let id = try XCTUnwrap(model.remoteCall?.id)
        XCTAssertEqual(controller.watchCallUUID(for: id), uuid)
        XCTAssertTrue(controller.matchesCurrentCall(callID: id, uuid: uuid, agentID: "A"))
        XCTAssertFalse(controller.matchesCurrentCall(callID: id, uuid: uuid, agentID: "B"))
        await model.hangup()
    }
    func testEverySecondarySourceHasASelectableForegroundRow() async throws {
        let old = ConnectionModePreference.selected(); ConnectionModePreference.set(.bluetooth)
        defer { ConnectionModePreference.set(old) }
        let model = AppModel(audioController: AudioSessionController(toneOutput: FixtureToneOutput()), deviceBackend: { _, _ in ReminderBackend() })
        _ = try await model.deviceCallRouter.dial(agentID: "A", number: "fixture", mode: .bluetooth)
        for id in ["B", "C"] {
            _ = model.receiveOwnedCallEvent(.init(agentID: id, callID: "same", state: .ringing,
                transport: .bluetooth, transportEpoch: 1))
        }
        let reminder = try XCTUnwrap(model.otherDeviceCallReminders.first)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: OtherDeviceCallSheet(reminder: reminder).environmentObject(model))
        window.makeKeyAndVisible()
        defer { window.isHidden = true; previous?.makeKeyAndVisible() }
        try await Task.sleep(for: .milliseconds(300))
        func descendants(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap(descendants) }
        // SwiftUI exposes identifiers on virtual accessibility elements, not
        // necessarily UIKit views. Assert the real rendered source section.
        let list = try XCTUnwrap(descendants(window).compactMap { $0 as? UICollectionView }.first)
        XCTAssertEqual(list.numberOfItems(inSection: 0), 2)
        let c = try XCTUnwrap(model.otherDeviceCallReminders.first { $0.key.agentID == "C" })
        XCTAssertTrue(model.openOtherDeviceCallNotification(c.userInfo))
        XCTAssertEqual(model.focusedOtherDeviceCall?.key.agentID, "C")
        await model.hangup()
    }
    func testAndroidSideAnswerWithdrawsOnlyMatchingRingingPresentation() async throws {
        let old = ConnectionModePreference.selected(); ConnectionModePreference.set(.bluetooth)
        defer { ConnectionModePreference.set(old) }
        let backend = ReminderBackend()
        let model = AppModel(audioController: AudioSessionController(toneOutput: FixtureToneOutput()), deviceBackend: { _, _ in backend })
        _ = model.receiveOwnedCallEvent(.init(agentID: "A", callID: "same", state: .ringing,
            transport: .bluetooth, transportEpoch: 1))
        XCTAssertNotNil(model.remoteCall)
        _ = model.receiveOwnedCallEvent(.init(agentID: "A", callID: "same", state: .active,
            transport: .bluetooth, transportEpoch: 1))
        XCTAssertNil(model.remoteCall)
        XCTAssertNil(model.deviceCallContext.media.owner)
        XCTAssertTrue(backend.answered.isEmpty); XCTAssertTrue(backend.ended.isEmpty)
    }
    func testPrimaryWLANFallbackAlertsStopAtAnswerAndNeverAlertForB() async throws {
        let old = ConnectionModePreference.selected(); ConnectionModePreference.set(.vowlan)
        defer { ConnectionModePreference.set(old) }
        let controller = CallKitController()
        let model = AppModel(audioController: AudioSessionController(toneOutput: FixtureToneOutput()),
            deviceBackend: { _, _ in ReminderBackend() }, callKitController: controller)
        defer { model.stop() }
        // Exercise the in-app fallback, not the asynchronous simulator CallKit service.
        // An accepted/pending system report correctly suppresses duplicate tones.
        controller.setEnabled(false)
        _ = model.receiveOwnedCallEvent(.init(agentID: "A", callID: "a", state: .ringing,
            transport: .vowlan, transportEpoch: 1))
        XCTAssertTrue(model.audio.hasCallTone)
        _ = model.receiveOwnedCallEvent(.init(agentID: "B", callID: "b", state: .ringing,
            transport: .vowlan, transportEpoch: 1))
        XCTAssertEqual(model.incomingNotifier.currentCallID, model.remoteCall?.id)
        _ = model.receiveOwnedCallEvent(.init(agentID: "A", callID: "a", state: .active,
            transport: .vowlan, transportEpoch: 1))
        XCTAssertFalse(model.audio.hasCallTone)
        XCTAssertNil(model.incomingNotifier.currentCallID)
    }
    func testLocalDualPairingDefaultsToNoCloudConfiguration() {
        let old = ConnectionModePreference.selected()
        let signaling = CloudSignalingPreference.isEnabled()
        ConnectionModePreference.set(.localDual); CloudSignalingPreference.set(false)
        defer { ConnectionModePreference.set(old); CloudSignalingPreference.set(signaling) }
        XCTAssertTrue(SamsungPairingView.defaultLocalPairingOnly)
    }
    func testLegacySelectedWLANLossCannotEndAnOwnedOtherDeviceCall() async throws {
        let backend = ReminderBackend()
        let model = AppModel(audioController: AudioSessionController(toneOutput: FixtureToneOutput()), deviceBackend: { _, _ in backend })
        let route = try await model.deviceCallRouter.dial(agentID: "A", number: "fixture", mode: .vowlan)
        model.vowlan.onAvailabilityChange?(.unavailable("fixture B offline"))
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertNil(model.errorMessage)
        XCTAssertEqual(model.deviceCalls.active, route.key)
        XCTAssertTrue(backend.ended.isEmpty)
        await model.hangup()
    }
    func testReminderPersistenceKeepsOnlyValidatedIdentityFields() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: UUID().uuidString))
        let reminder = OtherDeviceCallReminder(key: .init(agentID: "B", callID: "call", generation: 1),
            deviceName: "B", number: nil, stillRinging: true)
        var payload = reminder.userInfo
        payload["untrusted_extra"] = "must not persist"
        OtherAndroidCallPresentationRequest.mark(payload, defaults: defaults)
        let stored = try XCTUnwrap(OtherAndroidCallPresentationRequest.consume(defaults: defaults))
        XCTAssertNil(stored["untrusted_extra"])
        XCTAssertEqual(OtherDeviceCallReminder.key(from: stored), reminder.key)
    }
    func testIdleDeviceSelectionAnswersOnlySelectedCallAndRenewsSystemUUID() async throws {
        let oldMode = ConnectionModePreference.selected()
        ConnectionModePreference.set(.bluetooth)
        defer { ConnectionModePreference.set(oldMode) }
        let a = ReminderBackend(), b = ReminderBackend()
        let model = AppModel(audioController: AudioSessionController(toneOutput: FixtureToneOutput()), deviceBackend: { id, _ in id == "A" ? a : b })
        _ = model.receiveOwnedCallEvent(.init(agentID: "A", callID: "same", state: .ringing,
            transport: .bluetooth, transportEpoch: 1))
        _ = model.receiveOwnedCallEvent(.init(agentID: "B", callID: "same", state: .ringing,
            transport: .bluetooth, transportEpoch: 1))
        let reminder = try XCTUnwrap(model.otherDeviceCallReminders.first)
        let oldUUID = try XCTUnwrap(model.deviceCallRouter.route(for: reminder.key)?.systemUUID)
        try await model.answerOtherDeviceCall(reminder.key)
        XCTAssertEqual(model.deviceCalls.active, reminder.key)
        XCTAssertEqual(model.deviceCallContext.media.owner, reminder.key)
        XCTAssertNotEqual(model.deviceCallRouter.route(for: reminder.key)?.systemUUID, oldUUID)
        XCTAssertEqual(b.answered, ["same"])
        XCTAssertTrue(a.answered.isEmpty); XCTAssertTrue(a.ended.isEmpty)
        await model.hangup()
        XCTAssertEqual(model.otherDeviceCallReminders.map(\.key.agentID), ["A"])
        let remaining = try XCTUnwrap(model.otherDeviceCallReminders.first)
        try await model.answerOtherDeviceCall(remaining.key)
        XCTAssertEqual(a.answered, ["same"])
        await model.hangup()
    }
    func testLateNativeIncomingReportFailureCannotResetReplacementUUID() async throws {
        let controller = CallKitController(observesSystemCallbacks: false)
        controller.setEnabled(true)
        let a = IncomingVoIPCall(bluetoothCallID: "A", uuid: UUID(), generation: 1, number: nil)
        let b = IncomingVoIPCall(bluetoothCallID: "B", uuid: UUID(), generation: 1, number: nil)
        var oldReply: ((Error?) -> Void)?
        controller.reportIncomingPush(b, systemReport: { _, _, done in oldReply = done }) { _ in }
        controller.withdrawLocalPresentation(uuid: b.uuid)
        var replacementCompletions = 0
        controller.reportIncomingPush(a, systemReport: { _, _, _ in }) { _ in replacementCompletions += 1 }
        oldReply?(NSError(domain: CXErrorDomainRequestTransaction,
            code: CXErrorCodeRequestTransactionError.Code.unentitled.rawValue))
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(controller.currentSystemCallUUID, a.uuid)
        XCTAssertEqual(replacementCompletions, 0)
    }
    func testAppHangupCapturesBackendBeforeRetiringPresentation() async throws {
        let backend = ReminderBackend()
        let model = AppModel(audioController: AudioSessionController(toneOutput: FixtureToneOutput()), deviceBackend: { _, _ in backend })
        _ = try await model.deviceCallRouter.dial(agentID: "A", number: "fixture", mode: .bluetooth)
        await model.hangup()
        XCTAssertEqual(backend.ended, ["fixture"])
        XCTAssertNil(model.deviceCalls.active)
        XCTAssertNil(model.inAppPresentedCall)
    }
    func testIslandHangupResolvesScopedPresentationID() async throws {
        let backend = ReminderBackend()
        let model = AppModel(audioController: AudioSessionController(toneOutput: FixtureToneOutput()), deviceBackend: { _, _ in backend })
        _ = try await model.deviceCallRouter.dial(agentID: "A", number: "fixture", mode: .bluetooth)
        let id = try XCTUnwrap(model.remoteCall?.id)
        await model.performVoBLELiveActivityAction(.hangup, callID: id)
        XCTAssertEqual(backend.ended, ["fixture"])
        XCTAssertNil(model.deviceCalls.active)
    }
    func testFailedOwnedDialRetiresConnectingPresentation() async {
        let backend = ReminderBackend(); backend.failDial = true
        let model = AppModel(audioController: AudioSessionController(toneOutput: FixtureToneOutput()), deviceBackend: { _, _ in backend })
        do { _ = try await model.deviceCallRouter.dial(agentID: "A", number: "fixture", mode: .bluetooth) }
        catch {}
        XCTAssertNil(model.deviceCalls.active)
        XCTAssertTrue(model.callLifecycleSnapshot.state.isTerminal)
        XCTAssertNil(model.remoteCall)
    }
    func testGenuinePushWhileLocalCallActiveStillReportsWithoutEndingA() async throws {
        let (model, controller) = pushDuringCallFixture()
        let a = try await model.deviceCallRouter.dial(agentID: "A", number: "fixture", mode: .bluetooth)
        controller.setEnabled(false)
        let call = IncomingVoIPCall(bluetoothCallID: "cloud-B", uuid: UUID(), generation: 1, number: nil, agentID: "B")
        var reports = [UUID](), retired = [UUID]()
        let completed = expectation(description: "PushKit completion")
        controller.reportRequiredVoIPPush(call, systemReport: { uuid, _, completion in
            reports.append(uuid); completion(nil)
        }, systemEnd: { retired.append($0) }) { _ in completed.fulfill() }
        await fulfillment(of: [completed], timeout: 2)
        XCTAssertEqual(reports, [call.uuid]); XCTAssertEqual(retired, [call.uuid])
        XCTAssertEqual(model.deviceCalls.active, a.key)
        XCTAssertEqual(model.deviceCallContext.media.owner, a.key)
        await model.hangup()
    }
    func testDuplicateRingingCreatesOneNotification() async {
        let key = DeviceCallKey(agentID: "B", callID: "shared", generation: 2)
        var posted = [String]()
        let controller = OtherDeviceCallReminderController(lookup: { candidate in
            candidate == key ? .init(key: key, deviceName: "B", number: nil, stillRinging: true) : nil
        }, notify: { reminder in posted.append(reminder.id) }, remove: { _ in })
        controller.consume([.remind(key), .remind(key)])
        await controller.waitForNotifications()
        controller.consume([.update(key)])
        await controller.waitForNotifications()
        XCTAssertEqual(controller.reminders.map(\.key), [key])
        XCTAssertEqual(posted.count, 1)
    }
    func testBEndedRemovesOnlyBReminder() async {
        let b = DeviceCallKey(agentID: "B", callID: "same", generation: 1)
        let c = DeviceCallKey(agentID: "C", callID: "same", generation: 2)
        var ringing: Set<DeviceCallKey> = [b, c]
        var removed = [String]()
        let controller = OtherDeviceCallReminderController(lookup: { key in
            ringing.contains(key) ? .init(key: key, deviceName: key.agentID, number: nil, stillRinging: true) : nil
        }, notify: { _ in }, remove: { removed.append($0) })
        controller.consume([.remind(b), .remind(c)])
        await controller.waitForNotifications()
        ringing.remove(b)
        controller.consume([.ended(b)])
        XCTAssertEqual(controller.reminders.map(\.key), [c])
        XCTAssertEqual(removed, [OtherDeviceCallReminder.notificationID(for: b)])
    }
    func testProductionNotificationTapRevalidatesSourceWithoutAutoAnswer() async throws {
        let model = AppModel(audioController: AudioSessionController(toneOutput: FixtureToneOutput()), deviceBackend: { _, _ in ReminderBackend() })
        _ = try await model.deviceCallRouter.dial(agentID: "A", number: "fixture", mode: .bluetooth)
        _ = model.receiveOwnedCallEvent(.init(agentID: "B", callID: "fixture", state: .ringing,
            transport: .bluetooth, transportEpoch: 1))
        let key = try XCTUnwrap(model.deviceCalls.key(agentID: "B", callID: "fixture"))
        let reminder = try XCTUnwrap(model.otherDeviceCallReminders.first)
        let active = model.deviceCalls.active
        XCTAssertTrue(model.openOtherDeviceCallNotification(reminder.userInfo))
        XCTAssertEqual(model.focusedOtherDeviceCall?.key, key)
        XCTAssertEqual(model.deviceCalls.active, active)
        _ = model.receiveOwnedCallEvent(.init(agentID: "B", callID: "fixture", state: .ended,
            transport: .bluetooth, transportEpoch: 1))
        XCTAssertFalse(model.openOtherDeviceCallNotification(reminder.userInfo))
        XCTAssertTrue(model.otherDeviceCallReminders.isEmpty)
        XCTAssertEqual(model.deviceCalls.active, active)
    }
    func testBReminderNeverReplacesACallOrActivityTimer() async throws {
        let model = AppModel(audioController: AudioSessionController(toneOutput: FixtureToneOutput()), deviceBackend: { _, _ in ReminderBackend() })
        _ = try await model.deviceCallRouter.dial(agentID: "A", number: "fixture", mode: .bluetooth)
        let snapshot = model.callLifecycleSnapshot, started = model.remoteCall?.startedAt
        _ = model.receiveOwnedCallEvent(.init(agentID: "B", callID: "fixture", state: .ringing,
            transport: .bluetooth, transportEpoch: 1))
        XCTAssertEqual(model.otherDeviceCallReminders.count, 1)
        XCTAssertEqual(model.callLifecycleSnapshot, snapshot)
        XCTAssertEqual(model.remoteCall?.startedAt, started)
    }
    func testAEndsRevalidatesBInsteadOfAutoAnswer() async throws {
        let model = AppModel(audioController: AudioSessionController(toneOutput: FixtureToneOutput()), deviceBackend: { _, _ in ReminderBackend() })
        let a = try await model.deviceCallRouter.dial(agentID: "A", number: "fixture", mode: .bluetooth)
        _ = model.receiveOwnedCallEvent(.init(agentID: "B", callID: "fixture", state: .ringing,
            transport: .bluetooth, transportEpoch: 1))
        try await model.callKitEnd(uuid: a.systemUUID)
        XCTAssertNil(model.deviceCalls.active)
        XCTAssertEqual(model.otherDeviceCallReminders.count, 1)
        XCTAssertEqual(model.deviceCalls.ringing.map(\.agentID), ["B"])
    }
    func testLocalDualStartsBothLocalTransportsWithoutCloudOrPushKit() throws {
        let mode = try XCTUnwrap(AirSIMConnectionMode(rawValue: "localDual"))
        let policy = ConnectionModeRuntimePolicy(mode: mode)
        XCTAssertTrue(policy.startsVoWLAN); XCTAssertTrue(policy.startsBluetooth)
        XCTAssertFalse(policy.startsCloud); XCTAssertTrue(policy.usesCallKit)
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        ConnectionModePreference.set(mode, defaults: defaults)
        XCTAssertFalse(CloudModePreference.isEnabled(defaults: defaults))
        XCTAssertEqual(ConnectionModePreference.selected(defaults: defaults), mode)
    }
    func testLocalDualRouteStaysInsideSelectedAgent() throws {
        let mode = try XCTUnwrap(AirSIMConnectionMode(rawValue: "localDual"))
        XCTAssertEqual(DialRouteSelector.preferred(mode: mode, vowlanReady: true, bluetoothReady: true, cloudReady: true), .vowlan)
        XCTAssertEqual(DialRouteSelector.preferred(mode: mode, vowlanReady: false, bluetoothReady: true, cloudReady: true), .bluetooth)
        XCTAssertNil(DialRouteSelector.preferred(mode: mode, vowlanReady: false, bluetoothReady: false, cloudReady: true))
    }
    func testLegacyFourModePreferencesKeepTheirMeaning() {
        for mode in [AirSIMConnectionMode.vowlan, .bluetooth, .cloud, .automatic] {
            let defaults = UserDefaults(suiteName: UUID().uuidString)!
            ConnectionModePreference.set(mode, defaults: defaults)
            XCTAssertEqual(ConnectionModePreference.selected(defaults: defaults), mode)
            XCTAssertEqual(ConnectionModeRuntimePolicy(mode: mode).startsCloud, mode == .cloud || mode == .automatic)
        }
    }
    func testPushedCallActiveEventOnlyWithdrawsUnansweredPresentation() {
        let call = IncomingVoIPCall(bluetoothCallID: "call-1", uuid: UUID(), generation: 2, number: nil, agentID: "A")
        let event = DeviceCallEvent(agentID: "A", callID: "call-1", state: .active,
            transport: .bluetooth, transportEpoch: 1, backendGeneration: 2)
        XCTAssertEqual(PushedCallTerminationPolicy.action(event: event, call: call, state: .ringing,
            answered: false, systemAnswered: false), .answeredElsewhere)
        XCTAssertNil(PushedCallTerminationPolicy.action(event: event, call: call, state: .ringing,
            answered: true, systemAnswered: false))
        XCTAssertNil(PushedCallTerminationPolicy.action(event: event, call: call, state: .ringing,
            answered: false, systemAnswered: true))
        XCTAssertNil(PushedCallTerminationPolicy.action(event: event, call: call, state: .active,
            answered: false, systemAnswered: false))
    }

    func testPushedCallTerminalRequiresDeviceAndBackendIdentity() {
        let call = IncomingVoIPCall(bluetoothCallID: "backend-1", uuid: UUID(), generation: 7, number: nil, agentID: "A")
        for state in [CallLifecycleState.ringing, .connecting, .active, .ending] {
            for terminal in [CallLifecycleState.ended, .failed] {
                let event = DeviceCallEvent(agentID: "A", callID: "canonical-1", state: terminal,
                    transport: .vowlan, transportEpoch: 3, backendCallID: "backend-1")
                XCTAssertEqual(PushedCallTerminationPolicy.action(event: event, call: call, state: state,
                    answered: true, systemAnswered: true), .ended)
            }
        }
        for event in [
            DeviceCallEvent(agentID: "B", callID: "backend-1", state: .ended, transport: .vowlan, transportEpoch: 1),
            DeviceCallEvent(agentID: "A", callID: "other", state: .ended, transport: .vowlan, transportEpoch: 1),
        ] {
            XCTAssertNil(PushedCallTerminationPolicy.action(event: event, call: call, state: .active,
                answered: true, systemAnswered: true))
        }
        let independentlyCountedBLE = DeviceCallEvent(agentID: "A", callID: "backend-1", state: .ended,
            transport: .bluetooth, transportEpoch: 3, backendGeneration: 11)
        XCTAssertEqual(PushedCallTerminationPolicy.action(event: independentlyCountedBLE, call: call,
            state: .active, answered: true, systemAnswered: true), .ended)
        let unscoped = IncomingVoIPCall(bluetoothCallID: "backend-1", uuid: UUID(), generation: 7, number: nil)
        XCTAssertNil(PushedCallTerminationPolicy.action(event: .init(agentID: "A", callID: "backend-1",
            state: .ended, transport: .vowlan, transportEpoch: 1), call: unscoped, state: .active,
            answered: true, systemAnswered: true))
    }

    func testColdCloudHandoffAdoptsOnlyTheSurvivingSystemUUID() async throws {
        let old = ConnectionModePreference.selected(); ConnectionModePreference.set(.cloud)
        defer { ConnectionModePreference.set(old); IPhoneCloudCallSession.shared.stop() }
        let controller = CallKitController(); controller.setEnabled(true)
        let retired = IncomingVoIPCall(bluetoothCallID: "cold-A", uuid: UUID(), generation: 7, number: nil, agentID: "A")
        let surviving = IncomingVoIPCall(bluetoothCallID: "cold-B", uuid: UUID(), generation: 8, number: nil, agentID: "A")
        for incoming in [retired, surviving] {
            let reported = expectation(description: "cold push reported before model")
            controller.reportIncomingPush(incoming, systemReport: { _, _, done in done(nil) }) { error in
                XCTAssertNil(error); reported.fulfill()
            }
            await fulfillment(of: [reported], timeout: 2)
            if incoming.uuid == retired.uuid { controller.reportCurrentCallEnded(reason: .remoteEnded) }
        }
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: path) }
        let model = AppModel(audioController: AudioSessionController(toneOutput: FixtureToneOutput()),
            callKitController: controller, historyStore: LocalHistoryStore(directoryURL: path))
        defer { model.stop() }
        XCTAssertEqual(model.callLifecycleSnapshot.state, .ringing)
        XCTAssertEqual(model.callLifecycleSnapshot.callUUID, surviving.uuid)
        XCTAssertEqual(model.callLifecycleSnapshot.callID, surviving.callID)
        XCTAssertEqual(model.callLifecycleSnapshot.generation, surviving.generation)
        model.callKitDidReceiveIncoming(retired)
        XCTAssertEqual(model.callLifecycleSnapshot.callUUID, surviving.uuid)
        _ = model.receiveOwnedCallEvent(.init(agentID: "A", callID: surviving.callID, state: .ended,
            transport: .vowlan, transportEpoch: 1))
        XCTAssertEqual(model.callLifecycleSnapshot.state, .ended)
        XCTAssertNil(controller.currentSystemCallUUID)
        let replacement = AppModel(audioController: AudioSessionController(toneOutput: FixtureToneOutput()),
            callKitController: controller, historyStore: LocalHistoryStore(directoryURL: path))
        defer { replacement.stop() }
        XCTAssertEqual(replacement.callLifecycleSnapshot.state, .idle)
        XCTAssertNil(replacement.remoteCall)
    }

    func testAndroidAnswerRetiresCloudRingingPageWithoutHangup() throws {
        let previous = ConnectionModePreference.selected()
        ConnectionModePreference.set(.automatic)
        defer {
            ConnectionModePreference.set(previous)
            IPhoneCloudCallSession.shared.stop()
        }
        let backend = ReminderBackend()
        let model = AppModel(audioController: AudioSessionController(toneOutput: FixtureToneOutput()),
            deviceBackend: { _, _ in backend })
        defer { model.stop() }
        let cloud = try IncomingVoIPCall(userInfo: [
            "event": "incoming_call", "call_id": "cloud-answer-1",
            "call_uuid": UUID().uuidString, "generation": 2,
            "number": "10086", "agent_id": "A",
        ])
        model.callKitDidReceiveIncoming(cloud)
        XCTAssertEqual(model.callLifecycleSnapshot.callID, "cloud-answer-1")
        XCTAssertEqual(model.callLifecycleSnapshot.state, .ringing)

        _ = model.receiveOwnedCallEvent(DeviceCallEvent(
            agentID: "A", callID: "cloud-answer-1", state: .active,
            transport: .bluetooth, transportEpoch: 1, backendGeneration: 2,
            number: "10086", direction: "incoming"))
        XCTAssertTrue(model.callLifecycleSnapshot.state.isTerminal)
        XCTAssertNil(model.remoteCall)
        XCTAssertTrue(backend.ended.isEmpty, "Android answer must not send a hangup")
        XCTAssertNil(model.callKit.currentSystemCallUUID)
    }
}

@MainActor
private final class ReminderBackend: DeviceCallBackend {
    let epoch: UInt64 = 1
    var ended = [String]()
    var failDial = false
    var answered = [String]()
    func dial(number: String, operationID: String, systemUUID: UUID) async throws -> DeviceBackendCall {
        if failDial { throw DeviceCallRoutingError.unavailable }
        return .init(callID: "fixture", backendID: "fixture", generation: nil)
    }
    func answer(callID: String, generation: UInt64?) async throws { answered.append(callID) }
    func end(callID: String, generation: UInt64?, reject: Bool) async throws { ended.append(callID) }
    func dtmf(_ digits: String, callID: String, generation: UInt64?) async throws {}
}

@MainActor
private final class FilteredIncomingHandler: CallKitActionHandling {
    var failures = [String]()
    var ends = 0
    var backendEnds = 0
    func callKitStart(number: String) async throws {}
    func callKitAnswer(origin: CallAnswerOrigin) async throws {}
    func callKitEnd() async throws { backendEnds += 1 }
    func callKitSetMuted(_ muted: Bool) async {}
    func callKitPlayDTMF(_ digits: String) async throws {}
    func callKitAudioSessionDidActivate() async {}
    func callKitAudioSessionDidDeactivate() {}
    func callKitProviderDidReset() async {}
    func callKitDidFail(_ message: String) { failures.append(message) }
    func callKitCallDidEnd() { ends += 1 }
}

@MainActor
final class CallKitIncomingFilterTests: XCTestCase {
    private func incoming(_ id: String = "filtered") -> IncomingVoIPCall {
        IncomingVoIPCall(bluetoothCallID: id, uuid: UUID(), generation: 1, number: "5550100", agentID: "A")
    }
    private func record(_ call: IncomingVoIPCall, ended: Bool = false) -> CallRecord {
        CallRecord(id: call.callID, index: 0, direction: "incoming", state: ended ? "ended" : "incoming",
            number: call.number, startedAt: Date(), updatedAt: Date(), endedAt: ended ? Date() : nil, missed: ended)
    }

    func testFocusAndBlockListRemainSilentWithoutEndingTheRemoteCall() async {
        for code in [CXErrorCodeIncomingCallError.Code.filteredByDoNotDisturb, .filteredByBlockList] {
            let controller = CallKitController(observesSystemCallbacks: false)
            let handler = FilteredIncomingHandler()
            controller.handler = handler; controller.setEnabled(true)
            defer { controller.setEnabled(false) }
            let call = incoming(), error = NSError(domain: CXErrorDomainIncomingCall, code: code.rawValue)
            var reports = 0
            let done = expectation(description: "filtered report completed")
            controller.reportIncomingPush(call, systemReport: { _, _, callback in
                reports += 1; callback(error)
            }) { result in
                XCTAssertEqual((result as NSError?)?.code, error.code); done.fulfill()
            }
            await fulfillment(of: [done], timeout: 2)
            XCTAssertTrue(handler.failures.isEmpty)
            XCTAssertEqual(handler.ends, 0); XCTAssertEqual(handler.backendEnds, 0)
            XCTAssertTrue(controller.isAvailable)
            XCTAssertFalse(controller.managesCurrentCall)
            XCTAssertTrue(controller.suppressesInAppIncomingRingtone)
            XCTAssertEqual(controller.currentSystemCallUUID, call.uuid)
            // A LAN/BLE poll of the same call cannot override the system decision.
            controller.synchronize(call: record(call), previous: nil, callerName: nil)
            XCTAssertEqual(reports, 1)
            XCTAssertTrue(controller.suppressesInAppIncomingRingtone)
            let repeated = expectation(description: "local repeat completes without re-report")
            controller.reportIncomingPush(call) { result in
                XCTAssertEqual((result as NSError?)?.code, error.code); repeated.fulfill()
            }
            await fulfillment(of: [repeated], timeout: 2)
            XCTAssertEqual(reports, 1)
        }
    }

    func testGenuineFailuresAndOtherDomainsStillSurfaceAnError() async {
        for error in [NSError(domain: CXErrorDomainIncomingCall, code: CXErrorCodeIncomingCallError.Code.unknown.rawValue),
                      NSError(domain: "transport-test", code: CXErrorCodeIncomingCallError.Code.filteredByDoNotDisturb.rawValue),
                      NSError(domain: CXErrorDomainIncomingCall, code: CXErrorCodeIncomingCallError.Code.unentitled.rawValue)] {
            let controller = CallKitController(observesSystemCallbacks: false)
            let handler = FilteredIncomingHandler()
            controller.handler = handler; controller.setEnabled(true)
            defer { controller.setEnabled(false) }
            let done = expectation(description: "real failure")
            controller.reportIncomingPush(incoming(), systemReport: { _, _, callback in callback(error) }) { result in
                XCTAssertNotNil(result); done.fulfill()
            }
            await fulfillment(of: [done], timeout: 2)
            XCTAssertEqual(handler.failures.count, 1)
            XCTAssertTrue(handler.failures[0].hasPrefix("系统来电界面启动失败："))
            XCTAssertFalse(controller.suppressesInAppIncomingRingtone)
        }
    }

    func testRealTerminalClearsFilterAndNextIncomingCallCanBeReported() async {
        let controller = CallKitController(observesSystemCallbacks: false)
        let handler = FilteredIncomingHandler()
        controller.handler = handler; controller.setEnabled(true)
        defer { controller.setEnabled(false) }
        let first = incoming()
        let filtered = expectation(description: "filtered")
        controller.reportIncomingPush(first, systemReport: { _, _, done in
            done(NSError(domain: CXErrorDomainIncomingCall, code: CXErrorCodeIncomingCallError.Code.filteredByDoNotDisturb.rawValue))
        }) { _ in filtered.fulfill() }
        await fulfillment(of: [filtered], timeout: 2)
        controller.synchronize(call: nil, previous: record(first, ended: true), callerName: nil)
        XCTAssertNil(controller.currentSystemCallUUID)
        XCTAssertFalse(controller.suppressesInAppIncomingRingtone)
        XCTAssertEqual(handler.ends, 1); XCTAssertEqual(handler.backendEnds, 0)
        controller.synchronize(call: record(first), previous: nil, callerName: nil)
        XCTAssertNil(controller.currentSystemCallUUID, "A late poll must not revive the ended call")
        let next = incoming("next"), reported = expectation(description: "next report")
        controller.reportIncomingPush(next, systemReport: { _, _, done in done(nil) }) { error in
            XCTAssertNil(error); reported.fulfill()
        }
        await fulfillment(of: [reported], timeout: 2)
        XCTAssertEqual(controller.currentSystemCallUUID, next.uuid)
        XCTAssertTrue(controller.managesCurrentCall)
        XCTAssertTrue(handler.failures.isEmpty)
    }

    func testLateFilteredCallbackCannotChangeAnotherCall() async {
        let controller = CallKitController(observesSystemCallbacks: false)
        let handler = FilteredIncomingHandler()
        controller.handler = handler; controller.setEnabled(true)
        defer { controller.setEnabled(false) }
        let old = incoming("old"), next = incoming("new")
        var staleCallback: ((Error?) -> Void)?, oldCompletions = 0
        controller.reportIncomingPush(old, systemReport: { _, _, done in staleCallback = done }) { _ in oldCompletions += 1 }
        controller.synchronize(call: nil, previous: record(old, ended: true), callerName: nil)
        XCTAssertEqual(oldCompletions, 1)
        let reported = expectation(description: "new call")
        controller.reportIncomingPush(next, systemReport: { _, _, done in
            staleCallback?(NSError(domain: CXErrorDomainIncomingCall, code: CXErrorCodeIncomingCallError.Code.filteredByDoNotDisturb.rawValue))
            done(nil)
        }) { error in XCTAssertNil(error); reported.fulfill() }
        await fulfillment(of: [reported], timeout: 2)
        XCTAssertEqual(controller.currentSystemCallUUID, next.uuid)
        XCTAssertTrue(controller.managesCurrentCall)
        XCTAssertTrue(handler.failures.isEmpty)
        XCTAssertEqual(oldCompletions, 1)
        XCTAssertEqual(handler.backendEnds, 0)
    }

    func testFilteredVoIPDeliveryStillReportsAndCompletesExactlyOnce() async {
        let keys = [CloudSignalingPreference.key, RelayEgressGate.persistenceKey]
        let saved = keys.map { UserDefaults.standard.object(forKey: $0) }
        UserDefaults.standard.set(true, forKey: keys[0]); UserDefaults.standard.set(false, forKey: keys[1])
        defer { for (key, value) in zip(keys, saved) { UserDefaults.standard.set(value, forKey: key) } }
        let controller = CallKitController(observesSystemCallbacks: false)
        let handler = FilteredIncomingHandler()
        controller.handler = handler; controller.setEnabled(true)
        defer { controller.setEnabled(false) }
        let call = incoming(), error = NSError(domain: CXErrorDomainIncomingCall,
            code: CXErrorCodeIncomingCallError.Code.filteredByDoNotDisturb.rawValue)
        let payload: [AnyHashable: Any] = ["event": "incoming_call", "call_id": call.callID,
            "call_uuid": call.uuid.uuidString, "agent_id": "A", "expires_at": Date().addingTimeInterval(60).timeIntervalSince1970]
        var reports = 0, ends = 0, completions = 0
        let completed = expectation(description: "push completed")
        controller.receiveVoIPPush(payload, systemReport: { _, _, done in
            reports += 1; done(error); done(error)
        }, systemEnd: { _ in ends += 1 }, completion: { completions += 1; completed.fulfill() })
        XCTAssertEqual(reports, 1, "PushKit must report before returning even in Focus")
        await fulfillment(of: [completed], timeout: 2)
        let repeatDone = expectation(description: "repeat push completed")
        controller.receiveVoIPPush(payload, systemReport: { _, _, done in reports += 1; done(error) },
            systemEnd: { _ in ends += 1 }, completion: { completions += 1; repeatDone.fulfill() })
        await fulfillment(of: [repeatDone], timeout: 2)
        XCTAssertEqual(reports, 2); XCTAssertEqual(completions, 2); XCTAssertEqual(ends, 0)
        XCTAssertTrue(handler.failures.isEmpty)
        XCTAssertTrue(controller.suppressesInAppIncomingRingtone)
    }

    func testFilteredOwnedCallKeepsMissedHistoryWithoutAlertToneOrHangup() async throws {
        // Exercise AppModel's separate report-completion error path and actual
        // history persistence, with only CallKit and the remote device mocked.
        var arguments = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
        let originalArguments = arguments
        arguments.removeValue(forKey: ConnectionModePreference.key)
        UserDefaults.standard.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
        let oldMode = ConnectionModePreference.selected()
        defer {
            ConnectionModePreference.set(oldMode)
            UserDefaults.standard.setVolatileDomain(originalArguments, forName: UserDefaults.argumentDomain)
        }
        for mode in [AirSIMConnectionMode.vowlan, .bluetooth] {
            ConnectionModePreference.set(mode)
            let transport: CallTransport = mode == .bluetooth ? .bluetooth : .vowlan
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: directory) }
            let store = LocalHistoryStore(directoryURL: directory), output = FixtureToneOutput(), backend = ReminderBackend()
            var reports = 0
            let controller = CallKitController(observesSystemCallbacks: false, incomingCallReporter: { _, _, done in
                reports += 1
                done(NSError(domain: CXErrorDomainIncomingCall, code: CXErrorCodeIncomingCallError.Code.filteredByDoNotDisturb.rawValue))
            })
            let model = AppModel(audioController: AudioSessionController(toneOutput: output),
                deviceBackend: { _, _ in backend }, callKitController: controller, historyStore: store)
            controller.setEnabled(true)
            defer { model.stop(); controller.setEnabled(false) }
            let event = DeviceCallEvent(agentID: "A", callID: "focus-history", state: .ringing,
                transport: transport, transportEpoch: 1, number: "5550100", direction: "incoming")
            _ = model.receiveOwnedCallEvent(event)
            let uuid = try XCTUnwrap(controller.currentSystemCallUUID)
            let callID = try XCTUnwrap(model.remoteCall?.id)
            let done = expectation(description: "model filter completion")
            controller.reportIncomingPush(IncomingVoIPCall(bluetoothCallID: callID, uuid: uuid,
                generation: 1, number: "5550100", agentID: "A")) { error in
                    XCTAssertNotNil(error); done.fulfill()
                }
            await fulfillment(of: [done], timeout: 2)
            _ = model.receiveOwnedCallEvent(event)
            XCTAssertNil(model.errorMessage)
            XCTAssertFalse(output.isPlaying); XCTAssertEqual(output.plays, 0)
            XCTAssertTrue(controller.suppressesInAppIncomingRingtone)
            XCTAssertEqual(reports, 1)
            XCTAssertTrue(store.loadCallHistory().isEmpty, "Filtering is not a remote hangup")
            let ended = DeviceCallEvent(agentID: "A", callID: "focus-history", state: .ended,
                transport: transport, transportEpoch: 1, number: "5550100", direction: "incoming")
            _ = model.receiveOwnedCallEvent(ended)
            _ = model.receiveOwnedCallEvent(ended)
            let history = store.loadCallHistory()
            XCTAssertEqual(history.count, 1)
            XCTAssertEqual(history.first?.missed, true)
            XCTAssertNil(history.first?.connectedAt)
            XCTAssertEqual(history.first?.sourceAgentID, "A")
            XCTAssertNil(controller.currentSystemCallUUID)
            XCTAssertNil(model.remoteCall)
            XCTAssertTrue(backend.ended.isEmpty); XCTAssertTrue(backend.answered.isEmpty)
        }
    }
}

@MainActor
private final class PendingSystemAnswerHandler: CallKitActionHandling {
    var onAnswer: (() -> Void)?
    private var continuation: CheckedContinuation<Void, Never>?
    func release() { continuation?.resume(); continuation = nil }
    func callKitStart(number: String) async throws {}
    func callKitAnswer(origin: CallAnswerOrigin) async throws {
        await withCheckedContinuation { continuation = $0; onAnswer?() }
    }
    func callKitEnd() async throws {}
    func callKitSetMuted(_ muted: Bool) async {}
    func callKitPlayDTMF(_ digits: String) async throws {}
    func callKitAudioSessionDidActivate() async {}
    func callKitAudioSessionDidDeactivate() {}
    func callKitProviderDidReset() async {}
    func callKitDidFail(_ message: String) {}
}

@MainActor
final class PushKitDeliveryRegressionTests: XCTestCase {
    private func payload(uuid: UUID = UUID()) -> [AnyHashable: Any] {
        ["event": "incoming_call", "call_id": "push-fixture", "call_uuid": uuid.uuidString,
         "agent_id": "test-agent", "expires_at": Date().addingTimeInterval(60).timeIntervalSince1970]
    }

    func testInvalidAndExpiredPushesReportBeforeReturnThenCompleteExactlyOnce() {
        let controller = CallKitController(observesSystemCallbacks: false)
        controller.setEnabled(false)
        var expired = payload(); expired["expires_at"] = 1
        var badUUID = payload(); badUUID["call_uuid"] = "bad"
        var missingID = payload(); missingID.removeValue(forKey: "call_id")
        var badVirtual = payload(); badVirtual["virtual_call"] = true
        for value in [[:], expired, badUUID, missingID, badVirtual, ["event": "sms"]] {
            var events = [String](), callback: ((Error?) -> Void)?, reportID: UUID?
            let accepted = controller.receiveVoIPPush(value, systemReport: { uuid, _, done in
                events.append("report"); reportID = uuid; callback = done
            }, systemEnd: { uuid in
                XCTAssertEqual(uuid, reportID); events.append("end")
            }, completion: { events.append("completion") })
            XCTAssertNil(accepted)
            XCTAssertEqual(events, ["report"], "Mandatory report must occur before delegate returns")
            XCTAssertNotEqual(reportID?.uuidString, value["call_uuid"] as? String)
            callback?(nil); callback?(nil)
            XCTAssertEqual(events, ["report", "end", "completion"])
            XCTAssertNil(controller.currentSystemCallUUID)
        }
    }

    func testRejectedReportFailureCompletesWithoutEndingAnyCall() {
        let controller = CallKitController(observesSystemCallbacks: false)
        var reports = 0, ends = 0, completions = 0
        controller.receiveVoIPPush([:], systemReport: { _, _, done in
            reports += 1
            let error = NSError(domain: CXErrorDomainIncomingCall, code: 3)
            done(error); done(error)
        }, systemEnd: { _ in ends += 1 }, completion: { completions += 1 })
        XCTAssertEqual(reports, 1); XCTAssertEqual(ends, 0); XCTAssertEqual(completions, 1)
    }

    func testExpiredCollidingPushCannotEndOrReplaceExistingCall() async {
        let controller = CallKitController(observesSystemCallbacks: false)
        controller.setEnabled(true)
        defer { controller.setEnabled(false) }
        let existing = IncomingVoIPCall(bluetoothCallID: "owned", uuid: UUID(), generation: 1,
                                        number: "5550100", agentID: "A")
        let initial = expectation(description: "initial")
        controller.reportIncomingPush(existing, systemReport: { _, _, done in done(nil) }) { _ in initial.fulfill() }
        await fulfillment(of: [initial], timeout: 2)
        var expired = payload(uuid: existing.uuid); expired["expires_at"] = 1
        var callback: ((Error?) -> Void)?, ended = [UUID](), temporary: UUID?
        controller.receiveVoIPPush(expired, systemReport: { uuid, _, done in
            temporary = uuid; callback = done
        }, systemEnd: { ended.append($0) }, completion: {})
        XCTAssertEqual(controller.currentSystemCallUUID, existing.uuid)
        callback?(nil)
        XCTAssertNotEqual(temporary, existing.uuid)
        XCTAssertEqual(ended, temporary.map { [$0] } ?? [])
        XCTAssertEqual(controller.currentIncomingPush?.callID, "owned")
        XCTAssertEqual(controller.currentIncomingPush?.agentID, "A")
    }

    func testValidPushReportsSynchronouslyAndDuplicateNeverEndsCurrentCall() async {
        let keys = [CloudSignalingPreference.key, RelayEgressGate.persistenceKey]
        let saved = keys.map { UserDefaults.standard.object(forKey: $0) }
        UserDefaults.standard.set(true, forKey: keys[0])
        UserDefaults.standard.set(false, forKey: keys[1])
        defer { for (key, value) in zip(keys, saved) { UserDefaults.standard.set(value, forKey: key) } }
        let controller = CallKitController(observesSystemCallbacks: false)
        controller.setEnabled(true)
        defer { controller.setEnabled(false) }
        let value = payload(), uuid = UUID(uuidString: value["call_uuid"] as! String)!
        var reports = [UUID](), ends = [UUID]()
        let first = expectation(description: "first completion")
        controller.receiveVoIPPush(value, systemReport: { id, _, done in reports.append(id); done(nil) },
            systemEnd: { ends.append($0) }, completion: { first.fulfill() })
        XCTAssertEqual(reports, [uuid])
        await fulfillment(of: [first], timeout: 2)
        var completions = 0
        controller.receiveVoIPPush(value, systemReport: { id, _, done in
            reports.append(id); done(NSError(domain: CXErrorDomainIncomingCall, code: 2))
        }, systemEnd: { ends.append($0) }, completion: { completions += 1 })
        XCTAssertEqual(reports, [uuid, uuid]); XCTAssertTrue(ends.isEmpty)
        XCTAssertEqual(completions, 1); XCTAssertEqual(controller.currentSystemCallUUID, uuid)
    }

    func testCloudDisabledOrPureLocalStillReportsAndRetiresLateValidPush() async {
        let keys = [CloudSignalingPreference.key, RelayEgressGate.persistenceKey]
        let saved = keys.map { UserDefaults.standard.object(forKey: $0) }
        defer { for (key, value) in zip(keys, saved) { UserDefaults.standard.set(value, forKey: key) } }
        for pureLocal in [false, true] {
            UserDefaults.standard.set(pureLocal, forKey: keys[0])
            UserDefaults.standard.set(pureLocal, forKey: keys[1])
            XCTAssertFalse(CloudSignalingPreference.isEnabled())
            let controller = CallKitController(observesSystemCallbacks: false)
            controller.setEnabled(true)
            defer { controller.setEnabled(false) }
            let value = payload()
            var reports = [UUID](), ends = [UUID]()
            let done = expectation(description: "completion")
            controller.receiveVoIPPush(value, systemReport: { id, _, cb in reports.append(id); cb(nil) },
                systemEnd: { ends.append($0) }, completion: { done.fulfill() })
            XCTAssertEqual(reports.count, 1)
            await fulfillment(of: [done], timeout: 2)
            XCTAssertEqual(ends, reports); XCTAssertNil(controller.currentSystemCallUUID)
        }
    }

    func testPendingReportCompletionSurvivesCallResetAndLateCallback() async {
        let controller = CallKitController(observesSystemCallbacks: false)
        controller.setEnabled(true)
        var reportCallback: ((Error?) -> Void)?, completions = 0
        let call = IncomingVoIPCall(bluetoothCallID: "pending", uuid: UUID(), generation: 1, number: nil, agentID: "A")
        controller.reportIncomingPush(call, systemReport: { _, _, cb in reportCallback = cb }) { _ in completions += 1 }
        controller.setEnabled(false)
        XCTAssertEqual(completions, 1)
        reportCallback?(nil)
        await Task.yield()
        XCTAssertEqual(completions, 1)
        XCTAssertNil(controller.currentSystemCallUUID)
    }
}

@MainActor
final class CallKitHistoryTests: XCTestCase {
    private func makeStore() -> LocalHistoryStore {
        LocalHistoryStore(directoryURL: FileManager.default.temporaryDirectory
            .appendingPathComponent("CallKitHistoryTests-\(UUID().uuidString)"))
    }

    func testColdIncomingCallPersistsWithoutAppModel() async throws {
        let store = makeStore()
        let controller = CallKitController(observesSystemCallbacks: false, historyStore: store)
        controller.setEnabled(true)
        let incoming = IncomingVoIPCall(bluetoothCallID: "incoming-a", uuid: UUID(), generation: 1,
            number: "2025550100", agentID: "A")
        let reported = expectation(description: "system incoming reported")
        controller.reportIncomingPush(incoming, systemReport: { _, _, completion in completion(nil) }) { _ in reported.fulfill() }
        await fulfillment(of: [reported], timeout: 2)
        controller.reportCurrentCallEnded(reason: .unanswered)
        let history = store.loadCallHistory()
        XCTAssertEqual(history.count, 1, "CallKit-only cold launch must not depend on AppModel or a later LAN poll")
        let saved = try XCTUnwrap(history.first)
        XCTAssertEqual(saved.number, "2025550100")
        XCTAssertEqual(saved.sourceAgentID, "A")
        XCTAssertEqual(saved.direction, "incoming")
        XCTAssertTrue(saved.missed)
        XCTAssertNotNil(saved.endedAt)
        controller.reportCurrentCallEnded(reason: .unanswered)
        XCTAssertEqual(store.loadCallHistory().count, 1)
    }

    func testOutgoingSystemCallPersistsConnectedEvidence() async throws {
        let store = makeStore()
        let controller = CallKitController(observesSystemCallbacks: false, historyStore: store)
        controller.setEnabled(true)
        let uuid = UUID()
        try await controller.startOutgoingCall(number: "2025550101", intentID: uuid, systemStart: { _ in })
        let start = Date().addingTimeInterval(-30), connected = Date().addingTimeInterval(-20)
        var record = CallRecord(id: "telecom-outgoing", index: 0, direction: "outgoing", state: "active",
            number: "2025550101", startedAt: start, updatedAt: connected, endedAt: nil, missed: false)
        record.connectedAt = connected; record.slotIndex = 1; record.sourceAgentID = "B"
        controller.synchronizeOwnedCall(record, uuid: uuid, agentID: "B")
        controller.reportCurrentCallEnded(reason: .remoteEnded)
        let history = store.loadCallHistory()
        XCTAssertEqual(history.count, 1)
        let saved = try XCTUnwrap(history.first)
        XCTAssertEqual(saved.direction, "outgoing")
        XCTAssertEqual(saved.sourceAgentID, "B")
        XCTAssertEqual(saved.slotIndex, 1)
        XCTAssertEqual(try XCTUnwrap(saved.connectedAt).timeIntervalSince1970, connected.timeIntervalSince1970, accuracy: 1)
        XCTAssertFalse(saved.missed)
        XCTAssertGreaterThan(saved.connectedDuration ?? 0, 19)
    }
}


@MainActor
final class CallKitHistoryReconciliationTests: XCTestCase {
    private func store(_ directory: URL? = nil) -> LocalHistoryStore {
        LocalHistoryStore(directoryURL: directory ?? FileManager.default.temporaryDirectory
            .appendingPathComponent("CallKitHistoryReconciliation-\(UUID().uuidString)"))
    }

    private func incoming(agent: String = "A", id: String = "incoming", slot: Int = 1) throws -> IncomingVoIPCall {
        try IncomingVoIPCall(userInfo: ["event": "incoming_call", "call_id": id,
            "call_uuid": UUID().uuidString, "agent_id": agent, "number": "2025550100", "slot_index": slot])
    }

    private func report(_ incoming: IncomingVoIPCall, to controller: CallKitController) async {
        controller.setEnabled(true)
        let done = expectation(description: "reported")
        controller.reportIncomingPush(incoming, systemReport: { _, _, callback in callback(nil) }) { _ in done.fulfill() }
        await fulfillment(of: [done], timeout: 2)
    }

    func testCloudIncomingActivePreservesSIMAndConnectedTime() async throws {
        let history = store(), call = try incoming()
        let controller = CallKitController(observesSystemCallbacks: false, historyStore: history)
        await report(call, to: controller)
        let connected = Date().addingTimeInterval(-12)
        controller.observeCloudHistory(call, state: .active, at: connected)
        controller.reportCurrentCallEnded(reason: .remoteEnded)
        let saved = try XCTUnwrap(history.loadCallHistory().first)
        XCTAssertEqual(try XCTUnwrap(saved.connectedAt).timeIntervalSince1970, connected.timeIntervalSince1970, accuracy: 1)
        XCTAssertEqual(saved.slotIndex, 1)
        XCTAssertFalse(saved.missed)
        XCTAssertGreaterThan(saved.connectedDuration ?? 0, 11)
    }

    func testCloudOutgoingDifferentUUIDAndLateOldEventsCannotRewriteNextCall() async throws {
        let history = store()
        let controller = CallKitController(observesSystemCallbacks: false, historyStore: history)
        controller.setEnabled(true)
        let systemUUID = UUID()
        let cloud = try IncomingVoIPCall(outgoingCallID: "outgoing-command", uuid: UUID(), number: "2025550101",
            secret: String(repeating: "x", count: 32), mediaURL: URL(string: "wss://example.invalid/media")!, agentID: "B")
        try await controller.startOutgoingCall(number: "2025550101", intentID: systemUUID, systemStart: { _ in })
        controller.bindCloudHistory(cloud, systemUUID: systemUUID, slotIndex: 0)
        let connected = Date().addingTimeInterval(-3)
        controller.observeCloudHistory(cloud, state: .active, at: connected)
        controller.reportCurrentCallEnded(reason: .remoteEnded)
        let nextUUID = UUID()
        try await controller.startOutgoingCall(number: "2025550102", intentID: nextUUID, systemStart: { _ in })
        controller.bindCloudHistory(cloud, systemUUID: systemUUID)
        controller.observeCloudHistory(cloud, state: .active, at: Date())
        controller.reportCurrentCallEnded(reason: .failed)
        let records = history.loadCallHistory()
        XCTAssertEqual(records.count, 2)
        let first = try XCTUnwrap(records.first { $0.number == "2025550101" })
        XCTAssertEqual(first.direction, "outgoing")
        XCTAssertEqual(first.sourceAgentID, "B"); XCTAssertEqual(first.slotIndex, 0)
        XCTAssertEqual(try XCTUnwrap(first.connectedAt).timeIntervalSince1970, connected.timeIntervalSince1970, accuracy: 1)
        let next = try XCTUnwrap(records.first { $0.number == "2025550102" })
        XCTAssertNil(next.connectedAt); XCTAssertNil(next.sourceAgentID)
    }

    func testSystemAnswerAndHangupWithoutActiveDoesNotInventConnectedDuration() async throws {
        let history = store(), call = try incoming()
        let controller = CallKitController(observesSystemCallbacks: false, historyStore: history)
        let handler = FilteredIncomingHandler()
        controller.handler = handler
        await report(call, to: controller)
        let provider = CXProvider(configuration: CXProviderConfiguration())
        let answer = CXAnswerCallAction(call: call.uuid)
        controller.provider(provider, perform: answer)
        for _ in 0..<40 where !controller.currentCallIsAnswered { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertTrue(controller.currentCallIsAnswered)
        let end = CXEndCallAction(call: call.uuid)
        controller.provider(provider, perform: end)
        for _ in 0..<40 where history.loadCallHistory().isEmpty { try await Task.sleep(nanoseconds: 10_000_000) }
        let saved = try XCTUnwrap(history.loadCallHistory().first)
        XCTAssertFalse(saved.missed)
        XCTAssertNil(saved.connectedAt); XCTAssertNil(saved.connectedDuration)
        XCTAssertEqual(handler.backendEnds, 1)
        controller.provider(provider, perform: CXEndCallAction(call: call.uuid))
        await Task.yield()
        XCTAssertEqual(history.loadCallHistory().count, 1)
    }

    func testNativeProviderStartWithoutAppDialStillCreatesHistory() async throws {
        let history = store()
        let controller = CallKitController(observesSystemCallbacks: false, historyStore: history)
        let handler = FilteredIncomingHandler()
        controller.handler = handler; controller.setEnabled(true)
        let uuid = UUID(), provider = CXProvider(configuration: CXProviderConfiguration())
        let start = CXStartCallAction(call: uuid, handle: CXHandle(type: .phoneNumber, value: "2025550103"))
        controller.provider(provider, perform: start)
        for _ in 0..<40 where controller.currentSystemCallUUID == nil { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(controller.currentSystemCallUUID, uuid)
        controller.reportCurrentCallEnded(reason: .remoteEnded)
        let saved = try XCTUnwrap(history.loadCallHistory().first)
        XCTAssertEqual(saved.number, "2025550103"); XCTAssertEqual(saved.direction, "outgoing")
        XCTAssertFalse(saved.missed)
    }

    func testSeparateWritersAndAuthoritativeHistoryKeepOneScopedCall() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let foreground = store(directory), background = store(directory)
        let date = Date()
        var fallback = CallRecord(id: "backend", index: 0, direction: "incoming", state: "ended", number: "2025550100",
            startedAt: date.addingTimeInterval(-20), updatedAt: date, endedAt: date, missed: false,
            connectedAt: date.addingTimeInterval(-10), historyEstimated: true, slotIndex: 1)
        _ = background.ingestCallHistory([fallback.scopedHistory(to: "A")])
        var verified = CallRecord(id: "backend", index: 1, direction: "incoming", state: "ended", number: "2025550100",
            startedAt: date.addingTimeInterval(-25), updatedAt: date.addingTimeInterval(-1), endedAt: date,
            missed: true, androidID: "telecom")
        _ = foreground.ingestCallHistory([verified.scopedHistory(to: "A"), verified.scopedHistory(to: "B")])
        fallback = CallRecord(id: "backend", index: 0, direction: "incoming", state: "ended", number: "2025550100",
            startedAt: date, updatedAt: date.addingTimeInterval(1), endedAt: date, missed: true, historyEstimated: true)
        _ = background.ingestCallHistory([fallback.scopedHistory(to: "A")])
        let records = foreground.loadCallHistory()
        XCTAssertEqual(records.count, 2, "The same backend ID on another device must remain separate")
        verified = try XCTUnwrap(records.first { $0.sourceAgentID == "A" })
        XCTAssertEqual(verified.androidID, "telecom")
        XCTAssertNotEqual(verified.historyEstimated, true)
        XCTAssertEqual(verified.slotIndex, 1)
        XCTAssertNotNil(verified.connectedAt); XCTAssertFalse(verified.missed)
    }

    func testUnreadableHistoryIsNotOverwrittenByNewCall() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let history = store(directory), file = directory.appendingPathComponent("call-history.json")
        let corrupt = Data("incomplete history".utf8)
        try corrupt.write(to: file)
        let date = Date()
        let record = CallRecord(id: "new", index: 0, direction: "outgoing", state: "ended", number: nil,
            startedAt: date, updatedAt: date, endedAt: date, missed: false)
        XCTAssertNil(history.ingestCallHistory([record]))
        XCTAssertEqual(try Data(contentsOf: file), corrupt)
    }

    func testWithdrawalDoesNotWriteEndedHistoryForStillRingingCall() async throws {
        let history = store(), call = try incoming()
        let controller = CallKitController(observesSystemCallbacks: false, historyStore: history)
        await report(call, to: controller)
        controller.withdrawLocalPresentation(uuid: call.uuid)
        XCTAssertTrue(history.loadCallHistory().isEmpty)
    }

    func testAppModelRefreshesAfterBackgroundHistoryWrite() async throws {
        let history = store(), call = try incoming()
        let controller = CallKitController(observesSystemCallbacks: false, historyStore: history)
        let model = AppModel(audioController: AudioSessionController(toneOutput: FixtureToneOutput()),
            deviceBackend: { _, _ in ReminderBackend() }, callKitController: controller, historyStore: history)
        defer { model.stop() }
        // Emulate the cold-launch handler owning callbacks while the list already exists.
        let handler = FilteredIncomingHandler()
        controller.handler = handler
        await report(call, to: controller)
        controller.reportCurrentCallEnded(reason: .unanswered)
        for _ in 0..<40 where model.callHistory.isEmpty { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(model.callHistory.count, 1)
        XCTAssertEqual(model.callHistory.first?.sourceAgentID, "A")
        XCTAssertEqual(model.callHistory.first?.missed, true)
    }

    func testSeenMissedCallDoesNotBecomeUnreadAfterCanonicalIdentityArrives() throws {
        let history = store(), date = Date()
        var record = CallRecord(id: "backend", index: 0, direction: "incoming", state: "ended", number: nil,
            startedAt: date, updatedAt: date, endedAt: date, missed: true, historyEstimated: true)
        let original = try XCTUnwrap(history.ingestCallHistory([record.scopedHistory(to: "A")]))
        XCTAssertEqual(history.unseenMissedCallIDs(in: original).count, 1)
        XCTAssertTrue(history.markMissedCallsSeen(original))
        record.androidID = "telecom"; record.historyEstimated = false
        let merged = try XCTUnwrap(history.ingestCallHistory([record.scopedHistory(to: "A")]))
        XCTAssertEqual(merged.count, 1)
        XCTAssertTrue(history.unseenMissedCallIDs(in: merged).isEmpty)
    }

    func testDeletingVisibleSelectionKeepsNewBackgroundCall() throws {
        let history = store(), date = Date()
        let old = CallRecord(id: "old", index: 0, direction: "incoming", state: "ended", number: nil,
            startedAt: date, updatedAt: date, endedAt: date, missed: true)
        let new = CallRecord(id: "new", index: 0, direction: "outgoing", state: "ended", number: nil,
            startedAt: date, updatedAt: date, endedAt: date, missed: false)
        _ = history.ingestCallHistory([old])
        let selected = Set(history.loadCallHistory().map(\.id))
        _ = history.ingestCallHistory([new])
        XCTAssertEqual(history.deleteCallHistory(ids: selected)?.map(\.id), ["new"])
    }

    func testVirtualDashboardCallIsNotSavedAsCellularHistory() async throws {
        let history = store()
        let call = try IncomingVoIPCall(userInfo: ["event": "incoming_call", "call_id": "virtual",
            "call_uuid": UUID().uuidString, "virtual_call": true, "tts_text": "Test"])
        let controller = CallKitController(observesSystemCallbacks: false, historyStore: history)
        await report(call, to: controller)
        controller.reportCurrentCallEnded(reason: .remoteEnded)
        XCTAssertTrue(history.loadCallHistory().isEmpty)
    }

}
