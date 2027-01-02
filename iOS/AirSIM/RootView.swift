import SwiftUI
import UIKit
import Intents

enum SystemCommunicationDestination: Equatable {
    case call(String)
    case message(String)
    case liveActivity(AirSIMLiveActivityAction, callID: String)
}

enum SystemCommunicationURL {
    static func destination(for url: URL) -> SystemCommunicationDestination? {
        if let action = AirSIMLiveActivityActionURL.parse(url) {
            return .liveActivity(action.action, callID: action.callID)
        }
        guard let scheme = url.scheme?.lowercased(), scheme == "tel" || scheme == "im" else {
            return nil
        }
        let prefixLength = scheme.count + 1
        guard url.absoluteString.count > prefixLength else { return nil }
        var target = String(url.absoluteString.dropFirst(prefixLength))
        while target.hasPrefix("//") { target.removeFirst(2) }
        target = String(target.split(separator: "?", maxSplits: 1).first ?? "")
        target = target.removingPercentEncoding ?? target
        target = target.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !target.isEmpty else { return nil }
        return scheme == "tel" ? .call(target) : .message(target)
    }
}

/// Phone / Contacts and CallKit Recents hand off an Intents interaction, not
/// necessarily a tel: URL. Only use the selected handle; never guess a contact's
/// first number, a call-record identifier, or the previous dial-pad contents.
enum SystemCallingIntent {
    static let startCallActivity = "INStartCallIntent"
    static let startAudioCallActivity = "INStartAudioCallIntent"

    enum HandoffError: LocalizedError {
        case unsupportedCall, missingNumber

        var errorDescription: String? {
            switch self {
            case .unsupportedCall: return "AirSIM 仅支持普通语音通话，请选择电话号码后重试。"
            case .missingNumber: return "系统未提供可拨打的单个电话号码，请在 AirSIM 中选择号码后重试。"
            }
        }
    }

    static func number(from activity: NSUserActivity) throws -> String {
        guard [startCallActivity, startAudioCallActivity].contains(activity.activityType) else {
            throw HandoffError.unsupportedCall
        }
        return try number(from: activity.interaction?.intent)
    }

    static func number(from intent: INIntent?) throws -> String {
        let contacts: [INPerson]?
        let destination: INCallDestinationType
        if let intent = intent as? INStartCallIntent {
            guard intent.callCapability == .audioCall || intent.callCapability == .unknown else {
                throw HandoffError.unsupportedCall
            }
            destination = intent.destinationType
            if let selected = intent.contacts, !selected.isEmpty {
                contacts = selected
            } else {
                let record = intent.callRecordToCallBack
                guard record?.callCapability != .videoCall else { throw HandoffError.unsupportedCall }
                contacts = record?.participants
            }
        } else if let intent = intent as? INStartAudioCallIntent {
            // Still delivered by some system Phone / Recents versions.
            destination = intent.destinationType
            contacts = intent.contacts
        } else {
            throw HandoffError.unsupportedCall
        }
        switch destination {
        case .normal, .unknown, .callBack, .redial: break
        default: throw HandoffError.unsupportedCall
        }
        guard let contacts, contacts.count == 1,
              let handle = contacts.first?.personHandle,
              handle.type == .phoneNumber || handle.type == .unknown,
              let value = handle.value, let number = normalizedNumber(value) else {
            throw HandoffError.missingNumber
        }
        return number
    }

    static func normalizedNumber(_ raw: String) -> String? {
        // Remove visual phone formatting only. Do not strip URI domains,
        // extensions, pause/wait sequences, letters or control characters.
        guard !raw.isEmpty, raw.count <= 256 else { return nil }
        let formatting = CharacterSet(charactersIn: " ()-.\u{00a0}\u{202f}")
        let dialCharacters = CharacterSet(charactersIn: "+*#0123456789")
        guard raw.unicodeScalars.allSatisfy({ formatting.contains($0) || dialCharacters.contains($0) }) else { return nil }
        let number = String(raw.unicodeScalars.filter { !formatting.contains($0) })
        guard !number.isEmpty, number.count <= 82,
              !number.dropFirst().contains("+"), number != "+" else { return nil }
        return number
    }
}

extension EnvironmentValues {
    /// A folded display can have the same size classes as a phone with a
    /// bottom bar. Read the current window's bar placement, including changes
    /// while a settings navigation stack is already open.
    var phoneHasVerticalBars: Bool {
#if compiler(>=6.4.1)
        if #available(iOS 27.1, *) { return toolbarVerticalEdge != nil }
#endif
        return false
    }
}

enum PhoneTab: String, CaseIterable, Identifiable {
    case dial = "拨号"
    case recents = "最近通话"
    case messages = "短信"
    case contacts = "通讯录"
    case settings = "设置"

    var id: String { rawValue }

    // Four communication destinations share the capsule. Settings remains a real tab.
    var isProminent: Bool { self == .settings }

    // Stable silhouettes keep the icons aligned as the system selection lens moves.
    var symbolName: String {
        switch self {
        case .dial: return "circle.grid.3x3.fill"
        case .recents: return "clock.fill"
        case .messages: return "ellipsis.message.fill"
        case .contacts: return "person.crop.circle.fill"
        case .settings: return "gearshape.fill"
        }
    }

    private var pointSize: CGFloat {
        switch self {
        case .dial: return 19
        case .recents, .contacts: return 20
        case .messages: return 18
        case .settings: return 19.5
        }
    }

