import Foundation
var checks = 0
func check(_ value: @autoclosure () -> Bool, _ message: String) {
    checks += 1
    precondition(value(), message)
}
func sms(_ source: String?, _ delivery: String = "delivery-1", sim: String? = nil) -> SMSMessage {
    SMSMessage(sender: "fixture", content: "same text", code: nil, timestamp: Date(timeIntervalSince1970: 100),
        deliveryID: delivery, direction: .incoming, sourceAgentID: source, simSlot: sim)
}
func withStore(_ body: (LocalHistoryStore, URL) -> Void) {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url) }
    body(LocalHistoryStore(directoryURL: url), url)
}
withStore { store, path in
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    let response = #"[{"sender":"fixture","content":"test\u0000","timestamp":"2026-12-15T11:00:00Z","delivery_id":"backfill","received_at_ms":1797332400000},{"sender":"fixture","content":"new","timestamp":"2026-12-14T11:00:00Z","delivery_id":"fresh","received_at_ms":1797465600000}]"#
    let batch = try! decoder.decode([SMSMessage].self, from: Data(response.utf8))
    let stored = store.ingestMessages(batch)!
    check(stored.acceptedMessageIDs == Set(batch.map(\.id)), "quiet backfill can be acknowledged after saving")
    check(stored.messages.first?.content == "test", "history remains in carrier time order and trims NUL padding")
    let alerts = stored.newMessages.filter {
        SMSAlertFreshness.shouldAlert(timestamp: $0.timestamp, receivedAtMS: $0.receivedAtMS,
                                      now: Date(timeIntervalSince1970: 1_797_465_601))
    }
    check(alerts.map(\.deliveryID) == ["fresh"], "backfill stays in history and the late carrier receipt alerts")
    var repeatPush = batch[0]
    repeatPush.receivedAtMS = nil
    check(store.ingestMessages([repeatPush])?.newMessages.isEmpty == true, "a second transport remains silent")
    let reloaded = LocalHistoryStore(directoryURL: path).loadMessages()
    check(reloaded.map(\.receivedAtMS) == batch.map(\.receivedAtMS), "receipt survives padding cleanup, legacy push and restart")
    check(reloaded.sorted { $0.receiptDate > $1.receiptDate }.first?.deliveryID == "fresh",
          "an old send time cannot crowd a new SMS out of a limited alert batch")
}
for order in [[sms("A", sim: "SIM 2"), sms("A")], [sms("A"), sms("A", sim: "SIM 2")]] {
    withStore { store, path in
        for message in order { check(store.saveMessages([message]), "write") }
        let reopened = LocalHistoryStore(directoryURL: path)
        check(reopened.loadMessages().count == 1, "delivery deduplicates")
        check(reopened.loadMessages().first?.simSlot == "SIM 2", "SIM survives either delivery order and restart")
        check(reopened.loadMessages().first?.sourceAgentID == "A", "preserve authenticated source")
    }
}
withStore { store, _ in
    check(store.saveMessages([sms("A"), sms("B"), sms(nil), sms("A", "different-delivery")]), "write distinct sources")
    check(store.loadMessages().count == 4, "same body and delivery ID must not merge different producers")
    check(store.deleteMessages(ids: [sms("A").id], from: store.loadMessages()), "delete A")
    check(store.saveMessages([sms("A"), sms("B")]), "redelivery")
    check(store.loadMessages().count == 3, "tombstone stays scoped to A")
}

