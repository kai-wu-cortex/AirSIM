import AVFoundation
import CallKit
import CryptoKit
import Foundation
import UIKit
import UserNotifications
import WidgetKit

enum BackgroundStandbySuspensionPolicy {
    static func shouldStopAudio(isAlreadySuspended: Bool) -> Bool {
        !isAlreadySuspended
    }

    /// CallKit owns the shared AVAudioSession while a system call is active.
    /// Deactivating it from the standby engine tears down CallKit audio and can
    /// end the call immediately after answer.
    static func shouldDeactivateSession(callKitAudioActive: Bool) -> Bool {
        !callKitAudioActive
    }

    static func shouldRunStandby(callKitAudioActive: Bool) -> Bool {
        !callKitAudioActive
    }
}

extension Notification.Name {
    static let airsimRemoteSMSReceived = Notification.Name("AirSIMRemoteSMSReceived")
    static let airsimOpenSMSConversation = Notification.Name("AirSIMOpenSMSConversation")
    static let airsimOpenIncomingCall = Notification.Name("AirSIMOpenIncomingCall")
    static let airsimOpenOtherAndroidCall = Notification.Name("AirSIMOpenOtherAndroidCall")
}

enum OtherAndroidCallPresentationRequest {
    private static let key = "airsim.pending-other-android-call"
    static func mark(_ info: [AnyHashable: Any], defaults: UserDefaults = .standard) {
        guard let identity = OtherDeviceCallReminder.key(from: info) else { return }
        defaults.set(["event": "other_android_incoming", "agent_id": identity.agentID,
            "call_id": identity.callID, "generation": String(identity.generation)], forKey: key)
    }
    static func consume(defaults: UserDefaults = .standard) -> [AnyHashable: Any]? {
        defer { defaults.removeObject(forKey: key) }
        return defaults.dictionary(forKey: key)
    }
}

/// 锁屏来电通知使用的稳定标识；动作不要求设备解锁，也不会强制打开 App 界面。
enum IncomingCallNotification {
    static let categoryIdentifier = "AIRSIM_INCOMING_CALL"
    static let mirrorCategoryIdentifier = "AIRSIM_INCOMING_CALL_MIRROR"
    static let answerActionIdentifier = "AIRSIM_ANSWER_CALL"
    static let rejectActionIdentifier = "AIRSIM_REJECT_CALL"
    static let callIDKey = "call_id"

    static func registerCategory() {
        let answer = UNNotificationAction(
            identifier: answerActionIdentifier,
            title: "接听",
            options: []
        )
        let reject = UNNotificationAction(
            identifier: rejectActionIdentifier,
            title: "拒绝",
            options: [.destructive]
        )
        let category = UNNotificationCategory(
            identifier: categoryIdentifier,
            actions: [answer, reject],
            intentIdentifiers: [],
            options: []
        )
        let mirrorCategory = UNNotificationCategory(
            identifier: mirrorCategoryIdentifier,
            actions: [],
            intentIdentifiers: [],
            options: []
        )
        UNUserNotificationCenter.current().setNotificationCategories([category, mirrorCategory])
    }
}

enum IncomingCallPresentationRequest {
    static let key = "airsim.pending-in-app-call-presentation"

    static func markPending(defaults: UserDefaults = .standard) {
        defaults.set(true, forKey: key)
    }

    static func consume(defaults: UserDefaults = .standard) -> Bool {
        let pending = defaults.bool(forKey: key)
        if pending { defaults.removeObject(forKey: key) }
        return pending
    }


    static func isPending(defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: key)
    }
}

/// A cold launch can precede the SwiftUI subscription. Only keep a delivery
/// reference here. Legacy fallback IDs may contain the entire message body.
enum IncomingSMSPresentationRequest {
    static let key = "airsim.pending-sms-sender"
    private static let idKey = "airsim.pending-sms-delivery"

    static func markPending(sender: String, message: SMSMessage? = nil, defaults: UserDefaults = .standard) {
        defaults.set(sender, forKey: key)
        defaults.set(message?.deliveryID?.isEmpty == false ? message?.id : nil, forKey: idKey)
    }

    static func consumeTarget(defaults: UserDefaults = .standard) -> (sender: String, messageID: String?)? {
        defer {
            defaults.removeObject(forKey: key)
            defaults.removeObject(forKey: idKey)
        }
        guard let sender = defaults.string(forKey: key) else { return nil }
        return (sender, defaults.string(forKey: idKey))
    }

    static func consume(defaults: UserDefaults = .standard) -> String? {
        consumeTarget(defaults: defaults)?.sender
    }
}

/// Resolve local notifications from durable history, and remote notifications only
/// after the existing E2E validation. A local history reference is never trusted in APNs.
struct IncomingSMSNotificationTarget {
    static let localMessageIDKey = "airsim_local_sms_id"
    let message: SMSMessage
    let remoteSMS: IncomingRemoteSMS?

    static func localUserInfo(for message: SMSMessage) -> [AnyHashable: Any] {
        ["event": "incoming_sms", localMessageIDKey: message.id,
         "received_at_ms": message.receiptDate.timeIntervalSince1970 * 1_000,
         "agent_id": message.sourceAgentID ?? "", "delivery_id": message.deliveryID ?? ""]
    }

    /// Only authenticated, complete deliveries missing from this installation.
    /// Filter by the local delivery ledger before doing any Keychain work.
    static func missingEncryptedMessages(_ payloads: [[AnyHashable: Any]], stored: [SMSMessage],
                                         keyStore: any E2EKeyStoring = KeychainE2EKeyStore.shared,
                                         permits: (String) -> Bool) -> [SMSMessage] {
        struct Delivery: Hashable { let agent: String; let id: String }
        var known = Set(stored.compactMap { message -> Delivery? in
            guard !message.isOutgoing, let agent = message.sourceAgentID, let id = message.deliveryID else { return nil }
            return Delivery(agent: agent, id: id)
        })
        return payloads.compactMap { info in
            guard info["event"] as? String == "incoming_sms", info["e2e"] != nil,
                  let agent = info["agent_id"] as? String, let id = info["delivery_id"] as? String,
                  !known.contains(Delivery(agent: agent, id: id)), permits(agent),
                  let pushed = try? IncomingRemoteSMS(userInfo: info, keyStore: keyStore),
                  pushed.agentID == agent, pushed.deliveryID == id, !pushed.contentTruncated else { return nil }
            known.insert(Delivery(agent: agent, id: id))
            return pushed.message
        }
    }

    static func resolve(userInfo: [AnyHashable: Any], requestIdentifier: String,
                        isRemote: Bool, storedMessages: [SMSMessage],
                        keyStore: any E2EKeyStoring = KeychainE2EKeyStore.shared) -> Self? {
        if isRemote {
            guard let pushed = try? IncomingRemoteSMS(userInfo: userInfo, keyStore: keyStore) else { return nil }
            return Self(message: pushed.message, remoteSMS: pushed)
        }
        let reference = userInfo[localMessageIDKey] as? String
        let matches = storedMessages.filter { message in
            guard !message.isOutgoing else { return false }
            if let reference { return message.id == reference }
            // Notifications delivered by older versions contain no userInfo.
            guard let delivery = message.deliveryID, !delivery.isEmpty else { return false }
            return requestIdentifier == SMSNotificationCoordinator.localIdentifier(
                agentID: message.sourceAgentID, deliveryID: delivery)
        }
        guard matches.count == 1, let message = matches.first else { return nil }
        return Self(message: message, remoteSMS: nil)
    }