    @MainActor func tabImage(selected: Bool, embeddedTitle: String? = nil) -> UIImage {
        TabBarArtwork.image(symbol: symbolName, pointSize: pointSize, selected: selected,
                            caption: isProminent ? embeddedTitle : nil)
    }

    var tabTitle: String {
        switch self {
        case .recents: return "最近"
        case .contacts: return "联系人"
        default: return rawValue
        }
    }

    var communicationDestination: PhoneTab { self == .settings ? .dial : self }
}

@MainActor
enum TabBarArtwork {
    private static let cache = NSCache<NSString, UIImage>()

    static func image(symbol: String, pointSize: CGFloat, selected: Bool, caption: String? = nil) -> UIImage {
        let key = "\(symbol):\(pointSize):\(selected)" as NSString
        let icon: UIImage
        if let cached = cache.object(forKey: key) {
            icon = cached
        } else {
            let config = UIImage.SymbolConfiguration(pointSize: pointSize,
                weight: selected ? .semibold : .medium, scale: .medium)
            icon = (UIImage(systemName: symbol, withConfiguration: config)
                    ?? UIImage(systemName: "circle", withConfiguration: config) ?? UIImage())
                .withRenderingMode(.alwaysTemplate)
            cache.setObject(icon, forKey: key)
        }

        guard let title = caption, !title.isEmpty else { return icon }
        // The circular prominent tab only draws its image. Include a caption in the
        // template while leaving the real Label in place for VoiceOver and the system.
        let captionKey = "\(key):\(title)" as NSString
        if let cached = cache.object(forKey: captionKey) { return cached }
        let bounds = CGRect(x: 0, y: 0, width: 46, height: 40)
        let caption = NSAttributedString(string: title, attributes: [
            .font: UIFont.systemFont(ofSize: 10, weight: .semibold),
            .foregroundColor: UIColor.black
        ])
        let size = caption.size()
        guard size.width <= bounds.width else { return icon }
        let image = UIGraphicsImageRenderer(size: bounds.size).image { _ in
            icon.draw(at: CGPoint(x: bounds.midX - icon.size.width / 2, y: 13 - icon.size.height / 2))
            caption.draw(at: CGPoint(x: bounds.midX - size.width / 2, y: 34 - size.height / 2))
        }.withRenderingMode(.alwaysTemplate)
        cache.setObject(image, forKey: captionKey)
        return image
    }
}

/// Browsing the app is a presentation choice, independent of call/media ownership.
/// Keep it scoped to one session so a later incoming call cannot inherit it.
struct CallBrowsingState: Equatable {
    private(set) var minimizedSessionID: String?

    static func sessionID(lifecycle: CallLifecycleSnapshot, fallbackCallID: String?) -> String? {
        if lifecycle.state.representsCall, lifecycle.state != .ending,
           let uuid = lifecycle.callUUID {
            return "call:\(uuid.uuidString)"
        }
        return fallbackCallID.map { "record:\($0)" }
    }

    func isMinimized(sessionID: String?) -> Bool {
        guard let sessionID else { return false }
        return minimizedSessionID == sessionID
    }

    mutating func minimize(sessionID: String?) { minimizedSessionID = sessionID }
    mutating func restore() { minimizedSessionID = nil }

    mutating func reconcile(sessionID: String?) {
        if minimizedSessionID != sessionID { restore() }
    }
}

private struct InAppCallOverlayVisibleKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var inAppCallOverlayVisible: Bool {
        get { self[InAppCallOverlayVisibleKey.self] }
        set { self[InAppCallOverlayVisibleKey.self] = newValue }
    }
}

private struct CarrierInterruptionBanner: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dynamicTypeSize) private var typeSize
    let notice: CarrierInterruption

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                Image(systemName: "phone.down.fill").foregroundStyle(.orange).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(L10n.t("运营商语音资源不足"))
                        .font(.subheadline.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
                    if let slot = notice.line?.slotIndex {
                        Text(notice.origin.number)
                            .monospacedDigit().lineLimit(1).truncationMode(.middle)
                        let device = model.pairedDeviceRecords.first { $0.id == notice.origin.agentID }?.displayName
                        Text(["SIM \(slot + 1)", device].compactMap { $0 }.joined(separator: " · "))
                            .foregroundStyle(.secondary).lineLimit(1)
                    } else {
                        Text(L10n.t("无法确认原 SIM，请在拨号页选卡。"))
                    }
                }
                .font(.caption).accessibilityElement(children: .combine)
                Spacer(minLength: 0)
                if !typeSize.isAccessibilitySize { retryButton }
                Button { model.dismissCarrierInterruption(notice.id) } label: {
                    Image(systemName: "xmark").font(.subheadline.weight(.semibold))
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain).foregroundStyle(.secondary)
                .accessibilityLabel(L10n.t("关闭卡片"))
            }
            if typeSize.isAccessibilitySize { retryButton }
        }
        .padding(.leading, 14).padding(.trailing, 2).padding(.vertical, 10)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .padding(.horizontal)
        .accessibilityIdentifier("carrier-interruption")
    }

    @ViewBuilder private var retryButton: some View {
        if notice.line != nil {
            Button(L10n.t("重拨")) {
                Task { await model.retryCarrierCall(notice.id) }
            }
            .buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
            .controlSize(.large).fixedSize(horizontal: true, vertical: false)
            .disabled(model.isBusy)
            .accessibilityIdentifier("carrier-redial")
        }
    }
}

