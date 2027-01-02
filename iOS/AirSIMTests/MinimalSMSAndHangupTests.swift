import Foundation
import XCTest
import UIKit
@testable import AirSIM

final class PhoneTabExchangeTests: XCTestCase {
    private let t0 = Date(timeIntervalSinceReferenceDate: 123)

    func testOpenPhoneKeepsBottomCapsulesCenteredAndBothCaptionsVisible() {
        // 2007 px portrait recording at 3x. The native bar spans 1200 px.
        XCTAssertEqual(PhoneTabExchange.bottomBarWidth(in: 669), 400)
        XCTAssertEqual(PhoneTabExchange.bottomBarWidth(in: 420), 380)
        XCTAssertEqual(PhoneTabExchange.bottomBarWidth(in: 320), 280)
        XCTAssertEqual(PhoneTabExchange.bottomBarWidth(in: 0), 0)
        XCTAssertTrue(PhoneTabExchange.stackedLabels(verticalBars: false, compactHeight: false))
        XCTAssertFalse(PhoneTabExchange.stackedLabels(verticalBars: true, compactHeight: false))
        XCTAssertFalse(PhoneTabExchange.stackedLabels(verticalBars: false, compactHeight: true))
    }

    func testSingleSideSelectionStaysInsideRailForAllTabPairsAndReversals() {
        let slots = (0..<5).map { CGRect(x: 0, y: 1 + 52 * $0, width: 48, height: 52) }
        for from in slots.dropLast() {
            for to in slots.dropFirst() {
                for step in -3...103 {
                    let t = Double(step) / 100
                    let sample = PhoneTabExchange.Sample(position: t, velocity: 0)
                    let reverse = PhoneTabExchange.Sample(position: 1 - t, velocity: 0)
                    let lens = sample.railSelection(from: from, to: to)
                    XCTAssertEqual(lens.midX, 24)
                    XCTAssertEqual(lens.midY, reverse.railSelection(from: to, to: from).midY, accuracy: 0.001)
                    XCTAssertTrue(CGRect(x: 0, y: 0, width: 48, height: 262).contains(lens))
                    if t <= 0 { XCTAssertEqual(lens, from) }
                    if t >= 1 { XCTAssertEqual(lens, to) }
                }
            }
        }
    }

    func testOnlyMovingBetweenTheTwoGroupsStartsAnExchange() throws {
        for from in PhoneTab.allCases {
            for to in PhoneTab.allCases {
                let motion = PhoneTabExchange(from: from, to: to)
                if (from == .settings) != (to == .settings) {
                    let exchange = try XCTUnwrap(motion)
                    XCTAssertEqual(exchange.communicationTab, from == .settings ? to : from)
                    XCTAssertEqual(exchange.destination, to)
                } else {
                    XCTAssertNil(motion)
                }
            }
        }
    }

    func testPressExpandsAndTheSeamTravelsInBothDirectionsWithoutResizingTheBar() throws {
        guard #available(iOS 17, *) else { throw XCTSkip("SwiftUI spring") }
        var enter = try XCTUnwrap(PhoneTabExchange(from: .messages, to: .settings))
        var leave = try XCTUnwrap(PhoneTabExchange(from: .settings, to: .messages))
        // A cold destination may not be ready at tap time.
        XCTAssertEqual(enter.sample(at: t0.addingTimeInterval(2)).position, 0)
        enter.start(at: t0)
        leave.start(at: t0)
        let initial = enter.sample(at: t0)
        XCTAssertEqual(initial.width(leading: false, available: 380), 62)
        XCTAssertEqual(initial.width(leading: true, available: 380), 310)
        XCTAssertEqual(initial.pressScale(leading: true, available: 380), 1)
        XCTAssertGreaterThan(initial.pressScale(leading: false, available: 380), 1.15)
        XCTAssertGreaterThan(leave.sample(at: t0).pressScale(leading: true, available: 380), 1.15)
        XCTAssertEqual(initial.settingsOpacity, 0)
        let mid = enter.sample(at: t0.addingTimeInterval(0.07))
        XCTAssertTrue((0.25...0.75).contains(mid.fraction))
        XCTAssertGreaterThan(mid.height(leading: false), mid.height(leading: true))
        XCTAssertEqual(mid.pressScale(leading: false, available: 380), 1)
        XCTAssertLessThan(mid.gap, initial.gap)
        let near = enter.sample(at: t0.addingTimeInterval(0.16))
        XCTAssertGreaterThan(near.fraction, 0.90)
        XCTAssertEqual(near.settingsOpacity, 1)
        for index in 0...45 {
            let instant = t0.addingTimeInterval(Double(index) / 120)
            let a = enter.sample(at: instant)
            let b = leave.sample(at: instant)
            XCTAssertGreaterThanOrEqual(a.gap, 0)
            XCTAssertEqual(a.settingsOpacity + b.settingsOpacity, 1, accuracy: 0.0001)
            for width in [280.0, 335, 350, 380, 400] {
                let left = a.width(leading: true, available: width)
                let right = a.width(leading: false, available: width)
                let overhang = left * (a.pressScale(leading: true, available: width) - 1) / 2
                    + right * (a.pressScale(leading: false, available: width) - 1) / 2
                XCTAssertLessThan(overhang, a.gap)
                XCTAssertEqual(PhoneTabExchange.Sample.groupWidth(available: width), width - 70)
                XCTAssertGreaterThanOrEqual(min(left, right), 62)
                XCTAssertEqual(left + right + a.gap, width, accuracy: 0.001)
                XCTAssertEqual(left, b.width(leading: false, available: width), accuracy: 0.001)
            }
        }
        let end = enter.sample(at: t0.addingTimeInterval(PhoneTabExchange.duration + 0.01))
        XCTAssertEqual(end.width(leading: true, available: 380), 62)
        XCTAssertEqual(end.width(leading: false, available: 380), 310)
        XCTAssertEqual(end.velocity, 0)
    }

    func testSideRailOpensAtTappedEndAndReversesInsideTheMeasuredBounds() throws {
        guard #available(iOS 17, *) else { throw XCTSkip("SwiftUI spring") }
        var enter = try XCTUnwrap(PhoneTabExchange(from: .messages, to: .settings))
        var leave = try XCTUnwrap(PhoneTabExchange(from: .settings, to: .messages))
        enter.start(at: t0)
        leave.start(at: t0)
        for size in [CGSize(width: 48, height: 262), CGSize(width: 54, height: 300)] {
            let beginning = enter.sample(at: t0).railSeam(in: size)
            XCTAssertEqual(beginning.center, size.height)
            XCTAssertEqual(beginning.gap, 0)
            var previous = beginning.center
            for index in 0...45 {
                let instant = t0.addingTimeInterval(Double(index) / 120)
                let forward = enter.sample(at: instant).railSeam(in: size)
                let reverse = leave.sample(at: instant).railSeam(in: size)
                XCTAssertEqual(forward.center + reverse.center, size.height, accuracy: 0.001)
                XCTAssertEqual(forward.gap, reverse.gap, accuracy: 0.001)
                XCTAssertLessThanOrEqual(forward.center, previous + 0.001)
                XCTAssertGreaterThanOrEqual(forward.center - forward.gap / 2, 0)
                XCTAssertLessThanOrEqual(forward.center + forward.gap / 2, size.height)
                previous = forward.center
            }
            XCTAssertGreaterThan(enter.sample(at: t0.addingTimeInterval(0.07)).railSeam(in: size).gap, 0)
            let end = enter.sample(at: t0.addingTimeInterval(0.4)).railSeam(in: size)
            XCTAssertEqual(end.center, 0)
            XCTAssertEqual(end.gap, 0)
        }
    }

    func testFastReturnContinuesFromTheDisplayedPositionAndVelocity() throws {
        guard #available(iOS 17, *) else { throw XCTSkip("SwiftUI spring") }
        var enter = try XCTUnwrap(PhoneTabExchange(from: .contacts, to: .settings))
        enter.start(at: t0)
        let turn = t0.addingTimeInterval(0.065)
        enter.start(at: turn) // Duplicate presentation must not restart a spring.
        let current = enter.sample(at: turn)
        XCTAssertGreaterThan(current.velocity, 0)
        var leave = try XCTUnwrap(PhoneTabExchange(from: .settings, to: .contacts, previous: enter, now: turn))
        XCTAssertNotEqual(enter.id, leave.id)
        leave.start(at: turn)
        XCTAssertEqual(leave.sample(at: turn).position, current.position, accuracy: 0.001)
        XCTAssertEqual(leave.sample(at: turn).velocity, current.velocity, accuracy: 0.001)
        XCTAssertEqual(leave.sample(at: turn.addingTimeInterval(0.4)).position, 0)
    }
}

