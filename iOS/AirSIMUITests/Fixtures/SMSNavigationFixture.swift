#if DEBUG && targetEnvironment(simulator)
import Foundation

/// Simulator-only UI-test data. Never compiled into device or Release binaries.
/// Uses temporary history and process-local preference overrides, not paired data.
@MainActor
struct SMSNavigationFixture {
    let model: AppModel
    let updates: AppUpdateController
    let defaults: UserDefaults

    private static let previewStartedAt = Date()

    static var previewCall: CallRecord? {
        guard let phase = ProcessInfo.processInfo.environment["AIRSIM_UI_CALL"],
              ["incoming", "active"].contains(phase) else { return nil }
        return CallRecord(id: "layout-preview", index: 0, direction: "incoming", state: phase,
            number: ProcessInfo.processInfo.environment["AIRSIM_UI_REGION_NUMBER"] ?? (ProcessInfo.processInfo.environment["AIRSIM_UI_REGION"] == "1" ? "+86 138 0013 8000" : "+86 138 0000 0000"),
            startedAt: previewStartedAt, updatedAt: previewStartedAt, endedAt: nil, missed: false,
            slotIndex: ProcessInfo.processInfo.environment["AIRSIM_UI_REGION"] == "1" ? 1 : nil)
    }

    static func fromLaunchEnvironment() -> Self? {
        // A plain xcodebuild test launches the unit-test host without UI launch
        // variables. Keep its real polling, Watch and discovery tasks dormant
        // while each test drives its own model (including real Bonjour tests).
        let isUnitTestHost = NSClassFromString("XCTestCase") != nil
        guard isUnitTestHost || ProcessInfo.processInfo.environment["AIRSIM_UI_FIXTURE"] == "sms-navigation" else { return nil }
        var arguments = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
        let previewDevice = !isUnitTestHost && ProcessInfo.processInfo.environment["AIRSIM_UI_DEVICE_PREVIEW"] == "1"
        // The unit-test host also uses this inert root view. Its routing tests
        // must be able to write preferences; reserve UI overrides for UI runners.
        if !isUnitTestHost {
            arguments[ConnectionModePreference.key] = (previewDevice ? AirSIMConnectionMode.cloud : .bluetooth).rawValue
            arguments[CloudSignalingPreference.key] = false
            if previewDevice {
                arguments[AndroidAgentBindingPreference.key] = "preview-device"
                arguments["airsim.sim-account.preview-device"] = "example-b"
            }
        }
        if ProcessInfo.processInfo.environment["AIRSIM_UI_SMS_SIM"] == "1" {
            let agentID = "sms-sim-fixture"
            arguments[AndroidAgentBindingPreference.key] = agentID
            let slots = try! JSONDecoder().decode([AndroidSIMSlot].self, from: Data("""
            [{"id":"fixture-1","label":"SIM 1","slot_index":0},
             {"id":"fixture-2","label":"SIM 2","slot_index":1,"is_default_sms":true}]
            """.utf8))
            SMSSIMPreference.forget(agentID: agentID)
            SMSSIMPreference.remember(agentID: agentID, slots: slots)
        }
        UserDefaults.standard.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
        let defaults = UserDefaults(suiteName: "AirSIM.UITest.\(UUID().uuidString)")!
        defaults.set(true, forKey: "airsim.first-connection-complete")
        let restoreSettings = ProcessInfo.processInfo.environment["AIRSIM_UI_RESTORE_SETTINGS"] == "1"
        defaults.set((restoreSettings ? PhoneTab.settings : .messages).rawValue, forKey: "airsim.selected-tab")
        if restoreSettings { defaults.set(PhoneTab.messages.rawValue, forKey: "airsim.settings.return-tab") }
        let history = LocalHistoryStore(directoryURL: FileManager.default.temporaryDirectory
            .appendingPathComponent("AirSIM-UI-\(UUID().uuidString)", isDirectory: true))
        let content = ProcessInfo.processInfo.environment["AIRSIM_UI_CODE_SMS"] == "1"
            ? "【AirSIM测试】验证码：123456，5分钟内有效。请勿泄露。" : "test message"
        if ProcessInfo.processInfo.environment["AIRSIM_STORE_SCREENSHOTS"] != "1" {
            history.saveMessages([SMSMessage(sender: "sms-navigation-fixture", content: content,
                code: nil, timestamp: Date(timeIntervalSince1970: 1_790_000_000), deliveryID: "navigation-fixture")])
        }
        if ProcessInfo.processInfo.environment["AIRSIM_UI_DUAL_SMS"] == "1" {
            PairedAndroidDeviceStore.remember(.init(id: "sms-sim-fixture", deviceName: "Redmi",
                agentKind: "standalone", customName: "工作手机"), defaults: defaults)
            let samples = (1...2).map { (index: Int) in
                SMSMessage(sender: "10086", content: "line-\(index)-only", code: nil,
                           timestamp: Date(timeIntervalSince1970: 1_790_000_000),
                           deliveryID: "line-\(index)", sourceAgentID: "sms-sim-fixture",
                           simSlot: "SIM \(index)", simSubID: index, simNumber: "202555010\(index)",
                           simCarrier: "示例运营商")
            }
            history.saveMessages(samples)
        }
        if ProcessInfo.processInfo.environment["AIRSIM_UI_MESSAGES_DESIGN"] == "1" {
            let samples = [
                "【天气提醒】未来三天可能出现强降雨，请留意当地天气预警，出行注意安全。如需了解更多信息，请访问 https://example.com/weather 。",
                "【账单提醒】本月账单已生成。套餐、通话及短信明细可通过服务页面查询。客服电话 10010。",
                "【安全提示】请保护个人信息，不向陌生人提供短信验证码。遇到可疑链接，请先通过官方渠道核实。",
                "【服务通知】您的业务已办理成功。您可以在服务页面查看办理进度和详细说明，感谢使用。"
            ]
            let edgeSamples = ProcessInfo.processInfo.environment["AIRSIM_UI_SMS_EDGES"] == "1"
                ? (0..<16).map { samples[$0 % samples.count] + samples[($0 + 1) % samples.count] }
                : samples
            history.saveMessages(edgeSamples.enumerated().map { index, text in
                SMSMessage(sender: "10010", content: text, code: nil,
                           timestamp: Date(timeIntervalSince1970: 1_790_000_000 + Double(index) * 86400))
            })
        }
        if ProcessInfo.processInfo.environment["AIRSIM_UI_SEARCH"] == "1" {
            history.saveMessages([
                SMSMessage(sender: "2025550100", content: "pickup-token 123456", code: nil, timestamp: Date(timeIntervalSince1970: 100)),
                SMSMessage(sender: "2025550100", content: "latest-only", code: nil, timestamp: Date(timeIntervalSince1970: 200)),
                SMSMessage(sender: "3035550123", content: "travel-plan", code: nil, timestamp: Date(timeIntervalSince1970: 300))])
        }
        if ProcessInfo.processInfo.environment["AIRSIM_UI_INBOX_EDGES"] == "1" {
            let rows = (0..<24).map { index in
                SMSMessage(sender: "inbox-edge-\(index)", content: "滚动边缘测试 \(index)", code: nil,
                           timestamp: Date(timeIntervalSince1970: 1_780_000_000 - Double(index) * 60))
            }
            history.saveMessages(history.loadMessages() + rows)
        }
        if ProcessInfo.processInfo.environment["AIRSIM_STORE_SCREENSHOTS"] == "1" {
            // Fictional demonstration content. This entire fixture is excluded
            // from device/Release builds and never sends calls or messages.
            let now = Date()
            history.saveMessages([
                SMSMessage(sender: "2025550101", content: "周末一起喝咖啡吗？", code: nil,
                           timestamp: now.addingTimeInterval(-7200), simSlot: "SIM 1"),
                SMSMessage(sender: "2025550101", content: "我们下午三点见。", code: nil,
                           timestamp: now.addingTimeInterval(-3600), simSlot: "SIM 1"),
                SMSMessage(sender: "2025550102", content: "到家后联系我。", code: nil,
                           timestamp: now.addingTimeInterval(-86400), simSlot: "SIM 2"),
                SMSMessage(sender: "2025550103", content: "明天的会议改到上午十点，记得查看日历。", code: nil,
                           timestamp: now.addingTimeInterval(-172800), simSlot: "SIM 1")
            ])
        }
        let contactCache = ContactCacheStore(fileURL: FileManager.default.temporaryDirectory
            .appendingPathComponent("AirSIM-UI-contacts-\(UUID().uuidString).json"))
        if previewDevice {
            PairedAndroidDeviceStore.remember(.init(id: "preview-device", deviceName: "Xiaomi 14",
                agentKind: "standalone", customName: "工作手机"), defaults: defaults)
            PairedAndroidDeviceStore.remember(.init(id: "second-device", deviceName: "Samsung Galaxy",
                agentKind: "standalone"), defaults: defaults)
        }
        let model = AppModel(contactStore: ContactStore(fetcher: NavigationContactFetcher(), cache: contactCache),
                             historyStore: history, pairedDeviceDefaults: defaults)
        if previewDevice {
            let time = Int(Date().timeIntervalSince1970 * 1000)
            let status = Data("""
            {"cloud_online":true,"active_agent_id":"preview-device",
             "agents":[{"agent_id":"preview-device","agent_kind":"standalone","device_name":"Xiaomi 14",
               "manufacturer":"Xiaomi","model":"14","cloud_online":true,
               "battery":{"percent":82,"charging":false,"observed_at_ms":\(time)},
               "sim_slots":[
                {"id":"example-a","slot_index":0,"label":"SIM 1 · 中国移动","number":"2025550101",
                 "carrier_name":"中国移动","signal":{"level":3,"observed_at_ms":\(time)}},
                {"id":"example-b","slot_index":1,"label":"SIM 2 · 中国电信","number":"2025550102",
                 "carrier_name":"中国电信","signal":{"level":4,"observed_at_ms":\(time)}}
               ]}]}
            """.utf8)
            model.acceptCloudDiagnosticStatus(try! JSONDecoder().decode(CloudAgentStatus.self, from: status))
        }
        model.messages = history.loadMessages()
        if ProcessInfo.processInfo.environment["AIRSIM_UI_SMS_NOTIFICATION"] == "1" {
            IncomingSMSPresentationRequest.markPending(sender: "sms-navigation-fixture")
        }
        if ProcessInfo.processInfo.environment["AIRSIM_UI_RECENTS"] == "1" {
            let now = Date()
            var calls = [CallRecord(id: "recent-a", index: 0, direction: "incoming", state: "ended", number: "13800138000", startedAt: now, updatedAt: now, endedAt: now, missed: true),
                CallRecord(id: "recent-b", index: 0, direction: "outgoing", state: "ended", number: "+86 138 0013 8000", startedAt: now.addingTimeInterval(-600), updatedAt: now, endedAt: now, missed: false)]
            if ProcessInfo.processInfo.environment["AIRSIM_UI_RECENTS_LONG_REGION"] == "1" {
                calls.append(CallRecord(id: "recent-long", index: 0, direction: "incoming", state: "ended",
                    number: "18844737195", startedAt: now.addingTimeInterval(-300), updatedAt: now,
                    endedAt: now, missed: false))
            }
            history.saveCallHistory(calls); model.callHistory = calls
        }
        let updates = AppUpdateController(defaults: defaults, fetch: { [] },
            fetchAndroid: { throw URLError(.notConnectedToInternet) })
        if ProcessInfo.processInfo.environment["AIRSIM_UI_WHATS_NEW"] != "1" {
            updates.acknowledgeNotes()
        }
        return Self(model: model, updates: updates, defaults: defaults)
    }
}

private struct NavigationContactFetcher: ContactFetching {
    func authorizationState() -> ContactAuthorizationState { .authorized }
    func requestAccess() async throws -> Bool { true }
    func fetchAll() throws -> [ContactStore.Contact] {
        if ProcessInfo.processInfo.environment["AIRSIM_STORE_SCREENSHOTS"] == "1" {
            return [
                .init(id: "store-alex", name: "Alex", phones: ["2025550101"], emails: [], photoData: nil),
                .init(id: "store-sam", name: "Sam", phones: ["2025550102"], emails: [], photoData: nil),
                .init(id: "store-taylor", name: "Taylor", phones: ["2025550103"], emails: [], photoData: nil)
            ]
        }
        return [.init(id: "navigation-contact", name: "Navigation Alice", phones: ["2025550100"], emails: [], photoData: nil)]
    }
}
#endif
