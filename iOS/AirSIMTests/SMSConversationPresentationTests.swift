import XCTest
@testable import AirSIM

final class SMSConversationPresentationTests: XCTestCase {
    private func received(_ delivery: String, device: String? = "redmi", slot: String? = "SIM 2",
                          sub: Int? = 42, number: String? = "+86 138-0000-0002") -> SMSMessage {
        SMSMessage(sender: "10086", content: "同一内容", code: nil, timestamp: Date(timeIntervalSince1970: 10),
            deliveryID: delivery, direction: .incoming, sourceAgentID: device, simSlot: slot,
            simSubID: sub, simNumber: number, simCarrier: "测试运营商")
    }

    private let first = SMSReplyLine(agentID: "redmi", accountID: "account-A", number: "13800000001",
                                     subID: 1, slot: "SIM 1")
    private let second = SMSReplyLine(agentID: "redmi", accountID: "account-B", number: "13800000002",
                                      subID: 42, slot: "SIM 2")

    func testRedmi10000ReplyAndUnidentifiedReceiptUseOneTimelineAndKeepBothIDs() {
        let sent = SMSMessage(sender: "10000", content: "查询", code: nil, timestamp: Date(timeIntervalSince1970: 10),
                              deliveryID: nil, direction: .outgoing, sourceAgentID: first.agentID,
                              simSlot: first.slot, simSubID: first.subID, simNumber: first.number)
        let reply = SMSMessage(sender: "10000", content: "回执", code: nil, timestamp: Date(timeIntervalSince1970: 11),
                               deliveryID: "carrier-1", direction: .incoming, sourceAgentID: first.agentID)
        var mu300 = reply
        mu300.sourceAgentID = "mu300"
        mu300.simSlot = "SIM 1"
        for rows in [[reply, sent, mu300], [mu300, sent, reply]] {
            let index = SMSConversationIndex(rows)
            XCTAssertEqual(index.groups.count, 2)
            XCTAssertEqual(index.groups[sent.conversationKey], [sent, reply])
            XCTAssertEqual(index.groups[mu300.conversationKey], [mu300])
            XCTAssertEqual(index.resolved(reply.conversationKey), sent.conversationKey)
            XCTAssertEqual(index.notification(sender: "10000", messageID: reply.id), sent.conversationKey)
            XCTAssertEqual(index.notification(sender: "10000", messageID: mu300.id), mu300.conversationKey)
            XCTAssertNil(index.notification(sender: "10000", messageID: nil))
            XCTAssertEqual(index.groups[sent.conversationKey]?.last?.simDeliveryLabel, "接收于 SIM 未知")
        }
        let pair = SMSConversationIndex([sent, reply])
        XCTAssertEqual(pair.notification(sender: "10000", messageID: nil), sent.conversationKey)
        XCTAssertEqual(SMSReplyLine.suggested(in: [sent, reply], candidates: [first]), first)
        XCTAssertNil(SMSReplyLine.suggested(in: [sent, reply], candidates: [second, first]))
        XCTAssertNil(SMSReplyLine.suggested(in: [sent, reply], candidates: [second]))
        XCTAssertNil(SMSReplyLine.suggested(in: [reply], candidates: [first]))
    }

    func testIncompleteSMSNeverCrossesDevicesOrConflictingCards() {
        let known = received("a")
        let partial = received("b", slot: nil, number: nil)
        let unknown = received("c", slot: nil, sub: nil, number: nil)
        let old = received("d", device: nil, slot: nil, sub: nil, number: nil)
        let unique = SMSConversationIndex([old, unknown, partial, known])
        XCTAssertEqual(unique.groups.count, 2)
        XCTAssertEqual(unique.groups[known.conversationKey]?.count, 3)
        XCTAssertEqual(unique.groups[old.conversationKey], [old])
        let additional = received("e", slot: first.slot, sub: first.subID, number: first.number)
        let dual = SMSConversationIndex([additional, partial, unknown, known])
        XCTAssertEqual(dual.groups.count, 3)
        XCTAssertEqual(dual.groups[unknown.conversationKey], [unknown])
        XCTAssertEqual(dual.groups[known.conversationKey]?.count, 2)
        XCTAssertEqual(dual.notification(sender: unknown.sender, messageID: unknown.id), unknown.conversationKey)
        let replacement = received("f", number: "13900000001")
        let reused = SMSConversationIndex([known, partial, replacement, unknown])
        XCTAssertEqual(reused.groups.count, 4)
        let slotOnly = received("g", sub: nil, number: nil)
        XCTAssertEqual(SMSConversationIndex([known, slotOnly]).groups.count, 2)
        XCTAssertEqual(SMSConversationIndex([unknown]).groups[unknown.conversationKey], [unknown])
    }