/// 五个主要目的地使用系统 TabView；iOS 26 原生标签栏负责 Liquid Glass、
/// 长按放大与选中态交互，避免分页手势和自绘按钮争抢横向滑动。
struct RootView: View {
    @Environment(\.phoneHasVerticalBars) private var verticalBars
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var appUpdates: AppUpdateController
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var appUpdatePresentation: AppUpdatePresentation?
    @State private var widgetDevice: AndroidAgentPresentation?
    @AppStorage("airsim.selected-tab") private var selectedTabRawValue = PhoneTab.dial.rawValue
    @AppStorage("airsim.settings.return-tab") private var settingsReturnTab = PhoneTab.dial
    @State private var settingsSection = AirSIMSettingsTab.devices
    @State private var settingsPaths: [AirSIMSettingsTab: [AirSIMSettingsPage]] = [:]
    @State private var tabExchange: PhoneTabExchange?
    @State private var toolbarMotion: InboxToolbarMotion?
    @State private var showingRecentsDetail = false
    @State private var callbackSIMRequest: CallbackSIMDialRequest?
    @State private var dialRequestInFlight = false
    @State private var pendingSMSRecipient: String?
    @State private var messageListState = SMSConversationListState()
    // Expanded portrait can enter Messages showing only the empty detail.
    // Start with the list and keep subsequent sidebar choices for this window.
    @State private var messageColumns: NavigationSplitViewVisibility =
        UIDevice.current.userInterfaceIdiom == .phone ? .all : .automatic
    @State private var selectedConversation: SMSConversationKey?
    @State private var showingConversation = false
    @State private var smsReturnMotion = SMSReturnMotion()
    @State private var callBrowsing = CallBrowsingState()
    @AppStorage("airsim.first-connection-complete") private var firstConnectionComplete = false

    private var presentedCall: CallRecord? {
#if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.environment["AIRSIM_UI_FIXTURE"] == "sms-navigation",
           let preview = SMSNavigationFixture.previewCall { return preview }
#endif
        return model.inAppPresentedCall
    }

    private var callSessionID: String? {
        CallBrowsingState.sessionID(lifecycle: model.callLifecycleSnapshot,
                                    fallbackCallID: presentedCall?.id)
    }

    private var callOverlayVisible: Bool {
        presentedCall != nil && !callBrowsing.isMinimized(sessionID: callSessionID)
    }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            VStack(spacing: 0) {
                if let call = presentedCall, callBrowsing.isMinimized(sessionID: callSessionID) {
                    MinimizedCallBar(call: call, onRestore: restoreCall)
                        .zIndex(1)
                }
                phoneTabs
            }
            .tint(settings.theme.accent)
            .environment(\.inAppCallOverlayVisible, callOverlayVisible)
            .opacity(callOverlayVisible ? 0 : 1)
            .allowsHitTesting(!callOverlayVisible)
            .accessibilityHidden(callOverlayVisible)

