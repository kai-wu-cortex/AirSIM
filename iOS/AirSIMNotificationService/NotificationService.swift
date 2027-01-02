import UserNotifications

/// Replaces the Relay's placeholder ("AirSIM／新短信") for end-to-end encrypted SMS (issue #24) with
/// the decrypted sender and text, using the key the app keeps in the shared keychain group. Other
/// pushes pass through unchanged, except scoped missed-call alerts which replace
/// stale ringing/local notifications. SMS decryption uses only the local Keychain.
final class NotificationService: UNNotificationServiceExtension {
    private let completionLock = NSLock()
    private var handler: ((UNNotificationContent) -> Void)?
    private var bestContent: UNNotificationContent?

    private func finish(_ content: UNNotificationContent? = nil, replacing stale: [String] = []) {
        completionLock.lock()
        let completion = handler
        let result = content ?? bestContent
        handler = nil
        bestContent = nil
        completionLock.unlock()
        // A late lookup must not withdraw an alert after iOS took the fallback.
        guard let completion, let result else { return }
        if !stale.isEmpty {
            UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: stale)
        }
        completion(result)
    }

    override func serviceExtensionTimeWillExpire() {
        finish()
    }
    override func didReceive(_ request: UNNotificationRequest,
                             withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void) {
        guard let content = request.content.mutableCopy() as? UNMutableNotificationContent else {
            contentHandler(request.content)
            return
        }
        completionLock.lock()
        handler = contentHandler
        bestContent = request.content
        completionLock.unlock()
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
                self.finish(content, replacing: stale)
            }
            return
        }
        guard content.userInfo["event"] as? String == "incoming_sms" else {
            finish(content)
            return
        }
        if content.userInfo["e2e"] != nil {
            applyPreview(.undecryptable, to: content)
            rememberPreview(content)
        }
        E2ESMSPush.openForNotification(content.userInfo, store: KeychainE2EKeyStore.shared) { outcome in
            self.presentSMS(content, outcome: outcome)
        }
    }

    private func rememberPreview(_ content: UNMutableNotificationContent) {
        completionLock.lock()
        defer { completionLock.unlock() }
        if handler != nil { bestContent = content.mutableCopy() as? UNNotificationContent ?? bestContent }
    }

    private func applyPreview(_ outcome: E2ESMSPush.Outcome, to content: UNMutableNotificationContent) {
        content.userInfo.removeValue(forKey: E2ESMSPush.deferredPreviewKey)
        if !outcome.readable, content.userInfo["e2e"] != nil {
            content.userInfo[E2ESMSPush.deferredPreviewKey] = true
        }
        if let notification = E2ESMSPush.notification(for: outcome) {
            content.title = notification.title
            content.subtitle = notification.subtitle ?? ""
            content.body = notification.body
            if let thread = notification.threadIdentifier { content.threadIdentifier = thread }
        }
    }

    private func presentSMS(_ content: UNMutableNotificationContent, outcome: E2ESMSPush.Outcome) {
        applyPreview(outcome, to: content)
        // An alert accepted earlier can reach an offline iPhone long after receipt.
        // Preserve its payload for history, without ringing for a backlog.
        if !SMSAlertFreshness.shouldAlert(userInfo: content.userInfo) {
            content.sound = nil
            content.interruptionLevel = .passive
        }
        rememberPreview(content)
        let carrier = SMSCarrierDelivery(info: content.userInfo, outcome: outcome)
        UNUserNotificationCenter.current().getDeliveredNotifications { delivered in
            var stale: [String] = []
            for prior in delivered.map(\.request) {
                let old = prior.content.userInfo
                guard SMSNotificationIdentity.matches(content.userInfo, other: old, identifier: prior.identifier)
                else { continue }
                if !outcome.readable {
                    // A failed APNs retry must never evict a readable alert. Only
                    // reuse an exact, already displayed local copy or a payload
                    // that independently passes authenticated decryption.
                    content.sound = nil
                    content.interruptionLevel = .passive
                    guard content.userInfo["e2e"] != nil, SMSNotificationIdentity.sameDelivery(content.userInfo, old)
                    else { continue }
                    if prior.trigger is UNPushNotificationTrigger {
                        let previous = E2ESMSPush.open(old, store: KeychainE2EKeyStore.shared)
                        guard case .decrypted = previous, let verified = E2ESMSPush.notification(for: previous)
                        else { continue }
                        content.title = verified.title
                        content.subtitle = verified.subtitle ?? ""
                        content.body = verified.body
                        content.threadIdentifier = verified.threadIdentifier ?? ""
                        content.userInfo = old
                    } else {
                        // Never promote a local history reference to a trusted
                        // remote push. Tapping must still verify the envelope.
                        content.title = prior.content.title
                        content.subtitle = prior.content.subtitle
                        content.body = prior.content.body
                        content.threadIdentifier = prior.content.threadIdentifier
                    }
                    content.userInfo.removeValue(forKey: E2ESMSPush.deferredPreviewKey)
                }
                stale.append(prior.identifier)
            }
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
            }
            self.finish(content, replacing: stale)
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