    /// Save attention state before navigating, including cold launches and a
    /// truncated push whose full body will arrive later through another route.
    @discardableResult
    func recordOpened(in store: LocalHistoryStore, legacySourceAgentID: String?) -> Bool {
        if let pushed = remoteSMS, !pushed.contentTruncated,
           store.ingestMessages([pushed.message], legacySourceAgentID: legacySourceAgentID) == nil {
            return false
        }
        // Let history's authenticated alias migration resolve legacy identities;
        // the currently selected/only paired device is not itself proof of origin.
        return store.markMessagesRead([message])
    }
}

/// 接收锁屏通知动作，并在系统授予的后台执行时间内直接控制模块通话。
@MainActor
final class AirSIMNotificationDelegate: NSObject, UIApplicationDelegate, @preconcurrency UNUserNotificationCenterDelegate {
    private let coldLaunchCallHandler = ColdLaunchCallKitHandler()

    /// AppModel has taken over CallKit actions; release the cold-launch browser so
    /// two VoWLAN controllers do not run concurrent Bonjour/network recovery loops.
    func releaseColdLaunchHandler() {
        coldLaunchCallHandler.stop()
    }
    private let historyStore = LocalHistoryStore()

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        PrivateRelayController.shared.receiver = self
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        IncomingCallNotification.registerCategory()
        CrashDiagnosticsStore.shared.start()
        let policy = ConnectionModeRuntimePolicy(mode: ConnectionModePreference.selected())
        CallKitController.shared.setEnabled(policy.usesCallKit)
        if policy.usesCallKit, CallKitController.shared.handler == nil {
            CallKitController.shared.handler = coldLaunchCallHandler
        }
		// Watch token 与跨设备接听所有权必须在冷启动阶段就可接收，不能等待
		// SwiftUI 首屏 onAppear（锁屏 PushKit 唤醒时首屏可能永远不出现）。
		WatchCallCoordinator.shared.start()
        // Install the PushKit receiver even when cloud signaling is disabled;
        // start() keeps desiredPushTypes empty in that case (no registration).
        VoIPPushController.shared.start()
        if CloudSignalingPreference.isEnabled() {
            application.registerForRemoteNotifications()
        }
#if DEBUG
        print(!CloudSignalingPreference.isEnabled()
            ? "[AirSIM Local] 已跳过 APNs 与 PushKit 注册"
            : "[AirSIM APNs] 已启动普通通知与 PushKit 注册")
#endif
        return true
    }

    func applicationDidEnterBackground(_ application: UIApplication) {
        PrivateRelayController.shared.stop()
    }

    func applicationDidBecomeActive(_ application: UIApplication) {
        // 首次授权弹窗可能晚于 didFinishLaunching 返回；回到前台时重新登记是幂等的。
        guard CloudSignalingPreference.isEnabled() else { return }
        VoIPPushController.shared.start()
        application.registerForRemoteNotifications()
        Task { await VoIPPushController.shared.syncRegistration() }
    }

    func applicationProtectedDataDidBecomeAvailable(_ application: UIApplication) {
        recoverDeliveredSMS()
    }

    /// iOS can display a push without running the app, or before first unlock.
    /// Re-open only encrypted payloads still in Notification Center, locally.
    /// Use the same deletion/attention rules as normal receipt and never alert again.
    private var recoveringSMS = false
    func recoverDeliveredSMS() {
        guard CloudSignalingPreference.isEnabled(), !recoveringSMS else { return }
        recoveringSMS = true
        Task { @MainActor in
            defer { recoveringSMS = false }
            let delivered = await UNUserNotificationCenter.current().deliveredNotifications()
            guard CloudSignalingPreference.isEnabled() else { return }
            let encrypted = delivered.compactMap { item -> [AnyHashable: Any]? in
                guard item.request.trigger is UNPushNotificationTrigger,
                      let info = PrivateRelayVault.unpack(item.request.content.userInfo),
                      info["event"] as? String == "incoming_sms", info["e2e"] != nil else { return nil }
                return info
            }
            guard !encrypted.isEmpty, let stored = historyStore.notificationDeliveries() else { return }
            let recovered = IncomingSMSNotificationTarget.missingEncryptedMessages(encrypted, stored: stored) {
                PairedAndroidDeviceStore.permits($0)
            }
            if !recovered.isEmpty {
                let saved = PairedAndroidDeviceStore.withSMSIdentitySnapshot { current in
                    historyStore.ingestMessages(recovered, legacySourceAgentID: current.uniqueAgentID)
                }
                if saved?.changed == true {
                    refreshSMSWidgetSnapshot()
                    NotificationCenter.default.post(name: .airsimRemoteSMSReceived, object: nil)
                }
            }
            // The app may already have the full SMS while the extension ran before unlock.
            // Only replace placeholders still present for non-deleted, verified deliveries.
            let messages = recovered.isEmpty ? stored : (historyStore.notificationDeliveries() ?? [])
            for item in delivered where item.request.trigger is UNPushNotificationTrigger {
                let info = item.request.content.userInfo
                guard info[E2ESMSPush.deferredPreviewKey] as? Bool == true,
                      let agent = info["agent_id"] as? String, PairedAndroidDeviceStore.permits(agent),
                      let id = info["delivery_id"] as? String,
                      let message = messages.first(where: {
                          !$0.isOutgoing && $0.sourceAgentID == agent && $0.deliveryID == id
                      }) else { continue }
                IncomingSMSNotifier.restorePreview(item.request, for: message)
            }
        }
    }

    func application(
        _ application: UIApplication,
        didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data
    ) {
        guard CloudSignalingPreference.isEnabled() else { return }
        VoIPPushController.shared.storeAlertToken(deviceToken)
#if DEBUG
        print("[AirSIM APNs] 普通通知 token 已更新；字节数=\(deviceToken.count)")
#endif
    }

    func application(
        _ application: UIApplication,
        didFailToRegisterForRemoteNotificationsWithError error: Error
    ) {
        guard CloudSignalingPreference.isEnabled() else { return }
        VoIPPushController.shared.clearAlertToken()
#if DEBUG
        print("[AirSIM APNs] 普通通知 token 注册失败：\(error.localizedDescription)")
#endif
    }

    func application(
        _ application: UIApplication,
        didReceiveRemoteNotification userInfo: [AnyHashable: Any],
        fetchCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void
    ) {
        guard CloudSignalingPreference.isEnabled() else {
            completionHandler(.noData)
            return
        }
        guard let userInfo = PrivateRelayVault.unpack(userInfo) else { completionHandler(.noData); return }
        if userInfo["event"] as? String == "call_owner" {
            IncomingCallNotifier.shared.reconcilePush(userInfo)
        }
        if userInfo["event"] as? String == "call_owner",
           let owner = userInfo["owner"] as? String,
           owner == "watch" || owner == "android" {
            let callID = userInfo["call_id"] as? String
            let uuid = (userInfo["call_uuid"] as? String).flatMap(UUID.init(uuidString:))
            let generation = (userInfo["generation"] as? NSNumber)?.uint64Value
            let phase = userInfo["phase"] as? String
            if CallKitController.shared.matchesCurrentCall(
                callID: callID, uuid: uuid, generation: generation
            ) {
                // Cloud answer acknowledgment and the Android call_owner push can
                // arrive out of order. A prepared/answered cloud session already
                // proves this iPhone owns the call; do not end it as answeredElsewhere.
                let answered = CallKitController.shared.currentCallIsAnswered
                    || IPhoneCloudCallSession.shared.answered
                if owner == "android", phase == "active", answered {
                    completionHandler(.noData)
                    return
                }
                let reason: CXCallEndedReason
                if owner == "android" {
                    reason = phase == "active" ? .answeredElsewhere : .remoteEnded
                } else {
                    reason = phase == "active" ? .answeredElsewhere : .declinedElsewhere
                }
                CallKitController.shared.reportCurrentCallEnded(reason: reason)
                IPhoneCloudCallSession.shared.stop()
                completionHandler(.newData)
            } else {
                completionHandler(.noData)
            }
            return
        }
        do {
            let pushed = try IncomingRemoteSMS(userInfo: userInfo)
            SMSNotificationCoordinator.shared.markPush(agentID: pushed.agentID,
                                                        deliveryID: pushed.deliveryID)
            let saved = persistRemoteSMS(pushed)
            if saved {
                NotificationCenter.default.post(name: .airsimRemoteSMSReceived, object: nil)
            }
            completionHandler(saved ? .newData : .noData)
        } catch RemoteSMSPushError.unsupportedEvent {
            completionHandler(.noData)
        } catch {
#if DEBUG
            print("[AirSIM APNs] 短信推送解析失败：\(error.localizedDescription)")
#endif
            completionHandler(.failed)
        }
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        guard let info = PrivateRelayVault.unpack(notification.request.content.userInfo) else { completionHandler([]); return }
        if info["event"] as? String == "call_owner" {
            IncomingCallNotifier.shared.reconcilePush(info)
            completionHandler(CallNotificationTruth.isMissedPush(info) ? [.banner, .list] : [])
            return
        }
        if info["event"] as? String == "missed_call" {
            completionHandler([.banner, .list]); return
        }
        if notification.request.content.userInfo["event"] as? String == "other_android_incoming" {
            completionHandler([.banner, .list]); return
        }
        if CloudAnswerFailureNotifier.presentsInForeground(info) {
            completionHandler([.banner, .list]); return
        }
        guard info["event"] as? String == "incoming_sms" else {
            completionHandler([])
            return
        }
        var presentation: SMSNotificationCoordinator.RemotePresentation = .alert
        if notification.request.trigger is UNPushNotificationTrigger,
           let pushed = try? IncomingRemoteSMS(userInfo: info) {
            presentation = SMSNotificationCoordinator.shared.claimRemotePresentation(
                agentID: pushed.agentID, deliveryID: pushed.deliveryID, carrier: pushed.carrierDelivery)
        }
        // Silent repairs may be local or remote. Keep the corrected list entry
        // even when the extension has already withdrawn the original banner.
        if notification.request.content.interruptionLevel == .passive { completionHandler([.list]); return }
        switch presentation {
        case .alert: break
        case .replaceLocal: completionHandler([.list]); return
        case .ignore: completionHandler([]); return
        }
        // Check after the delivery claim so a delayed APNs receipt still
        // prevents a second local banner. A locked extension may not decrypt.
        guard SMSAlertFreshness.shouldAlert(userInfo: info) else { completionHandler([.list]); return }
        completionHandler([.banner, .list, .sound])
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let actionIdentifier = response.actionIdentifier
        if response.notification.request.content.userInfo["event"] as? String == "other_android_incoming" {
            let info = response.notification.request.content.userInfo
            OtherAndroidCallPresentationRequest.mark(info)
            NotificationCenter.default.post(name: .airsimOpenOtherAndroidCall, object: nil, userInfo: info)
            completionHandler(); return
        }
        let request = response.notification.request
        let isRemoteSMS = request.trigger is UNPushNotificationTrigger
        let smsInfo = PrivateRelayVault.unpack(request.content.userInfo) ?? [:]
        if smsInfo["event"] as? String == "incoming_sms"
            || (!isRemoteSMS && request.identifier.hasPrefix("airsim.sms.")) {
            // Delivery, dismissal and unrelated actions are not evidence of reading.
            guard actionIdentifier == UNNotificationDefaultActionIdentifier else {
                completionHandler(); return
            }
            let target = IncomingSMSNotificationTarget.resolve(
                userInfo: smsInfo, requestIdentifier: request.identifier,
                isRemote: isRemoteSMS, storedMessages: isRemoteSMS ? [] : historyStore.notificationDeliveries() ?? [])
            if let pushed = target?.remoteSMS {
                SMSNotificationCoordinator.shared.markPush(agentID: pushed.agentID,
                                                            deliveryID: pushed.deliveryID)
            }
            if let target {
                let saved = PairedAndroidDeviceStore.withSMSIdentitySnapshot { current in
                    target.recordOpened(in: historyStore, legacySourceAgentID: current.uniqueAgentID)
                }
                if saved {
                    refreshSMSWidgetSnapshot()
                }
                // Also reload an existing scene when the message was already stored/read.
                NotificationCenter.default.post(name: .airsimRemoteSMSReceived, object: nil)
            }
            // Invalid/locked encrypted pushes may open the inbox, never a plaintext fallback sender.
            // Resolve after authenticated ingestion. Old notifications can name
            // the carrier even though the stored conversation has a real number.
            let opened = target.map { historyStore.messageForNotification(id: $0.message.id) ?? $0.message }
            if let opened { IncomingSMSPresentationRequest.markPending(sender: opened.sender, message: opened) }
            NotificationCenter.default.post(
                name: .airsimOpenSMSConversation,
                object: nil,
                userInfo: opened.map { ["sender": $0.sender, "messageID": $0.id] }
            )
            completionHandler()
            return
        }
        if response.notification.request.content.userInfo["event"] as? String == "incoming_call",
           actionIdentifier == UNNotificationDefaultActionIdentifier {
            IncomingCallPresentationRequest.markPending()
            NotificationCenter.default.post(name: .airsimOpenIncomingCall, object: nil)
            completionHandler()
            return
        }
        guard actionIdentifier == IncomingCallNotification.answerActionIdentifier
                || actionIdentifier == IncomingCallNotification.rejectActionIdentifier,
              let callID = (response.notification.request.content.userInfo["action_call_id"]
                ?? response.notification.request.content.userInfo[IncomingCallNotification.callIDKey]) as? String else {
            completionHandler()
            return
        }

        Task { @MainActor in
            defer {
                center.removeDeliveredNotifications(
                    withIdentifiers: [response.notification.request.identifier]
                )
                completionHandler()
            }
            do {
                if callID.hasPrefix("local:") {
                    guard let model = CallKitController.shared.handler as? AppModel else { throw DeviceCallRoutingError.stale }
                    _ = try await model.performOwnedIncomingNotificationAction(actionIdentifier, callID: callID)
                    return
                }
                guard let api = await coldLaunchCallHandler.availableSamsungAPI() else {
                    throw CallKitBridgeError.noReachableTransport
                }
                let status = try await api.callStatus()
                // 必须匹配仍在振铃的同一通电话，防止用户点击过期通知误操作新通话。
                guard status.active?.id == callID,
                      status.active?.direction == "incoming",
                      let state = status.active?.state,
                      ["incoming", "waiting"].contains(state) else { return }

                if actionIdentifier == IncomingCallNotification.answerActionIdentifier {
                    try await api.answerCall(callID: callID)
                } else {
                    _ = try await api.rejectCall(callID: callID)
                }
            } catch {
                Self.reportActionFailure(error)
            }
        }
    }

    private static func reportActionFailure(_ error: Error) {
        let content = UNMutableNotificationContent()
        content.title = "AirSIM 操作失败"
        content.body = error.localizedDescription
        content.sound = .default
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(
                identifier: "airsim.call-action-failed.\(UUID().uuidString)",
                content: content,
                trigger: nil
            )
        )
    }

    // Foreground long-poll and APNs share the same CallKit and history identities.
    // A duplicate already in durable storage is safe to acknowledge; a write failure isn't.
    func acceptPrivateEvent(_ info: [AnyHashable: Any]) async -> Bool {
        guard let agent = info["agent_id"] as? String else { return false }
        // Discard a queued delivery for a device the user explicitly forgot.
        guard PairedAndroidDeviceStore.permits(agent) else { return true }
        guard PrivateRelayController.shared.active?.acceptsAgent(agent) == true else { return false }
        switch info["event"] as? String {
        case "incoming_call":
            guard let call = try? IncomingVoIPCall(userInfo: info) else { return false }
            let controller = CallKitController.shared
            if controller.currentSystemCallUUID == call.uuid { return true }
            return await withCheckedContinuation { continuation in
                controller.reportIncomingPush(call) { error in
                    if error == nil && controller.currentSystemCallUUID == call.uuid {
                        WatchCallCoordinator.shared.publishIncoming(call)
                    }
                    continuation.resume(returning: error == nil)
                }
            }
        case "call_owner":
            return await withCheckedContinuation { continuation in
                application(.shared, didReceiveRemoteNotification: info) { result in
                    continuation.resume(returning: result != .failed)
                }
            }
        case "incoming_sms":
            guard let pushed = try? IncomingRemoteSMS(userInfo: info) else { return false }
            if pushed.contentTruncated {
                // Another transport may already have delivered the complete SMS.
                guard let id = pushed.message.deliveryID, !id.isEmpty else { return false }
                return historyStore.loadMessages().contains { $0.deliveryID == id && $0.sourceAgentID == agent }
            }
            guard let saved = PairedAndroidDeviceStore.withSMSIdentitySnapshot({ current in
                historyStore.ingestMessages([pushed.message], legacySourceAgentID: current.uniqueAgentID)
            }) else { return false }
            if saved.changed {
                refreshSMSWidgetSnapshot()
                NotificationCenter.default.post(name: .airsimRemoteSMSReceived, object: nil)
            }
            return true
        default:
            return false
        }
    }

    private func persistRemoteSMS(_ pushed: IncomingRemoteSMS) -> Bool {
        // 超长内容在 APNs payload 中只带预览，等待下次与 Agent 同步完整正文，避免本地出现两条。
        guard !pushed.contentTruncated else { return false }
        let saved = PairedAndroidDeviceStore.withSMSIdentitySnapshot { current in
            historyStore.ingestMessages([pushed.message], legacySourceAgentID: current.uniqueAgentID)
        }
        guard let saved, saved.changed else { return false }
        refreshSMSWidgetSnapshot()
        return true
    }

    private func refreshSMSWidgetSnapshot() {
        // A background notification need not create a SwiftUI scene/AppModel.
        // Refresh counts from durable state without starting any connection.
        let store = AirSIMWidgetStore()
        var snapshot = store.load()
        let stored = historyStore.loadMessages()
        let unread = historyStore.unreadMessageIDs(in: stored)
        snapshot.devices = snapshot.devices.map { device in
            var updated = device
            updated.unreadMessages = Set(stored.filter {
                $0.sourceAgentID == device.id && unread.contains($0.id)
            }.map(\.id)).count
            return updated
        }
        snapshot.messages = snapshot.devices.flatMap { device in
            AirSIMWidgetSnapshot.recentRecords(stored, for: device.id,
                agent: \.sourceAgentID, date: \.timestamp).map { message in
                .init(agentID: message.sourceAgentID, date: message.timestamp, incoming: !message.isOutgoing,
                      contentPreview: AirSIMWidgetSnapshot.messagePreview(message.content),
                      unread: unread.contains(message.id))
            }
        }
        if store.save(snapshot) { WidgetCenter.shared.reloadTimelines(ofKind: AirSIMWidgetSnapshot.kind) }
    }
}