            if let call = presentedCall, callOverlayVisible {
                ActiveCallView(call: call, onMinimize: minimizeCall, onOpenMessages: openMessagesDuringCall)
                    .zIndex(1)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.98)))
            }
        }
        .background(PhoneBackdrop())
        .modifier(CallbackSIMDialChoice(request: $callbackSIMRequest, choose: confirmCallbackSIM))
        .onChange(of: model.callLifecycleSnapshot.state.representsCall) { inCall in
            if inCall { callbackSIMRequest = nil }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: model.inAppPresentedCall?.id)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: callOverlayVisible)
        .onChange(of: callSessionID) { callBrowsing.reconcile(sessionID: $0) }
        .onChange(of: callOverlayVisible) { visible in
            if visible {
                UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
            }
        }
        .preferredColorScheme(settings.appearance.colorScheme)
        .environment(\.locale, settings.language == .system ? .autoupdatingCurrent
                     : Locale(identifier: settings.language == .en ? "en_US" : "zh_CN"))
        .safeAreaInset(edge: .top, spacing: 0) {
            if let reminder = model.otherDeviceCallReminders.first {
                Button {
                    _ = model.openOtherDeviceCallNotification(reminder.userInfo)
                } label: {
                    Label("\(reminder.deviceName) 来电 · 其他设备 \(model.otherDeviceCallReminders.count)", systemImage: "phone.badge.waveform")
                        .font(.subheadline.weight(.semibold)).padding(12)
                        .frame(maxWidth: .infinity)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
                }
                .buttonStyle(.plain).padding(.horizontal)
            } else if let notice = model.carrierInterruption, appUpdateCallIdle,
                      notice.isCurrent(), scenePhase == .active {
                CarrierInterruptionBanner(notice: notice)
            }
        }
        .sheet(item: $model.focusedOtherDeviceCall, onDismiss: presentAppUpdateIfIdle) { reminder in
            OtherDeviceCallSheet(reminder: reminder).environmentObject(model)
        }
        .sheet(item: $widgetDevice, onDismiss: presentAppUpdateIfIdle) { device in
            DeviceInfoCard(deviceID: device.id).environmentObject(model)
        }
        .fullScreenCover(isPresented: Binding(
            get: { !firstConnectionComplete && !appUpdates.needsNotes && appUpdatePresentation == nil && appUpdateCallIdle },
            // Completion is written only by explicit actions in the onboarding view.
            // A call can temporarily dismiss this cover without completing pairing.
            set: { _ in }
        )) {
            AirSIMFirstConnectionView()
                .environmentObject(model)
        }
        .onOpenURL(perform: handleSystemCommunicationURL)
        .onContinueUserActivity(SystemCallingIntent.startCallActivity, perform: handleSystemCallingActivity)
        .onContinueUserActivity(SystemCallingIntent.startAudioCallActivity, perform: handleSystemCallingActivity)
        .fullScreenCover(item: $appUpdatePresentation, onDismiss: presentAppUpdateIfIdle) { presentation in
            AppUpdateSheet(presentation: presentation, updates: appUpdates)
        }
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            presentAppUpdateIfIdle()
            if firstConnectionComplete && appUpdateCallIdle {
                _ = await appUpdates.check(manual: false)
                if appUpdateCallIdle { await appUpdates.checkAndroid(manual: false) }
                presentAppUpdateIfIdle()
            }
        }
        .onChange(of: appUpdates.needsNotes) { _ in presentAppUpdateIfIdle() }
        .onChange(of: appUpdates.pendingUpdate) { _ in presentAppUpdateIfIdle() }
        .onChange(of: appUpdates.pendingAndroidRelease) { _ in presentAppUpdateIfIdle() }
        .onChange(of: selectedTabRawValue) { _ in presentAppUpdateIfIdle() }
        .onChange(of: firstConnectionComplete) { complete in
            if complete && scenePhase == .active && appUpdateCallIdle {
                Task {
                    _ = await appUpdates.check(manual: false)
                    if appUpdateCallIdle { await appUpdates.checkAndroid(manual: false) }
                    presentAppUpdateIfIdle()
                }
            }
        }
        .onChange(of: model.inAppPresentedCall?.id) { _ in handleAppUpdateCallChange() }
        .onChange(of: model.activeCall?.id) { _ in handleAppUpdateCallChange() }
        .onChange(of: model.remoteCall?.id) { _ in handleAppUpdateCallChange() }
        .onChange(of: model.pendingOutgoingCall?.id) { _ in handleAppUpdateCallChange() }
        .onChange(of: model.errorMessage) { _ in presentAppUpdateIfIdle() }
        .onAppear {
            if let info = OtherAndroidCallPresentationRequest.consume() { _ = model.openOtherDeviceCallNotification(info) }
            if let pending = IncomingSMSPresentationRequest.consumeTarget() {
                openSMSConversation(pending.sender, messageID: pending.messageID)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .airsimRemoteSMSReceived)) { _ in
            model.reloadMessagesFromLocalStore()
        }
        .onReceive(NotificationCenter.default.publisher(for: .airsimOpenSMSConversation)) { notification in
            let pending = IncomingSMSPresentationRequest.consumeTarget()
            let sender = pending?.sender ?? notification.userInfo?["sender"] as? String
            guard let sender else {
                openMessagesDuringCall()
                return
            }
            openSMSConversation(sender, messageID: pending?.messageID ?? notification.userInfo?["messageID"] as? String)
        }
        .onReceive(NotificationCenter.default.publisher(for: .airsimOpenIncomingCall)) { _ in
            callBrowsing.restore()
            model.presentCurrentCallInApp()
        }
        .onReceive(NotificationCenter.default.publisher(for: .airsimOpenOtherAndroidCall)) { notification in
            let info = OtherAndroidCallPresentationRequest.consume() ?? notification.userInfo ?? [:]
            _ = model.openOtherDeviceCallNotification(info)
        }
        .alert(L10n.t(model.errorMessage?.hasPrefix("短信") == true ? "短信提示" : "错误"), isPresented: errorBinding) {
            Button(L10n.t("确定")) { model.errorMessage = nil }
        } message: {
            Text(model.errorMessage ?? "")
        }
    }

    private var usesSplitMessages: Bool {
        if #available(iOS 17.0, *) { return horizontalSizeClass == .regular }
        return false
    }

    private func tabLabel(_ tab: PhoneTab, circular: Bool = false) -> some View {
        let title = L10n.t(tab.tabTitle)
        return Label {
            Text(title)
        } icon: {
            Image(uiImage: tab.tabImage(selected: selectedTab == tab, embeddedTitle: circular ? title : nil))
        }
        .environment(\.symbolVariants, .none)
    }

    @ViewBuilder
    private func tabScreen(_ tab: PhoneTab) -> some View {
        switch tab {
        case .dial: DialPadView()
        case .recents:
            RecentsView(onCall: dialRecentCall, onMessage: composeMessage, showingDetail: $showingRecentsDetail,
                        toolbarMotion: $toolbarMotion)
        case .messages: messagesTab
        case .contacts: ContactsView(onCall: dial, onMessage: composeMessage)
        case .settings:
            if usesSettingsTabs {
                // Keep a valid selection in the inactive controller even on
                // cold launch. Its sibling owns the visible settings controls.
                Color.clear.toolbar(.hidden, for: .tabBar)
            } else {
                settingsScreen
            }
        }
    }

    private var usesSettingsTabs: Bool { UIDevice.current.userInterfaceIdiom == .phone }
    private var showsSettingsGroup: Bool { usesSettingsTabs && selectedTab == .settings }

    private var settingsScreen: some View {
        AirSIMSettingsView(section: $settingsSection, paths: $settingsPaths) {
            selectFromBar(settingsReturnTab.communicationDestination)
        }
    }

    private func tabBadgeText(_ tab: PhoneTab) -> String? {
        let count: Int
        switch tab {
        case .recents: count = model.unseenMissedCallIDs.count
        case .messages: count = model.unreadMessageIDs.count
        default: return nil
        }
        return AirSIMWidgetSnapshot.badgeText(count)
    }

    private func tabBadge(_ tab: PhoneTab) -> Text? {
        tabBadgeText(tab).map { Text(verbatim: $0) }
    }

    private var standardTabs: some View {
        TabView(selection: selectedTabBinding) {
            ForEach(PhoneTab.allCases) { tab in
                tabScreen(tab)
                    .tag(tab)
                    .tabItem { tabLabel(tab) }
                    .badge(tabBadge(tab))
            }
        }
    }

    @ViewBuilder
    private var tabNavigation: some View {
#if compiler(>=6.4)
        if #available(iOS 27.0, *) {
            let separateSettings = !verticalBars && usesSettingsTabs
            let stackedLabels = PhoneTabExchange.stackedLabels(verticalBars: verticalBars,
                                                               compactHeight: verticalSizeClass == .compact)
            TabView(selection: selectedTabBinding) {
                ForEach(PhoneTab.allCases) { tab in
                    let prominent = separateSettings && tab.isProminent
                    Tab(value: tab, role: prominent ? .prominent : nil) {
                        tabScreen(tab)
                            .background { PhoneTabBarHandoff() }
                    } label: {
                        tabLabel(tab, circular: prominent && stackedLabels)
                    }
                    // Reapply badges after UIKit restores the vertical items,
                    // otherwise it can attach unread SMS to the first button.
                    .badge(verticalBars && (showsSettingsGroup || visibleExchange?.startedAt != nil) ? nil : tabBadge(tab))
                    // UIKit rejects a restored selection if all tabs are
                    // hidden. The Settings placeholder hides its own bar.
                    .hidden(showsSettingsGroup && tab != .settings)
                }
            }
        } else {
            standardTabs
        }