final class InboxToolbarMotionTests: XCTestCase {
    func testSeparationOvershootsBeforeSettlingAndFusionRecoils() throws {
        guard #available(iOS 26, *) else { throw XCTSkip("Requires Liquid Glass") }
        let start = Date(timeIntervalSinceReferenceDate: 1000)
        var split = try XCTUnwrap(InboxToolbarMotion(from: .messages, to: .recents))
        split.advance(id: split.id, at: start)
        XCTAssertEqual(split.sample(at: start).distance, 0, accuracy: 0.01)
        let peak = split.sample(at: start.addingTimeInterval(0.23))
        XCTAssertGreaterThan(peak.distance, 61)
        XCTAssertLessThan(peak.distance, 67)
        XCTAssertGreaterThan(peak.mailScale.width, 1)
        let settled = split.sample(at: start.addingTimeInterval(0.72))
        XCTAssertEqual(settled.distance, 56)
        XCTAssertEqual(settled.velocity, 0)

        var merge = try XCTUnwrap(InboxToolbarMotion(from: .recents, to: .messages))
        merge.advance(id: merge.id, at: start)
        let recoil = merge.sample(at: start.addingTimeInterval(0.22))
        XCTAssertEqual(recoil.distance, 0)
        XCTAssertGreaterThan(recoil.primaryScale.width, 1)
        let joined = merge.sample(at: start.addingTimeInterval(0.72))
        XCTAssertEqual(joined.distance, 0)
        XCTAssertEqual(joined.primaryScale, CGSize(width: 1, height: 1))
    }

    func testReversalPreservesPositionAndVelocityIncludingInstantTabChanges() throws {
        guard #available(iOS 26, *) else { throw XCTSkip("Requires Liquid Glass") }
        let start = Date(timeIntervalSinceReferenceDate: 1000)
        var split = try XCTUnwrap(InboxToolbarMotion(from: .messages, to: .recents))
        split.advance(id: split.id, at: start)
        let change = start.addingTimeInterval(0.08)
        let before = split.sample(at: change)
        XCTAssertGreaterThan(before.velocity, 0)
        var merge = try XCTUnwrap(InboxToolbarMotion(from: .recents, to: .messages, previous: split, now: change))
        XCTAssertEqual(merge.sample(at: change).separation, before.separation)
        let immediate = try XCTUnwrap(InboxToolbarMotion(from: .messages, to: .recents, previous: merge, now: change))
        XCTAssertEqual(immediate.sample(at: change).velocity, before.velocity)
        merge.advance(id: merge.id, at: change)
        XCTAssertEqual(merge.sample(at: change).distance, before.distance, accuracy: 0.01)
        XCTAssertEqual(merge.sample(at: change).velocity, before.velocity, accuracy: 0.001)
        XCTAssertEqual(merge.sample(at: change.addingTimeInterval(0.75)).distance, 0)
    }

    func testCommunicationTabsStayTogetherAndOnlySettingsIsProminent() {
        XCTAssertEqual(PhoneTab.allCases.filter { !$0.isProminent }, [.dial, .recents, .messages, .contacts])
        XCTAssertEqual(PhoneTab.allCases.filter(\.isProminent), [.settings])
        XCTAssertEqual(PhoneTab.allCases.last, .settings)
    }

    func testSettingsHomeCanOnlyReturnToACommunicationTab() {
        for tab in PhoneTab.allCases where tab != .settings {
            XCTAssertEqual(tab.communicationDestination, tab)
        }
        XCTAssertEqual(PhoneTab.settings.communicationDestination, .dial)
    }

    @MainActor func testSettingsHasOneCaptionedHomeAndFourSections() {
        XCTAssertEqual(AirSIMSettingsTab.allCases, [.home, .devices, .communication, .appearance, .support])
        for tab in AirSIMSettingsTab.allCases {
            XCTAssertNotNil(UIImage(systemName: tab.symbol))
            XCTAssertFalse(tab.title.isEmpty)
            for selected in [false, true] {
                let icon = tab.tabImage(selected: selected)
                let captioned = tab.tabImage(selected: selected, embeddedTitle: "首页")
                XCTAssertEqual(captioned.renderingMode, .alwaysTemplate)
                if tab == .home {
                    let english = tab.tabImage(selected: selected, embeddedTitle: "Home")
                    XCTAssertEqual(captioned.size, english.size)
                    XCTAssertNotEqual(captioned.pngData(), english.pngData())
                    XCTAssertGreaterThan(captioned.size.height, icon.size.height)
                } else {
                    XCTAssertTrue(captioned === icon)
                }
            }
        }
    }

    @MainActor func testTabSymbolsResolveInBothStatesAndKeepTemplateTint() throws {
        for selected in [false, true] {
            for tab in PhoneTab.allCases {
                let name = tab.symbolName
                XCTAssertNotNil(UIImage(systemName: name), name)
                let image = tab.tabImage(selected: selected)
                XCTAssertEqual(image.renderingMode, .alwaysTemplate)
                XCTAssertGreaterThan(image.size.height, 0)
            }
        }
    }

    @MainActor func testCircularSettingsCaptionFitsBothLanguagesAndKeepsSystemTint() {
        for selected in [false, true] {
            let tab = PhoneTab.settings
            let plain = tab.tabImage(selected: selected)
            let chinese = tab.tabImage(selected: selected, embeddedTitle: "设置")
            let english = tab.tabImage(selected: selected, embeddedTitle: "Settings")
            XCTAssertGreaterThan(chinese.size.height, plain.size.height)
            XCTAssertEqual(chinese.size, english.size)
            XCTAssertNotEqual(chinese.pngData(), english.pngData())
            XCTAssertEqual(chinese.renderingMode, .alwaysTemplate)
            XCTAssertEqual(english.renderingMode, .alwaysTemplate)
            XCTAssertTrue(tab.tabImage(selected: selected, embeddedTitle: "") === plain)
            XCTAssertTrue(tab.tabImage(selected: selected, embeddedTitle: String(repeating: "W", count: 20)) === plain)
            for other in PhoneTab.allCases where !other.isProminent {
                XCTAssertTrue(other.tabImage(selected: selected, embeddedTitle: other.tabTitle) === other.tabImage(selected: selected))
            }
        }
    }

    func testOnlyDirectInboxSwitchesAnimateAndOnlyOnDestination() throws {
        for from in PhoneTab.allCases {
            for to in PhoneTab.allCases {
                let request = InboxToolbarMotion(from: from, to: to)
                if Set([from, to]) == Set([PhoneTab.recents, .messages]) {
                    var motion = try XCTUnwrap(request)
                    XCTAssertTrue(motion.usesSource(on: to))
                    XCTAssertFalse(motion.usesSource(on: from))
                    motion.advance(id: motion.id)
                    XCTAssertFalse(motion.usesSource(on: to))
                } else {
                    XCTAssertNil(request)
                }
            }
        }
    }

    func testLateFrameDoesNotCompleteReversedTransition() throws {
        let previous = try XCTUnwrap(InboxToolbarMotion(from: .recents, to: .messages))
        var current = try XCTUnwrap(InboxToolbarMotion(from: .messages, to: .recents))
        current.advance(id: previous.id)
        XCTAssertTrue(current.usesSource(on: .recents))
        current.advance(id: current.id)
        XCTAssertFalse(current.usesSource(on: .recents))
    }
}

final class InboxSelectionTargetsTests: XCTestCase {
    func testReadAllOnlyTouchesVisibleUnreadRecordsAndNeverEnablesDeletion() {
        let targets = InboxSelectionTargets(visible: ["a", "b"], selected: nil, unread: ["b", "hidden"])
        XCTAssertTrue(targets.marksAll)
        XCTAssertEqual(targets.readIDs, ["b"])
        XCTAssertTrue(targets.deleteIDs.isEmpty)
    }