/// SwiftUI 状态中心尚未建立时也能响应系统接听/拒接；AppModel 启动后会接管 handler。
@MainActor
private final class ColdLaunchCallKitHandler: CallKitActionHandling {
    func callKitAnswerAccepted(uuid: UUID) {
        guard let call = CallKitController.shared.currentIncomingPush, call.uuid == uuid else { return }
        WatchCallCoordinator.shared.publish(callID: call.callID, callUUID: uuid, phase: .connecting,
            number: call.number, callerName: call.callerName, answeredOnPhone: true)
    }

    private let vowlan = VoWLANController()

    init() { vowlan.startBrowsing() }
    func stop() { vowlan.stopBrowsing() }

    private func selectedAgent() -> VoWLANDiscoveredAgent? {
        let candidates = vowlan.discoveredAgents.filter {
            PairedAndroidDeviceStore.permits($0.id)
                && VoWLANCredentialStore.load(agentID: $0.id) != nil
        }
        if let bound = AndroidAgentBindingPreference.selected() {
            return candidates.first { $0.id == bound }
        }
        return candidates.count == 1 ? candidates[0] : nil
    }

    func availableSamsungAPI() async -> AirSIMAPI? {
        // PushKit can answer before the SwiftUI AppModel and Bonjour browser
        // have completed startup. Wait briefly for the bound device, never use
        // the legacy global credential or an arbitrary discovered Android.
        for attempt in 0..<10 {
            await vowlan.probeNow()
            if vowlan.availability.isOnlineForDisplay,
               let activeEndpoint = vowlan.availability.endpoint,
               let agent = selectedAgent(),
               agent.endpoint == activeEndpoint,
               let credential = VoWLANCredentialStore.load(agentID: agent.id) {
                return AirSIMAPI(route: .vowlan(endpoint: activeEndpoint, credential: credential))
            }
            if attempt < 9 { try? await Task.sleep(for: .milliseconds(300)) }
        }
        return nil
    }