#else
        standardTabs
#endif
    }

    private var tabGroups: some View {
        // Nested TabViews compete for the same system rail. Keep the two groups
        // at one level even when a fold moves the tabs from the edge to the
        // bottom. The active settings form then retains its draft and sheets.
        ZStack {
            tabNavigation
                .phoneTabBarAlwaysExpanded()
                .opacity(showsSettingsGroup ? 0 : 1)
                .allowsHitTesting(!showsSettingsGroup)
                .accessibilityHidden(showsSettingsGroup)
            if showsSettingsGroup {
                settingsScreen
            }
        }
    }

    private var phoneTabs: some View {
        tabGroups
#if compiler(>=6.4)
            // Duo places the visible controls outside UITabBar. Only hand a
            // horizontal exchange to the bottom-bar presentation cover.
            .environment(\.phoneTabExchangeID, verticalBars ? nil : visibleExchange?.id)
            .overlay {
                if #available(iOS 27.0, *), let exchange = visibleExchange {
                    PhoneTabExchangeView(exchange: exchange, vertical: verticalBars, section: settingsSection,
                                         accent: settings.theme.accent, badge: tabBadgeText) {
                        // A cold settings stack can take longer to lay out than
                        // the spring itself. Wait for the rail's first frame.
                        if tabExchange?.id == exchange.id { tabExchange?.start() }
                    } onRailUnavailable: {
                        if tabExchange?.id == exchange.id { tabExchange = nil }
                    }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                    .task {
                        if !verticalBars, tabExchange?.id == exchange.id { tabExchange?.start() }
                    }
                    .task(id: exchange.startedAt) {
                        // If UIKit never exposes a rail, leave its buttons alone.
                        let timeout = exchange.startedAt == nil
                            ? PhoneTabExchange.presentationTimeout : PhoneTabExchange.duration
                        do { try await Task.sleep(for: .seconds(timeout)) }
                        catch { return }
                        if tabExchange?.id == exchange.id { tabExchange = nil }
                    }
                    .id(exchange.id)
                }
            }
            .onChange(of: permitsTabExchange) { enabled in
                if !enabled { tabExchange = nil }
            }
            .onChange(of: verticalBars) { _ in tabExchange = nil }
