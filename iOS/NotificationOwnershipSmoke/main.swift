import Foundation
import CryptoKit

// Platform boundaries only; the coordinator and notifier below are production code.
struct Sound { static let `default` = Sound() }
enum Interruption { case active, passive }
class UNNotificationContent {}
final class UNMutableNotificationContent: UNNotificationContent {
    var title = "", subtitle = "", body = ""
    var sound: Sound?; var interruptionLevel = Interruption.active
    var userInfo: [AnyHashable: Any] = [:]
    var categoryIdentifier = "", threadIdentifier = ""
    func mutableCopy() -> Any { self }
}
struct UNNotificationRequest {
    let identifier: String
    let content: UNMutableNotificationContent
    let trigger: Any?
}
struct UNNotification { let request: UNNotificationRequest; var date = Date() }
class UNPushNotificationTrigger {}
class UNNotificationServiceExtension {
    func didReceive(_ request: UNNotificationRequest, withContentHandler handler: @escaping (UNNotificationContent) -> Void) {}
    func serviceExtensionTimeWillExpire() {}
}
@MainActor final class UIApplication {
    static let shared = UIApplication()
    enum State { case active, background }
    var applicationState = State.background
}
final class UNUserNotificationCenter {
    static let shared = UNUserNotificationCenter()
    static func current() -> UNUserNotificationCenter { shared }
    var requests: [UNNotificationRequest] = []
    var removed: [String] = []
    var delivered: [UNNotification] = []
    var deferDelivery = false
    var pendingDelivery: (([UNNotification]) -> Void)?
    func deliveredNotifications() async -> [UNNotification] { delivered }
    func getDeliveredNotifications(completionHandler: @escaping ([UNNotification]) -> Void) {
        if deferDelivery { pendingDelivery = completionHandler }
        else { completionHandler(delivered) }
    }
    func add(_ request: UNNotificationRequest, withCompletionHandler done: ((Error?) -> Void)? = nil) {
        requests.append(request)
        done?(nil)
    }
    func removeDeliveredNotifications(withIdentifiers ids: [String]) { removed += ids }
    func removePendingNotificationRequests(withIdentifiers ids: [String]) { removed += ids }
}
@MainActor enum CloudSignalingPreference {
    static var enabled = false
    static func isEnabled() -> Bool { enabled }
}
struct Readiness { var alertTokenReady: Bool }
@MainActor final class PrivateRelayController {
    static let shared = PrivateRelayController()
    struct Status { var wakeEnabled: Bool }
    var active: Status?
    var isSelected = false
}
@MainActor final class VoIPPushController {
    static let shared = VoIPPushController()
    var ready = false
    func registrationReadiness() -> Readiness { .init(alertTokenReady: ready) }
}
struct SMSMessage {
    var id: String
    var sourceAgentID: String?
    var deliveryID: String?
    var simDeliveryLabel = "SIM 1"
    var content = "fixture"
    var sender = "fixture"
    var timestamp = Date()
    var simSlot: String?
    var receivedAtMS: Int64?
    var simSubID: Int?
    var simNumber: String?
    var isOutgoing = false
}
enum IncomingSMSNotificationTarget {
    static func localUserInfo(for message: SMSMessage) -> [AnyHashable: Any] {
        ["event": "incoming_sms", "agent_id": message.sourceAgentID ?? "", "delivery_id": message.deliveryID ?? ""]
    }
}
// PRODUCTION_EXTENSION
// PRODUCTION_NOTIFIERS