    func callKitStart(number: String) async throws {
        let intentID = CallKitController.shared.currentSystemCallUUID ?? UUID()
        guard let api = await availableSamsungAPI() else { throw CallKitBridgeError.noReachableTransport }
        guard !Task.isCancelled,
              CallKitController.shared.currentSystemCallUUID == intentID else { throw CancellationError() }
        try await api.dial(number: number, operationID: intentID)
    }
    func callKitPrepareAudioSession() throws {
        if ConnectionModePreference.selected() == .bluetooth,
           CallKitController.shared.currentIncomingPush?.isVirtual != true {
            try AVAudioSession.sharedInstance().setCategory(.playAndRecord, mode: .voiceChat,
                                                           options: [.allowBluetoothHFP])
            return
        }
        if ConnectionModePreference.selected() != .bluetooth, CloudModePreference.isEnabled(),
           CallKitController.shared.currentIncomingPush?.authenticatedMediaURL != nil {
            try IPhoneCloudCallSession.shared.prepareAudioForCallKit()
        }
    }
    func callKitAnswer(origin: CallAnswerOrigin) async throws {
        if ConnectionModePreference.selected() == .bluetooth,
           CallKitController.shared.currentIncomingPush?.isVirtual != true {
            let uuid = CallKitController.shared.currentSystemCallUUID
            for _ in 0..<25 {
                guard !Task.isCancelled, let uuid,
                      CallKitController.shared.currentSystemCallUUID == uuid else { throw CancellationError() }
                if let model = CallKitController.shared.handler as? AppModel {
                    try await model.callKitAnswer(uuid: uuid, origin: origin)
                    return
                }
                try await Task.sleep(for: .milliseconds(200))
            }
            throw CallKitBridgeError.bluetoothUnavailable
        }
        if let pushedCall = CallKitController.shared.currentIncomingPush,
           pushedCall.isVirtual {
            try VirtualCallTTSController.shared.prepare(pushedCall)
        } else if CloudModePreference.isEnabled(),
                  let pushedCall = CallKitController.shared.currentIncomingPush,
                  pushedCall.authenticatedMediaURL != nil {
            try await IPhoneCloudCallSession.shared.answer(pushedCall)
            // didActivate can arrive before the media WebSocket is ready.
            startAcceptedCloudAudioIfReady()
        } else if let api = await availableSamsungAPI() {
            try await api.answerCall()
        } else {
            throw CallKitBridgeError.noReachableTransport
        }
    }
    func callKitEnd() async throws {
        if ConnectionModePreference.selected() == .bluetooth,
           CallKitController.shared.currentIncomingPush?.isVirtual != true {
            guard let model = CallKitController.shared.handler as? AppModel,
                  let uuid = CallKitController.shared.currentSystemCallUUID else {
                throw CallKitBridgeError.bluetoothUnavailable
            }
            try await model.callKitEnd(uuid: uuid)
            return
        }
        if VirtualCallTTSController.shared.isPrepared
            || CallKitController.shared.currentIncomingPush?.isVirtual == true {
            VirtualCallTTSController.shared.stop()
            return
        }
        if CloudModePreference.isEnabled(),
           let pushedCall = CallKitController.shared.currentIncomingPush,
            pushedCall.authenticatedMediaURL != nil {
            if IPhoneCloudCallSession.shared.isPrepared {
                await IPhoneCloudCallSession.shared.end()
            } else {
                try await IPhoneCloudCallSession.shared.reject(pushedCall)
            }
            return
        }
        guard let api = await availableSamsungAPI() else { throw CallKitBridgeError.noReachableTransport }
        let call = (try? await api.callStatus())?.active
        if let call,
           call.direction == "incoming",
           ["incoming", "waiting"].contains(call.state) {
            _ = try await api.rejectCall(callID: call.id)
        } else {
            try await api.hangupCall(callID: call?.id)
        }
    }
    func callKitSetMuted(_ muted: Bool) async {
        if VirtualCallTTSController.shared.isPrepared {
            VirtualCallTTSController.shared.setMuted(muted)
            return
        }
        // The call still owns its mute intent while the media socket reconnects.
        let cloud = IPhoneCloudCallSession.shared
        if let call = cloud.call, cloud.answered {
            if CallKitController.shared.ownsCloudCall(call) { cloud.setMuted(muted) }
            return
        }
        if let api = await availableSamsungAPI() { try? await api.setAudioMuted(muted) }
    }
    func callKitPlayDTMF(_ digits: String) async throws {
        if VirtualCallTTSController.shared.isPrepared { return }
        for digit in digits where "0123456789*#".contains(digit) {
            guard let api = await availableSamsungAPI() else { throw CallKitBridgeError.noReachableTransport }
            try await api.sendDTMF(String(digit))
        }
    }
    func callKitAudioSessionDidActivate() async {
        if VirtualCallTTSController.shared.isPrepared {
            VirtualCallTTSController.shared.start()
        } else {
            startAcceptedCloudAudioIfReady()
        }
    }
    private func startAcceptedCloudAudioIfReady() {
        let session = IPhoneCloudCallSession.shared
        guard let incoming = session.call,
              CallKitController.shared.matchesCurrentCall(callID: incoming.callID, uuid: incoming.uuid,
                  agentID: incoming.agentID, generation: incoming.generation),
              CloudCallAudioStartupPolicy.shouldStart(answered: session.answered,
                  mediaPrepared: session.isPrepared, lifecycleState: session.lifecycleState,
                  isOutgoing: incoming.isOutgoing, managedByCallKit: true,
                  callKitAudioSessionActive: CallKitController.shared.audioSessionIsActive) else { return }
        session.startAudioWithRetry()
    }
    func callKitAudioSessionDidDeactivate() {
        if VirtualCallTTSController.shared.isPrepared { VirtualCallTTSController.shared.stop() }
        else { IPhoneCloudCallSession.shared.stopAudio() }
    }
    func callKitProviderDidReset() async {
        if VirtualCallTTSController.shared.isPrepared { VirtualCallTTSController.shared.stop() }
        else { IPhoneCloudCallSession.shared.stopAudio() }
    }
    func callKitDidFail(_ message: String) {}
}