#endif
            .phoneTabSelectionFeedback(selectedTabRawValue)
            .task(id: toolbarMotion?.id) {
                // Tear down the frame clock even when a sheet covers the toolbar.
                guard let request = toolbarMotion else { return }
                do { try await Task.sleep(for: .milliseconds(800)) } catch { return }
                if toolbarMotion?.id == request.id { toolbarMotion = nil }
            }
    }

    @ViewBuilder
    private var messagesTab: some View {
        if #available(iOS 17.0, *), usesSplitMessages {
            NavigationSplitView(columnVisibility: $messageColumns) {
                messagesList.navigationSplitViewColumnWidth(min: 280, ideal: 320, max: 400)
            } detail: {
                if let key = selectedConversation, showingConversation {
                    MessageThreadView(conversation: key, usesSystemBack: false, onBack: { showingConversation = false })
                        .id(key)
                } else {
                    ContentUnavailableView("选择一段对话", systemImage: "message",
                        description: Text("从左侧选择短信，或新建一条短信。"))
                }
            }
            .navigationSplitViewStyle(.balanced)
        } else {
            NavigationStack {
                messagesList
                    .background(SMSListReturnTransition(motion: smsReturnMotion))
                    .navigationDestination(isPresented: $showingConversation) {
                        if let key = selectedConversation {
                            MessageThreadView(conversation: key, returnMotion: smsReturnMotion,
                                              onBack: { showingConversation = false })
                                .id(key)
                                .toolbar(.hidden, for: .tabBar)
                        }
                    }
            }
        }
    }

    private var messagesList: some View {
        MessagesView(pendingRecipient: $pendingSMSRecipient, state: $messageListState,
                     openConversation: showSMSConversation)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                SMSConversationListToolbar(state: $messageListState, toolbarMotion: $toolbarMotion)
            }
    }

    private var errorBinding: Binding<Bool> {
        Binding(
            get: { model.errorMessage?.isEmpty == false },
            set: { if !$0 { model.errorMessage = nil } }
        )
    }

    private func presentAppUpdateIfIdle() {
        guard scenePhase == .active, appUpdatePresentation == nil,
              appUpdateCallIdle, model.focusedOtherDeviceCall == nil, widgetDevice == nil,
              model.carrierInterruption == nil, model.errorMessage == nil else { return }
        if appUpdates.needsNotes {
            appUpdatePresentation = .notes
        } else if firstConnectionComplete && selectedTabRawValue == PhoneTab.dial.rawValue,
                  let candidate = appUpdates.pendingUpdate {
            appUpdatePresentation = .result(.init(message: "发现应用新版本", candidate: candidate))
        } else if firstConnectionComplete && selectedTabRawValue == PhoneTab.dial.rawValue,
                  let candidate = appUpdates.pendingAndroidRelease {
            appUpdatePresentation = .android(candidate)
        }
    }

    private var appUpdateCallIdle: Bool {
        model.inAppPresentedCall == nil && model.activeCall == nil
            && model.remoteCall == nil && model.pendingOutgoingCall == nil
    }

    private func handleAppUpdateCallChange() {
        if !appUpdateCallIdle {
            widgetDevice = nil
            appUpdatePresentation = nil
        } else { presentAppUpdateIfIdle() }
    }

    private var selectedTabBinding: Binding<PhoneTab> {
        Binding(get: { selectedTab }, set: selectFromBar)
    }

    private var permitsTabMotion: Bool {
        !reduceMotion && !reduceTransparency && contrast == .standard && scenePhase == .active && !callOverlayVisible
    }

    private var permitsBarMotion: Bool {
        permitsTabMotion && !showingRecentsDetail && !showingConversation && !messageListState.editMode.isEditing
    }

    private var permitsTabExchange: Bool {
#if compiler(>=6.4)
        if #available(iOS 27, *) {
            // Split-view selections and detail state in an inactive tab do
            // not hide the native bar. Only its own layout governs the handoff.
            return permitsTabMotion && usesSettingsTabs && (verticalBars || verticalSizeClass == .regular)
        }
