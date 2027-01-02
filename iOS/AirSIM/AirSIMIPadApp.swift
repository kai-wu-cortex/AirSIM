import SwiftUI
import AppIntents

/// AirSIM iPhone/iPad 入口：三星 VoWLAN 与独立云端 Relay。
@main
struct AirSIMIPadApp: App {
    // One lazy instance for both scene presentation and background widget intents.
    // Do not wait for onAppear, or create a second transport/CallKit owner.
    // A locked shortcut can renew the system card without constructing the
    // app's call stack or releasing a cold-launch PushKit handler.
    private static let island = LiveActivityController()
    private static let productionModel = AppModel(liveActivityController: island)
    @UIApplicationDelegateAdaptor(AirSIMNotificationDelegate.self) private var appDelegate
    @StateObject private var model: AppModel
    @StateObject private var settings = AppSettings()
    @StateObject private var appUpdates: AppUpdateController
    @Environment(\.scenePhase) private var scenePhase
    private let uiTestDefaults: UserDefaults?

    init() {
#if DEBUG && targetEnvironment(simulator)
        let fixture = SMSNavigationFixture.fromLaunchEnvironment()
        _model = StateObject(wrappedValue: fixture?.model ?? Self.productionModel)
        _appUpdates = StateObject(wrappedValue: fixture?.updates ?? AppUpdateController())
        uiTestDefaults = fixture?.defaults
#else
        _model = StateObject(wrappedValue: Self.productionModel)
        _appUpdates = StateObject(wrappedValue: AppUpdateController())
        uiTestDefaults = nil
#endif
        if uiTestDefaults == nil {
            AirSIMWidgetControlBridge.bootstrap = {
                // A locked cold launch must not overwrite protected history or
                // take ownership away from an incoming PushKit call handler.
                guard UIApplication.shared.isProtectedDataAvailable,
                      !CallKitController.shared.managesCurrentCall else { return }
                _ = Self.productionModel
            }
        }
    }

    @MainActor
    static func setIslandVisible(_ enabled: Bool) async throws {
        let wasEnabled = LiveActivityVisibilityPreference.isEnabled()
        try await island.setVisibilityFromShortcut(enabled)
        if wasEnabled != enabled && LiveActivityVisibilityPreference.isEnabled() == enabled {
            VoIPPushController.shared.setLiveActivityEnabled(enabled)
        }
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(model)
                .environmentObject(model.contacts)
                .environmentObject(model.audio)
                .environmentObject(settings)
                .environmentObject(appUpdates)
                .defaultAppStorage(uiTestDefaults ?? .standard)
                .onAppear {
                    guard uiTestDefaults == nil else { return }
                    WatchCallCoordinator.shared.configure(model: model)
                    WatchCallCoordinator.shared.start()
                    model.start(sceneIsActive: scenePhase == .active)
                }
        }
        .onChange(of: scenePhase) { phase in
            guard uiTestDefaults == nil else { return }
            switch phase {
            case .active:
                model.didBecomeActive()
                appDelegate.recoverDeliveredSMS()
            case .inactive:
                // 必须在真正进入后台前启动音频会话；等到 .background 才启动时，
                // iOS 可能已经冻结进程，后续来电和短信事件便无法继续等待。
                model.willResignActive()
            case .background:
                model.didEnterBackground()
            default:
                break
            }
        }
    }
}

struct EnableAirSIMIslandIntent: LiveActivityStartingIntent {
    static var title: LocalizedStringResource = "开启灵动岛"
    static var description = IntentDescription("开启 AirSIM 灵动岛与锁屏实时活动。重复运行会创建新的实时活动，重新计时。")
    static var openAppWhenRun: Bool = false
    @MainActor func perform() async throws -> some IntentResult {
        try await AirSIMIPadApp.setIslandVisible(true)
        return .result()
    }
}

struct DisableAirSIMIslandIntent: LiveActivityStartingIntent {
    static var title: LocalizedStringResource = "关闭灵动岛"
    static var description = IntentDescription("关闭 AirSIM 灵动岛与锁屏实时活动，保留设备连接和通话。")
    static var openAppWhenRun: Bool = false
    @MainActor func perform() async throws -> some IntentResult {
        try await AirSIMIPadApp.setIslandVisible(false)
        return .result()
    }
}

// Keep the iOS 16 starting capability and the original automation identifiers.
// On iOS 17+ use the current background Live Activity protocol as well.
@available(iOS 17.0, *)
extension EnableAirSIMIslandIntent: LiveActivityIntent {}
@available(iOS 17.0, *)
extension DisableAirSIMIslandIntent: LiveActivityIntent {}

struct AirSIMAppShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: EnableAirSIMIslandIntent(),
            phrases: ["开启 \(.applicationName) 灵动岛"],
            shortTitle: "开启灵动岛", systemImageName: "platter.filled.top.iphone")
        AppShortcut(intent: DisableAirSIMIslandIntent(),
            phrases: ["关闭 \(.applicationName) 灵动岛"],
            shortTitle: "关闭灵动岛", systemImageName: "xmark.circle")
    }
}