enum BackgroundStandbyPreference {
    static let key = "airsim.background-standby-enabled"

    /// Off by default: silent audio keeps the process alive but is expensive.
    static func isEnabled(defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: key) as? Bool ?? false
    }
}

/// 个人侧载模式下维持静音播放，让 iOS 在熄屏后继续执行模块来电轮询。
@MainActor
final class BackgroundStandbyController {
    private var engine: AVAudioEngine?
    private var player: AVAudioPlayerNode?
    var audioGraphPrepared: Bool { engine != nil }
    private let silentBuffer: AVAudioPCMBuffer
    private var enabled = false
    private var appIsBackground = false
    private var suspendedForCall = false
    private var retryTask: Task<Void, Never>?
    private var interruptionObserver: NSObjectProtocol?
    private var mediaServicesResetObserver: NSObjectProtocol?

    init() {
        let format = AVAudioFormat(standardFormatWithSampleRate: 8_000, channels: 1)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 8_000)!
        buffer.frameLength = buffer.frameCapacity
        if let samples = buffer.floatChannelData?.pointee {
            samples.initialize(repeating: 0, count: Int(buffer.frameLength))
        }
        silentBuffer = buffer

        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            Task { @MainActor [weak self] in
                self?.handleInterruption(notification)
            }
        }
        mediaServicesResetObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.mediaServicesWereResetNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.ensureRunning()
            }
        }
    }

    deinit {
        retryTask?.cancel()
        if let interruptionObserver {
            NotificationCenter.default.removeObserver(interruptionObserver)
        }
        if let mediaServicesResetObserver {
            NotificationCenter.default.removeObserver(mediaServicesResetObserver)
        }
    }

    func setEnabled(_ enabled: Bool) {
        self.enabled = enabled
        if enabled {
            ensureRunning()
        } else {
            stop(deactivateSession: true)
        }
    }

    /// 在即将退到后台时预启动，回到前台后立即释放音频硬件。
    func setApplicationIsBackground(_ isBackground: Bool) {
        if isBackground {
            prepareForBackground()
        } else if !suspendedForCall {
            appIsBackground = false
            stop(deactivateSession: true)
        }
    }

    /// scene 进入 inactive 时仍有前台执行资格，必须在这一刻预启动音频。
    /// 真正收到 background 回调后再启动，系统可能已经决定挂起进程。
    func prepareForBackground() {
        appIsBackground = true
        ensureRunning()
    }

    /// 回到前台或后台音频被系统中断后重新确认静音播放仍在运行。
    func ensureRunning() {
        guard enabled, BackgroundStandbyPreference.isEnabled(),
              appIsBackground, !suspendedForCall,
              BackgroundStandbySuspensionPolicy.shouldRunStandby(
                  callKitAudioActive: CallKitController.shared.audioSessionIsActive) else { return }
        retryTask?.cancel()
        retryTask = nil
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try session.setActive(true)
            if engine == nil {
                let graph = AVAudioEngine(), node = AVAudioPlayerNode()
                graph.attach(node)
                graph.connect(node, to: graph.mainMixerNode, format: silentBuffer.format)
                engine = graph; player = node
            }
            guard let engine, let player else { return }
            if !engine.isRunning { try engine.start() }
            if !player.isPlaying {
                player.scheduleBuffer(silentBuffer, at: nil, options: .loops)
                player.play()
            }
#if DEBUG
            print("[AirSIM Background] standby audio running")
#endif
        } catch {
#if DEBUG
            print("[AirSIM Background] standby audio failed: \(error.localizedDescription)")
#endif
            scheduleRetry()
        }
    }

    /// 通话 PCM 必须独占 voiceChat 会话，不能与后台静音播放同时争用输出节点。
    func suspendForCall() {
        guard BackgroundStandbySuspensionPolicy.shouldStopAudio(
            isAlreadySuspended: suspendedForCall
        ) else { return }
        suspendedForCall = true
        stop(deactivateSession: BackgroundStandbySuspensionPolicy.shouldDeactivateSession(
            callKitAudioActive: CallKitController.shared.audioSessionIsActive))
    }

    func resumeAfterCall() {
        suspendedForCall = false
        ensureRunning()
    }

    private func stop(deactivateSession: Bool) {
        retryTask?.cancel()
        retryTask = nil
        player?.stop()
        engine?.stop()
        if deactivateSession,
           BackgroundStandbySuspensionPolicy.shouldDeactivateSession(
               callKitAudioActive: CallKitController.shared.audioSessionIsActive) {
            try? AVAudioSession.sharedInstance().setActive(
                false,
                options: .notifyOthersOnDeactivation
            )
        }
    }

    private func scheduleRetry() {
        guard retryTask == nil, enabled, appIsBackground, !suspendedForCall else { return }
        retryTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            self?.retryNow()
        }
    }

    private func retryNow() {
        retryTask = nil
        ensureRunning()
    }

    private func handleInterruption(_ notification: Notification) {
        guard let rawType = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: rawType),
              type == .ended else { return }
        ensureRunning()
    }
}

