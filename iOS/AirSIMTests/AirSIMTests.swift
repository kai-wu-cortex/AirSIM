import CryptoKit
import CallKit
import CoreBluetooth
import AVFoundation
import XCTest
import Contacts
import Network
import os
import SwiftUI
import WidgetKit
import Intents
@testable import AirSIM

final class SystemCallingIntentTests: XCTestCase {
    private func person(_ value: String, type: INPersonHandleType = .phoneNumber) -> INPerson {
        INPerson(personHandle: INPersonHandle(value: value, type: type), nameComponents: nil,
                 displayName: "Test contact", image: nil, contactIdentifier: "contact-with-many-numbers",
                 customIdentifier: "do-not-dial-this-id")
    }

    private func intent(_ contacts: [INPerson]? = nil, record: INCallRecord? = nil,
                        capability: INCallCapability = .audioCall,
                        destination: INCallDestinationType = .normal) -> INStartCallIntent {
        INStartCallIntent(callRecordFilter: nil, callRecordToCallBack: record, audioRoute: .unknown,
                          destinationType: destination, contacts: contacts, callCapability: capability)
    }

    func testSystemContactUsesSelectedHandleAndPreservesCountryCode() throws {
        let call = intent([person("+1 (202) 555-0101")])
        let activity = CallingActivityFixture(activityType: SystemCallingIntent.startCallActivity)
        activity.testInteraction = INInteraction(intent: call, response: nil)
        XCTAssertEqual(try SystemCallingIntent.number(from: activity), "+12025550101")
    }

    func testLegacyRecentsAudioIntentIsAccepted() throws {
        let call = INStartAudioCallIntent(destinationType: .normal, contacts: [person("202 555 0102")])
        let activity = CallingActivityFixture(activityType: SystemCallingIntent.startAudioCallActivity)
        activity.testInteraction = INInteraction(intent: call, response: nil)
        XCTAssertEqual(try SystemCallingIntent.number(from: activity), "2025550102")
    }

    func testGenericNumericHandleFromCallKitIsAcceptedWithoutAddingCountryCode() throws {
        XCTAssertEqual(try SystemCallingIntent.number(from:
            intent([person("010-5555-0101", type: .unknown)], capability: .unknown)), "01055550101")
    }

    func testCallRecordParticipantsSupportSystemCallback() throws {
        let record = INCallRecord(__identifier: "history-id", dateCreated: Date(),
                                  callRecordType: .missed, callCapability: .audioCall,
                                  callDuration: nil, unseen: true, participants: [person("2025550101")],
                                  numberOfCalls: 1, isCallerIdBlocked: false)
        XCTAssertEqual(try SystemCallingIntent.number(from: intent(record: record, destination: .callBack)), "2025550101")
        // A selected phone label takes precedence over any attached old record.
        XCTAssertEqual(try SystemCallingIntent.number(from:
            intent([person("2025550102")], record: record)), "2025550102")
    }

    func testMissingNumberNeverFallsBackToIdentifierOrOldDialPad() {
        let record = INCallRecord(identifier: "2025550199", callRecordType: .missed, callCapability: .audioCall)
        XCTAssertThrowsError(try SystemCallingIntent.number(from: intent(record: record)))
        XCTAssertThrowsError(try SystemCallingIntent.number(from: intent([])))
        XCTAssertThrowsError(try SystemCallingIntent.number(from: intent([person("")])))
    }

    func testAmbiguousAndInvalidSelectedContactsDoNotFallBackToRecord() {
        let record = INCallRecord(__identifier: "history-id", dateCreated: Date(),
                                  callRecordType: .missed, callCapability: .audioCall,
                                  callDuration: nil, unseen: true, participants: [person("2025550101")],
                                  numberOfCalls: 1, isCallerIdBlocked: false)
        XCTAssertThrowsError(try SystemCallingIntent.number(from:
            intent([person("2025550101"), person("2025550102")], record: record)))
        XCTAssertThrowsError(try SystemCallingIntent.number(from:
            intent([person("unknown")], record: record)))
        XCTAssertThrowsError(try SystemCallingIntent.number(from:
            intent([person("2025550101", type: .emailAddress)])))
    }

    func testAnonymousCallRecordWithoutNumberCannotBeRedialed() {
        let record = INCallRecord(__identifier: "history-id", dateCreated: Date(),
                                  callRecordType: .missed, callCapability: .audioCall,
                                  callDuration: nil, unseen: true, participants: nil,
                                  numberOfCalls: 1, isCallerIdBlocked: true)
        XCTAssertThrowsError(try SystemCallingIntent.number(from: intent(record: record, destination: .callBack)))
    }

    func testUnsupportedVideoAndSpecialDestinationsAreRejected() {
        XCTAssertThrowsError(try SystemCallingIntent.number(from: intent([person("2025550101")], capability: .videoCall)))
        for destination: INCallDestinationType in [.emergency, .voicemail] {
            XCTAssertThrowsError(try SystemCallingIntent.number(from: intent([person("2025550101")], destination: destination)))
        }
        XCTAssertThrowsError(try SystemCallingIntent.number(from: INSendMessageIntent()))
    }

    func testUnrelatedOrIncompleteActivitiesAreRejected() {
        let activity = CallingActivityFixture(activityType: NSUserActivityTypeBrowsingWeb)
        activity.testInteraction = INInteraction(intent: intent([person("2025550101")]), response: nil)
        XCTAssertThrowsError(try SystemCallingIntent.number(from: activity))
        XCTAssertThrowsError(try SystemCallingIntent.number(from:
            NSUserActivity(activityType: SystemCallingIntent.startCallActivity)))
    }

    func testPhoneFormattingIsRemovedWithoutDroppingDialInstructions() {
        XCTAssertEqual(SystemCallingIntent.normalizedNumber("+1\u{00a0}(202)\u{202f}555.0101"), "+12025550101")
        XCTAssertEqual(SystemCallingIntent.normalizedNumber("10010"), "10010")
        XCTAssertEqual(SystemCallingIntent.normalizedNumber("*123#"), "*123#")
        for value in ["", " ", "+", "12+3", "sip:2025550101@example.com", "2025550101;123",
                      "2025550101,123", "2025550101 ext 12", "2025550101\nATD123", String(repeating: "1", count: 83)] {
            XCTAssertNil(SystemCallingIntent.normalizedNumber(value), value)
        }
    }

    func testDefaultCallingURLAndMessagingRoutesRemainDistinct() throws {
        let url = try XCTUnwrap(URL(string: "tel:%2B1%20(202)%20555-0101"))
        guard case .call(let value) = SystemCommunicationURL.destination(for: url) else {
            return XCTFail("Default calling URL must reach the call handoff")
        }
        XCTAssertEqual(SystemCallingIntent.normalizedNumber(value), "+12025550101")
        XCTAssertEqual(SystemCommunicationURL.destination(for: URL(string: "im:2025550101")!), .message("2025550101"))
    }

    func testHostRegistersBothSystemCallingActivities() {
        let types = Bundle.main.object(forInfoDictionaryKey: "NSUserActivityTypes") as? [String] ?? []
        XCTAssertTrue(types.contains(SystemCallingIntent.startCallActivity))
        XCTAssertTrue(types.contains(SystemCallingIntent.startAudioCallActivity))
        XCTAssertFalse(types.contains("INStartVideoCallIntent"))
    }

    @MainActor
    func testResolvedSystemNumberUsesExistingCallKitTransactionAndRejectsSecondCall() async throws {
        let number = try SystemCallingIntent.number(from: intent([person("+1 (202) 555-0101")]))
        let controller = CallKitController(observesSystemCallbacks: false)
        controller.setEnabled(true)
        var submittedNumbers: [String] = []
        try await controller.startOutgoingCall(number: number, systemStart: { action in
            submittedNumbers.append(action.handle.value)
            XCTAssertEqual(action.handle.type, .phoneNumber)
        })
        do {
            try await controller.startOutgoingCall(number: "2025550102", systemStart: { action in
                submittedNumbers.append(action.handle.value)
            })
            XCTFail("A second handoff must not replace the pending call")
        } catch CallKitBridgeError.callInProgress {
            // Expected: the existing transaction guard owns the call.
        }
        XCTAssertEqual(submittedNumbers, ["+12025550101"])
    }
}

private final class CallingActivityFixture: NSUserActivity {
    var testInteraction: INInteraction?
    override var interaction: INInteraction? { testInteraction }
}

final class PhoneNavigationPolicyTests: XCTestCase {
    func testMessageSearchMatchesContactNumberAndOlderBody() {
        let contents = ["旧消息：会议改到周五", "最新消息：收到"]
        XCTAssertTrue(SMSConversationSearch.matches("周五", sender: "138-0013-8000", contactName: "小王", contents: contents))
        XCTAssertTrue(SMSConversationSearch.matches("小王", sender: "138-0013-8000", contactName: "小王", contents: contents))
        XCTAssertTrue(SMSConversationSearch.matches("13800138000", sender: "+86 138-0013-8000", contactName: nil, contents: []))
        XCTAssertTrue(SMSConversationSearch.matches("１３８００１３８０００", sender: "138-0013-8000", contactName: nil, contents: []))
        XCTAssertTrue(SMSConversationSearch.matches("  \n ", sender: "", contactName: nil, contents: []))
        XCTAssertTrue(SMSConversationSearch.contains("Résumé ABC", query: "resume abc"))
        XCTAssertFalse(SMSConversationSearch.matches("code138", sender: "13800138000", contactName: nil, contents: contents))
        XCTAssertFalse(SMSConversationSearch.matches("不存在", sender: "13800138000", contactName: nil, contents: contents))
        XCTAssertFalse(SMSConversationSearch.contains("正文", query: " "))
    }


}

@MainActor
final class LiveActivityReconciliationTests: XCTestCase {
    private typealias State = AirSIMCallActivityAttributes.ContentState

    func testShortcutVisibilityUsesSettingsPreferenceAndDoesNotEndCall() async throws {
        let defaults = UserDefaults.standard
        let key = LiveActivityVisibilityPreference.key
        let timestampKey = LiveActivityVisibilityPreference.lastShortcutRenewalKey
        let lastRenewal = defaults.object(forKey: timestampKey)
        let previous = defaults.object(forKey: key)
        defer {
            defaults.set(previous, forKey: key)
            defaults.set(lastRenewal, forKey: timestampKey)
        }
        let store = MemoryActivityStore([])
        store.available = false // No foreground creation during the shortcut.
        let controller = LiveActivityController(store: store)
        let model = AppModel(audioController: AudioSessionController(toneOutput: FixtureToneOutput()),
            callKitController: CallKitController(observesSystemCallbacks: false),
            liveActivityController: controller)
        defer { model.stop() }
        model.callKit.setEnabled(false)
        let call = IncomingVoIPCall(bluetoothCallID: "shortcut-call", uuid: UUID(), generation: 1,
            number: nil, agentID: "shortcut-phone")
        model.callKitDidReceiveIncoming(call)
        let selection = AndroidAgentBindingPreference.selected()
        let lifecycle = model.callLifecycleSnapshot
        try await controller.setVisibilityFromShortcut(true)
        XCTAssertTrue(LiveActivityVisibilityPreference.isEnabled())
        XCTAssertFalse(store.values.isEmpty)
        try await controller.setVisibilityFromShortcut(false)
        XCTAssertFalse(LiveActivityVisibilityPreference.isEnabled())
        XCTAssertTrue(store.values.isEmpty, "Shortcut must await activity termination")
        await publish(controller, online: true)
        XCTAssertTrue(store.values.isEmpty, "Polling must not recreate a disabled island")
        XCTAssertEqual(model.callLifecycleSnapshot.callUUID, lifecycle.callUUID)
        XCTAssertEqual(model.callLifecycleSnapshot.state, lifecycle.state)
        XCTAssertEqual(AndroidAgentBindingPreference.selected(), selection)
        try await controller.setVisibilityFromShortcut(true)
        XCTAssertTrue(LiveActivityVisibilityPreference.isEnabled())
        XCTAssertEqual(store.values.count, 1)
    }

    func testAgentSelectionWaitsForQueuedActivityWriteBeforeIntentCompletes() async throws {
        let store = MemoryActivityStore([])
        let controller = LiveActivityController(store: store)
        await publish(controller, online: true)
        let oldStarted = expectation(description: "previous activity write suspended")
        var resume: CheckedContinuation<Void, Never>?
        store.beforeUpdate = {
            await withCheckedContinuation { resume = $0; oldStarted.fulfill() }
        }
        let old = Task { await self.publish(controller, online: false) }
        await fulfillment(of: [oldStarted], timeout: 2)
        let previousHandler = LiveActivityActionBridge.agentSelectionHandler
        defer { LiveActivityActionBridge.agentSelectionHandler = previousHandler }
        let agent = AndroidAgentPresentation(id: "selected-B", deviceName: "Phone B", phoneNumber: nil,
            agentKind: nil, cloudOnline: false, vowlanOnline: false, bluetoothOnline: true, isCurrent: true)
        let requested = expectation(description: "selection submitted")
        LiveActivityActionBridge.agentSelectionHandler = { _ in
            requested.fulfill()
            await controller.update(call: nil, callerName: nil, moduleOnline: true, radio: nil,
                agent: .init(agent: agent, pairedAgentCount: 1, agents: [agent]), appIsActive: false, force: true)
            return true
        }
        var completed = false
        let selection = Task {
            let result = await LiveActivityActionBridge.selectAgent(agent.id)
            completed = true
            return result
        }
        await fulfillment(of: [requested], timeout: 2)
        await Task.yield()
        XCTAssertFalse(completed, "The background intent must stay alive until the selected device reaches ActivityKit")
        store.beforeUpdate = nil
        resume?.resume()
        await old.value
        let result = await selection.value
        XCTAssertTrue(result)
        XCTAssertEqual(store.values.first?.state.agents?.first(where: \.isCurrent)?.id, agent.id)
        XCTAssertEqual(store.maximumConcurrentWrites, 1)
    }

    func testIslandSelectionRevealsSavedDeviceInsteadOfShowingFirstPageFallback() async throws {
        let defaults = UserDefaults.standard
        let keys = ["airsim.paired-android-devices.v1", "airsim.sms-pairing-revision.v1"]
        let saved = keys.map { defaults.object(forKey: $0) }
        let mode = ConnectionModePreference.selected()
        let binding = AndroidAgentBindingPreference.selected()
        let cloudTarget = CloudAgentTargetStore.last()
        let previousHandler = LiveActivityActionBridge.agentSelectionHandler
        defer {
            for (key, value) in zip(keys, saved) { defaults.set(value, forKey: key) }
            ConnectionModePreference.set(mode)
            AndroidAgentBindingPreference.set(binding)
            if let cloudTarget { CloudAgentTargetStore.remember(cloudTarget) }
            else { CloudAgentTargetStore.forget() }
            LiveActivityActionBridge.agentSelectionHandler = previousHandler
        }
        ConnectionModePreference.set(.cloud)
        defaults.removeObject(forKey: keys[0])
        let ids = (0..<8).map { "island-\($0)-\(UUID().uuidString)" }
        for (index, id) in ids.enumerated() {
            PairedAndroidDeviceStore.remember(.init(id: id, deviceName: "Phone \(index)", agentKind: nil), defaults: defaults)
        }
        let store = MemoryActivityStore([.init(id: "existing", state: state(false), isRunning: true)])
        let controller = LiveActivityController(store: store)
        let model = AppModel(audioController: AudioSessionController(toneOutput: FixtureToneOutput()),
            callKitController: CallKitController(observesSystemCallbacks: false),
            liveActivityController: controller, pairedDeviceDefaults: defaults)
        defer { model.stop() }
        XCTAssertEqual(Set(model.pairedAndroidAgents.map(\.id)), Set(ids))
        let result = await LiveActivityActionBridge.selectAgent(ids[7])
        XCTAssertTrue(result)
        XCTAssertEqual(AndroidAgentBindingPreference.selected(), ids[7])
        XCTAssertEqual(store.values.first?.state.agents?.first(where: \.isCurrent)?.id, ids[7],
                       "A selected saved/offline device must not silently display another device as current")
        XCTAssertEqual(store.values.first?.state.agentDeviceName, "Phone 7")
        XCTAssertEqual(store.values.first?.state.agentPage, 1, "Keep the chosen device visible on its page")
        XCTAssertEqual(store.values.first?.state.phase, .offline, "Selection must not invent connectivity")

        let paged = await model.performLiveActivityAction(.switchAgent, callID: "")
        XCTAssertTrue(paged)
        await model.refreshLiveActivityIdle()
        XCTAssertEqual(store.values.first?.state.agentPage, 0, "Explicit paging must release selection focus")
        XCTAssertEqual(AndroidAgentBindingPreference.selected(), ids[7], "Paging does not change the phone")
        XCTAssertEqual(store.values.first?.state.agentDeviceName, "Phone 7")

        model.bindAndroidAgent(ids[2])
        await model.refreshLiveActivityIdle()
        XCTAssertEqual(store.values.first?.state.agents?.first(where: \.isCurrent)?.id, ids[2])

        model.callKit.setEnabled(false)
        let call = IncomingVoIPCall(bluetoothCallID: "island-call", uuid: UUID(), generation: 1,
                                   number: nil, agentID: ids[2])
        model.callKitDidReceiveIncoming(call)
        XCTAssertTrue(model.callLifecycleSnapshot.state.representsCall)
        _ = await LiveActivityActionBridge.selectAgent(ids[7])
        _ = await model.performLiveActivityAction(.switchAgent, callID: "")
        XCTAssertEqual(AndroidAgentBindingPreference.selected(), ids[2], "An incoming call still blocks device switching")
        XCTAssertEqual(model.callLifecycleSnapshot.callUUID, call.uuid)
        XCTAssertEqual(store.values.first?.state.agentPage, 0)
    }

    func testSelectionFocusFollowsReorderingAndAdaptiveCapacityWithOwnSignals() {
        let now = Date()
        let agents = (0..<8).map { i in
            AndroidAgentPresentation(id: "device-\(i)", deviceName: "Phone \(i)", phoneNumber: "202555010\(i)",
                agentKind: nil, cloudOnline: false, vowlanOnline: true, bluetoothOnline: false, isCurrent: i == 0)
        }
        let chosen = agents[7]
        let signals = Dictionary(uniqueKeysWithValues: agents.enumerated().map { i, agent in
            (agent.id, [SIMSignalSummary(id: 0, title: "SIM 1",
                signal: .init(level: i == 7 ? 2 : 4, observedAtMS: now.timeIntervalSince1970 * 1000))])
        })
        for showNumbers in [false, true] {
            for order in [agents, [chosen] + agents.dropLast()] {
                let snapshot = LiveActivityAgentSnapshot(agent: chosen, pairedAgentCount: agents.count,
                    agents: order, page: 0, revealingAgentID: chosen.id, signals: signals, showNumbers: showNumbers)
                XCTAssertEqual(snapshot.pageSize, showNumbers ? 4 : 6)
                XCTAssertEqual(snapshot.page, order.first?.id == chosen.id ? 0 : 1)
                XCTAssertEqual(snapshot.agents.filter(\.isCurrent).map(\.id), [chosen.id])
                let content = LiveActivityStateBuilder.make(call: nil, callerName: nil, moduleOnline: true,
                    radio: nil, agent: snapshot, idleStartedAt: now)
                XCTAssertEqual(content.compactCurrentSIMSignals(at: now).map { $0.signal?.level }, [2],
                               "The compact island must follow the selected phone, not the first row")
            }
        }
        let removed = LiveActivityAgentSnapshot(agent: agents[0], pairedAgentCount: 7,
            agents: Array(agents.dropLast()), page: 1, revealingAgentID: chosen.id, showNumbers: false)
        XCTAssertEqual(removed.page, 1, "A removed selection falls back to a valid requested page")
    }

    func testRapidSelectionsCoalesceToLatestDeviceBeforeReturning() async {
        let store = MemoryActivityStore([]), started = expectation(description: "previous write suspended")
        let controller = LiveActivityController(store: store)
        await publish(controller, online: true)
        var resume: CheckedContinuation<Void, Never>?
        store.beforeUpdate = { await withCheckedContinuation { resume = $0; started.fulfill() } }
        let old = Task { await self.publish(controller, online: false) }
        await fulfillment(of: [started], timeout: 2)
        var completed: [String] = []
        var pending: [Task<Void, Never>] = []
        for id in ["B", "C"] {
            let submitted = expectation(description: "selected \(id)")
            pending.append(Task {
                let agent = AndroidAgentPresentation(id: id, deviceName: id, phoneNumber: nil,
                    agentKind: nil, cloudOnline: true, vowlanOnline: false, bluetoothOnline: false, isCurrent: true)
                submitted.fulfill()
                await controller.update(call: nil, callerName: nil, moduleOnline: false, radio: nil,
                    agent: .init(agent: agent, pairedAgentCount: 1, agents: [agent]), appIsActive: false, force: true)
                completed.append(id)
            })
            await fulfillment(of: [submitted], timeout: 2)
        }
        XCTAssertTrue(completed.isEmpty)
        store.beforeUpdate = nil
        resume?.resume()
        await old.value
        for task in pending { await task.value }
        XCTAssertEqual(Set(completed), ["B", "C"])
        XCTAssertEqual(store.values.first?.state.agents?.first(where: \.isCurrent)?.id, "C")
        XCTAssertEqual(store.maximumConcurrentWrites, 1)
    }

    private func state(_ online: Bool) -> State {
        LiveActivityStateBuilder.make(call: nil, callerName: nil, moduleOnline: online,
            radio: nil, idleStartedAt: Date(timeIntervalSince1970: 0))
    }

    private func publish(_ controller: LiveActivityController, online: Bool, foreground: Bool = true) async {
        await controller.update(call: nil, callerName: nil, moduleOnline: online, radio: nil,
                                appIsActive: foreground)
    }

    func testNumberToggleRepublishesExistingActivityWithoutDeviceChange() async throws {
        let defaults = LiveActivitySIMNumberPreference.defaults
        let key = LiveActivitySIMNumberPreference.key
        let original = defaults.object(forKey: key)
        let privacyKey = LiveActivityNumberPrivacyPreference.key
        let originalPrivacy = defaults.object(forKey: privacyKey)
        defaults.set(true, forKey: privacyKey)
        defer {
            if let original { defaults.set(original, forKey: key) }
            else { defaults.removeObject(forKey: key) }
            if let originalPrivacy { defaults.set(originalPrivacy, forKey: privacyKey) }
            else { defaults.removeObject(forKey: privacyKey) }
        }
        let device = AndroidAgentPresentation(id: "phone", deviceName: "Phone", phoneNumber: "13800000000",
            agentKind: nil, cloudOnline: false, vowlanOnline: true, bluetoothOnline: true, isCurrent: true)
        let snapshot = LiveActivityAgentSnapshot(agent: device, pairedAgentCount: 1, agents: [device],
            signals: [device.id: [.init(id: 0, title: "SIM 1", signal: nil, phoneNumber: device.phoneNumber)]])
        let store = MemoryActivityStore([])
        let controller = LiveActivityController(store: store)
        for enabled in [false, true, false] {
            defaults.set(enabled, forKey: key)
            await controller.update(call: nil, callerName: nil, moduleOnline: true, radio: nil,
                                    agent: snapshot, appIsActive: true)
            let published = try XCTUnwrap(store.values.first?.state)
            XCTAssertEqual(published.simNumbersVisible, enabled)
            let display = published.resolvingSIMVisibility(fallbackNumbers: !enabled, fallbackSignals: true)
            XCTAssertEqual(display.agents?.first?.simSignals?.first?.phoneNumber,
                           enabled ? "•••• 0000" : nil)
            XCTAssertEqual(store.created, 1, "A preference change updates the existing island")
        }
        defaults.set(true, forKey: key)
        for privacy in [true, false, true] {
            defaults.set(privacy, forKey: privacyKey)
            await controller.update(call: nil, callerName: nil, moduleOnline: true, radio: nil,
                                    agent: snapshot, appIsActive: true)
            let published = try XCTUnwrap(store.values.first?.state)
            XCTAssertEqual(published.simNumberPrivacyEnabled, privacy)
            XCTAssertEqual(published.agents?.first?.simSignals?.first?.phoneNumber,
                           privacy ? "•••• 0000" : device.phoneNumber)
            XCTAssertEqual(store.created, 1)
        }
    }

    func testRestartReconcilesDuplicateAndEndedCards() async {
        let store = MemoryActivityStore([
            .init(id: "a", state: state(false), isRunning: true),
            .init(id: "b", state: state(true), isRunning: true),
            .init(id: "c", state: state(false), isRunning: false)])
        let controller = LiveActivityController(store: store)
        await publish(controller, online: true)
        XCTAssertEqual(store.values.map(\.id), ["a"])
        XCTAssertEqual(store.values.first?.state.phase, .standby)
        XCTAssertEqual(Set(store.ended), ["b", "c"])
        XCTAssertEqual(store.created, 0)
    }

    func testRemoteContentOverwriteIsRepairedWithoutChangingLocalSnapshot() async {
        let store = MemoryActivityStore([])
        let controller = LiveActivityController(store: store)
        await publish(controller, online: true)
        let id = store.values[0].id
        store.values = [.init(id: id, state: state(false), isRunning: true)]
        await publish(controller, online: true)
        XCTAssertEqual(store.values.first?.state.phase, .standby)
        XCTAssertEqual(store.created, 1)
    }

    func testEndedCachedHandleIsReplacedOnlyInForeground() async {
        let store = MemoryActivityStore([])
        let controller = LiveActivityController(store: store)
        await publish(controller, online: true)
        let oldID = store.values[0].id
        store.values = [.init(id: oldID, state: state(false), isRunning: false)]
        await publish(controller, online: true, foreground: false)
        XCTAssertTrue(store.values.isEmpty)
        XCTAssertEqual(store.created, 1)
        await publish(controller, online: true)
        XCTAssertEqual(store.created, 2)
        XCTAssertNotEqual(store.values.first?.id, oldID)
        XCTAssertEqual(store.values.first?.state.phase, .standby,
                       "Activity expiry must not turn an online device into an offline snapshot")
    }

    func testExpiredCardRestoresCurrentCallInsteadOfEndingIt() async {
        let store = MemoryActivityStore([])
        let controller = LiveActivityController(store: store)
        let now = Date()
        let call = CallRecord(id: "overnight-call", index: 0, direction: "incoming",
            state: "active", number: nil, startedAt: now, updatedAt: now, endedAt: nil, missed: false)
        await controller.update(call: call, callerName: nil, moduleOnline: true,
                                radio: nil, appIsActive: true)
        let original = store.values[0]
        store.values = [.init(id: original.id, state: original.state, isRunning: false)]
        await controller.update(call: call, callerName: nil, moduleOnline: true,
                                radio: nil, appIsActive: false)
        XCTAssertTrue(store.values.isEmpty, "Background expiry does not require recreating a card to keep a call alive")
        await controller.update(call: call, callerName: nil, moduleOnline: true,
                                radio: nil, appIsActive: true)
        XCTAssertEqual(store.values.count, 1)
        XCTAssertNotEqual(store.values.first?.id, original.id)
        XCTAssertEqual(store.values.first?.state.callID, original.state.callID)
        XCTAssertEqual(store.values.first?.state.phase, original.state.phase)
    }

    func testSlowOfflineWriteCannotOverwriteNewerOnlineRequest() async {
        let store = MemoryActivityStore([])
        let controller = LiveActivityController(store: store)
        await publish(controller, online: true)
        let started = expectation(description: "offline update suspended")
        var resume: CheckedContinuation<Void, Never>?
        store.beforeUpdate = {
            await withCheckedContinuation { resume = $0; started.fulfill() }
        }
        let old = Task { await self.publish(controller, online: false) }
        await fulfillment(of: [started], timeout: 2)
        let submitted = expectation(description: "newer online update submitted")
        let newer = Task { submitted.fulfill(); await self.publish(controller, online: true) }
        await fulfillment(of: [submitted], timeout: 2)
        store.beforeUpdate = nil
        resume?.resume()
        await old.value
        await newer.value
        XCTAssertEqual(store.values.first?.state.phase, .standby)
        XCTAssertEqual(store.maximumConcurrentWrites, 1)
    }

    func testDisableDuringWriteCleansAllActivitiesAndDoesNotRecreate() async {
        let store = MemoryActivityStore([])
        let controller = LiveActivityController(store: store)
        await publish(controller, online: true)
        let started = expectation(description: "update suspended")
        var resume: CheckedContinuation<Void, Never>?
        store.beforeUpdate = {
            await withCheckedContinuation { resume = $0; started.fulfill() }
        }
        let old = Task { await self.publish(controller, online: false) }
        await fulfillment(of: [started], timeout: 2)
        let submitted = expectation(description: "queued selection")
        let queued = Task { submitted.fulfill(); await self.publish(controller, online: true) }
        await fulfillment(of: [submitted], timeout: 2)
        controller.setEnabled(false)
        await publish(controller, online: true)
        resume?.resume()
        await old.value
        await queued.value
        XCTAssertTrue(store.values.isEmpty)
        XCTAssertEqual(store.created, 1)
    }

    func testRemoteDuplicateIsRemovedEvenWithoutAnotherStatusPoll() async {
        let store = MemoryActivityStore([])
        let controller = LiveActivityController(store: store)
        await publish(controller, online: true)
        let selectedID = store.values[0].id
        let ended = expectation(description: "remote duplicate dismissed")
        store.afterEnd = { id in if id == "remote" { ended.fulfill() } }
        store.values.append(.init(id: "remote", state: state(false), isRunning: true))
        store.onActivityAdded?()
        await fulfillment(of: [ended], timeout: 2)
        XCTAssertEqual(store.values.map(\.id), [selectedID])
    }

    func testSelectedCloudStatusOverridesMissingLegacyGlobalFlag() {
        let agent = AndroidAgentPresentation(id: "A", deviceName: "Android", phoneNumber: nil,
            agentKind: nil, cloudOnline: true, vowlanOnline: false, bluetoothOnline: false, isCurrent: true)
        let result = LiveActivityStateBuilder.make(call: nil, callerName: nil, moduleOnline: false,
            radio: nil, agent: .init(agent: agent, pairedAgentCount: 1), idleStartedAt: Date())
        XCTAssertEqual(result.phase, .cloudStandby)
        XCTAssertEqual(result.cloudOnline, true)
    }

    func testOtherDeviceGlobalOnlineFlagCannotMarkSelectedOfflineDeviceOnline() {
        let agent = AndroidAgentPresentation(id: "A", deviceName: "Android", phoneNumber: nil,
            agentKind: nil, cloudOnline: false, vowlanOnline: false, bluetoothOnline: false, isCurrent: true)
        let result = LiveActivityStateBuilder.make(call: nil, callerName: nil, moduleOnline: true,
            cloudOnline: true, radio: nil, agent: .init(agent: agent, pairedAgentCount: 1), idleStartedAt: Date())
        XCTAssertEqual(result.phase, .offline)
    }

    func testRegistrationDeclaresStatusSurfaceButPureLocalExportsNoRelayFields() throws {
        let cloud = AgentPushRegistration(cloudModeEnabled: true, deviceID: "fixture", deviceSecret: "fixture",
            token: "fixture", alertToken: "", watchVoIPToken: "", watchBundleID: "",
            liveActivityPushToStartToken: "fixture", bundleID: "com.example.airsim", environment: "sandbox", relayURL: "")
        let encoded = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(cloud)) as? [String: Any])
        XCTAssertEqual(encoded["live_activity_presentation"] as? String, "agent_status")
        let local = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(
            AgentPushRegistration.local(vowlanSecret: "fixture"))) as? [String: Any])
        XCTAssertNil(local["live_activity_presentation"])
        XCTAssertNil(local["live_activity_push_to_start_token"])
    }
}

@MainActor
final class IslandShortcutRenewalTests: XCTestCase {
    private typealias State = AirSIMCallActivityAttributes.ContentState
    private let suite = "AirSIMTests.island." + UUID().uuidString
    private var defaults: UserDefaults { UserDefaults(suiteName: suite)! }

    func testScheduledStartsReplaceBeforeExpiryWithoutOpeningApp() async throws {
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = MemoryActivityStore([])
        store.available = false
        let controller = LiveActivityController(store: store)
        store.afterEnd = { [weak store] _ in
            XCTAssertEqual(store?.values.filter(\.isRunning).count, 1, "Retire the old ID only after starting its successor")
        }
        var started: [String: Int] = [:]
        for hour in 0...48 {
            // Ordinary refreshes can't create a card in the background or reset its lifetime.
            store.values.removeAll { hour - (started[$0.id] ?? hour) >= 8 }
            let before = store.values.first?.id
            await controller.update(call: nil, callerName: nil, moduleOnline: false,
                cloudOnline: true, radio: nil, appIsActive: false, force: true)
            XCTAssertEqual(store.values.first?.id, before)
            if hour.isMultiple(of: 6) {
                try await controller.setVisibilityFromShortcut(true, defaults: defaults)
                let id = try XCTUnwrap(store.values.first?.id)
                XCTAssertNil(started.updateValue(hour, forKey: id), "Renewal needs a new ActivityKit ID")
            }
            XCTAssertEqual(store.values.count, 1, "Missing or duplicate card at hour \(hour)")
            XCTAssertEqual(store.values.first?.state.phase, .cloudStandby)
        }
        XCTAssertEqual(store.created, 9)
        XCTAssertEqual(store.ended.count, 8)
    }

    func testLockedColdStartKeepsStatusAndReappliesNumberPrivacy() async throws {
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = LiveActivitySIMNumberPreference.defaults
        let key = LiveActivitySIMNumberPreference.key
        let saved = preferences.object(forKey: key)
        defer { preferences.set(saved, forKey: key) }
        preferences.set(false, forKey: key)
        let old = State(callID: "", number: "", displayName: "等待 Agent 来电", phase: .standby,
            startedAt: .distantPast, transport: .vowlan, agentDeviceName: "Phone A",
            agentPhoneNumber: "12345678900", agentPage: 1)
        let store = MemoryActivityStore([.init(id: "previous", state: old, isRunning: true)])
        store.available = false
        let controller = LiveActivityController(store: store)
        try await controller.setVisibilityFromShortcut(true, defaults: defaults)
        XCTAssertEqual(store.ended, ["previous"])
        let card = try XCTUnwrap(store.values.first)
        XCTAssertEqual(card.state.agentDeviceName, "Phone A")
        XCTAssertEqual(card.state.agentPage, 1)
        XCTAssertEqual(card.state.transport, .vowlan)
        XCTAssertNil(card.state.agentPhoneNumber)
        XCTAssertEqual(card.state.simNumbersVisible, false)
    }

    func testExpiredOrLegacyCallCardIsNotReplayed() async throws {
        defer { defaults.removePersistentDomain(forName: suite) }
        let prior = State(callID: "legacy", number: "123", displayName: "Caller", phase: .active, startedAt: Date())
        let ended = State(callID: "", number: "", displayName: "旧状态", phase: .standby, startedAt: Date())
        let store = MemoryActivityStore([.init(id: "legacy", state: prior, isRunning: true),
                                         .init(id: "expired", state: ended, isRunning: false)])
        store.available = false
        let controller = LiveActivityController(store: store)
        try await controller.setVisibilityFromShortcut(true, defaults: defaults)
        XCTAssertEqual(store.values.count, 1)
        XCTAssertEqual(store.values.first?.state.phase, .offline)
        XCTAssertEqual(store.values.first?.state.number, "")
        XCTAssertEqual(store.values.first?.state.callID, "")
        XCTAssertEqual(Set(store.ended), ["legacy", "expired"])
    }

    func testFailedReplacementKeepsWorkingCardAndReportsFailure() async throws {
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = MemoryActivityStore([])
        store.available = false
        let controller = LiveActivityController(store: store)
        try await controller.setVisibilityFromShortcut(true, defaults: defaults)
        let id = try XCTUnwrap(store.values.first?.id)
        let timestampKey = LiveActivityVisibilityPreference.lastShortcutRenewalKey
        XCTAssertGreaterThan(defaults.double(forKey: timestampKey), 0)
        defaults.set(12345.0, forKey: timestampKey)
        for rejected in [true, false] {
            store.rejectCreation = rejected
            store.newActivityRunning = false
            do {
                try await controller.setVisibilityFromShortcut(true, defaults: defaults)
                XCTFail("An unconfirmed replacement must not return success")
            } catch IslandShortcutError.startFailed {}
            XCTAssertTrue(LiveActivityVisibilityPreference.isEnabled(defaults: defaults))
            XCTAssertEqual(defaults.double(forKey: timestampKey), 12345.0)
            XCTAssertEqual(store.values.filter(\.isRunning).map(\.id), [id])
            XCTAssertFalse(store.ended.contains(id))
        }
        store.newActivityRunning = true
        try await controller.setVisibilityFromShortcut(true, defaults: defaults)
        XCTAssertEqual(store.values.count, 1)
        XCTAssertNotEqual(store.values.first?.id, id)
        XCTAssertGreaterThan(defaults.double(forKey: timestampKey), 12345.0)
    }

    func testDeniedOrFailedFirstStartPreservesDisabledSetting() async throws {
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = MemoryActivityStore([])
        let controller = LiveActivityController(store: store)
        try await controller.setVisibilityFromShortcut(false, defaults: defaults)
        store.allowsActivities = false
        do {
            try await controller.setVisibilityFromShortcut(true, defaults: defaults)
            XCTFail("Permission denial must reach Shortcuts")
        } catch IslandShortcutError.activitiesDisabled {}
        store.allowsActivities = true
        store.rejectCreation = true
        do {
            try await controller.setVisibilityFromShortcut(true, defaults: defaults)
            XCTFail("A failed request must reach Shortcuts")
        } catch IslandShortcutError.startFailed {}
        store.rejectCreation = false
        await controller.update(call: nil, callerName: nil, moduleOnline: true, radio: nil, appIsActive: true)
        XCTAssertFalse(LiveActivityVisibilityPreference.isEnabled(defaults: defaults))
        XCTAssertNil(defaults.object(forKey: LiveActivityVisibilityPreference.lastShortcutRenewalKey))
        XCTAssertTrue(store.values.isEmpty)
        try await controller.setVisibilityFromShortcut(true, defaults: defaults)
        XCTAssertTrue(LiveActivityVisibilityPreference.isEnabled(defaults: defaults))
        XCTAssertEqual(store.values.count, 1)
    }

    func testRenewalWaitsForPriorWriteAndUsesNewestStatus() async throws {
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = MemoryActivityStore([])
        store.available = false
        let controller = LiveActivityController(store: store)
        try await controller.setVisibilityFromShortcut(true, defaults: defaults)
        let suspended = expectation(description: "status write in flight")
        var resume: CheckedContinuation<Void, Never>?
        store.beforeUpdate = { await withCheckedContinuation { resume = $0; suspended.fulfill() } }
        let write = Task {
            await controller.update(call: nil, callerName: nil, moduleOnline: false, cloudOnline: true,
                radio: nil, appIsActive: false)
        }
        await fulfillment(of: [suspended], timeout: 2)
        let submitted = expectation(description: "renewal waiting")
        let renewal = Task {
            submitted.fulfill()
            try await controller.setVisibilityFromShortcut(true, defaults: self.defaults)
        }
        await fulfillment(of: [submitted], timeout: 2)
        XCTAssertEqual(store.created, 1)
        store.beforeUpdate = nil
        resume?.resume()
        await write.value
        try await renewal.value
        XCTAssertEqual(store.created, 2)
        XCTAssertEqual(store.values.map(\.id), ["created-2"])
        XCTAssertEqual(store.values.first?.state.phase, .cloudStandby)
    }

    func testStopOverridesRenewalWaitingForStatusWrite() async throws {
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = MemoryActivityStore([])
        let controller = LiveActivityController(store: store)
        try await controller.setVisibilityFromShortcut(true, defaults: defaults)
        let suspended = expectation(description: "status write in flight")
        var resume: CheckedContinuation<Void, Never>?
        store.beforeUpdate = { await withCheckedContinuation { resume = $0; suspended.fulfill() } }
        let write = Task {
            await controller.update(call: nil, callerName: nil, moduleOnline: true, radio: nil, appIsActive: false)
        }
        await fulfillment(of: [suspended], timeout: 2)
        let submitted = expectation(description: "renewal waiting")
        let renewal = Task {
            submitted.fulfill()
            try await controller.setVisibilityFromShortcut(true, defaults: self.defaults)
        }
        await fulfillment(of: [submitted], timeout: 2)
        controller.setEnabled(false)
        resume?.resume()
        await write.value
        do {
            try await renewal.value
            XCTFail("A queued renewal must not override a later disable")
        } catch IslandShortcutError.interrupted {}
        XCTAssertEqual(store.created, 1)
        XCTAssertTrue(store.values.isEmpty)
    }
}

@MainActor
final class MemoryActivityStore: LiveActivityStore {
    var allowsActivities = true
    var available = true
    var rejectCreation = false
    var newActivityRunning = true
    var onActivityAdded: (() -> Void)?
    var values: [LiveActivityEntry]
    var created = 0
    var ended: [String] = []
    var beforeUpdate: (() async -> Void)?
    var afterEnd: ((String) -> Void)?
    private var concurrentWrites = 0
    var maximumConcurrentWrites = 0

    init(_ values: [LiveActivityEntry]) { self.values = values }
    func entries() -> [LiveActivityEntry] { values }
    func create(_ state: AirSIMCallActivityAttributes.ContentState) throws -> String {
        if rejectCreation { throw CocoaError(.fileWriteUnknown) }
        created += 1
        let id = "created-\(created)"
        values.append(.init(id: id, state: state, isRunning: newActivityRunning))
        return id
    }
    func update(_ id: String, state: AirSIMCallActivityAttributes.ContentState) async {
        concurrentWrites += 1
        maximumConcurrentWrites = max(maximumConcurrentWrites, concurrentWrites)
        await beforeUpdate?()
        if let index = values.firstIndex(where: { $0.id == id }) {
            values[index] = .init(id: id, state: state, isRunning: true)
        }
        concurrentWrites -= 1
    }
    func end(_ id: String) async {
        values.removeAll { $0.id == id }
        ended.append(id)
        afterEnd?(id)
    }
}

final class CallKitNumberPresentationTests: XCTestCase {
    func testIMSHandleAndRawCallerNameDoNotLeakDomain() throws {
        let raw = "sip:%2B8613800138000@ims.mnc000.mcc460.3gppnetwork.org;user=phone"
        let update = CallKitNumberPresentation.update(number: raw, callerName: raw)
        XCTAssertEqual(update.remoteHandle?.value, "+8613800138000")
        XCTAssertEqual(update.remoteHandle?.type, .phoneNumber)
        XCTAssertNil(update.localizedCallerName)
        XCTAssertEqual(CallKitNumberPresentation.update(number: raw, callerName: "联系人").localizedCallerName, "联系人")
        XCTAssertEqual(CallKitNumberPresentation.handle(number: "tel:10086").value, "10086")
    }

    @MainActor
    func testIncomingPushPassesLiteralNumberToSystemWithoutRewritingPayload() throws {
        let call = try IncomingVoIPCall(userInfo: [
            "event": "incoming_call", "call_id": "number-fixture", "call_uuid": UUID().uuidString,
            "number": "13800138000",
        ])
        let controller = CallKitController()
        controller.setEnabled(true)
        var reported = false
        controller.reportIncomingPush(call, systemReport: { _, update, _ in
            reported = true
            XCTAssertEqual(update.remoteHandle?.type, .generic)
            XCTAssertEqual(update.remoteHandle?.value, "13800138000")
            XCTAssertEqual(update.localizedCallerName, "13800138000")
        }) { _ in }
        XCTAssertTrue(reported)
        XCTAssertEqual(controller.currentIncomingPush?.number, "13800138000")
    }

    @MainActor
    func testOutgoingCallKitActionKeepsDialTarget() async throws {
        let controller = CallKitController()
        controller.setEnabled(true)
        try await controller.startOutgoingCall(number: "13800138000", systemStart: { action in
            XCTAssertEqual(action.handle.type, .generic)
            XCTAssertEqual(action.handle.value, "13800138000")
        })
    }

    @MainActor
    func testVirtualCallsStillUseTheirTitle() throws {
        let call = try IncomingVoIPCall(userInfo: [
            "event": "incoming_call", "call_id": "virtual-fixture", "call_uuid": UUID().uuidString,
            "number": "+8613800138000", "caller_name": "测试通知", "virtual_call": true, "tts_text": "测试",
        ])
        let controller = CallKitController()
        controller.setEnabled(true)
        var reported = false
        controller.reportIncomingPush(call, systemReport: { _, update, _ in
            reported = true
            XCTAssertEqual(update.remoteHandle?.type, .generic)
            XCTAssertEqual(update.remoteHandle?.value, "测试通知")
            XCTAssertEqual(update.localizedCallerName, "测试通知")
        }) { _ in }
        XCTAssertTrue(reported)
    }

    func testNationalNumbersNeverAcquireLocalDeviceCountryCode() {
        for number in ["13800138000", "010-12345678", "020 7946 0018", "2025550100", "10086", "*123#"] {
            let update = CallKitNumberPresentation.update(number: number, callerName: nil)
            XCTAssertEqual(update.remoteHandle?.type, .generic, number)
            XCTAssertEqual(update.remoteHandle?.value, number)
            XCTAssertEqual(update.localizedCallerName, number)
        }
    }

    func testExplicitInternationalNumbersKeepTheirOwnCountryCode() {
        for number in ["+8613800138000", "+86 138-0013-8000", "+1 (202) 555-0100", "+442079460018", "+819012345678"] {
            let update = CallKitNumberPresentation.update(number: number, callerName: nil)
            XCTAssertEqual(update.remoteHandle?.type, .phoneNumber, number)
            XCTAssertEqual(update.remoteHandle?.value, number)
            XCTAssertNil(update.localizedCallerName)
        }
    }

    func testNamesAndUnknownNumbersRemainDisplayable() {
        let named = CallKitNumberPresentation.update(number: "13800138000", callerName: "测试联系人")
        XCTAssertEqual(named.localizedCallerName, "测试联系人")
        XCTAssertEqual(named.remoteHandle?.value, "13800138000")
        for number: String? in [nil, "", "   "] {
            let unknown = CallKitNumberPresentation.update(number: number, callerName: nil)
            XCTAssertEqual(unknown.remoteHandle?.type, .generic)
            XCTAssertEqual(unknown.remoteHandle?.value, "未知号码")
        }
    }

    func testNumericCallerNameDoesNotReenableRegionalFormatting() {
        for name in ["13800138000", "", "  "] {
            let update = CallKitNumberPresentation.update(number: "13800138000", callerName: name)
            XCTAssertEqual(update.localizedCallerName, "13800138000")
            XCTAssertEqual(update.remoteHandle?.type, .generic)
        }
    }

    func testDialTargetsAreNeverRewrittenIncludingInternationalAccessPrefixes() {
        for number in ["13800138000", "008613800138000", "0118613800138000", "+86 138-0013-8000", "*123#"] {
            XCTAssertEqual(CallKitNumberPresentation.handle(number: number).value, number)
        }
        XCTAssertEqual(CallKitNumberPresentation.handle(number: "008613800138000").type, .generic)
    }

    func testInvalidInternationalTextRemainsLiteral() {
        for number in ["+", "++8613800138000", "+0123456789", "+8613800138000 ext 12", "+1234567890123456", "匿名来电"] {
            let handle = CallKitNumberPresentation.handle(number: number)
            XCTAssertEqual(handle.type, .generic)
            XCTAssertEqual(handle.value, number)
        }
    }
}

@MainActor
final class ManualFeedbackPolicyTests: XCTestCase {
    func testAutomaticTriggersAreRejectedBeforeCollectionOrUpload() async {
        for trigger in ["", "periodic", "error", "call_ended", "sms_sent", "sms_received", "crash", "startup", "MANUAL", " manual "] {
            XCTAssertFalse(FeedbackUploader.permitsUpload(trigger: trigger))
            let message = await FeedbackUploader.shared.upload(trigger: trigger, eventID: "fixture", api: nil, model: nil)
            XCTAssertEqual(message, "自动反馈上传已关闭，请手动上传")
        }
    }

    func testExplicitManualActionRemainsAllowed() {
        XCTAssertTrue(FeedbackUploader.permitsUpload(trigger: "manual"))
    }
}

final class TunnelRecoveryRegressionTests: XCTestCase {
    func testUnansweredPushDoesNotFreezeLocalRouteRecovery() {
        XCTAssertFalse(VoWLANNetworkChangePolicy.preservesCallRoute(
            state: .ringing, transportLocked: false, cloudCallActive: false))
        XCTAssertTrue(VoWLANNetworkChangePolicy.preservesCallRoute(
            state: .ringing, transportLocked: true, cloudCallActive: false))
        XCTAssertTrue(VoWLANNetworkChangePolicy.preservesCallRoute(
            state: .active, transportLocked: false, cloudCallActive: false))
        XCTAssertTrue(VoWLANNetworkChangePolicy.preservesCallRoute(
            state: .ringing, transportLocked: false, cloudCallActive: true))
    }

    func testCancelledLocalHTTPRequestDoesNotWaitForNetworkTimeout() async throws {
        // 127/8 is intentionally routed via the Wi-Fi-only path: without task
        // cancellation it waits for the path deadline (then may try fallback).
        var request = URLRequest(url: URL(string: "http://127.0.0.1:9/v1/health")!)
        request.timeoutInterval = 30
        let entered = expectation(description: "request entered")
        let cancelled = expectation(description: "request cancelled promptly")
        let requestTask = Task {
            entered.fulfill()
            do {
                _ = try await WiredHTTPTransport().send(request)
                XCTFail("Cancelled request must not succeed")
            } catch is CancellationError {
                cancelled.fulfill()
            } catch {
                XCTFail("Expected cancellation, got \(error)")
            }
        }
        await fulfillment(of: [entered], timeout: 2)
        requestTask.cancel()
        await fulfillment(of: [cancelled], timeout: 1)
        await requestTask.value
    }

    func testAlreadyCancelledLocalHTTPRequestCannotStart() async throws {
        let task = Task {
            while !Task.isCancelled { await Task.yield() }
            do {
                _ = try await WiredHTTPTransport().send(URLRequest(url: URL(string: "http://127.0.0.1:9/")!))
                XCTFail("Already cancelled task must not send")
            } catch { XCTAssertTrue(error is CancellationError) }
        }
        task.cancel()
        await task.value
    }

    @MainActor
    func testNetworkEpochCancelsOldProbeWithoutClearingNewFlight() async throws {
        let flight = VoWLANProbeFlight()
        let endpoint = try VoWLANEndpoint(host: "100.64.1.2", controlPort: 7592, pcmPort: 7593)
        var oldResume: CheckedContinuation<Void, Never>?
        var newResume: CheckedContinuation<Void, Never>?
        var oldWasCancelled = false
        let old = Task {
            await flight.run(epoch: 1, endpoint: endpoint) {
                await withCheckedContinuation { oldResume = $0 }
                oldWasCancelled = Task.isCancelled
            }
        }
        while oldResume == nil { await Task.yield() }
        let new = Task {
            await flight.run(epoch: 2, endpoint: endpoint) {
                await withCheckedContinuation { newResume = $0 }
            }
        }
        while newResume == nil { await Task.yield() }
        oldResume?.resume()
        await old.value
        XCTAssertTrue(oldWasCancelled)
        XCTAssertTrue(flight.isRunning, "An obsolete completion must not clear the new network's operation")
        newResume?.resume()
        await new.value
        XCTAssertFalse(flight.isRunning)
    }

    @MainActor
    func testWatchdogCallerCancellationDoesNotCancelSharedProbe() async throws {
        let flight = VoWLANProbeFlight()
        let endpoint = try VoWLANEndpoint(host: "100.64.1.2", controlPort: 7592, pcmPort: 7593)
        var resume: CheckedContinuation<Void, Never>?
        var operationWasCancelled = true
        let caller = Task {
            await flight.run(epoch: 1, endpoint: endpoint) {
                await withCheckedContinuation { resume = $0 }
                operationWasCancelled = Task.isCancelled
            }
        }
        while resume == nil { await Task.yield() }
        caller.cancel()
        resume?.resume()
        await caller.value
        XCTAssertFalse(operationWasCancelled,
                       "Publishing unavailable/fallback cancels the watchdog, not the health operation it awaits")
    }

    @MainActor
    func testConcurrentProbeTriggersShareOneOperation() async throws {
        let flight = VoWLANProbeFlight()
        let endpoint = try VoWLANEndpoint(host: "100.64.1.2", controlPort: 7592, pcmPort: 7593)
        var starts = 0
        var pending: [CheckedContinuation<Void, Never>] = []
        let operation: @MainActor () async -> Void = {
            starts += 1
            await withCheckedContinuation { pending.append($0) }
        }
        let first = Task { await flight.run(epoch: 1, endpoint: endpoint, operation: operation) }
        while pending.isEmpty { await Task.yield() }
        let second = Task { await flight.run(epoch: 1, endpoint: endpoint, operation: operation) }
        for _ in 0..<30 { await Task.yield() }
        for continuation in pending { continuation.resume() }
        await first.value
        await second.value
        XCTAssertEqual(starts, 1, "Foreground, discovery and watchdog must not invalidate each other's signed probe")
    }

    func testSameSubnetAdvertisementPrecedesAnUnverifiedTailnetRoute() throws {
        let vpn = VoWLANManualRoute(agentID: "peer", host: "100.64.1.2", controlPort: 7592, pcmPort: 7593)
        let lan = VoWLANDiscoveredAgent(id: "peer",
            endpoint: try .init(host: "192.168.31.203", controlPort: 7592, pcmPort: 7593),
            deviceName: "Phone", manufacturer: nil, model: nil, phoneNumber: nil, agentKind: nil)
        XCTAssertEqual(VoWLANRouteCandidates.merge(discovered: [lan], manual: [vpn],
            live: [], preferred: nil, canProbeLAN: { $0 == lan.endpoint }).first?.endpoint, lan.endpoint)
        XCTAssertEqual(VoWLANRouteCandidates.merge(discovered: [lan], manual: [vpn],
            live: [], preferred: nil, canProbeLAN: { _ in false }).first?.endpoint, vpn.endpoint,
            "Keep probing Tailnet when the LAN address is off-subnet or in backoff")
        XCTAssertEqual(VoWLANRouteCandidates.merge(discovered: [lan], manual: [vpn],
            live: [lan], preferred: vpn.endpoint, canProbeLAN: { $0 == lan.endpoint }).first?.endpoint, vpn.endpoint,
            "Keep a verified or locked route during browsing")
    }

    func testCachedSameSubnetAddressCanBeProbedBeforeBonjourReturns() throws {
        let vpn = VoWLANManualRoute(agentID: "peer", host: "100.64.1.2", controlPort: 7592, pcmPort: 7593)
        let cached = try VoWLANEndpoint(host: "192.168.31.203", controlPort: 7592, pcmPort: 7593)
        let now = Date()
        let pairing = VoWLANPairingRecord(id: "pair", agentID: vpn.agentID, deviceName: "Phone",
            createdAt: now, lastSeenAt: now, endpoints: [.init(cached), .init(try XCTUnwrap(vpn.endpoint))])
        let canProbeLAN: (VoWLANEndpoint) -> Bool = { $0 == cached }

        let candidates = VoWLANRouteCandidates.cachedLANAgents(
            pairings: [pairing], manual: [vpn], canProbeLAN: canProbeLAN)
        XCTAssertEqual(VoWLANRouteCandidates.merge(discovered: candidates, manual: [vpn],
            live: [], preferred: nil, canProbeLAN: canProbeLAN).first?.endpoint, cached)
        XCTAssertFalse(VoWLANAvailability.discovered(cached, at: now).isReady(at: now))
        XCTAssertTrue(VoWLANRouteCandidates.cachedLANAgents(
            pairings: [pairing], manual: [vpn], canProbeLAN: { _ in false }).isEmpty)
    }

    func testNetworkChangeKeepsPairedVPNCandidatesOutsideCGNAT() throws {
        let routes = ["100.64.1.2", "10.88.0.2", "172.20.1.2", "192.168.50.2"].map {
            VoWLANManualRoute(agentID: $0, host: $0, controlPort: 39001, pcmPort: 39002)
        }
        XCTAssertEqual(VoWLANNetworkChangePolicy.manualCandidates(routes), routes)
        for route in routes {
            let endpoint = try XCTUnwrap(route.endpoint)
            XCTAssertTrue(VoWLANNetworkRoutePolicy.usesSystemRouting(host: endpoint.host, isLocalSubnet: false))
            XCTAssertFalse(VoWLANAvailability.discovered(endpoint, at: Date()).isReady(),
                           "Restoring a saved VPN route must not restore online state")
        }
    }

    func testRecoveryCandidatesRejectMalformedRoutes() {
        let invalid = [
            VoWLANManualRoute(agentID: "", host: "10.88.0.2", controlPort: 39001, pcmPort: 39002),
            VoWLANManualRoute(agentID: "peer", host: "127.0.0.1", controlPort: 39001, pcmPort: 39002),
            VoWLANManualRoute(agentID: "peer", host: "10.88.0.2", controlPort: 0, pcmPort: 39002)
        ]
        XCTAssertTrue(VoWLANNetworkChangePolicy.manualCandidates(invalid).isEmpty)
    }

    func testFreshDHCPAddressBeatsSavedCandidateExceptDuringCall() throws {
        let saved = VoWLANManualRoute(agentID: "peer", host: "10.88.0.2", controlPort: 39001, pcmPort: 39002)
        let fresh = VoWLANDiscoveredAgent(id: "peer",
            endpoint: try .init(host: "192.168.50.3", controlPort: 40001, pcmPort: 40002),
            deviceName: "Phone", manufacturer: nil, model: nil, phoneNumber: nil, agentKind: nil)
        let candidates = VoWLANNetworkChangePolicy.manualCandidates([saved])
        XCTAssertEqual(VoWLANRouteCandidates.merge(discovered: [fresh], manual: candidates,
            live: [], preferred: nil).first?.endpoint, fresh.endpoint)
        XCTAssertEqual(VoWLANRouteCandidates.merge(discovered: [fresh], manual: candidates,
            live: [], preferred: saved.endpoint).first?.endpoint, saved.endpoint)
        XCTAssertEqual(VoWLANRouteCandidates.merge(discovered: [], manual: candidates,
            live: [], preferred: nil).first?.endpoint, saved.endpoint)
    }

    func testOfflineLANAndVPNFallbackCannotCycleWithinOneProbe() throws {
        let lan = try VoWLANEndpoint(host: "192.168.50.3", controlPort: 7592, pcmPort: 7593)
        let vpn = try VoWLANEndpoint(host: "100.64.1.2", controlPort: 39001, pcmPort: 39002)
        var attempts = VoWLANProbeAttempts()
        XCTAssertTrue(attempts.begin(lan))
        XCTAssertTrue(attempts.permits(vpn))
        XCTAssertTrue(attempts.begin(vpn))
        XCTAssertFalse(attempts.permits(lan))
        XCTAssertFalse(attempts.begin(lan))
        XCTAssertFalse(attempts.begin(vpn))
        var nextRecovery = VoWLANProbeAttempts()
        XCTAssertTrue(nextRecovery.begin(vpn), "A later recovery can retry the VPN")
    }

    func testVerboseExportDisclosesWhenTunnelTracingWasDisabled() async {
        let recorder = AgentVerboseTraceRecorder(initiallyEnabled: false, maxEntries: 20, persistenceURL: nil)
        await recorder.recordAudioStartup(phase: "answer_observed")
        await recorder.recordEvent(source: "ios", category: "vowlan", phase: "failed", title: "not collected")
        let disabled = await recorder.exportText(agentEvents: [])
        XCTAssertTrue(disabled.contains("verbose_enabled=false"))
        XCTAssertFalse(disabled.contains("not collected"))
        await recorder.setEnabled(true)
        let enabled = await recorder.exportText(agentEvents: [])
        XCTAssertTrue(enabled.contains("verbose_enabled=true"))
    }
}

@MainActor
final class RemoteDirectTests: XCTestCase {
    private let credential = try! VoWLANCredential(secret: Data(repeating: 0x57, count: 32))

    private func response(_ request: URLRequest, agentID: String, proof: Bool = true) throws -> WiredHTTPResponse {
        let nonce = request.value(forHTTPHeaderField: "X-AirSIM-VoWLAN-Nonce") ?? ""
        let mac = HMAC<SHA256>.authenticationCode(for: Data("AIRSIM-HEALTH1\n\(nonce)\n\(agentID)".utf8),
                                                 using: SymmetricKey(data: credential.secret))
        var value: [String: Any] = ["ok": true, "agent_id": agentID]
        if proof { value["identity_proof"] = Data(mac).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "") }
        return WiredHTTPResponse(statusCode: 200, body: try JSONSerialization.data(withJSONObject: value))
    }

    func testRemoteAddressValidationAndLegacyRestrictions() throws {
        let route = try RemoteDirectConfiguration.route(agentID: "A", host: " Phone.Example.com \n",
                                                        controlPort: "443", pcmPort: "17593")
        let endpoint = try XCTUnwrap(route.endpoint)
        XCTAssertEqual(endpoint.controlBaseURL.absoluteString, "https://phone.example.com:443/")
        XCTAssertTrue(endpoint.usesTLS)
        for host in ["8.8.8.8", "192.168.1.2", "::1", "https://phone.example.com", "a.example/path",
                     "user@a.example", "a.example:443", "a..example", "-a.example", "a.example.", "localhost", "a.例子", "0x7f.1", "127.0x1"] {
            XCTAssertThrowsError(try RemoteDirectConfiguration.route(agentID: "A", host: host,
                                                                     controlPort: "443", pcmPort: "7593"), host)
        }
        for port in ["0", "65536", "-1", "+443", "44.3", ""] {
            XCTAssertThrowsError(try RemoteDirectConfiguration.route(agentID: "A", host: "a.example",
                                                                     controlPort: port, pcmPort: "7593"))
        }
        XCTAssertThrowsError(try VoWLANEndpoint(host: "phone.example.com", controlPort: 7592, pcmPort: 7593))
        XCTAssertThrowsError(try VoWLANEndpoint(host: "8.8.8.8", controlPort: 7592, pcmPort: 7593))
        XCTAssertFalse(AirSIMAPI.isAllowedLocalURL(endpoint.controlBaseURL))
        let api = AirSIMAPI(route: .vowlan(endpoint: endpoint, credential: credential))
        XCTAssertEqual(api.baseURL.scheme, "https")
    }

    func testPublicPairingRequiresDomainAndThreeValidTLSPorts() throws {
        let address = try SamsungManualPairingAddress(host: " Phone.Example.com ", port: "9443",
            usesTLS: true, controlPort: "8443", pcmPort: "17593")
        XCTAssertEqual(address.host, "phone.example.com")
        XCTAssertTrue(address.usesTLS)
        XCTAssertEqual(address.remoteControlPort, 8443)
        XCTAssertEqual(address.remotePCMPort, 17593)
        for host in ["https://phone.example.com", "phone.example.com/path", "8.8.8.8", "localhost"] {
            XCTAssertThrowsError(try SamsungManualPairingAddress(host: host, port: "9443",
                usesTLS: true, controlPort: "443", pcmPort: "7593"))
        }
        XCTAssertThrowsError(try SamsungManualPairingAddress(host: "phone.example.com", port: "9443"))
        for ports in [("0", "443", "7593"), ("9443", "65536", "7593"), ("9443", "443", "")] {
            XCTAssertThrowsError(try SamsungManualPairingAddress(host: "phone.example.com", port: ports.0,
                usesTLS: true, controlPort: ports.1, pcmPort: ports.2))
        }
    }

    func testPublicPairingVerifiesEncryptedInternalRouteBeforeExternalPortMapping() async throws {
        let address = try SamsungManualPairingAddress(host: "phone.example.com", port: "9443",
            usesTLS: true, controlPort: "8443", pcmPort: "17593")
        let registration = AgentPushRegistration.local(vowlanSecret: Data(0..<32).base64EncodedString())
        let peer = ManualPairingPeerProbe(endpoint: address.endpoint)
        let result = try await SamsungPairingClient.pairManually(address: address, code: "123456",
            registration: registration, transport: { endpoint, body, method, path, timeout in
                XCTAssertEqual(endpoint, address.endpoint)
                return try await peer.exchange(endpoint: endpoint, body: body, method: method, path: path, timeout: timeout)
            })
        XCTAssertEqual(result.route, .init(agentID: "fixture-agent", host: "phone.example.com",
            controlPort: 8443, pcmPort: 17593, tls: true))
        XCTAssertTrue(try XCTUnwrap(result.route?.endpoint).usesTLS)
        let corrupt = ManualPairingPeerProbe(corruptRoute: true, endpoint: address.endpoint)
        do {
            _ = try await SamsungPairingClient.pairManually(address: address, code: "123456",
                registration: registration, transport: { endpoint, body, method, path, timeout in
                    try await corrupt.exchange(endpoint: endpoint, body: body, method: method, path: path, timeout: timeout)
                })
            XCTFail("External port mapping must not bypass Android route proof")
        } catch { XCTAssertEqual(error as? SamsungPairingClientError, .directGatewayUnavailable) }
    }

    func testConfirmedAutomaticPairingSurvivesOfflineAndReplacesOnlyItsOwnCredential() async throws {
        let id = "xiaomi-" + UUID().uuidString
        defer {
            PairedAndroidDeviceStore.forget(id)
            PairedAndroidDeviceStore.allowPairing(id)
            VoWLANPairingRecordStore.remove(agentID: id)
        }
        let peer = ManualPairingPeerProbe(acknowledge: id)
        let registration = AgentPushRegistration.local(vowlanSecret: Data(0..<32).base64EncodedString())
        let result = try await SamsungPairingClient.pairDevice(service: await peer.service(), code: "123456",
            registration: registration, transport: {
                try await peer.exchange(endpoint: $0, body: $1, method: $2, path: $3, timeout: $4)
            })
        XCTAssertTrue(result.registrationConfirmed)
        XCTAssertNil(result.route)
        let directory = LocalDeviceDirectory(credentials: RemoteTestCredentials(agentID: id, credential: credential),
            healthTransport: { _ in XCTFail("No gateway was advertised"); throw URLError(.notConnectedToInternet) })
        let model = AppModel(localDirectory: directory,
            callKitController: CallKitController(observesSystemCallbacks: false))
        PairedAndroidDeviceStore.forget(id)
        try await model.completeLocalPairing(result, registration: registration)
        let phone = try XCTUnwrap(model.pairedDeviceHistory.first { $0.id == id })
        XCTAssertEqual(phone.deviceName, "Xiaomi M2004J19C")
        XCTAssertFalse(phone.vowlanOnline)
        XCTAssertFalse(phone.cloudOnline)
        XCTAssertNil(directory.api(for: id))
        XCTAssertFalse(directory.hasPendingPairing(agentID: id))
        let first = try XCTUnwrap(VoWLANPairingRecordStore.records().first { $0.agentID == id })
        XCTAssertTrue(first.endpoints.isEmpty)
        try await model.completeLocalPairing(agentID: id, registration: .local(vowlanSecret: credential.encodedSecret),
                                             registrationConfirmed: true)
        let records = VoWLANPairingRecordStore.records().filter { $0.agentID == id }
        XCTAssertEqual(records.count, 1)
        XCTAssertNotEqual(records.first?.id, first.id)
        let reopened = AppModel(localDirectory: directory,
            callKitController: CallKitController(observesSystemCallbacks: false))
        XCTAssertEqual(reopened.pairedDeviceHistory.filter { $0.id == id }.map(\.deviceName), ["Xiaomi M2004J19C"])
    }

    func testSignedManualPairingWithoutGatewaySharesEncryptedClientIdentityWithDiscovery() async throws {
        let registration = AgentPushRegistration.local(vowlanSecret: Data(0..<32).base64EncodedString())
        let peer = ManualPairingPeerProbe(acknowledge: "fixture-agent")
        let address = try SamsungManualPairingAddress(host: "100.64.1.2", port: "38000")
        let result = try await SamsungPairingClient.pairManually(address: address, code: "123456",
            registration: registration, transport: {
                try await peer.exchange(endpoint: $0, body: $1, method: $2, path: $3, timeout: $4)
            })
        XCTAssertTrue(result.registrationConfirmed)
        XCTAssertNil(result.route)
        let badRoute = ManualPairingPeerProbe(corruptRoute: true, acknowledge: "fixture-agent")
        let verified = try await SamsungPairingClient.pairManually(address: address, code: "123456",
            registration: registration, transport: {
                try await badRoute.exchange(endpoint: $0, body: $1, method: $2, path: $3, timeout: $4)
            })
        XCTAssertTrue(verified.registrationConfirmed)
        XCTAssertNil(verified.route)
        let manualID = try await peer.clientID()
        XCTAssertNotNil(UUID(uuidString: manualID))
        let other = ManualPairingPeerProbe(acknowledge: "fixture-agent")
        _ = try await SamsungPairingClient.pairDevice(service: await other.service(), code: "123456",
            registration: registration, transport: {
                try await other.exchange(endpoint: $0, body: $1, method: $2, path: $3, timeout: $4)
            })
        let automaticID = try await other.clientID()
        XCTAssertEqual(automaticID, manualID)
    }

    func testInvalidRegistrationProofRejectedAndLegacyOfflineClaimStaysPending() async throws {
        let id = "legacy-" + UUID().uuidString
        let registration = AgentPushRegistration.local(vowlanSecret: credential.encodedSecret)
        do {
            _ = try await SamsungPairingClient.pairDevice(service: await ManualPairingPeerProbe().service(),
                code: "123456", registration: registration, transport: { _, _, _, _, _ in
                    try JSONSerialization.data(withJSONObject: ["configured": true, "agent_id": id, "registration_proof": "bad"])
                })
            XCTFail("An invalid acknowledgement must not be treated as a legacy claim")
        } catch {
            XCTAssertEqual(error as? SamsungPairingClientError, .rejected)
        }
        let directory = LocalDeviceDirectory(credentials: RemoteTestCredentials(agentID: id, credential: credential))
        let model = AppModel(localDirectory: directory,
            callKitController: CallKitController(observesSystemCallbacks: false))
        try await model.completeLocalPairing(agentID: id, registration: registration)
        XCTAssertTrue(directory.hasPendingPairing(agentID: id))
        XCTAssertFalse(model.pairedDeviceHistory.contains { $0.id == id })
        XCTAssertFalse(VoWLANPairingRecordStore.records().contains { $0.agentID == id })
    }

    func testPublicPairingKeepsRetryDeviceWithoutAdmittingUnverifiedGateway() async throws {
        let id = "public-pairing-" + UUID().uuidString
        defer {
            PairedAndroidDeviceStore.forget(id)
            VoWLANPairingRecordStore.remove(agentID: id)
            VoWLANManualRouteStore.remove(agentID: id)
        }
        let directory = LocalDeviceDirectory(credentials: RemoteTestCredentials(agentID: id, credential: credential),
            healthTransport: { _ in
                XCTFail("Public mapping must be verified by configureRemoteDirect before admission")
                throw URLError(.badServerResponse)
            })
        let model = AppModel(localDirectory: directory,
            callKitController: CallKitController(observesSystemCallbacks: false))
        let endpoint = try VoWLANEndpoint(host: "phone.example.com", controlPort: 443, pcmPort: 17593, usesTLS: true)
        try await model.completeLocalPairing(agentID: id,
            registration: .local(vowlanSecret: credential.encodedSecret), endpoint: endpoint)
        XCTAssertTrue(model.pairedDeviceHistory.contains { $0.id == id }, "Failed gateway validation must remain retryable")
        XCTAssertNil(directory.api(for: id))
        XCTAssertFalse(VoWLANManualRouteStore.routes().contains { $0.agentID == id })
    }

    func testPublicPairingCommitsTheNegotiatedSMSKey() async throws {
        let id = "public-e2e-" + UUID().uuidString
        defer {
            PairedAndroidDeviceStore.forget(id)
            VoWLANPairingRecordStore.remove(agentID: id)
            VoWLANManualRouteStore.remove(agentID: id)
        }
        let keys = MemoryE2EKeyStore()
        let directory = LocalDeviceDirectory(credentials: RemoteTestCredentials(agentID: id, credential: credential),
            e2eKeys: keys, healthTransport: { _ in throw URLError(.badServerResponse) })
        let model = AppModel(localDirectory: directory,
            callKitController: CallKitController(observesSystemCallbacks: false))
        let endpoint = try VoWLANEndpoint(host: "phone.example.com", controlPort: 443, pcmPort: 17593, usesTLS: true)
        let record = E2EKeyRecord(key: Data(repeating: 0x2E, count: 32), deviceID: "iphone-public")
        try await model.completeLocalPairing(agentID: id,
            registration: .local(vowlanSecret: credential.encodedSecret), endpoint: endpoint, e2e: .save(record))
        // The claim's route proof authenticated this Android, as on the private-network path.
        XCTAssertEqual(try keys.record(agentID: id), record)
    }

    func testLegacyRouteDecodingAndRemoteCoexistenceRemoval() throws {
        let suite = "remote-routes-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let old = Data(#"[{"agentID":"A","host":"192.168.1.2","controlPort":7592,"pcmPort":7593}]"#.utf8)
        defaults.set(old, forKey: "AirSIM.manualDirectRoutes.v1")
        let local = try XCTUnwrap(VoWLANManualRouteStore.routes(defaults: defaults).first)
        XCTAssertFalse(local.isRemote)
        XCTAssertFalse(try XCTUnwrap(local.endpoint).usesTLS)
        let remote = try RemoteDirectConfiguration.route(agentID: "A", host: "a.example", controlPort: "443", pcmPort: "7593")
        try VoWLANManualRouteStore.save(remote, defaults: defaults)
        let reopened = UserDefaults(suiteName: suite)!
        XCTAssertEqual(VoWLANManualRouteStore.routes(defaults: reopened).count, 2)
        XCTAssertEqual(VoWLANManualRouteStore.selected(defaults: reopened), local)
        let updated = try RemoteDirectConfiguration.route(agentID: "A", host: "b.example", controlPort: "8443", pcmPort: "7593")
        try VoWLANManualRouteStore.save(updated, defaults: defaults)
        XCTAssertEqual(VoWLANManualRouteStore.routes(defaults: defaults), [local, updated])
        VoWLANManualRouteStore.removeRemote(agentID: "A", defaults: defaults)
        XCTAssertEqual(VoWLANManualRouteStore.routes(defaults: defaults), [local])
        try VoWLANManualRouteStore.save(remote, defaults: defaults)
        VoWLANManualRouteStore.remove(agentID: "A", defaults: defaults)
        XCTAssertTrue(VoWLANManualRouteStore.routes(defaults: defaults).isEmpty)
    }

    func testColdRestorePrefersLocalEvenWhenRemoteWasSavedLast() throws {
        let id = "remote-restore-" + UUID().uuidString
        let previousBinding = AndroidAgentBindingPreference.selected()
        AndroidAgentBindingPreference.set(id)
        let controller = VoWLANController()
        defer {
            controller.stopBrowsing()
            VoWLANManualRouteStore.remove(agentID: id)
            AndroidAgentBindingPreference.set(previousBinding)
        }
        let local = VoWLANManualRoute(agentID: id, host: "192.168.1.50", controlPort: 7592, pcmPort: 7593)
        try VoWLANManualRouteStore.save(local)
        try VoWLANManualRouteStore.save(RemoteDirectConfiguration.route(agentID: id,
            host: "phone.example.com", controlPort: "443", pcmPort: "17593"))
        controller.startBrowsing()
        XCTAssertEqual(controller.availability.endpoint, local.endpoint)
        XCTAssertEqual(controller.discoveredAgents.first(where: { $0.id == id })?.endpoint, local.endpoint)
    }

    func testControllerRestoresHistoricalTailnetWhenManualLANIsUnavailable() throws {
        let id = "tailnet-restore-" + UUID().uuidString
        let previousBinding = AndroidAgentBindingPreference.selected()
        AndroidAgentBindingPreference.set(id)
        let controller = VoWLANController()
        defer {
            controller.stopBrowsing()
            VoWLANManualRouteStore.remove(agentID: id)
            VoWLANPairingRecordStore.remove(agentID: id)
            AndroidAgentBindingPreference.set(previousBinding)
        }
        let host = try XCTUnwrap(["192.168.245.250", "10.254.253.252", "172.31.252.251"]
            .first { !LocalWiFiSubnet.contains($0) })
        let lan = try VoWLANEndpoint(host: host, controlPort: 7592, pcmPort: 7593)
        let tailnet = try VoWLANEndpoint(host: "100.100.1.7", controlPort: 7592, pcmPort: 7593)
        for endpoint in [tailnet, lan] {
            VoWLANPairingRecordStore.remember(agentID: id, credential: credential,
                endpoint: endpoint, deviceName: "fixture")
        }
        // Reproduce build 200: only LAN remains in the legacy manual store.
        try VoWLANManualRouteStore.save(.init(agentID: id, host: lan.host,
            controlPort: lan.controlPort, pcmPort: lan.pcmPort))
        controller.startBrowsing()
        XCTAssertEqual(controller.availability.endpoint, tailnet)
        XCTAssertEqual(controller.discoveredAgents.first(where: { $0.id == id })?.endpoint, tailnet)
        XCTAssertFalse(controller.availability.isOnlineForDisplay, "Saved IPs still require signed health")
    }

    func testControllerDoesNotReplaceBoundMissingDeviceWithAnotherSavedDevice() throws {
        let id = "unbound-tailnet-" + UUID().uuidString
        let previousBinding = AndroidAgentBindingPreference.selected()
        AndroidAgentBindingPreference.set("missing-" + UUID().uuidString)
        let controller = VoWLANController()
        defer {
            controller.stopBrowsing()
            VoWLANManualRouteStore.remove(agentID: id)
            AndroidAgentBindingPreference.set(previousBinding)
        }
        try VoWLANManualRouteStore.save(.init(agentID: id, host: "100.100.1.7",
            controlPort: 7592, pcmPort: 7593))
        controller.startBrowsing()
        XCTAssertNil(controller.availability.endpoint)
    }

    func testFallbackIsSameDeviceBoundedAndPreservesPreferredRemoteIdentity() throws {
        let lan = VoWLANManualRoute(agentID: "A", host: "192.168.1.2", controlPort: 7592, pcmPort: 7593)
        let remote = try RemoteDirectConfiguration.route(agentID: "A", host: "a.example", controlPort: "443", pcmPort: "7593")
        let other = try RemoteDirectConfiguration.route(agentID: "B", host: "b.example", controlPort: "443", pcmPort: "7593")
        let le = try XCTUnwrap(lan.endpoint), re = try XCTUnwrap(remote.endpoint)
        XCTAssertEqual(VoWLANRouteCandidates.alternateManualRoute([other, lan, remote], agentID: "A", failed: le), remote)
        XCTAssertNil(VoWLANRouteCandidates.alternateManualRoute([other, lan, remote], agentID: "A", failed: re, attempted: [le, re]))
        let routes = VoWLANRouteCandidates.merge(discovered: [], manual: [remote, lan], live: [], preferred: re)
        XCTAssertEqual(routes.first?.id, "A")
        XCTAssertEqual(routes.first?.endpoint, re)
        XCTAssertEqual(VoWLANRouteCandidates.merge(discovered: [], manual: [remote, lan], live: [], preferred: nil).first?.endpoint, le)
    }

    func testTLSAudioAndWatchPayloadKeepEncryptionFlag() throws {
        let endpoint = try VoWLANEndpoint(host: "a.example", controlPort: 443, pcmPort: 443, usesTLS: true)
        let audio = PCMRoute.vowlan(endpoint: endpoint, credential: credential)
        XCTAssertTrue(audio.usesTLS)
        XCTAssertTrue(audio.usesSystemRouting)
        XCTAssertFalse(audio.requiresWiFi)
        XCTAssertTrue(String(data: try audio.handshake(), encoding: .utf8)!.hasPrefix("AIRSIMVWL1 "))
        var payload: [String: Any] = ["pcm_host": "a.example", "pcm_port": 443,
                                     "pcm_secret": credential.encodedSecret, "pcm_tls": true]
        XCTAssertEqual(WatchLocalPCMEndpoint(dictionary: payload)?.usesTLS, true)
        payload.removeValue(forKey: "pcm_tls")
        XCTAssertNil(WatchLocalPCMEndpoint(dictionary: payload), "Never interpret a domain as plaintext")
        payload["pcm_host"] = "192.168.1.2"; payload["pcm_port"] = 7593
        XCTAssertEqual(WatchLocalPCMEndpoint(dictionary: payload)?.usesTLS, false)
        let historical = VoWLANPairingRecord.Endpoint(endpoint)
        let restored = try JSONDecoder().decode(VoWLANPairingRecord.Endpoint.self, from: JSONEncoder().encode(historical))
        XCTAssertEqual(restored.endpoint, endpoint)
    }

    func testTLSControlSendsClientHelloAndNeverDowngradesToPlainHTTP() async throws {
        let listener = try NWListener(using: .tcp, on: .any)
        let listening = expectation(description: "plain test server listening")
        let received = expectation(description: "TLS ClientHello received")
        let queue = DispatchQueue(label: "test.remote-direct.tls")
        listener.stateUpdateHandler = { state in if case .ready = state { listening.fulfill() } }
        listener.newConnectionHandler = { peer in
            peer.start(queue: queue)
            peer.receive(minimumIncompleteLength: 1, maximumLength: 8192) { data, _, _, _ in
                XCTAssertEqual(data?.first, 0x16, "Expected TLS handshake, never a plaintext signed GET")
                received.fulfill()
                // A plaintext impostor cannot satisfy the HTTPS request.
                peer.send(content: Data("HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\n{}".utf8),
                          completion: .contentProcessed { _ in peer.cancel() })
            }
        }
        listener.start(queue: queue)
        defer { listener.cancel() }
        await fulfillment(of: [listening], timeout: 3)
        let port = try XCTUnwrap(listener.port)
        var request = URLRequest(url: URL(string: "https://127.0.0.1:\(port.rawValue)/v1/health")!)
        request.timeoutInterval = 3
        do { _ = try await WiredHTTPTransport().send(request); XCTFail("Accepted plaintext HTTP as TLS") }
        catch {}
        await fulfillment(of: [received], timeout: 3)
    }

    func testRemovedRemoteCandidateCannotReenterDeviceDirectory() async throws {
        let id = "remote-directory-" + UUID().uuidString
        let route = try RemoteDirectConfiguration.route(agentID: id, host: "a.example", controlPort: "443", pcmPort: "7593")
        let endpoint = try XCTUnwrap(route.endpoint)
        defer { VoWLANManualRouteStore.remove(agentID: id); VoWLANPairingRecordStore.remove(agentID: id) }
        let directory = LocalDeviceDirectory(credentials: RemoteTestCredentials(agentID: id, credential: credential),
            healthTransport: { try await self.response($0, agentID: id) })
        try VoWLANManualRouteStore.save(route)
        try await directory.verify(agentID: id, endpoint: endpoint)
        XCTAssertEqual(directory.routes(for: id)?.vowlan, endpoint)
        VoWLANManualRouteStore.removeRemote(agentID: id)
        directory.invalidateRemoteRoute(agentID: id)
        do { try await directory.verify(agentID: id, endpoint: endpoint); XCTFail("Disabled candidate resurrected") }
        catch is CancellationError {} catch { XCTFail("\(error)") }
        XCTAssertNil(directory.api(for: id))
    }

    func testRemoteHealthRequiresNonceProofAndExactAgent() async throws {
        let endpoint = try VoWLANEndpoint(host: "a.example", controlPort: 443, pcmPort: 7593, usesTLS: true)
        let valid = try await VoWLANAuthenticatedHealth.fetch(agentID: "A", endpoint: endpoint, credential: credential) { request in
            XCTAssertEqual(request.url?.scheme, "https")
            XCTAssertEqual(request.url?.path, "/v1/health")
            XCTAssertNotNil(request.value(forHTTPHeaderField: "X-AirSIM-VoWLAN-Signature"))
            return try await self.response(request, agentID: "A")
        }
        XCTAssertEqual(valid.agentID, "A")
        for (id, proof) in [("B", true), ("A", false)] {
            do {
                _ = try await VoWLANAuthenticatedHealth.fetch(agentID: "A", endpoint: endpoint, credential: credential) {
                    try await self.response($0, agentID: id, proof: proof)
                }
                XCTFail("Unauthenticated/misrouted NAS response accepted")
            } catch {
                XCTAssertEqual(error.localizedDescription, VoWLANControllerError.authenticationFailed.localizedDescription) }
        }
    }

    func testConfigureDoesNotPersistFailureOrChangeSelectedDevice() async throws {
        let id = "remote-config-" + UUID().uuidString
        let previousMode = ConnectionModePreference.selected(), previousBinding = AndroidAgentBindingPreference.selected()
        ConnectionModePreference.set(.cloud); AndroidAgentBindingPreference.set("other-device")
        let store = RemoteTestCredentials(agentID: id, credential: credential)
        defer {
            VoWLANManualRouteStore.remove(agentID: id)
            ConnectionModePreference.set(previousMode); AndroidAgentBindingPreference.set(previousBinding)
        }
        let controller = VoWLANController()
        let local = try VoWLANEndpoint(host: "192.168.1.50", controlPort: 7592, pcmPort: 7593)
        VoWLANPairingRecordStore.remember(agentID: id, credential: credential, endpoint: local, deviceName: nil)
        defer { controller.stopBrowsing(); VoWLANPairingRecordStore.remove(agentID: id) }
        let route = try RemoteDirectConfiguration.route(agentID: id, host: "a.example", controlPort: "443", pcmPort: "7593")
        do {
            try await controller.configureRemoteRoute(agentID: id, route: route, credentials: store) { _ in throw URLError(.serverCertificateUntrusted) }
            XCTFail("TLS failure saved")
        } catch {}
        XCTAssertFalse(VoWLANManualRouteStore.routes().contains { $0.agentID == id })
        try await controller.configureRemoteRoute(agentID: id, route: route, credentials: store) { try await self.response($0, agentID: id) }
        XCTAssertTrue(VoWLANManualRouteStore.routes().contains(route))
        XCTAssertTrue(VoWLANManualRouteStore.routes().contains { $0.agentID == id && $0.endpoint == local })
        XCTAssertEqual(AndroidAgentBindingPreference.selected(), "other-device")
        XCTAssertTrue(controller.discoveredAgents.isEmpty, "Cloud-only mode must not start local discovery")
        controller.callInProgress = { true }
        do { try await controller.configureRemoteRoute(agentID: id, route: nil); XCTFail("changed during call") } catch {}
        XCTAssertTrue(VoWLANManualRouteStore.routes().contains(route))
        controller.callInProgress = { false }
        try await controller.configureRemoteRoute(agentID: id, route: nil)
        XCTAssertFalse(VoWLANManualRouteStore.routes().contains { $0.agentID == id && $0.isRemote })
        XCTAssertTrue(VoWLANManualRouteStore.routes().contains { $0.agentID == id && $0.endpoint == local })
    }

    func testDisableWhileVerificationIsInFlightCannotRestoreRemoteRoute() async throws {
        let id = "remote-race-" + UUID().uuidString
        let previous = ConnectionModePreference.selected()
        ConnectionModePreference.set(.cloud)
        let store = RemoteTestCredentials(agentID: id, credential: credential)
        defer { VoWLANManualRouteStore.remove(agentID: id); ConnectionModePreference.set(previous) }
        let controller = VoWLANController(), gate = RemoteHealthGate()
        defer { controller.stopBrowsing() }
        let route = try RemoteDirectConfiguration.route(agentID: id, host: "a.example", controlPort: "443", pcmPort: "7593")
        let entered = expectation(description: "verification suspended")
        let saving = Task {
            try await controller.configureRemoteRoute(agentID: id, route: route, credentials: store) { request in
                entered.fulfill()
                await gate.wait()
                return try await self.response(request, agentID: id)
            }
        }
        await fulfillment(of: [entered], timeout: 3)
        try await controller.configureRemoteRoute(agentID: id, route: nil)
        await gate.release()
        do { try await saving.value; XCTFail("stale validation restored disabled route") } catch is CancellationError {} catch { XCTFail("\(error)") }
        XCTAssertFalse(VoWLANManualRouteStore.routes().contains { $0.agentID == id })
    }
}

private struct RemoteTestCredentials: LocalDeviceCredentialStoring {
    let agentID: String
    let credential: VoWLANCredential
    func load(agentID: String) -> VoWLANCredential? { agentID == self.agentID ? credential : nil }
    func save(_ credential: VoWLANCredential, agentID: String) throws {}
    func remove(agentID: String) {}
    func legacy() -> VoWLANCredential? { nil }
}

private actor RemoteHealthGate {
    private var continuation: CheckedContinuation<Void, Never>?
    private var released = false
    func wait() async {
        if released { return }
        await withCheckedContinuation { continuation = $0 }
    }
    func release() { released = true; continuation?.resume(); continuation = nil }
}

@MainActor
final class CloudStandbyLifecycleRegressionTests: XCTestCase {
    func testAutomaticPathChangeRetriesOnlyTransientFailureAndIgnoresDuplicatePath() async throws {
        let previous = ConnectionModePreference.selected(), binding = AndroidAgentBindingPreference.selected()
        let previousTarget = CloudAgentTargetStore.last()
        let suite = "AirSIMTests.switch.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            ConnectionModePreference.set(previous)
            AndroidAgentBindingPreference.set(binding)
            if let previousTarget { CloudAgentTargetStore.remember(previousTarget) }
            else { CloudAgentTargetStore.forget() }
        }
        ConnectionModePreference.set(.automatic)
        AndroidAgentBindingPreference.set("standby-fixture")
        let online = try status(online: true)
        let observed = expectation(description: "cellular becomes reachable")
        var requests = 0
        let model = AppModel(audioController: AudioSessionController(toneOutput: FixtureToneOutput()),
            pairedDeviceDefaults: defaults, cloudStatusFetcher: {
                requests += 1
                if requests == 1 { throw URLError(.notConnectedToInternet) }
                observed.fulfill()
                return online
            })
        defer { model.vowlan.stopBrowsing(); model.stop() }
        model.vowlan.networkChanged(wifiAvailable: true, route: "wifi")
        model.vowlan.networkChanged(wifiAvailable: false, route: "")
        model.vowlan.networkChanged(wifiAvailable: false, route: "")
        await fulfillment(of: [observed], timeout: 4)
        XCTAssertEqual(requests, 2)
        XCTAssertEqual(model.selectedCloudOnline, true)
        XCTAssertEqual(model.connectionSummary, .cloudOnly)
        XCTAssertNil(model.cloudStatusError)
    }

    func testLocalOnlyAndLockedCallsDoNotStartAutomaticRelayChecks() async throws {
        let previous = ConnectionModePreference.selected()
        defer { ConnectionModePreference.set(previous) }
        ConnectionModePreference.set(.automatic)
        let model = AppModel(audioController: AudioSessionController(toneOutput: FixtureToneOutput()),
            cloudStatusFetcher: {
                XCTFail("Idle network fallback cannot override a manual mode or a call lock")
                throw URLError(.badServerResponse)
            })
        defer { model.stop() }
        model.isOnline = true
        model.vowlan.callInProgress = { true }
        model.vowlan.onNetworkPathChange?()
        XCTAssertTrue(model.isOnline)
        await Task.yield()
        model.vowlan.callInProgress = { false }
        for mode in [AirSIMConnectionMode.vowlan, .localDual, .bluetooth, .cloud] {
            ConnectionModePreference.set(mode)
            model.vowlan.onNetworkPathChange?()
            await Task.yield()
            XCTAssertEqual(ConnectionModePreference.selected(), mode)
        }
    }

    func testKnownTargetDialDoesNotWaitForStatusAndFailedCommandKeepsTarget() async throws {
        let previous = ConnectionModePreference.selected(), binding = AndroidAgentBindingPreference.selected()
        ConnectionModePreference.set(.cloud); AndroidAgentBindingPreference.set(nil)
        defer { ConnectionModePreference.set(previous); AndroidAgentBindingPreference.set(binding) }
        let online = try status(online: true)
        let previousTarget = CloudAgentTargetStore.last()
        defer { if let previousTarget { CloudAgentTargetStore.remember(previousTarget) } else { CloudAgentTargetStore.forget() } }
        var requests = 0, now = Date(), targets: [CloudCommandTarget] = []
        let model = AppModel(audioController: AudioSessionController(toneOutput: FixtureToneOutput()),
            cloudStatusFetcher: {
                requests += 1
                if requests > 1 { throw URLError(.notConnectedToInternet) }
                return online
            }, cloudOutgoingStarter: { number, target, _, _ in
                XCTAssertEqual(number, "fixture")
                targets.append(target)
                throw URLError(.notConnectedToInternet)
            }, cloudStatusNow: { now })
        defer { model.stop() }
        _ = await model.refreshCloudStatusForDiagnostics()
        now.addTimeInterval(600)
        do {
            try await model.callKitStart(number: "fixture")
            XCTFail("the command's own failure must reach the caller")
        } catch { XCTAssertEqual((error as? URLError)?.code, .notConnectedToInternet) }
        XCTAssertEqual(requests, 1, "a known target must not wait for another Relay status round trip")
        XCTAssertEqual(targets, [.init(agentID: "standby-fixture", routingVersion: 1)])
        XCTAssertEqual(model.cloudAgentStatus?.activeAgentID, "standby-fixture")
        XCTAssertEqual(CloudAgentTargetStore.last(), "standby-fixture")
        XCTAssertTrue(model.canStartOutgoingCommand, "a failed attempt must allow a deliberate retry")
        XCTAssertNil(model.pendingOutgoingCall)
    }

    func testForegroundIdleKeepsCloudDeviceCardWithoutRepeatingRelayQuery() async throws {
        let suite = "AirSIMTests.cloud-standby.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let previousTarget = CloudAgentTargetStore.last()
        let previous = ConnectionModePreference.selected(), binding = AndroidAgentBindingPreference.selected()
        defer {
            defaults.removePersistentDomain(forName: suite)
            if let previousTarget { CloudAgentTargetStore.remember(previousTarget) }
            else { CloudAgentTargetStore.forget() }
            ConnectionModePreference.set(previous)
            AndroidAgentBindingPreference.set(binding)
        }
        CloudAgentTargetStore.forget()
        ConnectionModePreference.set(.cloud); AndroidAgentBindingPreference.set(nil)
        var reply = try status(online: true)
        var requests = 0, now = Date()
        let model = AppModel(audioController: AudioSessionController(toneOutput: FixtureToneOutput()),
            pairedDeviceDefaults: defaults, cloudStatusFetcher: { requests += 1; return reply }, cloudStatusNow: { now })
        defer { model.stop() }
        _ = await model.refreshCloudStatusForDiagnostics()
        XCTAssertEqual(model.currentAndroidAgent?.id, "standby-fixture")
        now.addTimeInterval(600)
        XCTAssertEqual(model.pairedAndroidAgents.map(\.id), ["standby-fixture"])
        XCTAssertEqual(model.currentAndroidAgent?.id, "standby-fixture")
        XCTAssertEqual(model.currentAndroidAgent?.cloudOnline, true, "keep the last confirmed observation, not a timed-out absence")
        XCTAssertEqual(DialPadAgentSection.make(mode: .cloud, hasCurrent: model.currentAndroidAgent != nil,
            pairedCount: model.pairedAndroidAgents.count), .current)
        XCTAssertEqual(requests, 1, "reading an idle dial card must not poll Relay")
        reply = try status(online: false)
        _ = await model.refreshCloudStatusForDiagnostics()
        XCTAssertFalse(model.pairedAndroidAgents.contains { $0.cloudOnline }, "a fresh offline observation replaces the cached online result")
        XCTAssertEqual(requests, 2)
    }

    private func status(online: Bool) throws -> CloudAgentStatus {
        try JSONDecoder().decode(CloudAgentStatus.self, from: Data("""
        {"cloud_online":\(online),"active_agent_id":"standby-fixture","cellular_state":"registered",
         "capabilities":{"agent_command_routing":1},"agents":[{"agent_id":"standby-fixture",
         "device_name":"Fixture Android","agent_kind":"standalone","cloud_online":\(online),
         "command_routing_version":1}]}
        """.utf8))
    }

    func testBackgroundAndLongLockDoNotTurnConfirmedCloudStandbyOffline() async throws {
        let previous = ConnectionModePreference.selected(), binding = AndroidAgentBindingPreference.selected()
        ConnectionModePreference.set(.cloud); AndroidAgentBindingPreference.set(nil)
        defer { ConnectionModePreference.set(previous); AndroidAgentBindingPreference.set(binding) }
        let online = try status(online: true)
        var requests = 0, now = Date()
        let model = AppModel(audioController: AudioSessionController(toneOutput: FixtureToneOutput()),
            cloudStatusFetcher: { requests += 1; return online }, cloudStatusNow: { now })
        defer { model.stop() }
        _ = await model.refreshCloudStatusForDiagnostics()
        XCTAssertEqual(model.currentAndroidAgent?.cloudOnline, true)
        model.didEnterBackground()
        XCTAssertEqual(model.currentAndroidAgent?.cloudOnline, true, "background query rearming must not expire a received result")
        now.addTimeInterval(600)
        let deadline = ContinuousClock.now.advanced(by: .seconds(6))
        while model.connectionMessage?.contains("模块云端在线") != true,
              model.connectionMessage?.hasPrefix("模块本地与云端均不可达") != true,
              ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(model.connectionSummary, .cloudOnly)
        XCTAssertEqual(model.cloudAgentStatus?.cloudOnline, true)
        XCTAssertEqual(model.currentAndroidAgent?.cloudOnline, true)
        let state = LiveActivityStateBuilder.make(call: nil, callerName: nil, moduleOnline: false,
            cloudOnline: model.cloudAgentStatus?.cloudOnline == true, transport: .cloud,
            radio: nil, idleStartedAt: now)
        XCTAssertEqual(state.phase, .cloudStandby)
        XCTAssertEqual(requests, 1, "idle background updates must not request Relay again")
    }

    func testFreshOfflineResultReplacesBackgroundOnlineSnapshot() async throws {
        let previous = ConnectionModePreference.selected(), binding = AndroidAgentBindingPreference.selected()
        ConnectionModePreference.set(.cloud); AndroidAgentBindingPreference.set(nil)
        defer { ConnectionModePreference.set(previous); AndroidAgentBindingPreference.set(binding) }
        var reply = try status(online: true)
        let model = AppModel(audioController: AudioSessionController(toneOutput: FixtureToneOutput()),
            cloudStatusFetcher: { reply })
        defer { model.stop() }
        _ = await model.refreshCloudStatusForDiagnostics()
        model.didEnterBackground()
        reply = try status(online: false)
        _ = await model.refreshCloudStatusForDiagnostics()
        XCTAssertEqual(model.connectionSummary, .offline)
        XCTAssertEqual(model.cloudAgentStatus?.cloudOnline, false)
        XCTAssertFalse(model.pairedAndroidAgents.contains { $0.cloudOnline })
    }

    func testFailedExplicitQueryPreservesLastObservationAndReportsProbeError() async throws {
        let previous = ConnectionModePreference.selected(), binding = AndroidAgentBindingPreference.selected()
        ConnectionModePreference.set(.cloud); AndroidAgentBindingPreference.set(nil)
        defer { ConnectionModePreference.set(previous); AndroidAgentBindingPreference.set(binding) }
        let online = try status(online: true)
        var shouldFail = false
        let model = AppModel(audioController: AudioSessionController(toneOutput: FixtureToneOutput()),
            cloudStatusFetcher: {
                if shouldFail { throw URLError(.notConnectedToInternet) }
                return online
            })
        defer { model.stop() }
        _ = await model.refreshCloudStatusForDiagnostics()
        model.didEnterBackground()
        shouldFail = true
        let reply = await model.refreshCloudStatusForDiagnostics()
        XCTAssertNil(reply, "a failed probe must not be returned as a fresh success")
        XCTAssertNotNil(model.cloudStatusError)
        XCTAssertEqual(model.cloudAgentStatus?.activeAgentID, "standby-fixture")
        XCTAssertEqual(model.cloudAgentDirectory?.activeAgentID, "standby-fixture")
        XCTAssertTrue(model.canStartOutgoingCommand, "the saved target stays dialable; the command validates reachability")
    }
}

@MainActor
final class AudioGraphAndVerboseRegressionTests: XCTestCase {
    func testIdenticalSMSFromKnownDevicesRemainDistinctAndDeleteIndependently() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        for withDelivery in [true, false] {
            func message(_ source: String?) throws -> SMSMessage {
                var body: [String: Any] = ["sender":"fixture", "content":"same", "timestamp":1000]
                if withDelivery { body["delivery_id"] = "same-wire-id" }
                if let source { body["source_agent_id"] = source }
                return try JSONDecoder().decode(SMSMessage.self, from: JSONSerialization.data(withJSONObject: body))
            }
            let a = try message("A"), b = try message("B"), legacy = try message(nil)
            XCTAssertNotEqual(a.id, b.id)
            let store = LocalHistoryStore(directoryURL: directory.appendingPathComponent(String(withDelivery)))
            XCTAssertTrue(store.saveMessages([a,b,legacy]))
            XCTAssertEqual(store.loadMessages().count, 3, "unknown legacy provenance must not be guessed")
            XCTAssertTrue(store.deleteMessages(ids: [a.id], from: [a,b,legacy]))
            XCTAssertEqual(Set(store.loadMessages().map(\.id)), [b.id, legacy.id])
            XCTAssertTrue(store.saveMessages([a,b,legacy]))
            XCTAssertEqual(Set(store.loadMessages().map(\.id)), [b.id, legacy.id])
        }
    }

    func testCloudHangupAcceptsAndroidConfirmationWithoutRequiringLegacyModemField() throws {
        let receipt = try JSONDecoder().decode(CloudCallControlReceipt.self, from: Data(
            #"{"command_id":"fixture","status":"completed","result":{"ended":true,"android_confirmed":true}}"#.utf8))
        XCTAssertTrue(receipt.terminationConfirmed)
        XCTAssertEqual(receipt.confirmationPhase, "android_confirmed")
        let rescue = try JSONDecoder().decode(CloudCallControlReceipt.self, from: Data(
            #"{"command_id":"fixture","status":"completed","rescue_command_id":"rescue","result":{"ended":true,"android_confirmed":true}}"#.utf8))
        XCTAssertTrue(rescue.terminationConfirmed)
        XCTAssertEqual(rescue.confirmationPhase, "rescue_android_confirmed")
    }

    func testCloudHangupRequiresCompletedEndedAndPositiveBackendConfirmation() throws {
        for result in [#"{"ended":true,"modem_confirmed":true}"#,
                       #"{"ended":true,"android_confirmed":true}"#] {
            for status in ["pending", "delivered", "failed", "expired"] {
                let data = Data("{\"command_id\":\"fixture\",\"status\":\"\(status)\",\"result\":\(result)}".utf8)
                XCTAssertFalse(try JSONDecoder().decode(CloudCallControlReceipt.self, from: data).terminationConfirmed)
            }
        }
        for result in [#"{"ended":true}"#, #"{"ended":false,"modem_confirmed":true}"#,
                       #"{"modem_confirmed":true}"#, #"{"ended":false,"android_confirmed":true}"#,
                       #"{"ended":true,"android_confirmed":false}"#] {
            let data = Data("{\"command_id\":\"fixture\",\"status\":\"completed\",\"result\":\(result)}".utf8)
            XCTAssertFalse(try JSONDecoder().decode(CloudCallControlReceipt.self, from: data).terminationConfirmed)
        }
        let legacy = try JSONDecoder().decode(CloudCallControlReceipt.self, from: Data(
            #"{"command_id":"fixture","status":"completed","result":{"ended":true,"modem_confirmed":true,"clcc_attempts":2}}"#.utf8))
        XCTAssertTrue(legacy.terminationConfirmed)
        XCTAssertEqual(legacy.confirmationPhase, "modem_confirmed")
    }

    func testLocalOnlySwitchPreservesExistingBluetoothTransport() {
        let old = ConnectionModePreference.selected()
        ConnectionModePreference.set(.bluetooth)
        defer { ConnectionModePreference.set(old) }
        let model = AppModel(audioController: AudioSessionController(toneOutput: FixtureToneOutput()))
        model.setLocalModeEnabled(true)
        XCTAssertEqual(ConnectionModePreference.selected(), .bluetooth)
        XCTAssertFalse(CloudModePreference.isEnabled())
    }

    func testCloudSignalingDoesNotChangeVoWLANMediaMode() {
        let oldMode = ConnectionModePreference.selected()
        let oldSignaling = CloudSignalingPreference.isEnabled()
        ConnectionModePreference.set(.vowlan)
        CloudSignalingPreference.set(false)
        defer {
            ConnectionModePreference.set(oldMode)
            CloudSignalingPreference.set(oldSignaling)
        }
        let model = AppModel(audioController: AudioSessionController(toneOutput: FixtureToneOutput()))
        model.setCloudSignalingEnabled(true)
        XCTAssertEqual(ConnectionModePreference.selected(), .vowlan)
        XCTAssertTrue(CloudSignalingPreference.isEnabled())
        XCTAssertFalse(CloudModePreference.isEnabled())
    }

    func testAuthenticatedMetadataRetainsPeerGenerationAndRejectsWrongOwner() throws {
        let payload = Data(#"{"agent_id":"A","device_name":"Android","agent_kind":"standalone","phone_number":null,"call_generation":41}"#.utf8)
        XCTAssertEqual(try AndroidAgentMetadata.decode(payload, expectedID: "A").callGeneration, 41)
        XCTAssertThrowsError(try AndroidAgentMetadata.decode(payload, expectedID: "B"))
        let legacy = Data(#"{"agent_id":"A","device_name":"Android"}"#.utf8)
        XCTAssertNil(try AndroidAgentMetadata.decode(legacy, expectedID: "A").callGeneration)
        for raw in ["-1", "1.5", "true", "\"41\""] {
            let invalid = Data("{\"agent_id\":\"A\",\"device_name\":\"Android\",\"call_generation\":\(raw)}".utf8)
            XCTAssertThrowsError(try AndroidAgentMetadata.decode(invalid, expectedID: "A"))
        }
    }
    func testCallKitWaitingToneCannotDemoteDuplexAudioToPlayback() throws {
        let tone = FixtureToneOutput()
        let audio = AudioSessionController(toneOutput: tone)
        try audio.prepareForCallKit()
        defer { audio.deactivate() }
        audio.updateCallTone(for: .init(id: "fixture", index: 0, direction: "outgoing", state: "dialing",
            number: nil, startedAt: Date(), updatedAt: Date(), endedAt: nil, missed: false))
        XCTAssertTrue(tone.isPlaying)
        XCTAssertEqual(tone.sessionConfigurations, [false],
            "Waiting tone must not change CallKit's playAndRecord category/activation")
    }

    func testFreshBLEDialUsesAuthenticatedPeerGenerationFloor() async throws {
        let suite = "AirSIMTests.BLEFloor.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(17, forKey: "airsim.voble.call-generation")
        let central = VoBLECallControlProbe()
        central.synchronizeOperation = { 41 }
        var sent: [UInt64] = []
        central.sendOperation = { _, _, generation in
            sent.append(generation)
            return .init(requestID: "accepted", generation: generation, success: true, code: "ok", detail: "")
        }
        let media = VoBLEGATTMediaTransport(writer: VoBLEWriterProbe(canSend: true, maximumLength: 247))
        let calls = VoBLECallCoordinator(central: central, media: media, audio: VoBLEAudioEngine(transport: media), defaults: defaults)
        let call = try await calls.startOutgoing(number: "fixture")
        XCTAssertEqual(call.generation, 42)
        XCTAssertEqual(sent, [42], "Metadata synchronization must not itself place or repeat a call")
    }

    func testHangupDuringBLEGenerationSyncCannotPlaceLateCarrierCall() async throws {
        let suite = "AirSIMTests.BLECancelSync.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let central = VoBLECallControlProbe()
        var resume: CheckedContinuation<UInt64, Never>?
        central.synchronizeOperation = { await withCheckedContinuation { resume = $0 } }
        var sent = 0
        central.sendOperation = { _, _, generation in
            sent += 1
            return .init(requestID: "accepted", generation: generation, success: true, code: "ok", detail: "")
        }
        let media = VoBLEGATTMediaTransport(writer: VoBLEWriterProbe(canSend: true, maximumLength: 247))
        let calls = VoBLECallCoordinator(central: central, media: media, audio: VoBLEAudioEngine(transport: media), defaults: defaults)
        let pending = Task { try await calls.startOutgoing(number: "fixture", operationID: "pending") }
        for _ in 0..<20 { await Task.yield() }
        XCTAssertFalse(calls.cancelPendingOutgoing(callID: "another-call"))
        XCTAssertTrue(calls.cancelPendingOutgoing(callID: "pending"))
        resume?.resume(returning: 41)
        do { _ = try await pending.value; XCTFail("Cancelled sync must not dial") }
        catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertEqual(sent, 0)
    }
    func testLostBLEAckCannotReuseGenerationAfterCoordinatorRecreation() async throws {
        let suite = "AirSIMTests.BLEGeneration.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let central = VoBLECallControlProbe()
        var generations: [UInt64] = []
        central.sendOperation = { _, _, generation in
            generations.append(generation)
            throw URLError(.timedOut) // An ACK can be lost after Android accepts the command.
        }
        let media = VoBLEGATTMediaTransport(writer: VoBLEWriterProbe(canSend: true, maximumLength: 247))
        for _ in 0..<2 {
            let calls = VoBLECallCoordinator(central: central, media: media,
                audio: VoBLEAudioEngine(transport: media), defaults: defaults)
            do { _ = try await calls.startOutgoing(number: "fixture"); XCTFail("Expected lost ACK") }
            catch { XCTAssertEqual((error as? URLError)?.code, .timedOut) }
        }
        XCTAssertEqual(generations, [1, 2], "Each explicit user dial must reserve its generation before transport yields")
    }

    func testRejectedBLEDialSurfacesErrorAndRecordsCatchBeforeRethrow() async throws {
        let suite = "AirSIMTests.BLERejection.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let central = VoBLECallControlProbe()
        central.sendOperation = { _, _, generation in
            .init(requestID: "denied", generation: generation, success: false,
                  code: "stale_generation", detail: "")
        }
        let recorder = AgentVerboseTraceRecorder(initiallyEnabled: true, maxEntries: 20, persistenceURL: nil)
        let media = VoBLEGATTMediaTransport(writer: VoBLEWriterProbe(canSend: true, maximumLength: 247))
        let calls = VoBLECallCoordinator(central: central, media: media, audio: VoBLEAudioEngine(transport: media),
            defaults: defaults, traceRecorder: recorder)
        var visibleError: String?
        calls.onError = { visibleError = $0 }
        do { _ = try await calls.startOutgoing(number: "fixture"); XCTFail("Expected rejection") }
        catch { XCTAssertEqual(error as? VoBLECentralError, .bluetooth("stale_generation")) }
        XCTAssertEqual(visibleError, "stale_generation", "Rollback must not silently swallow the rejection")
        let exported = await recorder.exportText(agentEvents: [])
        XCTAssertTrue(exported.contains("stale_generation"))
        XCTAssertTrue(exported.contains("dial_command"))
        XCTAssertTrue(exported.contains("startOutgoing"))
        XCTAssertNil(calls.currentIdentity)
    }
    func testBLECaptureDoesNotForceTapFormatOrDownclockHardwareOutput() throws {
        let media = VoBLEGATTMediaTransport(writer: VoBLEWriterProbe(canSend: true, maximumLength: 247))
        var reachedTap = false
        var tapHasExplicitFormat = false
        var outputRate: Double = 0
        var mixerRate: Double = 0
        let audio = VoBLEAudioEngine(transport: media, enableVoiceProcessing: { _ in },
            installInputTap: { input, format, _ in
                reachedTap = true
                tapHasExplicitFormat = format != nil
                outputRate = input.engine!.outputNode.inputFormat(forBus: 0).sampleRate
                mixerRate = input.engine!.mainMixerNode.outputFormat(forBus: 0).sampleRate
                throw NSError(domain: "tap-boundary-fixture", code: 1)
            })
        audio.setCallKitAudioActive(true)
        audio.setMediaReady(true)
        XCTAssertTrue(reachedTap)
        XCTAssertFalse(tapHasExplicitFormat, "A VoiceProcessing tap must not renegotiate the I/O bus format")
        XCTAssertGreaterThan(outputRate, 8000, "The 8k codec is not the hardware output format")
        XCTAssertEqual(mixerRate, outputRate)
    }

    func testVerboseFiltersOfferWLANAndBLENotRetiredATUSB() {
        // The actual picker consumes this enum; transport filters must exist.
        let labels = AgentVerboseTraceFilter.allCases.map(\.rawValue)
        XCTAssertTrue(labels.contains("VoWLAN"))
        XCTAssertTrue(labels.contains("VoBLE"))
        XCTAssertFalse(labels.contains("AT"))
        XCTAssertFalse(labels.contains("USB"))
    }

    func testVerboseFailureIncludesSourceAndUnderlyingCodeWithoutSecrets() async {
        let recorder = AgentVerboseTraceRecorder(initiallyEnabled: true, maxEntries: 20, persistenceURL: nil)
        let underlying = NSError(domain: NSOSStatusErrorDomain, code: -10868,
            userInfo: [NSLocalizedDescriptionKey: "unsupported audio format"])
        let error = NSError(domain: "fixture.audio", code: 7,
            userInfo: [NSLocalizedDescriptionKey: "tap failed https://example.invalid/key?token=secret",
                       NSUnderlyingErrorKey: underlying])
        await recorder.recordFailure(category: "voble", phase: "install_tap", error: error,
            file: "AirSIM/VoBLEAudioEngine.swift", function: "startEngine()", line: 123)
        let text = await recorder.exportText(agentEvents: [])
        XCTAssertTrue(text.contains("fixture.audio"))
        XCTAssertTrue(text.contains("-10868"))
        XCTAssertTrue(text.contains("startEngine()"))
        XCTAssertTrue(text.contains("123"))
        XCTAssertFalse(text.contains("token=secret"))
    }
    func testVoiceProcessingIsEnabledBeforeConnectingPlaybackGraph() {
        let media = VoBLEGATTMediaTransport(writer: VoBLEWriterProbe(canSend: true, maximumLength: 247))
        var connectionsAtVoiceProcessing: Int?
        let audio = VoBLEAudioEngine(transport: media, enableVoiceProcessing: { engine in
            connectionsAtVoiceProcessing = engine.attachedNodes.filter { $0 is AVAudioPlayerNode }.reduce(0) {
                $0 + engine.outputConnectionPoints(for: $1, outputBus: 0).count
            }
            // Stop at the OS voice-processing boundary: never start hardware or request a microphone.
            throw NSError(domain: "graph-order-fixture", code: 1)
        })
        audio.setCallKitAudioActive(true)
        audio.setMediaReady(true)
        XCTAssertEqual(connectionsAtVoiceProcessing, 0,
            "Changing VoiceProcessingIO must not reconnect an already fixed-rate playback graph")
        XCTAssertFalse(audio.running)
    }

    func testVerboseLocalRefreshDoesNotPollAgent() async throws {
        let recorder = AgentVerboseTraceRecorder(initiallyEnabled: true, maxEntries: 20, persistenceURL: nil)
        await recorder.recordEvent(source: "ios", category: "voble", phase: "media_admission", title: "fixture")
        let transport = VerboseHTTPBoundary()
        let api = AirSIMAPI(route: .vowlan(endpoint: try VoWLANEndpoint(host: "192.168.31.2", controlPort: 7592, pcmPort: 7593),
            credential: try VoWLANCredential(secret: Data(repeating: 1, count: 32))), transport: transport)
        let model = AgentVerboseTraceViewModel(api: api, recorder: recorder)
        model.enabled = true
        await model.refresh()
        XCTAssertEqual(model.localEntries.count, 1)
        XCTAssertTrue(model.exportText.contains("MEDIA_ADMISSION"))
        XCTAssertEqual(transport.requests, 0, "Viewing local BLE/offline logs must not query HTTP or Relay")
    }

    func testClearingLocalVerboseNeverDeletesAndroidLogs() async throws {
        let recorder = AgentVerboseTraceRecorder(initiallyEnabled: false, maxEntries: 20, persistenceURL: nil)
        await recorder.recordAudioStartup(phase: "failed")
        let transport = VerboseHTTPBoundary()
        let api = AirSIMAPI(route: .vowlan(endpoint: try VoWLANEndpoint(host: "192.168.31.2", controlPort: 7592, pcmPort: 7593),
            credential: try VoWLANCredential(secret: Data(repeating: 1, count: 32))), transport: transport)
        let model = AgentVerboseTraceViewModel(api: api, recorder: recorder)
        await model.clear()
        let remaining = await recorder.snapshot()
        XCTAssertTrue(remaining.isEmpty)
        XCTAssertEqual(transport.requests, 0, "Clear action owns local diagnostics only")
    }

    func testVerboseBLEOfflineNeedsNoAgentAPI() async {
        let recorder = AgentVerboseTraceRecorder(initiallyEnabled: true, maxEntries: 20, persistenceURL: nil)
        await recorder.recordEvent(source: "ios", category: "voble", phase: "engine_ready", title: "蓝牙语音")
        let model = AgentVerboseTraceViewModel(api: nil, recorder: recorder)
        await model.refresh()
        XCTAssertFalse(model.canReadAgent)
        XCTAssertNil(model.errorMessage)
        XCTAssertEqual(model.localEntries.count, 1)
        XCTAssertTrue(model.exportText.contains("蓝牙语音"))
        let document = AgentVerboseTextDocument(text: model.exportText)
        XCTAssertEqual(String(data: Data(document.text.utf8), encoding: .utf8), model.exportText)
    }

    func testVerboseReadsAndroidOnlyOnExplicitRequest() async throws {
        let recorder = AgentVerboseTraceRecorder(initiallyEnabled: true, maxEntries: 20, persistenceURL: nil)
        let transport = VerboseHTTPBoundary()
        let api = AirSIMAPI(route: .vowlan(endpoint: try VoWLANEndpoint(host: "192.168.31.2", controlPort: 7592, pcmPort: 7593),
            credential: try VoWLANCredential(secret: Data(repeating: 1, count: 32))), transport: transport)
        let model = AgentVerboseTraceViewModel(api: api, recorder: recorder)
        await model.refresh()
        XCTAssertEqual(transport.requests, 0)
        await model.readAgent()
        XCTAssertEqual(transport.requests, 1)
        XCTAssertNotNil(model.errorMessage)
        XCTAssertTrue(model.canReadAgent, "A failed manual read must not leave the button busy")
        await model.refresh()
        XCTAssertEqual(transport.requests, 1, "Refreshing local logs must not retry the remote read")
    }
}

private final class VerboseHTTPBoundary: AirSIMHTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var requests: Int { lock.withLock { count } }
    func send(_ request: URLRequest, uploadFileURL: URL?) async throws -> WiredHTTPResponse {
        lock.withLock { count += 1 }
        throw URLError(.notConnectedToInternet)
    }
}

@MainActor
final class SamsungPairingDiscoveryTests: XCTestCase {
    func testBonjourDiscoveryReadsPairingTXTAndFindsFreshSessionAfterRestart() async throws {
        let session = UUID().uuidString
        let key = Curve25519.KeyAgreement.PrivateKey().publicKey.rawRepresentation
        let encodedKey = key.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        let listener = try NWListener(using: .tcp)
        listener.service = NWListener.Service(name: "AirSIM-Test-\(session.prefix(8))", type: "_airsim-pair._tcp",
            txtRecord: NWTXTRecord(["v": "1", "session": session, "key": encodedKey, "pcid": "1",
                "expires": String(Int(Date().addingTimeInterval(120).timeIntervalSince1970 * 1000))]))
        listener.newConnectionHandler = { $0.cancel() }
        let browser = SamsungPairingBrowser()
        defer { browser.stop(); listener.cancel() }
        listener.start(queue: DispatchQueue(label: "AirSIMTests.pairing-advertisement"))
        for round in 0..<2 {
            let discovered = expectation(description: "pairing TXT discovered \(round)")
            let observation = browser.$services.filter { $0.contains(where: { $0.sessionID == session }) }
                .prefix(1).sink { _ in discovered.fulfill() }
            browser.start()
            await fulfillment(of: [discovered], timeout: 8)
            observation.cancel()
            let service = try XCTUnwrap(browser.services.first { $0.sessionID == session })
            XCTAssertEqual(service.serverPublicKey, key)
            XCTAssertTrue(service.supportsPairingClientID)
            browser.stop()
            XCTAssertTrue(browser.services.isEmpty)
        }
    }

    func testSwitchingBackFromManualIgnoresPreviousBrowserCallbacks() async {
        let old = PairingBrowserProbe(), current = PairingBrowserProbe()
        var instances = [old, current]
        let browser = SamsungPairingBrowser { _ in instances.removeFirst() }
        browser.start()
        let lateState = old.stateUpdateHandler
        browser.stop()
        browser.start()
        let ready = expectation(description: "current scan ready")
        let waiting = L10n.effectiveLanguage == .en ? "Waiting for Android pairing announcements…" : "正在等待安卓配对广播…"
        let readyObservation = browser.$stateText.filter { $0 == waiting }
            .prefix(1).sink { _ in ready.fulfill() }
        current.stateUpdateHandler?(.ready)
        await fulfillment(of: [ready], timeout: 1)
        readyObservation.cancel()
        let staleUpdate = expectation(description: "retired scan must not publish")
        staleUpdate.isInverted = true
        let lateObservation = browser.$stateText.dropFirst().sink { _ in staleUpdate.fulfill() }
        lateState?(.cancelled)
        await fulfillment(of: [staleUpdate], timeout: 0.1)
        lateObservation.cancel()
        XCTAssertEqual(browser.stateText, waiting)
        XCTAssertEqual(current.starts, 1)
        XCTAssertEqual(old.cancels, 1)
    }

    func testFailedDiscoveryCanStartFreshInsteadOfKeepingDeadBrowser() async {
        let old = PairingBrowserProbe(), current = PairingBrowserProbe()
        var instances = [old, current]
        let browser = SamsungPairingBrowser { _ in instances.removeFirst() }
        browser.start()
        let failed = expectation(description: "scan failure delivered")
        let failure = L10n.effectiveLanguage == .en ? "Local network scan failed" : "局域网扫描失败"
        let observation = browser.$stateText.filter { $0.hasPrefix(failure) }
            .prefix(1).sink { _ in failed.fulfill() }
        old.stateUpdateHandler?(.failed(.posix(.ENETDOWN)))
        await fulfillment(of: [failed], timeout: 1)
        observation.cancel()
        XCTAssertEqual(old.cancels, 1, "Network.framework failed browsers must be cancelled")
        browser.start()
        XCTAssertEqual(current.starts, 1, "A failed browser cannot discover when started again")
        browser.stop()
    }
    func testEmptyAndSilentScansRetryOnlyTwiceThenAllowManualPairingOrRescan() async {
        let finished = expectation(description: "last scan times out")
        let extra = expectation(description: "no automatic fourth scan")
        extra.isInverted = true
        var instances: [PairingBrowserProbe] = []
        var manuallyRestarted = false
        let browser = SamsungPairingBrowser(timeout: .milliseconds(30), retryDelay: .milliseconds(5)) { _ in
            let probe = PairingBrowserProbe()
            instances.append(probe)
            if instances.count == 3 { probe.onCancel = { finished.fulfill() } }
            if instances.count > 3 && !manuallyRestarted { extra.fulfill() }
            return probe
        }
        browser.start()
        instances.first?.stateUpdateHandler?(.ready)
        instances.first?.browseResultsChangedHandler?([], [])
        await fulfillment(of: [finished], timeout: 2)
        await fulfillment(of: [extra], timeout: 0.1)
        XCTAssertEqual(instances.count, 3)
        XCTAssertTrue(instances.allSatisfy { $0.cancels == 1 && $0.starts == 1 })
        XCTAssertFalse(browser.isScanning)
        XCTAssertTrue(browser.offersManual)
        manuallyRestarted = true
        browser.restart()
        XCTAssertEqual(instances.count, 4)
        XCTAssertFalse(browser.offersManual)
        XCTAssertTrue(browser.isScanning)
        browser.stop()
    }

    func testFailedScanRetriesAndRetiredEventsCannotStopReplacement() async {
        let retried = expectation(description: "failed browser replaced")
        var instances: [PairingBrowserProbe] = []
        let browser = SamsungPairingBrowser(retryDelay: .milliseconds(10)) { _ in
            let probe = PairingBrowserProbe()
            instances.append(probe)
            if instances.count == 2 { retried.fulfill() }
            return probe
        }
        browser.start()
        let old = instances[0]
        old.stateUpdateHandler?(.failed(.posix(.ENETDOWN)))
        await fulfillment(of: [retried], timeout: 1)
        XCTAssertTrue(browser.offersManual)
        XCTAssertEqual(old.cancels, 1)
        let staleUpdate = expectation(description: "late results cannot replace the retry")
        staleUpdate.isInverted = true
        let observation = browser.$stateText.dropFirst().sink { _ in staleUpdate.fulfill() }
        old.browseResultsChangedHandler?([], [])
        old.stateUpdateHandler?(.cancelled)
        await fulfillment(of: [staleUpdate], timeout: 0.1)
        observation.cancel()
        XCTAssertTrue(browser.isScanning)
        browser.stop()
        XCTAssertFalse(browser.offersManual)
        XCTAssertFalse(browser.isScanning)
        XCTAssertEqual(instances.count, 2)
    }

    func testStopDuringRetryDelayCancelsQueuedScan() async {
        let exposed = expectation(description: "fallback while waiting")
        let restarted = expectation(description: "no scan after leaving")
        restarted.isInverted = true
        let probe = PairingBrowserProbe()
        let browser = SamsungPairingBrowser(retryDelay: .milliseconds(75)) { _ in
            if probe.starts > 0 { restarted.fulfill() }
            return probe
        }
        let subscription = browser.$offersManual.filter { $0 }.prefix(1).sink { _ in exposed.fulfill() }
        browser.start()
        probe.stateUpdateHandler?(.failed(.posix(.ENETDOWN)))
        await fulfillment(of: [exposed], timeout: 1)
        subscription.cancel()
        browser.stop()
        await fulfillment(of: [restarted], timeout: 0.2)
        XCTAssertEqual(probe.cancels, 1)
        XCTAssertFalse(browser.offersManual)
    }

    func testDeinitCancelsActiveBrowser() {
        let probe = PairingBrowserProbe()
        var browser: SamsungPairingBrowser? = SamsungPairingBrowser { _ in probe }
        browser?.start()
        browser = nil
        XCTAssertEqual(probe.cancels, 1)
    }

    func testDiscoveryDeduplicatesInterfaceBroadcastsAndRejectsExpiredOrConflictingKeys() throws {
        let now = Date(timeIntervalSince1970: 1_000)
        func candidate(_ name: String, id: String = "session", key: UInt8 = 1, lifetime: TimeInterval = 30) -> SamsungPairingService {
            SamsungPairingService(endpoint: .service(name: name, type: "_airsim-pair._tcp", domain: "local.", interface: nil),
                sessionID: id, serverPublicKey: Data(repeating: key, count: 32), expiresAt: now.addingTimeInterval(lifetime),
                supportsE2ESMS: true, supportsPairingClientID: true)
        }
        let nsd = candidate("AirSIM-Original")
        var hotspot = candidate("AirSIM-Hotspot-1234")
        hotspot.supportsE2ESMS = false
        hotspot.supportsPairingClientID = false
        for items in [[nsd, hotspot], [hotspot, nsd]] {
            let services = SamsungPairingBrowser.activeServices(items + [
                candidate("Old", id: "old", lifetime: 0), candidate("Other", id: "other", lifetime: 60)
            ], now: now)
            XCTAssertEqual(services.map(\.id), ["session", "other"])
            let service = try XCTUnwrap(services.first)
            XCTAssertEqual(service.endpoint, hotspot.endpoint)
            XCTAssertTrue(service.supportsE2ESMS)
            XCTAssertTrue(service.supportsPairingClientID)
        }
        XCTAssertTrue(SamsungPairingBrowser.activeServices([nsd, candidate("Conflict", key: 2)], now: now).isEmpty)
    }

    func testMalformedDiscoveryTXTDoesNotCreateAUsableService() {
        let endpoint = NWEndpoint.hostPort(host: "192.168.49.1", port: 39000)
        let base = ["v": "1", "session": "session", "key": Data(repeating: 1, count: 32).base64EncodedString(),
                    "expires": "2000000000000"]
        for extra in [["session": ""], ["session": String(repeating: "x", count: 129)], ["expires": "inf"],
                      ["expires": "nan"], ["expires": ""], ["key": "AQ=="]] {
            let txt = NWTXTRecord(base.merging(extra) { $1 })
            XCTAssertNil(SamsungPairingBrowser.service(endpoint: endpoint, record: txt))
        }
    }
}

private final class PairingBrowserProbe: SamsungPairingBrowsing {
    var stateUpdateHandler: (@Sendable (NWBrowser.State) -> Void)?
    var browseResultsChangedHandler: (@Sendable (Set<NWBrowser.Result>, Set<NWBrowser.Result.Change>) -> Void)?
    var starts = 0
    var cancels = 0
    var onCancel: (() -> Void)?
    func start(queue: DispatchQueue) { starts += 1 }
    func cancel() { cancels += 1; onCancel?() }
}

@MainActor
final class CallUpdateWorkSchedulerTests: XCTestCase {
    func testEarlyBluetoothHangupAcceptsTerminalIDHandoffWithoutReopeningCall() {
        var store = CallLifecycleStore()
        let uuid = UUID(), now = Date(timeIntervalSince1970: 100)
        func event(_ id: String, _ state: CallLifecycleState,
                   _ source: CallLifecycleSource = .agent) -> CallLifecycleEvent {
            .init(callID: id, callUUID: uuid, generation: 4, state: state,
                  source: source, timestamp: now, traceID: nil, failure: nil)
        }
        XCTAssertTrue(store.apply(event("pending", .connecting)))
        XCTAssertTrue(store.apply(event("pending", .ending, .app)))
        XCTAssertFalse(store.apply(event("telecom", .active), replacingProvisionalCallID: "pending"))
        XCTAssertEqual(store.snapshot.state, .ending)
        XCTAssertTrue(store.apply(event("telecom", .ended), replacingProvisionalCallID: "pending"))
        XCTAssertEqual(store.snapshot.callID, "telecom")
        XCTAssertEqual(store.snapshot.state, .ended)
        XCTAssertFalse(store.apply(event("telecom", .active)))
        XCTAssertFalse(store.apply(event("pending", .active)))
    }

    func testLateBluetoothActivityRecordCannotSurviveHangupOrReplaceNewCall() {
        var store = CallLifecycleStore()
        let uuid = UUID(), now = Date(timeIntervalSince1970: 100)
        let old = CallRecord(id: "old-ble", index: 0, direction: "outgoing", state: "active",
                             number: "10010", startedAt: now, updatedAt: now, endedAt: nil, missed: false)
        func event(_ id: String, _ uuid: UUID, _ state: CallLifecycleState) -> CallLifecycleEvent {
            .init(callID: id, callUUID: uuid, generation: 4, state: state,
                  source: .agent, timestamp: now, traceID: nil, failure: nil)
        }
        XCTAssertTrue(store.apply(event("old-ble", uuid, .active)))
        XCTAssertNotNil(store.presentationRecord(from: old))
        XCTAssertTrue(store.apply(event("old-ble", uuid, .ending)))
        XCTAssertNil(store.presentationRecord(from: old), "Queued active data cannot bypass local hangup intent")
        XCTAssertTrue(store.apply(event("old-ble", uuid, .ended)))
        let state = LiveActivityStateBuilder.make(call: store.presentationRecord(from: old),
            callerName: nil, moduleOnline: true, transport: .bluetooth, radio: nil, idleStartedAt: now)
        XCTAssertEqual(state.phase, .standby)
        XCTAssertEqual(state.callID, "")
        XCTAssertTrue(store.apply(event("new-ble", UUID(), .ringing)))
        XCTAssertNil(store.presentationRecord(from: old), "Old async updates cannot display a replacement's old call")
    }

    func testActivityBuilderNeverTurnsTerminalOrEndingRecordIntoRunningTimer() {
        let now = Date(timeIntervalSince1970: 100)
        for phase in ["ending", "ended", "failed"] {
            let call = CallRecord(id: "finished", index: 0, direction: "outgoing", state: phase,
                                  number: "10010", startedAt: now, updatedAt: now, endedAt: nil, missed: false)
            let state = LiveActivityStateBuilder.make(call: call, callerName: nil, moduleOnline: true,
                transport: .bluetooth, radio: nil, idleStartedAt: now)
            XCTAssertEqual(state.phase, .standby, phase)
            XCTAssertEqual(state.callID, "", phase)
        }
    }

    func testBluetoothBackendIDAdoptionAllowsMatchingEndToClearActivity() {
        var store = CallLifecycleStore()
        let uuid = UUID()
        let now = Date(timeIntervalSince1970: 100)
        func event(_ id: String, _ state: CallLifecycleState) -> CallLifecycleEvent {
            .init(callID: id, callUUID: uuid, generation: 4, state: state,
                  source: .agent, timestamp: now, traceID: nil, failure: nil)
        }
        XCTAssertTrue(store.apply(event("iphone-provisional", .connecting)))
        XCTAssertTrue(store.apply(event("android-telecom", .active),
                                  replacingProvisionalCallID: "iphone-provisional"))
        XCTAssertEqual(store.snapshot.callID, "android-telecom")
        XCTAssertTrue(store.apply(event("android-telecom", .ended)))
        XCTAssertFalse(store.snapshot.state.representsCall,
                       "A matching Bluetooth hangup must clear the activity's call source")
        XCTAssertFalse(store.apply(event("iphone-provisional", .active)))
        XCTAssertFalse(store.apply(event("android-telecom", .active)))
    }

    func testBluetoothIdentityAdoptionCannotReplaceAnotherCallOrUndoHangup() {
        let uuid = UUID(), now = Date(timeIntervalSince1970: 100)
        func event(_ id: String, _ idUUID: UUID, _ generation: UInt64,
                   _ state: CallLifecycleState) -> CallLifecycleEvent {
            .init(callID: id, callUUID: idUUID, generation: generation, state: state,
                  source: .agent, timestamp: now, traceID: nil, failure: nil)
        }
        var store = CallLifecycleStore()
        XCTAssertTrue(store.apply(event("pending", uuid, 4, .connecting)))
        XCTAssertFalse(store.apply(event("real", UUID(), 4, .active), replacingProvisionalCallID: "pending"))
        XCTAssertFalse(store.apply(event("real", uuid, 5, .active), replacingProvisionalCallID: "pending"))
        XCTAssertFalse(store.apply(event("real", uuid, 4, .active), replacingProvisionalCallID: "wrong"))
        XCTAssertEqual(store.snapshot.callID, "pending")
        XCTAssertTrue(store.apply(event("pending", uuid, 4, .ending)))
        XCTAssertFalse(store.apply(event("real", uuid, 4, .active), replacingProvisionalCallID: "pending"))
        XCTAssertEqual(store.snapshot.state, .ending)
    }

    func testPairingCryptoAndCredentialIOStayOffMainThread() async throws {
        let store = PairingThreadProbe()
        let worker = VoBLEPairingWorker(store: store)
        let androidPrivate = Curve25519.KeyAgreement.PrivateKey()
        let prepared = try await worker.prepare(identity: "fixture",
            androidPublic: androidPrivate.publicKey.rawRepresentation,
            androidNonce: Data(repeating: 7, count: 32))
        let remote = try VoBLESessionAuthenticator.derivePairing(
            privateKey: androidPrivate.rawRepresentation,
            peerPublicKey: prepared.publicKey, transcript: prepared.transcript)
        XCTAssertEqual(remote, prepared.material)
        try await worker.save(VoBLEStoredPeer(identity: "fixture",
            pairingKey: prepared.material.pairingKey, createdAt: Date()))
        XCTAssertEqual(store.observedMainThread, [false, false])
    }

    func testExplicitBluetoothUsesEventsInsteadOfInheritedHTTPPolling() {
        XCTAssertFalse(AppRefreshPolicy.shouldRunAgentPolling(mode: .bluetooth))
        XCTAssertTrue(AppRefreshPolicy.shouldRunAgentPolling(mode: .vowlan))
        XCTAssertTrue(AppRefreshPolicy.shouldRunAgentPolling(mode: .automatic))
        XCTAssertTrue(AppRefreshPolicy.shouldRunAgentPolling(mode: .cloud))
    }

    func testScreenLockPreservesSystemReconnectButForegroundHasDeadline() {
        XCTAssertFalse(VoBLEConnectionTimeoutPolicy.shouldExpire(state: .connecting, enabled: true,
            elapsed: 120, isBackground: true, systemReconnecting: false))
        XCTAssertFalse(VoBLEConnectionTimeoutPolicy.shouldExpire(state: .connecting, enabled: true,
            elapsed: 120, isBackground: true, systemReconnecting: true))
        XCTAssertTrue(VoBLEConnectionTimeoutPolicy.shouldExpire(state: .connecting, enabled: true,
            elapsed: 8, isBackground: false, systemReconnecting: false))
    }

    func testOldBluetoothSubscriptionCannotFailReplacementWithSameUUID() {
        let uuid = CBUUID(string: "7e57a002-7a17-4d9f-9a3c-41a17b1e0001")
        let old = CBMutableCharacteristic(type: uuid, properties: .indicate, value: nil, permissions: .readable)
        let current = CBMutableCharacteristic(type: uuid, properties: .indicate, value: nil, permissions: .readable)
        XCTAssertFalse(VoBLECharacteristicCallbackPolicy.accepts(old, current: [current]))
        XCTAssertTrue(VoBLECharacteristicCallbackPolicy.accepts(current, current: [current]))
        XCTAssertFalse(VoBLECharacteristicCallbackPolicy.accepts(old, current: [nil]))
    }

    func testInvalidatedBluetoothServicesRequireFreshSubscriptionsAndAuthentication() {
        var reducer = VoBLEConnectionReducer()
        reducer.apply(.discovered(UUID()))
        reducer.apply(.connected)
        reducer.apply(.characteristicsReady)
        reducer.apply(.controlSubscription(true))
        reducer.apply(.authenticated(identity: "fixture"))
        XCTAssertEqual(reducer.state, .ready)
        reducer.apply(.servicesInvalidated)
        XCTAssertNil(reducer.authenticatedIdentity)
        XCTAssertEqual(reducer.state, .connected)
        reducer.apply(.authenticated(identity: "fixture"))
        XCTAssertNotEqual(reducer.state, .ready)
        reducer.apply(.characteristicsReady)
        XCTAssertNotEqual(reducer.state, .ready)
        reducer.apply(.controlSubscription(true))
        XCTAssertEqual(reducer.state, .ready)
    }

    func testCancelledPollDoesNotCancelSingleFlightAudioRegistration() async {
        let coordinator = LocalCallAudioStartupCoordinator()
        let waiting = expectation(description: "registration pending")
        var release: CheckedContinuation<Void, Never>?
        var outcome: LocalCallAudioStartupOutcome?
        var rollbacks: [LocalCallAudioRollbackReason] = []
        var starts = 0
        let poll = Task {
            await coordinator.run {
                starts += 1
                outcome = await LocalCallAudioStartupCoordinator.start(
                    activatePhoneAudio: { true },
                    registerAgentAudio: {
                        await withCheckedContinuation { release = $0; waiting.fulfill() }
                        return .registered
                    }, rollbackPhoneAudio: { rollbacks.append($0) })
            }
        }
        await fulfillment(of: [waiting], timeout: 2)
        poll.cancel()
        let callbackEntered = expectation(description: "CallKit callback joins startup")
        let callKit = Task {
            callbackEntered.fulfill()
            await coordinator.run { starts += 1 }
        }
        await fulfillment(of: [callbackEntered], timeout: 2)
        release?.resume()
        await poll.value
        await callKit.value
        XCTAssertEqual(outcome, .started)
        XCTAssertTrue(rollbacks.isEmpty)
        XCTAssertEqual(starts, 1, "CallKit and polling must share one audio startup")
    }

    func testExplicitAudioCancellationRollsBackLateRegistration() async {
        let coordinator = LocalCallAudioStartupCoordinator()
        let waiting = expectation(description: "registration pending")
        var release: CheckedContinuation<Void, Never>?
        var outcome: LocalCallAudioStartupOutcome?
        var rollbacks: [LocalCallAudioRollbackReason] = []
        let callback = Task {
            await coordinator.run {
                outcome = await LocalCallAudioStartupCoordinator.start(
                    activatePhoneAudio: { true },
                    registerAgentAudio: {
                        await withCheckedContinuation { release = $0; waiting.fulfill() }
                        return .registered
                    }, rollbackPhoneAudio: { rollbacks.append($0) })
            }
        }
        await fulfillment(of: [waiting], timeout: 2)
        coordinator.cancel()
        release?.resume()
        await callback.value
        XCTAssertEqual(outcome, .callNoLongerActive)
        XCTAssertEqual(rollbacks, [.taskCancelled])
    }

    func testCancelledStartupHandsOffToOneReplacementAfterCleanup() async {
        let coordinator = LocalCallAudioStartupCoordinator()
        let oldWaiting = expectation(description: "old startup pending")
        let newEntered = expectation(description: "replacement callers entered")
        newEntered.expectedFulfillmentCount = 2
        let newStarted = expectation(description: "replacement started")
        var releaseOld: CheckedContinuation<Void, Never>?
        var releaseNew: CheckedContinuation<Void, Never>?
        var cleanedUp = false
        var starts = 0
        let old = Task {
            await coordinator.run {
                await withCheckedContinuation { releaseOld = $0; oldWaiting.fulfill() }
                cleanedUp = true
            }
        }
        await fulfillment(of: [oldWaiting], timeout: 2)
        coordinator.cancel()
        let replacements = (0..<2).map { _ in Task {
            newEntered.fulfill()
            await coordinator.run {
                XCTAssertTrue(cleanedUp, "New audio must not overlap old rollback")
                starts += 1
                await withCheckedContinuation { releaseNew = $0; newStarted.fulfill() }
            }
        } }
        await fulfillment(of: [newEntered], timeout: 2)
        XCTAssertEqual(starts, 0)
        releaseOld?.resume()
        await fulfillment(of: [newStarted], timeout: 2)
        await old.value
        let lateEntered = expectation(description: "late observer joins replacement")
        let late = Task {
            lateEntered.fulfill()
            await coordinator.run { starts += 1 }
        }
        await fulfillment(of: [lateEntered], timeout: 2)
        releaseNew?.resume()
        for replacement in replacements { await replacement.value }
        await late.value
        XCTAssertEqual(starts, 1, "Cancelled startup must neither swallow nor duplicate replacement")
    }

    func testCancelledReplacementWaiterCannotReviveAudio() async {
        let coordinator = LocalCallAudioStartupCoordinator()
        let oldWaiting = expectation(description: "old startup pending")
        let newEntered = expectation(description: "replacement waiting")
        var release: CheckedContinuation<Void, Never>?
        var starts = 0
        let old = Task {
            await coordinator.run {
                await withCheckedContinuation { release = $0; oldWaiting.fulfill() }
            }
        }
        await fulfillment(of: [oldWaiting], timeout: 2)
        coordinator.cancel()
        let replacement = Task {
            newEntered.fulfill()
            await coordinator.run { starts += 1 }
        }
        await fulfillment(of: [newEntered], timeout: 2)
        replacement.cancel()
        release?.resume()
        await old.value
        await replacement.value
        XCTAssertEqual(starts, 0)
        await coordinator.run { starts += 1 }
        XCTAssertEqual(starts, 1, "A later valid request must still start")
    }

    func testRepeatedStartupCancellationHandsOffWithoutLosingRequests() async {
        let coordinator = LocalCallAudioStartupCoordinator()
        var starts = 0
        for _ in 0..<3 {
            let waiting = expectation(description: "startup pending")
            let entered = expectation(description: "replacement waiting")
            var release: CheckedContinuation<Void, Never>?
            let old = Task {
                await coordinator.run {
                    await withCheckedContinuation { release = $0; waiting.fulfill() }
                }
            }
            await fulfillment(of: [waiting], timeout: 2)
            coordinator.cancel()
            let replacement = Task {
                entered.fulfill()
                await coordinator.run { starts += 1 }
            }
            await fulfillment(of: [entered], timeout: 2)
            release?.resume()
            await old.value
            await replacement.value
        }
        XCTAssertEqual(starts, 3)
    }

    func testEndedCallCannotRegisterAfterPhoneActivationReturns() async throws {
        var current = true
        var registrations = 0
        var rollbacks = 0
        let result = await LocalCallAudioStartupCoordinator.start(
            invalidationReason: { current ? nil : .callNotActive },
            activatePhoneAudio: { current = false; return true },
            registerAgentAudio: { registrations += 1; return .registered },
            rollbackPhoneAudio: { _ in rollbacks += 1 }
        )
        XCTAssertEqual(result, .callNoLongerActive)
        XCTAssertEqual(registrations, 0)
        XCTAssertEqual(rollbacks, 1)
    }

    func testEndedCallCannotLockRouteAfterRegistrationReturns() async throws {
        var current = true
        var rollbacks = 0
        let result = await LocalCallAudioStartupCoordinator.start(
            invalidationReason: { current ? nil : .callNotActive }, activatePhoneAudio: { true },
            registerAgentAudio: { current = false; return .registered },
            rollbackPhoneAudio: { _ in rollbacks += 1 }
        )
        XCTAssertEqual(result, .callNoLongerActive)
        XCTAssertEqual(rollbacks, 1)
    }

    func testAudioStartupTraceSurvivesDisabledVerboseWithoutCallIdentifiers() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let file = directory.appendingPathComponent("audio-trace.json")
        defer { try? FileManager.default.removeItem(at: directory) }
        let recorder = AgentVerboseTraceRecorder(initiallyEnabled: false, maxEntries: 10, persistenceURL: file)
        await recorder.recordAudioStartup(phase: "engine_ready", elapsedMilliseconds: 180)
        await recorder.recordAudioStartup(phase: "call_id=private")
        let restored = AgentVerboseTraceRecorder(initiallyEnabled: false, maxEntries: 10, persistenceURL: file)
        let entries = await restored.snapshot()
        XCTAssertEqual(entries.count, 1)
        XCTAssertEqual(entries.first?.category, "call-audio")
        XCTAssertEqual(entries.first?.elapsedMilliseconds, 180)
        XCTAssertEqual(entries.first?.fields, ["phase": "engine_ready"])
    }

    func testAudioRollbackReasonPersistsWithoutVerboseOrPrivateIdentifiers() async {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let file = directory.appendingPathComponent("rollback-trace.json")
        defer { try? FileManager.default.removeItem(at: directory) }
        let recorder = AgentVerboseTraceRecorder(initiallyEnabled: false, maxEntries: 10, persistenceURL: file)
        await recorder.recordAudioStartup(phase: "rollback", rollbackReason: .routeChanged)
        let restored = AgentVerboseTraceRecorder(initiallyEnabled: false, maxEntries: 10, persistenceURL: file)
        let entries = await restored.snapshot()
        XCTAssertEqual(entries.map(\.fields), [["phase": "rollback", "reason": "route_changed"]])
    }

    func testSlowSupplementalWorkCannotDelayToneStopOrAudioStartup() async {
        let scheduler = CallUpdateWorkScheduler()
        let waiting = expectation(description: "supplemental network request is pending")
        var release: CheckedContinuation<Void, Never>?
        var tonePlaying = true
        var audioStarted = false
        let operation = Task {
            await scheduler.process(isCurrent: { true }, synchronizeCall: { tonePlaying = false },
                updateAudio: { audioStarted = true }, updateSupplemental: { _ in
                    await withCheckedContinuation { release = $0; waiting.fulfill() }
                })
        }
        await fulfillment(of: [waiting], timeout: 2)
        XCTAssertFalse(tonePlaying, "connected call must stop waiting tone before a slow cloud request completes")
        XCTAssertTrue(audioStarted, "VoWLAN audio startup must not wait for registration or Live Activity")
        release?.resume()
        await operation.value
        scheduler.cancel()
    }

    func testPollingCoalescesSupplementalRequestsButStillProcessesAudio() async {
        let scheduler = CallUpdateWorkScheduler()
        let waiting = expectation(description: "one supplemental request started")
        var release: CheckedContinuation<Void, Never>?
        var starts = 0
        var audioUpdates = 0
        await scheduler.process(isCurrent: { true }, synchronizeCall: {}, updateAudio: { audioUpdates += 1 },
            updateSupplemental: { _ in
                starts += 1
                await withCheckedContinuation { release = $0; waiting.fulfill() }
            })
        await fulfillment(of: [waiting], timeout: 2)
        await scheduler.process(isCurrent: { true }, synchronizeCall: {}, updateAudio: { audioUpdates += 1 },
            updateSupplemental: { _ in starts += 1 })
        XCTAssertEqual(starts, 1, "slow metadata must not create one new cloud task per poll")
        XCTAssertEqual(audioUpdates, 2, "new call-state updates must not be blocked by pending metadata")
        scheduler.cancel()
        release?.resume()
    }

    func testHangupInvalidatesLateSupplementalResultsEvenIfNetworkIgnoresCancellation() async {
        let scheduler = CallUpdateWorkScheduler()
        let waiting = expectation(description: "old request pending")
        let finished = expectation(description: "old callback resumed")
        var release: CheckedContinuation<Void, Never>?
        var displayedOldCall = false
        await scheduler.process(isCurrent: { true }, synchronizeCall: {}, updateAudio: {},
            updateSupplemental: { isCurrent in
                await withCheckedContinuation { release = $0; waiting.fulfill() }
                if isCurrent() { displayedOldCall = true }
                finished.fulfill()
            })
        await fulfillment(of: [waiting], timeout: 2)
        scheduler.cancel()
        release?.resume()
        await fulfillment(of: [finished], timeout: 2)
        XCTAssertFalse(displayedOldCall, "late cloud result cannot revive a hung-up call")
    }

    func testStaleCallCannotStartAudioOrSupplementalWork() async {
        let scheduler = CallUpdateWorkScheduler()
        var operations = 0
        await scheduler.process(isCurrent: { false }, synchronizeCall: { operations += 1 },
            updateAudio: { operations += 1 }, updateSupplemental: { _ in operations += 1 })
        await Task.yield()
        XCTAssertEqual(operations, 0)
        scheduler.cancel()
    }

    func testCancelDuringAudioStartDoesNotScheduleOldSupplementalWork() async {
        let scheduler = CallUpdateWorkScheduler()
        let waiting = expectation(description: "audio startup suspended")
        var release: CheckedContinuation<Void, Never>?
        var supplementalUpdates = 0
        let operation = Task {
            await scheduler.process(isCurrent: { true }, synchronizeCall: {}, updateAudio: {
                await withCheckedContinuation { release = $0; waiting.fulfill() }
            }, updateSupplemental: { _ in supplementalUpdates += 1 })
        }
        await fulfillment(of: [waiting], timeout: 2)
        scheduler.cancel()
        release?.resume()
        await operation.value
        for _ in 0..<5 { await Task.yield() }
        XCTAssertEqual(supplementalUpdates, 0, "hangup during startup must invalidate the whole old update")
        scheduler.cancel()
    }

    func testSynchronousEndIntentStopsAudioBeforeItCanStart() async {
        let scheduler = CallUpdateWorkScheduler()
        var current = true
        var audioStarts = 0
        await scheduler.process(isCurrent: { current }, synchronizeCall: { current = false },
            updateAudio: { audioStarts += 1 }, updateSupplemental: { _ in })
        XCTAssertEqual(audioStarts, 0, "an end intent during call synchronization must prevent audio startup")
        scheduler.cancel()
    }
}

final class CloudAgentRoutingTests: XCTestCase {
    private func status(_ agents: String, capabilities: String = #", "capabilities":{"agent_command_routing":1}"#) throws -> CloudAgentStatus {
        try JSONDecoder().decode(CloudAgentStatus.self, from: Data((#"{"cloud_online":true,"active_agent_id":"B","agents":\#(agents)\#(capabilities)}"#).utf8))
    }
    func testBoundAgentSurvivesOtherAgentsLatestHeartbeat() throws {
        let s = try status(#"[{"agent_id":"A","cloud_online":true,"command_routing_version":1},{"agent_id":"B","cloud_online":true,"command_routing_version":1}]"#)
        let target = try CloudAgentRouting.select(boundAgentID:"A", agents:s.agents, relayRoutingVersion:s.commandRoutingVersion)
        XCTAssertEqual(target.agentID,"A")
        XCTAssertThrowsError(try CloudAgentRouting.select(boundAgentID:nil,agents:s.agents,relayRoutingVersion:1))
        XCTAssertThrowsError(try CloudAgentRouting.select(boundAgentID:"offline",agents:s.agents,relayRoutingVersion:1))
        XCTAssertThrowsError(try CloudAgentRouting.select(boundAgentID:"A",agents:s.agents,relayRoutingVersion:nil))
        let body = target.addingRouting(to:["command_id":"synthetic-command"])
        XCTAssertEqual(body["target_agent_id"],"A")
        XCTAssertEqual(body["command_id"],"synthetic-command")
    }
    func testStaleCloudAgentCanStillBeUsedForDialTarget() throws {
        let s = try status(#"[{"agent_id":"A","cloud_online":false,"command_routing_version":1}]"#)
        XCTAssertThrowsError(try CloudAgentRouting.select(
            boundAgentID: "A", agents: s.agents, relayRoutingVersion: 1))
        let target = try CloudAgentRouting.select(
            boundAgentID: "A", agents: s.agents, relayRoutingVersion: 1,
            requireOnline: false)
        XCTAssertEqual(target.agentID, "A")
    }

    func testLegacyCapabilitiesCannotCreateNewActions() throws {
        let old = try status(#"[{"agent_id":"A","cloud_online":true}]"#,capabilities:"")
        XCTAssertNil(old.commandRoutingVersion)
        XCTAssertThrowsError(try CloudAgentRouting.select(boundAgentID:"A",agents:old.agents,relayRoutingVersion:1))
    }
    func testShortResultPollingRemainsBounded() {
        XCTAssertEqual(CloudAgentRouting.resultDelay(attempt:0),0.5)
        XCTAssertEqual(CloudAgentRouting.resultDelay(attempt:1),1)
        XCTAssertEqual(CloudAgentRouting.resultDelay(attempt:10),2)
    }
    func testDTMFGenerationIsEncodedAsNumber() throws {
        let call = IncomingVoIPCall(bluetoothCallID:"fixture",uuid:UUID(),generation:7,number:nil)
        let fields = CloudAgentRouting.callIdentity(call)
        let data = try JSONSerialization.data(withJSONObject:fields)
        let decoded = try XCTUnwrap(JSONSerialization.jsonObject(with:data) as? [String:Any])
        XCTAssertEqual(decoded["generation"] as? Int,7)
        XCTAssertNil(decoded["generation"] as? String)
    }
    func testIncomingSourceIsNeverInferredFromSelection() throws {
        var payload:[AnyHashable:Any] = ["event":"incoming_call","call_id":"synthetic-call","call_uuid":"c87f982a-1750-4f03-9a96-6553e454f522"]
        XCTAssertNil(try IncomingVoIPCall(userInfo:payload).agentID)
        payload["agent_id"]="A"
        XCTAssertEqual(try IncomingVoIPCall(userInfo:payload).agentID,"A")
    }
    @MainActor func testResultPollingStopsAtTerminalOrCancellation() async throws {
        var requests = 0
        let value: String = try await CloudAgentRouting.poll(timeout:1, request:{ requests += 1; return "completed" }, isTerminal:{ $0 == "completed" })
        XCTAssertEqual(value,"completed"); XCTAssertEqual(requests,1)
        let task = Task { @MainActor in
            try await CloudAgentRouting.poll(timeout:1, request:{ requests += 1; return "pending" }, isTerminal:{ _ in false })
        }
        task.cancel()
        do { _ = try await task.value; XCTFail("cancelled poll returned") }
        catch is CancellationError {} catch { XCTFail("wrong cancellation error") }
        XCTAssertEqual(requests,1)
    }
}

final class WatchAgentRoutingTests: XCTestCase {
    func testWatchPushAndOutgoingCopiesKeepSourceAgentAndGeneration() throws {
        let payload:[String:Any] = ["event":"incoming_call", "call_id":"synthetic-call-A",
            "call_uuid":"c87f982a-1750-4f03-9a96-6553e454f522", "agent_id":"android-A", "generation":7,
            "call_secret":String(repeating:"x",count:32),
            "media_url":"wss://relay.example/v1/calls/c87f982a-1750-4f03-9a96-6553e454f522/connect"]
        let call = try WatchVoIPCall(userInfo:payload)
        XCTAssertEqual(call.agentID,"android-A"); XCTAssertEqual(call.generation,7)
        let control = call.controlMessage(action:"end")
        XCTAssertEqual(control["call_id"] as? String,"synthetic-call-A")
        XCTAssertEqual(control["agent_id"] as? String,"android-A")
        XCTAssertEqual(control["generation"] as? UInt64,7)
        let outgoing = try WatchVoIPCall(outgoingReply:payload)
        XCTAssertEqual(outgoing.agentID,call.agentID); XCTAssertEqual(outgoing.generation,7)
        let endpoint = try XCTUnwrap(WatchLocalPCMEndpoint(dictionary:["pcm_host":"192.168.1.2","pcm_port":18080,"pcm_secret":Data(repeating:1,count:32).base64EncodedString()]))
        XCTAssertEqual(outgoing.usingLocalMedia(endpoint).agentID,"android-A")
        var legacy=payload;legacy.removeValue(forKey:"agent_id");legacy.removeValue(forKey:"generation")
        XCTAssertNil(try WatchVoIPCall(userInfo:legacy).agentID)
        XCTAssertEqual(try WatchVoIPCall(userInfo:legacy).generation,1)
    }
}

final class VoWLANReprobeDisplayTests: XCTestCase {
    @MainActor
    func testRepeatedLossAfterRediscoveryCanAlwaysRearm() async throws {
        let timer = VoWLANDisappearanceCheck()
        var checks = 0
        for cycle in 1...3 {
            timer.schedule { XCTFail("A rediscovered endpoint must not be probed by the old timer") }
            let cancelled = try XCTUnwrap(timer.pending)
            timer.cancel()
            XCTAssertNil(timer.pending)
            timer.schedule(after: .zero) { checks += 1 }
            let replacement = try XCTUnwrap(timer.pending)
            timer.schedule(after: .zero) { XCTFail("Duplicate empty snapshot") }
            XCTAssertEqual(timer.pending, replacement)
            await cancelled.value
            await replacement.value
            XCTAssertEqual(checks, cycle)
            XCTAssertNil(timer.pending)
        }
    }

    @MainActor
    func testFinishedProbeDoesNotClearNewDisappearance() async throws {
        let timer = VoWLANDisappearanceCheck()
        timer.schedule(after: .zero) {
            XCTAssertNil(timer.pending)
            timer.schedule { XCTFail("Pending check should be cancelled by browser stop") }
        }
        let first = try XCTUnwrap(timer.pending)
        await first.value
        let second = try XCTUnwrap(timer.pending)
        timer.cancel()
        await second.value
        XCTAssertTrue(second.isCancelled)
        XCTAssertNil(timer.pending)
    }

    func testRediscoveryPreservesVerifiedStateAfterFreshnessWindow() throws {
        let endpoint = try VoWLANEndpoint(host: "192.168.78.1", controlPort: 8581, pcmPort: 8582)
        let other = try VoWLANEndpoint(host: "192.168.78.2", controlPort: 8581, pcmPort: 8582)
        let stale = VoWLANAvailability.verified(endpoint, at: Date().addingTimeInterval(-11))
        XCTAssertFalse(stale.isReady())
        XCTAssertTrue(VoWLANReprobeDisplayPolicy.preservesVerified(stale, for: endpoint, identityResolved: true))
        XCTAssertFalse(VoWLANReprobeDisplayPolicy.preservesVerified(stale, for: other, identityResolved: true))
        XCTAssertFalse(VoWLANReprobeDisplayPolicy.preservesVerified(stale, for: endpoint, identityResolved: false))
        XCTAssertFalse(VoWLANReprobeDisplayPolicy.preservesVerified(
            .discovered(endpoint, at: Date()), for: endpoint, identityResolved: true))
        XCTAssertFalse(VoWLANReprobeDisplayPolicy.preservesVerified(
            .unavailable("failed probe"), for: endpoint, identityResolved: true))
        XCTAssertFalse(stale.isReady(), "Refreshing the display must not extend proof freshness")
    }
}

final class VoWLANNetworkRecoveryTests: XCTestCase {
    func testOnlyCellularAutomaticDialWithCloudTargetSkipsPendingProbes() {
        var path = VoWLANNetworkPathGate()
        XCTAssertTrue(path.shouldAwaitDiscovery(mode: .automatic, cloudTargetKnown: true))
        _ = path.observe(available: true, route: "wifi-A")
        XCTAssertTrue(path.shouldAwaitDiscovery(mode: .automatic, cloudTargetKnown: true))
        _ = path.observe(available: false, route: "")
        XCTAssertFalse(path.shouldAwaitDiscovery(mode: .automatic, cloudTargetKnown: true))
        XCTAssertTrue(path.shouldAwaitDiscovery(mode: .automatic, cloudTargetKnown: false))
        XCTAssertTrue(path.shouldAwaitDiscovery(mode: .vowlan, cloudTargetKnown: true))
        XCTAssertTrue(path.shouldAwaitDiscovery(mode: .localDual, cloudTargetKnown: true))
        XCTAssertFalse(path.shouldAwaitDiscovery(mode: .cloud, cloudTargetKnown: true))
        XCTAssertFalse(path.shouldAwaitDiscovery(mode: .bluetooth, cloudTargetKnown: true))
        XCTAssertEqual(DialRouteSelector.preferred(mode: .automatic, vowlanReady: true,
            bluetoothReady: false, cloudReady: true), .vowlan, "An authenticated VPN is still eligible")
        _ = path.observe(available: true, route: "wifi-B")
        XCTAssertTrue(path.shouldAwaitDiscovery(mode: .automatic, cloudTargetKnown: true))
    }

    @MainActor
    func testWiFiLossDuringCallIsReconciledOnceWhenIdle() async {
        let previous = ConnectionModePreference.selected()
        defer { ConnectionModePreference.set(previous) }
        ConnectionModePreference.set(.automatic)
        let controller = VoWLANController()
        defer { controller.stopBrowsing() }
        let idle = expectation(description: "release old path after call")
        var locked = true, notifications = [Bool]()
        controller.callInProgress = { locked }
        controller.onNetworkPathChange = {
            notifications.append(locked)
            if !locked { idle.fulfill() }
        }
        controller.networkChanged(wifiAvailable: true, route: "wifi")
        controller.networkChanged(wifiAvailable: false, route: "")
        controller.networkChanged(wifiAvailable: false, route: "")
        XCTAssertEqual(notifications, [true])
        locked = false
        await fulfillment(of: [idle], timeout: 4)
        XCTAssertEqual(notifications, [true, false])
    }

    func testSameStatusNewGatewayNeedsRecoveryButDuplicateDoesNot() {
        var path = VoWLANNetworkPathGate()
        XCTAssertFalse(path.observe(available: true, route: "synthetic-wifi-A"))
        XCTAssertFalse(path.observe(available: true, route: "synthetic-wifi-A"))
        XCTAssertTrue(path.observe(available: true, route: "synthetic-wifi-B"))
        XCTAssertFalse(path.observe(available: true, route: "synthetic-wifi-B"))
        XCTAssertTrue(path.observe(available: false, route: ""))
        XCTAssertFalse(path.observe(available: false, route: ""))
        XCTAssertTrue(path.observe(available: true, route: "synthetic-wifi-B"))
    }
    func testDuplicateSnapshotKeepsPendingNetworkRecoveryToken() {
        var path = VoWLANNetworkPathGate()
        var plan = VoWLANNetworkRecoveryPlan()
        _ = path.observe(available: false, route: "")
        XCTAssertTrue(path.observe(available: true, route: "synthetic-wifi-A"))
        let pending = plan.changed(wifiAvailable: true)
        if path.observe(available: true, route: "synthetic-wifi-A") {
            _ = plan.changed(wifiAvailable: true)
        }
        XCTAssertTrue(plan.permits(pending, mode: .automatic, paired: true, callInProgress: false))
        XCTAssertTrue(path.observe(available: true, route: "synthetic-wifi-B"))
        _ = plan.changed(wifiAvailable: true)
        XCTAssertFalse(plan.isCurrent(pending))
        plan.invalidate()
        XCTAssertFalse(plan.permits(pending, mode: .automatic, paired: true, callInProgress: false))
    }
    func testFreshSameAgentAddressOutranksUnverifiedPairingTimeManualRoute() throws {
        let old = try VoWLANEndpoint(host: "192.168.1.10", controlPort: 7592, pcmPort: 7593)
        let fresh = try VoWLANEndpoint(host: "10.1.0.10", controlPort: 7592, pcmPort: 7593)
        let manual = VoWLANManualRoute(agentID: "synthetic-agent-A", host: old.host,
            controlPort: old.controlPort, pcmPort: old.pcmPort)
        let advertisement = VoWLANDiscoveredAgent(id: manual.agentID, endpoint: fresh,
            deviceName: "fixture", manufacturer: nil, model: nil, phoneNumber: nil, agentKind: nil)
        // The controller must pass no preferred endpoint for an unverified cache.
        let candidates = VoWLANRouteCandidates.merge(discovered: [advertisement],
            manual: [manual], live: [], preferred: nil)
        XCTAssertEqual(candidates.count, 1)
        XCTAssertEqual(candidates.first?.id, manual.agentID)
        XCTAssertEqual(candidates.first?.endpoint, fresh)
        // A verified/active route is deliberately retained, protecting live calls.
        let active = VoWLANRouteCandidates.merge(discovered: [advertisement],
            manual: [manual], live: [], preferred: old)
        XCTAssertEqual(active.first?.endpoint, old)
    }

    func testRecoveryDoesNotMakeACloudOrBluetoothCallPollVoWLAN() {
        XCTAssertFalse(AgentPollingRouteSelector.shouldPollLocal(mode: .automatic, activeTransport: .cloud))
        XCTAssertFalse(AgentPollingRouteSelector.shouldPollLocal(mode: .automatic, activeTransport: .bluetooth))
        XCTAssertTrue(AgentPollingRouteSelector.shouldPollLocal(mode: .automatic, activeTransport: .vowlan))
        XCTAssertFalse(AgentPollingRouteSelector.shouldPollLocal(mode: .cloud, activeTransport: nil))
        XCTAssertFalse(AgentPollingRouteSelector.shouldPollLocal(mode: .bluetooth, activeTransport: nil))
        XCTAssertTrue(AgentPollingRouteSelector.shouldPollLocal(mode: .automatic, activeTransport: nil))
    }
    func testReturnToWiFiAllowsOnlyFreshIdleLocalCapableModes() {
        var gate = VoWLANNetworkRecoveryPlan()
        let cellular = gate.changed(wifiAvailable: false)
        XCTAssertFalse(gate.permits(cellular, mode: .automatic, paired: true, callInProgress: false))
        let wifi = gate.changed(wifiAvailable: true)
        XCTAssertTrue(gate.permits(wifi, mode: .automatic, paired: true, callInProgress: false))
        XCTAssertTrue(gate.permits(wifi, mode: .vowlan, paired: true, callInProgress: false))
        XCTAssertFalse(gate.permits(wifi, mode: .cloud, paired: true, callInProgress: false))
        XCTAssertFalse(gate.permits(wifi, mode: .bluetooth, paired: true, callInProgress: false))
        XCTAssertFalse(gate.permits(wifi, mode: .automatic, paired: false, callInProgress: false))
        XCTAssertFalse(gate.permits(wifi, mode: .automatic, paired: true, callInProgress: true))
        XCTAssertFalse(gate.permits(cellular, mode: .automatic, paired: true, callInProgress: false))
        gate.invalidate()
        XCTAssertFalse(gate.permits(wifi, mode: .automatic, paired: true, callInProgress: false))
    }
}

final class HistoryAttentionTests: XCTestCase {
    func testNegativeSlotSnapshotCannotErasePersistedKnownLine() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = LocalHistoryStore(directoryURL: directory)
        let old = CallRecord(id: "call", index: 0, direction: "incoming", state: "ended", number: "10086",
            startedAt: Date(timeIntervalSince1970: 100), updatedAt: Date(timeIntervalSince1970: 101),
            endedAt: Date(timeIntervalSince1970: 101), missed: true, sourceAgentID: "redmi", slotIndex: 1)
        _ = try XCTUnwrap(store.ingestCallHistory([old]))
        var legacy = old
        legacy.slotIndex = -1
        let merged = try XCTUnwrap(store.ingestCallHistory([legacy]))
        XCTAssertEqual(merged.first?.physicalSIMSlotIndex, 1)
        XCTAssertEqual(LocalHistoryStore(directoryURL: directory).loadCallHistory().first?.physicalSIMSlotIndex, 1)
    }

    func testReadStatePersistsAndKeepsDevicesAndNewDeliveriesSeparate() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = LocalHistoryStore(directoryURL: directory)
        let a = SMSMessage(sender: "fixture", content: "same", code: nil, timestamp: Date(timeIntervalSince1970: 1000),
                           deliveryID: "one", sourceAgentID: "a")
        var b = a; b.sourceAgentID = "b"
        var sent = a; sent.deliveryID = "sent"; sent.direction = .outgoing
        XCTAssertTrue(store.saveMessages([a, a, b, sent]))
        XCTAssertEqual(store.unreadMessageIDs(in: store.loadMessages()), [a.id, b.id])
        XCTAssertTrue(store.markMessagesRead([a]))
        let reopened = LocalHistoryStore(directoryURL: directory)
        XCTAssertEqual(reopened.unreadMessageIDs(in: reopened.loadMessages()), [b.id])
        var newer = a; newer.deliveryID = "two"
        XCTAssertTrue(reopened.saveMessages([a, newer]))
        XCTAssertEqual(reopened.unreadMessageIDs(in: reopened.loadMessages()), [b.id, newer.id])
        XCTAssertTrue(reopened.deleteMessages(ids: [b.id], from: reopened.loadMessages()))
        XCTAssertEqual(reopened.unreadMessageIDs(in: reopened.loadMessages()), [newer.id])
    }

    func testUpgradeBaselinesHistoryButCountsNewMissedCalls() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let now = Date(timeIntervalSince1970: 1000)
        let old = CallRecord(id: "old", index: 1, direction: "incoming", state: "ended", number: nil,
                             startedAt: now, updatedAt: now, endedAt: now, missed: true, sourceAgentID: "a")
        let oldSMS = SMSMessage(sender: "fixture", content: "old", code: nil, timestamp: now, deliveryID: nil)
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
        try encoder.encode([old]).write(to: directory.appendingPathComponent("call-history.json"))
        try encoder.encode([oldSMS]).write(to: directory.appendingPathComponent("messages.json"))
        let store = LocalHistoryStore(directoryURL: directory)
        XCTAssertTrue(store.unseenMissedCallIDs(in: [old]).isEmpty)
        XCTAssertTrue(store.unreadMessageIDs(in: [oldSMS]).isEmpty)
        let new = CallRecord(id: "new", index: 2, direction: "incoming", state: "ended", number: nil,
                             startedAt: now, updatedAt: now, endedAt: now, missed: true, sourceAgentID: "b")
        let outgoing = CallRecord(id: "out", index: 3, direction: "outgoing", state: "ended", number: nil,
                             startedAt: now, updatedAt: now, endedAt: now, missed: false)
        XCTAssertTrue(store.saveCallHistory([old, new, outgoing]))
        XCTAssertEqual(store.unseenMissedCallIDs(in: store.loadCallHistory()), [new.id])
        XCTAssertTrue(store.markMissedCallsSeen([new]))
        XCTAssertTrue(LocalHistoryStore(directoryURL: directory).unseenMissedCallIDs(in: [new]).isEmpty)
        var upgraded = oldSMS; upgraded.deliveryID = "assigned-later"
        XCTAssertTrue(store.saveMessages([upgraded]))
        XCTAssertTrue(store.unreadMessageIDs(in: store.loadMessages()).isEmpty)
    }

    func testViewingOneMissedCallKeepsOtherRowsUnseenAfterRestart() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = LocalHistoryStore(directoryURL: directory)
        let now = Date()
        let a = CallRecord(id: "missed-a", index: 1, direction: "incoming", state: "ended", number: "10086",
            startedAt: now, updatedAt: now, endedAt: now, missed: true, sourceAgentID: "a")
        let b = CallRecord(id: "missed-b", index: 2, direction: "incoming", state: "ended", number: nil,
            startedAt: now, updatedAt: now, endedAt: now, missed: true, sourceAgentID: "b")
        XCTAssertTrue(store.saveCallHistory([a, b]))
        XCTAssertEqual(store.unseenMissedCallIDs(in: [a, b]), [a.id, b.id])
        XCTAssertTrue(store.markMissedCallsSeen([a]))
        let reopened = LocalHistoryStore(directoryURL: directory)
        XCTAssertEqual(reopened.unseenMissedCallIDs(in: reopened.loadCallHistory()), [b.id])
        XCTAssertTrue(reopened.markMissedCallsSeen([a, b]))
        XCTAssertTrue(reopened.unseenMissedCallIDs(in: [a, b]).isEmpty)
    }

    func testCorruptAttentionFileIsNotOverwritten() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = LocalHistoryStore(directoryURL: directory)
        let file = directory.appendingPathComponent("history-attention.json")
        let data = Data("broken".utf8); try data.write(to: file)
        XCTAssertFalse(store.markMessagesRead([]))
        XCTAssertEqual(try Data(contentsOf: file), data)
    }
}

final class SMSDeletionTests: XCTestCase {
    // Full navigation interaction lives in AirSIMUITests/SMSNavigationUITests.swift.

    func testRepeatedFractionalLegacySaveAndUpgradeDoNotDuplicateMessages() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = LocalHistoryStore(directoryURL: directory)
        let message = SMSMessage(sender: "fixture", content: "sent", code: nil,
                                 timestamp: Date(timeIntervalSince1970: 1000.125), deliveryID: nil, direction: .outgoing)
        XCTAssertTrue(store.saveMessages([message]))
        XCTAssertTrue(store.saveMessages([message]))
        XCTAssertEqual(store.loadMessages().count, 1)
        var upgraded = message; upgraded.deliveryID = "upgraded"
        XCTAssertTrue(store.saveMessages([upgraded]))
        XCTAssertEqual(store.loadMessages().map(\.deliveryID), ["upgraded"])
    }
    func testDeletedLegacySMSStaysDeletedWhenAgentLaterAddsDeliveryID() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = LocalHistoryStore(directoryURL: directory)
        let old = SMSMessage(sender: "fixture", content: "legacy", code: nil,
                             timestamp: Date(timeIntervalSince1970: 1000), deliveryID: nil)
        XCTAssertTrue(store.saveMessages([old]))
        XCTAssertTrue(store.deleteMessages(ids: [old.id], from: [old]))
        var upgraded = old; upgraded.deliveryID = "added-by-new-agent"
        XCTAssertTrue(store.saveMessages([upgraded]))
        XCTAssertTrue(store.loadMessages().isEmpty)
    }
    func testDistinctDeliveryIDsNeverShareDeletionEvenWithIdenticalContentAndTime() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = LocalHistoryStore(directoryURL: directory)
        let first = SMSMessage(sender: "fixture", content: "same", code: nil,
                               timestamp: Date(timeIntervalSince1970: 1000), deliveryID: "first")
        var second = first; second.deliveryID = "second"
        XCTAssertTrue(store.saveMessages([first, second]))
        XCTAssertTrue(store.deleteMessages(ids: [first.id], from: [first, second]))
        XCTAssertEqual(store.loadMessages(), [second])
        XCTAssertTrue(store.saveMessages([first, second]))
        XCTAssertEqual(store.loadMessages(), [second])
    }
    func testBatchDeletionDoesNotDeleteNewSameSenderAndRejectsLateBackgroundSave() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let foreground = LocalHistoryStore(directoryURL: directory)
        let background = LocalHistoryStore(directoryURL: directory)
        let old = SMSMessage(sender: "fixture", content: "old", code: nil,
                             timestamp: Date(timeIntervalSince1970: 1000.125), deliveryID: nil)
        let fresh = SMSMessage(sender: "fixture", content: "fresh", code: nil,
                               timestamp: Date(timeIntervalSince1970: 1002), deliveryID: "fresh")
        XCTAssertTrue(foreground.saveMessages([old]))
        let staleBackgroundSnapshot = background.loadMessages()
        XCTAssertTrue(background.saveMessages(staleBackgroundSnapshot + [fresh]))
        XCTAssertTrue(foreground.deleteMessages(ids: [old.id], from: [old]))
        XCTAssertEqual(foreground.loadMessages(), [fresh])
        XCTAssertTrue(background.saveMessages(staleBackgroundSnapshot + [fresh]))
        XCTAssertEqual(foreground.loadMessages(), [fresh])
        XCTAssertTrue(background.saveMessages(staleBackgroundSnapshot))
        XCTAssertEqual(foreground.loadMessages(), [fresh], "late background writes must not erase a newer inbox record")
        XCTAssertEqual(foreground.visibleMessages([old, fresh]), [fresh])
    }

    func testDeletionSurvivesRestartAndStaleSyncButAllowsNewMessages() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = LocalHistoryStore(directoryURL: directory)
        let old = SMSMessage(sender: "fixture", content: "private fixture", code: nil,
                             timestamp: Date(timeIntervalSince1970: 1000), deliveryID: "old")
        let new = SMSMessage(sender: "fixture", content: "new fixture", code: nil,
                             timestamp: Date(timeIntervalSince1970: 1001), deliveryID: "new")
        XCTAssertTrue(store.saveMessages([old]))
        XCTAssertTrue(store.deleteMessages(ids: [old.id], from: [old]))
        let reopened = LocalHistoryStore(directoryURL: directory)
        XCTAssertEqual(reopened.loadMessages(), [])
        XCTAssertTrue(reopened.saveMessages([old, new]))
        XCTAssertEqual(reopened.loadMessages(), [new])
        var legacyDuplicate = old
        legacyDuplicate.deliveryID = nil
        XCTAssertEqual(reopened.visibleMessages([old, legacyDuplicate, new]), [new])
        // Tombstones cannot retain the deleted SMS body or phone number.
        let disk = try String(contentsOf: directory.appendingPathComponent("messages.json"), encoding: .utf8)
        XCTAssertFalse(disk.contains("private fixture"))
    }

    func testLegacyMessageArrayMigratesAndWriteFailureDoesNotDelete() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let message = SMSMessage(sender: "fixture", content: "legacy", code: nil,
                                 timestamp: Date(timeIntervalSince1970: 1000), deliveryID: nil)
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
        try encoder.encode([message]).write(to: directory.appendingPathComponent("messages.json"))
        let store = LocalHistoryStore(directoryURL: directory)
        XCTAssertEqual(store.loadMessages(), [message])
        XCTAssertTrue(store.deleteMessages(ids: [message.id], from: [message]))
        XCTAssertEqual(store.loadMessages(), [])
        let invalidRoot = directory.appendingPathComponent("not-a-directory")
        try Data().write(to: invalidRoot)
        XCTAssertFalse(LocalHistoryStore(directoryURL: invalidRoot).deleteMessages(ids: [message.id], from: [message]))
    }
}

private final class LocalPairingHTTPProbe: @unchecked Sendable {
    private let listener: NWListener
    private let response: Data?
    private let lock = NSLock()
    private var connections: [NWConnection] = []
    init(response: Data?) throws {
        self.response = response
        listener = try NWListener(using: .tcp)
    }
    func start() async throws -> NWEndpoint {
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { return }
            self.lock.withLock { self.connections.append(connection) }
            connection.start(queue: DispatchQueue(label: "AirSIMTests.pairing-peer"))
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { _, _, _, _ in
                if let response = self.response {
                    connection.send(content: response, contentContext: .finalMessage, isComplete: true,
                        completion: .contentProcessed { _ in connection.cancel() })
                }
            }
        }
        return try await withCheckedThrowingContinuation { continuation in
            listener.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                if case .ready = state, let port = self.listener.port {
                    self.listener.stateUpdateHandler = nil
                    continuation.resume(returning: .hostPort(host: "127.0.0.1", port: port))
                } else if case .failed(let error) = state {
                    self.listener.stateUpdateHandler = nil
                    continuation.resume(throwing: error)
                }
            }
            listener.start(queue: DispatchQueue(label: "AirSIMTests.pairing-listener"))
        }
    }
    func stop() {
        listener.cancel()
        lock.withLock { connections.forEach { $0.cancel() }; connections = [] }
    }
}

private actor ManualPairingPeerProbe {
    let key = Curve25519.KeyAgreement.PrivateKey()
    let secret = Data(0..<32)
    let corruptRoute: Bool
    let expectedEndpoint: NWEndpoint
    /// Standalone advertises `capabilities.e2e_sms: 1` in /pair/v1/info.
    let advertiseE2E: Bool
    let badCapability: Bool
    let acknowledge: String?
    /// The decrypted registration JSON of the last claim.
    private(set) var lastRegistration: Data?
    init(corruptRoute: Bool = false, endpoint: NWEndpoint = .hostPort(host: "100.64.1.2", port: 38000),
         advertiseE2E: Bool = false, badCapability: Bool = false, acknowledge: String? = nil) {
        self.acknowledge = acknowledge
        self.corruptRoute = corruptRoute
        self.expectedEndpoint = endpoint
        self.advertiseE2E = advertiseE2E
        self.badCapability = badCapability
    }
    func service() -> SamsungPairingService {
        SamsungPairingService(endpoint: expectedEndpoint, sessionID: "fixture-session",
            serverPublicKey: key.publicKey.rawRepresentation, expiresAt: Date().addingTimeInterval(120),
            supportsPairingClientID: acknowledge != nil)
    }
    func clientID() throws -> String {
        let data = try XCTUnwrap(lastRegistration)
        let registration = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        return try XCTUnwrap(registration["pairing_client_id"] as? String)
    }
    func exchange(endpoint: NWEndpoint, body: Data, method: String, path: String, timeout: TimeInterval) throws -> Data {
        guard endpoint == expectedEndpoint else { throw URLError(.badURL) }
        if method == "GET", path == "/pair/v1/info" {
            var info: [String: Any] = ["product": "airsim-pair", "version": 1,
                "session_id": "fixture-session", "server_public_key": key.publicKey.rawRepresentation.base64EncodedString(),
                "expires_at": Date().addingTimeInterval(120).timeIntervalSince1970 * 1000]
            if acknowledge != nil { info["capabilities"] = ["pairing_client_id": 1] }
            if advertiseE2E { info["capabilities"] = ["e2e_sms": 1] }
            if badCapability { info["capabilities"] = ["e2e_sms": "1", "x": [1]] }
            return try JSONSerialization.data(withJSONObject: info)
        }
        guard method == "POST", path == "/pair/v1/claim",
              let claim = try JSONSerialization.jsonObject(with: body) as? [String: Any],
              claim["want_direct_route"] as? Bool == true || acknowledge != nil,
              claim["session_id"] as? String == "fixture-session",
              let clientKeyText = claim["client_public_key"] as? String,
              let sealedText = claim["sealed_registration"] as? String else { throw URLError(.badServerResponse) }
        func decode(_ text: String) -> Data {
            let base64 = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
            return Data(base64Encoded: base64 + String(repeating: "=", count: (4 - base64.count % 4) % 4))!
        }
        let publicKey = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: decode(clientKeyText))
        let shared = try key.sharedSecretFromKeyAgreement(with: publicKey)
        let aes = shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: Data("fixture-session".utf8),
            sharedInfo: Data("AirSIMPair/v1:123456".utf8), outputByteCount: 32)
        let plaintext = try AES.GCM.open(AES.GCM.SealedBox(combined: decode(sealedText)), using: aes,
                                         authenticating: Data("fixture-session".utf8))
        lastRegistration = plaintext
        let registration = try XCTUnwrap(JSONSerialization.jsonObject(with: plaintext) as? [String: Any])
        XCTAssertTrue(registration["local_mode"] as? Bool == true)
        XCTAssertNil(registration["relay_url"])
        let encodedSecret = try XCTUnwrap(registration["vowlan_secret"] as? String)
        XCTAssertEqual(decode(encodedSecret), secret)
        XCTAssertNil(claim["pairing_client_id"])
        if let acknowledge {
            let digest = SHA256.hash(data: plaintext).map { String(format: "%02x", $0) }.joined()
            let text = "AIRSIM-PAIR-ACK1\nfixture-session\n\(clientKeyText)\n\(acknowledge)\n\(digest)"
            let hmac = HMAC<SHA256>.authenticationCode(for: Data(text.utf8), using: SymmetricKey(data: secret))
            var result: [String: Any] = ["configured": true, "agent_id": acknowledge,
                "device_name": "Xiaomi M2004J19C", "registration_proof": E2ESMS.base64URL(Data(hmac))]
            if corruptRoute {
                result["control_port"] = 39001
                result["pcm_port"] = 39002
                result["route_proof"] = "bad"
            }
            return try JSONSerialization.data(withJSONObject: result)
        }
        XCTAssertNil(registration["pairing_client_id"])
        let canonical = "AIRSIM-DIRECT1\nfixture-session\n\(clientKeyText)\nfixture-agent\n39001\n39002"
        let proof = Data(HMAC<SHA256>.authenticationCode(for: Data(canonical.utf8), using: SymmetricKey(data: secret)))
            .base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        return try JSONSerialization.data(withJSONObject: ["configured": true, "agent_id": "fixture-agent",
            "control_port": corruptRoute ? 39003 : 39001, "pcm_port": 39002, "route_proof": proof])
    }
}

private final class ContactFetcherProbe: ContactFetching, @unchecked Sendable {
    let result: Result<[ContactStore.Contact], Error>
    let state: ContactAuthorizationState
    private let lock = NSLock()
    private var reads = 0
    var readCount: Int { lock.withLock { reads } }
    init(_ result: Result<[ContactStore.Contact], Error>, state: ContactAuthorizationState = .authorized) {
        self.result = result
        self.state = state
    }
    func authorizationState() -> ContactAuthorizationState { state }
    func requestAccess() async throws -> Bool { state == .authorized }
    func fetchAll() throws -> [ContactStore.Contact] {
        lock.withLock { reads += 1 }
        return try result.get()
    }
}

// Simulator test runner is unsigned and has no Keychain entitlement (-34018).
// Keep the real controller; replace only the OS credential persistence boundary.
private final class InMemoryVoBLEPairingStore: VoBLEPairingStoring, @unchecked Sendable {
    private var values: [String: VoBLEStoredPeer] = [:]
    func save(_ peer: VoBLEStoredPeer) throws { values[peer.identity] = peer }
    func load(identity: String) throws -> VoBLEStoredPeer? { values[identity] }
    func revoke(identity: String) throws { values.removeValue(forKey: identity) }
}

private final class PairingThreadProbe: VoBLEPairingStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var observations: [Bool] = []
    var observedMainThread: [Bool] { lock.withLock { observations } }
    func save(_ peer: VoBLEStoredPeer) throws { lock.withLock { observations.append(Thread.isMainThread) } }
    func load(identity: String) throws -> VoBLEStoredPeer? {
        lock.withLock { observations.append(Thread.isMainThread) }
        return nil
    }
    func revoke(identity: String) throws {}
}

private actor OutgoingCallServiceProbe: OutgoingCallServicing {
    private let dialError: Error?
    private var actions: [String] = []

    init(dialError: Error? = nil) {
        self.dialError = dialError
    }

    func warmAudioHost() async throws { actions.append("warm") }
    func setAudioHostEnabled(_ enabled: Bool) async throws { actions.append("enable:\(enabled)") }
    func dial(number: String) async throws {
        actions.append("dial:\(number)")
        if let dialError { throw dialError }
    }

    func recordedActions() -> [String] { actions }
}

@MainActor
private final class VoBLEWriterProbe: VoBLEMediaWriting {
    var canSend: Bool
    let maximumLength: Int
    private(set) var writes: [Data] = []

    init(canSend: Bool, maximumLength: Int) {
        self.canSend = canSend
        self.maximumLength = maximumLength
    }

    var canSendWriteWithoutResponse: Bool { canSend }
    var maximumWriteLength: Int { maximumLength }
    func writeWithoutResponse(_ data: Data) { writes.append(data) }
}

private struct LegacyAgentSMSProbe: LegacyAgentPolling {
    let pending: Int?
    let smsStatusAvailable: Bool

    func callStatus() async throws -> CallStatus {
        CallStatus(active: nil, history: [], polling: true, eventDriven: false,
                   pollIntervalSeconds: 1, lastPollError: "", revision: nil)
    }

    func smsStatus() async throws -> SMSStatus {
        if !smsStatusAvailable { throw URLError(.badServerResponse) }
        return SMSStatus(autoCleanupME: true, count: pending, lastPollError: nil)
    }
}

@MainActor
private final class VoBLECallControlProbe: VoBLECallControlling {
    var state: VoBLEConnectionState = .ready
    var onEvent: ((VoBLEAndroidEvent) -> Void)?
    var onAudioDownlinkFragment: ((Data) -> Void)?
    var onReadyToSendAudio: (() -> Void)?
    var onDisconnected: (() -> Void)?
    var onReady: (() -> Void)?
    var synchronizeOperation: () async throws -> UInt64 = { 0 }
    func synchronizeCallGeneration() async throws -> UInt64 { try await synchronizeOperation() }
    var sendOperation: (String, String, UInt64) async throws -> VoBLEControlResponse = { _, _, generation in
        .init(requestID: "test-response", generation: generation, success: true, code: "ok", detail: "accepted")
    }
    func send(command: String, callID: String, generation: UInt64,
              number: String) async throws -> VoBLEControlResponse {
        try await sendOperation(command, callID, generation)
    }
    func mediaKey(callID: String, generation: UInt64) throws -> Data {
        Data(repeating: 1, count: 32)
    }
}

private struct AgentSMSInboxProbe: AgentSMSInboxServicing {
    let name: String
    let inbox: [SMSMessage]

    func messages() async throws -> [SMSMessage] { inbox }
}

final class AirSIMTests: XCTestCase {
    func testVoWLANSignedRequestUsesCredentialClockOffset() throws {
        let credential = try VoWLANCredential(secret: Data(repeating: 1, count: 32), clockOffset: -120)
        let signed = try VoWLANRequestSigner(credential: credential).sign(
            method: "GET", path: "/v1/health", body: Data())
        XCTAssertLessThanOrEqual(abs(signed.timestamp - Int64(Date().timeIntervalSince1970 - 120)), 2)
    }

    func testOverlayControlAndPCMUseSystemRoutingNotWiFiOrWiredEthernet() throws {
        XCTAssertNil(WiredHTTPTransport.pathSetupTimeout(systemRouting: true, requestTimeout: 20))
        XCTAssertEqual(WiredHTTPTransport.pathSetupTimeout(systemRouting: false, requestTimeout: 20), 1.5)
        let endpoint = try VoWLANEndpoint(host: "100.64.1.2", controlPort: 39001, pcmPort: 39002)
        let credential = try VoWLANCredential(secret: Data(repeating: 1, count: 32))
        let pcm = PCMRoute.vowlan(endpoint: endpoint, credential: credential)
        XCTAssertTrue(AirSIMAPI.isAllowedLocalURL(endpoint.controlBaseURL))
        XCTAssertFalse(pcm.requiresWiFi)
        XCTAssertTrue(pcm.usesSystemRouting)
        XCTAssertTrue(VoWLANNetworkRoutePolicy.usesSystemRouting(host: endpoint.host))
        XCTAssertTrue(VoWLANNetworkRoutePolicy.usesSystemRouting(host: "192.168.1.5"))
        XCTAssertFalse(VoWLANNetworkRoutePolicy.usesSystemRouting(host: "8.8.8.8"))
        XCTAssertTrue(VoWLANNetworkChangePolicy.discardsLocalRoute(
            host: "192.168.1.5", isLocalSubnet: true, callInProgress: false))
        XCTAssertTrue(VoWLANNetworkChangePolicy.discardsLocalRoute(
            host: "192.168.1.5", isLocalSubnet: false, callInProgress: false))
        XCTAssertFalse(VoWLANNetworkChangePolicy.discardsLocalRoute(
            host: "100.64.1.2", isLocalSubnet: false, callInProgress: false))
        XCTAssertFalse(VoWLANNetworkChangePolicy.discardsLocalRoute(
            host: "192.168.1.5", isLocalSubnet: true, callInProgress: true))
        let api = AirSIMAPI(route: .vowlan(endpoint: endpoint, credential: credential))
        XCTAssertEqual(api.baseURL.absoluteString, "http://100.64.1.2:39001/")
        XCTAssertFalse(AirSIMAPI.isAllowedLocalURL(URL(string: "http://8.8.8.8:39001/")!))
        XCTAssertTrue(AirSIMLiveActivityActionRouting.opensApp(for: .vowlan))
        XCTAssertTrue(AirSIMLiveActivityActionRouting.opensApp(for: .bluetooth))
        XCTAssertFalse(AirSIMLiveActivityActionRouting.opensApp(for: .cloud))
    }
    func testOldProbeCannotOverwriteNewProbeResult() {
        var gate = VoWLANProbeGeneration()
        let old = gate.begin()
        let new = gate.begin()
        XCTAssertFalse(gate.accepts(old))
        XCTAssertTrue(gate.accepts(new))
    }
    func testPairingNetworkDenialDoesNotTellUserTheVerificationCodeIsWrong() {
        let response = Data("HTTP/1.1 403 Forbidden\r\nContent-Length: 0\r\n\r\n".utf8)
        for metadata in [false, true] {
            XCTAssertThrowsError(try SamsungPairingHTTPResponse.decode(response, metadata: metadata)) { error in
                XCTAssertEqual(error as? SamsungPairingClientError, .networkNotAllowed,
                                  "Network refusal is not a failed six-digit-code authentication")
                XCTAssertFalse(error.localizedDescription.contains("核对验证码"))
                XCTAssertTrue(error.localizedDescription.contains("网络"))
            }
        }
    }

    func testPairingTCPTransportReadsFramedResponseAndBoundsUnresponsivePeer() async throws {
        let peer = try LocalPairingHTTPProbe(response: Data("HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\n{}".utf8))
        let endpoint = try await peer.start()
        defer { peer.stop() }
        let data = try await SamsungPairingClient.networkTransport(endpoint, Data(), "GET", "/pair/v1/info", 3)
        XCTAssertEqual(data, Data("{}".utf8))
        let silent = try LocalPairingHTTPProbe(response: nil)
        let silentEndpoint = try await silent.start()
        defer { silent.stop() }
        do {
            _ = try await SamsungPairingClient.networkTransport(silentEndpoint, Data(), "GET", "/pair/v1/info", 0.1)
            XCTFail("silent peer must time out")
        } catch {
            XCTAssertEqual(error as? SamsungPairingClientError, .timedOut)
        }
        let cancelled = Task { try await SamsungPairingClient.networkTransport(silentEndpoint, Data(), "GET", "/pair/v1/info", 10) }
        cancelled.cancel()
        do { _ = try await cancelled.value; XCTFail("cancelled request must finish") }
        catch { XCTAssertTrue(error is CancellationError) }
    }
    func testManualPairingEncryptsLocalCredentialsAndAcceptsOnlyAuthenticatedPorts() async throws {
        let peer = ManualPairingPeerProbe()
        let registration = AgentPushRegistration.local(vowlanSecret: Data(0..<32).base64EncodedString())
        let address = try SamsungManualPairingAddress(host: "100.64.1.2", port: "38000")
        let result = try await SamsungPairingClient.pairManually(address: address, code: "123456", registration: registration,
            transport: { endpoint, body, method, path, timeout in
                try await peer.exchange(endpoint: endpoint, body: body, method: method, path: path, timeout: timeout)
            })
        XCTAssertEqual(result.route, .init(agentID: "fixture-agent", host: "100.64.1.2", controlPort: 39001, pcmPort: 39002))
        let corrupt = ManualPairingPeerProbe(corruptRoute: true)
        do {
            _ = try await SamsungPairingClient.pairManually(address: address, code: "123456", registration: registration,
                transport: { endpoint, body, method, path, timeout in
                    try await corrupt.exchange(endpoint: endpoint, body: body, method: method, path: path, timeout: timeout)
                })
            XCTFail("tampered port must not become a dial route")
        } catch {
            XCTAssertEqual(error as? SamsungPairingClientError, .directGatewayUnavailable)
        }
    }
    func testManualClaimCarriesKeyOnlyWhenNegotiated() async throws {
        let registration = AgentPushRegistration.local(vowlanSecret: Data(0..<32).base64EncodedString())
        let address = try SamsungManualPairingAddress(host: "100.64.1.2", port: "38000")
        func pair(_ peer: ManualPairingPeerProbe, offer: Bool) async throws -> (SymmetricKey?, [String: Any]) {
            let result = try await SamsungPairingClient.pairManually(address: address, code: "123456",
                registration: registration, offerE2E: offer,
                transport: { endpoint, body, method, path, timeout in
                    try await peer.exchange(endpoint: endpoint, body: body, method: method, path: path, timeout: timeout)
                })
            let sealed = await peer.lastRegistration
            let claim = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(sealed)) as? [String: Any])
            return (result.e2eKey, claim)
        }
        let (sentKey, claim) = try await pair(ManualPairingPeerProbe(advertiseE2E: true), offer: true)
        let encoded = try XCTUnwrap(claim["e2e_key"] as? String)
        XCTAssertEqual(encoded.count, 43)
        XCTAssertEqual(E2ESMS.data(base64URL: encoded)?.count, 32)
        XCTAssertEqual(E2ESMS.data(base64URL: encoded), sentKey?.withUnsafeBytes { Data($0) })
        XCTAssertEqual(claim["vowlan_secret"] as? String, registration.vowlanSecret)
        XCTAssertEqual(claim["local_mode"] as? Bool, true)
        // Only one side supports it, or the capability is malformed: pair without a key.
        for (peer, offer) in [(ManualPairingPeerProbe(advertiseE2E: true), false),
                              (ManualPairingPeerProbe(), true),
                              (ManualPairingPeerProbe(badCapability: true), true)] {
            let (key, claim) = try await pair(peer, offer: offer)
            XCTAssertNil(key)
            XCTAssertNil(claim["e2e_key"])
        }
    }
    func testPairingHTTPResponseDistinguishesBadCodeFromMissingManualSupport() throws {
        let ok = Data("HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\n{}".utf8)
        XCTAssertEqual(try SamsungPairingHTTPResponse.decode(ok, metadata: false), Data("{}".utf8))
        XCTAssertThrowsError(try SamsungPairingHTTPResponse.decode(Data("HTTP/1.1 401 Error\r\nContent-Length: 0\r\n\r\n".utf8), metadata: false)) { error in
            XCTAssertEqual(error as? SamsungPairingClientError, .rejected)
        }
        XCTAssertThrowsError(try SamsungPairingHTTPResponse.decode(Data("HTTP/1.1 404 Error\r\nContent-Length: 0\r\n\r\n".utf8), metadata: true)) { error in
            XCTAssertEqual(error as? SamsungPairingClientError, .manualUnsupported)
        }
        let busy = Data("HTTP/1.1 409 Conflict\r\nContent-Length: 0\r\n\r\n".utf8)
        XCTAssertThrowsError(try SamsungPairingHTTPResponse.decode(busy, metadata: false)) {
            XCTAssertEqual($0 as? SamsungPairingClientError, .callInProgress)
        }
        for invalid in ["HTTP/1.1 200 OK\r\nContent-Length: 9\r\n\r\n{}", "HTTP/1.1 500 200 Error\r\nContent-Length: 2\r\n\r\n{}"] {
            XCTAssertThrowsError(try SamsungPairingHTTPResponse.decode(Data(invalid.utf8), metadata: false))
        }
    }

    func testManualRouteSelectionSurvivesRestartButHonorsBindingAndDeletion() throws {
        let suite = "AirSIMTests.manual-selection.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let route = VoWLANManualRoute(agentID: "manual-agent", host: "100.64.1.2", controlPort: 39001, pcmPort: 39002)
        try VoWLANManualRouteStore.save(route, defaults: defaults)
        let reopened = try XCTUnwrap(UserDefaults(suiteName: suite))
        XCTAssertEqual(VoWLANManualRouteStore.selected(defaults: reopened), route)
        AndroidAgentBindingPreference.set("other-agent", defaults: reopened)
        XCTAssertNil(VoWLANManualRouteStore.selected(defaults: reopened))
        AndroidAgentBindingPreference.set("manual-agent", defaults: reopened)
        PairedAndroidDeviceStore.forget("manual-agent", defaults: reopened)
        XCTAssertNil(VoWLANManualRouteStore.selected(defaults: reopened))
    }

    func testExplicitLANFallbackReplacesFailedManualRouteForSamePhone() throws {
        let saved = VoWLANManualRoute(agentID: "agent", host: "100.64.1.2", controlPort: 39001, pcmPort: 39002)
        let wifi = VoWLANDiscoveredAgent(id: "agent", endpoint: try .init(host: "192.168.1.2", controlPort: 40001, pcmPort: 40002),
            deviceName: "Fresh phone", manufacturer: nil, model: nil, phoneNumber: nil, agentKind: "standalone")
        // The probe selects this fallback after failure. nil only means that
        // nothing has verified yet; it is not evidence that the VPN is dead.
        let fallback = VoWLANRouteCandidates.merge(discovered: [wifi], manual: [saved], live: [], preferred: wifi.endpoint)
        XCTAssertEqual(fallback, [wifi])
        let manualFirst = VoWLANRouteCandidates.merge(discovered: [wifi], manual: [saved], live: [], preferred: saved.endpoint)
        XCTAssertEqual(manualFirst.first?.endpoint, saved.endpoint)
        let noBroadcast = VoWLANRouteCandidates.merge(discovered: [], manual: [saved], live: [], preferred: nil)
        XCTAssertEqual(noBroadcast.first?.endpoint, saved.endpoint)
    }
    func testLocalWiFiSubnetUsesWiFiInsteadOfVPNRoute() {
        XCTAssertTrue(LocalWiFiSubnet.matches(
            host: "192.168.31.203", local: "192.168.31.53", netmask: "255.255.255.0"))
        XCTAssertFalse(LocalWiFiSubnet.matches(
            host: "192.168.50.49", local: "192.168.31.53", netmask: "255.255.255.0"))
        XCTAssertFalse(LocalWiFiSubnet.matches(
            host: "192.168.31.203", local: "192.168.31.53", netmask: "0.0.0.0"))

        XCTAssertFalse(VoWLANNetworkRoutePolicy.usesSystemRouting(
            host: "192.168.31.203", isLocalSubnet: true))
        XCTAssertTrue(VoWLANNetworkRoutePolicy.usesSystemRouting(
            host: "192.168.50.49", isLocalSubnet: false))
        XCTAssertTrue(VoWLANNetworkRoutePolicy.usesSystemRouting(
            host: "100.98.148.164", isLocalSubnet: false))
        XCTAssertFalse(VoWLANNetworkRoutePolicy.usesSystemRouting(
            host: "8.8.8.8", isLocalSubnet: false))
    }

    func testUnreachableLanFallsBackToSavedTailscaleAddressForSamePhone() throws {
        let failed = try VoWLANEndpoint(host: "192.168.50.49", controlPort: 7592, pcmPort: 7593)
        let tailscale = try VoWLANEndpoint(host: "100.98.148.164", controlPort: 7592, pcmPort: 7593)
        let lanRoute = VoWLANManualRoute(agentID: "agent-a", host: failed.host,
            controlPort: failed.controlPort, pcmPort: failed.pcmPort)
        let tailscaleRoute = VoWLANManualRoute(agentID: "agent-a", host: tailscale.host,
            controlPort: tailscale.controlPort, pcmPort: tailscale.pcmPort)
        let otherAgent = VoWLANManualRoute(agentID: "agent-b", host: "100.64.9.9",
            controlPort: 7592, pcmPort: 7593)

        let alternate = VoWLANRouteCandidates.alternateManualRoute(
            [lanRoute, tailscaleRoute, otherAgent], agentID: "agent-a", failed: failed)
        XCTAssertEqual(alternate?.endpoint, tailscale)
        XCTAssertNil(VoWLANRouteCandidates.alternateManualRoute(
            [lanRoute, tailscaleRoute], agentID: "agent-c", failed: failed))
        XCTAssertNil(VoWLANRouteCandidates.alternateManualRoute(
            [lanRoute], agentID: "agent-a", failed: failed))
        XCTAssertEqual(VoWLANRouteCandidates.alternateManualRoute(
            [tailscaleRoute], agentID: "agent-a", failed: failed)?.endpoint, tailscale)
    }

    func testManualPairingValidatesAddressesAndNeverAcceptsPublicOrMalformedTargets() throws {
        let secret = Data(0..<32)
        let proof = "hQLACWxrSaTjg3tib03xCffgi2LQfdBAV_HLMPmj3hI"
        XCTAssertTrue(SamsungDirectRouteProof.verify(proof, secret: secret, sessionID: "session-1", clientKey: "client-key", agentID: "agent-1", controlPort: 7592, pcmPort: 7593))
        XCTAssertFalse(SamsungDirectRouteProof.verify(proof, secret: secret, sessionID: "session-2", clientKey: "client-key", agentID: "agent-1", controlPort: 7592, pcmPort: 7593))
        XCTAssertFalse(SamsungDirectRouteProof.verify(proof, secret: secret, sessionID: "session-1", clientKey: "client-key", agentID: "other", controlPort: 7592, pcmPort: 7593))
        XCTAssertFalse(SamsungDirectRouteProof.verify(proof, secret: secret, sessionID: "session-1", clientKey: "client-key", agentID: "agent-1", controlPort: 9999, pcmPort: 7593))
        let address = try SamsungManualPairingAddress(host: " 100.64.1.2 ", port: " 38000 ")
        XCTAssertEqual(address.host, "100.64.1.2")
        XCTAssertEqual(address.port, 38000)
        for host in ["8.8.8.8", "127.0.0.1", "0.0.0.0", "100.128.1.2", "192.168.1..2", "192.168.1.2/path", "http://192.168.1.2", "192.168.1.2:80", "010.0.0.1", "192.168.001.2"] {
            XCTAssertThrowsError(try SamsungManualPairingAddress(host: host, port: "38000"), host)
        }
        for port in ["", "0", "65536", "-1", "123/", "1.5"] {
            XCTAssertThrowsError(try SamsungManualPairingAddress(host: "192.168.1.2", port: port))
        }
        XCTAssertNoThrow(try VoWLANEndpoint(host: "100.127.255.254", controlPort: 7592, pcmPort: 7593))
        XCTAssertThrowsError(try VoWLANEndpoint(host: "100.128.0.1", controlPort: 7592, pcmPort: 7593))
        XCTAssertThrowsError(try VoWLANEndpoint(host: "192.168..1.2", controlPort: 7592, pcmPort: 7593))
    }

    func testManualRoutePersistenceDropsDeletedDevicesAndDoesNotStorePhoneNumbers() throws {
        let suite = "AirSIMTests.manual-route.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let route = VoWLANManualRoute(agentID: "fixture-agent", host: "100.64.1.2", controlPort: 7592, pcmPort: 7593)
        try VoWLANManualRouteStore.save(route, defaults: defaults)
        XCTAssertEqual(VoWLANManualRouteStore.routes(defaults: defaults), [route])
        VoWLANManualRouteStore.remove(agentID: "fixture-agent", defaults: defaults)
        XCTAssertTrue(VoWLANManualRouteStore.routes(defaults: defaults).isEmpty)
        XCTAssertThrowsError(try VoWLANManualRouteStore.save(.init(agentID: "bad", host: "8.8.8.8", controlPort: 7592, pcmPort: 7593), defaults: defaults))
    }
    func testContactMappingUsesAllSystemNameComponents() throws {
        let contact = CNMutableContact()
        contact.givenName = "Ada"
        contact.middleName = "Augusta"
        contact.familyName = "Lovelace"
        contact.phoneNumbers = [CNLabeledValue(label: CNLabelPhoneNumberMobile,
                                              value: CNPhoneNumber(stringValue: "+1 202 555 0100"))]
        let mapped = try XCTUnwrap(ContactFetcher.contact(from: contact))
        XCTAssertEqual(mapped.name, CNContactFormatter.string(from: contact, style: .fullName))
        for component in ["Ada", "Augusta", "Lovelace"] {
            XCTAssertTrue(mapped.name.contains(component))
        }
        contact.givenName = ""
        contact.middleName = ""
        XCTAssertEqual(ContactFetcher.contact(from: contact)?.name, "Lovelace")
        contact.familyName = ""
        contact.middleName = "Augusta"
        XCTAssertEqual(ContactFetcher.contact(from: contact)?.name, "Augusta")
        contact.givenName = "小明"
        contact.middleName = ""
        contact.familyName = "王"
        XCTAssertEqual(ContactFetcher.contact(from: contact)?.name,
                       CNContactFormatter.string(from: contact, style: .fullName))
    }

    func testLimitedContactAccessLoadsInsteadOfRequestingOrBlocking() {
        XCTAssertEqual(
            ContactAccessPolicy.action(for: .limited, userInitiated: false),
            .load
        )
        XCTAssertEqual(
            ContactAccessPolicy.action(for: .limited, userInitiated: true),
            .load
        )
    }

    @MainActor
    func testLegacyContactCacheRefreshesOnceWithoutLosingOfflineNames() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("contacts.json")
        let old = ContactStore.Contact(id: "fixture", name: "Ada", phones: ["12025550100"], emails: [], photoData: nil)
        let full = ContactStore.Contact(id: "fixture", name: "Ada Augusta Lovelace", phones: old.phones, emails: [], photoData: nil)
        try JSONEncoder().encode([old]).write(to: url)
        let cache = ContactCacheStore(fileURL: url)
        let failing = ContactFetcherProbe(.failure(URLError(.notConnectedToInternet)))
        let offline = ContactStore(fetcher: failing, cache: cache)
        await offline.loadIfAuthorized()
        XCTAssertEqual(offline.contacts, [old])
        XCTAssertTrue(cache.needsNameRefresh)
        let denied = ContactFetcherProbe(.success([]), state: .denied)
        await ContactStore(fetcher: denied, cache: cache).loadIfAuthorized()
        XCTAssertEqual(denied.readCount, 0)
        XCTAssertTrue(cache.needsNameRefresh)
        let fetcher = ContactFetcherProbe(.success([full]))
        let upgraded = ContactStore(fetcher: fetcher, cache: cache)
        await upgraded.loadIfAuthorized()
        XCTAssertEqual(upgraded.contacts, [full])
        XCTAssertFalse(cache.needsNameRefresh)
        await upgraded.loadIfAuthorized()
        XCTAssertEqual(fetcher.readCount, 1)
        XCTAssertEqual(ContactCacheStore(fileURL: url).load(), [full])
    }

    func testAppVersionReadsBundleMetadataAndHandlesMissingValues() {
        XCTAssertEqual(AppInformation.version(info: ["CFBundleShortVersionString": "1.2.3", "CFBundleVersion": "456"]), "1.2.3 (456)")
        XCTAssertEqual(AppInformation.version(info: [:]), "未知版本")
        XCTAssertFalse(AppInformation.version.isEmpty)
        XCTAssertEqual(AppInformation.repositoryURL.host, "github.com")
        XCTAssertEqual(AppInformation.releasesURL.path, "/kai-wu-cortex/AirSIM/releases")
    }
    func testOldEndedHistoryCannotFinishANewSystemCall() {
        XCTAssertTrue(CallKitSynchronizationPolicy.mayFinishEndedHistory(currentBackendID: "a", endedID: "a"))
        XCTAssertFalse(CallKitSynchronizationPolicy.mayFinishEndedHistory(currentBackendID: "b", endedID: "a"))
        XCTAssertFalse(CallKitSynchronizationPolicy.mayFinishEndedHistory(currentBackendID: nil, endedID: "a"))
    }

    func testRetiredAgentCallCannotBypassEndIntentWithSynthesizedUUID() {
        var store = CallLifecycleStore()
        let original = UUID()
        let now = Date()
        func event(_ id: String, _ uuid: UUID, _ state: CallLifecycleState) -> CallLifecycleEvent {
            .init(callID: id, callUUID: uuid, generation: 1, state: state,
                  source: .agent, timestamp: now, traceID: nil, failure: nil)
        }
        XCTAssertTrue(store.apply(event("a", original, .active)))
        XCTAssertTrue(store.apply(event("a", original, .ended)))
        XCTAssertTrue(store.apply(event("b", UUID(), .ringing)))
        let b = try! XCTUnwrap(store.snapshot.callUUID)
        XCTAssertTrue(store.apply(event("b", b, .ended)))
        XCTAssertFalse(store.apply(event("a", UUID(), .ringing)))
        XCTAssertTrue(store.apply(event("c", UUID(), .ringing)))
    }

    @MainActor
    func testCancelledCloudDialDiscardsLateCallInsteadOfAdoptingIt() async {
        var current = true
        var completion: CheckedContinuation<String, Error>?
        var discarded: [String] = []
        let started = expectation(description: "dial submitted")
        let task = Task { @MainActor in
            do {
                _ = try await OutgoingCallRouteCoordinator.start(
                    number: "test", vowlanService: nil, cloudModeEnabled: true,
                    isCurrent: { current }, discardCloud: { discarded.append($0) }
                ) {
                    try await withCheckedThrowingContinuation { continuation in
                        completion = continuation; started.fulfill()
                    }
                }
                XCTFail("cancelled outgoing call must not be adopted")
            } catch is CancellationError { }
            catch { XCTFail("unexpected error: \(error)") }
        }
        await fulfillment(of: [started], timeout: 2)
        current = false
        completion?.resume(returning: "late-call")
        await task.value
        XCTAssertEqual(discarded, ["late-call"])
    }

    func testCloudDownlinkActualBacklogFallsAfterBurstRecovers() {
        var buffer = CloudPCMAdaptiveJitterBuffer()
        let start = Date(timeIntervalSince1970: 0)
        for sequence in 0..<12 {
            buffer.enqueue(sequence: UInt32(sequence), pcm: Data(repeating: 1, count: 320), arrivedAt: start)
        }
        for sequence in 12..<212 {
            buffer.enqueue(sequence: UInt32(sequence), pcm: Data(repeating: 1, count: 320),
                           arrivedAt: start.addingTimeInterval(Double(sequence - 11) * 0.02))
            _ = buffer.dequeue(maxFrames: 1)
        }
        XCTAssertLessThanOrEqual(buffer.bufferedFrameCount, 6)
    }

    @MainActor
    func testLateCloudReconnectDoesNotCompleteOrFailANewerCall() async {
        for succeeds in [true, false] {
            var current = UUID()
            let original = current
            var completion: CheckedContinuation<Void, Error>?
            let started = expectation(description: "connect suspended")
            var connected = 0
            var failed = 0
            let recovery = Task { @MainActor in
                await CloudCallRecoveryCoordinator.run(
                    delays: [0], isCurrent: { current == original },
                    connect: { _ in
                        try await withCheckedThrowingContinuation { continuation in
                            completion = continuation; started.fulfill()
                        }
                    }, connected: { connected += 1 }, failed: { _ in failed += 1 }
                )
            }
            await fulfillment(of: [started], timeout: 2)
            current = UUID() // Hangup, followed by a new call, while connect is pending.
            if succeeds { completion?.resume() }
            else { completion?.resume(throwing: URLError(.networkConnectionLost)) }
            await recovery.value
            XCTAssertEqual(connected, 0)
            XCTAssertEqual(failed, 0)
        }
    }

    func testCloudControlCannotAcknowledgeAnotherCallOrGeneration() throws {
        let uuid = UUID()
        let control = try XCTUnwrap(CloudPCMControlMessage.decode("""
            {"status":"active","call_id":"a","call_uuid":"\(uuid.uuidString)","generation":2}
            """))
        XCTAssertTrue(control.matches(callID: "a", uuid: uuid, generation: 2))
        XCTAssertFalse(control.matches(callID: "b", uuid: uuid, generation: 2))
        XCTAssertFalse(control.matches(callID: "a", uuid: UUID(), generation: 2))
        XCTAssertFalse(control.matches(callID: "a", uuid: uuid, generation: 3))
    }

    func testEndingCallCannotReopenInAppPresentation() {
        let call = CallRecord(id: "ending-call", index: 0, direction: "outgoing",
                              state: "ending", number: nil, startedAt: Date(), updatedAt: Date(),
                              endedAt: nil, missed: false)
        XCTAssertNil(CallPresentationPolicy.inAppCall(surface: .app, local: call, remote: nil))
    }

    func testLocalEndIntentRejectsSameCallWithHigherGeneration() {
        var store = CallLifecycleStore()
        let uuid = UUID()
        let now = Date()
        func event(_ state: CallLifecycleState, _ generation: UInt64) -> CallLifecycleEvent {
            .init(callID: "cloud-call", callUUID: uuid, generation: generation, state: state,
                  source: state == .ending ? .app : .relay, timestamp: now, traceID: nil, failure: nil)
        }
        XCTAssertTrue(store.apply(event(.active, 1)))
        XCTAssertTrue(store.apply(event(.ending, 1)))
        XCTAssertFalse(store.apply(event(.active, 2)), "reconnect must not revoke the user's end intent")
        XCTAssertEqual(store.snapshot.state, .ending)
    }

    func testRetiredCloudCallCannotReturnAfterANewerCallEnds() {
        var store = CallLifecycleStore()
        let first = UUID(), next = UUID(), now = Date()
        func event(_ id: String, _ uuid: UUID, _ state: CallLifecycleState) -> CallLifecycleEvent {
            .init(callID: id, callUUID: uuid, generation: 1, state: state,
                  source: .relay, timestamp: now, traceID: nil, failure: nil)
        }
        XCTAssertTrue(store.apply(event("first", first, .active)))
        XCTAssertTrue(store.apply(event("first", first, .ending)))
        XCTAssertTrue(store.apply(event("next", next, .ringing)))
        XCTAssertTrue(store.apply(event("next", next, .ended)))
        XCTAssertFalse(store.apply(event("first", first, .connecting)))
        XCTAssertEqual(store.snapshot.callID, "next")
    }

    func testCloudBufferReturnsToLowDelayAfterNetworkRecovers() {
        var buffer = CloudPCMAdaptiveJitterBuffer()
        for _ in 0..<6 { buffer.notePlaybackUnderrun() }
        let raised = buffer.targetFrameCount
        let epoch = Date(timeIntervalSince1970: 100)
        for sequence in 0..<500 {
            buffer.enqueue(sequence: UInt32(sequence), pcm: Data(repeating: 1, count: 320),
                           arrivedAt: epoch.addingTimeInterval(Double(sequence) * 0.02))
            _ = buffer.dequeue(maxFrames: 1)
        }
        XCTAssertLessThan(buffer.targetFrameCount, raised, "stable networks must not retain permanent high delay")
        XCTAssertLessThanOrEqual(buffer.targetFrameCount, 6)
    }

    func testCloudUplinkDoesNotReplayHalfSecondOldSpeech() {
        var sender = CloudPCMUplinkSendQueue()
        sender.enqueue(Data(repeating: 1, count: 320), at: 0)
        XCTAssertNil(sender.next(at: 0.5))
        sender.enqueue(Data(repeating: 2, count: 320), at: 0.5)
        XCTAssertEqual(sender.next(at: 0.5)?.first, 2)
    }

    func testCloudBufferConcealsOnlyShortGapWithoutReprimingImmediately() {
        var buffer = CloudPCMAdaptiveJitterBuffer()
        let start = Date(timeIntervalSince1970: 100)
        let pcm = Data(repeating: 16, count: 320)
        for sequence in 0..<10 { buffer.enqueue(sequence: UInt32(sequence), pcm: pcm, arrivedAt: start) }
        _ = buffer.dequeue(maxFrames: 10)
        let concealed = buffer.dequeue(maxFrames: 1)
        XCTAssertEqual(concealed.count, 1, "a 20 ms shortage should not cause a long buffering pause")
        XCTAssertNotEqual(concealed.first?.pcm, pcm, "concealed speech must decay")
        _ = buffer.dequeue(maxFrames: 1)
        XCTAssertTrue(buffer.dequeue(maxFrames: 1).isEmpty, "never replay old speech through a long outage")
    }

    func testCloudBufferBoundsBurstToLessThan300Milliseconds() {
        var buffer = CloudPCMAdaptiveJitterBuffer()
        let now = Date()
        for sequence in 0..<100 {
            buffer.enqueue(sequence: UInt32(sequence), pcm: Data(repeating: 1, count: 320), arrivedAt: now)
        }
        XCTAssertLessThanOrEqual(buffer.bufferedFrameCount * 20, 240)
        XCTAssertEqual(buffer.dequeue(maxFrames: 1).first?.sequence, 88)
    }

    @MainActor
    func testVoBLEHangupReplyCannotResurrectAnEndedCall() async throws {
        let central = VoBLECallControlProbe()
        let media = VoBLEGATTMediaTransport(writer: VoBLEWriterProbe(canSend: true, maximumLength: 247))
        let coordinator = VoBLECallCoordinator(central: central, media: media,
                                               audio: VoBLEAudioEngine(transport: media))
        var states: [CallLifecycleState] = []
        var ended = 0
        coordinator.onState = { _, state in states.append(state) }
        coordinator.onEnded = { _ in ended += 1 }
        central.onEvent?(.init(callID: "call-1", generation: 1, direction: "outgoing",
                              state: "dialing", number: ""))
        states.removeAll()
        central.sendOperation = { command, id, generation in
            XCTAssertEqual(command, "end")
            central.onEvent?(.init(callID: id, generation: generation, direction: "outgoing",
                                  state: "ended", number: ""))
            return .init(requestID: "end-1", generation: generation,
                         success: true, code: "ok", detail: "accepted")
        }
        try await coordinator.end(rejectIfRinging: false)
        XCTAssertNil(coordinator.currentIdentity)
        XCTAssertEqual(ended, 1)
        XCTAssertTrue(states.isEmpty, "An acknowledged terminal event must not become ending again")
    }

    @MainActor
    func testVoBLELateHangupMismatchIsIgnoredOnlyForAcknowledgedEndedIdentity() async throws {
        let central = VoBLECallControlProbe()
        let media = VoBLEGATTMediaTransport(writer: VoBLEWriterProbe(canSend: true, maximumLength: 247))
        let coordinator = VoBLECallCoordinator(central: central, media: media,
                                               audio: VoBLEAudioEngine(transport: media))
        central.onEvent?(.init(callID: "call-1", generation: 1, direction: "outgoing",
                              state: "dialing", number: ""))
        central.sendOperation = { _, id, generation in
            central.onEvent?(.init(callID: id, generation: generation, direction: "outgoing",
                                  state: "ended", number: ""))
            central.onEvent?(.init(callID: "next-call", generation: 2, direction: "outgoing",
                                  state: "dialing", number: ""))
            return .init(requestID: "late-end", generation: generation,
                         success: false, code: "call_mismatch", detail: "")
        }
        try await coordinator.end(rejectIfRinging: false)
        XCTAssertEqual(coordinator.currentIdentity?.callID, "next-call")
        central.sendOperation = { _, _, generation in
            .init(requestID: "real-error", generation: generation,
                  success: false, code: "call_mismatch", detail: "")
        }
        do {
            try await coordinator.end(rejectIfRinging: false)
            XCTFail("A mismatch on a still-current call must remain an error")
        } catch {
            XCTAssertEqual(error as? VoBLECentralError, .bluetooth("call_mismatch"))
        }
        XCTAssertEqual(coordinator.currentIdentity?.callID, "next-call")
    }

    func testVoBLELiveActivityActionURLRoutesBackToHostApp() throws {
        let url = try XCTUnwrap(URL(
            string: "airsim://call/hangup?call_id=android-call-7"
        ))
        XCTAssertEqual(
            SystemCommunicationURL.destination(for: url),
            .liveActivity(.hangup, callID: "android-call-7")
        )
        XCTAssertEqual(
            AirSIMLiveActivityActionURL.make(
                action: .hangup, callID: "android-call-7"
            ),
            url
        )
    }

    func testBluetoothPoweredOnDoesNotDemoteReadyConnection() {
        var reducer = VoBLEConnectionReducer()
        let peripheralID = UUID()
        reducer.apply(.discovered(peripheralID))
        reducer.apply(.connected)
        reducer.apply(.characteristicsReady)
        reducer.apply(.controlSubscription(true))
        reducer.apply(.authenticated(identity: "samsung-agent"))
        XCTAssertEqual(reducer.state, .ready)

        reducer.apply(.bluetoothPoweredOn)

        XCTAssertEqual(reducer.state, .ready)
    }

    @MainActor
    func testRejectIsNotSilentlyDroppedWhileAnotherActionIsBusy() async {
        let model = AppModel()
        model.isBusy = true
        model.errorMessage = "reject was not attempted"

        await model.reject()

        XCTAssertNotEqual(model.errorMessage, "reject was not attempted")
    }

    @MainActor
    func testHangupIsNotSilentlyDroppedWhileAnotherActionIsBusy() async {
        let model = AppModel()
        model.isBusy = true
        model.errorMessage = "hangup was not attempted"

        await model.hangup()

        XCTAssertNotEqual(model.errorMessage, "hangup was not attempted")
    }

    func testLocalCallControlBodyCarriesCallIdentity() throws {
        let targeted = try JSONSerialization.jsonObject(
            with: JSONEncoder().encode(LocalCallControlBody(callID: "visible-call-7"))
        ) as? [String: String]
        XCTAssertEqual(targeted, ["call_id": "visible-call-7"])
        let legacy = try JSONSerialization.jsonObject(
            with: JSONEncoder().encode(LocalCallControlBody(callID: nil))
        ) as? [String: String]
        XCTAssertEqual(legacy, [String: String]())
    }

    func testUnansweredPushRejectRoutesToRelayEvenWithoutPreparedMedia() {
        XCTAssertEqual(CallKitEndDecision.route(
            transport: nil, cloudSessionPrepared: false,
            hasIncomingPush: true, systemCallAnswered: false,
            activeIncomingRinging: false
        ), .cloudReject)
        XCTAssertEqual(CallKitEndDecision.route(
            transport: .cloud, cloudSessionPrepared: false,
            hasIncomingPush: true, systemCallAnswered: false,
            activeIncomingRinging: false
        ), .cloudReject)
        XCTAssertEqual(CallKitEndDecision.route(
            transport: .vowlan, cloudSessionPrepared: false,
            hasIncomingPush: true, systemCallAnswered: false,
            activeIncomingRinging: true
        ), .localReject)
        XCTAssertEqual(CallKitEndDecision.route(
            transport: nil, cloudSessionPrepared: false,
            hasIncomingPush: false, systemCallAnswered: false,
            activeIncomingRinging: true
        ), .localReject)
    }

    func testLateEndCallbackDoesNotReachBackendAfterCallAlreadyEnded() {
        XCTAssertFalse(CallKitEndActionPolicy.shouldForwardToBackend(
            systemCallWasCurrent: false
        ))
        XCTAssertTrue(CallKitEndActionPolicy.shouldForwardToBackend(
            systemCallWasCurrent: true
        ))
    }

    func testLocalRejectKeepsObservedAgentDuringReconnect() {
        XCTAssertEqual(LocalCallControlTarget.select(
            locked: Optional<String>.none,
            observed: (callID: "call-on-samsung", service: "三星"),
            fallback: "小米",
            targetCallID: "call-on-samsung"
        ), "三星")
        XCTAssertNil(LocalCallControlTarget.select(
            locked: Optional<String>.none,
            observed: (callID: "call-on-samsung", service: "三星"),
            fallback: "小米",
            targetCallID: nil
        ))
        XCTAssertNil(LocalCallControlTarget.select(
            locked: Optional<String>.none,
            observed: (callID: "old-call", service: "三星"),
            fallback: "小米",
            targetCallID: "new-call"
        ))
    }

    @MainActor
    func testInitialPermissionsWaitForMicrophoneDecisionBeforeOtherPrompts() async {
        let coordinator = InitialPermissionCoordinator()
        var microphoneUndetermined = true
        var events: [String] = []

        await coordinator.requestIfNeeded(
            isForeground: { true },
            microphoneIsUndetermined: { microphoneUndetermined },
            requestMicrophone: {
                events.append("microphone")
                await Task.yield()
                microphoneUndetermined = false
            },
            startDiscovery: { events.append("discovery") },
            requestNotifications: { events.append("notifications") }
        )

        XCTAssertEqual(events, ["microphone", "discovery", "notifications"])
        XCTAssertTrue(coordinator.didStartDiscovery)
    }

    @MainActor
    func testInitialPermissionsRetryWhenMicrophonePromptWasDeferred() async {
        let coordinator = InitialPermissionCoordinator()
        var microphoneUndetermined = true
        var requestCount = 0
        var notifications = 0
        var discovery = 0

        func request() async {
            await coordinator.requestIfNeeded(
                isForeground: { true },
                microphoneIsUndetermined: { microphoneUndetermined },
                requestMicrophone: { requestCount += 1 },
                startDiscovery: { discovery += 1 },
                requestNotifications: { notifications += 1 }
            )
        }

        await request()
        XCTAssertEqual(requestCount, 1)
        XCTAssertEqual(discovery, 0)
        XCTAssertEqual(notifications, 0)

        microphoneUndetermined = false
        await request()
        await request()
        XCTAssertEqual(requestCount, 1)
        XCTAssertEqual(discovery, 1)
        XCTAssertEqual(notifications, 1)
    }

    func testRelayRetryDoesNotRepeatSuccessfulAgentRegistration() {
        XCTAssertFalse(PushRegistrationAttemptPolicy.shouldRegisterAgent(
            fingerprint: "same-token",
            route: "samsung",
            lastFingerprint: "same-token",
            lastRoute: "samsung"
        ))
    }

    func testPushRegistrationBackoffIsIndependentForEachGateway() {
        var ledger = PushRegistrationLedger<String>()
        let now = Date(timeIntervalSince1970: 1_000)
        ledger.record("mu300", fingerprint: "production-token", succeeded: false, now: now)
        XCTAssertFalse(ledger.shouldAttempt("mu300", fingerprint: "production-token", now: now))
        XCTAssertTrue(ledger.shouldAttempt("samsung", fingerprint: "production-token", now: now))
        ledger.record("samsung", fingerprint: "production-token", succeeded: true, now: now)
        XCTAssertFalse(ledger.needsRegistration("samsung", fingerprint: "production-token"))
        XCTAssertTrue(ledger.needsRegistration("mu300", fingerprint: "production-token"))
        XCTAssertTrue(ledger.shouldAttempt("mu300", fingerprint: "production-token", now: now.addingTimeInterval(30)))
        XCTAssertFalse(ledger.shouldAttempt("samsung", fingerprint: "production-token", now: now.addingTimeInterval(60)))
    }

    func testPushTokenChangeAndGatewayRecoveryInvalidateRegistrationCache() {
        var ledger = PushRegistrationLedger<String>()
        ledger.record("samsung", fingerprint: "sandbox-token", succeeded: true)
        ledger.record("mu300", fingerprint: "sandbox-token", succeeded: true)
        for route in ["samsung", "mu300"] {
            XCTAssertTrue(ledger.shouldAttempt(route, fingerprint: "production-token"))
        }
        ledger.retain(["samsung"])
        XCTAssertTrue(ledger.shouldAttempt("mu300", fingerprint: "sandbox-token"))
        XCTAssertTrue(ledger.shouldAttempt("samsung-new-ip", fingerprint: "sandbox-token"))
    }

    func testNewAgentRouteRequiresRegistrationEvenWithSameToken() {
        XCTAssertTrue(PushRegistrationAttemptPolicy.shouldRegisterAgent(
            fingerprint: "same-token",
            route: "new-samsung",
            lastFingerprint: "same-token",
            lastRoute: "old-samsung"
        ))
    }

    func testRelayQuotaPausesOnlyRelayRegistrationUntilRetryTime() {
        let now = Date(timeIntervalSince1970: 43_200)
        let retryAfter = Date(timeIntervalSince1970: 43_500)
        XCTAssertFalse(PushRegistrationRetryPolicy.shouldAttemptRelay(now: now, retryAfter: retryAfter))
        XCTAssertTrue(PushRegistrationRetryPolicy.shouldAttemptRelay(now: retryAfter, retryAfter: retryAfter))
        XCTAssertEqual(PushRegistrationRetryPolicy.quotaRetryDate(now: now), retryAfter)
        XCTAssertEqual(
            PushRegistrationRetryPolicy.quotaRetryDate(now: Date(timeIntervalSince1970: 86_280)),
            Date(timeIntervalSince1970: 86_410)
        )
    }

    func testCloudStatusRefreshDoesNotRepeatJustBecauseTimeElapsed() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertFalse(AppRefreshPolicy.shouldQueryCloudStatus(
            cloudModeEnabled: false, lastAttempt: .distantPast, appIsForeground: true))
        XCTAssertTrue(AppRefreshPolicy.shouldQueryCloudStatus(
            cloudModeEnabled: true, lastAttempt: .distantPast, appIsForeground: true))
        XCTAssertFalse(AppRefreshPolicy.shouldQueryCloudStatus(
            cloudModeEnabled: true, lastAttempt: .distantPast, appIsForeground: false))
        XCTAssertTrue(AppRefreshPolicy.shouldQueryCloudStatus(
            cloudModeEnabled: true, lastAttempt: .distantPast,
            appIsForeground: false, beforeLiveActivityCall: true))
        XCTAssertFalse(AppRefreshPolicy.shouldQueryCloudStatus(
            cloudModeEnabled: true, lastAttempt: now.addingTimeInterval(-5), appIsForeground: true))
        XCTAssertFalse(AppRefreshPolicy.shouldQueryCloudStatus(
            cloudModeEnabled: true, lastAttempt: now.addingTimeInterval(-30), appIsForeground: true))
        XCTAssertFalse(AppRefreshPolicy.shouldQueryCloudStatus(
            cloudModeEnabled: true, lastAttempt: now.addingTimeInterval(-3_600),
            appIsForeground: false, beforeLiveActivityCall: true))
    }

    func testLegacyAgentPollFetchesPendingSMSWithoutEventEndpoint() async throws {
        let withMessage = try await LegacyAgentPoller.next(
            LegacyAgentSMSProbe(pending: 1, smsStatusAvailable: true))
        XCTAssertTrue(withMessage.smsChanged)

        let empty = try await LegacyAgentPoller.next(
            LegacyAgentSMSProbe(pending: 0, smsStatusAvailable: true))
        XCTAssertFalse(empty.smsChanged)

        let unavailableStatus = try await LegacyAgentPoller.next(
            LegacyAgentSMSProbe(pending: nil, smsStatusAvailable: false))
        XCTAssertTrue(unavailableStatus.smsChanged)
    }

    func testPendingSMSIsFetchedEvenWhenRevisionWasAlreadyObserved() {
        XCTAssertTrue(AgentEventPollingPolicy.shouldFetchSMS(
            pending: 1, eventRevision: 7, observedSMSRevision: 7))
        XCTAssertTrue(AgentEventPollingPolicy.shouldFetchSMS(
            pending: 1, eventRevision: 0, observedSMSRevision: 7))
        XCTAssertFalse(AgentEventPollingPolicy.shouldFetchSMS(
            pending: 0, eventRevision: 8, observedSMSRevision: 7))
    }

    func testSMSFetchUsesReportingAgentAfterDiscoverySwitchesPhones() async throws {
        let samsung = AgentSMSInboxProbe(name: "三星", inbox: [SMSMessage(
            sender: "10086", content: "来自三星", code: nil,
            timestamp: Date(timeIntervalSince1970: 1_791_448_212),
            deliveryID: "samsung-sms-1", direction: .incoming
        )])
        let xiaomi = AgentSMSInboxProbe(name: "小米", inbox: [])

        let fetched = try await AgentSMSInboxFetch.fetch(
            reportingAgent: samsung, discoveredAgent: xiaomi
        )

        XCTAssertEqual(fetched.messages.map(\.content), ["来自三星"])
        XCTAssertEqual(fetched.agent.name, "三星")
    }

    func testPCMReconnectCreatesFreshHandshakeForEveryAttempt() throws {
        var generated = 0
        let handshakes = PCMHandshakeSequence {
            generated += 1
            return Data("handshake-\(generated)".utf8)
        }

        XCTAssertEqual(try handshakes.next(), Data("handshake-1".utf8))
        XCTAssertEqual(try handshakes.next(), Data("handshake-2".utf8))
        XCTAssertEqual(generated, 2)
    }

    func testIncomingSMSPushAcceptsAgentNanosecondTimestamp() throws {
        let pushed = try IncomingRemoteSMS(userInfo: [
            "event": "incoming_sms",
            "delivery_id": "sms-nano-1",
            "sender": "10086",
            "content": "短信正文",
            "timestamp": "2026-10-08T08:30:12.123456789Z",
        ])
        XCTAssertEqual(pushed.deliveryID, "sms-nano-1")
        XCTAssertEqual(pushed.message.content, "短信正文")
        XCTAssertEqual(pushed.timestamp.timeIntervalSince1970, 1_791_448_212.123456789, accuracy: 0.001)
    }

    func testIncomingSMSPushAcceptsWholeSecondTimestamp() throws {
        let pushed = try IncomingRemoteSMS(userInfo: [
            "event": "incoming_sms",
            "delivery_id": "sms-second-1",
            "sender": "10086",
            "content": "短信正文",
            "timestamp": "2026-10-08T08:30:12Z",
        ])
        XCTAssertEqual(pushed.deliveryID, "sms-second-1")
    }

    func testColdLaunchSMSNavigationRequestIsConsumedOnce() {
        let suite = "airsim-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        IncomingSMSPresentationRequest.markPending(sender: "10086", defaults: defaults)
        XCTAssertEqual(IncomingSMSPresentationRequest.consume(defaults: defaults), "10086")
        XCTAssertNil(IncomingSMSPresentationRequest.consume(defaults: defaults))
    }

    func testSMSDeliveryIDDeduplicatesPushAndAgentCopies() {
        let pushed = SMSMessage(
            sender: "10086", content: "短信正文", code: nil,
            timestamp: Date(timeIntervalSince1970: 1_791_448_212),
            deliveryID: "sms-stable-1", direction: .incoming,
            sourceAgentID: "android-A"
        )
        let synchronized = SMSMessage(
            sender: "10086", content: "短信正文", code: nil,
            timestamp: Date(timeIntervalSince1970: 1_791_448_212.123456789),
            deliveryID: "sms-stable-1", direction: .incoming,
            sourceAgentID: "android-A", simSlot: "中国联通 — Club"
        )
        XCTAssertEqual(pushed.id, synchronized.id)
        for records in [[pushed, synchronized], [synchronized, pushed]] {
            let deduplicated = SMSHistoryPolicy.deduplicated(records)
            XCTAssertEqual(deduplicated.count, 1)
            XCTAssertEqual(deduplicated.first?.simSlot, "中国联通 — Club")
        }
    }

    func testCloudUplinkNeverBurstsAfterBlockedSend() {
        var queue = CloudPCMUplinkSendQueue()
        for index in 0..<10 {
            queue.enqueue(Data(repeating: UInt8(index), count: 320), at: Double(index) * 0.02)
        }
        XCTAssertEqual(queue.next(at: 0.2)?.first, 0)
        XCTAssertNil(queue.next(at: 0.21))
        queue.complete()
        XCTAssertEqual(queue.next(at: 0.23)?.first, 1)
        queue.complete()
        XCTAssertNil(queue.next(at: 0.231))
        XCTAssertEqual(queue.next(at: 0.251)?.first, 2)
    }

    func testCloudUplinkDropsStaleBacklog() {
        var queue = CloudPCMUplinkSendQueue()
        for _ in 0..<200 { queue.enqueue(Data(repeating: 1, count: 320), at: 0) }
        XCTAssertEqual(queue.pendingPackets, 12)
        XCTAssertNil(queue.next(at: 2))
        XCTAssertEqual(queue.pendingPackets, 0)
        XCTAssertEqual(queue.droppedPackets, 200)
    }

    func testCloudDownlinkPrimesAndReordersBurst() {
        var buffer = CloudPCMAdaptiveJitterBuffer()
        let epoch = Date(timeIntervalSince1970: 1_800_000_000)
        for sequence in [0, 2, 1, 3, 4, 5, 6, 7, 8, 9] {
            buffer.enqueue(sequence: UInt32(sequence),
                           pcm: Data(repeating: UInt8(sequence), count: 320),
                           arrivedAt: epoch.addingTimeInterval(Double(sequence) * 0.02))
        }
        XCTAssertEqual(buffer.dequeue(maxFrames: 10).map(\.sequence), Array(0..<10).map(UInt32.init))
        buffer.notePlaybackUnderrun()
        XCTAssertFalse(buffer.isPrimed)
    }

    func testCloudDownlinkLimitsLateBurstLatency() {
        var buffer = CloudPCMAdaptiveJitterBuffer()
        let epoch = Date(timeIntervalSince1970: 1_800_000_000)
        for sequence in 0..<75 {
            buffer.enqueue(sequence: UInt32(sequence),
                           pcm: Data(repeating: 1, count: 320),
                           arrivedAt: epoch.addingTimeInterval(Double(sequence) * 0.02))
        }
        XCTAssertEqual(buffer.bufferedFrameCount, 12)
        XCTAssertEqual(buffer.droppedFrameCount, 63)
        XCTAssertEqual(buffer.dequeue(maxFrames: 50).map(\.sequence), Array(63..<75).map(UInt32.init))
    }

    func testCloudPlaybackReserveRefillsOnRenderedFrames() {
        var window = CloudPCMPlaybackWindow()
        for _ in 0..<2 { window.schedulePacket() }
        XCTAssertEqual(window.availablePackets, 0)
        window.didRenderPacket()
        XCTAssertEqual(window.availablePackets, 1)
        window.schedulePacket()
        XCTAssertEqual(window.scheduledPackets, 2)
    }

    func testOnlySamsungPrivateEndpointsAreAccepted() throws {
        let endpoint = try VoWLANEndpoint(host: "192.168.43.1", controlPort: 7575, pcmPort: 7576)
        XCTAssertEqual(endpoint.controlBaseURL.absoluteString, "http://192.168.43.1:7575/")
        XCTAssertThrowsError(try VoWLANEndpoint(host: "8.8.8.8", controlPort: 7575, pcmPort: 7576))
    }

    func testDialTransportPrefersVoWLANOverCloud() {
        let route = DialPadTransportPresentation.make(
            mode: .automatic,
            vowlanOnline: true,
            cloudOnline: true,
            bluetoothReady: true
        )
        XCTAssertEqual(route?.transport, .vowlan)
    }

    func testAutomaticDialRouteFallsBackFromVoWLANToBluetoothThenCloud() {
        XCTAssertEqual(DialRouteSelector.preferred(
            mode: .automatic,
            vowlanReady: true,
            bluetoothReady: true,
            cloudReady: true
        ), .vowlan)
        XCTAssertEqual(DialRouteSelector.preferred(
            mode: .automatic,
            vowlanReady: false,
            bluetoothReady: true,
            cloudReady: true
        ), .bluetooth)
        XCTAssertEqual(DialRouteSelector.preferred(
            mode: .automatic,
            vowlanReady: false,
            bluetoothReady: false,
            cloudReady: true
        ), .cloud)
    }

    func testExplicitBluetoothRouteDoesNotDependOnVoWLANOrRelay() {
        XCTAssertEqual(DialRouteSelector.preferred(
            mode: .bluetooth,
            vowlanReady: false,
            bluetoothReady: true,
            cloudReady: false
        ), .bluetooth)
        XCTAssertTrue(OutgoingCommandAvailability.isAvailable(
            mode: .bluetooth,
            localControlReachable: false,
            bluetoothReady: true,
            cloudModeEnabled: false,
            cloudHeartbeatFresh: false
        ))
    }

    func testAndroidAgentBindingPersistsAndRejectsOtherRoutes() {
        let suite = "AirSIMTests.agent-binding.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        XCTAssertNil(AndroidAgentBindingPreference.selected(defaults: defaults))
        XCTAssertTrue(AndroidAgentBindingPreference.permits("samsung", defaults: defaults))
        AndroidAgentBindingPreference.set("vivo-x60", defaults: defaults)
        XCTAssertEqual(AndroidAgentBindingPreference.selected(defaults: defaults), "vivo-x60")
        XCTAssertTrue(AndroidAgentBindingPreference.permits("vivo-x60", defaults: defaults))
        XCTAssertFalse(AndroidAgentBindingPreference.permits("samsung", defaults: defaults))
        AndroidAgentBindingPreference.set(nil, defaults: defaults)
        XCTAssertNil(AndroidAgentBindingPreference.selected(defaults: defaults))
    }

    func testPairedDeviceDeletionPersistsAndDoesNotReturnFromDiscovery() {
        let suite = "AirSIMTests.paired-devices.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let samsung = PairedAndroidDeviceRecord(id: "samsung", deviceName: "Flip7", agentKind: "standalone")
        let vivo = PairedAndroidDeviceRecord(id: "vivo", deviceName: "X60", agentKind: "standalone")
        PairedAndroidDeviceStore.remember(samsung, defaults: defaults)
        PairedAndroidDeviceStore.remember(vivo, defaults: defaults)
        AndroidAgentBindingPreference.set("samsung", defaults: defaults)
        PairedAndroidDeviceStore.forget("samsung", defaults: defaults)
        PairedAndroidDeviceStore.remember(samsung, defaults: defaults)
        XCTAssertEqual(PairedAndroidDeviceStore.records(defaults: defaults).map(\.id), ["vivo"])
        XCTAssertFalse(PairedAndroidDeviceStore.permits("samsung", defaults: defaults))
        XCTAssertNil(AndroidAgentBindingPreference.selected(defaults: defaults))
        let reopened = UserDefaults(suiteName: suite)!
        XCTAssertFalse(PairedAndroidDeviceStore.permits("samsung", defaults: reopened))
        PairedAndroidDeviceStore.allowPairing("samsung", defaults: reopened)
        PairedAndroidDeviceStore.remember(samsung, defaults: reopened)
        XCTAssertEqual(Set(PairedAndroidDeviceStore.records(defaults: reopened).map(\.id)), ["vivo", "samsung"])
    }

    func testPairedDeviceCustomNameIsDisplayOnlyAndSurvivesPairingRefresh() {
        let suite = "AirSIMTests.paired-device-alias.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let id = "same-model-phone"
        PairedAndroidDeviceStore.remember(
            .init(id: id, deviceName: "HUAWEI BKL-AL20", agentKind: "standalone"), defaults: defaults)
        PairedAndroidDeviceStore.setCustomName("工作手机", for: id, defaults: defaults)
        XCTAssertEqual(PairedAndroidDeviceStore.records(defaults: defaults).first?.displayName, "工作手机")
        XCTAssertEqual(PairedAndroidDeviceStore.records(defaults: defaults).first?.deviceName, "HUAWEI BKL-AL20")

        // A later pairing/health refresh may report a new hardware name, but
        // must retain the alias and the stable identity.
        PairedAndroidDeviceStore.remember(
            .init(id: id, deviceName: "HUAWEI BKL-AL20 (updated)", agentKind: "standalone"), defaults: defaults)
        let refreshed = try! XCTUnwrap(PairedAndroidDeviceStore.records(defaults: defaults).first)
        XCTAssertEqual(refreshed.id, id)
        XCTAssertEqual(refreshed.deviceName, "HUAWEI BKL-AL20 (updated)")
        XCTAssertEqual(refreshed.displayName, "工作手机")

        PairedAndroidDeviceStore.setCustomName("", for: id, defaults: defaults)
        XCTAssertEqual(PairedAndroidDeviceStore.displayName(for: id, defaults: defaults), "HUAWEI BKL-AL20 (updated)")

        PairedAndroidDeviceStore.setCustomName("办公室 Redmi", for: id, defaults: defaults)
        let live = AndroidAgentPresentation(id: id, deviceName: "Redmi Note 8 Pro",
            phoneNumber: "+8613800000000", agentKind: "standalone", cloudOnline: true,
            vowlanOnline: false, bluetoothOnline: false, isCurrent: true)
        let presented = AndroidAgentPresentation.retainingSavedDevices([live],
            records: PairedAndroidDeviceStore.records(defaults: defaults))
        XCTAssertEqual(presented.first?.deviceName, "办公室 Redmi")
        XCTAssertEqual(presented.first?.phoneNumber, "+8613800000000")
        XCTAssertTrue(presented.first?.isCurrent == true)
    }

    func testFreshVoWLANIdentityClearsOldNumberWhenNewSIMDoesNotReportNumber() throws {
        let endpoint = try VoWLANEndpoint(host: "192.168.31.203", controlPort: 7592, pcmPort: 7593)
        let previous = VoWLANDiscoveredAgent(id: "samsung", endpoint: endpoint, deviceName: "Flip7",
            manufacturer: "samsung", model: "Flip7", phoneNumber: "+10000000001", agentKind: "standalone")
        let empty = try JSONDecoder().decode(VoWLANHealthIdentity.self,
            from: Data(#"{"ok":true,"agent_id":"samsung","phone_number":""}"#.utf8))
        XCTAssertNil(previous.refreshed(with: empty).phoneNumber)
        let changed = try JSONDecoder().decode(VoWLANHealthIdentity.self,
            from: Data(#"{"ok":true,"agent_id":"samsung","phone_number":"+10000000002"}"#.utf8))
        XCTAssertEqual(previous.refreshed(with: changed).phoneNumber, "+10000000002")
    }

    func testAuthenticatedBluetoothMetadataUsesCurrentNumberAndRejectsAnotherDevice() throws {
        let metadata = try AndroidAgentMetadata.decode(
            Data(#"{"agent_id":"samsung","device_name":"Flip7","phone_number":"","agent_kind":"standalone"}"#.utf8),
            expectedID: "samsung")
        XCTAssertNil(metadata.phoneNumber)
        XCTAssertEqual(metadata.deviceName, "Flip7")
        XCTAssertThrowsError(try AndroidAgentMetadata.decode(
            Data(#"{"agent_id":"other","device_name":"Other"}"#.utf8), expectedID: "samsung"))
    }

    func testDeletedBluetoothAdvertisementCannotAutomaticallyReconnect() {
        let suite = "AirSIMTests.deleted-peripheral.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        PairedAndroidDeviceStore.rememberPeripheral("peripheral-samsung", for: "samsung", defaults: defaults)
        PairedAndroidDeviceStore.rememberPeripheral("peripheral-vivo", for: "vivo", defaults: defaults)
        PairedAndroidDeviceStore.forget("samsung", defaults: defaults)
        XCTAssertFalse(PairedAndroidDeviceStore.permitsPeripheral("peripheral-samsung", defaults: defaults))
        XCTAssertTrue(PairedAndroidDeviceStore.permitsPeripheral("peripheral-vivo", defaults: defaults))
        PairedAndroidDeviceStore.allowPairing("samsung", defaults: defaults)
        XCTAssertTrue(PairedAndroidDeviceStore.permitsPeripheral("peripheral-samsung", defaults: defaults))
    }

    @MainActor
    func testOfflineBluetoothDeviceDeletionRevokesOnlyThatKeychainCredential() async throws {
        let store = InMemoryVoBLEPairingStore()
        let one = VoBLEStoredPeer(identity: "samsung", pairingKey: Data(repeating: 1, count: 32), createdAt: Date())
        let two = VoBLEStoredPeer(identity: "vivo", pairingKey: Data(repeating: 2, count: 32), createdAt: Date())
        defer { try? store.revoke(identity: "samsung"); try? store.revoke(identity: "vivo") }
        try store.save(one); try store.save(two)
        let controller = VoBLECentralController(pairingStore: store)
        try await controller.forgetDevice("samsung")
        XCTAssertNil(try store.load(identity: "samsung"))
        XCTAssertEqual(try store.load(identity: "vivo"), two)
        XCTAssertEqual(controller.state, .stopped)
    }

    func testCloudStatusDecodesMultipleAndroidAgentsAndCurrentRoute() throws {
        let data = Data(#"""
        {
            "cloud_online": true,
            "active_agent_id": "samsung-standalone",
            "agents": [
                {
                    "agent_id": "xiaomi-standalone",
                    "agent_kind": "standalone",
                    "device_name": "Xiaomi 15",
                    "phone_number": "+8613800000001",
                    "agent_version": "standalone-0.1.0",
                    "cloud_online": false
                },
                {
                    "agent_id": "samsung-standalone",
                    "agent_kind": "standalone",
                    "device_name": "Samsung Flip7",
                    "phone_number": "+8613800000002",
                    "agent_version": "standalone-0.1.0",
                    "cloud_online": true
                }
            ]
        }
        """#.utf8)
        let status = try JSONDecoder().decode(CloudAgentStatus.self, from: data)
        XCTAssertEqual(status.activeAgentID, "samsung-standalone")
        XCTAssertTrue(status.online(for: "samsung-standalone"))
        XCTAssertFalse(status.online(for: "xiaomi-standalone"))
        XCTAssertFalse(status.online(for: "unknown"))
        XCTAssertTrue(status.online(for: nil))
        XCTAssertEqual(status.agents.count, 2)
        XCTAssertEqual(status.agents.last?.deviceName, "Samsung Flip7")
        XCTAssertEqual(status.agents.last?.phoneNumber, "+8613800000002")
    }

    func testCloudModeCanBeDisabledWithoutDisablingLocalCalls() {
        let suite = "airsim-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(false, forKey: CloudModePreference.key)
        XCTAssertFalse(CloudModePreference.isEnabled(defaults: defaults))
        XCTAssertTrue(OutgoingCommandAvailability.isAvailable(
            localControlReachable: true,
            cloudModeEnabled: false,
            cloudHeartbeatFresh: false
        ))
    }

    func testDialPasteSanitizerKeepsOnlyDialableCharacters() {
        XCTAssertEqual(DialPadPasteSanitizer.sanitize(" +1 (555) 010-9999 "), "+15550109999")
        XCTAssertEqual(DialPadPasteSanitizer.sanitize("1+2+3"), "123")
        XCTAssertEqual(DialPadPasteSanitizer.sanitize("abc"), "")
    }

    func testSMSVerificationCodeExtractor() {
        XCTAssertEqual(SMSVerificationCodeExtractor.extract(from: "验证码为 123456，5 分钟内有效"), "123456")
        XCTAssertEqual(SMSVerificationCodeExtractor.extract(from: "Your verification code: 9876"), "9876")
        XCTAssertEqual(SMSVerificationCodeExtractor.extract(from: "Your code is 4321"), "4321")
    }

    func testVoWLANModeUsesCallKit() {
        XCTAssertTrue(ConnectionModeRuntimePolicy(mode: .vowlan).usesCallKit)
        XCTAssertTrue(ConnectionModeRuntimePolicy(mode: .automatic).usesCallKit)
        XCTAssertTrue(ConnectionModeRuntimePolicy(mode: .localDual).usesCallKit)
        XCTAssertTrue(ConnectionModeRuntimePolicy(mode: .bluetooth).usesCallKit)
        XCTAssertTrue(ConnectionModeRuntimePolicy(mode: .cloud).usesCallKit)
    }

    func testExplicitBluetoothModeDisablesUnrelatedLifecycles() {
        let policy = ConnectionModeRuntimePolicy(mode: .bluetooth)

        XCTAssertTrue(policy.startsBluetooth)
        XCTAssertFalse(policy.startsVoWLAN)
        XCTAssertFalse(policy.startsCloud)
        XCTAssertFalse(policy.allowsCrossModeFallback)
        XCTAssertTrue(policy.usesCallKit)
    }

    func testOnlyAutomaticAllowsCrossModeSelection() {
        XCTAssertTrue(ConnectionModeRuntimePolicy(mode: .automatic).allowsCrossModeFallback)
        for mode in [AirSIMConnectionMode.vowlan, .bluetooth, .cloud] {
            XCTAssertFalse(ConnectionModeRuntimePolicy(mode: mode).allowsCrossModeFallback)
        }
    }

    func testVoBLEAudioVectorUsesBigEndianHeaderAndRoundTripsAtCommonMTUs() throws {
        let packet = VoBLEAudioPacket(
            flags: [], codec: .g711MuLaw, streamID: 7,
            sequence: 0x01020304, sampleTimestamp: 0x05060708,
            payload: Data([0x00, 0x7f, 0x80, 0xff]),
            authenticationTag: Data(repeating: 0xa5, count: 16)
        )

        for maximumPacketLength in [23, 185, 247] {
            let fragments = try packet.encodedFragments(maximumPacketLength: maximumPacketLength)
            XCTAssertTrue(fragments.allSatisfy { $0.count <= maximumPacketLength })
            XCTAssertEqual(Array(fragments[0][7..<11]), [0x01, 0x02, 0x03, 0x04])
            XCTAssertEqual(Array(fragments[0][11..<15]), [0x05, 0x06, 0x07, 0x08])

            var reassembler = VoBLEAudioReassembler()
            var decoded: VoBLEAudioPacket?
            for fragment in fragments {
                decoded = try reassembler.append(fragment, now: Date(timeIntervalSince1970: 10)) ?? decoded
            }
            XCTAssertEqual(decoded, packet)
        }
        XCTAssertEqual(
            try packet.encodedFragments(maximumPacketLength: 247)[0],
            Data([
                0xa5, 0x5a, 0x01, 0x01, 0x00, 0x01, 0x07,
                0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08,
                0x00, 0x01, 0x14, 0x00, 0x7f, 0x80, 0xff,
            ] + Array(repeating: 0xa5, count: 16))
        )
    }

    func testVoBLEReassemblyExpiryMarksNextFrameDiscontinuous() throws {
        let first = VoBLEAudioPacket(
            flags: [], codec: .g711MuLaw, streamID: 1, sequence: 1,
            sampleTimestamp: 0, payload: Data(repeating: 1, count: 160),
            authenticationTag: Data(repeating: 2, count: 16)
        )
        let second = VoBLEAudioPacket(
            flags: [], codec: .g711MuLaw, streamID: 1, sequence: 2,
            sampleTimestamp: 160, payload: Data([3]),
            authenticationTag: Data(repeating: 4, count: 16)
        )
        var reassembler = VoBLEAudioReassembler()
        let incomplete = try first.encodedFragments(maximumPacketLength: 23)
        _ = try reassembler.append(incomplete[0], now: Date(timeIntervalSince1970: 1))
        let complete = try second.encodedFragments(maximumPacketLength: 247)
        let decoded = try reassembler.append(complete[0], now: Date(timeIntervalSince1970: 1.201))

        XCTAssertTrue(decoded?.flags.contains(.discontinuity) == true)
    }

    func testVoBLEMediaCipherAndMuLawMatchAndroidVector() throws {
        let pcm = Data((0..<160).flatMap { value -> [UInt8] in
            let sample = Int16(truncatingIfNeeded: value * 257 - 20_000)
            return [UInt8(truncatingIfNeeded: sample), UInt8(truncatingIfNeeded: sample >> 8)]
        })
        let encoded = VoBLEMULaw.encode(pcm)
        XCTAssertEqual(encoded.count, 160)
        XCTAssertEqual(VoBLEMULaw.decode(encoded).count, 320)
        let key = Data(0..<32)
        let sealed = try VoBLEMediaCipher.seal(
            encoded, key: key, direction: .uplink, streamID: 1,
            sequence: 7, timestamp: 160)
        XCTAssertEqual(try VoBLEMediaCipher.open(
            sealed, key: key, direction: .uplink, streamID: 1,
            sequence: 7, timestamp: 160), encoded)
        XCTAssertThrowsError(try VoBLEMediaCipher.open(
            sealed, key: key, direction: .downlink, streamID: 1,
            sequence: 7, timestamp: 160))
    }

    func testVoBLEJitterRejectsReplayAndConcealsGap() {
        var jitter = VoBLEJitterBuffer(targetFrames: 3)
        for sequence in [UInt32(10), 11, 13] {
            XCTAssertTrue(jitter.insert(sequence: sequence,
                pcm: Data(repeating: UInt8(sequence), count: 320)))
        }
        XCTAssertFalse(jitter.insert(sequence: 11, pcm: Data(repeating: 0, count: 320)))
        XCTAssertEqual(jitter.dequeue()?.sequence, 10)
        XCTAssertEqual(jitter.dequeue()?.sequence, 11)
        let concealed = jitter.dequeue()
        XCTAssertEqual(concealed?.sequence, 12)
        XCTAssertTrue(concealed?.concealed == true)
        XCTAssertEqual(jitter.dequeue()?.sequence, 13)
    }

    @MainActor
    func testVoBLEStreamingReplenishesBeforeDevicePresentationFinishes() async throws {
        let engine = AVAudioEngine()
        let player = AVAudioPlayerNode()
        let format = try XCTUnwrap(AVAudioFormat(
            commonFormat: .pcmFormatFloat32, sampleRate: 8_000, channels: 1, interleaved: false))
        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 160)
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: format)
        try engine.start()
        defer { player.stop(); engine.stop() }
        let consumed = expectation(description: "streaming buffer can be replenished without a device sink")
        consumed.expectedFulfillmentCount = 3
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 160))
        buffer.frameLength = 160
        for _ in 0..<3 {
            VoBLEPlaybackScheduling.schedule(buffer, on: player) { consumed.fulfill() }
        }
        player.play()
        let output = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 160))
        for _ in 0..<8 { _ = try engine.renderOffline(160, to: output) }
        await fulfillment(of: [consumed], timeout: 1)
    }

    func testBluetoothAudioStatusIgnoresInactiveWiFiAndStaleCloudState() {
        for cloud in [CloudCallAudioState.idle, .failed("old relay failure")] {
            XCTAssertEqual(CallAudioStatusPresentation.text(
                transport: .bluetooth, bluetoothRunning: true, bluetoothError: nil,
                localAudioActive: false, cloudState: cloud), "已连接蓝牙 PCM 链路")
        }
        XCTAssertEqual(CallAudioStatusPresentation.text(
            transport: .bluetooth, bluetoothRunning: false, bluetoothError: "音频启动失败",
            localAudioActive: true, cloudState: .connected), "音频启动失败")
    }

    func testVoBLEReconnectWaitsForOldDisconnectionAndIgnoresUnrelatedCallback() {
        let old = UUID(), other = UUID()
        var barrier = VoBLEReconnectBarrier()
        barrier.begin(old)
        XCTAssertFalse(barrier.permitsConnection)
        XCTAssertFalse(barrier.finish(other))
        XCTAssertFalse(barrier.permitsConnection)
        XCTAssertEqual(barrier.disconnectingID, old)
        XCTAssertTrue(barrier.finish(old))
        XCTAssertTrue(barrier.permitsConnection)
        XCTAssertFalse(barrier.finish(old))
    }

    func testVoBLECancellationCanRecoverFromMissingCallbackOnlyAfterActualDisconnection() {
        let old = UUID(), other = UUID()
        var barrier = VoBLEReconnectBarrier()
        barrier.begin(old)
        XCTAssertFalse(barrier.finishIfDisconnected(other, state: .disconnected))
        for state: CBPeripheralState in [.connecting, .connected, .disconnecting] {
            XCTAssertFalse(barrier.finishIfDisconnected(old, state: state))
            XCTAssertFalse(barrier.permitsConnection)
        }
        XCTAssertTrue(barrier.finishIfDisconnected(old, state: .disconnected))
        XCTAssertTrue(barrier.permitsConnection)
        XCTAssertFalse(barrier.finishIfDisconnected(old, state: .disconnected))
    }

    func testVoBLEJitterUnderflowDoesNotDiscardDelayedAudio() {
        var jitter = VoBLEJitterBuffer(targetFrames: 3)
        let pcm = Data(repeating: 1, count: 320)
        for sequence in UInt32(10)...12 { XCTAssertTrue(jitter.insert(sequence: sequence, pcm: pcm)) }
        for sequence in UInt32(10)...12 { XCTAssertEqual(jitter.dequeue()?.sequence, sequence) }
        for _ in 0..<20 { XCTAssertNil(jitter.dequeue()) }
        for sequence in UInt32(13)...15 { XCTAssertTrue(jitter.insert(sequence: sequence, pcm: pcm)) }
        XCTAssertEqual(jitter.dequeue()?.sequence, 13)
        XCTAssertEqual(jitter.dequeue()?.concealed, false)
    }

    func testVoBLEJitterOverflowRetainsRecentAudioInsteadOfGrowingLatency() {
        var jitter = VoBLEJitterBuffer(targetFrames: 3)
        let pcm = Data(repeating: 1, count: 320)
        for sequence in UInt32(0)...8 { XCTAssertTrue(jitter.insert(sequence: sequence, pcm: pcm)) }
        XCTAssertEqual(jitter.dequeue()?.sequence, 1)
        for sequence in UInt32(2)...8 { XCTAssertEqual(jitter.dequeue()?.sequence, sequence) }
        XCTAssertNil(jitter.dequeue())
        XCTAssertFalse(jitter.insert(sequence: 0, pcm: pcm))
    }

    func testVoBLEJitterLongGapDoesNotRepeatOldSpeech() {
        var jitter = VoBLEJitterBuffer(targetFrames: 3)
        let pcm = Data(repeating: 1, count: 320)
        for sequence in [UInt32(0), 1, 20] { XCTAssertTrue(jitter.insert(sequence: sequence, pcm: pcm)) }
        XCTAssertEqual(jitter.dequeue()?.sequence, 0)
        XCTAssertEqual(jitter.dequeue()?.sequence, 1)
        let recovered = jitter.dequeue()
        XCTAssertEqual(recovered?.sequence, 20)
        XCTAssertEqual(recovered?.concealed, false)
    }

    func testVoBLEJitterAdaptsWithinThreeToEightFrames() {
        var jitter = VoBLEJitterBuffer(targetFrames: 4)
        for _ in 0..<10 { jitter.noteDiscontinuity() }
        XCTAssertEqual(jitter.targetFrames, 8)

        for sequence in 0..<60 {
            XCTAssertTrue(jitter.insert(sequence: UInt32(sequence), pcm: Data(repeating: 0, count: 320)))
            _ = jitter.dequeue()
        }
        XCTAssertEqual(jitter.targetFrames, 7)
    }

    @MainActor
    func testVoBLETransportBackpressureBoundsEightFramesAndRejectsStaleCall() async throws {
        let writer = VoBLEWriterProbe(canSend: false, maximumLength: 185)
        let transport = VoBLEGATTMediaTransport(writer: writer)
        try transport.start(identity: .init(callID: "call-a", generation: 4),
                            mediaKey: Data(repeating: 7, count: 32))
        for _ in 0..<10 { transport.enqueueCapturedPCM(Data(repeating: 1, count: 320)) }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(transport.queuedFrameCount, 8)
        XCTAssertEqual(transport.droppedFrameCount, 2)
        XCTAssertTrue(writer.writes.isEmpty)
        writer.canSend = true
        transport.peripheralIsReadyToSend()
        XCTAssertFalse(writer.writes.isEmpty)
        transport.stop(identity: .init(callID: "other", generation: 4))
        XCTAssertTrue(transport.isRunning)
        transport.stop(identity: .init(callID: "call-a", generation: 4))
        XCTAssertFalse(transport.isRunning)
    }

    func testVoBLEAudioGateRequiresMediaAndCallKit() {
        var gate = VoBLEAudioStartGate()
        gate.mediaReady = true
        XCTAssertFalse(gate.canStart)
        gate.callKitAudioActive = true
        XCTAssertTrue(gate.canStart)
        gate.mediaReady = false
        XCTAssertFalse(gate.canStart)
    }

    func testVoBLEAppManagedAudioDoesNotWaitForCallKit() {
        var gate = VoBLEAudioStartGate()
        gate.mediaReady = true
        XCTAssertFalse(gate.canStart)
        gate.appAudioSessionActive = true
        XCTAssertTrue(gate.canStart)
        gate.mediaReady = false
        XCTAssertFalse(gate.canStart)
        gate.mediaReady = true
        gate.appAudioSessionActive = false
        XCTAssertFalse(gate.canStart)
    }

    func testVoBLEOutgoingAdoptsAndroidCallIDAndStartsMediaOnce() {
        var lifecycle = VoBLECallLifecycleReducer()
        let pending = lifecycle.beginOutgoing(
            callID: "pending", generation: 4, number: "10086")
        XCTAssertEqual(pending.direction, "outgoing")
        XCTAssertTrue(pending.isProvisional)

        let event = VoBLEAndroidEvent(
            callID: "android-call", generation: 4, direction: "outgoing",
            state: "active", number: "10086")
        guard case let .active(active, startMedia) = lifecycle.apply(event) else {
            return XCTFail("expected active")
        }
        XCTAssertEqual(active.callID, "android-call")
        XCTAssertEqual(active.uuid, pending.uuid)
        XCTAssertFalse(active.isProvisional)
        XCTAssertTrue(startMedia)
        guard case let .active(repeated, repeatedStart) = lifecycle.apply(event) else {
            return XCTFail("expected repeated active")
        }
        XCTAssertEqual(repeated, active)
        XCTAssertFalse(repeatedStart)
    }

    func testVoBLEMatchingEndCleansUpOnceAndStaleEndIsIgnored() {
        var lifecycle = VoBLECallLifecycleReducer()
        _ = lifecycle.apply(VoBLEAndroidEvent(
            callID: "call-7", generation: 7, direction: "incoming",
            state: "incoming", number: "123"))
        XCTAssertEqual(lifecycle.current?.callID, "call-7")

        XCTAssertEqual(lifecycle.apply(VoBLEAndroidEvent(
            callID: "old", generation: 6, direction: "incoming",
            state: "ended", number: "")), .ignored)
        let end = VoBLEAndroidEvent(
            callID: "call-7", generation: 7, direction: "incoming",
            state: "ended", number: "")
        guard case .ended = lifecycle.apply(end) else { return XCTFail("expected ended") }
        XCTAssertNil(lifecycle.current)
        XCTAssertEqual(lifecycle.apply(end), .ignored)
    }

    func testWatchPayloadCarriesBluetoothTransportAndIdentityAliases() {
        let uuid = UUID()
        let payload = WatchCallPayload(
            callID: "push-call", callUUID: uuid, aliases: ["local:android:7"], phase: .active,
            number: "10010", callerName: nil, transport: "bluetooth",
            updatedAt: Date(timeIntervalSince1970: 42))
        XCTAssertEqual(payload.dictionary["transport"] as? String, "bluetooth")
        XCTAssertEqual(payload.dictionary["call_aliases"] as? [String], ["local:android:7"])
        let decoded = WatchCallPayload(dictionary: payload.dictionary)
        XCTAssertEqual(decoded?.transport, "bluetooth")
        XCTAssertTrue(decoded?.matches(callID: "local:android:7", callUUID: nil) == true)
        XCTAssertTrue(decoded?.matches(callID: nil, callUUID: uuid) == true)
        XCTAssertFalse(decoded?.matches(callID: "other", callUUID: UUID()) == true)
    }

    func testWatchPayloadDeduplicatesPrimaryIdentityFromAliases() {
        let payload = WatchCallPayload(
            callID: "same", callUUID: nil, aliases: ["same", "", "other"], phase: .ended,
            number: nil, callerName: nil, updatedAt: Date())
        XCTAssertEqual(payload.aliases, ["other"])
    }
    func testWatchMirrorPolicyRejectsStaleAndTombstonedStates() {
        let uuid = UUID()
        let active = WatchCallPayload(
            callID: "push-call", callUUID: uuid, aliases: ["local:call"], phase: .active,
            number: nil, callerName: nil, updatedAt: Date(timeIntervalSince1970: 20))
        let oldIncoming = WatchCallPayload(
            callID: "push-call", callUUID: uuid, aliases: ["local:call"], phase: .incoming,
            number: nil, callerName: nil, updatedAt: Date(timeIntervalSince1970: 10))
        XCTAssertTrue(WatchCallMirrorPolicy.isNewer(active, than: oldIncoming.updatedAt))
        XCTAssertFalse(WatchCallMirrorPolicy.isNewer(oldIncoming, than: active.updatedAt))
        XCTAssertTrue(WatchCallMirrorPolicy.isTombstoned(
            oldIncoming, endedCallIDs: ["local:call"], endedCallUUIDs: []))
        XCTAssertTrue(WatchCallMirrorPolicy.identityKeys(for: active).contains("uuid:\(uuid.uuidString.lowercased())"))
    }

    func testWatchPayloadRejectsConflictingUUIDWhenCallIDIsReused() {
        let first = WatchCallPayload(
            callID: "reused", callUUID: UUID(), phase: .active,
            number: nil, callerName: nil, updatedAt: Date())
        XCTAssertFalse(first.matches(callID: "reused", callUUID: UUID()))
        XCTAssertTrue(first.matches(callID: "reused", callUUID: nil))
    }

    func testVoBLEDiagnosticsRedactsSecretsAndMedia() {
        let sanitized = VoBLEDiagnosticsSnapshot.sanitize([
            "pcm_ready": "true",
            "phone_number": "+8613800000000",
            "media_key": "secret",
            "nonce": "secret",
            "authentication_tag": "secret",
            "audio_payload": "secret",
        ])
        XCTAssertEqual(sanitized, ["pcm_ready": "true"])
    }

    func testVoBLERecoveryAcceptsOnlySameGenerationWithinThreeSeconds() {
        let start = Date(timeIntervalSince1970: 100)
        let identity = VoBLEMediaSessionIdentity(callID: "call-4", generation: 4)
        let recovery = VoBLERecoveryPolicy(identity: identity, disconnectedAt: start)
        XCTAssertTrue(recovery.accepts(identity, at: start.addingTimeInterval(2.9)))
        XCTAssertFalse(recovery.accepts(
            .init(callID: "call-4", generation: 5), at: start.addingTimeInterval(1)))
        XCTAssertFalse(recovery.accepts(identity, at: start.addingTimeInterval(3.1)))
    }

    func testDialPadCanPresentBluetoothAsIndependentTransport() {
        let route = DialPadTransportPresentation.make(
            mode: .bluetooth,
            vowlanOnline: false,
            cloudOnline: false, bluetoothReady: true)
        XCTAssertEqual(route?.transport, .bluetooth)
        XCTAssertEqual(route?.title, "蓝牙")
    }

    func testVoBLEControlEnvelopeRoundTripsAndRejectsBadMagic() throws {
        let envelope = VoBLEControlEnvelope(
            command: "answer", callID: "call-7", generation: 0x0102030405060708,
            sessionID: Data([1, 2, 3, 4]), nonce: Data(repeating: 5, count: 12),
            ciphertext: Data([6, 7, 8]), authenticationTag: Data(repeating: 9, count: 16)
        )
        let encoded = try envelope.encoded()
        XCTAssertEqual(Array(encoded[4..<12]), [1, 2, 3, 4, 5, 6, 7, 8])
        XCTAssertEqual(try VoBLEControlEnvelope.decode(encoded), envelope)

        var corrupted = encoded
        corrupted[0] = 0
        XCTAssertThrowsError(try VoBLEControlEnvelope.decode(corrupted))

        for maximumPacketLength in [23, 185, 247] {
            let fragments = try VoBLEMessageFragmenter.encode(
                encoded, type: .control, messageID: 0x1234,
                maximumPacketLength: maximumPacketLength)
            XCTAssertTrue(fragments.allSatisfy { $0.count <= maximumPacketLength })
            var reassembler = VoBLEMessageReassembler()
            var message: VoBLEMessage?
            for fragment in fragments {
                message = try reassembler.append(
                    fragment, now: Date(timeIntervalSince1970: 10)) ?? message
            }
            XCTAssertEqual(message?.messageID, 0x1234)
            XCTAssertEqual(message?.payload, encoded)
        }
    }

    func testVoBLEPairingTranscriptAndSessionKeysAreDeterministic() throws {
        let androidPrivate = Data((1...32).map(UInt8.init))
        let iphonePrivate = Data((33...64).map(UInt8.init))
        let androidPublic = try Curve25519.KeyAgreement.PrivateKey(
            rawRepresentation: androidPrivate).publicKey.rawRepresentation
        let iphonePublic = try Curve25519.KeyAgreement.PrivateKey(
            rawRepresentation: iphonePrivate).publicKey.rawRepresentation
        let transcript = VoBLEPairingTranscript(
            androidIdentity: "samsung-test", androidPublicKey: androidPublic,
            iphonePublicKey: iphonePublic,
            androidNonce: Data(repeating: 0x11, count: 32),
            iphoneNonce: Data(repeating: 0x22, count: 32)
        )
        let android = try VoBLESessionAuthenticator.derivePairing(
            privateKey: androidPrivate, peerPublicKey: iphonePublic, transcript: transcript)
        let iphone = try VoBLESessionAuthenticator.derivePairing(
            privateKey: iphonePrivate, peerPublicKey: androidPublic, transcript: transcript)
        XCTAssertEqual(android, iphone)
        XCTAssertEqual(android.pairingKey.map { String(format: "%02x", $0) }.joined(),
                       "41cef6294f3575441997664149bd8a014c8db026ad3a5312410be90f7d76c48a")
        XCTAssertEqual(android.sas, "922247")

        let modified = VoBLEPairingTranscript(
            androidIdentity: "samsung-modified", androidPublicKey: androidPublic,
            iphonePublicKey: iphonePublic,
            androidNonce: Data(repeating: 0x11, count: 32),
            iphoneNonce: Data(repeating: 0x22, count: 32)
        )
        let modifiedMaterial = try VoBLESessionAuthenticator.derivePairing(
            privateKey: androidPrivate, peerPublicKey: iphonePublic, transcript: modified)
        XCTAssertNotEqual(modifiedMaterial.pairingKey, android.pairingKey)

        let first = try VoBLESessionAuthenticator.deriveSessionKeys(
            pairingKey: android.pairingKey, sessionID: Data(repeating: 3, count: 16),
            callID: "call-1", generation: 1)
        let reconnect = try VoBLESessionAuthenticator.deriveSessionKeys(
            pairingKey: android.pairingKey, sessionID: Data(repeating: 4, count: 16),
            callID: "call-1", generation: 1)
        XCTAssertNotEqual(first.control, first.media)
        XCTAssertNotEqual(first.media, first.reconnect)
        XCTAssertNotEqual(first, reconnect)
        XCTAssertEqual(try VoBLESessionAuthenticator.deriveSessionKeys(
            pairingKey: android.pairingKey, sessionID: Data(repeating: 5, count: 16),
            callID: "", generation: 0).control.count, 32)
        let message = Data("authenticated-control".utf8)
        let tag = try VoBLESessionAuthenticator.tag(message: message, key: first.control)
        XCTAssertTrue(VoBLESessionAuthenticator.authenticate(
            message: message, tag: tag, key: first.control))
        XCTAssertFalse(VoBLESessionAuthenticator.authenticate(
            message: message, tag: tag, key: Data(repeating: 0, count: 32)))
        let reconnectTag = try VoBLESessionAuthenticator.reconnectTag(
            pairingKey: android.pairingKey, transcript: transcript)
        XCTAssertEqual(reconnectTag.count, 16)
        XCTAssertEqual(reconnectTag.map { String(format: "%02x", $0) }.joined(),
                       "a09d46e2afc3444bffc9013831d265c7")
        XCTAssertEqual(reconnectTag, try VoBLESessionAuthenticator.reconnectTag(
            pairingKey: android.pairingKey, transcript: transcript))
        XCTAssertNotEqual(reconnectTag, try VoBLESessionAuthenticator.reconnectTag(
            pairingKey: android.pairingKey, transcript: modified))
        XCTAssertEqual(try VoBLESessionAuthenticator.confirmationTag(
            pairingKey: android.pairingKey, challengeID: "challenge-1").count, 16)
    }

    func testVoBLEReplayWindowRejectsDuplicateExpiredAndRevokedPeer() {
        let now = Date(timeIntervalSince1970: 100)
        var window = VoBLEReplayWindow(maximumAge: 30, capacity: 4)
        XCTAssertTrue(window.accept(nonce: Data([1]), timestamp: now, now: now))
        XCTAssertFalse(window.accept(nonce: Data([1]), timestamp: now, now: now))
        XCTAssertFalse(window.accept(
            nonce: Data([2]), timestamp: now.addingTimeInterval(-31), now: now))
        window.revoke()
        XCTAssertFalse(window.accept(nonce: Data([3]), timestamp: now, now: now))
    }

    func testVoBLEConnectionRequiresAuthenticationAndControlSubscription() {
        var reducer = VoBLEConnectionReducer()
        reducer.apply(.bluetoothPoweredOn)
        reducer.apply(.discovered(UUID()))
        reducer.apply(.connected)
        reducer.apply(.characteristicsReady)
        reducer.apply(.controlSubscription(true))
        XCTAssertNotEqual(reducer.state, .ready)

        reducer.apply(.authenticationFailed("wrong key"))
        XCTAssertEqual(reducer.state, .failed("wrong key"))
        reducer.apply(.restored(UUID()))
        XCTAssertEqual(reducer.state, .connecting)
        reducer.apply(.characteristicsReady)
        reducer.apply(.controlSubscription(true))
        reducer.apply(.authenticated(identity: "samsung-test"))
        XCTAssertEqual(reducer.state, .ready)
    }

    func testVoBLEPairingFailureExplainsHowToRecoverStaleCredentials() {
        XCTAssertEqual(
            VoBLEPairingRecovery.userMessage(for: "peer is already paired; authenticated reconnect required"),
            "Android 仍保存旧的 VoBLE 凭据。请在 Android AirSIM → 设置 → VoBLE 认证中清除旧配对，再重新配对。"
        )
        XCTAssertEqual(
            VoBLEPairingRecovery.userMessage(for: "reconnect authentication failed"),
            "两端 VoBLE 密钥不一致。请在 Android AirSIM → 设置 → VoBLE 认证中清除旧配对，再重新配对。"
        )
        XCTAssertEqual(
            VoBLEPairingRecovery.userMessage(for: "peer is not paired"),
            "Android 已没有对应的 VoBLE 凭据。请清除本机旧凭据，然后重新核对安全码。"
        )
        XCTAssertEqual(VoBLEPairingRecovery.userMessage(for: "蓝牙配对失败"), "蓝牙配对失败")
    }

    func testVoBLEControlLedgerRejectsStaleResponseAndExpiresDeadline() {
        var ledger = VoBLEControlRequestLedger()
        let now = Date(timeIntervalSince1970: 100)
        ledger.begin(requestID: "request-1", generation: 7, deadline: now.addingTimeInterval(1))
        XCTAssertEqual(ledger.resolve(requestID: "request-1", generation: 6), .stale)
        XCTAssertEqual(ledger.resolve(requestID: "missing", generation: 7), .missing)
        XCTAssertEqual(ledger.expire(now: now.addingTimeInterval(1.001)), ["request-1"])
    }

    @MainActor
    func testExplicitBluetoothFailureDoesNotStartVoWLANOrCloud() {
        final class FakeBluetooth: VoBLECentralControlling {
            var starts = 0
            var stops = 0
            func start() { starts += 1 }
            func stop() { stops += 1 }
        }
        let bluetooth = FakeBluetooth()
        let controller = VoBLEModeController(bluetooth: bluetooth)
        let actions = controller.activate(.bluetooth)
        XCTAssertEqual(bluetooth.starts, 1)
        XCTAssertFalse(actions.startVoWLAN)
        XCTAssertFalse(actions.startCloud)
        XCTAssertFalse(controller.shouldFallbackAfterBluetoothFailure)
    }

    @MainActor
    func testVoBLEStaysLinkedAcrossConnectionModeSwitches() {
        final class FakeBluetooth: VoBLECentralControlling {
            var starts = 0
            var stops = 0
            func start() { starts += 1 }
            func stop() { stops += 1 }
        }
        let bluetooth = FakeBluetooth()
        let controller = VoBLEModeController(bluetooth: bluetooth)
        _ = controller.activate(.vowlan)
        _ = controller.activate(.cloud)
        _ = controller.activate(.automatic)
        XCTAssertEqual(bluetooth.starts, 3)
        XCTAssertEqual(bluetooth.stops, 0)
    }

    func testVoBLEAutoReconnectBackoffAndTargeting() {
        XCTAssertEqual(VoBLEAutoReconnectPolicy.delay(forAttempt: 1), 1)
        XCTAssertEqual(VoBLEAutoReconnectPolicy.delay(forAttempt: 2), 2)
        XCTAssertEqual(VoBLEAutoReconnectPolicy.delay(forAttempt: 3), 4)
        XCTAssertEqual(VoBLEAutoReconnectPolicy.delay(forAttempt: 5), 16)
        XCTAssertEqual(VoBLEAutoReconnectPolicy.delay(forAttempt: 99), 30)
        XCTAssertTrue(VoBLEAutoReconnectPolicy.shouldReconnect(
            enabled: true, known: true, selected: true, state: .stopped))
        XCTAssertTrue(VoBLEAutoReconnectPolicy.shouldReconnect(
            enabled: true, known: true, selected: true, state: .failed("x")))
        XCTAssertFalse(VoBLEAutoReconnectPolicy.shouldReconnect(
            enabled: false, known: true, selected: true, state: .stopped))
        XCTAssertFalse(VoBLEAutoReconnectPolicy.shouldReconnect(
            enabled: true, known: false, selected: true, state: .stopped))
        XCTAssertFalse(VoBLEAutoReconnectPolicy.shouldReconnect(
            enabled: true, known: true, selected: false, state: .stopped))
        XCTAssertFalse(VoBLEAutoReconnectPolicy.shouldReconnect(
            enabled: true, known: true, selected: true, state: .ready))
    }

    @MainActor
    func testRemovingPairingResumesScanningButDoesNotReactivateDisabledMode() {
        final class BluetoothTransport: VoBLECentralControlling {
            var operations: [String] = []
            func start() { operations.append("scan") }
            func stop() { operations.append("disconnect") }
        }
        let bluetooth = BluetoothTransport()
        VoBLEPairingConnectionReset.perform(on: bluetooth, resumeScanning: true)
        XCTAssertEqual(bluetooth.operations, ["disconnect", "scan"])
        bluetooth.operations.removeAll()
        VoBLEPairingConnectionReset.perform(on: bluetooth, resumeScanning: false)
        XCTAssertEqual(bluetooth.operations, ["disconnect"])
    }

    func testVoBLECachedConnectionExpiresWithoutInterruptingAuthenticationOrReadyPeer() {
        XCTAssertFalse(VoBLEConnectionTimeoutPolicy.shouldExpire(
            state: .connecting, enabled: true, elapsed: 7.9))
        XCTAssertTrue(VoBLEConnectionTimeoutPolicy.shouldExpire(
            state: .connecting, enabled: true, elapsed: 8))
        XCTAssertFalse(VoBLEConnectionTimeoutPolicy.shouldExpire(
            state: .connecting, enabled: false, elapsed: 20))
        for state in [VoBLEConnectionState.ready, .stopped] {
            XCTAssertFalse(VoBLEConnectionTimeoutPolicy.shouldExpire(
                state: state, enabled: true, elapsed: 20))
        }
    }

    func testConnectionModePreferenceMigratesLegacyLocalModeAndPersistsBluetooth() {
        let suite = "airsim-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        defaults.set(true, forKey: LocalModePreference.key)
        XCTAssertEqual(ConnectionModePreference.selected(defaults: defaults), .vowlan)

        ConnectionModePreference.set(.bluetooth, defaults: defaults)
        XCTAssertEqual(ConnectionModePreference.selected(defaults: defaults), .bluetooth)
        XCTAssertFalse(LocalModePreference.isEnabled(defaults: defaults))
        XCTAssertFalse(CloudModePreference.isEnabled(defaults: defaults))
    }

    @MainActor
    func testLegacyDialHasStableIDAndNeverConfirmsAnUnrelatedSameNumberCall() async throws {
        let boundary = R18DialHTTPFailureProbe()
        let secret = try VoWLANCredential(secret: Data(repeating: 7, count: 32))
        let endpoint = try VoWLANEndpoint(host: "192.168.50.3", controlPort: 7592, pcmPort: 7593)
        let api = AirSIMAPI(route: .vowlan(endpoint: endpoint, credential: secret), transport: boundary)
        let intent = UUID()
        do { try await api.dial(number: "fixture", operationID: intent); XCTFail("Must propagate unknown result") }
        catch { XCTAssertTrue(error is URLError) }
        let requests = await boundary.requests
        XCTAssertEqual(requests.count, 1, "No replay or same-number state recovery")
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: requests[0].httpBody!) as? [String: String])
        XCTAssertEqual(payload["operation_id"], intent.uuidString.lowercased())
        XCTAssertEqual(requests[0].httpMethod, "POST")
    }

    @MainActor
    func testVoWLANTransportFailureNeverReplaysDialThroughCloud() async throws {
        let local = OutgoingCallServiceProbe(dialError: URLError(.timedOut))
        var cloudAttempts = 0
        do {
            _ = try await OutgoingCallRouteCoordinator.start(number: "fixture", vowlanService: local,
                cloudModeEnabled: true) { cloudAttempts += 1; return "cloud-call" }
            XCTFail("Unknown dial outcome must not be retried")
        } catch { XCTAssertTrue(error is URLError) }
        XCTAssertEqual(cloudAttempts, 0)
        let actions = await local.recordedActions()
        XCTAssertEqual(actions, ["warm", "dial:fixture"])
    }

    @MainActor
    func testVoWLANAgentRejectionDoesNotReplayDialThroughCloud() async {
        let local = OutgoingCallServiceProbe(
            dialError: APIError.http(502, "Android Telecom 拒绝拨号")
        )
        var cloudAttempts = 0

        do {
            _ = try await OutgoingCallRouteCoordinator.start(
                number: "10086",
                vowlanService: local,
                cloudModeEnabled: true
            ) {
                cloudAttempts += 1
                return "cloud-call"
            }
            XCTFail("Agent 已明确拒绝时不得通过云端重放非幂等拨号")
        } catch APIError.http(let status, _) {
            XCTAssertEqual(status, 502)
        } catch {
            XCTFail("预期保留 Agent HTTP 错误，实际为 \(error)")
        }

        XCTAssertEqual(cloudAttempts, 0)
    }

    func testVoWLANDialWaitsPastSamsungTelecomAcknowledgementWindow() {
        XCTAssertGreaterThan(AirSIMAPI.voWLANDialTimeout, 12)
    }

    func testOfficialReleaseRelayDefaultPreservesCustomAndResignedBuilds() {
        let official = "https://airsim-push.remotepilot.site"
        let custom = "https://relay.example.org:8443"
        XCTAssertEqual(RelayConfiguration.effectiveURL(stored: nil, buildSetting: official,
            bundleID: RelayConfiguration.maintainerBundleID), official)
        XCTAssertEqual(RelayConfiguration.effectiveURL(stored: custom, buildSetting: official,
            bundleID: RelayConfiguration.maintainerBundleID), custom)
        XCTAssertEqual(RelayConfiguration.effectiveURL(stored: nil, buildSetting: official,
            bundleID: "org.example.sideload"), "")
        XCTAssertEqual(RelayConfiguration.effectiveURL(stored: nil, buildSetting: custom,
            bundleID: "org.example.sideload"), custom)
    }

    func testMaintainerBundleUsesDedicatedRelayFallback() {
        XCTAssertEqual(
            RelayConfiguration.effectiveURL(
                stored: nil,
                buildSetting: "",
                bundleID: "com.eric3u.airsim"
            ),
            "https://airsim-push.remotepilot.site"
        )
        XCTAssertEqual(
            RelayConfiguration.effectiveURL(
                stored: nil,
                buildSetting: "",
                bundleID: "org.example.airsim"
            ),
            ""
        )
        XCTAssertEqual(
            RelayConfiguration.effectiveURL(
                stored: "https://push.remotepilot.site/",
                buildSetting: "",
                bundleID: "com.eric3u.airsim"
            ),
            "https://airsim-push.remotepilot.site"
        )
        XCTAssertEqual(
            RelayConfiguration.effectiveURL(
                stored: "https://push.remotepilot.site/",
                buildSetting: "",
                bundleID: "org.example.airsim"
            ),
            "https://push.remotepilot.site/"
        )
        XCTAssertEqual(
            RelayConfiguration.effectiveURL(
                stored: "http://airsim-push.remotepilot.site",
                buildSetting: "",
                bundleID: "com.eric3u.airsim"
            ),
            "https://airsim-push.remotepilot.site"
        )
        XCTAssertEqual(
            RelayConfiguration.effectiveURL(
                stored: "https:",
                buildSetting: "",
                bundleID: "com.eric3u.airsim"
            ),
            "https://airsim-push.remotepilot.site"
        )
        XCTAssertEqual(
            RelayConfiguration.effectiveURL(
                stored: nil,
                buildSetting: "http:",
                bundleID: "com.eric3u.airsim"
            ),
            "https://airsim-push.remotepilot.site"
        )
    }

    func testRelayHealthRequiresAirSIMServiceIdentity() {
        let airSIM = Data(#"{"ok":true,"service":"airsim-push-relay","version":"0.2.1"}"#.utf8)
        let djonehub = Data(#"{"ok":true,"service":"djonehub-push-relay","version":"1.0.0"}"#.utf8)
        XCTAssertTrue(RelayHealthValidation.accepts(statusCode: 200, data: airSIM))
        XCTAssertFalse(RelayHealthValidation.accepts(statusCode: 200, data: djonehub))
        XCTAssertFalse(RelayHealthValidation.accepts(statusCode: 503, data: airSIM))
    }

    func testRelayQuotaResponseExplainsRegistrationFailure() {
        let response = Data("error code: 1027".utf8)
        let error = CloudAgentStatusError.relayFailure(statusCode: 429, data: response)
        guard case .requestLimitExceeded = error else {
            return XCTFail("Cloudflare 1027 must not be reported as an invalid Relay response")
        }
        XCTAssertTrue(error.localizedDescription.contains("额度"))
    }

    func testDialTargetCannotSupplyMissingHeartbeatOrOverrideManualCloudMode() {
        for heartbeat in [nil, false, true] as [Bool?] {
            let cloud = ConnectionModePresentation.make(selectedMode: .cloud,
                vowlanOnline: true, bluetoothReady: true, cloudModeEnabled: true,
                cloudOnline: heartbeat, cloudTargetKnown: true)
            XCTAssertEqual(cloud.mode, .cloud)
            XCTAssertEqual(cloud.status, heartbeat == nil ? "心跳待确认" : (heartbeat == true ? "已连接" : "不可达"))
        }
        let auto = ConnectionModePresentation.make(selectedMode: .automatic,
            vowlanOnline: false, bluetoothReady: false, cloudModeEnabled: true,
            cloudOnline: false, cloudTargetKnown: true)
        XCTAssertEqual(auto.mode, .cloud)
        XCTAssertEqual(auto.status, "不可达")
    }

    func testCurrentModePrefersVoWLANAndReportsCloudFailure() {
        XCTAssertEqual(
            ConnectionModePresentation.make(
                selectedMode: .automatic,
                vowlanOnline: true,
                bluetoothReady: true,
                cloudModeEnabled: true,
                cloudOnline: true
            ).mode,
            .vowlan
        )
        let bluetooth = ConnectionModePresentation.make(
            selectedMode: .automatic,
            vowlanOnline: false,
            bluetoothReady: true,
            cloudModeEnabled: true,
            cloudOnline: true
        )
        XCTAssertEqual(bluetooth.mode, .bluetooth)
        XCTAssertEqual(bluetooth.status, "已连接")
        let cloud = ConnectionModePresentation.make(
            selectedMode: .automatic,
            vowlanOnline: false,
            bluetoothReady: false,
            cloudModeEnabled: true,
            cloudOnline: true
        )
        XCTAssertEqual(cloud.mode, .cloud)
        XCTAssertEqual(cloud.status, "已连接")

        let unreachable = ConnectionModePresentation.make(
            selectedMode: .cloud,
            vowlanOnline: false,
            bluetoothReady: false,
            cloudModeEnabled: true,
            cloudOnline: false
        )
        XCTAssertEqual(unreachable.mode, .cloud)
        XCTAssertEqual(unreachable.status, "不可达")
    }

    func testExplicitCloudAnswerDoesNotFallBackToVoWLAN() {
        XCTAssertEqual(
            CallTransportPolicy.preferred(
                mode: .cloud,
                vowlanReady: true,
                cloudMediaAvailable: true
            ),
            .cloud
        )
        XCTAssertNil(
            CallTransportPolicy.preferred(
                mode: .cloud,
                vowlanReady: true,
                cloudMediaAvailable: false
            )
        )
        XCTAssertEqual(
            CallTransportPolicy.preferred(
                mode: .automatic,
                vowlanReady: true,
                cloudMediaAvailable: true
            ),
            .vowlan
        )
        XCTAssertEqual(
            CallTransportPolicy.preferred(
                mode: .vowlan,
                vowlanReady: true,
                cloudMediaAvailable: true
            ),
            .vowlan
        )
        XCTAssertNil(
            CallTransportPolicy.preferred(
                mode: .vowlan,
                vowlanReady: false,
                cloudMediaAvailable: true
            )
        )
    }

    func testPeerConnectedCarriesItsRole() throws {
        let peer = try XCTUnwrap(CloudPCMControlMessage.decode(#"{"event":"peer_connected","role":"agent"}"#))
        XCTAssertEqual(peer.status, "peer_connected")
        XCTAssertEqual(peer.role, "agent")
        XCTAssertNil(try XCTUnwrap(CloudPCMControlMessage.decode(#"{"status":"answer_ok","call_id":"x"}"#)).role)
    }

    func testRelayCapacityFailureIsDistinguishable() {
        guard case let .relayUnavailable(status, detail) = CloudCallControlClientError.from(
            statusCode: 503, detail: "relay_capacity_exhausted") else { return XCTFail("503 is a Relay failure") }
        XCTAssertEqual(status, 503)
        XCTAssertEqual(detail, "relay_capacity_exhausted")
        XCTAssertEqual(CloudCallControlClientError.from(statusCode: 429, detail: nil).errorDescription,
                       "Relay 拒绝了通话控制（HTTP 429）", "The visible message is unchanged")
        guard case .rejected("bad") = CloudCallControlClientError.from(statusCode: 400, detail: "bad") else {
            return XCTFail("400 stays a rejection")
        }
    }

    func testOnlyErrorsNamingThisAnswerCanFailIt() throws {
        let uuid = try XCTUnwrap(UUID(uuidString: "6F9619FF-8B86-D011-B42D-00C04FC964FF"))
        func identifies(_ json: String) throws -> Bool {
            try XCTUnwrap(CloudPCMControlMessage.decode(json)).identifiesAnswer(callID: "c1", uuid: uuid, generation: 2)
        }
        let id = #""call_id":"c1","call_uuid":"6f9619ff-8b86-d011-b42d-00c04fc964ff","generation":2"#
        XCTAssertTrue(try identifies(#"{"status":"action_error",\#(id)}"#), "Standalone: identity, no action")
        XCTAssertTrue(try identifies(#"{"status":"action_error","action":"answer",\#(id)}"#), "AVF answer error")
        // AVF answers Relay events (peer_connected, owner_claimed) with this exact reply.
        XCTAssertFalse(try identifies(#"{"status":"action_error","message":"公网控制不属于当前通话"}"#))
        XCTAssertFalse(try identifies(#"{"status":"action_error","action":"end",\#(id)}"#), "Another action's error")
        XCTAssertFalse(try identifies(
            #"{"status":"action_error","call_id":"c1","call_uuid":"6f9619ff-8b86-d011-b42d-00c04fc964ff","generation":1}"#))
    }

    func testCloudAnswerFailureNotificationShowsWhileTheAppIsOpen() {
        let content = CloudAnswerFailureNotifier.content(for: .androidNoAudio(callAnswered: false))
        XCTAssertEqual(content.title, "通话未接通")
        XCTAssertEqual(content.body, "设备无法传送语音：检查设备的音频桥服务与权限后重试")
        XCTAssertTrue(CloudAnswerFailureNotifier.presentsInForeground(content.userInfo))
        XCTAssertFalse(CloudAnswerFailureNotifier.presentsInForeground(["event": "incoming_sms"]))
        XCTAssertEqual(CloudAnswerFailureNotifier.content(for: .answeredElsewhere).body, "已在其他设备接听")
    }

    func testCloudSelfTestReportOnlyPassesWhenEveryStagePasses() {
        var report = CloudSelfTestReport.initial
        XCTAssertFalse(report.allPassed)
        XCTAssertEqual(report.steps.map(\.id), CloudSelfTestStepID.allCases)

        for id in CloudSelfTestStepID.allCases {
            report.update(id, state: .passed, detail: "通过")
        }
        report.completedAt = Date()
        XCTAssertTrue(report.allPassed)

        report.update(.agentHeartbeat, state: .failed, detail: "无心跳")
        XCTAssertFalse(report.allPassed)
        XCTAssertTrue(report.copyText.contains("Agent 心跳"))
        XCTAssertTrue(report.copyText.contains("FAIL"))
        XCTAssertFalse(report.copyText.contains("device_secret"))
    }

    func testLiveActivityIncludesCurrentAndroidAgentIdentity() {
        let agent = AndroidAgentPresentation(
            id: "samsung-1",
            deviceName: "samsung SM-F766U",
            phoneNumber: "+15550100",
            agentKind: "standalone",
            cloudOnline: true,
            vowlanOnline: true,
            bluetoothOnline: true,
            isCurrent: true
        )
        let state = LiveActivityStateBuilder.make(
            call: nil,
            callerName: nil,
            moduleOnline: true,
            transport: .vowlan,
            radio: nil,
            agent: LiveActivityAgentSnapshot(agent: agent, pairedAgentCount: 2),
            idleStartedAt: Date(timeIntervalSince1970: 1)
        )

        XCTAssertEqual(state.agentDeviceName, "samsung SM-F766U")
        XCTAssertEqual(state.agentPhoneNumber, "+15550100")
        XCTAssertEqual(state.agentKind, "standalone")
        XCTAssertEqual(state.pairedAgentCount, 2)
        XCTAssertEqual(state.vowlanOnline, true)
        XCTAssertEqual(state.bluetoothOnline, true)
        XCTAssertEqual(state.cloudOnline, true)
    }

    func testCallKitAudioSessionIsNotDeactivatedByStandbySuspend() {
        XCTAssertFalse(BackgroundStandbySuspensionPolicy.shouldDeactivateSession(
            callKitAudioActive: true))
        XCTAssertTrue(BackgroundStandbySuspensionPolicy.shouldDeactivateSession(
            callKitAudioActive: false))
        XCTAssertFalse(BackgroundStandbySuspensionPolicy.shouldRunStandby(
            callKitAudioActive: true))
        XCTAssertTrue(BackgroundStandbySuspensionPolicy.shouldRunStandby(
            callKitAudioActive: false))
    }

    func testLiveActivityNumberShowsFullSyncedNumber() {
        XCTAssertEqual(LiveActivityNumberFormatter.display("+447471840835"), "+447471840835")
        XCTAssertEqual(LiveActivityNumberFormatter.display("+14155551234"), "+14155551234")
        XCTAssertEqual(LiveActivityNumberFormatter.display("+8615502030017"), "+8615502030017")
        XCTAssertEqual(LiveActivityNumberFormatter.display("+85291234567"), "+85291234567")
        XCTAssertEqual(LiveActivityNumberFormatter.display("13800138000"), "13800138000")
        XCTAssertEqual(LiveActivityNumberFormatter.display(""), "未配置")
    }

    func testLiveActivityGridPagingAdaptsWithoutLosingDevices() {
        let numbers: [[SIMSignalSummary]] = [[.init(id: 0, title: "SIM 1", signal: nil, phoneNumber: "13800000000"),
                                             .init(id: 1, title: "SIM 2", signal: nil, phoneNumber: "13900000000")]]
        XCTAssertEqual(LiveActivityAgentPaging.capacity(showNumbers: false, signals: numbers), 6)
        XCTAssertEqual(LiveActivityAgentPaging.capacity(showNumbers: true, signals: numbers), 4)
        XCTAssertEqual(LiveActivityAgentPaging.capacity(showNumbers: true, signals: []), 6)
        for size in [4, 6] {
            XCTAssertEqual(LiveActivityAgentPaging.pageCount(for: 0, pageSize: size), 1)
            let pages = LiveActivityAgentPaging.pageCount(for: 13, pageSize: size)
            let rows = (0..<pages).flatMap { LiveActivityAgentPaging.slice(Array(0..<13), requestedPage: $0, pageSize: size) }
            XCTAssertEqual(rows, Array(0..<13))
            XCTAssertEqual(LiveActivityAgentPaging.slice(Array(0..<13), requestedPage: 99, pageSize: size), [12])
        }
        XCTAssertEqual(LiveActivityAgentPaging.columns(pageSize: 6, count: 6), 3)
        XCTAssertEqual(LiveActivityAgentPaging.columns(pageSize: 4, count: 4), 2)
        XCTAssertEqual(LiveActivityAgentPaging.columns(pageSize: 6, count: 1), 1)
        XCTAssertEqual(LiveActivityAgentPaging.pageIndex(2, for: 7, pageSize: 6), 1)
        XCTAssertEqual(LiveActivityAgentPaging.normalizedSize(999), 2)
    }

    func testLiveActivityPinnedAgentsMoveToTop() {
        let suite = "AirSIMTests.live-activity-order.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        func agent(_ id: String) -> AndroidAgentPresentation {
            AndroidAgentPresentation(id: id, deviceName: id, phoneNumber: nil,
                agentKind: "standalone", cloudOnline: false, vowlanOnline: false,
                bluetoothOnline: false, isCurrent: false)
        }
        let values = [agent("a"), agent("b"), agent("c")]
        XCTAssertEqual(LiveActivityAgentOrder.ordered(values, defaults: defaults).map(\.id), ["a", "b", "c"])
        LiveActivityAgentOrder.togglePin("c", defaults: defaults)
        XCTAssertEqual(LiveActivityAgentOrder.ordered(values, defaults: defaults).map(\.id), ["c", "a", "b"])
        LiveActivityAgentOrder.move("b", by: -1, agents: values, defaults: defaults)
        XCTAssertEqual(LiveActivityAgentOrder.ordered(values, defaults: defaults).map(\.id), ["c", "b", "a"])
    }

    func testVerboseRelayFilterIncludesCloudDetails() {
        XCTAssertTrue(AgentVerboseTraceFilter.relay.matches(
            source: "APP", category: "cloud-call-control", isFailure: false))
        XCTAssertTrue(AgentVerboseTraceFilter.relay.matches(
            source: "APP", category: "cloud-call-audio", isFailure: false))
        XCTAssertTrue(AgentVerboseTraceFilter.relay.matches(
            source: "APP", category: "cloud-media-health", isFailure: false))
        XCTAssertTrue(AgentVerboseTraceFilter.relay.matches(
            source: "RELAY", category: "relay", isFailure: false))
        XCTAssertFalse(AgentVerboseTraceFilter.relay.matches(
            source: "APP", category: "vowlan", isFailure: false))
    }

    @MainActor
    func testSIMSwapEmptyNumberDoesNotKeepTheOldNumber() {
        let slot = AndroidSIMSlot(id: "sim-1", label: "SIM 1", number: "", isDefault: true,
            slotIndex: 0, subID: 1, carrierName: "", isEmbedded: false,
            isDefaultVoice: true, isDefaultSMS: false)
        XCTAssertNil(AppModel.agentPhoneNumber(nil, slots: [slot]))
        XCTAssertEqual(AppModel.agentPhoneNumber("+15550199", slots: [slot]), "+15550199")
    }

    @MainActor
    func testSMSNotificationLedgerUsesAgentAndDeliveryIdentity() {
        let suite = "AirSIMTests.sms-notification-ledger.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let coordinator = SMSNotificationCoordinator(defaults: defaults)

        let first = coordinator.key(agentID: "agent-a", deliveryID: "delivery-1")
        XCTAssertEqual(first, coordinator.key(agentID: "agent-a", deliveryID: "delivery-1"))
        XCTAssertNotEqual(first, coordinator.key(agentID: "agent-b", deliveryID: "delivery-1"))
        XCTAssertNotEqual(first, coordinator.key(agentID: "agent-a", deliveryID: "delivery-2"))
        XCTAssertEqual(coordinator.identifier(for: first), coordinator.identifier(for: first))

        XCTAssertNotNil(coordinator.claimLocal(agentID: "agent-a", deliveryID: "delivery-1"))
        XCTAssertNil(coordinator.claimLocal(agentID: "agent-a", deliveryID: "delivery-1"))
        coordinator.markPush(agentID: "agent-a", deliveryID: "delivery-2")
        XCTAssertNil(coordinator.claimLocal(agentID: "agent-a", deliveryID: "delivery-2"))
        // Old Relay payload omitted agent_id; a later scoped local sync must
        // still see the push by delivery ID.
        coordinator.markPush(agentID: nil, deliveryID: "delivery-legacy")
        XCTAssertNil(coordinator.claimLocal(agentID: "agent-a", deliveryID: "delivery-legacy"))
    }

    func testPairingRecordsFollowAgentWithoutDuplicatingAfterAddressChange() throws {
        let suite = "AirSIMTests.pairing-records.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let firstCredential = try VoWLANCredential(secret: Data(repeating: 1, count: 32))
        let secondCredential = try VoWLANCredential(secret: Data(repeating: 2, count: 32))
        let firstEndpoint = try VoWLANEndpoint(host: "192.168.1.10", controlPort: 7592, pcmPort: 7593)
        let secondEndpoint = try VoWLANEndpoint(host: "192.168.1.11", controlPort: 7592, pcmPort: 7593)

        VoWLANPairingRecordStore.remember(
            agentID: "agent-a", credential: firstCredential, endpoint: firstEndpoint,
            deviceName: "Android A", defaults: defaults)
        XCTAssertEqual(VoWLANPairingRecordStore.records(defaults: defaults).count, 1)
        XCTAssertEqual(VoWLANPairingRecordStore.records(defaults: defaults).first?.id,
                       VoWLANPairingRecordStore.pairingID(for: firstCredential, agentID: "agent-a"))

        // Re-pairing the same Agent must replace its active secret, not add a
        // second stale record, while keeping the old address as history.
        VoWLANPairingRecordStore.remember(
            agentID: "agent-a", credential: secondCredential, endpoint: secondEndpoint,
            deviceName: "Android A", defaults: defaults)
        let replaced = VoWLANPairingRecordStore.records(defaults: defaults)
        XCTAssertEqual(replaced.count, 1)
        XCTAssertEqual(replaced.first?.id, VoWLANPairingRecordStore.pairingID(for: secondCredential, agentID: "agent-a"))
        XCTAssertEqual(replaced.first?.endpoints.count, 2)

        let thirdCredential = try VoWLANCredential(secret: Data(repeating: 3, count: 32))
        VoWLANPairingRecordStore.remember(
            agentID: "agent-b", credential: thirdCredential, endpoint: firstEndpoint,
            deviceName: "Android B", defaults: defaults)
        XCTAssertEqual(VoWLANPairingRecordStore.records(defaults: defaults).count, 2)
        VoWLANPairingRecordStore.remove(agentID: "agent-a", defaults: defaults)
        XCTAssertEqual(VoWLANPairingRecordStore.records(defaults: defaults).map(\.agentID), ["agent-b"])
        VoWLANPairingRecordStore.removeAll(defaults: defaults)
        XCTAssertTrue(VoWLANPairingRecordStore.records(defaults: defaults).isEmpty)
    }

    func testAndroidAgentCycleVisitsEveryPairedDevice() {
        let agents = ["a", "b", "c", "d", "e"].map { id in
            AndroidAgentPresentation(
                id: id, deviceName: id, phoneNumber: nil, agentKind: "standalone",
                cloudOnline: true, vowlanOnline: false, bluetoothOnline: false,
                isCurrent: false
            )
        }

        XCTAssertEqual(AndroidAgentCycle.nextID(in: agents, currentID: "a"), "b")
        XCTAssertEqual(AndroidAgentCycle.nextID(in: agents, currentID: "b"), "c")
        XCTAssertEqual(AndroidAgentCycle.nextID(in: agents, currentID: "c"), "d")
        XCTAssertEqual(AndroidAgentCycle.nextID(in: agents, currentID: "d"), "e")
        XCTAssertEqual(AndroidAgentCycle.nextID(in: agents, currentID: "e"), "a")
        XCTAssertNil(AndroidAgentCycle.nextID(in: Array(agents.prefix(1)), currentID: "a"))
    }

    func testLiveActivityCarriesAllAgentRowsAndMarksSelectedOne() {
        let agents = [
            AndroidAgentPresentation(
                id: "samsung", deviceName: "Samsung Flip7", phoneNumber: "13800000000",
                agentKind: "standalone", cloudOnline: false, vowlanOnline: true,
                bluetoothOnline: false, isCurrent: false
            ),
            AndroidAgentPresentation(
                id: "oneplus", deviceName: "一加 12", phoneNumber: "13800000001",
                agentKind: "standalone", cloudOnline: false, vowlanOnline: false,
                bluetoothOnline: true, isCurrent: true
            ),
            // With visible numbers, four devices fit on a page. Keep the cloud
            // device on the next page to verify the boundary and row identity.
            AndroidAgentPresentation(
                id: "vivo", deviceName: "Vivo", phoneNumber: nil,
                agentKind: "standalone", cloudOnline: false, vowlanOnline: true,
                bluetoothOnline: false, isCurrent: false
            ),
            AndroidAgentPresentation(
                id: "pixel", deviceName: "Pixel", phoneNumber: nil,
                agentKind: "standalone", cloudOnline: false, vowlanOnline: false,
                bluetoothOnline: true, isCurrent: false
            ),
            AndroidAgentPresentation(
                id: "xiaomi", deviceName: "小米 15 Pro", phoneNumber: nil,
                agentKind: "standalone", cloudOnline: true, vowlanOnline: false,
                bluetoothOnline: false, isCurrent: false
            )
        ]
        let state = LiveActivityStateBuilder.make(
            call: nil, callerName: nil, moduleOnline: true, radio: nil,
            agent: LiveActivityAgentSnapshot(
                agent: nil, pairedAgentCount: agents.count,
                agents: agents, currentID: "oneplus", showNumbers: true
            ),
            idleStartedAt: Date(timeIntervalSince1970: 1)
        )

        XCTAssertEqual(state.pairedAgentCount, 5)
        XCTAssertEqual(state.agentPageSize, 4)
        XCTAssertEqual(state.agentPage, 0)
        XCTAssertEqual(state.agents?.map(\.id), ["samsung", "oneplus", "vivo", "pixel"])
        XCTAssertEqual(state.agents?.filter(\.isCurrent).map(\.id), ["oneplus"])
        XCTAssertEqual(state.agentDeviceName, "一加 12")
        XCTAssertEqual(state.agents?.first(where: { $0.id == "samsung" })?.transport, .vowlan)
        XCTAssertEqual(state.agents?.first(where: { $0.id == "oneplus" })?.transport, .bluetooth)
        let next = LiveActivityAgentSnapshot(agent: nil, pairedAgentCount: agents.count,
            agents: agents, currentID: "oneplus", page: 1, showNumbers: true)
        XCTAssertEqual(next.page, 1)
        XCTAssertEqual(next.agents.map(\.id), ["xiaomi"])
        XCTAssertEqual(next.agents.filter(\.isCurrent).map(\.id), [])
        XCTAssertEqual(next.deviceName, "一加 12")
        XCTAssertEqual(next.agents.first?.transport, .cloud)
    }

    func testHiddenLiveActivityDoesNotRegisterPushToStartToken() {
        let suiteName = "AirSIMTests.live-activity.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        XCTAssertEqual(
            LiveActivityVisibilityPreference.registrationToken("abc123", defaults: defaults),
            "abc123"
        )
        defaults.set(false, forKey: LiveActivityVisibilityPreference.key)
        XCTAssertEqual(
            LiveActivityVisibilityPreference.registrationToken("abc123", defaults: defaults),
            ""
        )
    }

    func testLocalModeLiveActivityDoesNotRequestRemotePushUpdates() {
        XCTAssertNil(LiveActivityCreationPolicy.pushType(localModeEnabled: true))
        XCTAssertNotNil(LiveActivityCreationPolicy.pushType(localModeEnabled: false))
    }

    func testVoWLANRecoveryRetriesAfterTemporaryVPNRouteLoss() {
        var recovery = VoWLANRecoveryGate()
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let unavailable = VoWLANAvailability.unavailable("VPN 路由切换")

        XCTAssertTrue(recovery.shouldAttempt(for: unavailable, at: start))
        XCTAssertFalse(recovery.shouldAttempt(for: unavailable, at: start.addingTimeInterval(3)))
        XCTAssertTrue(recovery.shouldAttempt(for: unavailable, at: start.addingTimeInterval(10)))
        XCTAssertFalse(recovery.shouldAttempt(for: .unpaired, at: start.addingTimeInterval(20)))
        XCTAssertFalse(recovery.shouldAttempt(for: unavailable, at: start.addingTimeInterval(19.999)))
        XCTAssertTrue(recovery.shouldAttempt(for: unavailable, at: start.addingTimeInterval(20)))
        recovery.reset()
        XCTAssertTrue(recovery.shouldAttempt(for: unavailable, at: start))
    }

    func testForegroundRecoveryDoesNotRestartVoWLANDuringCall() {
        XCTAssertTrue(AppForegroundRecoveryPolicy.shouldRestartVoWLAN(
            mode: .automatic, callActive: false))
        XCTAssertTrue(AppForegroundRecoveryPolicy.shouldRestartVoWLAN(
            mode: .localDual, callActive: false))
        XCTAssertTrue(AppForegroundRecoveryPolicy.shouldRestartVoWLAN(
            mode: .vowlan, callActive: false))
        XCTAssertFalse(AppForegroundRecoveryPolicy.shouldRestartVoWLAN(
            mode: .automatic, callActive: true))
        XCTAssertFalse(AppForegroundRecoveryPolicy.shouldRestartVoWLAN(
            mode: .vowlan, callActive: true))
        XCTAssertFalse(AppForegroundRecoveryPolicy.shouldRestartVoWLAN(
            mode: .bluetooth, callActive: false))
        XCTAssertFalse(AppForegroundRecoveryPolicy.shouldRestartVoWLAN(
            mode: .cloud, callActive: false))
    }

    func testIslandCallActionsReserveOnlyRightSideButtonWidth() {
        typealias Phase = AirSIMCallActivityAttributes.ContentState.Phase
        XCTAssertEqual(IslandActionLayout.reservedWidth(for: Phase.incoming), 96)
        XCTAssertEqual(IslandActionLayout.reservedWidth(for: Phase.active), 44)
        XCTAssertEqual(IslandActionLayout.reservedWidth(for: Phase.held), 44)
        XCTAssertEqual(IslandActionLayout.reservedWidth(for: Phase.standby), 0)
    }

    func testLiveActivityStateDecodesLegacyPayloadWithoutAgentFields() throws {
        let state = AirSIMCallActivityAttributes.ContentState(
            callID: "",
            number: "",
            displayName: "等待模块来电",
            phase: .standby,
            startedAt: Date(timeIntervalSince1970: 1),
            transport: .vowlan
        )
        let encoded = try JSONEncoder().encode(state)
        let decoded = try JSONDecoder().decode(
            AirSIMCallActivityAttributes.ContentState.self,
            from: encoded
        )

        XCTAssertNil(decoded.agentDeviceName)
        XCTAssertNil(decoded.agentPhoneNumber)
        XCTAssertNil(decoded.pairedAgentCount)
    }

    func testLocalModeForcesEffectiveCloudModeOff() {
        let suiteName = "AirSIMTests.local-mode.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        defaults.set(true, forKey: LocalModePreference.key)
        defaults.set(true, forKey: CloudModePreference.key)

        XCTAssertTrue(LocalModePreference.isEnabled(defaults: defaults))
        XCTAssertFalse(CloudModePreference.isEnabled(defaults: defaults))
    }

    func testLocalPairingChoiceDoesNotReadCloudCredentialsOrChangeGlobalMode() throws {
        let suite = "AirSIMTests.pairing-choice.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(false, forKey: LocalModePreference.key)
        let registration = try SamsungPairingRegistrationPolicy.registration(
            localOnly: true, vowlanSecret: "fixture-key",
            cloudRegistration: { XCTFail("local pairing must not request push credentials"); return nil }
        )
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(
            with: JSONEncoder().encode(registration)) as? [String: Any])
        XCTAssertEqual(payload["vowlan_secret"] as? String, "fixture-key")
        XCTAssertNil(payload["relay_url"])
        XCTAssertFalse(LocalModePreference.isEnabled(defaults: defaults))
    }

    func testCloudPairingChoiceRequiresCredentialsWithoutFallingBackToLocal() throws {
        XCTAssertThrowsError(try SamsungPairingRegistrationPolicy.registration(
            localOnly: false, vowlanSecret: "fixture-key", cloudRegistration: { nil }
        ))
        var cloud = AgentPushRegistration.local(vowlanSecret: "old-key")
        cloud.localMode = false
        let registration = try SamsungPairingRegistrationPolicy.registration(
            localOnly: false, vowlanSecret: "new-key", cloudRegistration: { cloud }
        )
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(
            with: JSONEncoder().encode(registration)) as? [String: Any])
        XCTAssertEqual(payload["local_mode"] as? Bool, false)
        XCTAssertEqual(payload["vowlan_secret"] as? String, "new-key")
        XCTAssertNotNil(payload["relay_url"])
    }

    @MainActor
    func testLocalPairingWaitsForOldAgentWriteAndBlocksNewWrites() async throws {
        let gate = SamsungPairingRegistrationGate()
        XCTAssertTrue(gate.beginAgentWrite())
        var pairingStarted = false
        let pair = Task { @MainActor in
            try await gate.withPairing {
                pairingStarted = true
                XCTAssertFalse(gate.beginAgentWrite())
            }
        }
        await Task.yield()
        XCTAssertFalse(pairingStarted, "old cloud write must finish before local claim")
        XCTAssertFalse(gate.beginAgentWrite(), "no new cloud write while pairing is waiting")
        gate.endAgentWrite()
        try await pair.value
        XCTAssertTrue(pairingStarted)
        XCTAssertTrue(gate.beginAgentWrite(), "other/global operations resume after pairing")
        gate.endAgentWrite()
    }

    @MainActor
    func testPairingFailureReleasesAgentWriteGate() async throws {
        let gate = SamsungPairingRegistrationGate()
        do {
            try await gate.withPairing { throw SamsungPairingClientError.expired }
            XCTFail("pairing must fail")
        } catch { /* preserve original error, unlock for retry */ }
        XCTAssertTrue(gate.beginAgentWrite())
        gate.endAgentWrite()
    }

    func testAutomaticRegistrationPreservesLocalPairingForStandaloneAndLegacyAgent() throws {
        for json in [
            #"{"local_mode":true,"configured":true,"cloud_enabled":false,"call_push_ready":false,"message_push_ready":false}"#,
            #"{"configured":true,"cloud_enabled":false,"call_push_ready":false,"message_push_ready":false}"#
        ] {
            let status = try JSONDecoder().decode(AgentPushStatus.self, from: Data(json.utf8))
            XCTAssertTrue(status.preservesLocalPairing)
        }
        let unconfigured = try JSONDecoder().decode(AgentPushStatus.self, from: Data(
            #"{"configured":false,"cloud_enabled":false,"call_push_ready":false,"message_push_ready":false}"#.utf8))
        XCTAssertFalse(unconfigured.preservesLocalPairing)
        let cloud = try JSONDecoder().decode(AgentPushStatus.self, from: Data(
            #"{"local_mode":false,"configured":true,"cloud_enabled":false,"relay_url":"https://relay.example","call_push_ready":false,"message_push_ready":false}"#.utf8))
        XCTAssertFalse(cloud.preservesLocalPairing)
    }

    func testLocalPairingPayloadOmitsRelayAndPushCredentials() throws {
        let registration = AgentPushRegistration.local(vowlanSecret: "local-vowlan-secret")
        let data = try JSONEncoder().encode(registration)
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])

        XCTAssertEqual(payload["local_mode"] as? Bool, true)
        XCTAssertEqual(payload["cloud_enabled"] as? Bool, false)
        XCTAssertEqual(payload["vowlan_secret"] as? String, "local-vowlan-secret")
        XCTAssertNil(payload["relay_url"])
        XCTAssertNil(payload["device_id"])
        XCTAssertNil(payload["device_secret"])
        XCTAssertNil(payload["voip_token"])
        XCTAssertNil(payload["alert_token"])
    }

    func testCustomPrivatePrefixWidensOnlyConfiguredRanges() throws {
        // Unconfigured non-RFC1918 LANs stay rejected.
        XCTAssertFalse(VoWLANNetworkRoutePolicy.permitsDirectIPv4("30.0.0.5", custom: []))
        XCTAssertTrue(VoWLANNetworkRoutePolicy.permitsDirectIPv4("192.168.1.5", custom: []))
        XCTAssertTrue(VoWLANNetworkRoutePolicy.permitsDirectIPv4("100.64.1.5", custom: []))

        let custom = NetworkRoutePreferences.parseAll("30.0.0.0/8, 172.20.0.0/16")
        XCTAssertEqual(custom.map(\.text), ["30.0.0.0/8", "172.20.0.0/16"])
        XCTAssertTrue(VoWLANNetworkRoutePolicy.permitsDirectIPv4("30.1.2.3", custom: custom))
        XCTAssertTrue(VoWLANNetworkRoutePolicy.permitsDirectIPv4("172.20.9.9", custom: custom))
        // Public addresses never become private, even with custom ranges.
        XCTAssertFalse(VoWLANNetworkRoutePolicy.permitsDirectIPv4("8.8.8.8", custom: custom))
        XCTAssertFalse(VoWLANNetworkRoutePolicy.permitsDirectIPv4("31.1.2.3", custom: custom))
        XCTAssertFalse(VoWLANNetworkRoutePolicy.permitsDirectIPv4("30.0.0", custom: custom))
        XCTAssertFalse(VoWLANNetworkRoutePolicy.permitsDirectIPv4("030.0.0.1", custom: custom))

        // Malformed entries are dropped instead of widening the allowlist.
        XCTAssertNil(NetworkRoutePreferences.parse("30.0.0.0/33"))
        XCTAssertNil(NetworkRoutePreferences.parse("bogus"))
        XCTAssertEqual(NetworkRoutePreferences.parseAll("bogus, 30.0.0.0/8").count, 1)

        // A removable default domain keeps the test hermetic.
        let suite = UserDefaults(suiteName: "airsim.tests.network-prefixes")!
        suite.removePersistentDomain(forName: "airsim.tests.network-prefixes")
        XCTAssertTrue(NetworkRoutePreferences.stored(defaults: suite).isEmpty)
        NetworkRoutePreferences.save("30.0.0.0/8", defaults: suite)
        XCTAssertEqual(NetworkRoutePreferences.stored(defaults: suite).map(\.text), ["30.0.0.0/8"])
        suite.removePersistentDomain(forName: "airsim.tests.network-prefixes")
    }
}

final class PhoneWindowLayoutTests: XCTestCase {
    func testWindowWidthNotDeviceIdentitySelectsColumns() {
        for size in [CGSize(width: 390, height: 780), CGSize(width: 560, height: 700),
                     CGSize(width: 800, height: 240)] {
            XCTAssertFalse(PhoneWindowLayout.usesTwoColumns(size, accessibilitySize: false))
        }
        for size in [CGSize(width: 740, height: 340), CGSize(width: 860, height: 740)] {
            XCTAssertTrue(PhoneWindowLayout.usesTwoColumns(size, accessibilitySize: false))
            XCTAssertFalse(PhoneWindowLayout.usesTwoColumns(size, accessibilitySize: true))
        }
    }

    func testKeypadFitsColumnsWithoutShrinkingTouchTargets() {
        for size in [CGSize(width: 320, height: 460), CGSize(width: 390, height: 720),
                     CGSize(width: 740, height: 340), CGSize(width: 860, height: 740)] {
            let split = PhoneWindowLayout.usesTwoColumns(size, accessibilitySize: false)
            let width = split ? (size.width - 64) / 2 : size.width
            let metrics = DialPadLayoutMetrics(availableHeight: size.height,
                availableWidth: width, compactWidth: true, twoColumns: split)
            XCTAssertGreaterThanOrEqual(metrics.keySize, 44)
            XCTAssertLessThanOrEqual(metrics.keypadWidth, width - 32)
        }
    }
}

@MainActor
final class AirSIMWidgetTests: XCTestCase {
    func testBatteryExpiryAndMalformedMetadataDoNotBreakHealth() throws {
        let now = Date(timeIntervalSince1970: 1800000000)
        let zero = AndroidBatteryReading(percent: 0, charging: true, observedAtMS: now.timeIntervalSince1970 * 1000)
        XCTAssertTrue(zero.isFresh(at: now))
        XCTAssertEqual(zero.symbol, "battery.100percent.bolt")
        XCTAssertFalse(zero.isFresh(at: now.addingTimeInterval(300)))
        XCTAssertFalse(zero.isFresh(at: now.addingTimeInterval(-61)))
        let health = try JSONDecoder().decode(VoWLANHealthIdentity.self,
            from: Data(#"{"ok":true,"agent_id":"a","battery":{"percent":"invalid"}}"#.utf8))
        XCTAssertTrue(health.ok)
        XCTAssertFalse(try XCTUnwrap(health.battery).isFresh(at: now))
        var snapshot = AirSIMWidgetSnapshot.preview(at: now)
        snapshot.devices[0].battery = zero
        XCTAssertTrue(snapshot.expirationDates(after: now).contains(now.addingTimeInterval(300)))
    }

    @available(iOS 17.0, *)
    func testBackgroundWidgetIntentBootstrapsWithoutVisibleScene() async throws {
        let savedHandler = AirSIMWidgetControlBridge.handler
        let savedBootstrap = AirSIMWidgetControlBridge.bootstrap
        defer {
            AirSIMWidgetControlBridge.handler = savedHandler
            AirSIMWidgetControlBridge.bootstrap = savedBootstrap
        }
        AirSIMWidgetControlBridge.handler = nil
        var starts = 0
        var requests: [String] = []
        AirSIMWidgetControlBridge.bootstrap = {
            starts += 1
            AirSIMWidgetControlBridge.handler = { action, expected, target in
                requests.append("\(action):\(expected):\(target)")
                return true
            }
        }
        XCTAssertFalse(AirSIMWidgetSwitchIntent.openAppWhenRun)
        _ = try await AirSIMWidgetSwitchIntent(action: "mode", expected: "vowlan:revision", target: "bluetooth").perform()
        _ = try await AirSIMWidgetSwitchIntent(action: "device", expected: "a", target: "b").perform()
        XCTAssertEqual(starts, 1, "Warm intents must reuse the existing host")
        XCTAssertEqual(requests, ["mode:vowlan:revision:bluetooth", "device:a:b"])
    }

    @available(iOS 17.0, *)
    func testBackgroundWidgetIntentPropagatesHostRejection() async {
        let saved = AirSIMWidgetControlBridge.handler
        defer { AirSIMWidgetControlBridge.handler = saved }
        AirSIMWidgetControlBridge.handler = { _, _, _ in false }
        do {
            _ = try await AirSIMWidgetSwitchIntent(action: "mode", expected: "stale", target: "cloud").perform()
            XCTFail("A rejected switch must not report success")
        } catch {
            XCTAssertFalse(error.localizedDescription.isEmpty)
        }
    }

    func testSMSContentPreviewNormalizesWhitespaceAndSupportsOldMetadata() throws {
        XCTAssertEqual(AirSIMWidgetSnapshot.messagePreview("  包裹已送达\n请查收\t "), "包裹已送达 请查收")
        XCTAssertEqual(AirSIMWidgetSnapshot.messagePreview("\n \t"), "（空短信）")
        XCTAssertEqual(AirSIMWidgetSnapshot.messagePreview(String(repeating: "📱", count: 130)).count, 120)
        let old = Data(#"{"agentID":"a","maskedNumber":"139 •••• 2580","date":0,"incoming":true}"#.utf8)
        let message = try JSONDecoder().decode(AirSIMWidgetSnapshot.RecentMessage.self, from: old)
        XCTAssertEqual(message.displayText, "打开查看短信内容")
    }

    func testOldWidgetAutomaticRequestCannotUndoNewerAppCloudSelection() throws {
        let name = "widget.mode.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        ConnectionModePreference.set(.cloud, defaults: defaults)
        let old = ConnectionModePreference.widgetSelection(defaults: defaults)
        let automatic = try XCTUnwrap(WidgetConnectionModeCycle.requestedMode(
            expected: old.id, target: "automatic", pureLocal: false, defaults: defaults))
        ConnectionModePreference.set(automatic, defaults: defaults)
        ConnectionModePreference.set(.cloud, defaults: defaults)

        let relaunched = try XCTUnwrap(UserDefaults(suiteName: name))
        let current = ConnectionModePreference.widgetSelection(defaults: relaunched)
        XCTAssertEqual(current.mode, old.mode)
        XCTAssertNotEqual(current.id, old.id)
        XCTAssertNil(WidgetConnectionModeCycle.requestedMode(
            expected: old.id, target: "automatic", pureLocal: false, defaults: relaunched))
        XCTAssertEqual(ConnectionModePreference.selected(defaults: relaunched), .cloud)
        XCTAssertEqual(WidgetConnectionModeCycle.requestedMode(
            expected: current.id, target: "automatic", pureLocal: false, defaults: relaunched), .automatic)
    }

    func testWidgetModeRefreshPreservesSelectionButExplicitReselectionInvalidatesButton() throws {
        let name = "widget.mode.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        // An upgraded installation may only have the raw preference.
        defaults.set("cloud", forKey: ConnectionModePreference.key)
        let selection = ConnectionModePreference.widgetSelection(defaults: defaults)
        XCTAssertEqual(ConnectionModePreference.widgetSelection(defaults: defaults).id, selection.id)
        XCTAssertNil(WidgetConnectionModeCycle.requestedMode(
            expected: "cloud", target: "automatic", pureLocal: false, defaults: defaults))
        XCTAssertEqual(WidgetConnectionModeCycle.requestedMode(
            expected: selection.id, target: "automatic", pureLocal: false, defaults: defaults), .automatic)
        ConnectionModePreference.set(.cloud, defaults: defaults)
        XCTAssertNil(WidgetConnectionModeCycle.requestedMode(
            expected: selection.id, target: "automatic", pureLocal: false, defaults: defaults))
    }

    func testWidgetModeSelectionRespectsCurrentPolicyAndDecodesOlderSnapshots() throws {
        let name = "widget.mode.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        ConnectionModePreference.set(.localDual, defaults: defaults)
        let selection = ConnectionModePreference.widgetSelection(defaults: defaults)
        var snapshot = AirSIMWidgetSnapshot.preview()
        snapshot.controls = .init(mode: selection.mode.rawValue, modeTitle: selection.mode.title,
            nextMode: "cloud", nextModeTitle: "云端", currentAgentID: "a", nextAgentID: nil,
            nextAgentName: nil, blockedByCall: false, modeSelectionID: selection.id)
        let data = try JSONEncoder().encode(snapshot)
        let controls = try XCTUnwrap(JSONDecoder().decode(AirSIMWidgetSnapshot.self, from: data).controls)
        let expected = try XCTUnwrap(controls.modeSelectionID)
        XCTAssertEqual(expected, selection.id)
        XCTAssertNil(WidgetConnectionModeCycle.requestedMode(
            expected: expected, target: "cloud", pureLocal: true, defaults: defaults))
        XCTAssertNil(WidgetConnectionModeCycle.requestedMode(
            expected: expected, target: "automatic", pureLocal: false, defaults: defaults))
        XCTAssertEqual(WidgetConnectionModeCycle.requestedMode(
            expected: expected, target: "vowlan", pureLocal: true, defaults: defaults), .vowlan)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(controls)) as? [String: Any])
        object.removeValue(forKey: "modeSelectionID")
        let legacy = try JSONDecoder().decode(AirSIMWidgetSnapshot.Controls.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertNil(legacy.modeSelectionID)
        XCTAssertNil(WidgetConnectionModeCycle.requestedMode(
            expected: legacy.modeSelectionID ?? "", target: "cloud", pureLocal: false, defaults: defaults))
    }

    func testWidgetModeDiagnosticsOnlyRecordOriginsAndKnownModesWhenEnabled() async {
        let trace = AgentVerboseTraceRecorder(initiallyEnabled: false, maxEntries: 8, persistenceURL: nil)
        await trace.recordModeSelection(previous: .cloud, applied: .automatic, viaWidget: true)
        let disabled = await trace.snapshot()
        XCTAssertTrue(disabled.isEmpty)
        await trace.setEnabled(true)
        await trace.recordModeSelection(previous: .cloud, applied: .automatic, viaWidget: true)
        await trace.recordModeSelection(previous: .automatic, applied: .cloud, viaWidget: false)
        await trace.recordModeSelection(previous: .cloud, applied: nil, viaWidget: true)
        let entries = await trace.snapshot()
        XCTAssertEqual(entries.map(\.method), ["MODE_SELECTED", "MODE_SELECTED", "WIDGET_MODE_IGNORED"])
        XCTAssertEqual(entries.compactMap(\.fields), [
            ["origin": "widget", "previous_mode": "cloud", "selected_mode": "automatic"],
            ["origin": "app", "previous_mode": "automatic", "selected_mode": "cloud"],
            ["origin": "widget", "previous_mode": "cloud", "selected_mode": "cloud"]
        ])
    }

    func testWidgetModeCycleCannotSelectCloudWhilePureLocalIsEnabled() {
        for mode in AirSIMConnectionMode.allCases {
            let next = WidgetConnectionModeCycle.next(after: mode, pureLocal: true)
            XCTAssertTrue([AirSIMConnectionMode.vowlan, .bluetooth, .localDual].contains(next))
        }
        var visited = Set<AirSIMConnectionMode>()
        var mode = AirSIMConnectionMode.vowlan
        for _ in 0..<5 {
            visited.insert(mode)
            mode = WidgetConnectionModeCycle.next(after: mode, pureLocal: false)
        }
        XCTAssertEqual(visited, Set(AirSIMConnectionMode.allCases))
        XCTAssertEqual(mode, .vowlan)
    }

    func testRecentSummariesStayScopedAndOlderSnapshotsDecode() throws {
        let sample = AirSIMWidgetSnapshot.preview()
        XCTAssertEqual(sample.latestMessage(for: "preview-galaxy")?.displayText, "快递已送达，请及时查收。")
        XCTAssertNil(sample.latestMessage(for: "preview-redmi"))
        XCTAssertEqual(sample.latestCall(for: "preview-redmi")?.id, "example-2")
        XCTAssertNil(sample.latestCall(for: "unpaired"))
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(sample)) as? [String: Any])
        object.removeValue(forKey: "messages")
        object.removeValue(forKey: "controls")
        let old = try JSONDecoder().decode(AirSIMWidgetSnapshot.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertNil(old.messages)
        XCTAssertNil(old.controls)
        XCTAssertEqual(old.devices, sample.devices)
        XCTAssertEqual(old.calls, sample.calls)
    }

    func testWidgetKeepsFiveNewestRecordsForEachDevice() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var snapshot = AirSIMWidgetSnapshot.preview(at: now)
        snapshot.calls = []
        for index in 0..<8 {
            for agent in ["preview-galaxy", "preview-redmi"] {
                let record = AirSIMWidgetSnapshot.RecentCall(id: "\(agent)-\(index)", agentID: agent,
                    maskedNumber: "138 •••• 6028", date: now.addingTimeInterval(Double(index)),
                    incoming: true, missed: true, unseen: index == 7)
                snapshot.calls.append(record)
            }
        }
        snapshot.messages = snapshot.calls.map {
            .init(agentID: $0.agentID, date: $0.date, incoming: true,
                  contentPreview: $0.id, unread: $0.unseen)
        }
        for agent in ["preview-galaxy", "preview-redmi"] {
            XCTAssertEqual(snapshot.recentCalls(for: agent).map(\.id), (3...7).reversed().map { "\(agent)-\($0)" })
            XCTAssertEqual(snapshot.recentMessages(for: agent).map(\.displayText), (3...7).reversed().map { "\(agent)-\($0)" })
            XCTAssertEqual(snapshot.recentMessages(for: agent).first?.unread, true)
        }
        XCTAssertTrue(snapshot.recentCalls(for: "unknown").isEmpty)
        XCTAssertTrue(snapshot.recentMessages(for: "unknown").isEmpty)
        XCTAssertEqual(try JSONDecoder().decode(AirSIMWidgetSnapshot.self,
            from: JSONEncoder().encode(snapshot)), snapshot)
        let oldMessage = Data(#"{"date":0,"incoming":true}"#.utf8)
        XCTAssertNil(try JSONDecoder().decode(AirSIMWidgetSnapshot.RecentMessage.self, from: oldMessage).unread)
    }

    func testExpiredObservationBecomesUnknownWithoutChangingDeviceState() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let snapshot = AirSIMWidgetSnapshot.preview(at: now)
        let device = snapshot.devices[0]
        XCTAssertEqual(device.status(at: now), "最近在线")
        XCTAssertEqual(device.status(at: now.addingTimeInterval(300)), "状态待刷新")
        XCTAssertTrue(device.recentlyReachable, "Expiry is a display condition, not an offline event")
        XCTAssertEqual(snapshot.expirationDates(after: now), [now.addingTimeInterval(300)])
    }

    func testSnapshotRoundTripMasksCallNumbersAndHandlesCorruption() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("snapshot.json"), store = AirSIMWidgetStore(fileURL: root.appendingPathComponent("snapshot.json"))
        let sample = AirSIMWidgetSnapshot.preview()
        XCTAssertTrue(store.save(sample))
        XCTAssertEqual(store.load(), sample)
        XCTAssertEqual(AirSIMWidgetSnapshot.mask("13812346028"), "138 •••• 6028")
        XCTAssertEqual(AirSIMWidgetSnapshot.mask("10086"), "号码已隐藏")
        XCTAssertFalse(String(decoding: try Data(contentsOf: url), as: UTF8.self).contains("13812346028"))
        try Data("broken".utf8).write(to: url)
        XCTAssertEqual(store.load(), .empty)
        var future = sample; future.version = 99
        XCTAssertTrue(store.save(future))
        XCTAssertEqual(store.load(), .empty)
    }

    func testWidgetLinksAreNavigationOnlyAndRoundTripOpaqueDeviceIDs() throws {
        for destination in AirSIMWidgetDestination.allCases {
            let url = destination.url(agentID: "Android / A?B&名称")
            let parsed = try XCTUnwrap(AirSIMWidgetDestination.parse(url))
            XCTAssertEqual(parsed.destination, destination)
            XCTAssertEqual(parsed.agentID, "Android / A?B&名称")
            XCTAssertFalse(url.absoluteString.contains("tel:"))
        }
        for value in ["https://widget/dial", "airsim://widget/dial/extra", "airsim://widget/hangup", "airsim://user@widget/dial"] {
            XCTAssertNil(AirSIMWidgetDestination.parse(URL(string: value)!))
        }
    }

    func testDeviceStatusTimelineExpiresEachObservationIndependently() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var device = AirSIMWidgetSnapshot.statusPreview(at: now)
        device.statusCard = .init(brand: "xiaomi", agentTitle: "Standalone",
            wlan: .init(state: .online, observedAt: now.addingTimeInterval(-60)),
            bluetooth: .init(state: .offline, observedAt: now),
            cloud: .init(state: .lastOnline, observedAt: now.addingTimeInterval(-250)))
        XCTAssertEqual(device.statusTimelineDates(from: now), [0, 50, 240, 300].map(now.addingTimeInterval))
        let card = try XCTUnwrap(device.statusCard)
        let later = now.addingTimeInterval(50)
        XCTAssertEqual(card.wlan.value(at: later), .online)
        XCTAssertEqual(card.bluetooth.value(at: later), .offline)
        XCTAssertEqual(card.cloud.value(at: later), .unknown)
        XCTAssertEqual(card.cloud.value(at: now), .lastOnline)
        XCTAssertNotEqual(AirSIMWidgetSnapshot.kind, AirSIMWidgetSnapshot.statusKind)
        XCTAssertNil(AirSIMWidgetSnapshot.empty.statusDevice())
    }

    func testRenderDeviceStatusCard() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let one = AirSIMWidgetSnapshot.statusPreview(at: now)
        var two = one
        two.simSignals?.append(.init(id: 1, title: "SIM 2",
            signal: .init(level: 2, observedAtMS: now.timeIntervalSince1970 * 1000),
            phoneNumber: "+86 139 •••• 1072", carrierName: "中国联通"))
        two.statusCard?.callRow = 1
        two.statusCard?.embeddedRows = [1]
        let samples: [(String, AirSIMWidgetSnapshot.Device?, WidgetFamily, CGFloat, CGFloat, DynamicTypeSize)] = [
            ("medium", one, .systemMedium, 338, 158, .large),
            ("large", one, .systemLarge, 338, 354, .large),
            ("dual", two, .systemLarge, 338, 354, .large),
            ("compact", two, .systemMedium, 292, 141, .accessibility2),
            ("big-text", two, .systemLarge, 292, 311, .accessibility2),
            ("expired", two, .systemMedium, 321, 148, .large),
            ("empty", nil, .systemMedium, 338, 158, .large)
        ]
        for scheme in [ColorScheme.light, .dark] {
            for (name, device, family, width, height, size) in samples {
                let date = name == "expired" ? now.addingTimeInterval(301) : now
                let view = AirSIMDeviceStatusWidgetView(device: device, date: date, family: family)
                    .frame(width: width, height: height)
                    .background(scheme == .dark ? Color(white: 0.11) : Color.white)
                    .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
                    .environment(\.locale, Locale(identifier: "zh_CN"))
                    .environment(\.colorScheme, scheme)
                    .environment(\.dynamicTypeSize, size)
                let renderer = ImageRenderer(content: view)
                renderer.scale = 3
                let image = try XCTUnwrap(renderer.uiImage)
                XCTAssertEqual(image.size, CGSize(width: width, height: height))
                let attachment = XCTAttachment(image: image)
                attachment.name = "device-status-\(name)-\(scheme)"
                attachment.lifetime = .keepAlways
                add(attachment)
            }
        }
    }

    func testRenderEveryWidgetFamilyInLightDarkAndLargeText() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let fixtures: [(String, WidgetFamily, CGFloat, CGFloat)] = [
            ("small", .systemSmall, 158, 158), ("medium", .systemMedium, 338, 158),
            ("large", .systemLarge, 338, 354), ("extra-large", .systemExtraLarge, 720, 354),
            ("circular", .accessoryCircular, 76, 76), ("rectangular", .accessoryRectangular, 172, 76),
            ("inline", .accessoryInline, 260, 26)]
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("AirSIMWidgetRenders")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for scheme in [ColorScheme.light, .dark] {
            for (name, family, width, height) in fixtures {
                let accessory = name == "circular" || name == "rectangular" || name == "inline"
                let view = AirSIMDeviceWidgetView(snapshot: .preview(at: now), date: now, family: family)
                    .padding(accessory ? 0 : 16)
                    .frame(width: width, height: height)
                    .background(scheme == .light ? Color.white : Color.black)
                    // ImageRenderer has no WidgetKit host. Supply a sample
                    // outer container so relative corners can be inspected.
                    .containerShape(RoundedRectangle(cornerRadius: accessory ? 0 : 28, style: .continuous))
                    .clipShape(RoundedRectangle(cornerRadius: accessory ? 0 : 28, style: .continuous))
                    .environment(\.colorScheme, scheme)
                    .environment(\.locale, Locale(identifier: "zh_CN"))
                let renderer = ImageRenderer(content: view); renderer.scale = 2
                let image = try XCTUnwrap(renderer.uiImage)
                let data = try XCTUnwrap(image.pngData())
                try data.write(to: folder.appendingPathComponent("\(name)-\(scheme).png"))
                let attachment = XCTAttachment(image: image); attachment.name = "\(name)-\(scheme)"; attachment.lifetime = .keepAlways; add(attachment)
            }
        }
        for (name, family, width, height) in fixtures.prefix(4) {
            let view = AirSIMDeviceWidgetView(snapshot: .preview(at: now), date: now, family: family)
                .padding(16).frame(width: width, height: height).background(Color.white)
                .containerShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
                .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
                .environment(\.colorScheme, .light).environment(\.dynamicTypeSize, .accessibility5)
                .environment(\.locale, Locale(identifier: "zh_CN"))
            let renderer = ImageRenderer(content: view); renderer.scale = 2
            let image = try XCTUnwrap(renderer.uiImage)
            try XCTUnwrap(image.pngData()).write(to: folder.appendingPathComponent("\(name)-accessibility.png"))
            let attachment = XCTAttachment(image: image); attachment.name = "\(name)-accessibility"; attachment.lifetime = .keepAlways; add(attachment)
        }
        print("WIDGET_RENDER_DIRECTORY=\(folder.path)")
    }
}

private actor R18DialHTTPFailureProbe: AirSIMHTTPTransport {
    private(set) var requests: [URLRequest] = []
    func send(_ request: URLRequest, uploadFileURL: URL?) async throws -> WiredHTTPResponse {
        requests.append(request)
        throw URLError(.timedOut)
    }
}

@MainActor
final class DialOperationRecoveryTests: XCTestCase {
    private func api(_ boundary: OperationQueryTransport) throws -> AirSIMAPI {
        .init(route: .vowlan(endpoint: try .init(host: "192.168.50.3", controlPort: 7592, pcmPort: 7593),
            credential: try .init(secret: Data(repeating: 0x32, count: 32))), transport: boundary)
    }
    func testConfirmedLiveAndEndedAreRecoveredWithOriginalIdentity() async throws {
        for mode in ["dialing", "active", "ended"] {
            let transport = OperationQueryTransport(mode: mode)
            let result = try await api(transport).dialOwnedCall(number: "fixture", operationID: "original-intent", expectedAgentID: "paired-agent")
            XCTAssertEqual(result.callID, "original-call")
            XCTAssertEqual(result.backendID, "original-backend")
            XCTAssertEqual(result.recoveredState, mode == "ended" ? .ended : mode == "active" ? .active : .connecting)
            let requests = await transport.requests
            XCTAssertEqual(requests.map(\.httpMethod), ["POST", "GET"])
            XCTAssertEqual(requests[1].url?.path, "/api/calls/operation")
            XCTAssertEqual(URLComponents(url: requests[1].url!, resolvingAgainstBaseURL: false)?.queryItems?.first?.value, "original-intent")
        }
    }
    func testUnknownRejectedAndNoCapabilityNeverReplayOrAdopt() async throws {
        for mode in ["unknown", "rejected", "confirmedUnknown", "missing", "queryTimeout", "query401"] {
            let transport = OperationQueryTransport(mode: mode)
            do {
                _ = try await api(transport).dialOwnedCall(number: "fixture", operationID: "original-intent", expectedAgentID: "paired-agent")
                XCTFail("Must not adopt \(mode)")
            } catch {}
            let requests = await transport.requests
            XCTAssertEqual(requests.map(\.httpMethod), ["POST", "GET"], mode)
        }
    }
    func testStatusProofIsRequiredAndBindsEveryStateAndIdentityField() async throws {
        for mode in ["noStatusProof", "tamperState", "wrongNonce", "wrongAgent", "wrongOperation",
                     "badDialProof", "unknownWithIDs", "endedWithoutDate", "unknownEnum", "newline", "version2"] {
            let transport = OperationQueryTransport(mode: mode)
            do {
                _ = try await api(transport).dialOwnedCall(number: "fixture", operationID: "original-intent", expectedAgentID: "paired-agent")
                XCTFail("Must reject \(mode)")
            } catch { XCTAssertTrue(error is DialOperationRecoveryError, mode) }
            let requests = await transport.requests
            XCTAssertEqual(requests.count, 2, mode)
        }
    }
    func testDefiniteRejectionAndUnboundLegacyPeerDoNotQuery() async throws {
        for (mode, agent) in [("dial409", Optional("paired-agent")), ("active", nil)] {
            let transport = OperationQueryTransport(mode: mode)
            do {
                _ = try await api(transport).dialOwnedCall(number: "fixture", operationID: "original-intent", expectedAgentID: agent)
                XCTFail("Expected original error")
            } catch {}
            let requests = await transport.requests
            XCTAssertEqual(requests.map(\.httpMethod), ["POST"])
        }
        XCTAssertFalse(AirSIMAPI.canQueryUnknownDial(after: CancellationError()))
        XCTAssertFalse(AirSIMAPI.canQueryUnknownDial(after: URLError(.cancelled)))
    }
}

@MainActor
final class EarlyMediaNegotiationTests: XCTestCase {
    private func grant(expiry: Int64, session: String = "session") -> EarlyMediaGrant {
        .init(version: 1, agentID: "agent", callID: "call", sessionID: session, expiresAt: expiry,
            state: "early_media", direction: "recvonly", format: "s16le-8000-mono", proof: "fixture")
    }

    func testReconnectUsesRenewedLeaseAndRejectsRollbackOrDifferentSession() throws {
        let now = Int64(Date().timeIntervalSince1970)
        let original = grant(expiry: now + 10)
        let lease = EarlyMediaLeaseState(original)
        let route = PCMRoute.vowlan(endpoint: try .init(host: "192.168.2.90", controlPort: 7592, pcmPort: 7593),
            credential: try .init(secret: Data(repeating: 0x37, count: 32)))
        let handshakes = PCMHandshakeSequence { try route.earlyMediaHandshake(lease.current()) }
        func binding(_ data: Data) throws -> [String] {
            let parts = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines).split(separator: " ")
            let payload = try XCTUnwrap(Data(base64Encoded: String(parts[4])))
            return String(decoding: payload, as: UTF8.self).components(separatedBy: "\n")
        }
        XCTAssertEqual(try binding(handshakes.next())[3], String(now + 10))
        XCTAssertTrue(lease.renew(grant(expiry: now + 25), now: now))
        XCTAssertEqual(try binding(handshakes.next())[3], String(now + 25))
        XCTAssertFalse(lease.renew(original, now: now), "An older grant must not roll back the live lease")
        XCTAssertFalse(lease.renew(grant(expiry: now + 26, session: "another-call-session"), now: now))
        XCTAssertFalse(lease.renew(grant(expiry: now + 31), now: now), "Lease duration is bounded")
        XCTAssertEqual(lease.current().expiresAt, now + 25)
    }

    func testDelayedMediaAndRenewalKeepSameCallSession() async {
        var now: TimeInterval = 1000, requests = 0, pending = 0
        var accepted: [EarlyMediaGrant] = []
        let outcome = await EarlyMediaNegotiator.run(clockOffset: 0, now: { now }, uptime: { now },
            sleep: { now += $0 }, isCurrent: { true }, onPending: { pending += 1 }, probe: {
                requests += 1
                switch requests {
                case 1, 2, 4: return .pending
                case 3, 5: return .ready(self.grant(expiry: Int64(now) + 25))
                default: return .revoked
                }
            }, accept: { accepted.append($0); return true })
        XCTAssertEqual(outcome, .revoked)
        XCTAssertEqual(requests, 6)
        XCTAssertEqual(pending, 3, "Losing readiness after an active lease must also revoke playback")
        XCTAssertEqual(accepted.count, 2)
        XCTAssertEqual(accepted[0].sessionID, accepted[1].sessionID)
        XCTAssertGreaterThan(accepted[1].expiresAt, accepted[0].expiresAt)
    }

    func testPendingIsBoundedAndUnsupportedNeverStartsPlayback() async {
        for supported in [false, true] {
            var elapsed: TimeInterval = 0, requests = 0, starts = 0
            let result = await EarlyMediaNegotiator.run(clockOffset: 0, now: { 1000 }, uptime: { elapsed },
                sleep: { elapsed += $0 }, isCurrent: { true }, probe: {
                    requests += 1; return supported ? .pending : .unsupported
                }, accept: { _ in starts += 1; return true })
            XCTAssertEqual(result, supported ? .timedOut : .unsupported)
            XCTAssertEqual(requests, supported ? 60 : 1)
            XCTAssertEqual(starts, 0)
        }
    }

    func testLateGrantAfterCallEndedCannotActivateAudio() async {
        var current = true, starts = 0
        let result = await EarlyMediaNegotiator.run(clockOffset: 0, now: { 1000 }, uptime: { 0 },
            sleep: { _ in XCTFail("No retry for ended call") }, isCurrent: { current }, probe: {
                current = false; return .ready(self.grant(expiry: 1025))
            }, accept: { _ in starts += 1; return true })
        XCTAssertEqual(result, .cancelled)
        XCTAssertEqual(starts, 0)
    }

    func testTransientFailuresAndExpiredLeaseDoNotRetryForever() async {
        var now: TimeInterval = 1000, requests = 0
        let result = await EarlyMediaNegotiator.run(clockOffset: 0, now: { now }, uptime: { now },
            sleep: { now += $0 }, isCurrent: { true }, probe: {
                requests += 1; throw URLError(.timedOut)
            }, accept: { _ in XCTFail("No grant"); return true })
        XCTAssertEqual(result, .unavailable)
        XCTAssertEqual(requests, 3)
        let expired = await EarlyMediaNegotiator.run(clockOffset: 10, now: { 1000 }, uptime: { 0 },
            sleep: { _ in XCTFail("No retry") }, isCurrent: { true }, probe: {
                .ready(self.grant(expiry: 1005))
            }, accept: { _ in XCTFail("Expired grant"); return true })
        XCTAssertEqual(expired, .unavailable)
    }

    func testControlProbeDistinguishesPendingAndRequiresValidBoundProof() async throws {
        let credential = try VoWLANCredential(secret: Data(repeating: 0x37, count: 32))
        for variant in ["valid", "pending", "unsupported", "revoked", "wrongNonce", "wrongCall", "tamperedDirection", "expired"] {
            let boundary = EarlyMediaHTTPFixture(variant: variant, credential: credential)
            let api = AirSIMAPI(route: .vowlan(endpoint: try .init(host: "192.168.2.90", controlPort: 7592, pcmPort: 7593),
                credential: credential), transport: boundary)
            let result = try await api.probeEarlyMedia(agentID: "agent", callID: "call")
            switch variant {
            case "valid": if case .ready = result {} else { XCTFail("Valid bound grant rejected") }
            case "pending": XCTAssertEqual(result, .pending)
            case "unsupported": XCTAssertEqual(result, .unsupported)
            default: XCTAssertEqual(result, .revoked, variant)
            }
            let requests = await boundary.requests
            XCTAssertEqual(requests.count, 1)
            XCTAssertEqual(requests.first?.httpMethod, "GET")
            XCTAssertEqual(requests.first?.url?.path, "/api/calls/early-media")
            XCTAssertEqual(URLComponents(url: requests[0].url!, resolvingAgainstBaseURL: false)?.queryItems?.first?.value, "call")
        }
    }

    @MainActor
    func testPCMReconnectsAfterExtendedOutageAndDropsAudioFromRejectedHandshake() async throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: parameters)
        let queue = DispatchQueue(label: "test.pcm-recovery")
        let peers = OSAllocatedUnfairLock(initialState: [NWConnection]())
        let clock = OSAllocatedUnfairLock(initialState: ProcessInfo.processInfo.systemUptime)
        let handshake = Data("fixture".utf8)
        let listening = expectation(description: "PCM socket listening")
        let initial = expectation(description: "original audio")
        let resumed = expectation(description: "resumed audio")
        let reconnecting = expectation(description: "each audio outage begins one recovery")
        reconnecting.expectedFulfillmentCount = 2
        let rejected = expectation(description: "recovery stopped after call replacement")
        let unexpected = expectation(description: "replacement audio played")
        unexpected.isInverted = true
        listener.stateUpdateHandler = { if case .ready = $0 { listening.fulfill() } }
        listener.newConnectionHandler = { peer in
            let attempt = peers.withLock { peers in
                peers.append(peer)
                return peers.count
            }
            peer.start(queue: queue)
            peer.receive(minimumIncompleteLength: handshake.count, maximumLength: handshake.count) { data, _, _, _ in
                guard let data else { return }
                XCTAssertEqual(data, handshake)
                let frame = Data(repeating: UInt8(attempt), count: 320)
                peer.send(content: Data("AIRSIMREADY".utf8) + frame, completion: .contentProcessed { _ in })
            }
        }
        listener.start(queue: queue)
        defer {
            listener.cancel()
            peers.withLock { $0.forEach { $0.cancel() } }
        }
        await fulfillment(of: [listening], timeout: 3)
        var permissions = [Bool]()
        let transport = NetworkPCMTransport(host: "127.0.0.1", port: try XCTUnwrap(listener.port),
            handshakeSequence: PCMHandshakeSequence { handshake }, usesTLS: false, isOverlayHost: false,
            authorizeRecovery: { beforeHandshake in
                permissions.append(beforeHandshake)
                if permissions.count == 1 {
                    clock.withLock { $0 += 10 }
                    return .retry
                }
                // The last socket proves the old call before the handshake,
                // then the peer replaces it before the second check.
                return permissions.count == 5 ? .stop : .allowed
            },
            uptime: { clock.withLock { $0 } },
            onPCM: { bytes in
                switch bytes.first {
                case 1: initial.fulfill()
                case 3: resumed.fulfill()
                default: unexpected.fulfill()
                }
            }, onEvent: { event in
                switch event {
                case .reconnecting: reconnecting.fulfill()
                case .closed: rejected.fulfill()
                default: break
                }
            })
        transport.start()
        defer { transport.stop() }
        await fulfillment(of: [initial], timeout: 10)
        clock.withLock { $0 += 90 }
        peers.withLock { $0.first?.cancel() }
        await fulfillment(of: [resumed], timeout: 3)
        peers.withLock { $0.last?.cancel() }
        await fulfillment(of: [reconnecting, rejected], timeout: 3)
        await fulfillment(of: [unexpected], timeout: 0.3)
        XCTAssertEqual(permissions, [true, true, false, true, false])
    }

    @MainActor
    func testPCMRecoveryDeadlineClosesSocketAndStopsRetrying() async throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: parameters)
        let peers = OSAllocatedUnfairLock(initialState: [NWConnection]())
        let clock = OSAllocatedUnfairLock(initialState: 0.0)
        let listening = expectation(description: "listening")
        let connected = expectation(description: "initial PCM")
        let failed = expectation(description: "bounded recovery")
        listener.stateUpdateHandler = { if case .ready = $0 { listening.fulfill() } }
        listener.newConnectionHandler = { peer in
            peers.withLock { $0.append(peer) }
            peer.start(queue: DispatchQueue(label: "test.bounded-pcm"))
            peer.receive(minimumIncompleteLength: 1, maximumLength: 1) { _, _, _, _ in
                peer.send(content: Data("AIRSIMREADY".utf8), completion: .contentProcessed { _ in })
            }
        }
        listener.start(queue: .main)
        defer { listener.cancel(); peers.withLock { $0.forEach { $0.cancel() } } }
        await fulfillment(of: [listening], timeout: 3)
        let transport = NetworkPCMTransport(host: "127.0.0.1", port: try XCTUnwrap(listener.port),
            handshakeSequence: PCMHandshakeSequence { Data([1]) }, usesTLS: false, isOverlayHost: false,
            authorizeRecovery: { _ in .retry }, uptime: { clock.withLock { $0 } }, onPCM: { _ in },
            onEvent: { event in
                switch event {
                case .connected: connected.fulfill()
                case .reconnecting: clock.withLock { $0 += VoWLANCallRecoveryPolicy.window + 1 }
                case .failed: failed.fulfill()
                default: break
                }
            })
        transport.start(); defer { transport.stop() }
        await fulfillment(of: [connected], timeout: 3)
        clock.withLock { $0 += 600 } // A long healthy call must not consume the recovery budget.
        peers.withLock { $0.first?.cancel() }
        await fulfillment(of: [failed], timeout: 3)
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertEqual(peers.withLock { $0.count }, 1, "deadline must stop new connections")
    }

    func testCallBoundPCMHandshakeAndPermanentRecoveryErrors() throws {
        let binding = CallPCMBinding(agentID: "agent-test", backendID: "backend-test", androidID: "native-test")
        let key = try VoWLANCredential(secret: Data(repeating: 0, count: 32))
        let wire = try VoWLANPCMHandshake.makeCall(binding: binding, credential: key,
            timestamp: 1_700_000_000, nonce: "nonce-fixture-61")
        XCTAssertEqual(String(decoding: wire, as: UTF8.self), "AIRSIMVWL2 1700000000 nonce-fixture-61 5ob73H0ZN_lcRsKuNiQpy9QMglP8OdkllgYFB_xP4pg YWdlbnQtdGVzdApiYWNrZW5kLXRlc3QKbmF0aXZlLXRlc3Q=\n")
        XCTAssertThrowsError(try VoWLANPCMHandshake.makeCall(
            binding: .init(agentID: "a", backendID: "b\nother", androidID: "c"), credential: key))
        for code in [401, 403, 404, 409, 410] { XCTAssertTrue(VoWLANCallRecoveryPolicy.isPermanent(APIError.http(code, nil))) }
        XCTAssertTrue(VoWLANCallRecoveryPolicy.isPermanent(VoWLANControllerError.authenticationFailed))
        XCTAssertFalse(VoWLANCallRecoveryPolicy.isPermanent(URLError(.networkConnectionLost)))
        XCTAssertFalse(VoWLANCallRecoveryPolicy.isPermanent(APIError.http(503, nil)))
    }

    func testReceiveOnlyPCMDeliversDownlinkAndCannotSendUplink() async throws {
        let listener = try NWListener(using: .tcp, on: .any)
        let listening = expectation(description: "listening"), connected = expectation(description: "authenticated PCM")
        let received = expectation(description: "downlink"), uplink = expectation(description: "no uplink")
        uplink.isInverted = true
        let queue = DispatchQueue(label: "test.early-media.recvonly")
        let credential = try VoWLANCredential(secret: Data(repeating: 0x37, count: 32))
        let route = PCMRoute.vowlan(endpoint: try .init(host: "192.168.2.90", controlPort: 7592, pcmPort: 7593), credential: credential)
        let handshake = try route.earlyMediaHandshake(grant(expiry: Int64(Date().timeIntervalSince1970) + 25))
        let frame = Data(repeating: 0x24, count: 320)
        listener.stateUpdateHandler = { if case .ready = $0 { listening.fulfill() } }
        listener.newConnectionHandler = { peer in
            peer.start(queue: queue)
            peer.receive(minimumIncompleteLength: handshake.count, maximumLength: handshake.count) { data, _, _, _ in
                XCTAssertEqual(data, handshake)
                XCTAssertTrue(String(decoding: handshake, as: UTF8.self).hasPrefix("AIRSIMEM1 "))
                peer.send(content: Data("AIRSIMREADY".utf8) + frame, completion: .contentProcessed { _ in })
                peer.receive(minimumIncompleteLength: 1, maximumLength: 4096) { data, _, _, _ in
                    if data?.isEmpty == false { uplink.fulfill() }
                    peer.cancel()
                }
            }
        }
        listener.start(queue: queue)
        defer { listener.cancel() }
        await fulfillment(of: [listening], timeout: 3)
        let transport = NetworkPCMTransport(host: "127.0.0.1", port: try XCTUnwrap(listener.port),
            handshakeSequence: PCMHandshakeSequence { handshake },
            usesTLS: false, isOverlayHost: false, receiveOnly: true,
            onPCM: { data in XCTAssertEqual(data, frame); received.fulfill() },
            onEvent: { if case .connected = $0 { connected.fulfill() } })
        transport.start()
        defer { transport.stop() }
        await fulfillment(of: [connected, received], timeout: 4)
        transport.sendPCM(Data(repeating: 0x77, count: 320))
        await fulfillment(of: [uplink], timeout: 0.3)
    }
}

private actor EarlyMediaHTTPFixture: AirSIMHTTPTransport {
    let variant: String
    let credential: VoWLANCredential
    private(set) var requests: [URLRequest] = []
    init(variant: String, credential: VoWLANCredential) { self.variant = variant; self.credential = credential }
    func send(_ request: URLRequest, uploadFileURL: URL?) async throws -> WiredHTTPResponse {
        requests.append(request)
        if variant == "pending" { return .init(statusCode: 202, body: Data()) }
        if variant == "unsupported" { return .init(statusCode: 404, body: Data()) }
        if variant == "revoked" { return .init(statusCode: 410, body: Data()) }
        let grant = EarlyMediaGrant(version: 1, agentID: "agent", callID: variant == "wrongCall" ? "other" : "call",
            sessionID: "session", expiresAt: Int64(Date().timeIntervalSince1970) + (variant == "expired" ? -1 : 25),
            state: "early_media", direction: "recvonly", format: "s16le-8000-mono", proof: "")
        let nonce = variant == "wrongNonce" ? "stale" : request.value(forHTTPHeaderField: "X-AirSIM-VoWLAN-Nonce")!
        let proof = Data(HMAC<SHA256>.authenticationCode(for: grant.proofMessage(nonce: nonce), using: SymmetricKey(data: credential.secret)))
            .base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        var body = try JSONSerialization.jsonObject(with: JSONEncoder().encode(grant)) as! [String: Any]
        body["proof"] = proof
        if variant == "tamperedDirection" { body["direction"] = "sendrecv" }
        return .init(statusCode: 200, body: try JSONSerialization.data(withJSONObject: body))
    }
}

private actor OperationQueryTransport: AirSIMHTTPTransport {
    let mode: String
    private(set) var requests: [URLRequest] = []
    init(mode: String) { self.mode = mode }
    func send(_ request: URLRequest, uploadFileURL: URL?) async throws -> WiredHTTPResponse {
        requests.append(request)
        if request.httpMethod == "POST" {
            if mode == "dial409" { return .init(statusCode: 409, body: Data("protected".utf8)) }
            throw URLError(.timedOut)
        }
        if mode == "missing" { return .init(statusCode: 404, body: Data()) }
        if mode == "queryTimeout" { throw URLError(.timedOut) }
        if mode == "query401" { return .init(statusCode: 401, body: Data()) }
        let nonce = mode == "wrongNonce" ? "old-nonce" : request.value(forHTTPHeaderField: "X-AirSIM-VoWLAN-Nonce")!
        let agent = mode == "wrongAgent" ? "other-agent" : "paired-agent"
        let operation = mode == "wrongOperation" ? "other-intent" : "original-intent"
        let status = ["unknown", "rejected", "unknownWithIDs"].contains(mode) ? (mode == "rejected" ? "rejected" : "unknown") : "confirmed"
        let hasIDs = status == "confirmed" || mode == "unknownWithIDs"
        let android = hasIDs ? "original-call" : ""
        let backend = hasIDs ? "original-backend" : ""
        let state = mode == "ended" || mode == "endedWithoutDate" ? "ended"
            : mode == "confirmedUnknown" || status != "confirmed" ? "unknown"
            : mode == "dialing" ? "dialing" : mode == "unknownEnum" ? "invented" : "active"
        let ended = mode == "ended" ? "2026-11-03T00:00:00Z" : ""
        func sign(_ text: String) -> String {
            Data(HMAC<SHA256>.authenticationCode(for: Data(text.utf8), using: SymmetricKey(data: Data(repeating: 0x32, count: 32))))
                .base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        }
        var value: [String: Any] = ["version": 1, "agent_id": agent, "operation_id": operation,
            "status": status, "call_state": state,
            "status_proof": sign(["AIRSIM-OPERATION1", nonce, agent, operation, status, android, backend, state, ended].joined(separator: "\n"))]
        if hasIDs {
            value["android_id"] = android; value["backend_id"] = backend
            value["operation_proof"] = sign("AIRSIM-DIAL1\n\(nonce)\n\(operation)\n\(android)\n\(backend)")
        }
        if !ended.isEmpty { value["ended_at"] = ended }
        if mode == "noStatusProof" { value.removeValue(forKey: "status_proof") }
        if mode == "badDialProof" { value["operation_proof"] = "bad" }
        if mode == "tamperState" { value["call_state"] = "ended"; value["ended_at"] = "2026-11-03T00:00:00Z" }
        if mode == "newline" { value["backend_id"] = "original-backend\nforged" }
        if mode == "version2" { value["version"] = 2 }
        return .init(statusCode: 200, body: try JSONSerialization.data(withJSONObject: value))
    }
}

final class SettingsNavigationPolicyTests: XCTestCase {
    func testCallLockAndPureLocalModeSelection() {
        for mode in AirSIMConnectionMode.allCases {
            XCTAssertFalse(AirSIMSettingsPolicy.canSelect(mode, pureLocal: false, callBusy: true))
            XCTAssertFalse(AirSIMSettingsPolicy.canSelect(mode, pureLocal: true, callBusy: true))
            XCTAssertTrue(AirSIMSettingsPolicy.canSelect(mode, pureLocal: false, callBusy: false))
            XCTAssertEqual(AirSIMSettingsPolicy.canSelect(mode, pureLocal: true, callBusy: false), mode != .cloud)
        }
    }

    func testInvalidRelayDoesNotFallBackToMaintainerServer() {
        for raw in ["", "https:", "relay.example.com", "file:///tmp/relay", "https://user:password@example.com",
                    "https://example.com?token=secret", "https://example.com#fragment", "http://192.168.1.2:0",
                    "https://example.com:65536", "https://bad host.example"] {
            XCTAssertNil(AirSIMSettingsPolicy.validRelayURL(raw), raw)
        }
        XCTAssertEqual(AirSIMSettingsPolicy.validRelayURL(" https://relay.example.com/api \n"), "https://relay.example.com/api")
        XCTAssertEqual(AirSIMSettingsPolicy.validRelayURL("http://192.168.1.2:8787"), "http://192.168.1.2:8787")
        XCTAssertEqual(AirSIMSettingsPolicy.validRelayURL("https://[::1]:8443"), "https://[::1]:8443")
    }

    func testDeviceDestinationsKeepIdentityAcrossNavigation() {
        XCTAssertNotEqual(AirSIMSettingsPage.device("one"), .device("two"))
        XCTAssertNotEqual(AirSIMSettingsPage.device("one").id, AirSIMSettingsPage.deviceInfo("one").id)
    }
}


final class NotificationForwardingFormTests: XCTestCase {
    func testWebhookAllowsServiceQueryButRejectsBrokenInput() {
        var target = NotificationForwardingDestination()
        XCTAssertNotNil(target.validationMessage)
        target.webhookURL = "https://example.com/robot?key=placeholder"
        XCTAssertNil(target.validationMessage)
        target.webhookURL = "file:///tmp/log"
        XCTAssertNotNil(target.validationMessage)
        target.enabled = false
        XCTAssertNil(target.validationMessage)
    }
    func testDefaultBarkAndTelegramRequireTheirRoutingFields() {
        var target = NotificationForwardingDestination()
        target.channel = .bark
        XCTAssertNotNil(target.validationMessage)
        target.deviceKey = "fixture-key"
        XCTAssertNil(target.validationMessage)
        target.webhookURL = "http://example.com/push"
        XCTAssertNotNil(target.validationMessage)
        target.channel = .telegram; target.webhookURL = ""
        target.chatID = "fixture-chat"
        XCTAssertNotNil(target.validationMessage)
        target.token = "fixture-token"
        XCTAssertNil(target.validationMessage)
    }
}

final class MinimalSMSAndHangupTests: XCTestCase {
    func testMissingOptionalAPIsAreNotRetriedOnEveryPoll() async throws {
        let transport = MissingOptionalAPIBoundary()
        let api = AirSIMAPI(route: .vowlan(endpoint: try VoWLANEndpoint(host: "10.0.0.19", controlPort: 15992, pcmPort: 15993),
            credential: try VoWLANCredential(secret: Data(repeating: 3, count: 32))), transport: transport)
        for _ in 0..<3 {
            try await api.acknowledgeCallHistory(ids: ["fixture"])
            do { _ = try await api.setCallRecording(true); XCTFail("unsupported recording succeeded") }
            catch APIError.unsupportedFeature { }
        }
        let paths = await transport.paths
        XCTAssertEqual(paths.filter { $0.hasSuffix("history/ack") }.count, 1)
        XCTAssertEqual(paths.filter { $0.hasSuffix("audio/record") }.count, 1)
    }


    func testSMSLineSelectionIsPerConversationAndFallsBackWhenSIMRemoved() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let slots = try JSONDecoder().decode([AndroidSIMSlot].self, from: Data("""
        [{"id":"one","label":"SIM 1"},{"id":"two","label":"SIM 2","is_default_sms":true}]
        """.utf8))
        SMSSIMPreference.select("one", agentID: "A", recipient: "202-555-0100", defaults: defaults)
        XCTAssertEqual(SMSSIMPreference.selectedID(agentID: "A", slots: slots, recipient: "2025550100", defaults: defaults), "one")
        XCTAssertEqual(SMSSIMPreference.selectedID(agentID: "A", slots: slots, recipient: "2025550101", defaults: defaults), "two")
        XCTAssertEqual(SMSSIMPreference.selectedID(agentID: "A", slots: slots, recipient: "2025550101", suggestedID: "one", defaults: defaults), "one")
        XCTAssertEqual(SMSSIMPreference.selectedID(agentID: "A", slots: slots, recipient: "2025550100", suggestedID: "two", defaults: defaults), "one")
        XCTAssertEqual(SMSSIMPreference.selectedID(agentID: "B", slots: slots, recipient: "2025550100", defaults: defaults), "two")
        XCTAssertEqual(SMSSIMPreference.selectedID(agentID: "A", slots: [slots[1]], recipient: "2025550100", defaults: defaults), "two")
        XCTAssertFalse(String(describing: defaults.dictionaryRepresentation()).contains("2025550100"))
        SMSSIMPreference.forget(agentID: "A", defaults: defaults)
        XCTAssertEqual(SMSSIMPreference.selectedID(agentID: "A", slots: slots, recipient: "2025550100", defaults: defaults), "two")
    }

    func testSentSMSRetainsSelectedLineAndDeviceAfterPersistence() throws {
        let sent = try XCTUnwrap(SMSHistoryPolicy.appendingSentMessage(
            recipient: "10086", content: "synthetic", at: Date(), to: [], limit: 20,
            sourceAgentID: "android-A", simSlot: "SIM 2").first)
        let restored = try JSONDecoder().decode(SMSMessage.self, from: JSONEncoder().encode(sent))
        XCTAssertEqual(restored.simDeliveryLabel, "通过 SIM 2")
        XCTAssertEqual(restored.sourceAgentID, "android-A")
    }

    private func api(_ boundary: HangupHTTPBoundary) throws -> AirSIMAPI {
        AirSIMAPI(route: .vowlan(endpoint: try VoWLANEndpoint(host: "10.0.0.7", controlPort: 7592, pcmPort: 7593),
            credential: try VoWLANCredential(secret: Data(repeating: 7, count: 32))), transport: boundary)
    }

    func testLostHangupResponseIsConfirmedWithoutDuplicateCommand() async throws {
        let boundary = HangupHTTPBoundary(scenario: .ended)
        try await api(boundary).hangupCall(callID: "original")
        let sent = await boundary.targets
        XCTAssertEqual(sent, ["original"])
    }

    func testTransientHangupFailureRetriesOnlyCapturedIdentity() async throws {
        let boundary = HangupHTTPBoundary(scenario: .retry)
        try await api(boundary).hangupCall()
        let sent = await boundary.targets
        XCTAssertEqual(sent, ["original", "original"])
    }

    func testHangupNeverRetriesOnReplacementOrUncertainStatus() async throws {
        for scenario in [HangupHTTPBoundary.Scenario.replacement, .pollError, .unauthorized] {
            let boundary = HangupHTTPBoundary(scenario: scenario)
            do { try await api(boundary).hangupCall(callID: "original"); XCTFail("unconfirmed end was accepted") } catch {}
            let sent = await boundary.targets
            XCTAssertEqual(sent, ["original"])
        }
    }

    func testSMSPushRetainsReceivingSIMAndLegacyStaysUnknown() throws {
        for slot in ["SIM 1", "SIM 2"] {
            let incoming = try IncomingRemoteSMS(userInfo: ["event": "incoming_sms", "delivery_id": "fixture",
                "sender": "fixture", "content": "synthetic", "timestamp": "2026-11-03T09:00:00Z", "sim_slot": slot])
            XCTAssertEqual(incoming.message.simSlot, slot)
            XCTAssertEqual(incoming.message.simDeliveryLabel, "接收于 \(slot)")
            let data = try JSONEncoder().encode(incoming.message)
            XCTAssertEqual(try JSONDecoder().decode(SMSMessage.self, from: data).simSlot, slot)
        }
        let legacy = try IncomingRemoteSMS(userInfo: ["event": "incoming_sms", "delivery_id": "legacy",
            "sender": "fixture", "content": "synthetic", "timestamp": "2026-11-03T09:00:00Z"])
        XCTAssertNil(legacy.message.simSlot)
        XCTAssertEqual(legacy.message.simDeliveryLabel, "接收于 SIM 未知")
    }
}

private actor HangupHTTPBoundary: AirSIMHTTPTransport {
    enum Scenario { case ended, retry, replacement, pollError, unauthorized }
    let scenario: Scenario
    private(set) var targets: [String] = []
    init(scenario: Scenario) { self.scenario = scenario }
    func send(_ request: URLRequest, uploadFileURL: URL?) async throws -> WiredHTTPResponse {
        if request.url?.path == "/api/calls/hangup" {
            let body = try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: String]
            targets.append(body?["call_id"] ?? "UNSCOPED")
            let code = scenario == .unauthorized ? 401 : (scenario == .retry && targets.count == 2 ? 200 : 502)
            return WiredHTTPResponse(statusCode: code, body: Data("{}".utf8))
        }
        let id: String? = targets.isEmpty || scenario != .ended ? (scenario == .replacement ? "replacement" : "original") : nil
        let call = id.map { CallRecord(id: $0, index: 1, direction: "incoming", state: "active", number: nil,
            startedAt: Date(), updatedAt: Date(), endedAt: nil, missed: false) }
        let status = CallStatus(active: call, history: [], polling: true, eventDriven: true, pollIntervalSeconds: 2,
            lastPollError: scenario == .pollError ? "stale" : "", revision: 1)
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
        return WiredHTTPResponse(statusCode: 200, body: try encoder.encode(status))
    }
}

private actor MissingOptionalAPIBoundary: AirSIMHTTPTransport {
    private(set) var paths: [String] = []
    func send(_ request: URLRequest, uploadFileURL: URL?) async throws -> WiredHTTPResponse {
        paths.append(request.url!.path)
        return WiredHTTPResponse(statusCode: 404, body: Data("{}".utf8))
    }
}

final class LiveActivityConnectionMarkTests: XCTestCase {
    private typealias State = AirSIMCallActivityAttributes.ContentState

    func testOfflineOverridesStaleOnlineFlagsAndTransport() {
        let state = State(callID: "", number: "", displayName: "", phase: .offline,
            startedAt: .distantPast, transport: .vowlan, vowlanOnline: true, bluetoothOnline: true)
        XCTAssertEqual(LiveActivityConnectionMark.resolve(state), .offline)
    }

    func testCloudRouteIsNotReplacedByAvailableLocalLinks() {
        for phase in [State.Phase.standby, .cloudStandby] {
            let state = State(callID: "", number: "", displayName: "", phase: phase,
                startedAt: .distantPast, transport: .cloud, vowlanOnline: true, bluetoothOnline: true)
            XCTAssertEqual(LiveActivityConnectionMark.resolve(state), .cloud)
        }
    }

    func testDualMarkRequiresBothLocalLinksAndStalenessDoesNotMeanOffline() {
        let dual = State(callID: "", number: "", displayName: "", phase: .standby,
            startedAt: .distantPast, transport: .vowlan, vowlanOnline: true, bluetoothOnline: true)
        XCTAssertEqual(LiveActivityConnectionMark.resolve(dual.liveActivityDisplayState(isStale: true)), .dualLocal)
        let single = State(callID: "", number: "", displayName: "", phase: .standby,
            startedAt: .distantPast, transport: .vowlan, vowlanOnline: true, bluetoothOnline: false)
        XCTAssertEqual(LiveActivityConnectionMark.resolve(single), .vowlan)
    }

    func testLegacyPayloadWithoutAvailabilityStillUsesTransport() throws {
        let state = State(callID: "", number: "", displayName: "", phase: .standby,
            startedAt: .distantPast, transport: .bluetooth)
        let decoded = try JSONDecoder().decode(State.self, from: JSONEncoder().encode(state))
        XCTAssertEqual(LiveActivityConnectionMark.resolve(decoded), .bluetooth)
        let unknown = State(callID: "", number: "", displayName: "", phase: .standby, startedAt: .distantPast)
        XCTAssertEqual(LiveActivityConnectionMark.resolve(unknown), .unknown)
    }

    func testDeviceListUsesEachDevicesOwnAvailability() {
        let dual = State.AgentSummary(id: "a", name: "A", phoneNumber: nil, agentKind: nil,
            vowlanOnline: true, bluetoothOnline: true, cloudOnline: true, isCurrent: false)
        let offline = State.AgentSummary(id: "b", name: "B", phoneNumber: nil, agentKind: nil,
            vowlanOnline: false, bluetoothOnline: false, cloudOnline: false, isCurrent: true)
        XCTAssertEqual(LiveActivityConnectionMark.resolve(dual), .dualLocal)
        XCTAssertEqual(LiveActivityConnectionMark.resolve(offline), .offline)
    }

    @MainActor
    func testRenderConnectionIconsAtIslandAndBadgeSizes() throws {
        let view = VStack(alignment: .leading, spacing: 24) {
            Text("AirSIM · 灵动岛连接图标").font(.title2.bold()).foregroundStyle(.white)
            Text("设备标签 / 最小态 / 紧凑态 / 展开态").font(.caption).foregroundStyle(.gray)
            ForEach(Array(LiveActivityConnectionMark.allCases.enumerated()), id: \.offset) { _, mark in
                HStack {
                    Text(mark.title).font(.system(size: 15, weight: .medium))
                        .foregroundStyle(.white).frame(width: 155, alignment: .leading)
                    ForEach([10.0, 14.0, 17.0, 24.0], id: \.self) { size in
                        LiveActivityConnectionIcon(mark: mark, size: size)
                            .frame(width: 50, height: 40)
                    }
                }
            }
        }
        .padding(28).background(Color.black)
        .environment(\.colorScheme, .dark)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 3
        let image = try XCTUnwrap(renderer.uiImage)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("AirSIMIslandRenders")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try XCTUnwrap(image.pngData()).write(to: folder.appendingPathComponent("connection-icons.png"))
        let attachment = XCTAttachment(image: image)
        attachment.name = "Connection icons at production sizes"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}

@MainActor
final class AllTransportEarlyMediaTests: XCTestCase {
    func testCloudRouteNotificationsCoalesceAndStoppedAudioCannotRestart() {
        var pending: [() -> Void] = []
        var eligible = true
        var rebuilt = 0
        var completed = 0
        let recovery = CloudAudioRouteRecovery(schedule: { _, work in pending.append(work) },
            eligible: { eligible }, rebuild: { rebuilt += 1 }, completed: { error in
                XCTAssertNil(error); completed += 1
            })
        recovery.request() // Session route change.
        recovery.request() // Engine configuration change from the same switch.
        pending.removeFirst()()
        XCTAssertEqual(rebuilt, 0)
        pending.removeFirst()()
        XCTAssertEqual(rebuilt, 1)
        XCTAssertEqual(completed, 1)
        recovery.request()
        eligible = false // CallKit deactivation / ended.
        pending.removeFirst()()
        recovery.request()
        XCTAssertTrue(pending.isEmpty)
        XCTAssertEqual(rebuilt, 1)
    }

    func testCloudRouteRecoveryCannotRestartPreviousCallOrAudioPhase() {
        var pending: [() -> Void] = []
        var rebuilt = 0
        let recovery = CloudAudioRouteRecovery(schedule: { _, work in pending.append(work) },
            eligible: { true }, rebuild: { rebuilt += 1 }, completed: { _ in })
        recovery.request()
        recovery.invalidate() // Early media stopped; duplex or a replacement call begins.
        recovery.request()
        pending.removeFirst()()
        XCTAssertEqual(rebuilt, 0)
        pending.removeFirst()()
        XCTAssertEqual(rebuilt, 1)
    }

    func testCloudRouteRecoveryRetriesTransientHardwareFailureWithoutUnboundedLoop() {
        var pending: [() -> Void] = []
        var attempts = 0
        var successes = 0
        var failures = 0
        var fail = true
        let recovery = CloudAudioRouteRecovery(schedule: { _, work in pending.append(work) },
            eligible: { true }, rebuild: {
                attempts += 1
                if fail { throw NSError(domain: "RouteFixture", code: 1) }
            }, completed: { error in
                if error == nil { successes += 1 } else { failures += 1 }
            })
        recovery.request()
        while !pending.isEmpty { pending.removeFirst()() }
        XCTAssertEqual(attempts, 3)
        XCTAssertEqual(failures, 1)
        XCTAssertEqual(successes, 0)
        recovery.request()
        pending.removeFirst()() // Route not stable yet.
        fail = false
        pending.removeFirst()()
        XCTAssertEqual(attempts, 5)
        XCTAssertEqual(successes, 1)
        XCTAssertEqual(failures, 1)
        XCTAssertTrue(pending.isEmpty)
    }

    func testCloudRouteRecoveryCancellationInvalidatesAlreadyScheduledRetry() {
        var pending: [() -> Void] = []
        var attempts = 0
        var completions = 0
        let recovery = CloudAudioRouteRecovery(schedule: { _, work in pending.append(work) },
            eligible: { true }, rebuild: {
                attempts += 1
                throw NSError(domain: "RouteFixture", code: 1)
            }, completed: { _ in completions += 1 })
        recovery.request()
        pending.removeFirst()()
        recovery.invalidate()
        pending.removeFirst()()
        XCTAssertEqual(attempts, 1)
        XCTAssertEqual(completions, 0)
        XCTAssertTrue(pending.isEmpty)
    }

    func testReleasedU30AndVersionedEarlyMediaRequireSameLiveCall() throws {
        let uuid = UUID()
        for status in ["early_media", "early_media_ready_v1"] {
            let wire = "{\"status\":\"\(status)\",\"call_id\":\"carrier\",\"call_uuid\":\"\(uuid)\",\"generation\":1}"
            let message = try XCTUnwrap(CloudPCMControlMessage.decode(wire))
            XCTAssertTrue(message.authorizesEarlyMedia(callID: "carrier", uuid: uuid, generation: 1, outgoing: true, state: .connecting))
            for state: CallLifecycleState in [.idle, .ringing, .active, .ending, .ended, .failed] {
                XCTAssertFalse(message.authorizesEarlyMedia(callID: "carrier", uuid: uuid, generation: 1, outgoing: true, state: state))
            }
            XCTAssertFalse(message.authorizesEarlyMedia(callID: "replacement", uuid: uuid, generation: 1, outgoing: true, state: .connecting))
            XCTAssertFalse(message.authorizesEarlyMedia(callID: "carrier", uuid: UUID(), generation: 1, outgoing: true, state: .connecting))
            XCTAssertFalse(message.authorizesEarlyMedia(callID: "carrier", uuid: uuid, generation: 2, outgoing: true, state: .connecting))
            XCTAssertFalse(message.authorizesEarlyMedia(callID: "carrier", uuid: uuid, generation: 1, outgoing: false, state: .connecting))
            let missing = try XCTUnwrap(CloudPCMControlMessage.decode("{\"status\":\"\(status)\"}"))
            XCTAssertFalse(missing.authorizesEarlyMedia(callID: "carrier", uuid: uuid, generation: 1, outgoing: true, state: .connecting))
        }
    }

    func testCloudToneDoesNotTakeSessionAndSpeakerSurvivesEngineReplacement() async throws {
        let tone = FixtureToneOutput()
        var speaker = false
        var overrides: [Bool] = []
        let audio = AudioSessionController(toneOutput: tone, applySpeakerOverride: {
            overrides.append($0); speaker = $0
        }, observesSpeakerOutput: { speaker })
        audio.callKitDidActivate()
        let call = CallRecord(id: "carrier", index: 0, direction: "outgoing", state: "dialing", number: nil,
                              startedAt: Date(), updatedAt: Date(), endedAt: nil, missed: false)
        audio.updateCallTone(for: call)
        XCTAssertEqual(tone.sessionConfigurations, [false], "Cloud wait tone must not replace CallKit's playAndRecord category")
        audio.setSpeakerEnabled(true)
        try await Task.sleep(for: .milliseconds(120))
        XCTAssertTrue(audio.speakerEnabled)
        speaker = false // Engine replacement temporarily resets the physical route.
        audio.retryRequestedSpeakerRoute()
        audio.retryRequestedSpeakerRoute() // A cancelled retry must not clear its replacement.
        try await Task.sleep(for: .milliseconds(120))
        XCTAssertTrue(audio.speakerEnabled)
        XCTAssertFalse(audio.speakerRoutePending)
        audio.toggleSpeakerRoute()
        try await Task.sleep(for: .milliseconds(120))
        XCTAssertFalse(audio.speakerEnabled)
        XCTAssertEqual(overrides.last, false)
        audio.stopCallTone(deactivateSession: false)
    }

    func testBLEEarlyMediaRetriesOnlyExplicitNotReadyWithoutRedial() async throws {
        let central = VoBLECallControlProbe()
        let media = VoBLEGATTMediaTransport(writer: VoBLEWriterProbe(canSend: true, maximumLength: 247))
        let audio = VoBLEAudioEngine(transport: media)
        let suite = "EarlyRetry.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let calls = VoBLECallCoordinator(central: central, media: media, audio: audio, defaults: defaults)
        calls.earlyMediaRetryWait = { await Task.yield() }
        var early = 0, dials = 0
        central.sendOperation = { command, _, generation in
            if command == "dial" { dials += 1 }
            if command == "start_early_media" { early += 1 }
            let pending = command == "start_early_media" && early == 1
            return .init(requestID: command, generation: generation, success: !pending,
                code: pending ? "early_media_not_ready" : "ok",
                detail: command == "start_early_media" && !pending ? "early_media_ready_v1" : "")
        }
        let outgoing = try await calls.startOutgoing(number: "fixture")
        central.onEvent?(.init(callID: "carrier", generation: outgoing.generation,
            direction: "outgoing", state: "dialing", number: "fixture"))
        for _ in 0..<100 { await Task.yield() }
        XCTAssertEqual(early, 2)
        XCTAssertEqual(dials, 1)
        XCTAssertTrue(media.isRunning)
        XCTAssertTrue(audio.receiveOnly)
        XCTAssertFalse(audio.running, "Receive-only negotiation cannot bypass CallKit audio activation")
        central.onEvent?(.init(callID: "carrier", generation: outgoing.generation,
            direction: "outgoing", state: "ended", number: "fixture"))
        XCTAssertFalse(media.isRunning)
    }

    func testBLEPreferenceDisablesEarlyRequestAndIsFrozenForCurrentCall() async throws {
        let saved = UserDefaults.standard.object(forKey: CarrierRingbackPreference.key)
        defer {
            if let saved { UserDefaults.standard.set(saved, forKey: CarrierRingbackPreference.key) }
            else { UserDefaults.standard.removeObject(forKey: CarrierRingbackPreference.key) }
        }
        UserDefaults.standard.set(false, forKey: CarrierRingbackPreference.key)
        let central = VoBLECallControlProbe()
        let media = VoBLEGATTMediaTransport(writer: VoBLEWriterProbe(canSend: true, maximumLength: 247))
        let audio = VoBLEAudioEngine(transport: media)
        let suite = "EarlyOptOut.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let calls = VoBLECallCoordinator(central: central, media: media, audio: audio, defaults: defaults)
        var commands: [String] = []
        central.sendOperation = { command, _, generation in
            commands.append(command)
            return .init(requestID: command, generation: generation, success: true, code: "ok", detail: "accepted")
        }
        let outgoing = try await calls.startOutgoing(number: "fixture")
        UserDefaults.standard.set(true, forKey: CarrierRingbackPreference.key)
        central.onEvent?(.init(callID: "carrier", generation: outgoing.generation,
            direction: "outgoing", state: "dialing", number: "fixture"))
        for _ in 0..<30 { await Task.yield() }
        XCTAssertEqual(commands.filter { $0 == "dial" }.count, 1)
        XCTAssertFalse(commands.contains("start_early_media"))
        XCTAssertFalse(media.isRunning)
        XCTAssertFalse(audio.running)
        central.onEvent?(.init(callID: "carrier", generation: outgoing.generation,
            direction: "outgoing", state: "ended", number: "fixture"))
    }

    func testLateBLEEarlyAckAfterEndedCannotRestartMediaOrDialAgain() async throws {
        let central = VoBLECallControlProbe()
        let writer = VoBLEWriterProbe(canSend: true, maximumLength: 247)
        let media = VoBLEGATTMediaTransport(writer: writer)
        let audio = VoBLEAudioEngine(transport: media)
        let suite = "EarlyMedia.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let calls = VoBLECallCoordinator(central: central, media: media, audio: audio, defaults: defaults)
        var delayed: CheckedContinuation<VoBLEControlResponse, Never>?
        var commands: [String] = []
        central.sendOperation = { command, _, generation in
            commands.append(command)
            if command == "start_early_media" { return await withCheckedContinuation { delayed = $0 } }
            return .init(requestID: "accepted", generation: generation, success: true, code: "ok", detail: "accepted")
        }
        let outgoing = try await calls.startOutgoing(number: "fixture")
        central.onEvent?(.init(callID: "carrier", generation: outgoing.generation,
            direction: "outgoing", state: "dialing", number: "fixture"))
        for _ in 0..<30 { await Task.yield() }
        XCTAssertNotNil(delayed)
        central.onEvent?(.init(callID: "carrier", generation: outgoing.generation,
            direction: "outgoing", state: "ended", number: "fixture"))
        delayed?.resume(returning: .init(requestID: "early", generation: outgoing.generation,
            success: true, code: "ok", detail: "early_media_ready_v1"))
        for _ in 0..<30 { await Task.yield() }
        XCTAssertNil(calls.currentIdentity)
        XCTAssertFalse(media.isRunning)
        XCTAssertFalse(audio.running)
        XCTAssertEqual(commands.filter { $0 == "dial" }.count, 1)
    }
    func testBLEEarlyStopKeepsCallAndCannotStopActiveReplacement() async throws {
        let central = VoBLECallControlProbe()
        let media = VoBLEGATTMediaTransport(writer: VoBLEWriterProbe(canSend: true, maximumLength: 247))
        let audio = VoBLEAudioEngine(transport: media)
        let suite = "EarlyStop.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let calls = VoBLECallCoordinator(central: central, media: media, audio: audio, defaults: defaults)
        central.sendOperation = { command, _, generation in
            .init(requestID: command, generation: generation, success: true, code: "ok",
                  detail: command == "start_early_media" ? "early_media_ready_v1" : "accepted")
        }
        let outgoing = try await calls.startOutgoing(number: "fixture")
        central.onEvent?(.init(callID: "carrier", generation: outgoing.generation,
            direction: "outgoing", state: "dialing", number: "fixture"))
        for _ in 0..<30 { await Task.yield() }
        XCTAssertTrue(media.isRunning)
        central.onEvent?(.init(callID: "other", generation: outgoing.generation,
            direction: "", state: "early_media_stopped", number: ""))
        XCTAssertTrue(media.isRunning, "Other call cannot revoke early audio")
        central.onEvent?(.init(callID: "carrier", generation: outgoing.generation,
            direction: "", state: "early_media_stopped", number: ""))
        XCTAssertFalse(media.isRunning)
        XCTAssertNotNil(calls.currentIdentity, "Media failure is not a telephone terminal event")
        calls.mediaPermission = { _ in false } // Do not start real duplex IO in a unit test.
        var active = false
        calls.onState = { _, state in active = state == .active }
        central.onEvent?(.init(callID: "carrier", generation: outgoing.generation,
            direction: "outgoing", state: "active", number: "fixture"))
        central.onEvent?(.init(callID: "carrier", generation: outgoing.generation,
            direction: "", state: "early_media_stopped", number: ""))
        XCTAssertTrue(active)
        XCTAssertNotNil(calls.currentIdentity)
        central.onEvent?(.init(callID: "carrier", generation: outgoing.generation,
            direction: "outgoing", state: "ended", number: "fixture"))
    }
    func testCloudEarlyAuthorizationRequiresCompleteIdentity() throws {
        let uuid = UUID()
        for fields in ["", "\"call_id\":\"call\",", "\"call_id\":\"call\",\"call_uuid\":\"\(uuid)\","] {
            let message = try XCTUnwrap(CloudPCMControlMessage.decode("{\(fields)\"status\":\"early_media_ready_v1\"}"))
            XCTAssertFalse(message.exactlyMatches(callID: "call", uuid: uuid, generation: 1))
        }
        let message = try XCTUnwrap(CloudPCMControlMessage.decode("{\"call_id\":\"call\",\"call_uuid\":\"\(uuid)\",\"generation\":1,\"status\":\"early_media_ready_v1\"}"))
        XCTAssertTrue(message.exactlyMatches(callID: "call", uuid: uuid, generation: 1))
        XCTAssertFalse(message.exactlyMatches(callID: "replacement", uuid: uuid, generation: 1))
        XCTAssertFalse(message.exactlyMatches(callID: "call", uuid: uuid, generation: 2))
    }

    func testBLEEarlyMediaKeyIsPhaseAndAttemptBound() {
        let key = Data(repeating: 7, count: 32)
        let early = VoBLEGATTMediaTransport.earlyMediaKey(key, nonce: "11111111-1111-4111-8111-111111111111")
        XCTAssertEqual(early.map { String(format: "%02x", $0) }.joined(), "3a567c3aa24c0eeb769bb2dde0cfa83a8d1e73e91417202deef504f11698c6fd")
        XCTAssertNotEqual(early, key)
        XCTAssertNotEqual(early, VoBLEGATTMediaTransport.earlyMediaKey(key, nonce: "22222222-2222-4222-8222-222222222222"))
    }
    func testBLEReceiveOnlyCannotQueueMicrophoneFrames() async throws {
        let writer = VoBLEWriterProbe(canSend: true, maximumLength: 247)
        let media = VoBLEGATTMediaTransport(writer: writer)
        let id = VoBLEMediaSessionIdentity(callID: "carrier", generation: 1)
        try media.start(identity: id, mediaKey: Data(repeating: 7, count: 32), receiveOnly: true)
        for _ in 0..<20 { media.enqueueCapturedPCM(Data(repeating: 1, count: 320)) }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(writer.writes.isEmpty)
        XCTAssertEqual(media.queuedFrameCount, 0)
        media.stop(identity: id)
        try media.start(identity: id, mediaKey: Data(repeating: 8, count: 32))
        media.enqueueCapturedPCM(Data(repeating: 1, count: 320))
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertFalse(writer.writes.isEmpty, "Active duplex must still send")
        media.stop(identity: id)
    }
    func testBLEEarlyPreparationDoesNotTouchCapture() async throws {
        let media = VoBLEGATTMediaTransport(writer: VoBLEWriterProbe(canSend: true, maximumLength: 247))
        var capture = false
        let audio = VoBLEAudioEngine(transport: media, enableVoiceProcessing: { _ in capture = true },
            installInputTap: { _, _, _ in capture = true })
        try await audio.prepareForCall(managedByCallKit: true, callKitAudioActive: false, receiveOnly: true)
        audio.setMediaReady(true)
        XCTAssertTrue(audio.receiveOnly)
        XCTAssertFalse(audio.running, "CallKit activation remains required")
        XCTAssertFalse(capture)
        audio.stop()
    }
    func testCloudCapabilityEnvelopeRemainsOptionalOnDecode() throws {
        let envelope = CloudCallControlEnvelope(action: "answer", callID: "c", callUUID: UUID().uuidString,
            generation: 3, commandID: "command", traceID: "trace")
        let wire = try JSONEncoder().encode(envelope)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: wire) as? [String: Any])
        XCTAssertEqual(object["early_media_version"] as? Int, 1)
        object.removeValue(forKey: "early_media_version")
        let old = try JSONDecoder().decode(CloudCallControlEnvelope.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertNil(old.earlyMediaVersion)
        XCTAssertEqual(old.callID, "c")
    }
}


final class CloudAudioBufferPreferenceTests: XCTestCase {
    private let frame = Data(repeating: 1, count: 320)
    private let epoch = Date(timeIntervalSince1970: 100)

    func testDefaultsAndInvalidSavedValuesRemainBounded() {
        let name = "buffer-tests-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        XCTAssertEqual(CloudAudioBufferPolicy.current(defaults: defaults).mode, .automatic)
        defaults.set("manual", forKey: CloudAudioBufferPolicy.modeKey)
        defaults.set(Int.max, forKey: CloudAudioBufferPolicy.millisecondsKey)
        XCTAssertEqual(CloudAudioBufferPolicy.current(defaults: defaults).milliseconds, 720)
        defaults.set("unknown", forKey: CloudAudioBufferPolicy.modeKey)
        XCTAssertEqual(CloudAudioBufferPolicy.current(defaults: defaults).minimumFrames, 4)
    }

    func testManual720Primes36FramesAndAbsorbs400msGap() {
        var buffer = CloudPCMAdaptiveJitterBuffer(policy: .init(mode: .manual, milliseconds: 720))
        for i in 0..<35 {
            buffer.enqueue(sequence: UInt32(i), pcm: frame, arrivedAt: epoch.addingTimeInterval(Double(i) * 0.02))
            XCTAssertTrue(buffer.dequeue(maxFrames: 1).isEmpty)
        }
        buffer.enqueue(sequence: 35, pcm: frame, arrivedAt: epoch.addingTimeInterval(0.7))
        for _ in 0..<20 { XCTAssertEqual(buffer.dequeue(maxFrames: 1).count, 1) }
        XCTAssertEqual(buffer.underrunCount, 0)
        XCTAssertEqual(buffer.bufferedFrameCount, 16)
        XCTAssertEqual(buffer.targetFrameCount, 36)
    }

    func testManualBufferIsBoundedAndResetKeepsPolicyWithoutOldAudio() {
        var buffer = CloudPCMAdaptiveJitterBuffer(policy: .init(mode: .manual, milliseconds: 720))
        for i in 0..<100 { buffer.enqueue(sequence: UInt32(i), pcm: frame, arrivedAt: epoch) }
        XCTAssertEqual(buffer.bufferedFrameCount, 38)
        XCTAssertEqual(buffer.droppedFrameCount, 62)
        for _ in 0..<45 { _ = buffer.dequeue(maxFrames: 1) }
        XCTAssertFalse(buffer.isPrimed)
        XCTAssertEqual(buffer.targetFrameCount, 36)
        buffer.reset()
        XCTAssertEqual(buffer.bufferedFrameCount, 0)
        XCTAssertEqual(buffer.targetFrameCount, 36)
        XCTAssertTrue(buffer.dequeue(maxFrames: 1).isEmpty)
        XCTAssertEqual(CloudPCMAdaptiveJitterBuffer().targetFrameCount, 4, "next automatic call starts fresh")
    }

    func testStableModeAdaptsAndRecoversWithinBounds() {
        var buffer = CloudPCMAdaptiveJitterBuffer(policy: .init(mode: .stable))
        for _ in 0..<100 { buffer.notePlaybackUnderrun() }
        XCTAssertEqual(buffer.targetFrameCount, 36)
        for i in 0..<3000 {
            buffer.enqueue(sequence: UInt32(i), pcm: frame, arrivedAt: epoch.addingTimeInterval(Double(i) * 0.02))
            _ = buffer.dequeue(maxFrames: 1)
        }
        XCTAssertEqual(buffer.targetFrameCount, 12)
        XCTAssertLessThanOrEqual(buffer.bufferedFrameCount, 14)
    }

    func testBufferMetadataRemainsOptionalAndPreservesCallIdentity() throws {
        var envelope = CloudCallControlEnvelope(action: "answer", callID: "native", callUUID: "uuid",
            generation: 5, commandID: "operation", traceID: "trace")
        envelope.audioBufferVersion = 1
        envelope.audioBufferMode = "manual"
        envelope.audioBufferMilliseconds = 720
        var wire = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(envelope)) as? [String: Any])
        XCTAssertEqual(wire["audio_buffer_ms"] as? Int, 720)
        XCTAssertEqual(wire["call_id"] as? String, "native")
        for key in ["audio_buffer_version", "audio_buffer_mode", "audio_buffer_ms"] { wire.removeValue(forKey: key) }
        let legacy = try JSONDecoder().decode(CloudCallControlEnvelope.self, from: JSONSerialization.data(withJSONObject: wire))
        XCTAssertNil(legacy.audioBufferVersion)
        XCTAssertEqual(legacy.commandID, "operation")
    }
}

@MainActor
final class CloudSIMSelectionTests: XCTestCase {
    func testCloudOnlyRosterSelectionDialAndSIMRemoval() async throws {
        let oldMode = ConnectionModePreference.selected()
        let oldBinding = AndroidAgentBindingPreference.selected()
        let oldTarget = CloudAgentTargetStore.last()
        let agent = "cloud-sim-fixture"
        let key = "airsim.sim-account.\(agent)"
        let oldSIM = UserDefaults.standard.string(forKey: key)
        ConnectionModePreference.set(.cloud)
        AndroidAgentBindingPreference.set(agent)
        defer {
            ConnectionModePreference.set(oldMode)
            AndroidAgentBindingPreference.set(oldBinding)
            if let oldTarget { CloudAgentTargetStore.remember(oldTarget) } else { CloudAgentTargetStore.forget() }
            UserDefaults.standard.set(oldSIM, forKey: key)
        }
        func status(_ slots: String) throws -> CloudAgentStatus {
            try JSONDecoder().decode(CloudAgentStatus.self, from: Data("""
            {"cloud_online":true,"capabilities":{"agent_command_routing":1},"agents":[
              {"agent_id":"cloud-sim-fixture","cloud_online":true,"sim_slots":\(slots)},
              {"agent_id":"other-agent","cloud_online":true,"sim_slots":[{"id":"other","label":"SIM 1"}]}]}
            """.utf8))
        }
        var response = try status("""
        [{"id":"sim-1","label":"SIM 1","default":true},{"id":"sim-2","label":"SIM 2"}]
        """)
        var submitted: [String?] = []
        var queries = 0
        let model = AppModel(audioController: AudioSessionController(toneOutput: FixtureToneOutput()),
            cloudStatusFetcher: { queries += 1; return response },
            cloudOutgoingStarter: { _, target, _, sim in
                XCTAssertEqual(target.agentID, agent)
                submitted.append(sim)
                throw URLError(.notConnectedToInternet)
            })
        defer { model.stop() }
        _ = await model.refreshCloudStatusForDiagnostics()
        XCTAssertEqual(model.simSlots(for: agent).map(\.id), ["sim-1", "sim-2"])
        XCTAssertTrue(model.simSlots(for: "missing-agent").isEmpty)
        XCTAssertEqual(model.smsSIMSlots(for: agent).map(\.id), ["sim-1", "sim-2"])
        model.selectSIMSlot("sim-2", for: agent)
        XCTAssertEqual(model.selectedSIMSlotID(for: agent), "sim-2")
        do { try await model.callKitStart(number:"10086"); XCTFail("fixture must fail") }
        catch { XCTAssertEqual((error as? URLError)?.code, .notConnectedToInternet) }
        XCTAssertEqual(submitted, ["sim-2"])
        XCTAssertEqual(queries, 1, "dial must not add a status round trip")

        // A diagnostic snapshot and the picker must agree when a saved account
        // disappears. Never substitute the other SIM when dispatching a call.
        response = try status("[{\"id\":\"sim-1\",\"label\":\"SIM 1\",\"default\":true}]")
        model.acceptCloudDiagnosticStatus(response)
        XCTAssertNil(model.selectedSIMSlotID(for: agent))
        XCTAssertEqual(UserDefaults.standard.string(forKey: key), "sim-2")
        do { try await model.callKitStart(number: "10086"); XCTFail("stale SIM must not dial") }
        catch { XCTAssertTrue(error is SIMAccountSelection.SelectionError) }
        XCTAssertEqual(submitted, ["sim-2"], "invalid selection must not reach the backend")
        XCTAssertEqual(queries, 1, "accepting the diagnostic result must not fetch a second snapshot")

        let repair = try XCTUnwrap(model.cloudSIMSelectionRepair)
        XCTAssertEqual(repair.agentID, agent)
        XCTAssertFalse(model.confirmCloudSIMSelection("not-offered", repair: repair))
        XCTAssertTrue(model.confirmCloudSIMSelection("sim-1", repair: repair))
        XCTAssertFalse(model.confirmCloudSIMSelection("sim-1", repair: repair), "old repair cannot apply twice")
        XCTAssertEqual(model.selectedSIMSlotID(for: agent), "sim-1")
        do { try await model.callKitStart(number: "10086"); XCTFail("fixture must fail") }
        catch { XCTAssertEqual((error as? URLError)?.code, .notConnectedToInternet) }
        XCTAssertEqual(submitted, ["sim-2", "sim-1"])
        response = try status("[]")
        _ = await model.refreshCloudStatusForDiagnostics()
        XCTAssertTrue(model.simSlots(for: agent).isEmpty)
        XCTAssertTrue(model.smsSIMSlots(for: agent).isEmpty)
        XCTAssertNil(model.selectedSIMSlotID(for: agent))
    }

    func testLegacyHeartbeatWithoutSIMRosterDecodes() throws {
        let agent = try JSONDecoder().decode(CloudAndroidAgent.self,
            from: Data(#"{"agent_id":"legacy","cloud_online":true}"#.utf8))
        XCTAssertNil(agent.simSlots)
    }
}


final class SIMSignalDisplayTests: XCTestCase {
    func testUnknownPhysicalSlotNeverBecomesSIMZeroAcrossPresentations() throws {
        for index in [-1, -2, 8, Int.max] {
            let slot = AndroidSIMSlot(id: "opaque-subscription-73", label: "Carrier", number: "2025550101",
                isDefault: true, slotIndex: index, subID: 73, carrierName: "Carrier", isEmbedded: false,
                isDefaultVoice: true, isDefaultSMS: true)
            XCTAssertEqual(slot.displaySlotTitle, "SIM 未知")
            let row = try XCTUnwrap(AndroidSIMSlot.signalSummaries([slot]).first)
            XCTAssertEqual(row.title, "SIM 未知")
            XCTAssertNil(row.slotBadge)
            XCTAssertEqual(row.phoneNumber, "2025550101", "Unknown slot does not remove the known number")
        }
        for (index, label, expected) in [(0, "SIM 0", "SIM 1"), (1, "Wrong label", "SIM 2"),
                                          (-1, "SIM 2", "SIM 2"), (-1, "SIM 0", "SIM 未知")] {
            let slot = AndroidSIMSlot(id: "opaque-42", label: label, number: nil, isDefault: nil,
                slotIndex: index, subID: 42, carrierName: nil, isEmbedded: nil,
                isDefaultVoice: nil, isDefaultSMS: nil)
            XCTAssertEqual(slot.displaySlotTitle, expected)
        }
    }

    func testOldSIMZeroSMSShowsUnknownWithoutChangingMessageIdentityOrStoredValue() throws {
        for raw in [nil, "SIM 0", "SIM -1", "SIM ?", "卡槽未知", "SIM 100"] as [String?] {
            for direction in [SMSDirection.incoming, .outgoing] {
                let message = SMSMessage(sender: "10010", content: "fixture", code: nil,
                    timestamp: Date(timeIntervalSince1970: 100), deliveryID: "fixture", direction: direction,
                    sourceAgentID: "phone", simSlot: raw)
                let restored = try JSONDecoder().decode(SMSMessage.self, from: JSONEncoder().encode(message))
                XCTAssertEqual(restored.simDeliveryLabel, "\(direction == .outgoing ? "通过" : "接收于") SIM 未知")
                XCTAssertEqual(restored.id, message.id)
                XCTAssertEqual(restored.simSlot, raw)
            }
        }
    }

    func testLegacyUnknownIslandRowsHaveNoQuestionMarkBadge() {
        for title in ["卡槽未知", "SIM 未知", "SIM 0", "SIM ?", "蜂窝"] {
            XCTAssertNil(SIMSignalSummary(id: 0, title: title, signal: nil).slotBadge)
        }
        XCTAssertEqual(SIMSignalSummary(id: 0, title: "SIM 2", signal: nil).slotBadge, "2",
                       "Badge follows the physical label, never the row ID")
    }

    func testCarrierStaysWithPhysicalSIMAndSurvivesPrivacyAndOlderPayloads() throws {
        let slots = try JSONDecoder().decode([AndroidSIMSlot].self, from: Data(#"[{"id":"b","label":"SIM 2","slot_index":1,"number":"2025550102","carrier_name":"中国联通"},{"id":"a","label":"SIM 1","slot_index":0,"number":"2025550101","carrier_name":" 中国移动 "}]"#.utf8))
        let rows = AndroidSIMSlot.signalSummaries(slots)
        XCTAssertEqual(rows.map(\.carrierName), ["中国移动", "中国联通"])
        XCTAssertEqual(rows.map(\.carrierLabel), ["移动", "联通"])
        XCTAssertEqual(rows.map(\.phoneNumber), ["2025550101", "2025550102"])
        XCTAssertEqual(try JSONDecoder().decode([SIMSignalSummary].self, from: JSONEncoder().encode(rows)), rows)
        XCTAssertEqual(rows.map(\.withoutSignal).map(\.carrierName), rows.map(\.carrierName))
        let old = try JSONDecoder().decode(SIMSignalSummary.self, from: Data(#"{"i":0,"t":"SIM 1","n":"2025550101"}"#.utf8))
        XCTAssertNil(old.carrierName)
        XCTAssertNil(SIMSignalSummary(id: 0, title: "SIM 1", signal: nil, carrierName: " \n ").carrierLabel)
        let state = AirSIMCallActivityAttributes.ContentState(callID: "", number: "", displayName: "Phone",
            phase: .standby, startedAt: Date(), agentSIMSignals: rows)
        let hidden = state.applyingSIMVisibility(showNumbers: false, showSignals: false, privacyMode: true)
        XCTAssertEqual(hidden.agentSIMSignals?.map(\.carrierName), rows.map(\.carrierName))
        XCTAssertTrue(hidden.agentSIMSignals?.allSatisfy { $0.phoneNumber == nil } == true)
    }

    func testPrivacyMasksEveryPublishedSIMNumberAndIsIdempotent() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "island-privacy-\(UUID())"))
        XCTAssertTrue(LiveActivityNumberPrivacyPreference.isEnabled(defaults: defaults))
        defaults.set(false, forKey: LiveActivityNumberPrivacyPreference.key)
        XCTAssertFalse(LiveActivityNumberPrivacyPreference.isEnabled(defaults: defaults))
        defaults.removeObject(forKey: LiveActivityNumberPrivacyPreference.key)
        XCTAssertEqual(LiveActivityNumberPrivacyPreference.mask("+1 (202) 555-0101"), "•••• 0101")
        XCTAssertEqual(LiveActivityNumberPrivacyPreference.mask("•••• 0101"), "•••• 0101")
        XCTAssertNil(LiveActivityNumberPrivacyPreference.mask(nil))
        XCTAssertNil(LiveActivityNumberPrivacyPreference.mask("未提供"))
        let rows = [SIMSignalSummary(id: 0, title: "SIM 1", signal: nil,
            phoneNumber: "2025550101", carrierName: "中国移动")]
        let agent = AirSIMCallActivityAttributes.ContentState.AgentSummary(id: "current", name: "Phone",
            phoneNumber: "2025550101", agentKind: nil, vowlanOnline: true, bluetoothOnline: false,
            cloudOnline: false, isCurrent: true, simSignals: rows)
        let source = AirSIMCallActivityAttributes.ContentState(callID: "", number: "", displayName: "Phone",
            phase: .standby, startedAt: Date(), agentPhoneNumber: "2025550101",
            agents: [agent], agentSIMSignals: rows)
        let masked = source.applyingSIMVisibility(showNumbers: true, showSignals: true, privacyMode: true)
        let payload = try JSONEncoder().encode(masked)
        XCTAssertFalse(String(decoding: payload, as: UTF8.self).contains("2025550101"))
        let decoded = try JSONDecoder().decode(AirSIMCallActivityAttributes.ContentState.self, from: payload)
            .resolvingSIMVisibility(fallbackNumbers: false, fallbackSignals: false, fallbackPrivacy: false)
        XCTAssertEqual(decoded.agentPhoneNumber, "•••• 0101")
        XCTAssertEqual(decoded.agentSIMSignals?.first?.phoneNumber, "•••• 0101")
        XCTAssertEqual(decoded.agents?.first?.phoneNumber, "•••• 0101")
        XCTAssertEqual(decoded.agents?.first?.simSignals?.first?.phoneNumber, "•••• 0101")
        XCTAssertEqual(decoded.agentSIMSignals?.first?.carrierName, "中国移动")
        XCTAssertEqual(source.applyingSIMVisibility(showNumbers: true, showSignals: true, privacyMode: false)
            .agentPhoneNumber, "2025550101")
        XCTAssertEqual(source.agentPhoneNumber, "2025550101", "Masking must not change the original device data")
    }

    func testCompactSignalsOnlyFollowCurrentDeviceIncludingOtherPages() {
        typealias State = AirSIMCallActivityAttributes.ContentState
        let now = Date()
        func rows(_ levels: [Int]) -> [SIMSignalSummary] {
            levels.enumerated().map { .init(id: $0.offset, title: "SIM \($0.offset + 1)",
                signal: .init(level: $0.element, observedAtMS: now.timeIntervalSince1970 * 1000)) }
        }
        func agent(_ id: String, current: Bool, online: Bool = true, sim: [SIMSignalSummary]) -> State.AgentSummary {
            .init(id: id, name: id, phoneNumber: nil, agentKind: nil, vowlanOnline: online,
                bluetoothOnline: false, cloudOnline: false, isCurrent: current, simSignals: sim)
        }
        func state(_ devices: [State.AgentSummary], fallback: [SIMSignalSummary]? = nil) -> State {
            .init(callID: "", number: "", displayName: "Current", phase: .standby, startedAt: now,
                  vowlanOnline: true, agents: devices, agentSIMSignals: fallback)
        }
        let other = agent("other", current: false, sim: rows([4, 4]))
        let current = agent("current", current: true, sim: rows([1, 2]))
        let both = state([other, current])
        XCTAssertEqual(both.compactCurrentSIMSignals(at: now).map { $0.signal?.level }, [1, 2])
        XCTAssertEqual(state([other], fallback: rows([1, 2])).compactCurrentSIMSignals(at: now).map { $0.signal?.level }, [1, 2])
        XCTAssertTrue(state([other]).compactCurrentSIMSignals(at: now).isEmpty)
        XCTAssertTrue(state([other, agent("current", current: true, sim: [])], fallback: rows([3]))
            .compactCurrentSIMSignals(at: now).isEmpty, "An explicitly empty roster must not borrow another signal")
        XCTAssertTrue(state([other, agent("current", current: true, online: false, sim: rows([3]))])
            .compactCurrentSIMSignals(at: now).isEmpty)
        XCTAssertTrue(both.applyingSIMVisibility(showNumbers: true, showSignals: false)
            .compactCurrentSIMSignals(at: now).isEmpty)
        XCTAssertEqual(state([agent("other", current: true, sim: rows([4, 4])),
                              agent("current", current: false, sim: rows([1, 2]))])
            .compactCurrentSIMSignals(at: now).map { $0.signal?.level }, [4, 4])
    }

    @MainActor
    func testSingleDeviceUsesOneHorizontalSIMRow() throws {
        let now = Date()
        let rows = (0..<2).map { SIMSignalSummary(id: $0, title: "SIM \($0 + 1)",
            signal: .init(level: 3, observedAtMS: now.timeIntervalSince1970 * 1000),
            phoneNumber: "•••• 010\($0)", carrierName: $0 == 0 ? "中国移动" : "中国联通") }
        func height(_ sims: [SIMSignalSummary]) throws -> CGFloat {
            let agent = AirSIMCallActivityAttributes.ContentState.AgentSummary(id: "phone", name: "Phone",
                phoneNumber: nil, agentKind: nil, vowlanOnline: true, bluetoothOnline: false,
                cloudOnline: false, isCurrent: true, simSignals: sims)
            let renderer = ImageRenderer(content: AirSIMAgentGrid(agents: [agent], pageSize: 4, totalDeviceCount: 1)
                .frame(width: 320).environment(\.colorScheme, .dark))
            return try XCTUnwrap(renderer.uiImage).size.height
        }
        XCTAssertEqual(try height(rows), try height(Array(rows.prefix(1))), accuracy: 0.1,
                       "A second SIM should use the horizontal space, not add a second row")
    }

    func testPublishedVisibilitySurvivesExtensionWithUnsharedDefaults() throws {
        let rows = (0..<2).map { SIMSignalSummary(id: $0, title: "SIM \($0 + 1)",
            signal: .init(level: $0 + 2, observedAtMS: Date().timeIntervalSince1970 * 1000),
            phoneNumber: "1380000000\($0)") }
        let agent = AirSIMCallActivityAttributes.ContentState.AgentSummary(id: "phone", name: "Phone",
            phoneNumber: "13800000000", agentKind: nil, vowlanOnline: true, bluetoothOnline: true,
            cloudOnline: false, isCurrent: true, simSignals: rows)
        let source = AirSIMCallActivityAttributes.ContentState(callID: "", number: "", displayName: "Phone",
            phase: .standby, startedAt: Date(), agentPhoneNumber: agent.phoneNumber,
            agents: [agent], agentSIMSignals: rows)
        for numbers in [false, true] {
            for signals in [false, true] {
                let published = source.applyingSIMVisibility(showNumbers: numbers, showSignals: signals)
                let payload = try JSONEncoder().encode(published)
                let decoded = try JSONDecoder().decode(AirSIMCallActivityAttributes.ContentState.self, from: payload)
                let display = decoded.liveActivityDisplayState(isStale: false)
                    .resolvingSIMVisibility(fallbackNumbers: !numbers, fallbackSignals: !signals)
                XCTAssertEqual(display.agentPhoneNumber, numbers ? agent.phoneNumber : nil)
                XCTAssertEqual(display.agents?.first?.simSignals?.map(\.phoneNumber), rows.map { numbers ? $0.phoneNumber : nil })
                XCTAssertEqual(display.agentSIMSignals?.map(\.signal), rows.map { signals ? $0.signal : nil })
                if !numbers {
                    XCTAssertFalse(String(decoding: payload, as: UTF8.self).contains("1380000000"),
                                   "Hidden numbers must be removed before ActivityKit receives the payload")
                }
            }
        }
        XCTAssertNil(source.simNumbersVisible)
        XCTAssertNil(source.resolvingSIMVisibility(fallbackNumbers: false, fallbackSignals: true).agentPhoneNumber)
        XCTAssertEqual(source.resolvingSIMVisibility(fallbackNumbers: true, fallbackSignals: true).agentPhoneNumber,
                       "•••• 0000", "Legacy activities default to privacy mode")
        var callState = source.applyingSIMVisibility(showNumbers: true, showSignals: false)
        // A legacy call activity is converted to standby without dropping its display preferences.
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(callState)) as? [String: Any])
        json["phase"] = "active"
        callState = try JSONDecoder().decode(AirSIMCallActivityAttributes.ContentState.self,
            from: JSONSerialization.data(withJSONObject: json))
        let standby = callState.liveActivityDisplayState(isStale: true)
            .resolvingSIMVisibility(fallbackNumbers: false, fallbackSignals: true)
        XCTAssertEqual(standby.phase, .standby)
        XCTAssertEqual(standby.agentPhoneNumber, agent.phoneNumber)
        XCTAssertEqual(standby.simSignalsVisible, false)
        XCTAssertTrue(standby.agentSIMSignals?.allSatisfy { $0.signal == nil } == true)
    }

    func testLockScreenRetainsLastSampleButRejectsInvalidFutureAndHiddenSignals() throws {
        let now = Date(), sample = AndroidSIMSignal(level: 3, observedAtMS: now.timeIntervalSince1970 * 1000)
        let later = now.addingTimeInterval(3600)
        XCTAssertNil(sample.freshLevel(at: later))
        XCTAssertEqual(sample.lastKnownLevel(at: later), 3)
        XCTAssertNil(sample.lastKnownLevel(at: now.addingTimeInterval(-61)))
        XCTAssertNil(AndroidSIMSignal(level: 5, observedAtMS: now.timeIntervalSince1970 * 1000).lastKnownLevel(at: later))
        let state = AirSIMCallActivityAttributes.ContentState(callID: "", number: "", displayName: "MU300",
            phase: .standby, startedAt: now, transport: .vowlan, signalDBM: -85, signalObservedAt: now,
            agentSIMSignals: [.init(id: 0, title: "SIM 1", signal: sample, phoneNumber: "13800000000")], signalAgentCount: 1)
        let display = state.liveActivityDisplayState(isStale: true, at: later)
        XCTAssertNil(display.freshSignalDBM(at: later))
        XCTAssertEqual(display.lastKnownSignalDBM(at: later), -85)
        XCTAssertEqual(display.agentSIMSignals?.first?.signal?.lastKnownLevel(at: later), 3)
        let hidden = display.applyingSIMVisibility(showNumbers: true, showSignals: false)
        XCTAssertNil(hidden.signalDBM)
        XCTAssertNil(hidden.agentSIMSignals?.first?.signal)
        XCTAssertEqual(hidden.signalAgentCount, 0)
        XCTAssertEqual(hidden.agentSIMSignals?.first?.phoneNumber, "13800000000")
        XCTAssertNil(display.applyingSIMVisibility(showNumbers: false, showSignals: true).agentSIMSignals?.first?.phoneNumber)
    }

    func testAllOnlineDevicesHaveSignalsAcrossPagesWithinActivityBudget() throws {
        let agents = (0..<13).map { index in
            AndroidAgentPresentation(id: "phone-00000000-0000-0000-0000-00000000000\(index)",
                deviceName: "Samsung SM-F766U \(index)", phoneNumber: "13800000000",
                agentKind: "android", cloudOnline: index > 0, vowlanOnline: index == 2,
                bluetoothOnline: index == 3, isCurrent: index == 12)
        }
        let ordered = LiveActivityAgentOrder.onlineFirst(agents)
        let signals = Dictionary(uniqueKeysWithValues: agents.map { agent in
            (agent.id, (0..<2).map { SIMSignalSummary(id: $0, title: "SIM \($0 + 1)",
                signal: .init(level: $0 + 2, observedAtMS: Date().addingTimeInterval(-900).timeIntervalSince1970 * 1000),
                phoneNumber: "+861380000000\($0)", carrierName: $0 == 0 ? "中国移动" : "中国联通") })
        })
        for showNumbers in [false, true] {
            let size = showNumbers ? 4 : 6
            var seen = Set<String>()
            for page in 0..<LiveActivityAgentPaging.pageCount(for: ordered.count, pageSize: size) {
                let snapshot = LiveActivityAgentSnapshot(agent: agents.last, pairedAgentCount: agents.count,
                    agents: ordered, page: page, signals: signals, showNumbers: showNumbers)
                XCTAssertEqual(snapshot.signalAgentCount, 12)
                XCTAssertEqual(snapshot.pageSize, size)
                let state = LiveActivityStateBuilder.make(call: nil, callerName: nil, moduleOnline: true,
                    radio: nil, agent: snapshot, idleStartedAt: Date())
                    .applyingSIMVisibility(showNumbers: showNumbers, showSignals: true, privacyMode: true)
                let data = try JSONEncoder().encode(state)
                XCTAssertLessThan(data.count + 100, 4096, "Leave room for static attributes")
                let decoded = try JSONDecoder().decode(AirSIMCallActivityAttributes.ContentState.self, from: data)
                XCTAssertEqual(decoded.agentPageSize, size)
                for row in decoded.agents ?? [] {
                    seen.insert(row.id)
                    XCTAssertEqual(row.simSignals?.map { $0.signal?.level }, [2, 3])
                    XCTAssertEqual(row.simSignals?.compactMap(\.phoneNumber).count, showNumbers ? 2 : 0)
                }
            }
            XCTAssertEqual(seen, Set(agents.map(\.id)))
        }
    }

    func testIslandDoesNotResurrectWidgetNumbersWithoutCurrentSIMData() {
        let cached = [SIMSignalSummary(id: 0, title: "SIM 1", signal: nil, phoneNumber: "13800000000")]
        XCTAssertTrue(SIMSignalSummary.displayRows(live: nil, cached: cached, allowCached: false).isEmpty)
        XCTAssertTrue(SIMSignalSummary.displayRows(live: [], cached: cached, allowCached: false).isEmpty)
        let newSIM = [SIMSignalSummary(id: 0, title: "SIM 1", signal: nil, phoneNumber: nil)]
        XCTAssertNil(SIMSignalSummary.displayRows(live: newSIM, cached: cached, allowCached: false).first?.phoneNumber)
        XCTAssertEqual(SIMSignalSummary.displayRows(live: cached, cached: nil, allowCached: false), cached,
                       "Missing signal does not hide a number supplied by the current SIM")
    }

    @MainActor
    func testRenderDenseIslandGridWithinHeightBudget() throws {
        for numbers in [false, true] {
            let size = numbers ? 4 : 6
            let agents = (0..<size).map { index in
                AirSIMCallActivityAttributes.ContentState.AgentSummary(id: "phone-\(index)",
                    name: ["BLUEFOX NX1", "OnePlus LE2120", "Samsung SM-F766U", "AirSIM MU300"][index % 4],
                    phoneNumber: nil, agentKind: nil, vowlanOnline: index % 3 == 0,
                    bluetoothOnline: index % 3 == 1, cloudOnline: index % 3 == 2, isCurrent: index == 0,
                    simSignals: (0..<2).map { slot in .init(id: slot, title: "SIM \(slot + 1)",
                        signal: .init(level: (index + slot) % 5, observedAtMS: Date().timeIntervalSince1970 * 1000),
                        phoneNumber: numbers ? "•••• 000\(slot)" : nil,
                        carrierName: slot == 0 ? "中国移动" : "中国联通") })
            }
            for width in [CGFloat(320), CGFloat(370)] {
                let view = AirSIMAgentGrid(agents: agents, pageSize: size)
                    .padding(8).frame(width: width).background(Color.black)
                    .environment(\.colorScheme, .dark)
                let renderer = ImageRenderer(content: view); renderer.scale = 3
                let image = try XCTUnwrap(renderer.uiImage)
                XCTAssertGreaterThan(image.size.width, 0)
                XCTAssertGreaterThan(image.size.height, 0)
                XCTAssertLessThanOrEqual(image.size.height, 132, "Leave height for island header and system margins")
                // Assert layout independently of the test host's PNG encoder.
                // Visual previews are exported by the standalone ImageRenderer harness.
                XCTAssertEqual(image.size.width, width, accuracy: 0.1)
            }
        }
    }

    func testUnavailableTransportRetainsAllNumbersButConfirmedRemovalClearsThem() throws {
        let cached = (0..<8).map { index in
            SIMSignalSummary(id:index,title:"SIM \(index+1)",signal:.init(level:4,observedAtMS:1795150000000),phoneNumber:"1380000000\(index)")
        }
        let offline = SIMSignalSummary.displayRows(live:nil,cached:cached)
        XCTAssertEqual(offline.map(\.phoneNumber),cached.map(\.phoneNumber))
        XCTAssertEqual(offline.map(\.title),cached.map(\.title))
        XCTAssertTrue(offline.allSatisfy { $0.signal == nil })
        XCTAssertTrue(SIMSignalSummary.displayRows(live:[],cached:cached).isEmpty)
        XCTAssertEqual(try JSONDecoder().decode([SIMSignalSummary].self,from:JSONEncoder().encode(offline)),offline)
    }

    func testDualSIMMappingAndLegacyDecode() throws {
        let json = #"[{"id":"b","label":"secondary","slot_index":1,"signal":{"level":1,"observed_at_ms":1795150000000}},{"id":"a","label":"primary","slot_index":0,"signal":{"level":4,"observed_at_ms":1795150000000}}]"#
        let slots = try JSONDecoder().decode([AndroidSIMSlot].self, from: Data(json.utf8))
        let summaries = AndroidSIMSlot.signalSummaries(slots)
        XCTAssertEqual(summaries.map(\.title), ["SIM 1", "SIM 2"])
        XCTAssertEqual(summaries.map { $0.signal?.level }, [4, 1])
        XCTAssertEqual(AndroidSIMSlot.signalSummaries(slots + slots).count, 2)
        XCTAssertTrue(AndroidSIMSlot.signalSummaries([]).isEmpty)
        let old = try JSONDecoder().decode(AndroidSIMSlot.self, from: Data(#"{"id":"old","label":"SIM"}"#.utf8))
        XCTAssertNil(old.signal)
        XCTAssertNil(AndroidSIMSlot.signalSummaries([old]).first?.signal)
    }

    func testSIMNumbersTravelWithTheirOwnSignalAndLegacySnapshotsStillDecode() throws {
        let slots = try JSONDecoder().decode([AndroidSIMSlot].self, from: Data(#"[{"id":"second","label":"SIM","slot_index":1,"number":"13900000002","signal":{"level":1,"observed_at_ms":1795150000000}},{"id":"first","label":"SIM","slot_index":0,"number":"13800000001","signal":{"level":4,"observed_at_ms":1795150000000}}]"#.utf8))
        let summaries = AndroidSIMSlot.signalSummaries(slots)
        XCTAssertEqual(summaries.map(\.phoneNumber), ["13800000001", "13900000002"])
        XCTAssertEqual(summaries.map { $0.signal?.level }, [4, 1])
        XCTAssertEqual(try JSONDecoder().decode([SIMSignalSummary].self,
            from: JSONEncoder().encode(summaries)), summaries)
        let old = try JSONDecoder().decode(SIMSignalSummary.self, from: Data(#"{"id":0,"title":"SIM 1"}"#.utf8))
        XCTAssertNil(old.phoneNumber)
        let agent = AirSIMCallActivityAttributes.ContentState.AgentSummary(id:"a",name:"Phone",phoneNumber:nil,agentKind:nil,
            vowlanOnline:true,bluetoothOnline:false,cloudOnline:false,isCurrent:true,simSignals:summaries)
        let state = AirSIMCallActivityAttributes.ContentState(callID:"",number:"",displayName:"Phone",phase:.standby,
            startedAt:Date(),transport:.vowlan,agents:[agent])
        let stale = state.liveActivityDisplayState(isStale:true)
        XCTAssertEqual(stale.agents?.first?.simSignals?.map(\.phoneNumber), ["13800000001", "13900000002"])
        XCTAssertEqual(stale.agents?.first?.simSignals?.map { $0.signal?.level }, [4, 1])
    }

    func testUnknownIsDistinctFromZeroAndMalformedSignalDoesNotHideSIM() throws {
        let now = Date(timeIntervalSince1970: 1795150000)
        XCTAssertEqual(AndroidSIMSignal(level: 0, observedAtMS: 1795150000000).freshLevel(at: now), 0)
        for level in [-1, 5] {
            XCTAssertNil(AndroidSIMSignal(level: level, observedAtMS: 1795150000000).freshLevel(at: now))
        }
        let slot = try JSONDecoder().decode(AndroidSIMSlot.self, from: Data(#"{"id":"a","label":"SIM","signal":{"level":"bad","observed_at_ms":0}}"#.utf8))
        XCTAssertEqual(slot.id, "a")
        XCTAssertNil(slot.signal?.freshLevel(at: now))
    }

    func testSignalExpiresAndRejectsFutureSample() {
        let now = Date(timeIntervalSince1970: 1795150000)
        let signal = AndroidSIMSignal(level: 3, observedAtMS: 1795150000000)
        XCTAssertEqual(signal.freshLevel(at: now.addingTimeInterval(299)), 3)
        XCTAssertNil(signal.freshLevel(at: now.addingTimeInterval(300)))
        XCTAssertNil(signal.freshLevel(at: now.addingTimeInterval(-61)))
    }

    func testWidgetRoundTripExpiryAndOldSnapshot() throws {
        let now = Date(timeIntervalSince1970: 1795150000)
        var snapshot = AirSIMWidgetSnapshot.preview(at: now)
        snapshot.devices[0].simSignals = [
            .init(id:0,title:"SIM 1",signal:.init(level:4,observedAtMS:1795150000000)),
            .init(id:1,title:"SIM 2",signal:.init(level:1,observedAtMS:1795149990000))]
        XCTAssertEqual(try JSONDecoder().decode(AirSIMWidgetSnapshot.self, from: JSONEncoder().encode(snapshot)), snapshot)
        XCTAssertTrue(snapshot.expirationDates(after: now).contains(now.addingTimeInterval(290)))
        let old = try JSONDecoder().decode(AirSIMWidgetSnapshot.Device.self, from: Data(#"{"id":"old","name":"old","transport":"VoBLE","recentlyReachable":true}"#.utf8))
        XCTAssertNil(old.simSignals)
    }

    func testLiveActivityStaleRetainsLastSignalWithoutMarkingDeviceOffline() throws {
        let agent = AirSIMCallActivityAttributes.ContentState.AgentSummary(id:"a",name:"Phone",phoneNumber:nil,agentKind:nil,
            vowlanOnline:false,bluetoothOnline:true,cloudOnline:false,isCurrent:true,
            simSignals:[.init(id:0,title:"SIM 1",signal:.init(level:2,observedAtMS:1795150000000))])
        let state = AirSIMCallActivityAttributes.ContentState(callID:"",number:"",displayName:"Phone",phase:.standby,
            startedAt:Date(),transport:.bluetooth,agents:[agent])
        XCTAssertEqual(state.simSignalExpirationDate?.timeIntervalSince1970, 1795150300)
        let stale = state.liveActivityDisplayState(isStale: true,
            at: Date(timeIntervalSince1970: 1795150300))
        XCTAssertEqual(stale.phase, .standby)
        XCTAssertEqual(stale.agents?.first?.bluetoothOnline, true)
        XCTAssertEqual(stale.agents?.first?.simSignals?.first?.signal?.lastKnownLevel(at: Date(timeIntervalSince1970: 1795150600)), 2)
        XCTAssertEqual(state.liveActivityDisplayState(isStale:false), state)
        XCTAssertEqual(try JSONDecoder().decode(AirSIMCallActivityAttributes.ContentState.self,
            from: JSONEncoder().encode(state)), state)
    }
}

final class VoWLANLANFirstIntegrationTests: XCTestCase {
    private func endpoint(_ host: String, tls: Bool = false) throws -> VoWLANEndpoint {
        try .init(host: host, controlPort: 7592, pcmPort: 7593, usesTLS: tls)
    }
    private func agent(_ endpoint: VoWLANEndpoint, id: String = "peer") -> VoWLANDiscoveredAgent {
        .init(id: id, endpoint: endpoint, deviceName: id, manufacturer: nil, model: nil,
              phoneNumber: nil, agentKind: nil)
    }
    private var vpn: VoWLANManualRoute {
        .init(agentID: "peer", host: "100.64.1.2", controlPort: 7592, pcmPort: 7593)
    }
    private func pairing(_ endpoints: [VoWLANEndpoint], id: String = "peer") -> VoWLANPairingRecord {
        .init(id: "pair-\(id)", agentID: id, deviceName: id, createdAt: Date(), lastSeenAt: Date(),
              endpoints: endpoints.map { .init($0) })
    }
    private func saved(_ history: [VoWLANPairingRecord], manual: [VoWLANManualRoute] = []) -> [VoWLANManualRoute] {
        VoWLANRouteCandidates.savedRoutes(manual: manual, pairings: history,
            permitsAgent: { _ in true }, permitsEndpoint: { _, _ in true })
    }

    func testColdRestoreUsesTailnetOutsideLANInEitherPairingOrder() throws {
        let lan = try endpoint("192.168.31.20"), tailnet = try XCTUnwrap(vpn.endpoint)
        for history in [[lan, tailnet], [tailnet, lan]] {
            let routes = saved([pairing(history)])
            XCTAssertEqual(Set(routes.compactMap(\.endpoint)), [lan, tailnet])
            let away = VoWLANRouteCandidates.merge(discovered: [], manual: routes,
                live: [], preferred: nil, canProbeLAN: { _ in false })
            XCTAssertEqual(away.first?.endpoint, tailnet)
            let home = VoWLANRouteCandidates.merge(discovered: [], manual: routes,
                live: [], preferred: nil, canProbeLAN: { $0 == lan })
            XCTAssertEqual(home.first?.endpoint, lan)
        }
    }

    func testLegacyManualLANDoesNotHideTailnetInPairingHistory() throws {
        let lan = try endpoint("192.168.31.20"), tailnet = try XCTUnwrap(vpn.endpoint)
        let manualLAN = VoWLANManualRoute(agentID: "peer", host: lan.host,
            controlPort: lan.controlPort, pcmPort: lan.pcmPort)
        let routes = saved([pairing([tailnet, lan])], manual: [manualLAN])
        XCTAssertEqual(routes.count, 2)
        XCTAssertEqual(VoWLANRouteCandidates.merge(discovered: [], manual: routes,
            live: [], preferred: nil, canProbeLAN: { _ in false }).first?.endpoint, tailnet)
    }

    func testSameSubnetCollisionFallsBackToSavedTailnetAndStaysThere() throws {
        let lan = try endpoint("192.168.31.20"), tailnet = try XCTUnwrap(vpn.endpoint)
        let routes = saved([pairing([tailnet, lan])])
        let initial = VoWLANRouteCandidates.merge(discovered: [agent(lan)], manual: routes,
            live: [], preferred: nil, canProbeLAN: { $0 == lan })
        XCTAssertEqual(initial.first?.endpoint, lan)
        let fallback = try XCTUnwrap(VoWLANRouteCandidates.alternateManualRoute(
            routes, agentID: "peer", failed: lan, attempted: [lan])?.endpoint)
        XCTAssertEqual(fallback, tailnet)
        let switched = VoWLANRouteCandidates.merge(discovered: [agent(lan)], manual: routes,
            live: initial, preferred: fallback, canProbeLAN: { _ in false })
        XCTAssertEqual(switched.first?.endpoint, tailnet)
        XCTAssertEqual(VoWLANRouteCandidates.merge(discovered: [agent(lan)], manual: routes,
            live: switched, preferred: fallback, canProbeLAN: { _ in true }).first?.endpoint, tailnet)
        XCTAssertNil(VoWLANRouteCandidates.alternateManualRoute(routes, agentID: "peer",
            failed: fallback, attempted: [lan, tailnet]))
    }

    func testSavedRecoveryHonorsDeletionAndForgottenDevices() throws {
        let lan = try endpoint("192.168.31.20"), tailnet = try XCTUnwrap(vpn.endpoint)
        let routes = VoWLANRouteCandidates.savedRoutes(manual: [vpn],
            pairings: [pairing([lan, tailnet]), pairing([tailnet], id: "forgotten")],
            permitsAgent: { $0 != "forgotten" }, permitsEndpoint: { _, endpoint in endpoint != tailnet })
        XCTAssertEqual(routes.map(\.agentID), ["peer"])
        XCTAssertEqual(routes.compactMap(\.endpoint), [lan])
        XCTAssertNil(VoWLANRouteCandidates.alternateManualRoute(routes, agentID: "peer", failed: lan))
    }

    func testHistoricalTLSCannotRestoreDisabledRemoteConfiguration() throws {
        let tls = try endpoint("gateway.example.com", tls: true)
        let privateVPN = try endpoint("10.88.0.2")
        XCTAssertEqual(saved([pairing([tls, privateVPN])]).compactMap(\.endpoint), [privateVPN])
        let remote = VoWLANManualRoute(agentID: "peer", host: tls.host,
            controlPort: tls.controlPort, pcmPort: tls.pcmPort, tls: true)
        XCTAssertEqual(saved([pairing([tls, privateVPN])], manual: [remote]).count, 2)
    }

    func testFailedLANIsNotReintroducedBeforeOverlayDuringRecovery() throws {
        let lan = try endpoint("192.168.31.20"), tailnet = try XCTUnwrap(vpn.endpoint)
        let routes = saved([pairing([tailnet, lan])])
        let candidates = VoWLANRouteCandidates.merge(discovered: [agent(lan)], manual: routes,
            live: [agent(lan)], preferred: nil, canProbeLAN: { _ in false })
        XCTAssertEqual(candidates.first?.endpoint, tailnet)
        XCTAssertEqual(VoWLANRouteCandidates.orderedRoutes(routes, canProbeLAN: { _ in false }).first?.endpoint, tailnet)
    }

    func testSavedRouteFallbackNeverBorrowsAnotherDevice() throws {
        let lan = try endpoint("192.168.31.20"), otherTailnet = try endpoint("100.100.1.7")
        let routes = saved([pairing([lan]), pairing([otherTailnet], id: "other")])
        XCTAssertNil(VoWLANRouteCandidates.alternateManualRoute(routes, agentID: "peer", failed: lan))
        XCTAssertNil(VoWLANRouteCandidates.alternateManualRoute(routes, agentID: nil, failed: lan))
    }

    func testCallLockedHistoricalEndpointRemainsPinned() throws {
        let lan = try endpoint("192.168.31.20"), tailnet = try XCTUnwrap(vpn.endpoint)
        let routes = saved([pairing([tailnet, lan])])
        XCTAssertEqual(VoWLANRouteCandidates.merge(discovered: [], manual: routes,
            live: [agent(lan)], preferred: lan, canProbeLAN: { _ in false }).first?.endpoint, lan)
    }

    func testSameSubnetBonjourFirstAndTailnetFallback() throws {
        let lan = try endpoint("192.168.31.20")
        XCTAssertEqual(VoWLANRouteCandidates.merge(discovered: [agent(lan)], manual: [vpn],
            live: [], preferred: nil, canProbeLAN: { $0 == lan }).first?.endpoint, lan)
        XCTAssertEqual(VoWLANRouteCandidates.merge(discovered: [agent(lan)], manual: [vpn],
            live: [], preferred: nil, canProbeLAN: { _ in false }).first?.endpoint, vpn.endpoint)
    }
    func testCachedLANReplacesOffSubnetOrFailedBonjour() throws {
        let stale = try endpoint("192.168.2.20"), cached = try endpoint("192.168.31.20")
        let history = VoWLANRouteCandidates.cachedLANAgents(pairings: [pairing([cached])],
            manual: [vpn], canProbeLAN: { $0 == cached })
        XCTAssertEqual(VoWLANRouteCandidates.merge(discovered: [agent(stale)] + history,
            manual: [vpn], live: [], preferred: nil, canProbeLAN: { $0 == cached }).first?.endpoint, cached)
    }
    func testFreshSameSubnetBonjourWinsOverCachedLAN() throws {
        let fresh = try endpoint("192.168.31.21"), cached = try endpoint("192.168.31.20")
        XCTAssertEqual(VoWLANRouteCandidates.merge(discovered: [agent(fresh), agent(cached)],
            manual: [vpn], live: [], preferred: nil, canProbeLAN: { _ in true }).first?.endpoint, fresh)
    }
    func testVerifiedOrCallLockedCachedLANSurvivesNewBonjour() throws {
        let current = try endpoint("192.168.31.20"), next = try endpoint("192.168.31.21")
        for eligible in [true, false] {
            XCTAssertEqual(VoWLANRouteCandidates.merge(discovered: [agent(next)], manual: [vpn],
                live: [agent(current)], preferred: current, canProbeLAN: { _ in eligible }).first?.endpoint, current)
        }
    }
    func testVerifiedTailnetAndTLSPreserveRoute() throws {
        let lan = try endpoint("192.168.31.20")
        let tls = VoWLANManualRoute(agentID: "peer", host: "gateway.example.com", controlPort: 443, pcmPort: 443, tls: true)
        for route in [vpn, tls] {
            let current = try XCTUnwrap(route.endpoint)
            XCTAssertEqual(VoWLANRouteCandidates.merge(discovered: [agent(lan)], manual: [vpn, tls],
                live: [agent(current)], preferred: current, canProbeLAN: { _ in true }).first?.endpoint, current)
        }
    }
    func testCachedLANUsesNewestEligibleAddressAndExcludesTLS() throws {
        let older = try endpoint("192.168.31.20"), latest = try endpoint("192.168.31.21")
        let tls = try endpoint("gateway.example.com", tls: true)
        let saved = pairing([older, latest, try XCTUnwrap(vpn.endpoint), tls])
        XCTAssertEqual(VoWLANRouteCandidates.cachedLANAgents(pairings: [saved], manual: [vpn],
            canProbeLAN: { _ in true }).first?.endpoint, latest)
        XCTAssertEqual(VoWLANRouteCandidates.cachedLANAgents(pairings: [saved], manual: [vpn],
            canProbeLAN: { $0 == older }).first?.endpoint, older)
        XCTAssertTrue(VoWLANRouteCandidates.cachedLANAgents(pairings: [saved], manual: [vpn],
            canProbeLAN: { _ in false }).isEmpty)
    }
    func testHistoryCannotCrossAgentOrRestoreUnpermittedPeer() throws {
        let lan = try endpoint("192.168.31.20")
        XCTAssertTrue(VoWLANRouteCandidates.cachedLANAgents(pairings: [pairing([lan], id: "other")],
            manual: [vpn], canProbeLAN: { _ in true }).isEmpty)
        XCTAssertTrue(VoWLANRouteCandidates.cachedLANAgents(pairings: [pairing([lan])],
            manual: [], canProbeLAN: { _ in true }).isEmpty)
        XCTAssertTrue(VoWLANRouteCandidates.merge(discovered: [], manual: [], live: [agent(lan)],
            preferred: lan, canProbeLAN: { _ in true }).isEmpty)
    }
    func testLANFailureFallsBackOnlyToSameAgentAndNoLoop() throws {
        let lan = try endpoint("192.168.31.20")
        let other = VoWLANManualRoute(agentID: "other", host: "100.64.1.3", controlPort: 7592, pcmPort: 7593)
        XCTAssertEqual(VoWLANRouteCandidates.alternateManualRoute([other, vpn], agentID: "peer", failed: lan), vpn)
        XCTAssertNil(VoWLANRouteCandidates.alternateManualRoute([other, vpn], agentID: "peer", failed: lan,
            attempted: [try XCTUnwrap(vpn.endpoint)]))
    }

    private var dualNetworkTXT: [String: String] {
        ["v": "1", "agent_id": "peer", "device_name": "Redmi",
         "host": "192.168.204.5", "control_port": "7592", "pcm_port": "7593",
         "lan_host": "192.168.31.64", "lan_control_port": "40500", "lan_pcm_port": "40501",
         "alt_host": "100.64.1.2", "alt_control_port": "7592", "alt_pcm_port": "7593"]
    }

    func testHotspotAndWiFiSelectCurrentSubnetWithOneIdentityAndIndependentPorts() throws {
        let candidates = VoWLANRouteCandidates.advertisedAgents { dualNetworkTXT[$0] }
        let hotspot = try endpoint("192.168.204.5")
        let wifi = try VoWLANEndpoint(host: "192.168.31.64", controlPort: 40500, pcmPort: 40501)
        XCTAssertEqual(candidates.map(\.endpoint), [hotspot, wifi])
        for selected in [wifi, hotspot] {
            let devices = VoWLANRouteCandidates.merge(discovered: candidates, manual: [vpn],
                live: [], preferred: nil, canProbeLAN: { $0 == selected })
            XCTAssertEqual(devices.map(\.id), ["peer"])
            XCTAssertEqual(devices.first?.endpoint, selected)
            XCTAssertEqual(devices.first?.alternateEndpoint, vpn.endpoint)
            XCTAssertEqual(devices.first?.deviceName, "Redmi")
            XCTAssertNil(devices.first?.phoneNumber)
            let pinned = VoWLANRouteCandidates.merge(discovered: candidates, manual: [vpn],
                live: devices, preferred: selected, canProbeLAN: { $0 != selected })
            XCTAssertEqual(pinned, devices)
        }
    }

    func testDualNetworkFailureRespectsVisitedRoutesExclusionsAndOtherDevices() throws {
        let advertised = VoWLANRouteCandidates.advertisedAgents { dualNetworkTXT[$0] }
        let other = try endpoint("192.168.31.129")
        let hotspot = try endpoint("192.168.204.5")
        let wifi = try VoWLANEndpoint(host: "192.168.31.64", controlPort: 40500, pcmPort: 40501)
        let tailnet = try XCTUnwrap(vpn.endpoint)
        func fallback(_ excluded: Set<VoWLANEndpoint>, _ id: String? = "peer") -> VoWLANDiscoveredAgent? {
            VoWLANRouteCandidates.fallback(agentID: id, advertised: [agent(other, id: "other")] + advertised,
                manual: [], permits: { !excluded.contains($0) }, canProbeLAN: { $0 == wifi || $0 == other })
        }
        XCTAssertEqual(fallback([hotspot])?.endpoint, wifi)
        XCTAssertEqual(fallback([wifi])?.endpoint, tailnet)
        XCTAssertEqual(fallback([wifi, tailnet])?.endpoint, hotspot)
        XCTAssertNil(fallback([hotspot, wifi, tailnet]))
        XCTAssertNil(fallback([], nil))
        XCTAssertNil(fallback([], "missing"))
    }

    func testMalformedOrLegacySecondaryLANDoesNotBreakPrimaryOrOverlay() throws {
        let primary = try endpoint("192.168.204.5")
        for field in ["lan_host", "lan_control_port", "lan_pcm_port", "agent_id"] {
            var txt = dualNetworkTXT
            txt.removeValue(forKey: field)
            let candidates = VoWLANRouteCandidates.advertisedAgents { txt[$0] }
            XCTAssertEqual(candidates.map(\.endpoint), [primary])
            XCTAssertEqual(candidates.first?.alternateEndpoint, vpn.endpoint)
        }
        for invalid in ["127.0.0.1", "8.8.8.8", "100.64.1.3", "192.168.204.5"] {
            var txt = dualNetworkTXT
            txt["lan_host"] = invalid
            XCTAssertEqual(VoWLANRouteCandidates.advertisedAgents { txt[$0] }.map(\.endpoint), [primary])
        }
    }

    func testSharedHotspotAddressRequiresBindingOrVerifiedIdentity() throws {
        let hotspot = try endpoint("192.168.43.1")
        let routes = saved([pairing([hotspot], id: "A"), pairing([hotspot], id: "B")])
        let merged = VoWLANRouteCandidates.merge(discovered: [], manual: routes,
            live: [], preferred: nil, canProbeLAN: { _ in true })
        let ids = Set(merged.filter { $0.endpoint == hotspot }.map(\.id))
        XCTAssertEqual(ids, ["A", "B"])
        func owner(_ bound: String?, _ verified: String? = nil) -> String? {
            VoWLANRouteCandidates.ownerID(candidates: ids, bound: bound, verified: verified)
        }
        XCTAssertEqual(owner("B"), "B")
        XCTAssertEqual(owner(nil, "A"), "A")
        XCTAssertEqual(owner("B", "B"), "B")
        XCTAssertNil(owner("A", "B"))
        XCTAssertNil(owner("missing"))
        XCTAssertNil(owner(nil, "missing"))
        XCTAssertNil(owner(nil))
        XCTAssertEqual(VoWLANRouteCandidates.ownerID(candidates: ["A"], bound: nil, verified: nil), "A")
        XCTAssertNil(VoWLANRouteCandidates.ownerID(candidates: [], bound: "A", verified: nil))
    }

    #if os(iOS)
    @MainActor
    func testManualPairingSavesWithoutStartingDiscoveryInCloudOrBluetooth() async throws {
        let id = "manual-saved-" + UUID().uuidString
        let route = VoWLANManualRoute(agentID: id, host: "192.168.43.1", controlPort: 7592, pcmPort: 7593)
        let controller = VoWLANController()
        let previousMode = UserDefaults.standard.string(forKey: ConnectionModePreference.key)
        let previousBinding = AndroidAgentBindingPreference.selected()
        defer {
            controller.stopBrowsing()
            VoWLANManualRouteStore.remove(agentID: id)
            AndroidAgentBindingPreference.set(previousBinding)
            UserDefaults.standard.set(previousMode, forKey: ConnectionModePreference.key)
        }
        for mode in [AirSIMConnectionMode.cloud, .bluetooth] {
            UserDefaults.standard.set(mode.rawValue, forKey: ConnectionModePreference.key)
            try await controller.installManualRoute(route)
            XCTAssertEqual(VoWLANManualRouteStore.selected(), route)
            XCTAssertTrue(controller.discoveredAgents.isEmpty)
            XCTAssertNil(controller.availability.endpoint)
        }
    }
    #endif
}

final class CloudMediaBindingTests: XCTestCase {
    private func answer() -> CloudCallControlEnvelope {
        CloudCallControlEnvelope(action: "answer", callID: "test", callUUID: UUID().uuidString,
                                 generation: 1, commandID: UUID().uuidString, traceID: "test",
                                 audioBufferVersion: 1, audioBufferMode: "stable", audioBufferMilliseconds: 240)
    }

    @MainActor
    func testActiveBeforePingStillBindsNewSocketExactlyOnce() async {
        let command = answer()
        let binding = CloudCallMediaBinding(answer: command)
        binding.beginSocket()
        binding.acknowledged = true
        XCTAssertEqual(binding.takeAnswer(for: .socketReady), command)
        XCTAssertNil(binding.takeAnswer(for: .socketReady))
        XCTAssertNil(binding.takeAnswer(for: .retry))
        binding.beginSocket()
        XCTAssertEqual(binding.takeAnswer(for: .socketReady), command)
        XCTAssertEqual(binding.takeAnswer(for: .retry), command)
        binding.acknowledged = true
        XCTAssertNil(binding.takeAnswer(for: .retry))
    }

    @MainActor
    func testAgentReconnectReplaysOriginalCommandWithoutReopeningAbandonedCall() async {
        let command = answer()
        let binding = CloudCallMediaBinding(answer: command)
        binding.beginSocket()
        XCTAssertEqual(binding.takeAnswer(for: .agentReady), command)
        XCTAssertNil(binding.takeAnswer(for: .socketReady))
        binding.acknowledged = true
        XCTAssertEqual(binding.takeAnswer(for: .agentReady), command)
        XCTAssertNil(binding.takeAnswer(for: .retry))
        binding.abandoned = true
        binding.beginSocket()
        XCTAssertNil(binding.takeAnswer(for: .agentReady))
        XCTAssertNil(binding.takeAnswer(for: .socketReady))
        XCTAssertNil(binding.takeAnswer(for: .retry))
    }

    @MainActor
    func testMutedDuringCallKitRouteSelectionIsHonoredOnFirstSocket() async {
        let binding = CloudCallMediaBinding(answer: answer(), initiallyMuted: true)
        binding.beginSocket()
        XCTAssertTrue(binding.isMuted)
        binding.isMuted = false
        binding.beginSocket()
        XCTAssertFalse(binding.isMuted)
    }

    @MainActor
    func testLocalRecordingSurvivesCloudSocketChangeButDoesNotFollowAnotherCall() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = CallRecordingStore(directory: directory)
        let call = CloudCallMediaBinding(answer: answer())
        let other = CloudCallMediaBinding(answer: answer())
        let saved = expectation(description: "Final WAV published")
        let id = try store.start(tap: call.recordingTap, number: nil) { result in
            if case .failure(let error) = result { XCTFail("Recording failed: \(error)") }
            saved.fulfill()
        }
        let frame = Data(repeating: 0x10, count: 320)
        let start = ProcessInfo.processInfo.systemUptime
        call.recordingTap.append(frame, side: .downlink, at: start)
        call.beginSocket()
        other.recordingTap.append(frame, side: .downlink, at: start + 1)
        call.recordingTap.append(frame, side: .uplink, at: start + 0.04)
        call.recordingTap.finish()
        await fulfillment(of: [saved], timeout: 5)

        let item = try XCTUnwrap(store.recordings.first)
        XCTAssertEqual(item.id, id)
        let player = try AVAudioPlayer(contentsOf: item.url)
        XCTAssertEqual(player.duration, 0.04, accuracy: 0.01)
        XCTAssertEqual(player.duration, item.duration, accuracy: 0.001)
        XCTAssertEqual(CallRecordingStore(directory: directory).recordings.map(\.id), [id])
        let failures = await store.delete(ids: [item.id])
        XCTAssertTrue(failures.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: item.url.path))
    }

    @MainActor
    func testMutedCallStaysSilentAcrossReconnectButNextCallSendsAudio() async {
        let first = CloudCallMediaBinding(answer: answer())
        first.isMuted = true
        first.beginSocket()
        let samples = Array(repeating: Float(0.25), count: 960)
        var encoder = CloudPCMResampler()
        let silent = encoder.encode(samples: samples, sampleRate: 48_000, muted: first.isMuted)
        XCTAssertEqual(silent, Data(repeating: 0, count: 320))
        let next = CloudCallMediaBinding(answer: answer())
        encoder = CloudPCMResampler()
        let frame = encoder.encode(samples: samples, sampleRate: 48_000, muted: next.isMuted)
        XCTAssertEqual(frame.count, 320)
        XCTAssertTrue(frame.contains { $0 != 0 })
        XCTAssertTrue(first.isMuted)
    }

    func testSilentFramesAreDifferentFromMissingFrames() {
        var window = CloudUplinkWindow()
        XCTAssertEqual(window.frames, 0)
        window.record(peak: 0)
        XCTAssertEqual(window.frames, 1)
        XCTAssertEqual(window.nonzeroFrames, 0)
        window.record(peak: 32768)
        window.record(peak: 8)
        XCTAssertEqual(window.nonzeroFrames, 2)
        XCTAssertEqual(window.peak, 32768)
    }
}

final class CloudDuplexRecoveryTests: XCTestCase {
    func testUplinkAcceptsEqualTimestampsAndRejectsOldFramesAfterRestart() {
        let start = Date(timeIntervalSince1970: 10)
        let restart = start.addingTimeInterval(1)
        var health = CloudMediaHealthTracker(startedAt: start)
        health.recordUplink(bytes: 320, peak: 1, at: start)
        health.recordUplink(bytes: 320, peak: 2, at: start)
        health.recordUplink(bytes: 320, peak: 3, at: start.addingTimeInterval(0.5))
        health.recordUplink(bytes: 320, peak: 99, at: start)
        XCTAssertEqual(health.snapshot.uplinkFrames, 3)
        XCTAssertEqual(health.snapshot.uplinkPeak, 3)
        health.beginUplinkWindow(at: restart)
        health.recordUplink(bytes: 320, peak: 99, at: restart.addingTimeInterval(-0.001))
        XCTAssertNil(health.snapshot.lastUplinkAt)
        health.recordUplink(bytes: 320, peak: 4, at: restart)
        XCTAssertEqual(health.snapshot.lastUplinkAt, restart)
        XCTAssertEqual(health.snapshot.uplinkFrames, 4)
        XCTAssertEqual(health.snapshot.uplinkPeak, 4)
    }

    func testExhaustedUplinkCannotBeClearedByDownlinkOldOrMutedSends() {
        let start = Date(timeIntervalSince1970: 10)
        var health = CloudMediaHealthTracker(startedAt: start)
        let failure = start.addingTimeInterval(5)
        XCTAssertNotEqual(health.presentation(.connected), .connected)
        XCTAssertTrue(health.markUplinkFailed(at: failure))
        XCTAssertFalse(health.markUplinkFailed(at: failure.addingTimeInterval(0.5)))
        health.recordDownlink(bytes: 320, peak: 99, at: failure, jitterBufferFrames: 5)
        health.recordUplink(bytes: 320, peak: 99, at: start)
        guard case .failed = health.presentation(.connected) else { return XCTFail("RX hid TX failure") }
        health.beginDuplexWindow(at: failure.addingTimeInterval(1))
        health.recordUplink(bytes: 320, peak: 99, at: failure.addingTimeInterval(0.8))
        health.recordUplink(bytes: 320, peak: 0, at: failure.addingTimeInterval(2))
        guard case .failed = health.presentation(.connected) else { return XCTFail("stale or silent send") }
        XCTAssertEqual(health.presentation(.idle), .idle)
        health.recordUplink(bytes: 320, peak: 1, at: failure.addingTimeInterval(3))
        XCTAssertEqual(health.presentation(.connected), .connected)
    }

    func testQuietOrSparseUplinkIsAdvisoryAndBasedOnRecentProgress() {
        let start = Date(timeIntervalSince1970: 0)
        for sparse in [false, true] {
            var health = CloudMediaHealthTracker(startedAt: start)
            for i in 0...750 {
                let now = start.addingTimeInterval(Double(i) * 0.020)
                let normal = i < 100 || i >= 500
                health.recordDownlink(bytes: 320, peak: 55, at: now, jitterBufferFrames: 5)
                if normal || !sparse || i.isMultiple(of: 50) {
                    health.recordUplink(bytes: 320, peak: normal || sparse ? 900 : 0, at: now)
                }
                if i.isMultiple(of: 25) {
                    XCTAssertEqual(health.evaluate(at: now), .none)
                    health.updateUplinkQuality(at: now)
                    if i == 450 {
                        XCTAssertEqual(health.uplinkWarning, sparse ? .uplinkSparse : .uplinkSilent)
                        guard case .degraded = health.presentation(.connected) else { return XCTFail("no warning") }
                    }
                }
            }
            XCTAssertNil(health.uplinkWarning)
            XCTAssertEqual(health.presentation(.connected), .connected)
            XCTAssertEqual(health.snapshot.rebuildCount, 0)
        }
    }

    func testIntentionalMuteAndHoldNeverTriggerUplinkRecovery() {
        let start = Date(timeIntervalSince1970: 0)
        var health = CloudMediaHealthTracker(startedAt: start)
        let now = start.addingTimeInterval(20)
        XCTAssertEqual(health.evaluate(at: now, held: true), .none)
        health.recordDownlink(bytes: 320, peak: 10, at: now, jitterBufferFrames: 0)
        XCTAssertEqual(health.evaluate(at: now, muted: true), .none)
        health.recordUplink(bytes: 320, peak: 0, at: now)
        health.updateUplinkQuality(at: now, muted: true)
        XCTAssertNil(health.uplinkWarning)
        health.beginDuplexWindow(at: now)
        XCTAssertEqual(health.evaluate(at: now.addingTimeInterval(1)), .none)
    }

    func testDelayedSendCompletionPacesOrderedAudioWithoutSkippingATimerPeriod() {
        for (delay, limit) in [(5, 4), (21, 1), (21, 4), (61, 4), (501, 4)] {
            var queue = CloudPCMUplinkSendQueue()
            var due = -1, previous = -1000, transmitted = 0, lastFrame = -1
            for ms in 0..<15_000 {
                let now = Double(ms) / 1000
                if ms.isMultiple(of: 20) {
                    var pcm = Data(repeating: 0, count: 320)
                    pcm[0] = UInt8(truncatingIfNeeded: ms / 20)
                    pcm[1] = UInt8(ms / 20 / 256)
                    queue.enqueue(pcm, at: now)
                }
                guard ms.isMultiple(of: 20) || ms == due else { continue }
                if ms == due { queue.complete(at: now) }
                guard let bytes = queue.next(at: now, maximumFrames: limit) else { continue }
                XCTAssertGreaterThanOrEqual(ms - previous, 16)
                XCTAssertLessThanOrEqual(bytes.count, limit * 320)
                XCTAssertNil(queue.next(at: now + 0.02, maximumFrames: limit))
                for i in stride(from: 0, to: bytes.count, by: 320) {
                    let frame = Int(bytes[i]) + 256 * Int(bytes[i+1])
                    XCTAssertGreaterThan(frame, lastFrame)
                    XCTAssertLessThanOrEqual(ms - frame * 20, 250)
                    lastFrame = frame
                    if ms + delay < 15_000 { transmitted += 1 }
                }
                previous = ms
                due = ms + delay
            }
            if delay == 501 {
                XCTAssertGreaterThan(queue.droppedPackets, 0)
                XCTAssertLessThanOrEqual(queue.pendingPackets, 12)
            } else {
                XCTAssertGreaterThanOrEqual(transmitted, limit == 1 ? 700 : 742)
                if limit > 1 { XCTAssertEqual(queue.droppedPackets, 0) }
            }
        }
    }

    func testBundleCapabilityOnlyAcceptedFromThisActiveCall() throws {
        let id = UUID()
        let json = #"{"status":"active","call_id":"a","call_uuid":"\#(id)","generation":7,"uplink_bundle_frames":4,"carrier_state":"held"}"#
        func limit(_ text: String, generation: UInt64 = 7) throws -> Int {
            try XCTUnwrap(CloudPCMControlMessage.decode(text)).uplinkFrameLimit(callID: "a", uuid: id, generation: generation)
        }
        XCTAssertEqual(try limit(json), 4)
        XCTAssertEqual(try limit(json, generation: 8), 1)
        XCTAssertEqual(try limit(json.replacingOccurrences(of: "active", with: "early_media")), 1)
        XCTAssertEqual(try limit(json.replacingOccurrences(of: ":4", with: ":16")), 1)
        XCTAssertEqual(try limit(#"{"status":"active"}"#), 1)
        XCTAssertEqual(try CloudPCMControlMessage.decode(json)?.carrierState, "held")
    }

    func testOutgoingRingbackCannotSatisfyActiveAudio() {
        typealias Startup = CloudCallAudioStartupPolicy
        XCTAssertEqual(Startup.target(outgoing: true, state: .connecting, earlyReady: false), .stopped)
        let early = Startup.target(outgoing: true, state: .connecting, earlyReady: true)
        XCTAssertEqual(early, .receiveOnly)
        XCTAssertEqual(CloudAudioGraphMode.running(engine: true, receiveOnly: true, capture: false, sender: false), early)
        XCTAssertEqual(Startup.target(outgoing: true, state: .active, earlyReady: true), .duplex)
        XCTAssertEqual(Startup.target(outgoing: true, state: .active, earlyReady: false), .duplex)
        XCTAssertEqual(Startup.target(outgoing: true, state: .ended, earlyReady: true), .stopped)
        XCTAssertEqual(Startup.target(outgoing: false, state: .connecting, earlyReady: false), .duplex)
        XCTAssertFalse(Startup.shouldStart(answered: true, mediaPrepared: true, lifecycleState: .active,
            isOutgoing: true, managedByCallKit: true, callKitAudioSessionActive: false))
    }

    func testDuplexRequiresEngineCaptureAndSender() {
        for engine in [false, true] {
            for capture in [false, true] {
                for sender in [false, true] {
                    let actual = CloudAudioGraphMode.running(engine: engine, receiveOnly: false,
                                                          capture: capture, sender: sender)
                    XCTAssertEqual(actual, engine && capture && sender ? .duplex : .stopped)
                }
            }
        }
    }

    func testLongRingbackDoesNotConsumeDuplexGraceOrResetRebuildBudget() {
        let dial = Date(timeIntervalSince1970: 0)
        let active = dial.addingTimeInterval(12.55)
        var health = CloudMediaHealthTracker(startedAt: dial, maximumRebuilds: 1)
        health.recordDownlink(bytes: 320, peak: 800, at: dial.addingTimeInterval(12), jitterBufferFrames: 1)
        health.beginDuplexWindow(at: active)
        XCTAssertNil(health.snapshot.lastDownlinkAt)
        XCTAssertEqual(health.snapshot.downlinkFrames, 1)
        health.recordDownlink(bytes: 320, peak: 500, at: active.addingTimeInterval(1), jitterBufferFrames: 3)
        XCTAssertEqual(health.evaluate(at: active.addingTimeInterval(1.9)), .none)
        XCTAssertEqual(health.evaluate(at: active.addingTimeInterval(2.1)), .rebuild(.uplinkStalled))
        XCTAssertTrue(health.beginRebuild(for: .uplinkStalled, at: active.addingTimeInterval(2.1)))
        health.beginDuplexWindow(at: active.addingTimeInterval(9))
        XCTAssertEqual(health.evaluate(at: active.addingTimeInterval(9.2)), .none)
        XCTAssertEqual(health.evaluate(at: active.addingTimeInterval(12)), .failed(.downlinkStalled))
        XCTAssertEqual(health.snapshot.rebuildCount, 1)
    }

    func testMutedPacketsCountAsProgressButCaptureAloneDoesNotProveSend() {
        var window = CloudUplinkWindow()
        window.captured()
        XCTAssertEqual(window.capturedFrames, 1)
        XCTAssertEqual(window.frames, 0)
        window.record(peak: 0)
        XCTAssertEqual(window.frames, 1)
        XCTAssertEqual(window.nonzeroFrames, 0)
        let start = Date(timeIntervalSince1970: 0)
        var health = CloudMediaHealthTracker(startedAt: start)
        for index in 1...30 {
            let now = start.addingTimeInterval(Double(index))
            health.recordUplink(bytes: 320, peak: 0, at: now)
            health.recordDownlink(bytes: 320, peak: 0, at: now, jitterBufferFrames: 3)
            XCTAssertEqual(health.evaluate(at: now), .none)
        }
    }

    func testStallRequiresCurrentActiveAttemptAndNoAction() throws {
        let uuid = UUID().uuidString
        let answer = CloudCallControlEnvelope(action: "answer", callID: "a", callUUID: uuid,
                                             generation: 8, commandID: "same", traceID: "test")
        func accepts(_ id: String = "a", _ callUUID: String? = nil, generation: Int? = 8,
                     state: CallLifecycleState = .active, action: String? = nil,
                     status: String = "uplink_stalled") throws -> Bool {
            var payload: [String: Any] = ["status": status, "call_id": id, "call_uuid": callUUID ?? uuid.lowercased()]
            if let generation { payload["generation"] = generation }
            if let action { payload["action"] = action }
            let text = String(decoding: try JSONSerialization.data(withJSONObject: payload), as: UTF8.self)
            let control = try XCTUnwrap(CloudPCMControlMessage.decode(text))
            return control.reportsUplinkStall(for: answer, state: state)
        }
        XCTAssertTrue(try accepts())
        XCTAssertFalse(try accepts("other"))
        XCTAssertFalse(try accepts("a", UUID().uuidString))
        XCTAssertFalse(try accepts(generation: nil))
        XCTAssertFalse(try accepts(generation: 7))
        XCTAssertFalse(try accepts(state: .connecting))
        XCTAssertFalse(try accepts(state: .ended))
        XCTAssertFalse(try accepts(action: "answer"))
        XCTAssertFalse(try accepts(status: "active"))
    }

    @MainActor
    func testRemoteLossReusesAnswerWithoutRedialAndCannotLoopAcrossSockets() async {
        let answer = CloudCallControlEnvelope(action: "answer", callID: "a", callUUID: UUID().uuidString,
                                             generation: 1, commandID: "same", traceID: "test")
        let binding = CloudCallMediaBinding(answer: answer, initiallyMuted: true)
        func next(_ now: TimeInterval) -> CloudUplinkRecovery.Action {
            binding.uplinkRecovery.next(at: now, remote: true, sentRecently: true, graph: .duplex)
        }
        binding.uplinkRecovery.startedDuplex(at: 10)
        XCTAssertEqual(next(10.5), .ignore)
        XCTAssertEqual(next(15), .rebind)
        XCTAssertEqual(binding.takeAnswer(for: .uplinkRebind), answer)
        XCTAssertEqual(next(16), .ignore)
        XCTAssertEqual(next(20), .reconnect)
        binding.beginSocket()
        binding.uplinkRecovery.startedDuplex(at: 21)
        XCTAssertTrue(binding.isMuted)
        XCTAssertEqual(next(25), .reconnect)
        XCTAssertTrue(binding.uplinkRecovery.exhausted)
        XCTAssertEqual(next(55), .ignore)
        binding.abandoned = true
        XCTAssertNil(binding.takeAnswer(for: .uplinkRebind))
        XCTAssertFalse(CloudCallMediaBinding(answer: answer).uplinkRecovery.exhausted)
    }

    func testNoLocalFramesRestartsCaptureBeforeReplacingSocket() {
        var recovery = CloudUplinkRecovery()
        XCTAssertEqual(recovery.next(at: 2, remote: false, sentRecently: false, graph: .duplex), .restartAudio)
        XCTAssertEqual(recovery.next(at: 4, remote: false, sentRecently: false, graph: .duplex), .ignore)
        XCTAssertEqual(recovery.next(at: 6.1, remote: false, sentRecently: false, graph: .duplex), .reconnect)
        XCTAssertEqual(recovery.next(at: 24, remote: true, sentRecently: false, graph: .receiveOnly), .restartAudio)
    }

    func testAlternatingTimerJitterDoesNotSkipEverySecondPacketOrBurst() {
        var queue = CloudPCMUplinkSendQueue()
        for i in 0..<100 {
            let tick = Double(i) * 0.020 + (i.isMultiple(of: 2) ? 0 : 0.002)
            queue.enqueue(Data(repeating: UInt8(i), count: 320), at: tick)
            XCTAssertEqual(queue.next(at: tick)?.first, UInt8(i))
            queue.complete()
        }
        XCTAssertEqual(queue.droppedPackets, 0)
        queue.enqueue(Data(repeating: 1, count: 320), at: 2)
        queue.enqueue(Data(repeating: 2, count: 320), at: 2)
        XCTAssertEqual(queue.next(at: 2.07)?.first, 1)
        XCTAssertNil(queue.next(at: 2.12))
        queue.complete()
        XCTAssertEqual(queue.next(at: 2.12)?.first, 2)
        queue.complete()
        queue.enqueue(Data(repeating: 3, count: 320), at: 2.12)
        XCTAssertNil(queue.next(at: 2.121))
        XCTAssertNil(queue.next(at: 2.5))
    }
}

final class ColdCloudAudioHandoffTests: XCTestCase {
    func testColdAnswerStartsForEitherActivationOrderButNotBeforeBothReady() {
        func canStart(prepared: Bool, activated: Bool, state: CallLifecycleState = .connecting) -> Bool {
            CloudCallAudioStartupPolicy.shouldStart(answered: true, mediaPrepared: prepared,
                lifecycleState: state, isOutgoing: false, managedByCallKit: true,
                callKitAudioSessionActive: activated)
        }
        XCTAssertFalse(canStart(prepared: false, activated: true))
        XCTAssertFalse(canStart(prepared: true, activated: false))
        XCTAssertTrue(canStart(prepared: true, activated: true))
        XCTAssertFalse(canStart(prepared: true, activated: true, state: .ended))
        XCTAssertFalse(canStart(prepared: true, activated: true, state: .ringing))
    }

    func testMissingIncomingActiveAcknowledgementStillHasBoundedMediaRecovery() {
        XCTAssertTrue(CloudCallAudioStartupPolicy.shouldMonitorMedia(answered: true,
            lifecycleState: .connecting, isOutgoing: false))
        XCTAssertFalse(CloudCallAudioStartupPolicy.shouldMonitorMedia(answered: false,
            lifecycleState: .ringing, isOutgoing: false))
        XCTAssertFalse(CloudCallAudioStartupPolicy.shouldMonitorMedia(answered: true,
            lifecycleState: .connecting, isOutgoing: true))
        XCTAssertFalse(CloudCallAudioStartupPolicy.shouldMonitorMedia(answered: true,
            lifecycleState: .ending, isOutgoing: false))
        var health = CloudMediaHealthTracker(startedAt: Date(timeIntervalSince1970: 0), maximumRebuilds: 3)
        for attempt in 1...3 {
            let now = Date(timeIntervalSince1970: Double(attempt) * 30)
            XCTAssertEqual(health.evaluate(at: now), .rebuild(.downlinkStalled))
            XCTAssertTrue(health.beginRebuild(for: .downlinkStalled, at: now))
        }
        XCTAssertEqual(health.evaluate(at: Date(timeIntervalSince1970: 120)), .failed(.downlinkStalled))
    }
}

@MainActor
final class IncomingAnswerRouteResolverTests: XCTestCase {
    func testAutomaticColdAnswerUsesAvailableCloudWithoutWaitingForDiscovery() async {
        var probes = 0
        let route: String? = await IncomingAnswerRouteResolver.localRoute(
            mode: .automatic, cloudMediaAvailable: true, cloudMediaEnabled: true,
            readyLocal: { probes += 1; return nil },
            waitLocal: { XCTFail("Authenticated cloud answer must not wait for standby discovery"); return "late-local" })
        XCTAssertNil(route)
        XCTAssertEqual(probes, 1)
        XCTAssertEqual(CallTransportPolicy.preferred(mode: .automatic, vowlanReady: route != nil,
            cloudMediaAvailable: true, cloudMediaEnabled: true), .cloud)
    }

    func testAutomaticAnswerStillPrefersVerifiedLocalRoute() async {
        let route = await IncomingAnswerRouteResolver.localRoute(
            mode: .automatic, cloudMediaAvailable: true, cloudMediaEnabled: true,
            readyLocal: { "verified-local" },
            waitLocal: { XCTFail("Already ready"); return "late-local" })
        XCTAssertEqual(route, "verified-local")
        XCTAssertEqual(CallTransportPolicy.preferred(mode: .automatic, vowlanReady: route != nil,
            cloudMediaAvailable: true), .vowlan)
    }

    func testLocalOnlyAndUnavailableCloudStillWaitForLocalRecovery() async {
        let cases: [(AirSIMConnectionMode, Bool, Bool)] = [
            (.vowlan, true, true), (.localDual, true, true),
            (.automatic, false, true), (.automatic, true, false)
        ]
        for (mode, available, enabled) in cases {
            var waits = 0
            let route: String? = await IncomingAnswerRouteResolver.localRoute(
                mode: mode, cloudMediaAvailable: available, cloudMediaEnabled: enabled,
                readyLocal: { nil }, waitLocal: { waits += 1; return "recovered-local" })
            XCTAssertEqual(route, "recovered-local")
            XCTAssertEqual(waits, 1)
        }
    }

    func testExplicitCloudAndBluetoothDoNotProbeLocalNetwork() async {
        for mode: AirSIMConnectionMode in [.cloud, .bluetooth] {
            let route: String? = await IncomingAnswerRouteResolver.localRoute(
                mode: mode, cloudMediaAvailable: true, cloudMediaEnabled: true,
                readyLocal: { XCTFail("Must respect explicit mode"); return "local" },
                waitLocal: { XCTFail("Must respect explicit mode"); return "local" })
            XCTAssertNil(route)
        }
    }

    func testCancelledLocalProbeDoesNotStartRecoveryWait() async {
        let task = Task { () -> String? in
            withUnsafeCurrentTask { $0?.cancel() }
            return await IncomingAnswerRouteResolver.localRoute(
                mode: .vowlan, cloudMediaAvailable: false, cloudMediaEnabled: false,
                readyLocal: { XCTFail("Cancelled answer must not probe"); return "local" },
                waitLocal: { XCTFail("Cancelled answer must not wait"); return "local" })
        }
        let route = await task.value
        XCTAssertNil(route)
    }
}


final class CallBrowsingStateTests: XCTestCase {
    private func snapshot(_ uuid: UUID?, state: CallLifecycleState = .active,
                          id: String = "call-a", generation: UInt64 = 1) -> CallLifecycleSnapshot {
        .init(callID: id, callUUID: uuid, generation: generation, state: state,
              source: .agent, timestamp: Date(), traceID: nil, failure: nil)
    }

    func testMinimizedCallSurvivesConnectingActiveAndRecordAliasUpdates() {
        let uuid = UUID()
        let connecting = snapshot(uuid, state: .connecting)
        var browsing = CallBrowsingState()
        browsing.minimize(sessionID: CallBrowsingState.sessionID(lifecycle: connecting, fallbackCallID: "local-a"))
        let active = snapshot(uuid, id: "cloud-alias", generation: 2)
        let key = CallBrowsingState.sessionID(lifecycle: active, fallbackCallID: "remote-a")
        browsing.reconcile(sessionID: key)
        XCTAssertTrue(browsing.isMinimized(sessionID: key), "Polling/reconciliation must not cover the SMS draft again")
        browsing.restore()
        XCTAssertFalse(browsing.isMinimized(sessionID: key))
    }

    func testNotificationCanMinimizeBeforeAppCallSurfaceIsPresented() {
        // A system-managed call already has its lifecycle UUID, but the app
        // record may not be restored until after the SMS notification opens it.
        let live = snapshot(UUID())
        let key = CallBrowsingState.sessionID(lifecycle: live, fallbackCallID: nil)
        XCTAssertNotNil(key)
        var browsing = CallBrowsingState()
        browsing.minimize(sessionID: key)
        let restored = CallBrowsingState.sessionID(lifecycle: live, fallbackCallID: "restored-cloud-record")
        XCTAssertTrue(browsing.isMinimized(sessionID: restored))
    }

    func testNextCallWithReusedDeviceRecordIDIsNotMinimized() {
        let first = CallBrowsingState.sessionID(lifecycle: snapshot(UUID()), fallbackCallID: "clcc-1")
        let next = CallBrowsingState.sessionID(lifecycle: snapshot(UUID()), fallbackCallID: "clcc-1")
        var browsing = CallBrowsingState()
        browsing.minimize(sessionID: first)
        XCTAssertFalse(browsing.isMinimized(sessionID: next))
        browsing.reconcile(sessionID: next)
        XCTAssertNil(browsing.minimizedSessionID)
    }

    func testEndingEndedAndIdleRemoveReturnToCallState() {
        let uuid = UUID()
        for phase in [CallLifecycleState.ending, .ended, .failed, .idle] {
            var browsing = CallBrowsingState()
            browsing.minimize(sessionID: CallBrowsingState.sessionID(lifecycle: snapshot(uuid), fallbackCallID: nil))
            let terminalKey = CallBrowsingState.sessionID(lifecycle: snapshot(uuid, state: phase), fallbackCallID: nil)
            XCTAssertNil(terminalKey)
            browsing.reconcile(sessionID: terminalKey)
            XCTAssertNil(browsing.minimizedSessionID)
            XCTAssertFalse(browsing.isMinimized(sessionID: terminalKey))
        }
    }

    func testOpeningSMSWhileIdleDoesNotSuppressFutureIncomingCall() {
        var browsing = CallBrowsingState()
        browsing.minimize(sessionID: CallBrowsingState.sessionID(lifecycle: .idle, fallbackCallID: nil))
        let incoming = CallBrowsingState.sessionID(lifecycle: snapshot(UUID(), state: .ringing), fallbackCallID: "new-call")
        XCTAssertFalse(browsing.isMinimized(sessionID: incoming))
    }

    func testUnsubmittedOutgoingRecordCanBeMinimizedWithoutSystemUUID() {
        let key = CallBrowsingState.sessionID(lifecycle: .idle, fallbackCallID: "pending-outgoing")
        var browsing = CallBrowsingState()
        browsing.minimize(sessionID: key)
        XCTAssertTrue(browsing.isMinimized(sessionID: key))
        browsing.restore()
        XCTAssertFalse(browsing.isMinimized(sessionID: key))
    }
}

@MainActor
final class IncomingCallerNameUpdateTests: XCTestCase {
    private func call(number: String = "13800138000", name: String? = nil,
                      virtual: Bool = false) throws -> IncomingVoIPCall {
        var payload: [AnyHashable: Any] = ["event": "incoming_call", "call_id": UUID().uuidString,
            "call_uuid": UUID().uuidString, "number": number]
        if let name { payload["caller_name"] = name }
        if virtual { payload["virtual_call"] = true; payload["tts_text"] = "测试" }
        return try IncomingVoIPCall(userInfo: payload)
    }

    func testColdPushReportsBeforeLookupAndBuffersNameUntilReportSucceeds() async throws {
        let incoming = try call(name: "13800138000")
        let lookedUp = expectation(description: "contact lookup")
        let completed = expectation(description: "report completed")
        var reportDone: ((Error?) -> Void)?
        var reports = 0, updates: [(UUID, CXCallUpdate)] = []
        let controller = CallKitController(observesSystemCallbacks: false,
            callerNameResolver: { _ in
                XCTAssertEqual(reports, 1, "Contacts must never delay the mandatory PushKit report")
                lookedUp.fulfill()
                return "测试联系人"
            }, callerDetailsReporter: { updates.append(($0, $1)) })
        controller.setEnabled(true)
        defer { controller.setEnabled(false) }
        controller.reportIncomingPush(incoming, systemReport: { _, update, done in
            reports += 1; reportDone = done
            XCTAssertEqual(update.localizedCallerName, "13800138000")
        }) { _ in completed.fulfill() }
        XCTAssertEqual(reports, 1)
        await fulfillment(of: [lookedUp], timeout: 2)
        XCTAssertTrue(updates.isEmpty)
        reportDone?(nil)
        await fulfillment(of: [completed], timeout: 2)
        XCTAssertEqual(updates.count, 1)
        XCTAssertEqual(updates.first?.0, incoming.uuid)
        XCTAssertEqual(updates.first?.1.localizedCallerName, "测试联系人")
        XCTAssertEqual(updates.first?.1.remoteHandle?.value, incoming.number)
        XCTAssertEqual(controller.currentIncomingPush?.number, incoming.number)
        XCTAssertEqual(reports, 1, "Enrichment is an update, not a second incoming call")
    }

    func testLookupAfterReportUpdatesRingingCall() async throws {
        let incoming = try call()
        let started = expectation(description: "lookup started"), reported = expectation(description: "reported")
        let updated = expectation(description: "updated")
        var continuation: CheckedContinuation<String?, Never>?
        let controller = CallKitController(observesSystemCallbacks: false,
            callerNameResolver: { _ in
                await withCheckedContinuation { continuation = $0; started.fulfill() }
            }, callerDetailsReporter: { uuid, update in
                XCTAssertEqual(uuid, incoming.uuid)
                XCTAssertEqual(update.localizedCallerName, "来电姓名")
                updated.fulfill()
            })
        controller.setEnabled(true)
        defer { controller.setEnabled(false) }
        controller.reportIncomingPush(incoming, systemReport: { _, _, done in done(nil) }) { _ in reported.fulfill() }
        await fulfillment(of: [started, reported], timeout: 2)
        continuation?.resume(returning: "来电姓名")
        await fulfillment(of: [updated], timeout: 2)
    }

    func testModuleSyncEnrichesExistingCallAndNumberFallbackDoesNotEraseName() async throws {
        let incoming = try call()
        let reported = expectation(description: "reported")
        var updates: [CXCallUpdate] = []
        let controller = CallKitController(observesSystemCallbacks: false,
            callerDetailsReporter: { _, update in updates.append(update) })
        controller.setEnabled(true)
        defer { controller.setEnabled(false) }
        controller.reportIncomingPush(incoming, systemReport: { _, _, done in done(nil) }) { _ in reported.fulfill() }
        await fulfillment(of: [reported], timeout: 2)
        let now = Date()
        let record = CallRecord(id: incoming.callID, index: 0, direction: "incoming", state: "incoming",
                                number: incoming.number, startedAt: now, updatedAt: now, endedAt: nil, missed: false)
        controller.synchronize(call: record, previous: nil, callerName: "本机联系人")
        controller.synchronize(call: record, previous: nil, callerName: incoming.number)
        controller.synchronize(call: record, previous: nil, callerName: "本机联系人")
        XCTAssertEqual(updates.count, 1)
        XCTAssertEqual(updates.first?.localizedCallerName, "本机联系人")
        XCTAssertEqual(controller.currentSystemCallUUID, incoming.uuid)
        var duplicateReported = false
        controller.reportRequiredVoIPPush(incoming, systemReport: { uuid, update, done in
            duplicateReported = true
            XCTAssertEqual(uuid, incoming.uuid)
            XCTAssertEqual(update.localizedCallerName, "本机联系人", "PushKit redelivery must preserve the resolved name")
            done(nil)
        }) { _ in }
        XCTAssertTrue(duplicateReported)
    }

    func testLateResultCannotRenameEndedOrDifferentCall() async throws {
        let first = try call(), second = try call(number: "13900139000")
        var updates: [CXCallUpdate] = []
        let controller = CallKitController(observesSystemCallbacks: false,
            callerDetailsReporter: { _, update in updates.append(update) })
        controller.setEnabled(true)
        let reported = expectation(description: "first reported")
        controller.reportIncomingPush(first, systemReport: { _, _, done in done(nil) }) { _ in reported.fulfill() }
        await fulfillment(of: [reported], timeout: 2)
        controller.setEnabled(false)
        controller.updateIncomingCallerName("迟到姓名", uuid: first.uuid, number: first.number)
        controller.setEnabled(true)
        defer { controller.setEnabled(false) }
        let next = expectation(description: "second reported")
        controller.reportIncomingPush(second, systemReport: { _, _, done in done(nil) }) { _ in next.fulfill() }
        await fulfillment(of: [next], timeout: 2)
        controller.updateIncomingCallerName("上一通姓名", uuid: first.uuid, number: first.number)
        controller.updateIncomingCallerName("错误号码", uuid: second.uuid, number: first.number)
        XCTAssertTrue(updates.isEmpty)
        XCTAssertEqual(controller.currentSystemCallUUID, second.uuid)
    }

    func testFocusFilteredCallDoesNotPublishNameUpdateOrRetryReport() async throws {
        let incoming = try call(), completed = expectation(description: "filtered")
        var reports = 0, updates = 0
        let controller = CallKitController(observesSystemCallbacks: false,
            callerDetailsReporter: { _, _ in updates += 1 })
        controller.setEnabled(true)
        defer { controller.setEnabled(false) }
        controller.reportIncomingPush(incoming, systemReport: { _, _, done in
            reports += 1
            done(NSError(domain: CXErrorDomainIncomingCall,
                code: CXErrorCodeIncomingCallError.Code.filteredByDoNotDisturb.rawValue))
        }) { _ in completed.fulfill() }
        await fulfillment(of: [completed], timeout: 2)
        controller.updateIncomingCallerName("联系人", uuid: incoming.uuid, number: incoming.number)
        XCTAssertEqual(reports, 1); XCTAssertEqual(updates, 0)
        XCTAssertTrue(controller.suppressesInAppIncomingRingtone)
    }

    func testProvidedNameWithoutNumberRemainsVisibleOnFirstReport() throws {
        let incoming = try IncomingVoIPCall(userInfo: ["event": "incoming_call",
            "call_id": UUID().uuidString, "call_uuid": UUID().uuidString, "caller_name": "隐藏号码联系人"])
        let controller = CallKitController(observesSystemCallbacks: false)
        controller.setEnabled(true)
        defer { controller.setEnabled(false) }
        var reported = false
        controller.reportIncomingPush(incoming, systemReport: { _, update, _ in
            reported = true
            XCTAssertEqual(update.localizedCallerName, "隐藏号码联系人")
        }) { _ in }
        XCTAssertTrue(reported)
    }

    func testContactNameContainingPhoneNumberIsNotTreatedAsNumberFallback() async throws {
        let incoming = try call(), completed = expectation(description: "reported")
        var names: [String?] = []
        let controller = CallKitController(observesSystemCallbacks: false,
            callerDetailsReporter: { _, update in names.append(update.localizedCallerName) })
        controller.setEnabled(true)
        defer { controller.setEnabled(false) }
        controller.reportIncomingPush(incoming, systemReport: { _, _, done in done(nil) }) { _ in completed.fulfill() }
        await fulfillment(of: [completed], timeout: 2)
        controller.updateIncomingCallerName("客户13800138000", uuid: incoming.uuid, number: incoming.number)
        controller.updateIncomingCallerName("+86 13800138000", uuid: incoming.uuid, number: incoming.number)
        XCTAssertEqual(names.compactMap { $0 }, ["客户13800138000"])
    }

    func testVirtualCallKeepsTitleWithoutContactLookup() async throws {
        let incoming = try call(name: "测试通知", virtual: true), completed = expectation(description: "reported")
        let controller = CallKitController(observesSystemCallbacks: false,
            callerNameResolver: { _ in XCTFail("Virtual titles are not phone numbers"); return "错误姓名" },
            callerDetailsReporter: { _, _ in XCTFail("Virtual title must not be overwritten") })
        controller.setEnabled(true)
        defer { controller.setEnabled(false) }
        controller.reportIncomingPush(incoming, systemReport: { _, update, done in
            XCTAssertEqual(update.localizedCallerName, "测试通知"); done(nil)
        }) { _ in completed.fulfill() }
        await fulfillment(of: [completed], timeout: 2)
        controller.updateIncomingCallerName("联系人", uuid: incoming.uuid, number: incoming.number)
    }
}

@MainActor
private final class ProviderResetHandlerProbe: CallKitActionHandling {
    var reset: (() async -> Void)?
    func callKitStart(number: String) async throws {}
    func callKitAnswer(origin: CallAnswerOrigin) async throws {}
    func callKitEnd() async throws {}
    func callKitSetMuted(_ muted: Bool) async {}
    func callKitPlayDTMF(_ digits: String) async throws {}
    func callKitAudioSessionDidActivate() async {}
    func callKitAudioSessionDidDeactivate() {}
    func callKitProviderDidReset() async { await reset?() }
    func callKitDidFail(_ message: String) {}
}

@MainActor
final class CallKitProviderResetIdentityTests: XCTestCase {
    private func incoming() throws -> IncomingVoIPCall {
        try IncomingVoIPCall(userInfo: ["event": "incoming_call", "call_id": UUID().uuidString,
            "call_uuid": UUID().uuidString, "number": "13800138000"])
    }

    func testResetAwaitCannotClearNewPendingIncomingReport() async throws {
        let controller = CallKitController(observesSystemCallbacks: false)
        let handler = ProviderResetHandlerProbe()
        controller.handler = handler; controller.setEnabled(true)
        defer { controller.setEnabled(false) }
        let resetStarted = expectation(description: "reset suspended")
        var resumeReset: CheckedContinuation<Void, Never>?
        handler.reset = { await withCheckedContinuation { resumeReset = $0; resetStarted.fulfill() } }
        let reset = Task { await controller.handleProviderReset() }
        await fulfillment(of: [resetStarted], timeout: 2)
        let call = try incoming(), completed = expectation(description: "new incoming report succeeds")
        var reportDone: ((Error?) -> Void)?
        var completions = 0
        controller.reportIncomingPush(call, systemReport: { _, _, done in reportDone = done }) { error in
            completions += 1; XCTAssertNil(error); completed.fulfill()
        }
        XCTAssertEqual(controller.incomingSystemReportState, "pending")
        resumeReset?.resume(); await reset.value
        XCTAssertEqual(controller.currentSystemCallUUID, call.uuid)
        XCTAssertEqual(completions, 0, "Old reset must not fail a newly pending system report")
        XCTAssertEqual(controller.incomingSystemReportState, "pending")
        reportDone?(nil)
        await fulfillment(of: [completed], timeout: 2)
        XCTAssertEqual(controller.currentSystemCallUUID, call.uuid)
        XCTAssertEqual(controller.incomingSystemReportState, "reported")
        XCTAssertEqual(completions, 1)
    }

    func testResetAwaitCannotClearNewSuccessfullyReportedCall() async throws {
        let controller = CallKitController(observesSystemCallbacks: false)
        let handler = ProviderResetHandlerProbe()
        controller.handler = handler; controller.setEnabled(true)
        defer { controller.setEnabled(false) }
        let started = expectation(description: "reset suspended")
        var resumeReset: CheckedContinuation<Void, Never>?
        handler.reset = { await withCheckedContinuation { resumeReset = $0; started.fulfill() } }
        let reset = Task { await controller.handleProviderReset() }
        await fulfillment(of: [started], timeout: 2)
        let call = try incoming(), reported = expectation(description: "new call reported")
        controller.reportIncomingPush(call, systemReport: { _, _, done in done(nil) }) { error in
            XCTAssertNil(error); reported.fulfill()
        }
        await fulfillment(of: [reported], timeout: 2)
        resumeReset?.resume(); await reset.value
        XCTAssertEqual(controller.currentSystemCallUUID, call.uuid)
        XCTAssertTrue(controller.managesCurrentCall)
        XCTAssertEqual(controller.incomingSystemReportState, "reported")
    }

    func testResetStillClearsOriginalPendingCallAndRejectsLateCallback() async throws {
        let controller = CallKitController(observesSystemCallbacks: false)
        controller.setEnabled(true)
        defer { controller.setEnabled(false) }
        let call = try incoming(), completed = expectation(description: "original call retired")
        var reportDone: ((Error?) -> Void)?
        controller.reportIncomingPush(call, systemReport: { _, _, done in reportDone = done }) { error in
            XCTAssertNotNil(error); completed.fulfill()
        }
        XCTAssertEqual(controller.incomingSystemReportState, "pending")
        await controller.handleProviderReset()
        await fulfillment(of: [completed], timeout: 2)
        XCTAssertNil(controller.currentSystemCallUUID)
        XCTAssertEqual(controller.incomingSystemReportState, "not_requested")
        reportDone?(nil)
        await Task.yield()
        XCTAssertNil(controller.currentSystemCallUUID)
        XCTAssertFalse(controller.managesCurrentCall)
    }
}


@MainActor
final class AppStoreUpdateChannelTests: XCTestCase {
    func testStoreBuildNeverQueriesExternalIPAReleases() async {
        let defaults = UserDefaults(suiteName: "store-update-test-" + UUID().uuidString)!
        let updates = AppUpdateController(defaults: defaults, installed: "0.9.8", build: 209,
            permitsExternalUpdates: false, fetch: { XCTFail("Store builds must not fetch side-load IPA metadata"); return [] })
        let background = await updates.check(manual: false)
        XCTAssertNil(background)
        let manual = await updates.check(manual: true)
        XCTAssertNil(manual?.candidate)
        XCTAssertTrue(manual?.message.contains("App Store") == true)
    }
}

@MainActor
final class DistributionResourcesTests: XCTestCase {
    func testExplicitChannelAndLegacyDefaults() {
        XCTAssertTrue(AppUpdateChannel.isAppStoreDistribution(channel: "appstore"))
        for value: String? in [nil, "", "sideload", "$(AIRSIM_DISTRIBUTION_CHANNEL)"] {
            XCTAssertFalse(AppUpdateChannel.isAppStoreDistribution(channel: value))
        }
    }

    func testSideloadStillFetchesExternalReleaseMetadata() async {
        let suite = "sideload-policy-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        var fetched = false
        let updates = AppUpdateController(defaults: defaults, installed: "0.9.8", build: 208,
            permitsExternalUpdates: true, fetch: { fetched = true; return [] })
        _ = await updates.check(manual: true)
        XCTAssertTrue(fetched)
        XCTAssertNotNil(defaults.object(forKey: "airsim.app-update.attempt"))
    }

    func testBundledSponsorCodeAndAddOnlyPermission() throws {
        let resource = try XCTUnwrap(Bundle.main.url(forResource: "SponsorWeChat", withExtension: "jpg"))
        let code = try XCTUnwrap(SponsorCode.bundled)
        XCTAssertEqual(code.url, resource)
        let purpose = try XCTUnwrap(Bundle.main.object(forInfoDictionaryKey: "NSPhotoLibraryAddUsageDescription") as? String)
        XCTAssertFalse(purpose.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        XCTAssertNil(Bundle.main.object(forInfoDictionaryKey: "NSPhotoLibraryUsageDescription"))
    }

    func testMainBundleContainsPrivacyReasonsAndLicense() throws {
        let manifest = try XCTUnwrap(Bundle.main.url(forResource: "PrivacyInfo", withExtension: "xcprivacy"))
        let data = try XCTUnwrap(PropertyListSerialization.propertyList(from: Data(contentsOf: manifest),
            format: nil) as? [String: Any])
        XCTAssertEqual(data["NSPrivacyTracking"] as? Bool, false)
        let categories = try XCTUnwrap(data["NSPrivacyAccessedAPITypes"] as? [[String: Any]])
        let names = Set(categories.compactMap { $0["NSPrivacyAccessedAPIType"] as? String })
        XCTAssertTrue(names.contains("NSPrivacyAccessedAPICategoryUserDefaults"))
        XCTAssertTrue(names.contains("NSPrivacyAccessedAPICategorySystemBootTime"))
        let license = try XCTUnwrap(Bundle.main.url(forResource: "AirSIM-Licenses", withExtension: "txt"))
        XCTAssertFalse(try String(contentsOf: license, encoding: .utf8).isEmpty)
    }
}

/// Emulate the Android side with an ephemeral key distinct from the manual pairing key.
private actor NearbyPairingPeerProbe {
    private let session = "abcd0000-0001-4000-8000-000000000002"
    private let key = Curve25519.KeyAgreement.PrivateKey()
    private let decision: String
    private let signedReceipt: Bool
    private let advertise: Bool
    private var commitment: String?
    private var client: String?
    private var approved = false
    private(set) var digits: String?
    private(set) var paths: [String] = []

    init(decision: String = "approved", signedReceipt: Bool = true, advertise: Bool = true) {
        self.decision = decision
        self.signedReceipt = signedReceipt
        self.advertise = advertise
    }

    nonisolated var transport: SamsungPairingClient.Transport {
        { endpoint, body, method, path, _ in
            try await self.exchange(endpoint, body, method, path)
        }
    }

    private func exchange(_ endpoint: NWEndpoint, _ body: Data, _ method: String, _ path: String) throws -> Data {
        paths.append(path)
        XCTAssertEqual(endpoint, .hostPort(host: "192.168.1.4", port: 7600))
        if path == "/pair/v1/info" {
            XCTAssertEqual(method, "GET")
            XCTAssertTrue(body.isEmpty)
            let manual = Curve25519.KeyAgreement.PrivateKey().publicKey.rawRepresentation
            return try JSONSerialization.data(withJSONObject: [
                "product": "airsim-pair", "version": 1, "session_id": session,
                "server_public_key": E2ESMS.base64URL(manual),
                "expires_at": Date().addingTimeInterval(120).timeIntervalSince1970 * 1000,
                "capabilities": ["near": advertise ? 1 : 0, "pairing_client_id": 1]
            ])
        }
        XCTAssertEqual(method, "POST")
        let request = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
        XCTAssertEqual(request["version"] as? Int, 1)
        XCTAssertEqual(request["session_id"] as? String, session)
        let server = key.publicKey.rawRepresentation
        if path == "/pair/v1/nearby/begin" {
            XCTAssertEqual(Set(request.keys), ["version", "session_id", "commitment"])
            commitment = try XCTUnwrap(request["commitment"] as? String)
            return try JSONSerialization.data(withJSONObject: ["server_public_key": E2ESMS.base64URL(server)])
        }
        let encoded = try XCTUnwrap(request["client_public_key"] as? String)
        let raw = try XCTUnwrap(E2ESMS.data(base64URL: encoded))
        XCTAssertEqual(commitment, E2ESMS.base64URL(Data(SHA256.hash(data: raw))))
        let publicKey = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: raw)
        let shared = try key.sharedSecretFromKeyAgreement(with: publicKey)
        if path == "/pair/v1/nearby/check" {
            XCTAssertEqual(Set(request.keys), ["version", "session_id", "client_public_key"])
            let input = Data("AirSIMNearby/v1:\(session)".utf8) + server + raw
            let mac = HMAC<SHA256>.authenticationCode(for: input, using: SymmetricKey(data: shared))
            let value = Data(mac).prefix(4).reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
            digits = String(format: "%06u", value % 1_000_000)
            let status = client == nil ? "waiting" : decision
            approved = status == "approved"
            client = encoded
            return try JSONSerialization.data(withJSONObject: ["status": status])
        }
        XCTAssertEqual(path, "/pair/v1/claim")
        XCTAssertTrue(approved)
        XCTAssertEqual(client, encoded)
        XCTAssertEqual(request["nearby"] as? Bool, true)
        XCTAssertEqual(request["want_direct_route"] as? Bool, true)
        XCTAssertNil(request["vowlan_secret"])
        let code = try XCTUnwrap(digits)
        let aes = shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: Data(session.utf8),
            sharedInfo: Data("AirSIMPair/v1:\(code)".utf8), outputByteCount: 32)
        let sealed = try XCTUnwrap(request["sealed_registration"] as? String)
        let box = try AES.GCM.SealedBox(combined: XCTUnwrap(E2ESMS.data(base64URL: sealed)))
        let plaintext = try AES.GCM.open(box, using: aes, authenticating: Data(session.utf8))
        let registration = try XCTUnwrap(JSONSerialization.jsonObject(with: plaintext) as? [String: Any])
        XCTAssertNotNil(registration["pairing_client_id"])
        XCTAssertEqual(registration["local_mode"] as? Bool, true)
        let secret = Data(0..<32)
        XCTAssertEqual(registration["vowlan_secret"] as? String, E2ESMS.base64URL(secret))
        func sign(_ text: String) -> String {
            E2ESMS.base64URL(Data(HMAC<SHA256>.authenticationCode(for: Data(text.utf8), using: SymmetricKey(data: secret))))
        }
        let identity = "\(session)\n\(encoded)\nnear-agent"
        var result: [String: Any] = ["configured": true, "agent_id": "near-agent",
            "control_port": 39001, "pcm_port": 39002,
            "route_proof": sign("AIRSIM-DIRECT1\n\(identity)\n39001\n39002")]
        if signedReceipt {
            let digest = SHA256.hash(data: plaintext).map { String(format: "%02x", $0) }.joined()
            result["registration_proof"] = sign("AIRSIM-PAIR-ACK1\n\(identity)\n\(digest)")
        }
        return try JSONSerialization.data(withJSONObject: result)
    }
}

final class NearbyPairingProtocolTests: XCTestCase {
    private func device(tag: String = "ABCD") -> NearbyPairingDevice {
        NearbyPairingDevice(id: UUID(), tag: tag, hosts: ["192.168.1.4"], port: 7600, rssi: -43)
    }
    private let registration = AgentPushRegistration.local(vowlanSecret: E2ESMS.base64URL(Data(0..<32)))

    func testMismatchedSessionOrMissingCapabilityStopsBeforeRequestingApproval() async {
        for (tag, available) in [("FFFF", true), ("ABCD", false)] {
            let peer = NearbyPairingPeerProbe(advertise: available)
            do {
                _ = try await SamsungPairingClient.prepareNearby(device: device(tag: tag), transport: peer.transport)
                XCTFail("The nearby hint must match a currently enabled Android session")
            } catch {
                let paths = await peer.paths
                XCTAssertEqual(paths, ["/pair/v1/info"])
            }
        }
    }

    func testMatchingDigitsAndApprovedClaimProduceVerifiedDirectRoute() async throws {
        let peer = NearbyPairingPeerProbe()
        let challenge = try await SamsungPairingClient.prepareNearby(device: device(), transport: peer.transport)
        let beforeConfirmation = await peer.paths
        XCTAssertEqual(beforeConfirmation, ["/pair/v1/info", "/pair/v1/nearby/begin", "/pair/v1/nearby/check"])
        let digits = await peer.digits
        XCTAssertEqual(challenge.digits, digits)
        let result = try await SamsungPairingClient.pairNearby(challenge, registration: registration, transport: peer.transport)
        XCTAssertTrue(result.registrationConfirmed)
        XCTAssertEqual(result.route, .init(agentID: "near-agent", host: "192.168.1.4", controlPort: 39001, pcmPort: 39002))
    }

    func testAndroidRejectionNeverSendsRegistration() async throws {
        let peer = NearbyPairingPeerProbe(decision: "rejected")
        let challenge = try await SamsungPairingClient.prepareNearby(device: device(), transport: peer.transport)
        do {
            _ = try await SamsungPairingClient.pairNearby(challenge, registration: registration, transport: peer.transport)
            XCTFail("Rejected request was accepted")
        } catch {
            let paths = await peer.paths
            XCTAssertEqual(paths.filter { $0 == "/pair/v1/nearby/check" }.count, 2)
            XCTAssertFalse(paths.contains("/pair/v1/claim"))
        }
    }

    func testSignedPortsCannotReplaceNearbyRegistrationReceipt() async throws {
        let peer = NearbyPairingPeerProbe(signedReceipt: false)
        let challenge = try await SamsungPairingClient.prepareNearby(device: device(), transport: peer.transport)
        do {
            _ = try await SamsungPairingClient.pairNearby(challenge, registration: registration, transport: peer.transport)
            XCTFail("Missing registration proof was accepted")
        } catch {
            let paths = await peer.paths
            XCTAssertEqual(paths.last, "/pair/v1/claim")
        }
    }
}