    func testConversationKeySeparatesPhonesCardsAndUnknownHistory() {
        let card1 = received("a", slot: "SIM 1", sub: 1, number: first.number)
        let card2 = received("b")
        let other = received("b", device: "samsung")
        let noSIM = received("legacy", slot: nil, sub: nil, number: nil)
        let rows = [card1, card2, other, noSIM]
        let groups = Dictionary(grouping: rows, by: \.conversationKey)
        XCTAssertEqual(groups.count, 4)
        XCTAssertEqual(groups[card2.conversationKey]?.map(\.id), [card2.id])
        XCTAssertEqual(rows.filter { $0.conversationKey != card2.conversationKey }, [card1, other, noSIM])
        XCTAssertNotEqual(received("legacy1", slot: "SIM 1", sub: nil, number: nil).conversationKey,
                          received("legacy2", sub: nil, number: nil).conversationKey)
        XCTAssertNotEqual(received("a", sub: 1, number: nil).conversationKey,
                          received("b", sub: 42, number: nil).conversationKey)
    }

    func testNumberMovesAcrossSlotsButNewOccupantDoesNotInheritThread() {
        let incoming = received("a")
        let moved = received("b", slot: "SIM 1", number: "008613800000002")
        let replacement = received("c", sub: 43, number: "13900000002")
        XCTAssertEqual(incoming.conversationKey, moved.conversationKey)
        XCTAssertEqual(incoming.conversationKey, second.conversation(with: incoming.sender))
        XCTAssertNotEqual(incoming.conversationKey, replacement.conversationKey)
        XCTAssertNotEqual(incoming.conversationKey, received("x", number: "****0002").conversationKey)
        XCTAssertEqual(incoming.conversationKey, received("x", number: "13800000002").conversationKey)
        XCTAssertEqual(incoming.simSlot, "SIM 2")
    }

    func testReplyUsesOriginalDeviceAndLineRegardlessOfOrderAndDefault() {
        let incoming = received("a")
        let other = SMSReplyLine(agentID: "samsung", accountID: "account-B", number: second.number,
                                 subID: 42, slot: "SIM 2")
        XCTAssertEqual(SMSReplyLine.suggested(for: incoming, candidates: [other, first, second]), second)
        XCTAssertEqual(SMSReplyLine.suggested(for: received("b", number: nil), candidates: [second, first]), second)
        XCTAssertEqual(SMSReplyLine.suggested(for: received("c", sub: nil), candidates: [first, second]), second)
        XCTAssertNil(SMSReplyLine.suggested(for: incoming, candidates: [other, first]))
        let moved = SMSReplyLine(agentID: "redmi", accountID: "new", number: second.number, subID: 42, slot: "SIM 1")
        XCTAssertEqual(SMSReplyLine.suggested(for: incoming, candidates: [moved]), moved)
    }

    func testReplyNeverGuessesOnConflictsDuplicatesOrUnknownDevice() {
        let candidates = [first, second]
        XCTAssertNil(SMSReplyLine.suggested(for: received("a", device: nil), candidates: candidates))
        XCTAssertNil(SMSReplyLine.suggested(for: received("b", sub: 1), candidates: candidates))
        XCTAssertNil(SMSReplyLine.suggested(for: received("c", number: "13900000002"), candidates: candidates))
        XCTAssertNil(SMSReplyLine.suggested(for: received("d"), candidates: [second, second]))
        XCTAssertNil(SMSReplyLine.suggested(for: received("e", slot: nil, sub: nil, number: nil), candidates: candidates))
        XCTAssertNil(SMSReplyLine.suggested(for: received("f", slot: "1", sub: nil, number: nil), candidates: candidates))
        XCTAssertEqual(SMSReplyLine.suggested(for: received("g", sub: nil, number: nil), candidates: candidates), second)
    }