@main struct Checks {
    @MainActor static func main() async {
        var count = 0
        func check(_ result: Bool, _ message: String) { count += 1; precondition(result, message) }
        let suite = "airsim-notification-test-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let c = SMSNotificationCoordinator(defaults: defaults)
        let n = IncomingSMSNotifier(coordinator: c)
        let center = UNUserNotificationCenter.current()
        let old = Date().addingTimeInterval(-24 * 60 * 60)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        check(SMSAlertFreshness.shouldAlert(timestamp: now.addingTimeInterval(-900), receivedAtMS: nil, now: now),
              "15 minute boundary is inclusive")
        check(!SMSAlertFreshness.shouldAlert(timestamp: now.addingTimeInterval(-901), receivedAtMS: 0, now: now),
              "invalid receipt metadata falls back to the legacy timestamp")
        check(!SMSAlertFreshness.shouldAlert(userInfo: ["timestamp": "2026-12-13T18:13:00.123Z"], now: now),
              "delayed APNs falls back to the outer fractional timestamp")
        check(SMSAlertFreshness.shouldAlert(userInfo: ["timestamp": "2026-12-13T18:13:00Z",
              "received_at_ms": 1_800_000_000_000], now: now), "APNs receipt outranks delayed carrier time")
        let oldSync = SMSMessage(id: "old-ble", sourceAgentID: "A", deliveryID: "old-ble", timestamp: old)
        n.notify(message: oldSync, displayName: "Number", appIsActive: false)
        let rewritten = SMSMessage(id: "old-lan", sourceAgentID: "A", deliveryID: "old-lan",
                                   receivedAtMS: Int64(old.timeIntervalSince1970 * 1000))
        n.notify(message: rewritten, displayName: "Number", appIsActive: false)
        check(center.requests.isEmpty, "old sync is silent with legacy time or an explicit old receive date")
        let local = SMSMessage(id: "local-lan", sourceAgentID: "A", deliveryID: "delivery1")
        n.notify(message: local, displayName: "Contact", appIsActive: false)
        n.notify(message: .init(id: "local-ble", sourceAgentID: "A", deliveryID: "delivery1"), displayName: "Number", appIsActive: false)
        check(center.requests.count == 1, "LAN and BLE copies alert once, independent of record ID or display name")
        check(c.claimRemotePresentation(agentID: "A", deliveryID: "delivery1") == .replaceLocal, "late foreground APNs must not alert again")
        check(center.removed.contains(center.requests[0].identifier), "late APNs withdraws the local copy")
        c.markPush(agentID: "A", deliveryID: "delivery2")
        check(c.claimRemotePresentation(agentID: "A", deliveryID: "delivery2") == .alert, "receipt before willPresent must retain first banner")
        check(c.claimRemotePresentation(agentID: "A", deliveryID: "delivery2") == .ignore, "APNs replay suppresses second banner")
        let reopened = SMSNotificationCoordinator(defaults: defaults)
        check(reopened.claimRemotePresentation(agentID: "A", deliveryID: "delivery2") == .ignore, "foreground presentation claim survives relaunch")
        check(reopened.claimRemotePresentation(agentID: "B", deliveryID: "delivery2") == .alert, "different source device must not be suppressed")
        check(reopened.claimLocal(agentID: "A", deliveryID: "delivery2") == nil, "push-first suppresses sync alert")
        check(reopened.claimLocal(agentID: "A", deliveryID: "delivery3") != nil, "different delivery still alerts")
        reopened.markPush(agentID: nil, deliveryID: "legacy")
        check(reopened.claimLocal(agentID: "A", deliveryID: "legacy") == nil, "legacy push prevents local duplicate")
        check(reopened.claimRemotePresentation(agentID: "A", deliveryID: "legacy") == .alert, "legacy receipt allows first presentation")
        check(reopened.claimRemotePresentation(agentID: "A", deliveryID: "legacy") == .ignore, "legacy claim is retained")
        CloudSignalingPreference.enabled = true
        VoIPPushController.shared.ready = true
        precondition(c.cloudOwnsNotifications())
        PrivateRelayController.shared.isSelected = true
        precondition(!c.cloudOwnsNotifications())
        PrivateRelayController.shared.active = .init(wakeEnabled: false)
        precondition(!c.cloudOwnsNotifications())
        PrivateRelayController.shared.active = .init(wakeEnabled: true)
        precondition(c.cloudOwnsNotifications())
        PrivateRelayController.shared.isSelected = false
        PrivateRelayController.shared.active = nil
        let cloud = SMSMessage(id: "cloud", sourceAgentID: "A", deliveryID: "cloud")
        let pushedContent = UNMutableNotificationContent()
        pushedContent.userInfo = IncomingSMSNotificationTarget.localUserInfo(for: cloud)
        center.delivered = [.init(request: .init(identifier: "remote-cloud", content: pushedContent, trigger: UNPushNotificationTrigger()))]
        n.notify(message: cloud, displayName: "Number", appIsActive: false)
        try? await Task.sleep(nanoseconds: 2_200_000_000)
        check(center.requests.count == 1, "system-delivered APNs without host receipt must suppress two-second fallback")
        check(c.hasPush(agentID: "A", deliveryID: "cloud"), "system-delivered APNs repairs the receipt ledger")
        center.delivered = []
        n.notify(message: .init(id: "old-cloud", sourceAgentID: "A", deliveryID: "old-cloud", timestamp: old),
                 displayName: "Number", appIsActive: false)
        n.notify(message: .init(id: "aging", sourceAgentID: "A", deliveryID: "aging",
                                timestamp: Date().addingTimeInterval(-899)), displayName: "Number", appIsActive: false)
        n.notify(message: .init(id: "lost-push", sourceAgentID: "A", deliveryID: "lost-push"), displayName: "Number", appIsActive: false)
        try? await Task.sleep(nanoseconds: 2_200_000_000)
        check(center.requests.count == 2 && center.requests.last?.content.userInfo["delivery_id"] as? String == "lost-push",
              "only a fresh message may alert after waiting for APNs")
        let late = UNMutableNotificationContent()
        late.userInfo = ["event": "incoming_sms", "agent_id": "A", "delivery_id": "lost-push"]
        late.sound = .default
        center.delivered = [.init(request: center.requests.last!)]
        var completions = 0
        NotificationService().didReceive(.init(identifier: "late-remote", content: late, trigger: UNPushNotificationTrigger())) { _ in completions += 1 }
        check(completions == 1 && late.sound == nil && late.interruptionLevel == .passive, "late APNs replaces local quietly while host is suspended")
        check(center.removed.contains(center.requests.last!.identifier), "extension removes matching local duplicate")
        let legacyID = SMSNotificationCoordinator.localIdentifier(agentID: "A", deliveryID: "lost-push")
        check(SMSNotificationIdentity.matches(late.userInfo, other: [:], identifier: legacyID), "old local notification with no userInfo is recognized")
        check(!SMSNotificationIdentity.matches(late.userInfo, other: [:], identifier: "airsim.sms.unrelated"), "unrelated local notification is preserved")
        let anotherDelivery: [AnyHashable: Any] = ["event": "incoming_sms", "agent_id": "A", "delivery_id": "different"]
        check(!SMSNotificationIdentity.matches(late.userInfo, other: anotherDelivery, identifier: "remote"), "different message from same phone is preserved")
        check(!SMSNotificationIdentity.matches(["event": "incoming_sms"], other: late.userInfo, identifier: legacyID), "missing identity never broadly deletes notifications")
        center.delivered = [.init(request: .init(identifier: "prior-apns", content: late, trigger: UNPushNotificationTrigger()))]
        let replay = UNMutableNotificationContent()
        replay.userInfo = late.userInfo
        replay.sound = .default
        NotificationService().didReceive(.init(identifier: "apns-retry", content: replay, trigger: UNPushNotificationTrigger())) { _ in }
        check(replay.sound == nil && replay.interruptionLevel == .passive && center.removed.contains("prior-apns"), "APNs retry replaces previous APNs quietly")
        let unrelated = UNMutableNotificationContent()
        unrelated.userInfo = ["event": "incoming_sms", "agent_id": "B", "delivery_id": "lost-push"]
        unrelated.sound = .default
        NotificationService().didReceive(.init(identifier: "other-agent", content: unrelated, trigger: nil)) { _ in completions += 1 }
        check(unrelated.sound != nil, "another device's matching delivery ID remains audible")
        let timeout = NotificationService()
        center.deferDelivery = true
        timeout.didReceive(.init(identifier: "timeout", content: unrelated, trigger: nil)) { _ in completions += 1 }
        timeout.serviceExtensionTimeWillExpire()
        center.pendingDelivery?([.init(request: .init(identifier: "keep-after-timeout", content: unrelated,
                                                    trigger: UNPushNotificationTrigger()))])
        check(completions == 3, "extension timeout and late callback complete only once")
        check(!center.removed.contains("keep-after-timeout"), "expired extension cannot remove a previous alert")
        center.deferDelivery = false
        center.delivered = []
        CloudSignalingPreference.enabled = false
        n.notify(message: .init(id: "local-only", sourceAgentID: "A", deliveryID: "local-only"), displayName: "Number", appIsActive: false)
        check(center.requests.count == 3, "cloud-disabled local sync retains fallback")
        CloudSignalingPreference.enabled = true
        VoIPPushController.shared.ready = false
        n.notify(message: .init(id: "no-token", sourceAgentID: "A", deliveryID: "no-token"), displayName: "Number", appIsActive: false)
        check(center.requests.count == 4, "missing alert token permits local notification")
        n.notify(message: .init(id: "active", sourceAgentID: "A", deliveryID: "active"), displayName: "Number", appIsActive: true)
        check(center.requests.count == 4, "foreground sync does not create a local notification")

        let delayed = SMSMessage(id: "delayed-pdu", sourceAgentID: "A", deliveryID: "delayed-pdu", timestamp: old,
                                 receivedAtMS: Int64(Date().timeIntervalSince1970 * 1000))
        n.notify(message: delayed, displayName: "Number", appIsActive: false)
        check(center.requests.count == 5, "a freshly received SMS with a delayed carrier timestamp still alerts")
        // The two APNs in the Redmi case arrived eight seconds apart, but
        // the timestamps in the payloads are just two seconds apart.
        let carrierBase = Date().addingTimeInterval(-10)
        func carrier(_ id: String, _ sender: String, _ text: String, _ seconds: Int, slot: String = "") -> UNMutableNotificationContent {
            let content = UNMutableNotificationContent()
            content.title = sender
            content.body = text
            content.subtitle = slot
            content.sound = .default
            content.userInfo = ["event": "incoming_sms", "agent_id": "redmi", "delivery_id": id,
                "sender": sender, "content": text, "sim_slot": slot,
                "timestamp": ISO8601DateFormatter().string(from: carrierBase.addingTimeInterval(Double(seconds)))]
            return content
        }
        let text = "运营商回复。。"
        func evidence(_ content: UNMutableNotificationContent) -> SMSCarrierDelivery {
            SMSCarrierDelivery(info: content.userInfo, outcome: .plaintext)!
        }
        let pdu = carrier("modem", "10000", text + String(repeating: "\0", count: 9), 1, slot: "SIM 2")
        let preview = carrier("miui", "中国电信", "[6条]" + text, 3)
        func present(_ sms: UNMutableNotificationContent) -> SMSNotificationCoordinator.RemotePresentation {
            let item = evidence(sms)
            return c.claimRemotePresentation(agentID: item.key.agent, deliveryID: item.deliveryID, carrier: item)
        }
        c.markPush(agentID: "redmi", deliveryID: "miui")
        c.markPush(agentID: "redmi", deliveryID: "modem")
        check(present(preview) == .alert, "receipt does not consume the first alert")
        check(present(pdu) == .replaceLocal, "late numeric APNs updates the list without another banner")
        check(present(pdu) == .ignore, "retry of the corrected delivery stays silent")
        check(present(carrier("real2", "10000", text, 4, slot: "SIM 2")) == .alert,
              "the same preview must not consume a second real message")
        let localCarrier = carrier("local-carrier", "10000", "余额", 1, slot: "SIM 2")
        check(c.claimLocal(agentID: "redmi", deliveryID: "local-carrier", carrier: evidence(localCarrier)) != nil,
              "local fallback can claim a carrier SMS")
        check(present(carrier("alias-carrier", "中国电信", "[7条]余额", 3)) == .replaceLocal,
              "a late carrier alias after local delivery does not ring twice")
        check(center.removed.contains(SMSNotificationCoordinator.localIdentifier(agentID: "redmi", deliveryID: "local-carrier")),
              "local duplicate is withdrawn by the original ID")
        func delivered(_ item: UNMutableNotificationContent, _ id: String) -> UNNotification {
            .init(request: .init(identifier: id, content: item, trigger: UNPushNotificationTrigger()),
                  date: Date().addingTimeInterval(-8))
        }
        func receive(_ item: UNMutableNotificationContent) {
            NotificationService().didReceive(.init(identifier: "remote", content: item,
                                                     trigger: UNPushNotificationTrigger())) { _ in }
        }
        center.delivered = []
        let stale = carrier("archived", "10000", text, -3_600)
        receive(stale)
        check(stale.sound == nil && stale.interruptionLevel == .passive,
              "a cached APNs alert should appear quietly even with no previous visible notice")
        let newReceipt = carrier("delayed", "10000", text, -3_600)
        newReceipt.userInfo["received_at_ms"] = Int64(Date().timeIntervalSince1970 * 1_000)
        receive(newReceipt)
        check(newReceipt.sound != nil && newReceipt.interruptionLevel == .active,
              "delayed carrier time does not silence a new APNs receipt")
        center.delivered = [delivered(preview, "preview-first")]
        let numeric = carrier("numeric", "10000", text, 1, slot: "SIM 2")
        receive(numeric)
        check(numeric.sound == nil && numeric.interruptionLevel == .passive && center.removed.contains("preview-first"),
              "suspended host, only the numeric notification remains")
        check(numeric.title == "10000" && numeric.subtitle == "SIM 2", "numeric sender and SIM win")
        center.delivered = [delivered(pdu, "number-first")]
        let latePreview = carrier("late-preview", "中国电信", "[4条]" + text, 3)
        receive(latePreview)
        check(latePreview.sound == nil && latePreview.title == "10000" && latePreview.subtitle == "SIM 2"
              && center.removed.contains("number-first"), "late preview cannot replace a real number with a name")
        check(latePreview.userInfo["sender"] as? String == "10000" &&
              latePreview.userInfo["delivery_id"] as? String == "modem" && latePreview.body == text,
              "tap after cold launch can resolve the original, even without history")
        let wrongSlot = carrier("other-slot", "中国电信", text, 3, slot: "SIM 1")
        receive(wrongSlot)
        check(wrongSlot.sound != nil, "explicitly different SIM must alert")
        let truncated = carrier("truncated", "中国电信", text, 3)
        truncated.userInfo["content_truncated"] = true
        receive(truncated)
        check(truncated.sound != nil, "partial content must not match")
        center.delivered.append(delivered(carrier("another", "10001", text, 2), "other-number"))
        let ambiguous = carrier("ambiguous", "中国电信", text, 3)
        receive(ambiguous)
        check(ambiguous.sound != nil && !center.removed.contains("other-number"), "do not guess between two numbers")
        center.delivered = [delivered(latePreview, "paired")]
        let next = carrier("next", "10000", text, 4)
        receive(next)
        check(next.sound != nil && !center.removed.contains("paired"), "a consumed preview cannot hide a new SMS")
        let previousCount = center.requests.count
        for (id, sender, subID) in [("lineA", "10000", 41), ("lineB", "中国电信", 42)] {
            let sms = SMSMessage(id: id, sourceAgentID: "redmi", deliveryID: id,
                                 content: "双卡同文", sender: sender, simSubID: subID)
            n.notify(message: sms, displayName: sender, appIsActive: false)
        }
        check(center.requests.count == previousCount + 2,
              "two subscriptions with missing slot labels cannot suppress each other's alerts")

        // Local first, then an unreadable cloud retry. A different agent's
        // message has the same delivery ID but never supplies this preview.
        func unreadable(_ agent: String, _ id: String) -> UNMutableNotificationContent {
            let content = UNMutableNotificationContent()
            content.userInfo = ["event": "incoming_sms", "agent_id": agent, "delivery_id": id,
                                "e2e": ["v": 1], "content": "unverified"]
            content.sound = .default
            return content
        }
        let lan = SMSMessage(id: "lan-a", sourceAgentID: "A", deliveryID: "lan-first", content: "local copy")
        n.notify(message: lan, displayName: "Number", appIsActive: false)
        let prior = center.requests.last!
        center.delivered = [.init(request: prior)]
        let another = unreadable("B", "lan-first")
        receive(another)
        check(another.body != lan.content && !center.removed.contains(prior.identifier), "isolate devices")
        let failedRetry = unreadable("A", "lan-first")
        receive(failedRetry)
        check(failedRetry.body == lan.content && failedRetry.title == "Number" && failedRetry.sound == nil
              && failedRetry.interruptionLevel == .passive && center.removed.contains(prior.identifier),
              "late failed push retains the exact local preview without another alert")
        check(failedRetry.userInfo["e2e"] != nil, "the replacement cannot pass as a trusted local reference")
        check(failedRetry.userInfo[E2ESMSPush.deferredPreviewKey] == nil, "readable preview needs no more repairs")

        // Cloud first, then a verified copy from the local gateway.
        VoIPPushController.shared.ready = true
        let failed = unreadable("A", "cloud-first")
        receive(failed)
        check(failed.userInfo[E2ESMSPush.deferredPreviewKey] as? Bool == true, "defer only the unreadable preview")
        let priorCount = center.requests.count
        center.delivered = [delivered(failed, "failed-preview")]
        n.notify(message: .init(id: "lan-b", sourceAgentID: "A", deliveryID: "cloud-first", content: "verified"),
                 displayName: "Number", appIsActive: false)
        try? await Task.sleep(nanoseconds: 2_300_000_000)
        check(center.requests.count == priorCount + 1 && center.requests.last?.content.body == "verified"
              && center.requests.last?.content.sound == nil && center.removed.contains("failed-preview"),
              "an unreadable preview does not suppress a subsequent authentic local SMS")
        // No gateway or network available after first unlock. The app already
        // has the SMS, but only a verified envelope may refresh the alert.
        let deferred = UNMutableNotificationContent()
        deferred.userInfo = try! E2ESMSFixture.push()
        deferred.userInfo[E2ESMSPush.deferredPreviewKey] = true
        let request = delivered(deferred, "deferred").request
        let known = SMSMessage(id: "stored", sourceAgentID: "android-A", deliveryID: E2ESMSFixture.delivery,
                               content: E2ESMSFixture.plaintext.content)
        let initial = center.requests.count
        let keys = E2ESMSFixture.store()
        IncomingSMSNotifier.restorePreview(request, for: known, keyStore: MemoryE2EKeyStore(failure: .locked))
        var mismatch = known
        mismatch.sourceAgentID = "android-B"
        IncomingSMSNotifier.restorePreview(request, for: mismatch, keyStore: keys)
        mismatch = known
        mismatch.content = "unrelated"
        IncomingSMSNotifier.restorePreview(request, for: mismatch, keyStore: keys)
        check(center.requests.count == initial && !center.removed.contains("deferred"),
              "locked or mismatched deliveries cannot expose local SMS")
        IncomingSMSNotifier.restorePreview(request, for: known, keyStore: keys)
        check(center.requests.count == initial + 1 && center.requests.last?.content.body == known.content
              && center.requests.last?.content.sound == nil && center.requests.last?.content.interruptionLevel == .passive
              && center.removed.contains("deferred"), "first unlock restores a readable alert silently while offline")
        print("Notification ownership: \(count) checks passed")
    }
}