    func testSelectedReadAndDeleteHaveDifferentScopes() {
        let targets = InboxSelectionTargets(visible: ["a", "b", "new"], selected: ["a", "b", "hidden"],
                                            unread: ["b", "new", "hidden"])
        XCTAssertFalse(targets.marksAll)
        XCTAssertEqual(targets.readIDs, ["b"])
        XCTAssertEqual(targets.deleteIDs, ["a", "b"])
    }

    func testStaleSelectionNeverBecomesReadAll() {
        for stale in [Set<String>(), ["gone"]] {
            let targets = InboxSelectionTargets(visible: ["other"], selected: stale, unread: ["other"])
            XCTAssertFalse(targets.marksAll)
            XCTAssertTrue(targets.readIDs.isEmpty)
            XCTAssertTrue(targets.deleteIDs.isEmpty)
        }
    }
}

final class RecentCallGroupingUpgradeTests: XCTestCase {
    private func record(_ id: String, _ number: String?, _ time: Double) -> CallRecord {
        CallRecord(id: id, index: 0, direction: "incoming", state: "ended", number: number,
            startedAt: Date(timeIntervalSince1970: time), updatedAt: Date(timeIntervalSince1970: time + 30),
            endedAt: Date(timeIntervalSince1970: time + 30), missed: false)
    }
    func testGroupingPreservesEveryRecordAndSortsLatest() {
        let records = [record("a", "+86 138-0013-8000", 1), record("b", "13800138000", 3),
            record("c", "+1 3800138000", 2), record("d", nil, 4), record("e", nil, 5)]
        let groups = RecentCallGroup.grouped(records)
        XCTAssertEqual(groups.count, 4)
        XCTAssertEqual(groups.first?.latest.id, "e")
        XCTAssertEqual(groups.first { $0.id == "13800138000" }?.records.map(\.id), ["b", "a"])
        XCTAssertEqual(Set(groups.flatMap { $0.records.map(\.id) }), Set(records.map(\.id)))
    }
    func testCountryPrefixesAndServiceNumbersAreNeverSuffixMerged() {
        XCTAssertNotEqual(RecentCallGroup.normalizedNumber("+44 20 1234 5678"), RecentCallGroup.normalizedNumber("02012345678"))
        XCTAssertEqual(RecentCallGroup.normalizedNumber("+86 13800138000"), "13800138000")
        XCTAssertNotEqual(RecentCallGroup.normalizedNumber("12345678"), RecentCallGroup.normalizedNumber("87654321"))
        XCTAssertEqual(RecentCallGroup.normalizedNumber("10086#1"), "10086#1")
    }
    func testRecentsSelectionSnapshotsIndividualCallsWhenTheSameNumberCallsAgain() throws {
        let original = [record("old", "13800138000", 1), record("second", "+86 13800138000", 2)]
        var selection = RecentCallSelection()
        selection.toggle(try XCTUnwrap(RecentCallGroup.grouped(original).first).recordIDs)
        let updated = try XCTUnwrap(RecentCallGroup.grouped(original + [record("new", "13800138000", 3)]).first)
        selection.retainVisible(updated.recordIDs)
        XCTAssertEqual(selection.ids, ["old", "second"])
        selection.toggle(updated.recordIDs)
        XCTAssertEqual(selection.ids, ["old", "second", "new"])
        selection.toggle(updated.recordIDs)
        XCTAssertTrue(selection.ids.isEmpty)
    }

    func testRecentsSelectionDoesNotReselectHiddenOrRemovedCalls() {
        var selection = RecentCallSelection()
        selection.toggle(["a", "b"])
        selection.toggle(["c"])
        selection.retainVisible(["b", "c", "d"])
        selection.retainVisible(["a", "b", "c", "d"])
        XCTAssertEqual(selection.ids, ["b", "c"])
        selection.toggle(["b"])
        XCTAssertEqual(selection.ids, ["c"])
        selection.retainVisible([])
        XCTAssertTrue(selection.ids.isEmpty)
    }

    @MainActor func testReadButtonCountsOnlyNewMissedCallsAndPreservesBadgeOnFailure() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = LocalHistoryStore(directoryURL: directory)
        let model = AppModel(historyStore: store)
        var a = record("a", "10086", 1)
        var b = record("b", "10010", 2)
        a.missed = true
        b.missed = true
        let answered = record("c", "10086", 3)
        model.callHistory = [a, b, answered]
        XCTAssertEqual(model.markMissedCallsSeen([a, answered]), 1)
        XCTAssertEqual(model.markMissedCallsSeen([a]), 0)
        XCTAssertEqual(model.unseenMissedCallIDs, ["b"])
        let file = directory.appendingPathComponent("history-attention.json")
        let saved = try Data(contentsOf: file)
        try Data("invalid".utf8).write(to: file)
        XCTAssertNil(model.markMissedCallsSeen())
        XCTAssertEqual(model.unseenMissedCallIDs, ["b"])
        try saved.write(to: file)
        XCTAssertEqual(model.markMissedCallsSeen(), 1)
        XCTAssertTrue(model.unseenMissedCallIDs.isEmpty)
        XCTAssertEqual(model.markMissedCallsSeen(), 0)
        XCTAssertEqual(model.callHistory.count, 3)
    }

    @MainActor func testGroupDeletionPersistsWithoutDeletingOtherNumbers() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = LocalHistoryStore(directoryURL: directory)
        let calls = [record("a", "+86 13800138000", 1), record("b", "13800138000", 2), record("c", "10086", 3)]
        XCTAssertTrue(store.saveCallHistory(calls))
        let model = AppModel(historyStore: store)
        model.callHistory = calls
        let group = try XCTUnwrap(RecentCallGroup.grouped(calls).first { $0.records.count == 2 })
        model.deleteCallHistory(ids: group.recordIDs)
        XCTAssertEqual(model.callHistory.map(\.id), ["c"])
        XCTAssertEqual(LocalHistoryStore(directoryURL: directory).loadCallHistory().map(\.id), ["c"])
    }
    func testScopedHistoryPreservesReliableConnectionTime() {
        var call = record("a", "10086", 1)
        call.connectedAt = Date(timeIntervalSince1970: 11)
        XCTAssertEqual(call.scopedHistory(to: "fixture-agent").connectedDuration, 20)
    }
    func testMissedAndLegacyRecordsNeverInventDuration() {
        var call = record("a", "10086", 1)
        XCTAssertNil(call.connectedDuration)
        call.connectedAt = Date(timeIntervalSince1970: 11)
        XCTAssertEqual(call.connectedDuration, 20)
        let missed = CallRecord(id: "m", index: 0, direction: "incoming", state: "ended", number: nil,
            startedAt: call.startedAt, updatedAt: call.updatedAt, endedAt: call.endedAt, missed: true, connectedAt: call.connectedAt)
        XCTAssertNil(missed.connectedDuration)
    }
}


final class SIMAccountSelectionConsistencyTests: XCTestCase {
    private func slots(_ ids: [String]) throws -> [AndroidSIMSlot] {
        try JSONDecoder().decode([AndroidSIMSlot].self, from: JSONSerialization.data(withJSONObject:
            ids.enumerated().map { ["id": $0.element, "label": "SIM \($0.offset + 1)", "default": $0.offset == 0] as [String: Any] }))
    }
    func testSingleReplacementRequiresExplicitConfirmationAndThenPassesSelfTest() throws {
        let roster = try slots(["current"])
        XCTAssertThrowsError(try SIMAccountSelection.resolve(savedID: "old", slots: roster).commandAccount())
        let repair = try XCTUnwrap(SIMSelectionRepair(agentID: "phone", savedID: "old", slots: roster))
        let confirmed = repair.confirmedID("current", agentID: "phone", currentSavedID: "old", currentSlots: roster)
        XCTAssertEqual(confirmed, "current")
        XCTAssertEqual(try SIMAccountSelection.resolve(savedID: confirmed, slots: roster).commandAccount(), "current")
        var report = CloudSelfTestReport.initial
        report.checkSIMRoster(roster, selectedID: confirmed)
        XCTAssertEqual(report.steps.first { $0.id == .simRoster }?.state, .passed)
    }