for order in [[sms(nil), sms("A", sim: "SIM 2")], [sms("A", sim: "SIM 2"), sms(nil)]] {
    withStore { store, path in
        let first = store.ingestMessages([order[0]], legacySourceAgentID: "A")!
        check(first.newMessages.count == 1, "first delivery notifies once")
        let second = LocalHistoryStore(directoryURL: path).ingestMessages([order[1]], legacySourceAgentID: "A")!
        check(second.messages.count == 1, "legacy alias merges either arrival order")
        check(second.messages[0].sourceAgentID == "A", "alias upgrades rather than erases producer")
        check(second.messages[0].simSlot == "SIM 2", "metadata enrichment")
        check(second.newMessages.isEmpty, "migration does not notify twice")
        check(WatchSMSPolicy.permits(sourceAgentID: second.messages[0].sourceAgentID,
                                    selectedAgentID: "A", pairedIDs: ["A"]), "Watch remains visible and device scoped")
        check(store.unreadMessageIDs(in: second.messages).count == 1, "no duplicate unread badge")
        let again = store.ingestMessages(order, legacySourceAgentID: "A")!
        check(again.messages.count == 1 && again.newMessages.isEmpty, "repeated deliveries stay idempotent")
    }
}
withStore { store, path in
    _ = store.saveMessages([sms(nil)])
    check(store.markMessagesRead([sms(nil)]), "read legacy")
    let migrated = store.ingestMessages([sms("A")], legacySourceAgentID: "A")!
    let reopened = LocalHistoryStore(directoryURL: path)
    check(reopened.unreadMessageIDs(in: migrated.messages).isEmpty, "read state persists through scoped migration and restart")
    check(reopened.deleteMessages(ids: [sms("A").id], from: migrated.messages), "delete migrated SMS")
    let redelivery = reopened.ingestMessages([sms("A"), sms(nil)], legacySourceAgentID: "A")!
    check(redelivery.messages.isEmpty, "canonical deletion also suppresses alias in same transaction")
    check(reopened.ingestMessages([sms(nil)], legacySourceAgentID: "A")!.messages.isEmpty,
          "late legacy-only push does not resurrect a deleted canonical record")
    check(redelivery.acceptedMessageIDs.contains(sms("A").id), "deleted wire delivery may ACK after tombstone is durable")
}
withStore { store, path in
    _ = store.saveMessages([sms(nil)])
    check(store.deleteMessages(ids: [sms(nil).id], from: store.loadMessages()), "delete old legacy SMS")
    let outcome = LocalHistoryStore(directoryURL: path).ingestMessages([sms("A")], legacySourceAgentID: "A")!
    check(outcome.messages.isEmpty && outcome.newMessages.isEmpty, "deleted legacy is not resurrected by scoped sync")
    check(outcome.acceptedMessageIDs == [sms("A").id], "ACK exact scoped wire result")
    check(store.ingestMessages([sms("B")])!.messages.count == 1, "deletion never spreads to another device")
}
withStore { store, _ in
    _ = store.ingestMessages([sms("A"), sms("B")])
    check(store.ingestMessages([sms(nil)], legacySourceAgentID: "A")!.messages.count == 3,
          "historical second producer prevents legacy inference")
}
withStore { store, _ in
    _ = store.saveMessages([sms(nil)])
    check(store.ingestMessages([sms("A")])!.messages.count == 2, "no uniqueness proof means isolation")
}
withStore { store, _ in
    let noID = SMSMessage(sender: "fixture", content: "same text", code: nil, timestamp: Date(timeIntervalSince1970: 100))
    _ = store.ingestMessages([noID])
    check(store.ingestMessages([sms("A")], legacySourceAgentID: "A")!.messages.count == 2,
          "never infer cross-source identity by body or time")
}
let suite = "AirSIM.sms-batch2.\(UUID().uuidString)"
let defaults = UserDefaults(suiteName: suite)!
defer { defaults.removePersistentDomain(forName: suite) }
PairedAndroidDeviceStore.remember(.init(id: "A", deviceName: "A", agentKind: nil), defaults: defaults)
let before = PairedAndroidDeviceStore.smsIdentitySnapshot(defaults: defaults)
check(before.uniqueAgentID == "A", "one producer")
PairedAndroidDeviceStore.remember(.init(id: "B", deviceName: "B", agentKind: nil), defaults: defaults)
let after = PairedAndroidDeviceStore.smsIdentitySnapshot(defaults: defaults)
check(before.legacySource(comparedTo: after) == nil, "in-flight addition invalidates legacy proof")
withStore { store, _ in
    _ = store.saveMessages([sms(nil)]) // old push from B while A fetch is suspended
    let outcome = store.ingestMessages([sms("A")], legacySourceAgentID: before.legacySource(comparedTo: after))!
    check(outcome.messages.count == 2, "pairing race keeps both deliveries")
}
PairedAndroidDeviceStore.forget("B", defaults: defaults)
check(PairedAndroidDeviceStore.smsIdentitySnapshot(defaults: defaults).uniqueAgentID == nil, "forgotten producer prevents guesses")
PairedAndroidDeviceStore.allowPairing("B", defaults: defaults)
let returned = PairedAndroidDeviceStore.smsIdentitySnapshot(defaults: defaults)
check(returned.knownAgentIDs == before.knownAgentIDs, "directory returned to same IDs")
check(before.legacySource(comparedTo: returned) == nil, "ABA directory change remains detected")
PairedAndroidDeviceStore.allowPairing("A", defaults: defaults)
check(returned.legacySource(comparedTo: PairedAndroidDeviceStore.smsIdentitySnapshot(defaults: defaults)) == nil,
      "same-agent re-pair invalidates in-flight proof")