#endif
        return false
    }

    private var visibleExchange: PhoneTabExchange? {
        guard permitsTabExchange, tabExchange?.destination == selectedTab else { return nil }
        return tabExchange
    }

    private func selectFromBar(_ newTab: PhoneTab) {
        guard newTab != selectedTab else { return }
        if #available(iOS 26, *), permitsBarMotion {
            toolbarMotion = InboxToolbarMotion(from: selectedTab, to: newTab, previous: toolbarMotion)
        } else {
            toolbarMotion = nil
        }
        tabExchange = permitsTabExchange
            ? PhoneTabExchange(from: selectedTab, to: newTab, previous: tabExchange) : nil
        switchTab(to: newTab)
    }

    private var selectedTab: PhoneTab {
        get { PhoneTab(rawValue: selectedTabRawValue) ?? .dial }
        nonmutating set {
            // Deep links, notifications and in-call actions have their own transitions.
            toolbarMotion = nil
            tabExchange = nil
            switchTab(to: newValue)
        }
    }

    private func switchTab(to tab: PhoneTab) {
        if tab == .settings && selectedTab != .settings {
            settingsReturnTab = selectedTab
        }
        selectedTabRawValue = tab.rawValue
    }

    private func dialRecentCall(_ call: CallRecord) {
        guard let number = RecentCallDialPolicy.numberToDial(call.number) else { return }
        guard let line = model.recentCallDialTarget(for: call) else {
            // Missing/obsolete history uses precisely the ordinary dial-pad route,
            // including its currently selected phone and SIM, without a history alert.
            dialUsingCurrentSIM(number)
            return
        }
        guard !dialRequestInFlight else { return }
        dialRequestInFlight = true
        showingConversation = false
        model.numberInput = number
        selectedTab = .dial
        Task {
            defer { dialRequestInFlight = false }
            await model.dial(line: line)
        }
    }

    private func dial(_ number: String) {
        let agentID = AndroidAgentBindingPreference.selected() ?? model.currentAndroidAgent?.id
        if let agentID {
            let slots = model.simSlots(for: agentID)
            if slots.count > 1 {
                callbackSIMRequest = .init(agentID: agentID, number: number, slots: slots)
                return
            }
        }
        dialUsingCurrentSIM(number)
    }

    private func confirmCallbackSIM(_ request: CallbackSIMDialRequest, _ slot: AndroidSIMSlot) {
        let agentID = request.usesOriginalDevice ? request.agentID
            : (AndroidAgentBindingPreference.selected() ?? model.currentAndroidAgent?.id)
        guard request.permits(agentID: agentID, liveSlots: agentID.map { model.simSlots(for: $0) } ?? [],
                              slotID: slot.id, callInProgress: model.callLifecycleSnapshot.state.representsCall || model.pendingOutgoingCall != nil) else {
            callbackSIMRequest = nil
            model.errorMessage = "设备或 SIM 卡已变化，请重新选择后拨号"
            return
        }
        callbackSIMRequest = nil
        if request.usesOriginalDevice {
            guard PairedAndroidDeviceStore.permits(request.agentID),
                  model.pairedDeviceRecords.contains(where: { $0.id == request.agentID }) else {
                model.errorMessage = RecentCallDialError.missingDevice.localizedDescription
                return
            }
            showingConversation = false
            model.numberInput = request.number
            selectedTab = .dial
            let line = RecentCallDialTarget(agentID: request.agentID, simAccount: slot.id, slotIndex: slot.slotIndex)
            Task { await model.dial(line: line) }
        } else {
            model.selectSIMSlot(slot.id, for: request.agentID)
            dialUsingCurrentSIM(request.number)
        }
    }

    private func dialUsingCurrentSIM(_ number: String) {
        guard !dialRequestInFlight else { return }
        // Claim the submission before scheduling the task, so another system
        // callback cannot overwrite numberInput before AppModel snapshots it.
        dialRequestInFlight = true
        showingConversation = false
        model.numberInput = number
        selectedTab = .dial
        Task {
            defer { dialRequestInFlight = false }
            await model.dial()
        }
    }

    private func composeMessage(_ number: String) {
        minimizeCall()
        showingConversation = false
        pendingSMSRecipient = number
        selectedTab = .messages
    }

    private func openSMSConversation(_ sender: String, messageID: String?) {
        minimizeCall()
        model.reloadMessagesFromLocalStore()
        if let key = model.smsConversations.notification(sender: sender, messageID: messageID) {
            showSMSConversation(key)
        } else {
            showingConversation = false
            selectedTab = .messages
            messageListState.searchText = sender
        }
    }

    private func minimizeCall() {
        callBrowsing.minimize(sessionID: callSessionID)
    }

    private func restoreCall() {
        callBrowsing.restore()
    }

    private func openMessagesDuringCall() {
        minimizeCall()
        selectedTab = .messages
    }

    private func showSMSConversation(_ key: SMSConversationKey) {
        if selectedTab != .messages { selectedTab = .messages }
        selectedConversation = key
        showingConversation = true
    }

    private func handleSystemCommunicationURL(_ url: URL) {
        if let target = AirSIMWidgetDestination.parse(url) {
            // Widget links only navigate. Never treat a widget tap as a dial or
            // SMS-send command, and never retarget an established call.
            if target.destination != .deviceInfo, let id = target.agentID,
               !model.callLifecycleSnapshot.state.representsCall,
               !IPhoneCloudCallSession.shared.hasActiveCall,
               model.pairedAndroidAgents.contains(where: { $0.id == id }) {
                model.bindAndroidAgent(id)
            }
            switch target.destination {
            case .deviceInfo:
                // An older timeline may still refer to a different phone.
                // Inspect that exact phone without changing the current binding.
                guard appUpdateCallIdle, appUpdatePresentation == nil, model.focusedOtherDeviceCall == nil,
                      !model.callLifecycleSnapshot.state.representsCall,
                      !IPhoneCloudCallSession.shared.hasActiveCall,
                      !CallKitController.shared.managesCurrentCall else { return }
                guard let id = target.agentID,
                      let device = model.pairedDeviceHistory.first(where: { $0.id == id })
                else { selectedTab = .settings; return }
                widgetDevice = device
            case .status: selectedTab = .settings
            case .dial: selectedTab = .dial
            case .messages: openMessagesDuringCall()
            case .contacts: selectedTab = .contacts
            case .recents: selectedTab = .recents
            }
            return
        }
        switch SystemCommunicationURL.destination(for: url) {
        case let .call(number):
            handleSystemCallNumber(SystemCallingIntent.normalizedNumber(number))
        case let .message(recipient):
            composeMessage(recipient)
        case let .liveActivity(action, callID):
            // Legacy links still open the app; use the same unified path as intents
            // so a stale island is dismissed instead of showing a Bluetooth-call error.
            Task { _ = await model.performLiveActivityAction(action, callID: callID) }
        case nil:
            break
        }
    }

    private func handleSystemCallingActivity(_ activity: NSUserActivity) {
        do {
            handleSystemCallNumber(try SystemCallingIntent.number(from: activity))
        } catch {
            model.errorMessage = error.localizedDescription
        }
    }

    private func handleSystemCallNumber(_ number: String?) {
        // Handoff must not replace a call, an in-flight request, or an open SIM
        // choice. AppModel and CallKit retain their existing submission guards.
        guard !dialRequestInFlight, callbackSIMRequest == nil,
              model.pendingOutgoingCall == nil,
              !model.callLifecycleSnapshot.state.representsCall,
              !CallKitController.shared.managesCurrentCall,
              !IPhoneCloudCallSession.shared.hasActiveCall else { return }
        guard let number else {
            model.errorMessage = SystemCallingIntent.HandoffError.missingNumber.localizedDescription
            return
        }
        dial(number)
    }
}

@MainActor
final class SMSReturnMotion {
    weak var composerView: UIView?
}

/// Hand the bottom controls off during the native pop, including its reversal
/// when an edge drag is cancelled.
private struct SMSListReturnTransition: UIViewControllerRepresentable {
    let motion: SMSReturnMotion

    func makeUIViewController(context: Context) -> Controller {
        Controller(motion: motion)
    }

    func updateUIViewController(_ controller: Controller, context: Context) {
        controller.motion = motion
        controller.reduceMotion = context.environment.accessibilityReduceMotion
    }

    final class Controller: UIViewController {
        var motion: SMSReturnMotion
        var reduceMotion = false