    func testNotificationOpensOnlyTheExactConversation() {
        let firstSMS = received("a", slot: "SIM 1", sub: 1, number: first.number)
        let secondSMS = received("b")
        let rows = [firstSMS, secondSMS, received("b", device: "samsung")]
        XCTAssertEqual(SMSConversationKey.notification(sender: "10086", messageID: secondSMS.id, in: rows),
                       secondSMS.conversationKey)
        XCTAssertNil(SMSConversationKey.notification(sender: "10086", messageID: "deleted", in: rows))
        XCTAssertNil(SMSConversationKey.notification(sender: "10086", messageID: nil, in: rows))
        XCTAssertEqual(SMSConversationKey.notification(sender: "10086", messageID: nil, in: [firstSMS]),
                       firstSMS.conversationKey)
    }

    private let english = Locale(identifier: "en_US")

    private func calendar(_ zone: String = "UTC") -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: zone)!
        return calendar
    }

    private func date(
        _ year: Int = 2026, _ month: Int = 10, _ day: Int = 28,
        _ hour: Int = 12, _ minute: Int = 0, _ second: Int = 0,
        calendar: Calendar? = nil
    ) -> Date {
        (calendar ?? self.calendar()).date(from: DateComponents(
            year: year, month: month, day: day, hour: hour, minute: minute, second: second
        ))!
    }

    private func message(
        _ id: String, at timestamp: Date,
        direction: SMSDirection? = .incoming, source: String? = nil
    ) -> SMSMessage {
        SMSMessage(sender: "test-sender", content: "same synthetic payload", code: nil,
                   timestamp: timestamp, deliveryID: id, direction: direction, sourceAgentID: source)
    }

    private func formatted(_ date: Date, template: String, calendar: Calendar, locale: Locale) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.setLocalizedDateFormatFromTemplate(template)
        return formatter.string(from: date)
    }

    private func shortTime(_ date: Date, calendar: Calendar, locale: Locale) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }

    func testDeliveryLabelFollowsPresentationLanguage() {
        var incoming = message("incoming", at: date())
        incoming.simSlot = "SIM 2"
        XCTAssertEqual(SMSConversationPresentation.deliveryLabel(incoming, english: true), "Received on SIM 2")
        XCTAssertEqual(SMSConversationPresentation.deliveryLabel(incoming, english: false), "接收于 SIM 2")
        var outgoing = message("outgoing", at: date(), direction: .outgoing)
        outgoing.simSlot = "SIM 1"
        XCTAssertEqual(SMSConversationPresentation.deliveryLabel(outgoing, english: true), "Via SIM 1")
        outgoing.simSlot = nil
        XCTAssertEqual(SMSConversationPresentation.deliveryLabel(outgoing, english: true), "Via Unknown SIM")
    }

    func testDeliveryLabelIncludesVerifiedSIMAndDeviceMetadata() {
        var incoming = message("incoming-metadata", at: date(), source: "agent-a")
        incoming.simSlot = "SIM 1"
        let metadata = SMSDeliveryMetadata(
            carrierName: "中国移动", number: "+8613800138000", deviceName: "OnePlus A6000"
        )
        XCTAssertEqual(
            SMSConversationPresentation.deliveryLabel(incoming, english: false,
                metadata: metadata),
            "接收于 SIM 1 · 中国移动 · +8613800138000 · OnePlus A6000"
        )
        XCTAssertEqual(
            SMSConversationPresentation.deliveryLabel(incoming, english: true,
                metadata: metadata),
            "Received on SIM 1 · 中国移动 · +8613800138000 · OnePlus A6000"
        )
    }

    func testDeliveryLabelDoesNotInventMetadataWhenRosterIsUnavailable() {
        var incoming = message("incoming-unscoped", at: date())
        incoming.simSlot = "SIM 1"
        XCTAssertEqual(
            SMSConversationPresentation.deliveryLabel(incoming, english: false, metadata: nil),
            "接收于 SIM 1"
        )
    }

    func testEmptyAndSingleMessageTimeline() {
        XCTAssertEqual(SMSConversationPresentation.timeline([]), [])
        let sms = message("single", at: date())
        XCTAssertEqual(SMSConversationPresentation.timeline([sms]), [
            SMSTimelineItem(message: sms, showsTimestamp: true, showsTail: true)
        ])
    }

    func testChronologicalOrderUsesExistingIDToBreakTimestampTies() {
        let a = message("a", at: date())
        let b = message("b", at: date())
        let earlier = message("z", at: date().addingTimeInterval(-1))
        XCTAssertEqual(SMSConversationPresentation.timeline([b, a, earlier]).map(\.id),
                       [earlier.id, a.id, b.id])
    }

    func testTimestampGapThresholdAndTailGroupBoundaries() {
        let start = date()
        let messages = [
            message("a", at: start),
            message("b", at: start.addingTimeInterval(299)),
            message("c", at: start.addingTimeInterval(599)),
            message("d", at: start.addingTimeInterval(900))
        ]
        let items = SMSConversationPresentation.timeline(messages, calendar: calendar())
        XCTAssertEqual(items.map(\.showsTimestamp), [true, false, true, true])
        XCTAssertEqual(items.map(\.showsTail), [false, true, true, true])
    }

    func testDayChangeStartsGroupEvenBelowFiveMinutes() {
        let messages = [
            message("a", at: date(2026, 10, 27, 23, 59)),
            message("b", at: date(2026, 10, 28, 0, 0))
        ]
        let items = SMSConversationPresentation.timeline(messages, calendar: calendar())
        XCTAssertEqual(items.map(\.showsTimestamp), [true, true])
        XCTAssertEqual(items.map(\.showsTail), [true, true])
    }

    func testDirectionChangesCloseRunsAndLegacyDirectionIsIncoming() {
        let start = date()
        let directions: [SMSDirection?] = [nil, .incoming, .outgoing, .outgoing, .incoming]
        let messages = directions.enumerated().map {
            message("\($0.offset)", at: start.addingTimeInterval(Double($0.offset)), direction: $0.element)
        }
        let items = SMSConversationPresentation.timeline(messages, calendar: calendar())
        XCTAssertEqual(items.map(\.showsTimestamp), [true, false, false, false, false])
        XCTAssertEqual(items.map(\.showsTail), [false, true, false, true, true])
    }

    func testTimelineUsesInjectedTimezoneForDayBoundaries() {
        let messages = [
            message("a", at: date(2026, 10, 28, 6, 59)),
            message("b", at: date(2026, 10, 28, 7, 0))
        ]
        XCTAssertEqual(SMSConversationPresentation.timeline(messages, calendar: calendar()).map(\.showsTimestamp),
                       [true, false])
        XCTAssertEqual(SMSConversationPresentation.timeline(messages, calendar: calendar("America/Los_Angeles"))
            .map(\.showsTimestamp), [true, true])
    }

    func testTodayAndYesterdayLabelsUseInjectedNow() {
        let now = date()
        let yesterday = date(2026, 10, 27)
        let todayLabel = SMSConversationPresentation.timestamp(now, relativeTo: now,
                                                              calendar: calendar(), locale: english)
        let yesterdayLabel = SMSConversationPresentation.timestamp(yesterday, relativeTo: now,
                                                                  calendar: calendar(), locale: english)
        XCTAssertEqual(todayLabel, "Today \(shortTime(now, calendar: calendar(), locale: english))")
        XCTAssertEqual(yesterdayLabel, "Yesterday \(shortTime(yesterday, calendar: calendar(), locale: english))")
    }

    func testPrecedingSixDaysUseWeekdayAndSevenDaysUseMonthDay() {
        let now = date()
        let cal = calendar()
        for offset in 2...7 {
            let earlier = cal.date(byAdding: .day, value: -offset, to: now)!
            let template = offset <= 6 ? "EEEE" : "MMMd"
            let expected = "\(formatted(earlier, template: template, calendar: cal, locale: english)) \(shortTime(earlier, calendar: cal, locale: english))"
            XCTAssertEqual(SMSConversationPresentation.timestamp(earlier, relativeTo: now, calendar: cal, locale: english),
                           expected, "day offset \(offset)")
        }
    }

    func testOlderSameYearAndPreviousYearUseLocalizedDatesAndShortTime() {
        let cal = calendar()
        for (earlier, template) in [(date(2026, 3, 2), "MMMd"), (date(2025, 3, 2), "yMMMd")] {
            for locale in [english, Locale(identifier: "zh_CN"), Locale(identifier: "en_GB")] {
                let expected = "\(formatted(earlier, template: template, calendar: cal, locale: locale)) \(shortTime(earlier, calendar: cal, locale: locale))"
                XCTAssertEqual(SMSConversationPresentation.timestamp(earlier, relativeTo: date(), calendar: cal, locale: locale), expected)
            }
        }
    }

    func testRelativeLabelsAreLocalized() {
        let locale = Locale(identifier: "zh_CN")
        let cal = calendar()
        let now = date()
        XCTAssertEqual(SMSConversationPresentation.timestamp(now, relativeTo: now, calendar: cal, locale: locale),
                       "今天 \(shortTime(now, calendar: cal, locale: locale))")
        let yesterday = cal.date(byAdding: .day, value: -1, to: now)!
        XCTAssertEqual(SMSConversationPresentation.timestamp(yesterday, relativeTo: now, calendar: cal, locale: locale),
                       "昨天 \(shortTime(yesterday, calendar: cal, locale: locale))")
    }

    func testTimezoneChangesRelativeDayAndFormatterConfiguration() {
        let now = date(2026, 10, 28, 7, 30)
        let earlier = date(2026, 10, 28, 6, 30)
        for (cal, label) in [(calendar(), "today"), (calendar("America/Los_Angeles"), "yesterday"), (calendar(), "today")] {
            let expected = "\(label) \(shortTime(earlier, calendar: cal, locale: english))"
            XCTAssertEqual(SMSConversationPresentation.timestamp(earlier, relativeTo: now, calendar: cal, locale: english).lowercased(),
                           expected.lowercased())
        }
    }

    func testDSTYesterdayIsCalendarDayNotTwentyFourHours() {
        let cal = calendar("America/Los_Angeles")
        for (now, earlier) in [
            (date(2026, 3, 9, 0, 15, calendar: cal), date(2026, 3, 8, 0, 15, calendar: cal)),
            (date(2026, 11, 2, 0, 15, calendar: cal), date(2026, 11, 1, 0, 15, calendar: cal))
        ] {
            XCTAssertNotEqual(now.timeIntervalSince(earlier), 86_400)
            let expected = "yesterday \(shortTime(earlier, calendar: cal, locale: english))"
            XCTAssertEqual(SMSConversationPresentation.timestamp(earlier, relativeTo: now, calendar: cal, locale: english).lowercased(),
                           expected.lowercased())
        }
    }

    func testSelectionRequiresBeginAndZeroSelectionStaysActive() {
        var selection = SMSMessageSelection()
        selection.toggle("ignored")
        XCTAssertEqual(selection, SMSMessageSelection())
        selection.begin(with: "trigger")
        XCTAssertTrue(selection.isSelecting)
        XCTAssertEqual(selection.selectedIDs, ["trigger"])
        selection.toggle("trigger")
        XCTAssertTrue(selection.isSelecting)
        XCTAssertTrue(selection.selectedIDs.isEmpty)
        selection.toggle("next")
        XCTAssertEqual(selection.selectedIDs, ["next"])
        selection.cancel()
        XCTAssertEqual(selection, SMSMessageSelection())
    }

    func testBeginReplacesPreviousSelection() {
        var selection = SMSMessageSelection()
        selection.begin(with: "old")
        selection.toggle("another")
        selection.begin(with: "new")
        XCTAssertEqual(selection.selectedIDs, ["new"])
    }

    func testReconcileRemovesDisappearedIDsWithoutSelectingArrivalsOrExiting() {
        let kept = message("kept", at: date())
        let arrival = message("arrival", at: date())
        var selection = SMSMessageSelection()
        selection.begin(with: kept.id)
        selection.toggle("removed")
        selection.reconcile(with: [kept, arrival])
        XCTAssertEqual(selection.selectedIDs, [kept.id])
        selection.reconcile(with: [arrival])
        XCTAssertTrue(selection.isSelecting)
        XCTAssertTrue(selection.selectedIDs.isEmpty)
        selection.cancel()
        selection.reconcile(with: [kept, arrival])
        XCTAssertEqual(selection, SMSMessageSelection())
    }

    func testIdenticalPayloadsFromDifferentSourcesRemainIndependentlySelectable() {
        let first = message("shared", at: date(), source: "first")
        let second = message("shared", at: date(), source: "second")
        XCTAssertNotEqual(first.id, second.id)
        var selection = SMSMessageSelection()
        selection.begin(with: first.id)
        XCTAssertEqual(selection.selectedMessages(in: [second, first]), [first])
        selection.reconcile(with: [second])
        XCTAssertTrue(selection.selectedIDs.isEmpty)
        XCTAssertTrue(selection.selectedMessages(in: [second]).isEmpty)
    }

    func testSelectedMessagesUseExactExistingIDsAndChronologicalSharingOrder() {
        let late = message("late", at: date().addingTimeInterval(60))
        let tieB = message("b", at: date())
        let tieA = message("a", at: date())
        let unselected = message("other", at: date().addingTimeInterval(-60))
        var selection = SMSMessageSelection()
        selection.begin(with: late.id)
        selection.toggle(tieB.id)
        selection.toggle(tieA.id)
        selection.toggle("missing")
        XCTAssertEqual(selection.selectedMessages(in: [late, tieB, unselected, tieA]), [tieA, tieB, late])
    }
}