/// Only explicit terminal evidence may label a notification as missed.
enum CallNotificationTruth {
    static func isMissed(_ call: CallRecord) -> Bool {
        call.isTerminal && call.direction == "incoming" && call.missed && call.connectedAt == nil
    }
    static func isMissedPush(_ info: [AnyHashable: Any]) -> Bool {
        info["event"] as? String == "call_owner" && info["phase"] as? String == "ended"
            && info["direction"] as? String == "incoming" && info["missed"] as? Bool == true
            && info["notification_status"] as? String == "missed"
    }
    // An absent agent must never act as a wildcard across paired devices.
    static func matches(_ left: [AnyHashable: Any], _ right: [AnyHashable: Any]) -> Bool {
        guard let agent = left["agent_id"] as? String, !agent.isEmpty,
              agent == right["agent_id"] as? String,
              let call = left["call_id"] as? String, !call.isEmpty,
              call == right["call_id"] as? String else { return false }
        if let a = left["generation"] as? NSNumber, let b = right["generation"] as? NSNumber, a != b { return false }
        if let a = left["call_uuid"] as? String, let b = right["call_uuid"] as? String, a != b { return false }
        return true
    }
    static func key(_ info: [AnyHashable: Any]) -> String? {
        guard let agent = info["agent_id"] as? String, !agent.isEmpty,
              let call = info["call_id"] as? String, !call.isEmpty else { return nil }
        // Native Android IDs are UUIDs, never reused across calls. Legacy history
        // without a generation can therefore match its cloud notification safely.
        return Data(agent.utf8).base64EncodedString() + ":" + Data(call.utf8).base64EncodedString()
    }
    static func info(_ call: CallRecord) -> [AnyHashable: Any] {
        ["agent_id": call.sourceAgentID ?? "", "call_id": call.androidID ?? call.sourceCallID ?? call.id]
    }
    static func body(number: String?, callerName: String?, slotIndex: Int?) -> String {
        let number = number.flatMap { $0.isEmpty ? nil : $0 } ?? "未知号码"
        let name = callerName.flatMap { $0.isEmpty ? nil : $0 }
        var parts = [name == nil || name == number ? number : "\(name!) · \(number)"]
        if let slotIndex, slotIndex >= 0 { parts.append("SIM \(slotIndex + 1)") }
        return parts.joined(separator: " · ")
    }
}

/// App 在后台检测到模块来电后发送本地通知；不依赖 APNs 或远程服务器。
@MainActor
final class IncomingCallNotifier {
    static let shared = IncomingCallNotifier()
    private let launchedAt = Date()
    private var missedTasks: [String: Task<Void, Never>] = [:]
    private var missedIDs = Set(UserDefaults.standard.stringArray(forKey: "airsim.missed-notification.ids.v1") ?? [])
    private(set) var currentCallID: String?
    private var notifiedCallIDs: [String] = []

    func requestAuthorization() {
        IncomingCallNotification.registerCategory()
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { granted, error in
#if DEBUG
            if let error {
                print("[AirSIM APNs] 通知授权失败：\(error.localizedDescription)")
            } else {
                print("[AirSIM APNs] 通知授权状态：\(granted ? "已允许" : "未允许")")
            }
#endif
            Task { @MainActor in
                guard CloudSignalingPreference.isEnabled() else { return }
                VoIPPushController.shared.start()
                UIApplication.shared.registerForRemoteNotifications()
            }
        }
    }

    func reconcilePush(_ info: [AnyHashable: Any]) {
        guard ["active", "ended"].contains(info["phase"] as? String ?? "") else { return }
        removeStaleIncoming(info: info)
        if CallNotificationTruth.isMissedPush(info), let key = CallNotificationTruth.key(info) {
            missedTasks.removeValue(forKey: key)?.cancel()
            remember(key)
            let center = UNUserNotificationCenter.current()
            center.removeDeliveredNotifications(withIdentifiers: [localMissedID(key)])
            center.removePendingNotificationRequests(withIdentifiers: [localMissedID(key)])
        }
    }

    private func localMissedID(_ key: String) -> String {
        "airsim.missed." + SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
    }
    private func remember(_ key: String) {
        missedIDs.insert(key)
        if missedIDs.count > 512 { missedIDs = [key] }
        UserDefaults.standard.set(Array(missedIDs), forKey: "airsim.missed-notification.ids.v1")
    }
    private func removeStaleIncoming(info: [AnyHashable: Any]) {
        let center = UNUserNotificationCenter.current()
        Task { @MainActor in
            let delivered = await center.deliveredNotifications()
            let stale = delivered.filter {
                [IncomingCallNotification.categoryIdentifier, IncomingCallNotification.mirrorCategoryIdentifier]
                    .contains($0.request.content.categoryIdentifier)
                    && CallNotificationTruth.matches(info, $0.request.content.userInfo)
            }.map { $0.request.identifier }
            center.removeDeliveredNotifications(withIdentifiers: stale)
        }
    }

