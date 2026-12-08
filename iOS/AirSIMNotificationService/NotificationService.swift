import UserNotifications

/// Replaces the Relay's placeholder ("AirSIM／新短信") for end-to-end encrypted SMS (issue #24) with
/// the decrypted sender and text, using the key the app keeps in the shared keychain group. Other
/// pushes pass through unchanged, except scoped missed-call alerts which replace
/// stale ringing/local notifications. Decryption remains synchronous.
final class NotificationService: UNNotificationServiceExtension {
    private let completionLock = NSLock()
    private var handler: ((UNNotificationContent) -> Void)?
    private var bestContent: UNMutableNotificationContent?

    private func finish(_ content: UNNotificationContent) {
        completionLock.lock()
        let completion = handler
        handler = nil
        completionLock.unlock()
        completion?(content)
    }

    override func serviceExtensionTimeWillExpire() {
        if let bestContent { finish(bestContent) }
    }
    override func didReceive(_ request: UNNotificationRequest,
                             withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void) {
        guard let content = request.content.mutableCopy() as? UNMutableNotificationContent else {
            contentHandler(request.content)
            return
        }
        handler = contentHandler
        bestContent = content
        if content.userInfo["event"] as? String == "call_owner",
           content.userInfo["notification_status"] as? String == "missed",
           let agent = content.userInfo["agent_id"] as? String, !agent.isEmpty,
           let call = content.userInfo["call_id"] as? String, !call.isEmpty {
            // Also reconcile when the host is suspended: a late APNs alert
            // replaces the local fallback and the ringing mirror, never SMS.
            let info = content.userInfo
            UNUserNotificationCenter.current().getDeliveredNotifications { delivered in
                let stale = delivered.filter {
                    let old = $0.request.content.userInfo
                    guard ["AIRSIM_INCOMING_CALL", "AIRSIM_INCOMING_CALL_MIRROR", "AIRSIM_MISSED_CALL"]
                        .contains($0.request.content.categoryIdentifier),
                        old["agent_id"] as? String == agent, old["call_id"] as? String == call else { return false }
                    if let a = info["generation"] as? NSNumber, let b = old["generation"] as? NSNumber, a != b { return false }
                    if let a = info["call_uuid"] as? String, let b = old["call_uuid"] as? String, a != b { return false }
                    return true
                }.map { $0.request.identifier }
                UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: stale)
                self.finish(content)
            }
            return
        }
        let outcome = E2ESMSPush.open(request.content.userInfo, store: KeychainE2EKeyStore.shared)
        if let notification = E2ESMSPush.notification(for: outcome) {
            content.title = notification.title
            if let subtitle = notification.subtitle { content.subtitle = subtitle }
            content.body = notification.body
            if let thread = notification.threadIdentifier { content.threadIdentifier = thread }
        }
        guard content.userInfo["event"] as? String == "incoming_sms" else {
            finish(content)
            return
        }
        UNUserNotificationCenter.current().getDeliveredNotifications { delivered in
            let stale = delivered.filter {
                SMSNotificationIdentity.matches(content.userInfo, other: $0.request.content.userInfo,
                    identifier: $0.request.identifier)
            }.map { $0.request.identifier }
            if !stale.isEmpty {
                // A delayed APNs replaces the local fallback (or an APNs retry)
                // without a second sound/banner, even while the host is suspended.
                content.sound = nil
                content.interruptionLevel = .passive
                UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: stale)
            }
            self.finish(content)
        }
    }
}