withStore { _, path in
    let group = DispatchGroup()
    for message in [sms(nil), sms("A", sim: "SIM 2")] {
        group.enter()
        DispatchQueue.global().async {
            _ = LocalHistoryStore(directoryURL: path).ingestMessages([message], legacySourceAgentID: "A")
            group.leave()
        }
    }
    group.wait()
    let reopened = LocalHistoryStore(directoryURL: path)
    check(reopened.loadMessages().count == 1 && reopened.loadMessages()[0].sourceAgentID == "A",
          "concurrent push and pull use one storage transaction")
}
withStore { store, path in
    try! Data("corrupt".utf8).write(to: path.appendingPathComponent("messages.json"))
    check(store.ingestMessages([sms("A")], legacySourceAgentID: "A") == nil, "failed persistence cannot authorize ACK")
}

withStore { store, _ in
    _ = store.saveMessages([sms(nil)])
    _ = store.ingestMessages([sms("A")], legacySourceAgentID: "A")
    check(store.markMessagesRead([sms(nil)]), "read from a stale UI row")
    check(store.unreadMessageIDs(in: store.loadMessages()).isEmpty, "stale UI read follows proven migration")
    check(store.deleteMessages(ids: [sms(nil).id], from: [sms(nil)]), "delete from stale UI row")
    check(store.loadMessages().isEmpty, "stale UI deletion removes canonical row")
}
withStore { store, _ in
    _ = store.ingestMessages([sms(nil), sms("A")], legacySourceAgentID: "A")
    _ = store.ingestMessages([sms(nil)]) // ambiguous new legacy push, no uniqueness proof
    check(store.deleteMessages(ids: [sms(nil).id], from: [sms(nil)]), "delete ambiguous row")
    check(store.loadMessages().map(\.sourceAgentID) == ["A"], "visible unknown row never deletes another scoped producer")
    check(store.deleteMessages(ids: [sms(nil).id], from: [sms(nil)]), "repeat stale ambiguous deletion")
    check(store.loadMessages().map(\.sourceAgentID) == ["A"], "repeated unknown deletion still cannot delete A")
}


withStore { store, path in
    _ = store.ingestMessages([sms("A")], legacySourceAgentID: "A")
    _ = store.ingestMessages([sms(nil)]) // another producer may have sent this
    let afterShrink = LocalHistoryStore(directoryURL: path).ingestMessages([sms("A")], legacySourceAgentID: "A")!
    check(afterShrink.messages.count == 2, "ambiguous legacy remains separate after directory shrinks and app restarts")
}
// PR #56: Android may enrich a notification-origin identity after the inbox scan.
withStore { store, path in
    let notification = sms("A", "notification-origin")
    let first = store.ingestMessages([notification])!
    check(first.newMessages.count == 1, "notification-origin arrival notifies once")
    check(store.markMessagesRead(first.messages), "read notification-origin SMS")
    let reopened = LocalHistoryStore(directoryURL: path)
    let native = sms("A", "notification-origin", sim: "SIM 2")
    let enriched = reopened.ingestMessages([native])!
    check(enriched.messages.count == 1 && enriched.messages.first?.simSlot == "SIM 2", "late native enriches the same row")
    check(enriched.newMessages.isEmpty, "late SIM enrichment is not a new SMS")
    check(reopened.unreadMessageIDs(in: enriched.messages).isEmpty, "SIM enrichment preserves read state")
    check(reopened.deleteMessages(ids: [native.id], from: enriched.messages), "delete enriched SMS")
    let afterDelete = LocalHistoryStore(directoryURL: path).ingestMessages([notification, native])!
    check(afterDelete.messages.isEmpty && afterDelete.newMessages.isEmpty, "repost/enrichment cannot resurrect deleted SMS")
    check(afterDelete.acceptedMessageIDs.contains(native.id), "deleted enrichment can still be acknowledged")
}

// Xiaomi can deliver both a padded modem SMS and a notification named after the carrier.
let replyBody = "小知还在成长中。。"
let carrierSMS = SMSMessage(sender: "10000", content: replyBody + String(repeating: "\0", count: 9),
    code: nil, timestamp: Date(timeIntervalSince1970: 100), deliveryID: "native",
    direction: .incoming, sourceAgentID: "A", simSlot: "SIM 2")