    func reconcileHistory(_ records: [CallRecord], previous: [CallRecord], callerName: (String?) -> String) {
        let old = Dictionary(previous.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for call in records where call.isTerminal && old[call.id] != call {
            let info = CallNotificationTruth.info(call)
            removeStaleIncoming(info: info)
            if let key = CallNotificationTruth.key(info), !CallNotificationTruth.isMissed(call) {
                missedTasks.removeValue(forKey: key)?.cancel()
                if call.connectedAt != nil {
                    remember(key)
                    UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [localMissedID(key)])
                }
            }
            // Never replay imported history on launch. An old Agent's explicit
            // missed fact remains eligible even when cloud signaling is enabled.
            guard (call.endedAt ?? call.updatedAt).timeIntervalSinceReferenceDate >= launchedAt.timeIntervalSinceReferenceDate,
                  CallNotificationTruth.isMissed(call), let key = CallNotificationTruth.key(info),
                  !missedIDs.contains(key), missedTasks[key] == nil else { continue }
            let body = CallNotificationTruth.body(number: call.number, callerName: callerName(call.number),
                slotIndex: call.slotIndex ?? call.slotID)
            missedTasks[key] = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(2))
                guard let self else { return }
                defer { self.missedTasks[key] = nil }
                guard !Task.isCancelled, !self.missedIDs.contains(key) else { return }
                let delivered = await UNUserNotificationCenter.current().deliveredNotifications()
                guard !Task.isCancelled, !self.missedIDs.contains(key) else { return }
                if delivered.contains(where: { CallNotificationTruth.isMissedPush($0.request.content.userInfo)
                    && CallNotificationTruth.matches(info, $0.request.content.userInfo) }) {
                    self.remember(key)
                    return
                }
                let content = UNMutableNotificationContent()
                content.title = "AirSIM 未接来电"
                content.body = body
                content.userInfo = info.merging(["event": "missed_call"]) { _, new in new }
                content.categoryIdentifier = "AIRSIM_MISSED_CALL"
                // No second ring. Cloud's later alert replaces this local record.
                do {
                    try await UNUserNotificationCenter.current().add(UNNotificationRequest(
                        identifier: self.localMissedID(key), content: content, trigger: nil))
                    // APNs or corrected history may arrive while add() yields.
                    if Task.isCancelled || self.missedIDs.contains(key) {
                        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [self.localMissedID(key)])
                        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [self.localMissedID(key)])
                    } else { self.remember(key) }
                } catch { /* A later history update may retry. */ }
            }
        }
    }

    func update(call: CallRecord?, callerName: String?, appIsActive: Bool, presentIncoming: Bool = true) {
        if let call, !["incoming", "waiting"].contains(call.state) {
            removeStaleIncoming(info: CallNotificationTruth.info(call))
        }
        let nextID = call.flatMap { ["incoming", "waiting"].contains($0.state) ? $0.id : nil }
        if let old = currentCallID, old != nextID {
            let center = UNUserNotificationCenter.current()
            center.removeDeliveredNotifications(withIdentifiers: ["airsim.incoming.\(old)"])
            center.removePendingNotificationRequests(withIdentifiers: ["airsim.incoming.\(old)"])
        }
        currentCallID = nextID
        guard presentIncoming, !appIsActive,
              let call,
              call.direction == "incoming",
              ["incoming", "waiting"].contains(call.state),
              !notifiedCallIDs.contains(call.id) else { return }

        notifiedCallIDs.append(call.id)
        if notifiedCallIDs.count > 32 { notifiedCallIDs.removeFirst() }

        let content = UNMutableNotificationContent()
        content.title = "AirSIM 来电"
        content.body = CallNotificationTruth.body(number: call.number, callerName: callerName,
            slotIndex: call.slotIndex ?? call.slotID)
        content.sound = .default
        content.interruptionLevel = .timeSensitive
        content.categoryIdentifier = IncomingCallNotification.categoryIdentifier
        content.userInfo = CallNotificationTruth.info(call)
        content.userInfo["action_call_id"] = call.id
        let request = UNNotificationRequest(
            identifier: "airsim.incoming.\(call.id)",
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(request)
    }
}

/// APNs alert and local SMS sync must agree on one notification identity.
/// The key is source agent + delivery ID; the contact name is display-only.
@MainActor
final class SMSNotificationCoordinator {
    static let shared = SMSNotificationCoordinator()
    private struct Entry: Codable {
        var key: String
        var deliveryID: String? = nil
        var agentID: String? = nil
        var pushAt: Date? = nil
        var remotePresentedAt: Date? = nil
        var localAt: Date? = nil
        var localIdentifier: String? = nil
        var touchedAt: Date
    }
    private let keyName = "airsim.sms.notification-ledger.v1"
    private let defaults: UserDefaults
    private var entries: [String: Entry]
    // Short-lived, in-memory carrier evidence only. Keep exact delivery
    // ownership in the durable ledger, never a body or content digest.
    private var recentCarriers: [(date: Date, item: SMSCarrierDelivery)] = []

    private func remember(_ item: SMSCarrierDelivery?) -> SMSCarrierDelivery? {
        guard let item else { return nil }
        let now = Date()
        recentCarriers.removeAll { now.timeIntervalSince($0.date) > 90 }
        let match = item.counterpart(in: recentCarriers.map { $0.item })
        recentCarriers.append((now, item))
        if recentCarriers.count > 64 { recentCarriers.removeFirst() }
        return match
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: keyName),
           let values = try? JSONDecoder().decode([String: Entry].self, from: data) {
            entries = values
        } else {
            entries = [:]
        }
    }

    func key(agentID: String?, deliveryID: String?) -> String {
        Self.deliveryKey(agentID: agentID, deliveryID: deliveryID)
    }

    nonisolated private static func deliveryKey(agentID: String?, deliveryID: String?) -> String {
        let agent = agentID?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let delivery = deliveryID?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let raw = "\(agent)\u{0}\(delivery)"
        return SHA256.hash(data: Data(raw.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    func identifier(for key: String) -> String {
        "airsim.sms.\(key.prefix(40))"
    }

    nonisolated static func localIdentifier(agentID: String?, deliveryID: String?) -> String {
        "airsim.sms.\(deliveryKey(agentID: agentID, deliveryID: deliveryID).prefix(40))"
    }

    func markPush(agentID: String?, deliveryID: String?) {
        guard let deliveryID, !deliveryID.isEmpty else { return }
        let exact = key(agentID: agentID, deliveryID: deliveryID)
        let target = entries[exact]
            ?? entries.values.first(where: { entry in
                entry.deliveryID == deliveryID
                    && (agentID?.isEmpty != false || entry.agentID == nil || entry.agentID == agentID)
            })
        let key = target?.key ?? exact
        var entry = target ?? Entry(key: key, deliveryID: deliveryID, agentID: agentID,
                                    touchedAt: Date())
        entry.pushAt = Date()
        entry.touchedAt = Date()
        entries[key] = entry
        if let identifier = entry.localIdentifier {
            UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [identifier])
            UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [identifier])
        }
        persist()
    }

    /// Receipt callbacks can run before willPresent; receipt alone must not
    /// consume the first foreground presentation. Persist the presentation claim
    /// separately so retries and a second transport cannot alert twice.
    enum RemotePresentation { case alert, replaceLocal, ignore }
    func claimRemotePresentation(agentID: String?, deliveryID: String?,
                                 carrier: SMSCarrierDelivery? = nil) -> RemotePresentation {
        guard let deliveryID, !deliveryID.isEmpty else { return .alert }
        let exact = key(agentID: agentID, deliveryID: deliveryID)
        let matching = entries.values.filter {
            $0.deliveryID == deliveryID
                && (agentID?.isEmpty != false || $0.agentID == nil || $0.agentID == agentID)
        }
        var decision: RemotePresentation = matching.contains { $0.remotePresentedAt != nil } ? .ignore
            : matching.contains { $0.localAt != nil } ? .replaceLocal : .alert
        if decision == .alert, let previous = remember(carrier) {
            // A second wire ID may improve the displayed SIM/number but must
            // not trigger another banner, even if the first has been dismissed.
            markPush(agentID: previous.key.agent, deliveryID: previous.deliveryID)
            decision = .replaceLocal
        }
        markPush(agentID: agentID, deliveryID: deliveryID)
        let entryKey = entries[exact] != nil ? exact : matching.first?.key ?? exact
        if var entry = entries[entryKey] {
            entry.remotePresentedAt = Date()
            entries[entryKey] = entry
            persist()
        }
        return decision
    }

    func claimLocal(agentID: String?, deliveryID: String?,
                    carrier: SMSCarrierDelivery? = nil) -> (key: String, identifier: String)? {
        guard let deliveryID, !deliveryID.isEmpty else { return nil }
        let exact = key(agentID: agentID, deliveryID: deliveryID)
        if entries[exact]?.pushAt != nil || entries[exact]?.localAt != nil { return nil }
        // Older Relay payloads omitted agent_id. Match a legacy entry by
        // delivery ID so a push-first arrival still suppresses local display.
        if entries.values.contains(where: { entry in
            entry.deliveryID == deliveryID
                && (agentID?.isEmpty != false || entry.agentID == nil || entry.agentID == agentID)
                && (entry.pushAt != nil || entry.localAt != nil)
        }) { return nil }
        if remember(carrier) != nil { return nil }
        let identifier = identifier(for: exact)
        var entry = entries[exact] ?? Entry(key: exact, deliveryID: deliveryID,
                                           agentID: agentID, touchedAt: Date())
        entry.localAt = Date()
        entry.localIdentifier = identifier
        entry.touchedAt = Date()
        entries[exact] = entry
        persist()
        return (exact, identifier)
    }

    /// Cloud/APNs is authoritative when a usable alert token exists. Local
    /// notifications are only the owner for local/BLE-only operation.
    func cloudOwnsNotifications() -> Bool {
        CloudSignalingPreference.isEnabled()
            && (!PrivateRelayController.shared.isSelected || PrivateRelayController.shared.active?.wakeEnabled == true)
            && VoIPPushController.shared.registrationReadiness().alertTokenReady
    }

    func hasPush(agentID: String?, deliveryID: String?) -> Bool {
        guard let deliveryID, !deliveryID.isEmpty else { return false }
        let exact = key(agentID: agentID, deliveryID: deliveryID)
        if entries[exact]?.pushAt != nil { return true }
        return entries.values.contains { entry in
            entry.deliveryID == deliveryID
                && (agentID?.isEmpty != false || entry.agentID == nil || entry.agentID == agentID)
                && entry.pushAt != nil
        }
    }

    private func persist() {
        let cutoff = Date().addingTimeInterval(-7 * 24 * 60 * 60)
        entries = entries.filter { $0.value.touchedAt.timeIntervalSinceReferenceDate >= cutoff.timeIntervalSinceReferenceDate }
        if entries.count > 500 {
            let keep = entries.sorted { $0.value.touchedAt > $1.value.touchedAt }.prefix(500)
            entries = Dictionary(uniqueKeysWithValues: keep.map { ($0.key, $0.value) })
        }
        defaults.set(try? JSONEncoder().encode(entries), forKey: keyName)
    }
}