    func testRepairRejectsChangedDeviceSavedChoiceAndRoster() throws {
        let roster = try slots(["current", "other"])
        let repair = try XCTUnwrap(SIMSelectionRepair(agentID: "phone", savedID: "old", slots: roster))
        XCTAssertNil(repair.confirmedID("current", agentID: "other-phone", currentSavedID: "old", currentSlots: roster))
        XCTAssertNil(repair.confirmedID("current", agentID: "phone", currentSavedID: "other", currentSlots: roster))
        XCTAssertNil(repair.confirmedID("current", agentID: "phone", currentSavedID: "old", currentSlots: []))
        XCTAssertNil(repair.confirmedID("current", agentID: "phone", currentSavedID: "old", currentSlots: roster + roster))
        XCTAssertNil(repair.confirmedID("not-offered", agentID: "phone", currentSavedID: "old", currentSlots: try slots(["not-offered"])))
        XCTAssertEqual(repair.confirmedID("other", agentID: "phone", currentSavedID: "old", currentSlots: roster.reversed()), "other")
    }

    func testRepairDoesNotOfferDuplicateEmptyOrAlreadyValidChoices() throws {
        XCTAssertNil(SIMSelectionRepair(agentID: "phone", savedID: "valid", slots: try slots(["valid"])))
        XCTAssertNil(SIMSelectionRepair(agentID: "phone", savedID: nil, slots: try slots(["valid"])))
        XCTAssertNil(SIMSelectionRepair(agentID: "phone", savedID: "old", slots: []))
        XCTAssertNil(SIMSelectionRepair(agentID: "phone", savedID: "old", slots: try slots(["same", "same", ""])))
        let repair = try XCTUnwrap(SIMSelectionRepair(agentID: "phone", savedID: "old", slots: try slots(["same", "same", "", "unique"])))
        XCTAssertEqual(repair.choices.map(\.id), ["unique"])
    }

    func testRepairPreservesOpaqueAccountAndDoesNotGuessHistoricalSlot() throws {
        let id = "component/service\nopaque-new-account\nUserHandle{0}"
        let roster = try slots([id])
        let repair = try XCTUnwrap(SIMSelectionRepair(agentID: "phone", savedID: "old", slots: roster))
        XCTAssertNil(repair.choices.first?.slotIndex)
        XCTAssertEqual(repair.confirmedID(id, agentID: "phone", currentSavedID: "old", currentSlots: roster), id)
        XCTAssertNil(repair.confirmedID(id.replacingOccurrences(of: "\n", with: " "), agentID: "phone", currentSavedID: "old", currentSlots: roster))
    }

    func testRemovedSelectionIsNotReplacedByDefaultInUIOrCommandOrSelfTest() throws {
        let roster = try slots(["new-card", "other-card"])
        let selection = SIMAccountSelection.resolve(savedID: "removed-card", slots: roster)
        XCTAssertNil(selection.selectedID)
        XCTAssertThrowsError(try selection.commandAccount())
        var report = CloudSelfTestReport.initial
        report.checkSIMRoster(roster, selectedID: "removed-card")
        XCTAssertEqual(report.steps.first { $0.id == .simRoster }?.state, .failed)
    }
    func testExplicitReselectionMatchesEveryConsumer() throws {
        let roster = try slots(["card-1", "card-2"])
        let selection = SIMAccountSelection.resolve(savedID: "card-2", slots: roster)
        XCTAssertEqual(selection.selectedID, "card-2")
        XCTAssertEqual(try selection.commandAccount(), "card-2")
        var report = CloudSelfTestReport.initial
        report.checkSIMRoster(roster, selectedID: "card-2")
        XCTAssertEqual(report.steps.first { $0.id == .simRoster }?.state, .passed)
        XCTAssertEqual(SIMAccountSelection.resolve(savedID: "card-2", slots: roster.reversed()).selectedID, "card-2")
    }
    func testMissingAndEmptyRosterKeepSavedChoiceUnconfirmed() {
        for roster: [AndroidSIMSlot]? in [nil, []] {
            let selection = SIMAccountSelection.resolve(savedID: "saved", slots: roster)
            XCTAssertNil(selection.selectedID)
            XCTAssertThrowsError(try selection.commandAccount())
            var report = CloudSelfTestReport.initial
            report.checkSIMRoster(roster, selectedID: "saved")
            XCTAssertEqual(report.steps.first { $0.id == .simRoster }?.state, .failed)
        }
    }
    func testNoSavedChoiceUsesSameDefaultAndPreservesLegacyDefaultCommands() throws {
        let selection = SIMAccountSelection.resolve(savedID: nil, slots: try slots(["default", "second"]))
        XCTAssertEqual(selection.selectedID, "default")
        XCTAssertEqual(try selection.commandAccount(), "default")
        XCTAssertNil(try SIMAccountSelection.resolve(savedID: nil, slots: nil).commandAccount())
    }
    func testOpaqueIDsRemainExactAndDuplicatesCannotAuthorizeCommand() throws {
        let id = "com.android.phone/com.android.services.telephony.TelephonyConnectionService\nopaque-2\nUserHandle{0}"
        let roster = try slots([id])
        XCTAssertEqual(try SIMAccountSelection.resolve(savedID: id, slots: roster).commandAccount(), id)
        XCTAssertThrowsError(try SIMAccountSelection.resolve(savedID: id.replacingOccurrences(of: "\n", with: " "), slots: roster).commandAccount())
        let duplicate = roster + roster
        XCTAssertThrowsError(try SIMAccountSelection.resolve(savedID: id, slots: duplicate).commandAccount())
        var report = CloudSelfTestReport.initial
        report.checkSIMRoster(duplicate, selectedID: id)
        XCTAssertEqual(report.steps.first { $0.id == .simRoster }?.state, .failed)
        XCTAssertFalse(report.copyText.contains(id))
        XCTAssertThrowsError(try SIMAccountSelection.resolve(savedID: "", slots: roster).commandAccount())
    }
}