func carrierNotice(_ content: String = "[6条]" + replyBody, delay: TimeInterval = 2) -> SMSMessage {
    SMSMessage(sender: "中国电信", content: content, code: nil,
        timestamp: carrierSMS.timestamp.addingTimeInterval(delay), deliveryID: "notification",
        direction: .incoming, sourceAgentID: "A")
}
func checkCarrierReply(_ rows: [SMSMessage]) {
    check(rows.count == 1 && rows[0].id == carrierSMS.id, "show only the original delivery")
    check(rows[0].sender == "10000" && rows[0].simSlot == "SIM 2", "keep reply address and receiving line")
    check(rows[0].timestamp == carrierSMS.timestamp && rows[0].content == replyBody, "drop padding and preserve punctuation")
}
withStore { store, path in
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    let oldHistory = try! encoder.encode([carrierNotice(), carrierSMS])
    try! oldHistory.write(to: path.appendingPathComponent("messages.json"))
    checkCarrierReply(store.loadMessages()) // Upgrade must work offline, before any new delivery.
}
for notice in [carrierNotice(), carrierNotice(replyBody, delay: 6)] {
    let wireIDs: Set<String> = [carrierSMS.id, notice.id]
    for order in [[carrierSMS, notice], [notice, carrierSMS]] {
        withStore { store, path in
            let both = store.ingestMessages(order)!
            checkCarrierReply(both.messages)
            checkCarrierReply(both.newMessages)
            check(both.acceptedMessageIDs == wireIDs, "acknowledge both wire deliveries")
            check(store.unreadMessageIDs(in: both.messages) == [carrierSMS.id], "one unread badge for one reply")
            let reopened = LocalHistoryStore(directoryURL: path)
            checkCarrierReply(reopened.loadMessages())
            check(reopened.messageForNotification(id: notice.id) == both.messages.first, "old notification opens numeric thread")
            check(reopened.deleteMessages(ids: [carrierSMS.id], from: both.messages), "delete resolved message")
            let retry = LocalHistoryStore(directoryURL: path).ingestMessages(order)!
            check(retry.messages.isEmpty && retry.newMessages.isEmpty, "neither copy returns after deletion")
            check(retry.acceptedMessageIDs == wireIDs, "acknowledge both tombstoned IDs")
        }
        withStore { store, path in
            let first = store.ingestMessages([order[0]])!
            check(first.newMessages.count == 1 && first.acceptedMessageIDs == [order[0].id], "first copy notifies")
            check(store.markMessagesRead(first.messages), "read before the other copy arrives")
            let second = LocalHistoryStore(directoryURL: path).ingestMessages([order[1]])!
            checkCarrierReply(second.messages)
            check(second.newMessages.isEmpty && second.acceptedMessageIDs == [order[1].id], "late copy only receives ACK")
            check(store.unreadMessageIDs(in: store.loadMessages()).isEmpty, "carry read state across either delivery order")
        }
    }
}
withStore { store, _ in
    var notice = carrierNotice()
    notice.deliveryID = carrierSMS.deliveryID
    _ = store.ingestMessages([notice])
    checkCarrierReply(store.ingestMessages([carrierSMS])!.messages)
    checkCarrierReply(store.ingestMessages([notice])!.messages)
}
func checkDistinct(_ messages: [SMSMessage], _ reason: String) {
    withStore { store, _ in
        let result = store.ingestMessages(messages)!
        check(Set(result.messages.map(\.id)) == Set(messages.map(\.id)), reason)
    }
}
var otherAgent = carrierNotice()
otherAgent.sourceAgentID = "B"
checkDistinct([carrierSMS, otherAgent], "never collapse across devices")
var unknownAgent = carrierNotice()
unknownAgent.sourceAgentID = nil
var unknownSMS = carrierSMS
unknownSMS.sourceAgentID = nil
checkDistinct([unknownSMS, unknownAgent], "missing producers are not a match")
var otherLine = carrierNotice()
otherLine.simSlot = "SIM 1"
checkDistinct([carrierSMS, otherLine], "never collapse across SIMs")
var sent = carrierSMS
sent.direction = .outgoing
checkDistinct([sent, carrierNotice()], "outbound message is not a reply")
checkDistinct([carrierSMS, carrierNotice(delay: 7)], "outside the notification window")
checkDistinct([carrierSMS, carrierNotice("[6条]" + replyBody + "。")], "different content stays separate")
var repeated = carrierSMS
repeated.deliveryID = "another-native"
checkDistinct([carrierSMS, repeated, carrierNotice()], "multiple matching deliveries are ambiguous")