/// 新短信已经由 Agent 的 +CMTI URC 单条读取；App 在后台时补发系统通知。
@MainActor
final class IncomingSMSNotifier {
    private var notifiedMessageIDs: [String] = []
    private let coordinator: SMSNotificationCoordinator
    init(coordinator: SMSNotificationCoordinator? = nil) {
        self.coordinator = coordinator ?? .shared
    }

    func notify(message: SMSMessage, displayName: String, appIsActive: Bool) {
        guard !appIsActive, !message.isOutgoing, !notifiedMessageIDs.contains(message.id),
              SMSAlertFreshness.shouldAlert(timestamp: message.timestamp, receivedAtMS: message.receivedAtMS)
        else { return }
        guard !coordinator.hasPush(
            agentID: message.sourceAgentID, deliveryID: message.deliveryID) else { return }

        if coordinator.cloudOwnsNotifications() {
            notifiedMessageIDs.append(message.id)
            if notifiedMessageIDs.count > 64 { notifiedMessageIDs.removeFirst() }
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(2))
                guard let self, !Task.isCancelled,
                      UIApplication.shared.applicationState != .active,
                      !self.coordinator.hasPush(agentID: message.sourceAgentID, deliveryID: message.deliveryID) else { return }
                // iOS can display APNs without waking the host's receipt callback.
                // Check the system's delivered list, not only the in-process ledger.
                let delivered = await UNUserNotificationCenter.current().deliveredNotifications()
                let info = IncomingSMSNotificationTarget.localUserInfo(for: message)
                let existing = delivered.filter {
                    SMSNotificationIdentity.matches(info, other: $0.request.content.userInfo,
                        identifier: $0.request.identifier)
                }
                var placeholders: [String] = []
                for item in existing {
                    let request = item.request
                    guard request.trigger is UNPushNotificationTrigger else { return }
                    let remote = request.content.userInfo
                    // A failed preview is not a successful delivery. A separately
                    // received local SMS can replace it silently, never by sender alone.
                    if remote["e2e"] != nil, SMSNotificationIdentity.sameDelivery(info, remote),
                       remote[E2ESMSPush.deferredPreviewKey] as? Bool == true
                        || !E2ESMSPush.open(remote, store: KeychainE2EKeyStore.shared).readable {
                        placeholders.append(request.identifier)
                    } else {
                        self.coordinator.markPush(agentID: message.sourceAgentID, deliveryID: message.deliveryID)
                        return
                    }
                }
                // iOS may suspend the fallback task for much longer than two seconds.
                guard !Task.isCancelled, UIApplication.shared.applicationState != .active,
                      SMSAlertFreshness.shouldAlert(timestamp: message.timestamp, receivedAtMS: message.receivedAtMS)
                else { return }
                self.post(message: message, displayName: displayName, replacing: placeholders)
            }
            return
        }
        post(message: message, displayName: displayName)
    }

    private func post(message: SMSMessage, displayName: String, replacing placeholders: [String] = []) {
        let carrier = SMSCarrierDelivery(agentID: message.sourceAgentID, deliveryID: message.deliveryID,
            sender: message.sender, content: message.content, timestamp: message.timestamp,
            simSlot: message.simSlot, simSubID: message.simSubID, simNumber: message.simNumber)
        guard let claim = coordinator.claimLocal(
            agentID: message.sourceAgentID, deliveryID: message.deliveryID, carrier: carrier) else { return }
        notifiedMessageIDs.append(message.id)
        if notifiedMessageIDs.count > 64 { notifiedMessageIDs.removeFirst() }
        Self.publish(message, title: displayName, identifier: claim.identifier, replacing: placeholders)
    }

    static func restorePreview(_ request: UNNotificationRequest, for message: SMSMessage,
                               keyStore: any E2EKeyStoring = KeychainE2EKeyStore.shared) {
        let info = request.content.userInfo
        guard request.trigger is UNPushNotificationTrigger, !message.isOutgoing,
              info[E2ESMSPush.deferredPreviewKey] as? Bool == true,
              SMSNotificationIdentity.sameDelivery(info, IncomingSMSNotificationTarget.localUserInfo(for: message)),
              case .decrypted(let sms) = E2ESMSPush.open(info, store: keyStore), !sms.truncated,
              SMSCarrierDelivery.unpadded(sms.content) == SMSCarrierDelivery.unpadded(message.content)
        else { return }
        let identifier = SMSNotificationCoordinator.localIdentifier(agentID: message.sourceAgentID,
                                                                   deliveryID: message.deliveryID)
        publish(message, title: E2ESMSPush.displaySender(sms.sender), identifier: identifier,
                replacing: [request.identifier])
    }

    private static func publish(_ message: SMSMessage, title: String, identifier: String, replacing placeholders: [String]) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.subtitle = message.simDeliveryLabel
        content.body = message.content
        content.sound = placeholders.isEmpty ? .default : nil
        content.interruptionLevel = placeholders.isEmpty ? .active : .passive
        content.userInfo = IncomingSMSNotificationTarget.localUserInfo(for: message)
        let request = UNNotificationRequest(
            identifier: identifier,
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(request) { error in
            guard error == nil, !placeholders.isEmpty else { return }
            UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: placeholders)
        }
    }
}