final class SMSSubmissionFeedbackTests: XCTestCase {
    func testUnknownReceiptKeepsOriginalDeviceWideProtectionDeadline() {
        let start = Date(timeIntervalSince1970: 1_000)
        let first = SMSSubmissionFeedback.make(
            detail: "SMS submission not confirmed; check recipient before retrying; no automatic resend",
            recipient: "10010", startedAt: start, now: start.addingTimeInterval(70))
        XCTAssertEqual(first.kind, .uncertain)
        XCTAssertEqual(first.remainingSeconds(at: start.addingTimeInterval(70)), 50)
        XCTAssertTrue(first.isVisible(for: "10086", at: start.addingTimeInterval(70)))
        let blocked = SMSSubmissionFeedback.make(
            detail: "previous SMS outcome unknown; check recipient before retrying after two minutes",
            recipient: "10010", startedAt: start.addingTimeInterval(80),
            now: start.addingTimeInterval(81), previous: first)
        XCTAssertEqual(blocked.retryAfter, first.retryAfter)
        XCTAssertEqual(first.remainingSeconds(at: start.addingTimeInterval(121)), 0)
        XCTAssertTrue(first.isVisible(for: "10010", at: start.addingTimeInterval(121)))
        XCTAssertFalse(first.isVisible(for: "10086", at: start.addingTimeInterval(121)))
        XCTAssertEqual(first.kind, .uncertain, "Expiry is not evidence of delivery")
    }

    func testAndroidUncertaintyDoesNotInheritMU300ProtectionPolicy() {
        let now = Date()
        let feedback = SMSSubmissionFeedback.make(detail: "短信发送结果尚未确认", recipient: "10010", startedAt: now, now: now)
        XCTAssertEqual(feedback.kind, .uncertain)
        XCTAssertNil(feedback.retryAfter)
        XCTAssertTrue(feedback.message.contains("草稿已保留"))
    }

    func testOldClientProtectionAndUnknownEnglishErrorsUseChinese() {
        let now = Date(timeIntervalSince1970: 1_000)
        let protected = SMSSubmissionFeedback.make(
            detail: "previous SMS outcome unknown; check recipient before retrying after two minutes",
            recipient: "10010", startedAt: now, now: now)
        XCTAssertEqual(protected.remainingSeconds(at: now), 120)
        XCTAssertTrue(protected.message.contains("不会自动重发"))
        let unknown = SMSSubmissionFeedback.make(detail: "unexpected transport error", recipient: "10010", startedAt: now, now: now)
        XCTAssertFalse(unknown.message.contains("transport"))
        XCTAssertNil(unknown.retryAfter)
    }
}
