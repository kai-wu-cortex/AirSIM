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
struct UNNotification { let request: UNNotificationRequest }
class UNPushNotificationTrigger {}
class UNNotificationServiceExtension {
    func didReceive(_ request: UNNotificationRequest, withContentHandler handler: @escaping (UNNotificationContent) -> Void) {}
    func serviceExtensionTimeWillExpire() {}
}
enum E2ESMSPush {
    static func open(_ info: [AnyHashable: Any], store: String) -> String { "plaintext" }
    struct Notification { var title: String; var subtitle: String?; var body: String; var threadIdentifier: String? }
    static func notification(for outcome: String) -> Notification? { nil }
}
enum KeychainE2EKeyStore { static let shared = "fixture-only" }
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
    func add(_ request: UNNotificationRequest) { requests.append(request) }
    func removeDeliveredNotifications(withIdentifiers ids: [String]) { removed += ids }
    func removePendingNotificationRequests(withIdentifiers ids: [String]) { removed += ids }
}
@MainActor enum CloudSignalingPreference {
    static var enabled = false
    static func isEnabled() -> Bool { enabled }
}
struct Readiness { var alertTokenReady: Bool }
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
}
enum IncomingSMSNotificationTarget {
    static func localUserInfo(for message: SMSMessage) -> [AnyHashable: Any] {
        ["event": "incoming_sms", "agent_id": message.sourceAgentID ?? "", "delivery_id": message.deliveryID ?? ""]
    }
}
// PRODUCTION_IDENTITY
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
        let cloud = SMSMessage(id: "cloud", sourceAgentID: "A", deliveryID: "cloud")
        let pushedContent = UNMutableNotificationContent()
        pushedContent.userInfo = IncomingSMSNotificationTarget.localUserInfo(for: cloud)
        center.delivered = [.init(request: .init(identifier: "remote-cloud", content: pushedContent, trigger: UNPushNotificationTrigger()))]
        n.notify(message: cloud, displayName: "Number", appIsActive: false)
        try? await Task.sleep(nanoseconds: 2_200_000_000)
        check(center.requests.count == 1, "system-delivered APNs without host receipt must suppress two-second fallback")
        check(c.hasPush(agentID: "A", deliveryID: "cloud"), "system-delivered APNs repairs the receipt ledger")
        center.delivered = []
        n.notify(message: .init(id: "lost-push", sourceAgentID: "A", deliveryID: "lost-push"), displayName: "Number", appIsActive: false)
        try? await Task.sleep(nanoseconds: 2_200_000_000)
        check(center.requests.count == 2, "failed/misconfigured cloud delivery retains local fallback")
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
        center.pendingDelivery?([])
        check(completions == 3, "extension timeout and late callback complete only once")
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
        print("Notification ownership: \(count) checks passed")
    }
}