// Slot order is not subscription identity. A replay from an older transport
// with a stale slot must not undo the native receipt-time snapshot.
var dualSIM = carrierSMS
dualSIM.simSubID = 42
dualSIM.simNumber = "+8613800000002"
dualSIM.simCarrier = "移动"
var oldPush = carrierSMS
oldPush.simSlot = "SIM 1"
for order in [[dualSIM, oldPush], [oldPush, dualSIM]] {
    withStore { store, path in
        let first = store.ingestMessages([order[0]])!
        check(store.markMessagesRead(first.messages), "mark one copy read")
        let again = store.ingestMessages([order[1]])!
        check(again.newMessages.isEmpty, "a SIM correction is not a new message")
        let reopened = LocalHistoryStore(directoryURL: path)
        let rows = reopened.loadMessages()
        checkCarrierReply(rows)
        check(rows[0].lineSnapshot == dualSIM.lineSnapshot, "preserve correct line across push, padding and restart")
        check(reopened.unreadMessageIDs(in: rows).isEmpty, "a SIM correction remains read")
    }
}
var noSlot = dualSIM
noSlot.simSlot = nil
noSlot.simCarrier = nil
var noNumber = dualSIM
noNumber.simNumber = nil
for order in [[noSlot, noNumber], [noNumber, noSlot]] {
    let rows = SMSHistoryPolicy.deduplicated(order)
    check(rows.count == 1 && rows[0].lineSnapshot == dualSIM.lineSnapshot, "combine compatible partial observations")
}
var otherNumber = carrierNotice()
otherNumber.simNumber = "13800000001"
checkDistinct([dualSIM, otherNumber], "a second receiving number is a distinct SMS despite a missing slot")
otherNumber.simNumber = nil
otherNumber.simSubID = 43
checkDistinct([dualSIM, otherNumber], "different subscriptions never pair as carrier preview and original")
for format in ["+86 138 0000 0002", "008613800000002", "8613800000002", "13800000002"] {
    check(SMSLineSnapshot.numberKey(format) == "13800000002", "match the complete mobile line")
}
for bad in ["0002", "138****0002", "unknown", "SIM 1", "1-2-3"] {
    check(SMSLineSnapshot.numberKey(bad) == nil, "do not guess a line from a suffix or a placeholder")
}

for outgoing in [false, true] {
    withStore { store, path in
        func line(_ slot: Int) -> SMSMessage {
            if outgoing {
                return SMSHistoryPolicy.appendingSentMessage(recipient: "10086", content: "same text",
                    at: Date(timeIntervalSince1970: 100), to: [], limit: 1, sourceAgentID: "A",
                    simSlot: "SIM \(slot)", simSubID: 40 + slot, simNumber: "+861380000000\(slot)",
                    simCarrier: "移动")[0]
            }
            var legacy = sms("A", sim: "SIM \(slot)")
            legacy.deliveryID = nil
            return legacy
        }
        let a = line(1), b = line(2)
        let saved = store.ingestMessages([a, b])!
        check(a.id != b.id && saved.messages.count == 2, "two lines exchanged identical text in the same second")
        check(store.markMessagesRead([a]), "read one SIM")
        if !outgoing { check(store.unreadMessageIDs(in: saved.messages) == [b.id], "other SIM remains unread") }
        check(store.deleteMessages(ids: [a.id], from: saved.messages), "delete one SIM")
        let reopened = LocalHistoryStore(directoryURL: path)
        check(reopened.loadMessages() == [b], "preserve other line metadata across restart")
        check(reopened.ingestMessages([a, b])!.messages == [b], "late replay respects line-specific deletion")
    }
}
for deleted in [false, true] {
    withStore { store, path in
        var old = sms("A", sim: "SIM 2")
        old.deliveryID = nil
        var upgraded = sms("A", sim: "SIM 2")
        upgraded.simSubID = 42
        upgraded.simNumber = "13800000002"
        var other = sms("A", "other", sim: "SIM 1")
        other.simSubID = 41
        other.simNumber = "13800000001"
        check(store.saveMessages([old]), "save slot-only legacy row")
        check(store.markMessagesRead([old]), "read slot-only legacy row")
        if deleted { check(store.deleteMessages(ids: [old.id], from: [old]), "delete slot-only legacy row") }
        let reopened = LocalHistoryStore(directoryURL: path)
        let rows = reopened.ingestMessages([other, upgraded])!.messages
        check(Set(rows.map(\.id)) == (deleted ? [other.id] : [other.id, upgraded.id]),
              "line metadata upgrade cannot duplicate a row or resurrect a deletion")
        check(reopened.unreadMessageIDs(in: rows) == [other.id], "legacy read marker follows only the matching SIM")
    }
}
print("SMS identity checks passed: \(checks)")