final class RecentCallSIMPresentationTests: XCTestCase {
    func testCompactRowsNeverShowCurrentSIMsForMissingHistoricalSlots() throws {
        let roster = try slots(#"[{"id":"a","label":"SIM 1","slot_index":0,"number":"2025550101"},{"id":"b","label":"SIM 未知","slot_index":-1}]"#)
        for missing: Int? in [nil, -1, 99] {
            let view = RecentCallSIMPresentation(call: record(slot: missing), deviceID: "phone-A", deviceName: "Redmi", slots: roster)
            let compact = view.listLines(hideUnknownSIM: true, region: "上海市")
            XCTAssertNil(compact.sim)
            XCTAssertEqual(compact.origin, "Redmi · 上海市")
            let expanded = view.listLines(hideUnknownSIM: false, region: nil)
            XCTAssertEqual(expanded.sim, view.title)
            XCTAssertTrue(view.title.contains("当前可用"))
            XCTAssertTrue(view.title.contains("2025550101"))
            XCTAssertEqual(expanded.origin, "Redmi")
        }
    }

    func testCompactRowsOmitMissingFieldsWithoutBlankRowsOrDanglingSeparators() {
        let view = RecentCallSIMPresentation(call: record(source: nil, slot: nil), deviceID: nil, deviceName: nil, slots: nil)
        let compact = view.listLines(hideUnknownSIM: true, region: nil)
        XCTAssertNil(compact.sim)
        XCTAssertNil(compact.origin)
        XCTAssertEqual(view.listLines(hideUnknownSIM: true, region: "北京市").origin, "北京市")
        let expanded = view.listLines(hideUnknownSIM: false, region: nil)
        XCTAssertEqual(expanded.sim, "SIM 未记录 · 号码未提供")
        XCTAssertEqual(expanded.origin, "来源设备未记录")
    }

    func testCompactRowsPreserveKnownSlotAndOnlyItsMatchingPhoneNumber() throws {
        let roster = try slots(#"[{"id":"a","label":"SIM 1","slot_index":0},{"id":"b","label":"SIM 2","slot_index":1,"number":"2025550102"}]"#)
        let first = RecentCallSIMPresentation(call: record(), deviceID: "phone-A", deviceName: "Redmi", slots: roster)
        XCTAssertEqual(first.listLines(hideUnknownSIM: true, region: nil).sim, "SIM 1")
        XCTAssertEqual(first.listLines(hideUnknownSIM: false, region: nil).sim, "SIM 1 · 号码未提供")
        let second = RecentCallSIMPresentation(call: record(slot: 1), deviceID: "phone-A", deviceName: "Redmi", slots: roster)
        XCTAssertEqual(second.listLines(hideUnknownSIM: true, region: nil).sim, "SIM 2 · 2025550102")
        let other = RecentCallSIMPresentation(call: record(slot: 1), deviceID: "phone-B", deviceName: "Samsung", slots: roster)
        let compact = other.listLines(hideUnknownSIM: true, region: nil)
        XCTAssertEqual(compact.sim, "SIM 2")
        XCTAssertNil(compact.origin)
    }

    func testUnknownHistoryShowsAvailableLinesWithoutInventingHistoricalSIM() throws {
        let roster = try slots(#"[{"id":"a","label":"SIM 1","slot_index":0,"number":"2025550101"},{"id":"b","label":"SIM 2","slot_index":1,"number":"2025550102"}]"#)
        let view = RecentCallSIMPresentation(call: record(slot: nil), deviceID: "phone-A", deviceName: "Redmi", slots: roster)
        XCTAssertNil(view.phoneNumber)
        XCTAssertEqual(view.availableLines.count, 2)
        XCTAssertTrue(view.title.contains("当前可用"))
        XCTAssertTrue(view.title.contains("2025550102"))
        XCTAssertTrue(RecentCallSIMPresentation(call: record(slot: nil), deviceID: "wrong", deviceName: nil, slots: roster).availableLines.isEmpty)
    }

    func testNegativeSlotDoesNotHideLegacySIMOrEraseHistoryEvidence() throws {
        var old = record(slot: 1)
        var incoming = record(slot: -1)
        incoming.slotID = 1
        XCTAssertEqual(incoming.physicalSIMSlotIndex, 1)
        let roster = try slots(#"[{"id":"b","label":"SIM 2","slot_index":1,"number":"2025550102"}]"#)
        XCTAssertEqual(RecentCallSIMPresentation(call: incoming, deviceID: "phone-A", deviceName: nil, slots: roster).phoneNumber, "2025550102")
        incoming.slotID = nil
        old.slotID = nil
        XCTAssertEqual(incoming.preservingHistoryEvidence(from: old).physicalSIMSlotIndex, 1)
        XCTAssertNil(incoming.physicalSIMSlotIndex)
    }

    private func record(source: String? = "phone-A", slot: Int? = 0) -> CallRecord {
        CallRecord(id: "missed", index: 0, direction: "incoming", state: "ended", number: "10086",
            startedAt: Date(timeIntervalSince1970: 100), updatedAt: Date(timeIntervalSince1970: 101),
            endedAt: Date(timeIntervalSince1970: 101), missed: true,
            sourceAgentID: source, slotIndex: slot)
    }
    private func slots(_ json: String) throws -> [AndroidSIMSlot] {
        try JSONDecoder().decode([AndroidSIMSlot].self, from: Data(json.utf8))
    }
    func testSameCallerAndSameSlotOnTwoDevicesUseTheirOwnNumbers() throws {
        let a = try slots(#"[{"id":"a","label":"工作卡","slot_index":0,"number":"13800000001"}]"#)
        let b = try slots(#"[{"id":"b","label":"SIM 1","slot_index":0,"number":"13900000002"}]"#)
        let first = RecentCallSIMPresentation(call: record(), deviceID: "phone-A", deviceName: "三星", slots: a)
        let second = RecentCallSIMPresentation(call: record(source: "phone-B"), deviceID: "phone-B", deviceName: "红米", slots: b)
        XCTAssertEqual(first.title, "SIM 1 · 13800000001")
        XCTAssertEqual(second.title, "SIM 1 · 13900000002")
        XCTAssertEqual(first.deviceName, "三星")
        XCTAssertEqual(second.deviceName, "红米")
        XCTAssertNil(RecentCallSIMPresentation(call: record(), deviceID: "phone-B", deviceName: "红米", slots: b).phoneNumber)
    }
    func testSIMSelectionUsesSlotIndexNotArrayOrderOrDefault() throws {
        let roster = try slots(#"[{"id":"second","label":"SIM 2","slot_index":1,"number":"13900000002","default":true},{"id":"first","label":"SIM 1","slot_index":0,"number":" 13800000001 "}]"#)
        XCTAssertEqual(RecentCallSIMPresentation(call: record(), deviceID: "phone-A", deviceName: nil, slots: roster).phoneNumber, "13800000001")
        XCTAssertEqual(RecentCallSIMPresentation(call: record(slot: 1), deviceID: "phone-A", deviceName: nil, slots: roster).phoneNumber, "13900000002")
    }
    func testUnknownSourceOrSlotNeverBorrowsOnlyAvailablePhone() throws {
        let roster = try slots(#"[{"id":"one","label":"SIM 1","slot_index":0,"number":"13800000001"}]"#)
        for call in [record(source: nil), record(source: ""), record(slot: nil), record(slot: -1), record(slot: 99)] {
            XCTAssertNil(RecentCallSIMPresentation(call: call, deviceID: "phone-A", deviceName: "三星", slots: roster).phoneNumber)
        }
        XCTAssertEqual(RecentCallSIMPresentation(call: record(source: nil), deviceID: "phone-A", deviceName: "三星", slots: roster).deviceName, "来源设备未记录")
    }
    func testLegacySlotIDAndOfflineSummaryKeepPhysicalSlotMeaning() {
        var call = record(slot: nil); call.slotID = 1
        let cached = [SIMSignalSummary(id: 0, title: "SIM 2", signal: nil, phoneNumber: "13900000002")]
        let result = RecentCallSIMPresentation(call: call, deviceID: "phone-A", deviceName: "三星", slots: nil, cachedSignals: cached)
        XCTAssertEqual(result.title, "SIM 2 · 13900000002")
        XCTAssertNil(RecentCallSIMPresentation(call: record(), deviceID: "phone-A", deviceName: "三星", slots: nil, cachedSignals: cached).phoneNumber)
    }
    func testExplicitRemovalOrMissingNumberDoesNotRestoreOldCachedNumber() throws {
        let cached = [SIMSignalSummary(id: 0, title: "SIM 1", signal: nil, phoneNumber: "13800000001")]
        for roster in [[], try slots(#"[{"id":"new","label":"SIM 1","slot_index":0,"number":"  "}]"#)] {
            let result = RecentCallSIMPresentation(call: record(), deviceID: "phone-A", deviceName: "三星", slots: roster, cachedSignals: cached)
            XCTAssertEqual(result.title, "SIM 1 · 号码未提供")
        }
    }
    func testDuplicateSlotsDoNotGuessOneNumber() throws {
        let roster = try slots(#"[{"id":"one","label":"SIM 1","slot_index":0,"number":"13800000001"},{"id":"other","label":"SIM 1","slot_index":0,"number":"13900000002"}]"#)
        XCTAssertNil(RecentCallSIMPresentation(call: record(), deviceID: "phone-A", deviceName: "三星", slots: roster).phoneNumber)
    }
}

final class CallbackSIMDialChoiceTests: XCTestCase {
    private var slots: [AndroidSIMSlot] {
        try! JSONDecoder().decode([AndroidSIMSlot].self, from: Data("""
        [{"id":"voice-one","label":"SIM 1","slot_index":0},{"id":"voice-two","label":"SIM 2","slot_index":1}]
        """.utf8))
    }
    func testBothExplicitSlotsKeepOriginalCallbackNumber() {
        let request = CallbackSIMDialRequest(agentID: "A", number: "+8613800138000", slots: slots)
        for slot in slots { XCTAssertTrue(request.permits(agentID: "A", liveSlots: slots, slotID: slot.id, callInProgress: false)) }
        XCTAssertEqual(request.number, "+8613800138000")
    }
    func testRemovedSIMAndDeviceSwitchCannotDialAnotherCard() {
        let request = CallbackSIMDialRequest(agentID: "A", number: "10086", slots: slots)
        XCTAssertFalse(request.permits(agentID: "B", liveSlots: slots, slotID: "voice-two", callInProgress: false))
        XCTAssertFalse(request.permits(agentID: "A", liveSlots: [slots[0]], slotID: "voice-two", callInProgress: false))
        XCTAssertFalse(request.permits(agentID: "A", liveSlots: slots, slotID: "unknown", callInProgress: false))
    }
    func testIncomingCallBlocksPendingCallback() {
        let request = CallbackSIMDialRequest(agentID: "A", number: "10086", slots: slots)
        XCTAssertFalse(request.permits(agentID: "A", liveSlots: slots, slotID: "voice-one", callInProgress: true))
    }
}


final class SMSCodeHighlightTests: XCTestCase {
    func testMissingBackendCodeStillHighlightsContextualCode() {
        for text in ["您的验证码：123456，请勿泄露", "动态码为123456", "确认码 123456", "Your security code: 123456", "123456 是您的验证码", "Your OTP is 123456"] {
            XCTAssertEqual(SMSCodeHighlight.match(in: text)?.code, "123456", text)
        }
    }
    func testOrdersPhonesAndLongNumbersAreNotCodes() {
        for text in ["订单号 123456", "物流单号12345678", "致电13800138000", "验证码12345678901", "Your barcode is 123456", "验证码已发送至13800138000", "code for order 123456"] {
            XCTAssertNil(SMSCodeHighlight.match(in: text), text)
        }
        XCTAssertEqual(SMSCodeHighlight.match(in: "订单20261104，验证码123456")?.code, "123456")
    }
    @MainActor func testRenderedCodeHasHighlightAndCopyLinkWithoutChangingBody() throws {
        let original = "【测试】验证码：123456，请勿泄露"
        let result = try XCTUnwrap(SMSCodeHighlight.renderedBody(in: original, outgoing: false))
        let range = try XCTUnwrap(SMSCodeHighlight.match(in: original)?.range)
        XCTAssertEqual(result.text.string, original)
        XCTAssertNotNil(result.text.attribute(.backgroundColor, at: range.location, effectiveRange: nil))
        XCTAssertEqual((result.text.attribute(.link, at: range.location, effectiveRange: nil) as? URL)?.absoluteString, "airsim-code://copy/123456")
        XCTAssertNil(SMSCodeHighlight.renderedBody(in: "订单号123456", outgoing: false))
    }
    func testUnicodeRangePointsToOnlyTheCode() {
        let text = "📩【测试】验证码：654321。链接 https://example.com"
        let match = SMSCodeHighlight.match(in: text)
        XCTAssertEqual(match.map { (text as NSString).substring(with: $0.range) }, "654321")
    }
}


final class PhoneContentSearchTests: XCTestCase {
    func testSMSMatchesContactNumberAndOlderBody() {
        let messages = [SMSMessage(sender: "+8613800138000", content: "较早的快递取件码", code: nil, timestamp: Date(timeIntervalSince1970: 1)),
            SMSMessage(sender: "+8613800138000", content: "最新短信", code: nil, timestamp: Date(timeIntervalSince1970: 2))]
        for query in ["小王", "138 0013", "快递", ""] {
            XCTAssertTrue(PhoneContentSearch.smsMatches(sender: "+8613800138000", contactName: "小王", messages: messages, query: query))
        }
        XCTAssertFalse(PhoneContentSearch.smsMatches(sender: "+8613800138000", contactName: "小王", messages: messages, query: "不存在"))
    }
    func testNumberFormattingAndSearchDoNotMutateRecords() {
        XCTAssertTrue(PhoneContentSearch.numberMatches("13800138000", query: "+86 138-0013"))
        XCTAssertTrue(PhoneContentSearch.numberMatches("+86 138 0013 8000", query: "0013"))
        XCTAssertFalse(PhoneContentSearch.numberMatches("13800138000", query: "订单138"))
        XCTAssertFalse(PhoneContentSearch.numberMatches(nil, query: "138"))
        XCTAssertTrue(PhoneContentSearch.numberMatches(nil, query: "  "))
    }
}


final class PhoneRegionLookupTests: XCTestCase {
    func testBundledOfflineDataAndFormatting() {
        XCTAssertNotNil(PhoneRegionLookup.table, "Offline data must be shipped in the app")
        for number in ["13800138000", "+86 138-0013-8000", "008613800138000", "8613800138000"] {
            XCTAssertEqual(PhoneRegionLookup.region(for: number), "北京市", number)
        }
        XCTAssertEqual(PhoneRegionLookup.region(for: "01062503000"), "北京市")
        XCTAssertEqual(PhoneRegionLookup.region(for: "+86 21 68123456"), "上海市")
    }
    func testServicesInternationalAndMalformedNumbersRemainUnknown() {
        for number in ["10086", "110", "4001234567", "+864001234567", "+14155552671", "+85221234567", "138001380001234", "13800138000#", "private"] {
            XCTAssertNil(PhoneRegionLookup.region(for: number), number)
        }
        XCTAssertNil(PhoneRegionLookup.region(for: nil))
        XCTAssertNil(PhoneRegionLookup.Table(data: Data("bad".utf8)))
    }
    func testCStyleKeepsUnknownSIMUnknown() {
        XCTAssertEqual(PhoneRegionLookup.infoLine(number: "13800138000", slotIndex: 1), "SIM 2 · 北京市")
        XCTAssertEqual(PhoneRegionLookup.infoLine(number: "13800138000", slotIndex: nil), "北京市")
        XCTAssertEqual(PhoneRegionLookup.infoLine(number: "10086", slotIndex: 0), "SIM 1")
        XCTAssertNil(PhoneRegionLookup.infoLine(number: "10086", slotIndex: nil))
    }
}

final class PhoneRegion178RegressionTests: XCTestCase {
    func testMissingMobilePrefixAndServiceCategories() {
        XCTAssertEqual(PhoneRegionLookup.region(for: "17800159951"), "北京市")
        XCTAssertEqual(PhoneRegionLookup.infoLine(number: "17800159951", slotIndex: nil), "北京市")
        XCTAssertEqual(PhoneRegionLookup.infoLine(number: "+86 95588", slotIndex: 0), "SIM 1 · 国内 95 服务号码")
        XCTAssertEqual(PhoneRegionLookup.serviceDescription(for: "008696110"), "国内 96 服务号码")
        for value in ["911", "999", "912345", "+9595588", "009695588", "955881234567", "95abc"] {
            XCTAssertNil(PhoneRegionLookup.serviceDescription(for: value), value)
        }
    }
}

final class History181Tests: XCTestCase {
    func testHistoryEvidenceSurvivesLegacyRefreshAndSIMScoping() {
        let date = Date(timeIntervalSince1970: 100)
        var observed = CallRecord(id: "a", index: 0, direction: "incoming", state: "ended", number: "10086", startedAt: date, updatedAt: date, endedAt: date, missed: true)
        observed.slotIndex = 1
        let scoped = observed.scopedHistory(to: "device")
        XCTAssertEqual(scoped.slotIndex, 1)
        var legacy = observed; legacy.missed = false; legacy.slotIndex = nil
        let merged = legacy.preservingHistoryEvidence(from: observed)
        XCTAssertTrue(merged.missed); XCTAssertEqual(merged.slotIndex, 1)
        legacy.connectedAt = date
        XCTAssertFalse(legacy.preservingHistoryEvidence(from: observed).missed)
        let store = LocalHistoryStore(directoryURL: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        XCTAssertTrue(store.saveCallHistory([merged]))
        XCTAssertEqual(store.unseenMissedCallIDs(in: [merged]), [merged.id])
        XCTAssertTrue(store.markMissedCallsSeen([merged]))
        XCTAssertTrue(store.unseenMissedCallIDs(in: [merged]).isEmpty)
        XCTAssertTrue(store.loadCallHistory().first!.missed)
    }
}

final class IncomingSIM183Tests: XCTestCase {
    func testLateSIMMetadataUpdatesSameSessionWithoutSecondRing() throws {
        var registry = DeviceCallRegistry()
        var event = DeviceCallEvent(agentID: "A", callID: "call", state: .ringing, transport: .vowlan, transportEpoch: 1)
        _ = registry.apply(event)
        let key = try XCTUnwrap(registry.key(agentID: "A", callID: "call"))
        event.slotIndex = 1
        XCTAssertEqual(registry.apply(event), [.update(key)])
        XCTAssertEqual(registry.latestEvent(for: key)?.slotIndex, 1)
        XCTAssertEqual(registry.ringing, [key])
        XCTAssertTrue(registry.apply(event).isEmpty)
        event.slotIndex = -1
        XCTAssertTrue(registry.apply(event).isEmpty)
        XCTAssertEqual(registry.latestEvent(for: key)?.slotIndex, 1)
    }
}

final class PresentationSIM184Tests: XCTestCase {
    func testFinalPresentationPreservesBothSIMsAndDevice() throws {
        for slot in [0, 1] {
            var store = CallLifecycleStore()
            let date = Date(), uuid = UUID()
            _ = store.apply(.init(callID: "call", callUUID: uuid, generation: 1, state: .ringing, source: .agent, timestamp: date, traceID: nil, failure: nil))
            var record = CallRecord(id: "call", index: 0, direction: "incoming", state: "incoming", number: nil, startedAt: date, updatedAt: date, endedAt: nil, missed: false)
            record.slotIndex = slot; record.slotID = slot; record.sourceAgentID = "actual-device"
            let rendered = try XCTUnwrap(store.presentationRecord(from: record))
            XCTAssertEqual(rendered.slotIndex, slot)
            XCTAssertEqual(rendered.slotID, slot)
            XCTAssertEqual(rendered.sourceAgentID, "actual-device")
        }
    }
}

final class PR33NotificationTests: XCTestCase {
    func testNotificationIdentityDoesNotCrossDevicesOrGenerations() {
        let base: [AnyHashable: Any] = ["agent_id": "a", "call_id": "call", "generation": 1, "call_uuid": "u"]
        XCTAssertTrue(CallNotificationTruth.matches(base, base))
        for (key, value) in [("agent_id", "b"), ("call_id", "other"), ("call_uuid", "v")] {
            var other = base; other[key] = value
            XCTAssertFalse(CallNotificationTruth.matches(base, other))
        }
        var next = base; next["generation"] = 2
        XCTAssertFalse(CallNotificationTruth.matches(base, next))
        XCTAssertFalse(CallNotificationTruth.matches(["call_id": "call"], base))
        XCTAssertTrue(CallNotificationTruth.matches(["agent_id": "a", "call_id": "call"], base))
    }
    func testOnlyExplicitUnansweredIncomingTerminalIsMissed() {
        let now = Date()
        var call = CallRecord(id: "c", index: 0, direction: "incoming", state: "ended", number: "10086",
            startedAt: now, updatedAt: now, endedAt: now, missed: true)
        XCTAssertTrue(CallNotificationTruth.isMissed(call))
        call.connectedAt = now
        XCTAssertFalse(CallNotificationTruth.isMissed(call))
        XCTAssertFalse(CallNotificationTruth.isMissedPush(["event": "call_owner", "phase": "ended"]))
        XCTAssertTrue(CallNotificationTruth.isMissedPush(["event": "call_owner", "phase": "ended",
            "direction": "incoming", "missed": true, "notification_status": "missed"]))
    }
    func testNoticeIncludesNumberAndSIMWithoutDuplicateName() {
        XCTAssertEqual(CallNotificationTruth.body(number: "10086", callerName: "运营商", slotIndex: 1), "运营商 · 10086 · SIM 2")
        XCTAssertEqual(CallNotificationTruth.body(number: "10086", callerName: "10086", slotIndex: -1), "10086")
    }
}

final class PR33CarrierPreferenceTests: XCTestCase {
    func testDefaultUpgradeAndExplicitOptOut() {
        let name = "pr33.preferences." + UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        XCTAssertTrue(CarrierRingbackPreference.isEnabled(defaults: defaults))
        defaults.set(false, forKey: CarrierRingbackPreference.key)
        XCTAssertFalse(CarrierRingbackPreference.isEnabled(defaults: defaults))
    }
    func testReceiveOnlyNeverAuthorizesAnsweredIncomingOrEndedAudio() {
        for enabled in [false, true] {
            for outgoing in [false, true] {
                for state: CallLifecycleState in [.idle, .ringing, .connecting, .active, .ended, .failed] {
                    XCTAssertEqual(CarrierRingbackPreference.allowsReceiveOnly(enabled: enabled, outgoing: outgoing, state: state),
                        enabled && outgoing && state == .connecting)
                }
            }
        }
    }
}

@MainActor
final class RecentCallDialTargetTests: XCTestCase {
    private func record(agent: String? = "callback-phone", slot: Int? = 1) -> CallRecord {
        .init(id: "missed-callback", index: 0, direction: "incoming", state: "ended", number: "10086",
            startedAt: Date(), updatedAt: Date(), endedAt: Date(), missed: true,
            sourceAgentID: agent, slotIndex: slot)
    }
    private func slots() throws -> [AndroidSIMSlot] {
        try JSONDecoder().decode([AndroidSIMSlot].self, from: Data(#"[{"id":"card-1","label":"SIM 1","slot_index":0,"default":true},{"id":"card-2","label":"SIM 2","slot_index":1}]"#.utf8))
    }
    func testHistoricalDeviceAndPhysicalSIMAreRequired() throws {
        let slots = try slots()
        let line = try RecentCallDialTarget.resolve(call: record(), pairedIDs: ["callback-phone"], slots: slots)
        XCTAssertEqual(line.agentID, "callback-phone")
        XCTAssertEqual(line.simAccount, "card-2")
        XCTAssertTrue(line.permits(agentID: "callback-phone", slots: slots))
        XCTAssertFalse(line.permits(agentID: "dialpad-phone", slots: slots))
        XCTAssertFalse(line.permits(agentID: "callback-phone", slots: [slots[0]]))
        for call in [record(agent: nil), record(agent: "removed"), record(slot: nil), record(slot: 7)] {
            XCTAssertThrowsError(try RecentCallDialTarget.resolve(call: call, pairedIDs: ["callback-phone"], slots: slots))
        }
        XCTAssertThrowsError(try RecentCallDialTarget.resolve(call: record(), pairedIDs: ["callback-phone"], slots: slots + [slots[1]]))
        XCTAssertEqual(try RecentCallDialTarget.resolve(call: record(slot: nil), pairedIDs: ["callback-phone"], slots: [slots[0]]).simAccount, "card-1")
    }

    func testNegativeSlotFallsBackToValidLegacySlot() throws {
        let roster = try JSONDecoder().decode([AndroidSIMSlot].self, from: Data(#"[{"id":"card-2","label":"SIM 2","slot_index":1}]"#.utf8))
        var call = record(slot: -1)
        call.slotID = 1
        XCTAssertEqual(try RecentCallDialTarget.resolve(call: call, pairedIDs: ["callback-phone"], slots: roster).simAccount, "card-2")
        call.slotID = nil
        XCTAssertEqual(try RecentCallDialTarget.resolve(call: call, pairedIDs: ["callback-phone"], slots: roster).simAccount, "card-2")
        XCTAssertThrowsError(try RecentCallDialTarget.resolve(call: call, pairedIDs: ["callback-phone"], slots: roster + roster))
    }

    func testUnresolvableHistoryUsesCurrentDialSelectionWithoutHistoricalError() throws {
        let roster = try slots()
        for call in [record(agent: nil), record(agent: "removed"), record(slot: nil), record(slot: 7)] {
            XCTAssertNil(RecentCallDialTarget.resolveOrCurrentSelection(call: call,
                pairedIDs: ["callback-phone"], slots: roster))
        }
        XCTAssertNil(RecentCallDialTarget.resolveOrCurrentSelection(call: record(),
            pairedIDs: ["callback-phone"], slots: []))
        XCTAssertNil(RecentCallDialTarget.resolveOrCurrentSelection(call: record(),
            pairedIDs: ["callback-phone"], slots: roster + [roster[1]]))
        XCTAssertNil(RecentCallDialTarget.resolveOrCurrentSelection(call: record(slot: nil),
            pairedIDs: ["callback-phone"], slots: [roster[0]]))
        let original = RecentCallDialTarget.resolveOrCurrentSelection(call: record(),
            pairedIDs: ["callback-phone"], slots: roster)
        XCTAssertEqual(original?.agentID, "callback-phone")
        XCTAssertEqual(original?.simAccount, "card-2")
    }

    func testCarrierResourceEvidenceIsOptionalAndNeedsAnAnsweredOutgoingCall() throws {
        let bare = #""id":"backend","index":0,"direction":"outgoing","state":"ended","started_at":10,"updated_at":35,"ended_at":35,"missed":false"#
        func decode(_ fields: String) throws -> CallRecord {
            try JSONDecoder().decode(CallRecord.self, from: Data("{\(bare)\(fields)}".utf8))
        }
        XCTAssertFalse(try decode("").endedWithBearerFailure)
        XCTAssertFalse(try decode(#","connected_at":14,"carrier_resource_unavailable":"510""#).endedWithBearerFailure)
        XCTAssertFalse(try decode(#","carrier_resource_unavailable":true"#).endedWithBearerFailure)
        let actual = try decode(#","connected_at":14,"carrier_resource_unavailable":true"#)
        XCTAssertTrue(actual.endedWithBearerFailure)
        XCTAssertEqual(actual.connectedDuration, 21)
        let scoped = actual.scopedHistory(to: "agent")
        XCTAssertTrue(scoped.endedWithBearerFailure)
        XCTAssertTrue(try JSONDecoder().decode(CallRecord.self, from: JSONEncoder().encode(scoped)).endedWithBearerFailure)
        XCTAssertTrue(try decode("").scopedHistory(to: "agent").preservingHistoryEvidence(from: scoped).endedWithBearerFailure)
        var incoming = record()
        incoming.carrierResourceUnavailable = true
        incoming.connectedAt = Date()
        incoming.missed = false
        XCTAssertFalse(incoming.endedWithBearerFailure)
    }

    func testCarrierInterruptionRequiresTheLiveOwnedCallAndTheOriginalCard() throws {
        let roster = try slots()
        let key = DeviceCallKey(agentID: "phone", callID: "dial", generation: 3)
        let uuid = UUID()
        let origin = CarrierInterruption.Origin(number: "10000", agentID: key.agentID, account: "card-2", slots: roster)
        let route = LockedDeviceCallRoute(key: key, transport: .vowlan, systemUUID: uuid, dialOrigin: origin)
        func offer(id: UUID? = nil, generation: UInt64 = 3, state: CallLifecycleState = .active,
                   source: CallLifecycleSource = .agent, local: Bool = false, agent: String = "phone",
                   transport: CallTransport = .vowlan, direction: String = "outgoing",
                   confirmed: Bool = true, slot: Int = 1) -> CarrierInterruption? {
            let previous = CallLifecycleSnapshot(callID: key.callID, callUUID: id ?? uuid, generation: generation,
                state: state, source: .agent, timestamp: Date(), traceID: nil, failure: nil)
            let event = DeviceCallEvent(agentID: agent, callID: "android", state: .ended, transport: transport,
                transportEpoch: 1, number: "10086", direction: direction, slotIndex: slot, bearerFailure: confirmed)
            return route.interruption(for: event, previous: previous, source: source, locallyEnded: local)
        }
        let retry = try XCTUnwrap(offer())
        XCTAssertEqual(retry.id, uuid)
        XCTAssertEqual(retry.origin.number, "10000", "never substitute the terminal event's number")
        XCTAssertEqual(retry.line?.simAccount, "card-2")
        XCTAssertTrue(retry.permits(agentID: "phone", slots: roster.reversed()))
        XCTAssertFalse(retry.permits(agentID: "second", slots: roster))
        XCTAssertFalse(retry.permits(agentID: "phone", slots: []))
        XCTAssertFalse(retry.permits(agentID: "phone", slots: roster + [roster[1]]))
        let changed = try JSONDecoder().decode([AndroidSIMSlot].self,
            from: Data(#"[{"id":"other-card","label":"SIM 2","slot_index":1}]"#.utf8))
        XCTAssertFalse(retry.permits(agentID: "phone", slots: changed))
        XCTAssertNil(offer(slot: 0)?.line)
        XCTAssertFalse(retry.isCurrent(at: retry.offeredAt.addingTimeInterval(90)))
        XCTAssertFalse(retry.isCurrent(at: retry.offeredAt.addingTimeInterval(-1)))
        XCTAssertNil(offer(id: UUID()))
        XCTAssertNil(offer(generation: 4))
        XCTAssertNil(offer(state: .connecting))
        XCTAssertNil(offer(state: .ended))
        XCTAssertNil(offer(state: .ending))
        XCTAssertNil(offer(source: .app))
        XCTAssertNil(offer(local: true))
        XCTAssertNil(offer(agent: "second"))
        XCTAssertNil(offer(transport: .bluetooth))
        XCTAssertNil(offer(transport: .cloud))
        XCTAssertNil(offer(direction: "incoming"))
        XCTAssertNil(offer(confirmed: false))
    }

    func testCallbackDispatchIgnoresDialpadDeviceAndRevalidatesSIMBeforeSending() async throws {
        let defaults = UserDefaults.standard
        let keys = ["airsim.paired-android-devices.v1", "airsim.forgotten-android-devices.v1",
            "airsim.sms-pairing-revision.v1", "airsim.sim-account.callback-phone", "airsim.sim-account.dialpad-phone"]
        let saved = keys.map { defaults.object(forKey: $0) }
        let mode = ConnectionModePreference.selected(), binding = AndroidAgentBindingPreference.selected()
        let last = CloudAgentTargetStore.last()
        defer {
            for (key, value) in zip(keys, saved) { defaults.set(value, forKey: key) }
            ConnectionModePreference.set(mode); AndroidAgentBindingPreference.set(binding)
            if let last { CloudAgentTargetStore.remember(last) } else { CloudAgentTargetStore.forget() }
        }
        ConnectionModePreference.set(.cloud); AndroidAgentBindingPreference.set("dialpad-phone")
        PairedAndroidDeviceStore.allowPairing("callback-phone")
        PairedAndroidDeviceStore.remember(.init(id: "callback-phone", deviceName: "Callback Phone", agentKind: "android"))
        PairedAndroidDeviceStore.allowPairing("dialpad-phone")
        PairedAndroidDeviceStore.remember(.init(id: "dialpad-phone", deviceName: "Dialpad Phone", agentKind: "android"))
        func status(_ removed: Bool) throws -> CloudAgentStatus {
            try JSONDecoder().decode(CloudAgentStatus.self, from: Data("""
            {"cloud_online":true,"capabilities":{"agent_command_routing":1},"agents":[
              {"agent_id":"callback-phone","cloud_online":true,"sim_slots":\(removed ? "[]" : #"[{"id":"card-1","label":"SIM 1","slot_index":0,"default":true},{"id":"card-2","label":"SIM 2","slot_index":1}]"#)},
              {"agent_id":"dialpad-phone","cloud_online":true,"sim_slots":[{"id":"other","label":"SIM 1","slot_index":0}]}]}
            """.utf8))
        }
        var response = try status(false)
        var submitted: [(String, String?, String)] = []
        let callKit = CallKitController(observesSystemCallbacks: false)
        let model = AppModel(audioController: AudioSessionController(toneOutput: FixtureToneOutput()),
            callKitController: callKit, cloudStatusFetcher: { response },
            cloudOutgoingStarter: { number, target, _, sim in
                submitted.append((target.agentID, sim, number))
                throw URLError(.notConnectedToInternet)
            })
        defer { model.stop() }
        callKit.setEnabled(false) // Exercise app fallback without a system/real outgoing call.
        _ = await model.refreshCloudStatusForDiagnostics()
        model.selectSIMSlot("card-1", for: "callback-phone")
        let line = try XCTUnwrap(model.recentCallDialTarget(for: record()))
        model.numberInput = "10086"
        await model.dial(line: line)
        XCTAssertEqual(submitted.count, 1)
        XCTAssertEqual(submitted.first?.0, "callback-phone")
        XCTAssertEqual(submitted.first?.1, "card-2")
        XCTAssertEqual(submitted.first?.2, "10086")
        XCTAssertEqual(AndroidAgentBindingPreference.selected(), "dialpad-phone")
        response = try status(true)
        _ = await model.refreshCloudStatusForDiagnostics()
        model.numberInput = "10086"
        await model.dial(line: line)
        XCTAssertEqual(submitted.count, 2, "A removed historical SIM uses the current dial-pad selection before submission")
        XCTAssertEqual(submitted.last?.0, "dialpad-phone")
        XCTAssertEqual(submitted.last?.1, "other")
        model.selectSIMSlot("other", for: "dialpad-phone")
        for history in [record(agent: nil), record(agent: "removed-phone"), record()] {
            let fallback = model.recentCallDialTarget(for: history)
            XCTAssertNil(fallback)
            let before = submitted.count
            model.numberInput = "10086"
            await model.dial(line: fallback)
            XCTAssertEqual(submitted.count, before + 1)
            XCTAssertEqual(submitted.last?.0, "dialpad-phone")
            XCTAssertEqual(submitted.last?.1, "other")
            XCTAssertEqual(submitted.last?.2, "10086")
        }
    }
}