        init(motion: SMSReturnMotion) {
            self.motion = motion
            super.init(nibName: nil, bundle: nil)
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func loadView() {
            view = UIView()
            view.isUserInteractionEnabled = false
        }

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            guard let transition = transitionCoordinator,
                  let tabs = tabBarController else { return }
            let bar = tabs.tabBar
            let hiddenByController: Bool
            if #available(iOS 18.0, *) { hiddenByController = tabs.isTabBarHidden }
            else { hiddenByController = false }

            let composer = motion.composerView.flatMap { view -> UIView? in
                guard let outgoing = transition.viewController(forKey: .from)?.viewIfLoaded,
                      view.isDescendant(of: outgoing) else { return nil }
                return view
            }
            let animatesBars = animated && !reduceMotion && !UIAccessibility.isReduceMotionEnabled
            let composerAlpha = composer?.alpha ?? 1
            // Revealing the tab bar changes the outgoing host's safe area.
            // Keep its visible controls in the pre-transition screen position,
            // just as UINavigationBar keeps its outgoing item during a pop.
            // The real editor (and its draft/focus) stays in its original host.
            let composerSnapshot = composer.flatMap { view -> UIView? in
                guard animated, let snapshot = view.snapshotView(afterScreenUpdates: false) else { return nil }
                snapshot.frame = view.convert(view.bounds, to: tabs.view)
                snapshot.isUserInteractionEnabled = false
                snapshot.accessibilityElementsHidden = true
                tabs.view.addSubview(snapshot)
                return snapshot
            }
            if composerSnapshot != nil { composer?.alpha = 0 }

            UIView.performWithoutAnimation {
                if #available(iOS 18.0, *), hiddenByController {
                    tabs.setTabBarHidden(false, animated: false)
                }
                bar.isHidden = false
                bar.alpha = animatesBars ? 0 : 1
            }

            let queued = transition.animateAlongsideTransition(in: tabs.view, animation: { _ in
                bar.alpha = 1
                composerSnapshot?.alpha = 0
            }, completion: { context in
                UIView.performWithoutAnimation {
                    if context.isCancelled {
                        if #available(iOS 18.0, *), hiddenByController {
                            tabs.setTabBarHidden(true, animated: false)
                        } else {
                            bar.isHidden = true
                        }
                    }
                    bar.alpha = 1
                    // Apply restored insets before revealing the actual input
                    // after a cancelled edge gesture, avoiding a second jump.
                    tabs.view.layoutIfNeeded()
                    composer?.alpha = composerAlpha
                    composerSnapshot?.removeFromSuperview()
                }
            })
            if !queued {
                bar.alpha = 1
                composer?.alpha = composerAlpha
                composerSnapshot?.removeFromSuperview()
            }
        }
    }
}

/// Keep the system grouped background in light mode and pure black in dark mode.
struct PhoneBackdrop: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        (colorScheme == .dark ? Color.black : Color(uiColor: .systemGroupedBackground))
            .ignoresSafeArea()
    }
}

/// 内容卡片使用系统分组背景，保证深浅色和主题下的可读性。
struct PhoneCard: ViewModifier {
    func body(content: Content) -> some View {
        content.padding(18).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
    }
}

struct PhoneGlassSurface: ViewModifier {
    let cornerRadius: CGFloat
    let tint: Color?
    let interactive: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            let glass = interactive
                ? Glass.regular.tint(tint).interactive()
                : Glass.regular.tint(tint)
            content.glassEffect(
                glass,
                in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            )
        } else {
            content
                .background(
                    .regularMaterial,
                    in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                )
                .overlay {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .strokeBorder(.primary.opacity(0.08))
                }
        }
    }
}

extension View {
    func phoneCard() -> some View { modifier(PhoneCard()) }

    func phoneGlassSurface(
        cornerRadius: CGFloat = 18,
        tint: Color? = nil,
        interactive: Bool = false
    ) -> some View {
        modifier(PhoneGlassSurface(
            cornerRadius: cornerRadius,
            tint: tint,
            interactive: interactive
        ))
    }

    @ViewBuilder
    func phoneTabBarAlwaysExpanded() -> some View {
        if #available(iOS 26.0, *) {
            self.tabBarMinimizeBehavior(.never)
        } else {
            self
        }
    }

    @ViewBuilder
    func phoneTabSelectionFeedback(_ trigger: String) -> some View {
        if #available(iOS 17.0, *) {
            sensoryFeedback(.selection, trigger: trigger)
        } else {
            self
        }
    }
}

/// UI-only callback intent. The existing model/router remains the dial owner.
struct CallbackSIMDialRequest: Identifiable {
    let id = UUID()
    let agentID: String
    let number: String
    let slots: [AndroidSIMSlot]
    var usesOriginalDevice = false
    func permits(agentID current: String?, liveSlots: [AndroidSIMSlot], slotID: String, callInProgress: Bool) -> Bool {
        !callInProgress && current == agentID && slots.contains { $0.id == slotID }
            && liveSlots.contains { $0.id == slotID }
    }
}

private struct CallbackSIMDialChoice: ViewModifier {
    @EnvironmentObject private var model: AppModel
    @Binding var request: CallbackSIMDialRequest?
    let choose: (CallbackSIMDialRequest, AndroidSIMSlot) -> Void
    func body(content: Content) -> some View {
        content.overlay {
            Color.clear.frame(width: 1, height: 1)
                .popover(item: $request) { captured in
                    CompactSIMSelectionPanel(slots: captured.slots,
                        selectedID: model.selectedSIMSlotID(for: captured.agentID), title: captured.usesOriginalDevice ? "原通话卡槽不明确，请选择回拨用卡" : "拨号用卡") { slot in
                        choose(captured, slot)
                    }.compactSIMPopoverPresentation()
                }
        }
    }
}
