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
        if content.userInfo["airsim_private"] != nil {
            guard let inner = PrivateRelayVault.unpack(content.userInfo) else {
                // An oversized event stays in the authenticated inbox. Never render untrusted text.
                finish(content)
                return
            }
            content.userInfo = inner
        }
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
        let outcome = E2ESMSPush.open(content.userInfo, store: KeychainE2EKeyStore.shared)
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
        // An alert accepted earlier can reach an offline iPhone long after receipt.
        // Preserve its payload for history, without ringing for a backlog.
        if !SMSAlertFreshness.shouldAlert(userInfo: content.userInfo) {
            content.sound = nil
            content.interruptionLevel = .passive
        }
        let carrier = SMSCarrierDelivery(info: content.userInfo, outcome: outcome)
        UNUserNotificationCenter.current().getDeliveredNotifications { delivered in
            var stale = delivered.filter {
                SMSNotificationIdentity.matches(content.userInfo, other: $0.request.content.userInfo,
                    identifier: $0.request.identifier)
            }.map { $0.request.identifier }
            if let carrier, let prior = Self.carrierCopy(of: carrier, in: delivered) {
                stale.append(prior.identifier)
                if carrier.isPreview {
                    // The host might never have saved the original. Keep its
                    // entire verified payload (including the E2E delivery ID)
                    // so tapping the replacement still opens the numeric thread.
                    content.userInfo = prior.content.userInfo
                    content.title = prior.content.title
                    content.subtitle = prior.content.subtitle
                    content.body = SMSCarrierDelivery.unpadded(prior.content.body)
                    content.threadIdentifier = prior.content.threadIdentifier
                }
                // Do not pair this notification again with another real SMS.
                content.userInfo["airsim_carrier_pair"] = true
            }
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

    /// The app can be suspended. Resolve a second transport from validated
    /// push payloads only, never from the displayed title or a guessed number.
    private static func carrierCopy(of current: SMSCarrierDelivery,
                                    in delivered: [UNNotification]) -> UNNotificationRequest? {
        var candidates: [(SMSCarrierDelivery, UNNotificationRequest)] = []
        let cutoff = Date().addingTimeInterval(-90).timeIntervalSinceReferenceDate
        for previous in delivered where previous.date.timeIntervalSinceReferenceDate >= cutoff {
            let request = previous.request
            let info = request.content.userInfo
            guard request.trigger is UNPushNotificationTrigger,
                  info["event"] as? String == "incoming_sms",
                  info["agent_id"] as? String == current.key.agent,
                  info["delivery_id"] as? String != current.deliveryID,
                  info["airsim_carrier_pair"] as? Bool != true else { continue }
            let outcome = E2ESMSPush.open(info, store: KeychainE2EKeyStore.shared)
            if let item = SMSCarrierDelivery(info: info, outcome: outcome) {
                candidates.append((item, request))
            }
        }
        guard let match = current.counterpart(in: candidates.map({ $0.0 })) else { return nil }
        return candidates.first { $0.0.deliveryID == match.deliveryID }?.1
    }
}
