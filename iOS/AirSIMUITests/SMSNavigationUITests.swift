import XCTest

private extension XCUIApplication {
    // The detail header includes the sender too. A live XCUI query must
    // continue to refer to the inbox row after its unread badge disappears.
    @MainActor var fixtureConversationRow: XCUIElement {
        buttons.matching(NSPredicate(format: "label CONTAINS %@ AND identifier != %@",
                                     "sms-navigation-fixture", "sms.conversationInfo")).firstMatch
    }

    @MainActor var systemBackButton: XCUIElement {
        let sideButton = buttons["BackButton"]
        return sideButton.exists ? sideButton : navigationBars.firstMatch.buttons.firstMatch
    }

    @MainActor func launchInbox() {
        launch()
        #if targetEnvironment(simulator)
        // An install can foreground the welcome screen instead of the test
        // inbox. A tab under the cover can still exist in the accessibility tree.
        // Relaunch only this fixture, without accepting the real welcome.
        let compose = buttons["sms-compose"]
        if !compose.waitForExistence(timeout: 5) && buttons["onboarding.continue"].exists {
            terminate()
            launch()
        }
        XCTAssertTrue(compose.waitForExistence(timeout: 15), "real toolbar must expose its compose action")
        #endif
    }

    @MainActor func launchInboxAndTapTab(_ title: String) {
        launchInbox()
        let tab = buttons[title]
        XCTAssertTrue(tab.waitForExistence(timeout: 15))
        XCTAssertTrue(tab.isHittable, title)
        tab.tap()
    }
}

final class SMSNavigationUITests: XCTestCase {
    /// Opt-in device check. Only the two group controls are tapped, and the
    /// test leaves the same group selected without opening calls or threads.
    @MainActor func testLiveSettingsTabExchangeOnPhone() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["AIRSIM_LIVE_TAB_EXCHANGE"] == "1")
        continueAfterFailure = false
        let app = XCUIApplication()
        app.activate()
        let home = app.buttons["首页"]
        let settings = app.buttons["设置"]
        let initiallyInSettings = home.exists && home.isHittable
        let first = initiallyInSettings ? home : settings
        let second = initiallyInSettings ? settings : home
        try XCTSkipUnless(first.waitForExistence(timeout: 5) && first.isHittable)
        let device = XCUIDevice.shared
        let original = device.orientation
        let rotate = ProcessInfo.processInfo.environment["AIRSIM_LIVE_TAB_ROTATE"] == "1"
        defer { if rotate { device.orientation = original } }
        for round in 0..<2 {
            if rotate { device.orientation = round == 0 ? .portrait : .landscapeRight }
            XCTAssertTrue(first.isHittable)
            let startingFrame = first.frame
            first.tap()
            XCTAssertTrue(second.waitForExistence(timeout: 5))
            XCTAssertTrue(second.isHittable)
            XCTAssertFalse(first.exists && first.isHittable)
            let end = second.frame
            let dx = end.midX - startingFrame.midX
            let dy = end.midY - startingFrame.midY
            let vertical = abs(dy) > abs(dx)
            if rotate { XCTAssertEqual(vertical, round == 1) }
            XCTAssertEqual(vertical ? dx : dy, 0, accuracy: 2)
            let travel = vertical ? dy : dx
            XCTAssertGreaterThan(initiallyInSettings ? travel : -travel, 0)
            second.tap()
            XCTAssertTrue(first.waitForExistence(timeout: 5))
            XCTAssertTrue(first.isHittable)
            XCTAssertEqual(first.frame.midX, startingFrame.midX, accuracy: 1)
            XCTAssertEqual(first.frame.midY, startingFrame.midY, accuracy: 1)
        }
    }

    /// Opt-in on the test phone. No fixture data and no writes to the live wake switch.
    @MainActor func testLiveRelayStatusPreviewOnPhone() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["AIRSIM_LIVE_RELAY_PREVIEW"] == "1")
        continueAfterFailure = false
        let app = XCUIApplication()
        app.activate()
        func control(_ id: String) -> XCUIElement {
            app.descendants(matching: .any).matching(identifier: id).firstMatch
        }
        let menu = control("relay.path.scenario")
        if !menu.exists {
            let settings = app.buttons["设置"].firstMatch
            if settings.waitForExistence(timeout: 2), settings.isHittable { settings.tap() }
            let link = app.buttons["settings.link.relay"].firstMatch
            if !link.waitForExistence(timeout: 2) {
                let devices = app.buttons["设备"].firstMatch
                try XCTSkipUnless(devices.exists && devices.isHittable)
                devices.tap()
            }
            try XCTSkipUnless(link.waitForExistence(timeout: 4) && link.isHittable)
            link.tap()
        }
        XCTAssertTrue(menu.waitForExistence(timeout: 6))
        try XCTSkipUnless(menu.label.contains("实时状态"))
        let real = app.switches["relay.private.wake"].firstMatch
        try XCTSkipUnless(real.waitForExistence(timeout: 3))
        let before = try XCTUnwrap(real.value as? String)
        let relay = control("relay.path.relay")
        let agent = control("relay.path.agent")
        let phone = control("relay.path.phone")
        let wake = control("relay.path.wake")
        for node in [relay, agent, phone, wake] {
            XCTAssertTrue(node.waitForExistence(timeout: 4))
            XCTAssertGreaterThanOrEqual(node.frame.height, 44)
        }
        let probeDone = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "NOT label CONTAINS %@ AND NOT label CONTAINS %@", "检查中", "待检查"),
            object: relay)
        XCTAssertEqual(XCTWaiter.wait(for: [probeDone], timeout: 9), .completed)
        // The interactive poll, device query and APNs grant are independent.
        // Resuming from the runner may still be connecting when the query returns.
        func recordPath(_ stage: String) {
            let phoneState = ["前台在线", "连接中", "重连中", "待补收", "等待连接", "已暂停"]
                .first { phone.label.contains($0) } ?? "未确认"
            let wakeState = ["已授权", "待确认", "不可用", "已关闭", "待续期", "待撤销", "已暂停", "未配置"]
                .first { wake.label.contains($0) } ?? "未确认"
            let agentState = ["心跳正常", "心跳超时", "待配对", "检查中", "未检查", "待同步"]
                .first { agent.label.contains($0) } ?? "未确认"
            print("relay_status \(stage) heartbeat=\(agentState) reachable=\(relay.label.contains("可达")) foreground=\(phoneState) wake=\(wakeState)")
        }
        recordPath("initial")
        let requireConnection = ProcessInfo.processInfo.environment["AIRSIM_RELAY_REQUIRE_ONLINE"] == "1"
        let requireHeartbeat = ProcessInfo.processInfo.environment["AIRSIM_RELAY_REQUIRE_HEARTBEAT"] == "1"
        if requireConnection || requireHeartbeat {
            let settled = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                relay.label.contains("可达") && phone.label.contains("前台在线")
                    && (before != "1" || wake.label.contains("已授权"))
                    && (!requireHeartbeat || agent.label.contains("心跳正常"))
            }, object: nil)
            // A new Agent receipt can land during the monitor's 30 s refresh interval.
            let outcome = XCTWaiter.wait(for: [settled], timeout: requireHeartbeat ? 43 : 26)
            recordPath("settled")
            XCTAssertEqual(outcome, .completed)
        }
        menu.tap()
        let idle = app.buttons["安卓无心跳"].firstMatch
        XCTAssertTrue(idle.waitForExistence(timeout: 4))
        idle.tap()
        XCTAssertTrue(agent.label.contains("心跳超时"))
        XCTAssertTrue(relay.label.contains("可达") && phone.label.contains("前台在线"))
        XCTAssertFalse(real.exists)
        menu.tap()
        let option = app.buttons["唤醒不可用"].firstMatch
        XCTAssertTrue(option.waitForExistence(timeout: 4))
        option.tap()
        let demo = app.switches["relay.path.exampleWake"].firstMatch
        XCTAssertTrue(demo.waitForExistence(timeout: 4))
        XCTAssertFalse(real.exists)
        XCTAssertTrue(phone.label.contains("前台在线"))
        XCTAssertTrue(wake.label.contains("不可用"))
        demo.tap()
        XCTAssertTrue(wake.label.contains("已关闭"))
        control("relay.path.refresh").tap()
        XCTAssertTrue(real.waitForExistence(timeout: 4))
        XCTAssertFalse(demo.exists)
        XCTAssertEqual(real.value as? String, before)
        XCTAssertTrue(menu.label.contains("实时状态"))
    }

    /// Inspect the current device without switching phones or capturing numbers.
    @MainActor func testLiveDeviceBrandOnPhone() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["AIRSIM_LIVE_BRAND"] == "1")
        continueAfterFailure = false
        let app = XCUIApplication()
        app.activate()
        func tapTab(_ title: String) throws {
            let tab = app.buttons[title]
            try XCTSkipUnless(tab.waitForExistence(timeout: 5) && tab.isHittable)
            tab.tap()
        }
        func capture(_ name: String, _ frame: CGRect) throws {
            let shot = XCUIScreen.main.screenshot().image
            let rect = frame.applying(.init(scaleX: shot.scale, y: shot.scale))
            let bitmap = try XCTUnwrap(shot.cgImage?.cropping(to: rect))
            let item = XCTAttachment(image: UIImage(cgImage: bitmap))
            item.name = name
            item.lifetime = .keepAlways
            add(item)
        }
        try tapTab("设置")
        let device = app.buttons["settings.primaryDevice"]
        if device.waitForExistence(timeout: 3), device.isHittable {
            try capture("01-settings-brand", CGRect(x: device.frame.minX, y: device.frame.midY - 28,
                                                     width: 72, height: 56))
        }
        try tapTab("首页")
        try tapTab("拨号")
        try capture("02-dial-brand", CGRect(x: 0, y: 60, width: 68, height: app.frame.height * 0.40))
        try capture("03-island", CGRect(x: app.frame.midX - 95, y: 8, width: 190, height: 48))
        try capture("04-backdrop", CGRect(x: 0, y: app.frame.maxY * 0.55, width: 10, height: app.frame.height * 0.30))
        // Only the compact island is relevant once AirSIM leaves the foreground.
        let island = CGRect(x: app.frame.midX - 100, y: 8, width: 200, height: 48)
        XCUIDevice.shared.press(.home)
        defer { app.activate() }
        try await Task.sleep(nanoseconds: 1_200_000_000)
        try capture("05-home-island", island)
    }

    /// Explicitly opt in on a paired phone. No simulator fixtures, no history writes.
    @MainActor func testLiveInboxToolbarsOnPhone() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["AIRSIM_LIVE_TOOLBARS"] == "1")
        continueAfterFailure = false
        let app = XCUIApplication()
        app.activate()
        func snapshot(_ name: String) {
            let screen = XCUIScreen.main.screenshot().image
            guard let bitmap = screen.cgImage else { return }
            let size = CGFloat(bitmap.width)
            let height = CGFloat(bitmap.height)
            for (position, y, h) in [("top", 52.0, 72.0), ("bottom", screen.size.height - 115, 110.0)] {
                let rect = CGRect(x: 0, y: y * screen.scale, width: size, height: h * screen.scale)
                guard rect.maxY <= height, let bar = bitmap.cropping(to: rect) else { continue }
                let shot = XCTAttachment(image: UIImage(cgImage: bar))
                shot.name = "\(name)-\(position)"
                shot.lifetime = .keepAlways
                add(shot)
            }
        }
        func tap(_ id: String) throws {
            let button = app.buttons[id]
            guard button.waitForExistence(timeout: 4), button.isHittable else {
                snapshot("missing-\(id)")
                throw XCTSkip("Unavailable control: \(id)")
            }
            button.tap()
        }
        try tap("最近")
        snapshot("01-recent")
        try tap("短信")
        snapshot("02-messages")
        try tap("最近")
        snapshot("03-back")
        try tap("recents.select")
        snapshot("04-calls-empty")
        let row = app.buttons.matching(identifier: "recents.selectionRow").firstMatch
        if row.exists, row.isHittable {
            row.tap()
            snapshot("05-calls-selected")
        }
        try tap("recents.cancelSelection")
        try tap("短信")
        try tap("sms-list-actions")
        try tap("选择会话")
        snapshot("06-sms-empty")
        try tap("sms.cancelSelection")
        try tap("设置")
        let first = app.buttons["settings.link.mode"]
        let last = app.buttons["settings.link.status"]
        if first.waitForExistence(timeout: 4), last.exists, first.isHittable, last.isHittable {
            let frame = first.frame.union(last.frame)
            let shot = XCUIScreen.main.screenshot().image
            let pixels = frame.applying(.init(scaleX: shot.scale, y: shot.scale))
            if let crop = shot.cgImage?.cropping(to: pixels) {
                let item = XCTAttachment(image: UIImage(cgImage: crop))
                item.name = "08-settings-rows"
                item.lifetime = .keepAlways
                add(item)
            }
        }
        try tap("首页")
        try tap("最近")
        snapshot("07-done")
    }

    @MainActor func testDualSIMInboxOpensOnlyOneReceivingLine() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launchEnvironment["AIRSIM_UI_FIXTURE"] = "sms-navigation"
        app.launchEnvironment["AIRSIM_UI_DUAL_SMS"] = "1"
        app.launch()
        defer { app.terminate() }
        let first = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "line-1-only")).firstMatch
        let second = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "line-2-only")).firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 10))
        XCTAssertTrue(second.exists)
        XCTAssertTrue(second.label.contains("工作手机"))
        XCTAssertTrue(first.label.contains("SIM 1") && first.label.contains("2025550101"))
        XCTAssertTrue(second.label.contains("SIM 2") && second.label.contains("2025550102"))
        second.tap()
        let secondBody = app.textViews.matching(NSPredicate(format: "value CONTAINS %@ OR label CONTAINS %@",
                                                           "line-2-only", "line-2-only")).firstMatch
        XCTAssertTrue(secondBody.waitForExistence(timeout: 5))
        XCTAssertFalse(app.textViews.matching(NSPredicate(format: "value CONTAINS %@ OR label CONTAINS %@",
                                                         "line-1-only", "line-1-only")).firstMatch.exists)
    }

    @MainActor private func openPreferences(in app: XCUIApplication) {
        if UIDevice.current.userInterfaceIdiom == .phone {
            XCTAssertTrue(app.buttons["外观"].waitForExistence(timeout: 5))
            app.buttons["外观"].tap()
        }
        let row = app.buttons["settings.link.preferences"]
        let form = app.collectionViews.firstMatch
        for _ in 0..<8 {
            if row.exists && row.isHittable {
                row.tap()
                return
            }
            let scroller = form.exists ? form : app
            scroller.coordinate(withNormalizedOffset: CGVector(dx: 0.45, dy: 0.72))
                .press(forDuration: 0.1, thenDragTo: scroller.coordinate(withNormalizedOffset: CGVector(dx: 0.45, dy: 0.35)))
        }
        XCTFail("Settings preferences must remain reachable")
    }

    @MainActor func testCallRecordingsOpenFromRecents() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launchEnvironment["AIRSIM_UI_FIXTURE"] = "sms-navigation"
        app.launchEnvironment["AIRSIM_UI_RECENTS"] = "1"
        app.launch()
        defer { app.terminate() }
        XCTAssertTrue(app.buttons["最近"].waitForExistence(timeout: 10))
        app.buttons["最近"].tap()
        let recordings = app.buttons["recents.recordings"]
        XCTAssertTrue(recordings.waitForExistence(timeout: 5))
        recordings.tap()
        XCTAssertTrue(app.navigationBars["通话录音"].waitForExistence(timeout: 5))
    }

    @MainActor func testGroupedRecentsDetailsAndSettingsReturn() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launchEnvironment["AIRSIM_UI_FIXTURE"] = "sms-navigation"
        app.launchEnvironment["AIRSIM_UI_RECENTS"] = "1"
        app.launch()
        defer { app.terminate() }
        XCTAssertTrue(app.buttons["最近"].waitForExistence(timeout: 10))
        app.buttons["最近"].tap()
        let group = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "2 次通话")).firstMatch
        XCTAssertTrue(group.waitForExistence(timeout: 5)); group.tap()
        XCTAssertTrue(app.navigationBars["通话详情"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["未接来电"].exists)
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "173-recents-timeline"; shot.lifetime = .keepAlways; add(shot)
        app.buttons["设置"].tap()
        openPreferences(in: app)
        XCTAssertTrue(app.navigationBars["外观与偏好"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "主题")).firstMatch.waitForExistence(timeout: 5))
        let settingsShot = XCTAttachment(screenshot: app.screenshot()); settingsShot.name = "173-theme-settings"; settingsShot.lifetime = .keepAlways; add(settingsShot)
    }

    @MainActor func testVerificationCodeHighlightWithoutBackendCode() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launchEnvironment["AIRSIM_UI_FIXTURE"] = "sms-navigation"
        app.launchEnvironment["AIRSIM_UI_CODE_SMS"] = "1"
        app.launch()
        defer { app.terminate() }
        let conversation = app.fixtureConversationRow
        XCTAssertTrue(conversation.waitForExistence(timeout: 10))
        conversation.tap()
        let codeBody = app.textViews.matching(NSPredicate(format: "value CONTAINS %@ OR label CONTAINS %@", "123456", "123456")).firstMatch
        XCTAssertTrue(codeBody.waitForExistence(timeout: 5))
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "177-verification-code-highlight"; shot.lifetime = .keepAlways; add(shot)
        XCTAssertEqual(app.state, .runningForeground)
    }

    @MainActor func testCodeLongPressMenuAndMissingRegion() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launchEnvironment["AIRSIM_UI_FIXTURE"] = "sms-navigation"
        app.launchEnvironment["AIRSIM_UI_CODE_SMS"] = "1"
        app.launch()
        app.fixtureConversationRow.tap()
        let body = app.textViews.matching(NSPredicate(format: "value CONTAINS %@ OR label CONTAINS %@", "123456", "123456")).firstMatch
        XCTAssertTrue(body.waitForExistence(timeout: 5))
        body.press(forDuration: 1.2)
        XCTAssertTrue(app.buttons["复制验证码"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["选择文本"].exists)
        XCTAssertTrue(app.buttons["更多…"].exists)
        app.buttons["复制验证码"].firstMatch.tap()
        app.terminate()
        app.launchEnvironment["AIRSIM_UI_CALL"] = "incoming"
        app.launchEnvironment["AIRSIM_UI_REGION_NUMBER"] = "17800159951"
        app.launch()
        XCTAssertTrue(app.staticTexts["北京市"].waitForExistence(timeout: 10))
        app.terminate()
    }

    @MainActor private func openSelectableRecents(appearance: String? = nil) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        if let appearance { app.launchArguments += ["-airsim.appearance", appearance] }
        app.launchEnvironment["AIRSIM_UI_FIXTURE"] = "sms-navigation"
        app.launchEnvironment["AIRSIM_UI_RECENTS"] = "1"
        app.launchEnvironment["AIRSIM_UI_RECENTS_LONG_REGION"] = "1"
        app.launchInboxAndTapTab("最近")
        XCTAssertTrue(app.buttons["recents.select"].waitForExistence(timeout: 5))
        return app
    }

    @MainActor func testRecentsCheckmarkSelectsReadGroupsWithoutOpeningDetails() {
        let app = openSelectableRecents()
        defer { app.terminate() }
        let envelope = app.buttons["recents.markAllSeen"]
        XCTAssertEqual(envelope.label, "将全部未接来电标为已读")
        envelope.tap()
        assertReadFeedback("已将 1 通未接来电标为已读", in: app)
        XCTAssertEqual(envelope.label, "没有未读的未接来电")
        envelope.tap()
        assertReadFeedback("没有未读的未接来电", in: app)
        app.buttons["recents.select"].tap()
        let rows = app.buttons.matching(identifier: "recents.selectionRow")
        let first = rows.element(boundBy: 0)
        XCTAssertTrue(first.waitForExistence(timeout: 4))
        XCTAssertEqual(rows.count, 2)
        let delete = app.buttons["recents.deleteSelection"]
        XCTAssertFalse(delete.isEnabled)
        first.tap()
        XCTAssertTrue(first.isSelected)
        XCTAssertEqual(app.staticTexts["recents.selectionCount"].label, "已选 2 条")
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "Recent selection"; shot.lifetime = .keepAlways; add(shot)
        XCTAssertFalse(app.navigationBars["通话详情"].exists)
        first.tap()
        XCTAssertFalse(first.isSelected)
        XCTAssertFalse(delete.isEnabled)
        app.buttons["recents.selectAll"].tap()
        XCTAssertEqual(app.staticTexts["recents.selectionCount"].label, "已选 3 条")
        XCTAssertTrue(rows.element(boundBy: 1).isSelected)
        app.buttons["recents.selectAll"].tap()
        XCTAssertFalse(delete.isEnabled)
        app.buttons["recents.cancelSelection"].tap()
        XCTAssertTrue(app.buttons["recents.select"].waitForExistence(timeout: 4))
        XCTAssertFalse(first.exists)
    }

    @MainActor func testReadSelectedMissedCallsKeepsHistoryAndTabState() {
        let app = openSelectableRecents()
        defer { app.terminate() }
        for id in ["recents.recordings", "recents.markAllSeen", "recents.select"] {
            assertRoundAction(app.buttons[id])
        }
        app.segmentedControls.buttons["未接来电"].tap()
        app.buttons["recents.select"].tap()
        let row = app.buttons.matching(identifier: "recents.selectionRow").firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 4))
        row.tap()
        app.buttons["recents.markSelectionSeen"].tap()
        XCTAssertTrue(app.buttons["recents.select"].waitForExistence(timeout: 4))
        XCTAssertEqual(app.buttons["recents.markAllSeen"].label, "没有未读的未接来电")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "1 次通话")).firstMatch.exists)
        app.buttons["短信"].tap()
        for id in ["sms-list-actions", "sms-compose"] { assertRoundAction(app.buttons[id]) }
        app.buttons["最近"].tap()
        XCTAssertTrue(app.buttons["recents.markAllSeen"].waitForExistence(timeout: 4))
        XCTAssertEqual(app.buttons["recents.markAllSeen"].label, "没有未读的未接来电")
        XCTAssertTrue(app.segmentedControls.buttons["未接来电"].isSelected)
    }

    #if targetEnvironment(simulator)
    @MainActor func testColdLaunchRestoresSettingsAndValidReturnTab() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone)
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN", "-airsim.language", "zh"]
        app.launchEnvironment["AIRSIM_UI_FIXTURE"] = "sms-navigation"
        app.launchEnvironment["AIRSIM_UI_RESTORE_SETTINGS"] = "1"
        app.launch()
        defer { app.terminate() }
        XCTAssertTrue(app.buttons["首页"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["设备"].isHittable)
        XCTAssertFalse(app.buttons["设置"].exists)
        app.buttons["首页"].tap()
        XCTAssertTrue(app.buttons["sms-compose"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["设置"].isHittable)
    }

    @MainActor func testRepeatedSettingsExchangeReturnsToInbox() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone)
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN", "-airsim.language", "zh"]
        app.launchEnvironment["AIRSIM_UI_FIXTURE"] = "sms-navigation"
        app.launchInbox()
        defer { app.terminate() }

        // The native buttons on Duo's cover sit outside XCUIElementTypeTabBar.
        let main = ["拨号", "最近", "短信", "联系人", "设置"]
        let sections = ["首页", "设备", "通信", "外观", "支持"]
        func checkGroup(_ visible: [String], hiding hidden: [String]) {
            for name in visible {
                XCTAssertEqual(app.buttons.matching(identifier: name).count, 1, name)
                XCTAssertTrue(app.buttons[name].isHittable, name)
            }
            let inactive = app.buttons.matching(NSPredicate(format: "label IN %@", hidden))
            XCTAssertEqual(inactive.count, 0, "Previous tab group must leave the accessibility tree")
        }

        for _ in 0..<2 {
            app.buttons["设置"].tap()
            XCTAssertTrue(app.buttons["settings.link.connections"].waitForExistence(timeout: 5))
            checkGroup(sections, hiding: main)
            app.buttons["首页"].tap()
            XCTAssertTrue(app.buttons["sms-compose"].waitForExistence(timeout: 5))
            checkGroup(main, hiding: sections)
        }
    }

    @MainActor func testCommunicationTabBarAndSeparateSettings() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone)
        XCUIDevice.shared.orientation = .portrait
        for appearance in ["light", "dark"] {
            let app = openSelectableRecents(appearance: appearance)
            defer { app.terminate() }
            func checkBar(_ names: [String]) {
                let items = names.map { app.buttons[$0] }
                let frames = items.map(\.frame)
                let vertical = abs(frames.last!.midY - frames[0].midY) > abs(frames.last!.midX - frames[0].midX)
                for (index, item) in items.enumerated() {
                    XCTAssertTrue(item.isHittable, names[index])
                    XCTAssertGreaterThanOrEqual(frames[index].width, 44, names[index])
                    XCTAssertGreaterThanOrEqual(frames[index].height, 44, names[index])
                    XCTAssertEqual(vertical ? frames[index].midX : frames[index].midY,
                                   vertical ? frames[0].midX : frames[0].midY, accuracy: 3)
                    if index > 0 {
                        XCTAssertGreaterThan(vertical ? frames[index].midY : frames[index].midX,
                                             vertical ? frames[index - 1].midY : frames[index - 1].midX)
                    }
                }
            }
            func capture(_ state: String) throws {
                let screenshot = XCUIScreen.main.screenshot().image
                let items = (state == "recents" || state == "messages")
                    ? ["拨号", "最近", "短信", "联系人", "设置"] : ["首页", "设备", "通信", "外观", "支持"]
                let rect = items.reduce(CGRect.null) { $0.union(app.buttons[$1].frame) }
                    .insetBy(dx: -8, dy: -8).intersection(CGRect(origin: .zero, size: screenshot.size))
                let pixels = rect.applying(.init(scaleX: screenshot.scale, y: screenshot.scale))
                let crop = try XCTUnwrap(screenshot.cgImage?.cropping(to: pixels))
                let attachment = XCTAttachment(image: UIImage(cgImage: crop))
                attachment.name = "tabs-\(appearance)-\(state)"
                attachment.lifetime = .keepAlways
                add(attachment)
            }
            checkBar(["拨号", "最近", "短信", "联系人", "设置"])
            try capture("recents")
            app.buttons["设置"].tap()
            XCTAssertTrue(app.buttons["settings.link.connections"].waitForExistence(timeout: 5))
            checkBar(["首页", "设备", "通信", "外观", "支持"])
            try capture("settings")
            XCTAssertFalse(app.buttons["短信"].isHittable)
            for (label, entry) in [("通信", "calls"), ("外观", "preferences"), ("支持", "help")] {
                app.buttons[label].tap()
                XCTAssertTrue(app.buttons["settings.link.\(entry)"].waitForExistence(timeout: 5))
                try capture(entry)
            }
            app.buttons["首页"].tap()
            XCTAssertTrue(app.buttons["recents.select"].waitForExistence(timeout: 5))
            app.buttons["短信"].tap()
            XCTAssertTrue(app.buttons["sms-compose"].waitForExistence(timeout: 5))
            try capture("messages")
        }
    }

    @MainActor func testSettingsPreservesSectionNavigationAndReturnsToInbox() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone)
        let app = openSelectableRecents()
        defer { app.terminate() }
        app.buttons["短信"].tap()
        XCTAssertTrue(app.buttons["sms-compose"].waitForExistence(timeout: 5))
        app.buttons["设置"].tap()
        app.buttons["settings.link.mode"].tap()
        XCTAssertTrue(app.navigationBars["通话连接方式"].waitForExistence(timeout: 5))
        app.buttons["通信"].tap()
        app.buttons["settings.link.calls"].tap()
        XCTAssertTrue(app.navigationBars["来电与短信"].waitForExistence(timeout: 5))
        app.buttons["设备"].tap()
        XCTAssertTrue(app.navigationBars["通话连接方式"].waitForExistence(timeout: 5))
        app.buttons["通信"].tap()
        XCTAssertTrue(app.navigationBars["来电与短信"].waitForExistence(timeout: 5))
        app.buttons["首页"].tap()
        XCTAssertTrue(app.buttons["sms-compose"].waitForExistence(timeout: 5))
        app.buttons["设置"].tap()
        XCTAssertTrue(app.buttons["首页"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.navigationBars["来电与短信"].waitForExistence(timeout: 5))
        app.buttons["外观"].tap()
        XCTAssertTrue(app.buttons["settings.link.widgets"].waitForExistence(timeout: 5))
        app.buttons["首页"].tap()
        XCTAssertTrue(app.buttons["sms-compose"].waitForExistence(timeout: 5))
    }

    @MainActor func testInboxToolbarSurfacesFollowAppearance() throws {
        for appearance in ["light", "dark"] {
            let app = openSelectableRecents(appearance: appearance)
            defer { app.terminate() }
            func check(_ page: String, _ identifiers: [String]) throws {
                let buttons = identifiers.map { app.buttons[$0] }
                for button in buttons { assertRoundAction(button) }
                let shot = XCUIScreen.main.screenshot()
                let attachment = XCTAttachment(screenshot: shot)
                attachment.name = "inbox-\(appearance)-\(page)"
                attachment.lifetime = .keepAlways
                add(attachment)
                let image = shot.image
                let bitmap = try XCTUnwrap(image.cgImage)
                for button in buttons {
                    // Sample inside the glass, excluding the rim, shadow and page background.
                    let rect = button.frame.insetBy(dx: 8, dy: 8)
                        .applying(.init(scaleX: image.scale, y: image.scale))
                    let center = try XCTUnwrap(bitmap.cropping(to: rect))
                    let gray = try XCTUnwrap(CGContext(data: nil, width: 32, height: 32,
                        bitsPerComponent: 8, bytesPerRow: 32, space: CGColorSpaceCreateDeviceGray(),
                        bitmapInfo: CGImageAlphaInfo.none.rawValue))
                    gray.draw(center, in: CGRect(x: 0, y: 0, width: 32, height: 32))
                    let pixels = try withExtendedLifetime(gray) {
                        let data = try XCTUnwrap(gray.data).assumingMemoryBound(to: UInt8.self)
                        return UnsafeBufferPointer(start: data, count: 1024).sorted()
                    }
                    let light = appearance == "light"
                    XCTAssertTrue(light ? pixels[512] > 175 : pixels[512] < 120, button.identifier)
                    XCTAssertTrue(light ? pixels[10] < 100 : pixels[1013] > 155, button.identifier)
                }
            }
            try check("recents", ["recents.recordings", "recents.markAllSeen", "recents.select"])
            app.buttons["短信"].tap()
            try check("messages", ["sms-list-actions", "sms-compose"])
        }
    }

    @MainActor func testCurrentDevicePreviewKeepsSIMAndOtherControlsIndependent() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launchEnvironment["AIRSIM_UI_FIXTURE"] = "sms-navigation"
        app.launchEnvironment["AIRSIM_UI_DEVICE_PREVIEW"] = "1"
        app.launch()
        defer { app.terminate() }
        XCTAssertTrue(app.buttons["拨号"].waitForExistence(timeout: 12))
        app.buttons["拨号"].tap()

        let current = app.descendants(matching: .any).matching(identifier: "dialpad.currentDevice").firstMatch
        XCTAssertTrue(current.waitForExistence(timeout: 5))
        XCTAssertTrue(current.label.contains("工作手机"))
        let switcher = app.buttons["dialpad.allDevices"]
        XCTAssertTrue(switcher.isHittable)
        let picker = app.buttons["dial-pad-sim-slot"]
        XCTAssertTrue(picker.isHittable)
        let before = current.label
        current.press(forDuration: 0.65)
        let close = app.buttons["deviceInfo.close"]
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["deviceInfo.name"].label, "工作手机")
        let selected = app.descendants(matching: .any).matching(identifier: "deviceInfo.selectedSIM").firstMatch
        XCTAssertTrue(selected.label.contains("SIM 2"))
        XCTAssertTrue(selected.label.contains("2025550102"))
        let first = app.descendants(matching: .any).matching(identifier: "deviceInfo.sim").firstMatch
        XCTAssertTrue(first.label.contains("SIM 1"))
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "Current device details"; shot.lifetime = .keepAlways; add(shot)
        close.tap()
        XCTAssertTrue(switcher.waitForExistence(timeout: 4))
        XCTAssertEqual(current.label, before)
        XCTAssertTrue(picker.isHittable)
        picker.tap()
        XCTAssertTrue(app.buttons["SIM 1 · 中国移动"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.buttons["SIM 2 · 中国电信"].isSelected)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1)).tap()
        XCTAssertEqual(current.label, before)
        switcher.tap()
        XCTAssertTrue(app.navigationBars["已配对 Android Agent"].waitForExistence(timeout: 4))
        app.buttons["完成"].tap()

        app.buttons["设置"].tap()
        let device = app.buttons["settings.primaryDevice"]
        XCTAssertTrue(device.waitForExistence(timeout: 5))
        device.press(forDuration: 0.65)
        XCTAssertTrue(close.waitForExistence(timeout: 4))
        XCTAssertTrue(selected.label.contains("SIM 2"))
        close.tap()
        XCTAssertTrue(device.waitForExistence(timeout: 4))
        XCTAssertFalse(app.textFields["settings.deviceName"].exists)
        device.tap()
        XCTAssertTrue(app.textFields["settings.deviceName"].waitForExistence(timeout: 4))
    }
    #endif

    @MainActor func testInboxToolbarSwitchAndNativeSelectionActions() {
        let app = openSelectableRecents()
        defer { app.terminate() }
        for _ in 0..<2 {
            app.buttons["短信"].tap()
            assertRoundAction(app.buttons["sms-compose"])
            assertRoundAction(app.buttons["sms-list-actions"])
            XCTAssertFalse(app.buttons["recents.markAllSeen"].isHittable)
            app.buttons["最近"].tap()
            for id in ["recents.recordings", "recents.markAllSeen", "recents.select"] {
                assertRoundAction(app.buttons[id])
            }
            let mail = app.buttons["recents.markAllSeen"].frame
            let select = app.buttons["recents.select"].frame
            XCTAssertEqual(mail.midY, select.midY, accuracy: 1)
            XCTAssertGreaterThanOrEqual(select.minX - mail.maxX, 8)
            XCTAssertFalse(app.buttons["sms-compose"].isHittable)
        }

        app.buttons["recents.select"].tap()
        assertBottomActions(in: app, read: "recents.markSelectionSeen", delete: "recents.deleteSelection")
        app.buttons["recents.cancelSelection"].tap()
        app.buttons["短信"].tap()
        app.buttons["sms-list-actions"].tap()
        app.buttons["选择会话"].tap()
        assertBottomActions(in: app, read: "sms.markSelectionRead", delete: "sms.deleteSelection")
        app.buttons["sms.cancelSelection"].tap()
        XCTAssertTrue(app.buttons["sms-compose"].waitForExistence(timeout: 4))
        XCTAssertFalse(app.buttons["sms.deleteSelection"].exists)
    }

    @MainActor private func assertBottomActions(in app: XCUIApplication, read: String, delete: String) {
        let readButton = app.buttons[read]
        let trash = app.buttons[delete]
        XCTAssertTrue(readButton.waitForExistence(timeout: 4))
        XCTAssertTrue(trash.waitForExistence(timeout: 4))
        XCTAssertFalse(trash.isEnabled)
        XCTAssertLessThan(readButton.frame.maxX, app.frame.midX)
        XCTAssertGreaterThan(trash.frame.minX, app.frame.midX)
        XCTAssertEqual(readButton.frame.midY, trash.frame.midY, accuracy: 3)
        XCTAssertGreaterThan(trash.frame.midY, app.frame.height * 0.75)
        XCTAssertLessThan(trash.frame.width, app.frame.width * 0.25)
    }

    @MainActor private func assertReadFeedback(_ text: String, in app: XCUIApplication) {
        let feedback = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier == %@ AND label == %@", "recents.readFeedback", text))
        XCTAssertTrue(feedback.firstMatch.waitForExistence(timeout: 2))
    }

    @MainActor private func assertRoundAction(_ button: XCUIElement) {
        XCTAssertTrue(button.waitForExistence(timeout: 5))
        XCTAssertTrue(button.isHittable)
        XCTAssertGreaterThanOrEqual(button.frame.width, 44)
        XCTAssertEqual(button.frame.width, button.frame.height, accuracy: 1)
    }

    @MainActor func testRecentsSelectionOnlyDeletesVisibleMissedCalls() {
        let app = openSelectableRecents()
        defer { app.terminate() }
        app.buttons["recents.select"].tap()
        app.buttons["recents.selectAll"].tap()
        app.segmentedControls.buttons["未接来电"].tap()
        let delete = app.buttons["recents.deleteSelection"]
        XCTAssertFalse(delete.isEnabled)
        app.buttons.matching(identifier: "recents.selectionRow").firstMatch.tap()
        XCTAssertTrue(app.staticTexts["已选 1 条"].exists)
        XCTAssertTrue(app.buttons["recents.markSelectionSeen"].isEnabled)
        delete.tap()
        let confirm = app.buttons["删除 1 条记录"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 4))
        confirm.tap()
        XCTAssertTrue(app.staticTexts["暂无未接来电"].waitForExistence(timeout: 4))
        app.segmentedControls.buttons["全部"].tap()
        XCTAssertEqual(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "1 次通话")).count, 2)
    }

    @MainActor func testAllAndMissedRecentFilter() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launchEnvironment["AIRSIM_UI_FIXTURE"] = "sms-navigation"
        app.launchEnvironment["AIRSIM_UI_RECENTS"] = "1"
        app.launchEnvironment["AIRSIM_UI_RECENTS_LONG_REGION"] = "1"
        app.launch()
        defer { app.terminate() }
        app.buttons["最近"].tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "2 次通话")).firstMatch.waitForExistence(timeout: 5))
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "179-recents-matching-sms-style"; screenshot.lifetime = .keepAlways; add(screenshot)
        app.segmentedControls.buttons["未接来电"].tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "1 次通话")).firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "2 次通话")).firstMatch.exists)
        app.segmentedControls.buttons["全部"].tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "2 次通话")).firstMatch.waitForExistence(timeout: 5))
    }

    @MainActor func testCompactMenusAndUnclutteredThread() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN", "-airsim.appearance", "light"]
        app.launchEnvironment["AIRSIM_UI_FIXTURE"] = "sms-navigation"
        app.launchEnvironment["AIRSIM_UI_CODE_SMS"] = "1"
        app.launchEnvironment["AIRSIM_UI_RECENTS"] = "1"
        app.launch()
        defer { app.terminate() }
        let more = app.buttons["sms-list-actions"]
        XCTAssertTrue(more.waitForExistence(timeout: 10)); more.tap()
        XCTAssertTrue(app.buttons["刷新短信"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["清空全部短信"].exists)
        let menuShot = XCTAttachment(screenshot: app.screenshot()); menuShot.name = "180-compact-sms-actions"; menuShot.lifetime = .keepAlways; add(menuShot)
        app.buttons["全部已读"].tap()
        more.tap()
        XCTAssertFalse(app.buttons["全部已读"].isEnabled)
        app.buttons["选择会话"].tap()
        more.tap()
        XCTAssertTrue(app.buttons["完成选择"].waitForExistence(timeout: 5))
        app.buttons["完成选择"].tap()
        app.fixtureConversationRow.tap()
        let body = app.textViews.matching(NSPredicate(format: "value CONTAINS %@ OR label CONTAINS %@", "123456", "123456")).firstMatch
        XCTAssertTrue(body.waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["验证码 (code)"].exists)
        XCTAssertFalse(app.buttons["复制短信"].exists)
        XCTAssertFalse(app.buttons["复制验证码"].exists)
        let threadShot = XCTAttachment(screenshot: app.screenshot()); threadShot.name = "180-clean-sms-thread"; threadShot.lifetime = .keepAlways; add(threadShot)
        body.press(forDuration: 1.2)
        XCTAssertTrue(app.buttons["复制验证码"].waitForExistence(timeout: 5))
        app.buttons["复制验证码"].tap()
        app.terminate(); app.launch()
        app.buttons["最近"].tap()
        let markRead = app.buttons["recents.markAllSeen"]
        XCTAssertTrue(markRead.waitForExistence(timeout: 5))
        XCTAssertEqual(markRead.label, "将全部未接来电标为已读")
        let recentShot = XCTAttachment(screenshot: app.screenshot()); recentShot.name = "180-explicit-mark-read"; recentShot.lifetime = .keepAlways; add(recentShot)
        markRead.tap()
        XCTAssertEqual(markRead.label, "没有未读的未接来电")
        app.segmentedControls.buttons["未接来电"].tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "1 次通话")).firstMatch.waitForExistence(timeout: 5))
    }

    @MainActor func testSMSAndRecentNumberSearch() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launchEnvironment["AIRSIM_UI_FIXTURE"] = "sms-navigation"
        app.launchEnvironment["AIRSIM_UI_SEARCH"] = "1"
        app.launchEnvironment["AIRSIM_UI_RECENTS"] = "1"
        app.launch()
        defer { app.terminate() }
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 10))
        search.tap(); search.typeText("Navigation Alice")
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Navigation Alice")).firstMatch.waitForExistence(timeout: 5))
        search.buttons.firstMatch.tap(); search.typeText("pickup-token")
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "pickup-token")).firstMatch.waitForExistence(timeout: 5))
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "177-sms-content-search"; shot.lifetime = .keepAlways; add(shot)
        search.buttons.firstMatch.tap(); search.typeText("202555")
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Navigation Alice")).firstMatch.waitForExistence(timeout: 5))
        search.typeText("\n")
        if app.buttons["取消"].exists { app.buttons["取消"].tap() }
        app.buttons["最近"].tap()
        let recentSearch = app.searchFields.firstMatch
        XCTAssertTrue(recentSearch.waitForExistence(timeout: 5))
        recentSearch.tap(); recentSearch.typeText("8000")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "2 次通话")).firstMatch.waitForExistence(timeout: 5))
        recentSearch.buttons.firstMatch.tap(); recentSearch.typeText("99999")
        XCTAssertTrue(app.staticTexts["未找到匹配号码"].waitForExistence(timeout: 5))
    }

    @MainActor func testOfflineRegionCStyleInCallAndHistory() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launchEnvironment["AIRSIM_UI_FIXTURE"] = "sms-navigation"
        app.launchEnvironment["AIRSIM_UI_CALL"] = "incoming"
        app.launchEnvironment["AIRSIM_UI_REGION"] = "1"
        app.launch()
        XCTAssertTrue(app.staticTexts["SIM 2 · 北京市"].waitForExistence(timeout: 10))
        let incoming = XCTAttachment(screenshot: app.screenshot()); incoming.name = "177-region-C-incoming"; incoming.lifetime = .keepAlways; add(incoming)
        app.terminate()
        app.launchEnvironment.removeValue(forKey: "AIRSIM_UI_CALL")
        app.launchEnvironment["AIRSIM_UI_RECENTS"] = "1"
        app.launch()
        defer { app.terminate() }
        app.buttons["最近"].tap()
        let row = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "2 次通话")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5)); XCTAssertTrue(app.staticTexts["北京市"].exists); row.tap()
        XCTAssertTrue(app.staticTexts["北京市"].waitForExistence(timeout: 5))
        let details = XCTAttachment(screenshot: app.screenshot()); details.name = "177-region-C-history"; details.lifetime = .keepAlways; add(details)
    }

    @MainActor func testThemeSwitchAndGroupedDelete() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launchEnvironment["AIRSIM_UI_FIXTURE"] = "sms-navigation"
        app.launchEnvironment["AIRSIM_UI_RECENTS"] = "1"
        app.launch()
        defer { app.terminate() }
        XCTAssertTrue(app.buttons["设置"].waitForExistence(timeout: 10))
        app.buttons["设置"].tap()
        openPreferences(in: app)
        app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "主题")).firstMatch.tap()
        app.buttons["墨绿"].tap()
        app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "跟随系统")).firstMatch.tap()
        app.buttons["深色"].tap()
        XCTAssertFalse(app.staticTexts["蓝牙诊断（已脱敏）"].exists)
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "173-forest-dark"; shot.lifetime = .keepAlways; add(shot)
        if UIDevice.current.userInterfaceIdiom == .phone { app.buttons["首页"].tap() }
        app.buttons["最近"].tap()
        let group = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "2 次通话")).firstMatch
        XCTAssertTrue(group.waitForExistence(timeout: 5))
        group.swipeLeft()
        app.buttons["删除全部记录"].tap()
        app.buttons["删除 2 条记录"].tap()
        XCTAssertFalse(group.waitForExistence(timeout: 2))
    }

    @MainActor
    func testSMSLineMenuSwitchesInThreadAndCompose() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launchEnvironment["AIRSIM_UI_FIXTURE"] = "sms-navigation"
        app.launchEnvironment["AIRSIM_UI_SMS_SIM"] = "1"
        app.launch()
        defer { app.terminate() }
        let compose = app.buttons["sms-compose"]
        XCTAssertTrue(compose.waitForExistence(timeout: 10))
        compose.tap()
        let selector = app.buttons["sms.simSelector"]
        XCTAssertTrue(selector.waitForExistence(timeout: 5))
        XCTAssertTrue(selector.label.contains("SIM 2"))
        selector.tap()
        let firstSIM = app.buttons["SIM 1"]
        XCTAssertTrue(firstSIM.waitForExistence(timeout: 5))
        XCTAssertLessThanOrEqual(firstSIM.frame.width, 240)
        XCTAssertLessThanOrEqual(firstSIM.frame.height, 60)
        let compactShot = XCTAttachment(screenshot: app.screenshot())
        compactShot.name = "176-compact-sim-popover"; compactShot.lifetime = .keepAlways; add(compactShot)
        firstSIM.tap()
        XCTAssertTrue(selector.label.contains("SIM 1"))
        app.buttons["取消"].tap()
        app.fixtureConversationRow.tap()
        app.buttons["sms.conversationInfo"].tap()
        XCTAssertTrue(selector.waitForExistence(timeout: 5))
        selector.tap()
        app.buttons["SIM 1"].tap()
        XCTAssertTrue(selector.label.contains("SIM 1"))
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "sms-line-selector-thread"
        shot.lifetime = .keepAlways
        add(shot)
    }

    // Duo exposes native tab items outside XCUIElementTypeTabBar. Query the
    // labelled buttons so the same assertions cover both system presentations.
    @MainActor
    private func dismissMicrophonePrompt() {
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let alert = springboard.alerts.firstMatch
        guard alert.waitForExistence(timeout: 2) else { return }
        let description = alert.staticTexts.allElementsBoundByIndex.map(\.label).joined(separator: " ")
        guard description.contains("麦克风") || description.localizedCaseInsensitiveContains("microphone") else { return }
        for label in ["不允许", "Don’t Allow", "Don't Allow"] {
            let deny = alert.buttons[label]
            if deny.exists { deny.tap(); return }
        }
    }

    @MainActor
    func testContactsSearchAndRecentsTitleSurviveTabSwitches() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launchEnvironment["AIRSIM_UI_FIXTURE"] = "sms-navigation"
        app.launch()
        defer { app.terminate() }
        XCTAssertTrue(app.buttons["sms-compose"].waitForExistence(timeout: 10))
        for _ in 0..<2 {
            app.buttons["联系人"].tap()
            XCTAssertTrue(app.searchFields.firstMatch.waitForExistence(timeout: 5))
            XCTAssertTrue(app.searchFields.firstMatch.isHittable)
            app.buttons["最近"].tap()
            XCTAssertTrue(app.navigationBars["最近通话"].waitForExistence(timeout: 5))
            app.buttons["设置"].tap()
            if UIDevice.current.userInterfaceIdiom == .phone { app.buttons["首页"].tap() }
            app.buttons["短信"].tap()
            XCTAssertTrue(app.buttons["sms-compose"].waitForExistence(timeout: 5))
        }
    }

    @MainActor
    func testThreadBackWithKeyboardAndEdgeOverlays() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN", "-airsim.appearance", "dark"]
        app.launchEnvironment["AIRSIM_UI_FIXTURE"] = "sms-navigation"
        app.launchEnvironment["AIRSIM_UI_MESSAGES_DESIGN"] = "1"
        app.launchEnvironment["AIRSIM_UI_SMS_EDGES"] = "1"
        app.launchEnvironment["AIRSIM_UI_INBOX_EDGES"] = "1"
        app.launch()
        defer { app.terminate() }
        for attempt in 0..<3 {
            let row = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "10010")).firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 10))
            let rowY = row.frame.minY
            if attempt == 0 {
                XCTAssertEqual(app.searchFields.count, 1)
                XCTAssertTrue(app.descendants(matching: .any)["smsConversation.unread.10010"].firstMatch.exists)
            }
            row.tap()
            let back = app.navigationBars.buttons.element(boundBy: 0)
            XCTAssertTrue(back.waitForExistence(timeout: 5))
            XCTAssertTrue(back.isHittable, "Blur layers must not intercept navigation")
            let header = app.buttons["sms.conversationInfo"]
            XCTAssertTrue(header.isHittable, "The full-size number below the avatar must open conversation info")
            XCTAssertGreaterThanOrEqual(header.frame.height, 30)
            XCTAssertFalse(app.tabBars.buttons["短信"].isHittable, "Conversation chrome must cover the tabs")
            if attempt == 0 {
                let timeline = app.collectionViews["sms.timeline"]
                timeline.swipeDown(velocity: .slow)
                XCTAssertLessThanOrEqual(timeline.frame.minY, app.frame.minY + 1,
                    "Content must extend under the navigation/status bars, not start at a hard seam")
                XCTAssertGreaterThanOrEqual(timeline.frame.maxY, app.frame.maxY - 1,
                    "Content must extend through the bottom container safe area")
                let image = XCTAttachment(screenshot: app.screenshot())
                image.name = "sms-top-bottom-blur"; image.lifetime = .keepAlways; add(image)
            } else if attempt == 1 {
                let reply = app.descendants(matching: .any).matching(identifier: "sms.reply").firstMatch
                reply.tap()
                reply.typeText("draft only")
                XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
            }
            if attempt == 0 {
                let timeline = app.collectionViews["sms.timeline"]
                let edge = timeline.coordinate(withNormalizedOffset: CGVector(dx: 0.005, dy: 0.5))
                let reply = app.descendants(matching: .any).matching(identifier: "sms.reply").firstMatch
                let composerFrame = reply.frame
                // A slow short drag must cancel; a longer drag must complete.
                edge.press(forDuration: 0.05,
                    thenDragTo: timeline.coordinate(withNormalizedOffset: CGVector(dx: 0.14, dy: 0.5)),
                    withVelocity: .slow, thenHoldForDuration: 1.5)
                XCTAssertTrue(app.buttons["sms.conversationInfo"].exists)
                XCTAssertTrue(reply.isHittable)
                XCTAssertEqual(reply.frame.minY, composerFrame.minY, accuracy: 2,
                    "Cancelling the return must restore the composer's position")
                XCTAssertFalse(app.tabBars.buttons["短信"].isHittable, "Cancelling a return must hide the tabs again")
                edge.press(forDuration: 0.05,
                    thenDragTo: timeline.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.5)),
                    withVelocity: .slow, thenHoldForDuration: 1.5)
            } else {
                back.tap()
            }
            XCTAssertTrue(app.buttons["sms-compose"].waitForExistence(timeout: 5))
            XCTAssertFalse(app.buttons["sms.conversationInfo"].exists)
            XCTAssertTrue(app.tabBars.buttons["短信"].isHittable, "The tabs must return with the list")
            XCTAssertTrue(app.buttons["sms-list-actions"].isHittable)
            if attempt == 0 {
                XCTAssertEqual(row.frame.minY, rowY, accuracy: 2, "Returning must preserve the selected row's vertical position")
                XCTAssertFalse(app.descendants(matching: .any)["smsConversation.unread.10010"].firstMatch.exists)
            }
        }
        // Scroll content beneath the actual native navigation buttons. This
        // attachment catches a hard toolbar seam that top-of-list shots miss.
        app.collectionViews.firstMatch.swipeUp(velocity: .slow)
        XCTAssertTrue(app.buttons["sms-list-actions"].isHittable)
        let inbox = XCTAttachment(screenshot: app.screenshot())
        inbox.name = "sms-inbox-soft-top-edge"; inbox.lifetime = .keepAlways; add(inbox)
    }

    @MainActor
    func testConversationReopensAfterSwitchingTabsAndReturning() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launchEnvironment["AIRSIM_UI_FIXTURE"] = "sms-navigation"
        app.launchInbox()
        defer { app.terminate() }
        let compose = app.buttons["sms-compose"]
        XCTAssertTrue(compose.isHittable, "real toolbar must expose its compose action")
        for iteration in 0..<3 {
            app.buttons["设置"].tap()
            app.buttons[UIDevice.current.userInterfaceIdiom == .phone ? "首页" : "短信"].tap()
            XCTAssertTrue(compose.waitForExistence(timeout: 5))
            XCTAssertTrue(app.buttons["sms-list-actions"].exists)
            if iteration == 0 {
                compose.tap()
                let cancel = app.buttons["取消"]
                XCTAssertTrue(cancel.waitForExistence(timeout: 5))
                cancel.tap()
                XCTAssertTrue(compose.waitForExistence(timeout: 5))
            }
            let row = app.fixtureConversationRow
            XCTAssertTrue(row.waitForExistence(timeout: 5))
            row.tap()
            let header = app.buttons["sms.conversationInfo"]
            XCTAssertTrue(header.waitForExistence(timeout: 5))
            if compose.exists && compose.isHittable {
                // Expanded Duo/iPad keeps the conversation beside the list and
                // preserves tabs. Verify distinct columns, not just visible chrome.
                XCTAssertTrue(row.isHittable)
                let reply = app.descendants(matching: .any).matching(identifier: "sms.reply").firstMatch
                XCTAssertTrue(reply.waitForExistence(timeout: 5))
                XCTAssertLessThanOrEqual(row.frame.maxX, reply.frame.minX,
                    "expanded conversation must occupy a separate detail column")
                XCTAssertTrue(app.buttons["短信"].isHittable)
            } else {
                XCTAssertFalse(app.buttons["短信"].isHittable, "compact conversation must cover the root tabs")
                app.systemBackButton.tap()
            }
            XCTAssertTrue(compose.waitForExistence(timeout: 5))
            XCTAssertTrue(app.buttons["短信"].isHittable)
        }
    }
    @MainActor
    func testDialPadKeepsNumberAcrossRotation() throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launchEnvironment["AIRSIM_UI_FIXTURE"] = "sms-navigation"
        app.launch()
        defer { XCUIDevice.shared.orientation = .portrait; app.terminate() }
        XCTAssertTrue(app.buttons["sms-compose"].waitForExistence(timeout: 10))
        app.buttons["拨号"].tap()
        for label in ["1", "2 ABC", "3 DEF"] { app.buttons[label].tap() }
        let number = app.staticTexts["dialpad.number"]
        XCTAssertEqual(number.label, "123")
        for orientation in [UIDeviceOrientation.landscapeLeft, .portrait, .landscapeRight] {
            XCUIDevice.shared.orientation = orientation
            XCTAssertTrue(app.buttons["dialpad.clear"].waitForExistence(timeout: 5))
            XCTAssertTrue(app.buttons["dialpad.clear"].isHittable)
            XCTAssertTrue(app.buttons["9 WXYZ"].isHittable)
            XCTAssertEqual(number.label, "123")
            let shot = XCTAttachment(screenshot: app.screenshot())
            shot.name = "dialpad-\(orientation.rawValue)"
            shot.lifetime = .keepAlways
            add(shot)
        }
        app.buttons["4 GHI"].tap()
        let appended = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "1234"), object: number)
        XCTAssertEqual(XCTWaiter.wait(for: [appended], timeout: 5), .completed)
        app.buttons["dialpad.clear"].tap()
        let cleared = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "输入号码"), object: number)
        XCTAssertEqual(XCTWaiter.wait(for: [cleared], timeout: 5), .completed)
    }

    @MainActor
    func testAccessibilityTextDialPadActionsRemainReachable() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN",
            "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launchEnvironment["AIRSIM_UI_FIXTURE"] = "sms-navigation"
        app.launch()
        defer { app.terminate() }
        XCTAssertTrue(app.buttons["拨号"].waitForExistence(timeout: 10))
        app.buttons["拨号"].tap()
        app.buttons["1"].tap()
        let clear = app.buttons["dialpad.clear"]
        for _ in 0..<3 where !clear.isHittable { app.scrollViews.firstMatch.swipeUp() }
        XCTAssertTrue(clear.isHittable)
        XCTAssertTrue(app.buttons["#"].isHittable)
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "dialpad-accessibility-text-actions"
        shot.lifetime = .keepAlways
        add(shot)
        clear.tap()
        let number = app.staticTexts["dialpad.number"]
        let cleared = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "输入号码"), object: number)
        XCTAssertEqual(XCTWaiter.wait(for: [cleared], timeout: 5), .completed)
    }

    @MainActor
    func testMessageDraftSurvivesRotationWithKeyboard() throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launchEnvironment["AIRSIM_UI_FIXTURE"] = "sms-navigation"
        app.launch()
        defer { XCUIDevice.shared.orientation = .portrait; app.terminate() }
        let row = app.fixtureConversationRow
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.tap()
        let reply = app.descendants(matching: .any).matching(identifier: "sms.reply").firstMatch
        XCTAssertTrue(reply.waitForExistence(timeout: 5))
        reply.tap()
        reply.typeText("draft 123")
        for orientation in [UIDeviceOrientation.landscapeLeft, .portrait] {
            XCUIDevice.shared.orientation = orientation
            XCTAssertTrue(reply.waitForExistence(timeout: 5))
            XCTAssertEqual(reply.value as? String, "draft 123")
            XCTAssertTrue(reply.isHittable)
            let shot = XCTAttachment(screenshot: app.screenshot())
            shot.name = "sms-draft-\(orientation.rawValue)"
            shot.lifetime = .keepAlways
            add(shot)
        }
    }

    @MainActor
    func testCallControlsAndKeypadRemainReachableInLandscape() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launchEnvironment["AIRSIM_UI_FIXTURE"] = "sms-navigation"
        defer { XCUIDevice.shared.orientation = .portrait; app.terminate() }
        for phase in ["incoming", "active"] {
            app.launchEnvironment["AIRSIM_UI_CALL"] = phase
            app.launch()
            dismissMicrophonePrompt()
            XCUIDevice.shared.orientation = .landscapeLeft
            let action = app.buttons[phase == "incoming" ? "接听" : "挂断"]
            XCTAssertTrue(action.waitForExistence(timeout: 5))
            if !action.isHittable { app.swipeUp() }
            let callShot = XCTAttachment(screenshot: app.screenshot())
            callShot.name = "call-\(phase)-before-hit-test"
            callShot.lifetime = .keepAlways
            add(callShot)
            if !action.isHittable {
                let hierarchy = XCTAttachment(string: app.debugDescription)
                hierarchy.name = "call-hit-test-hierarchy"
                hierarchy.lifetime = .keepAlways
                add(hierarchy)
            }
            XCTAssertTrue(action.isHittable)
            XCTAssertFalse(app.buttons["短信"].isHittable, "call surface must cover the root tabs")
            let shot = XCTAttachment(screenshot: app.screenshot())
            shot.name = "call-\(phase)-landscape"
            shot.lifetime = .keepAlways
            add(shot)
            if phase == "active" {
                app.buttons["键盘"].tap()
                XCTAssertTrue(app.navigationBars["通话键盘"].waitForExistence(timeout: 5))
                app.swipeUp()
                XCTAssertTrue(app.buttons["发送 DTMF #"].isHittable)
                app.buttons["取消"].tap()
                XCTAssertTrue(action.waitForExistence(timeout: 5))
            }
            app.terminate()
        }
    }

}

final class SettingsJourneyUITests: XCTestCase {
    #if targetEnvironment(simulator)
    @MainActor func testWhatsNewLaunchAndOptionalSheets() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launchEnvironment["AIRSIM_UI_FIXTURE"] = "sms-navigation"
        app.launchEnvironment["AIRSIM_UI_WHATS_NEW"] = "1"
        app.launch()
        defer { app.terminate() }

        func tap(_ id: String) {
            let button = app.buttons[id].firstMatch
            XCTAssertTrue(button.waitForExistence(timeout: 10), id)
            for _ in 0..<4 where !button.isHittable { app.swipeUp() }
            XCTAssertTrue(button.isHittable, id)
            button.tap()
        }
        tap("onboarding.relay")
        XCTAssertTrue(app.staticTexts["onboarding.relay.detail"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["onboarding.relay.detail"].label.contains("使用自建 Relay"))
        tap("onboarding.checks")
        XCTAssertTrue(app.staticTexts["onboarding.checks.detail"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["onboarding.relay.detail"].waitForNonExistence(timeout: 3))
        tap("onboarding.sms")
        XCTAssertTrue(app.staticTexts["onboarding.sms.detail"].waitForExistence(timeout: 3))
        tap("onboarding.island")
        XCTAssertTrue(app.staticTexts["onboarding.island.detail"].waitForExistence(timeout: 3))
        tap("onboarding.island")
        XCTAssertTrue(app.staticTexts["onboarding.island.detail"].waitForNonExistence(timeout: 3))
        tap("onboarding.androidDownload")
        XCTAssertTrue(app.navigationBars["安卓下载与更新"].waitForExistence(timeout: 4))
        tap("onboarding.sheet.done")
        tap("onboarding.sponsor")
        assertSponsorVisible(in: app)
        tap("onboarding.sheet.done")
        tap("onboarding.continue")
        XCTAssertTrue(app.buttons["sms-compose"].waitForExistence(timeout: 8))
        app.buttons["设置"].tap()
        open("about", in: app)
        tap("settings.whatsNew")
        tap("onboarding.close")
        XCTAssertTrue(app.buttons["settings.whatsNew"].waitForExistence(timeout: 5))
    }

    @MainActor func testSponsorAccessibleFromSupportWithoutPhotosPermission() {
        let app = launchSettings()
        defer { app.terminate() }
        open("sponsor", in: app)
        assertSponsorVisible(in: app)
    }

    @MainActor private func assertSponsorVisible(in app: XCUIApplication) {
        XCTAssertTrue(app.images["sponsor.code"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["sponsor.save"].exists)
        XCTAssertTrue(app.buttons["sponsor.share"].exists)
        XCTAssertFalse(app.alerts.firstMatch.exists)
    }

    @MainActor private func openPrivateSetup(_ app: XCUIApplication) {
        open("relay", in: app)
        let toggle = app.switches["relay.private.enabled"].firstMatch
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        XCTAssertEqual(toggle.value as? String, "0")
        XCTAssertFalse(app.buttons["relay.private.scan"].exists)
        XCTAssertFalse(app.buttons["relay.private.gateway.edit"].exists)
        toggle.switches.firstMatch.tap()
        XCTAssertTrue(app.buttons["relay.private.scan"].waitForExistence(timeout: 4))
        XCTAssertEqual(toggle.value as? String, "1")
        XCTAssertFalse(app.textFields["settings.relayURL"].exists)
    }

    @MainActor func testRelaySwitchReturnsToStandardAndTabsRemainAccessible() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone)
        let app = launchSettings()
        defer { app.terminate() }
        openPrivateSetup(app)
        // The native back button can be titled “设置” on the expanded screen.
        XCTAssertTrue(app.buttons["拨号"].firstMatch.waitForNonExistence(timeout: 3))
        for label in ["首页", "设备", "通信", "外观", "支持"] {
            XCTAssertEqual(app.buttons.matching(identifier: label).count, 1, label)
            XCTAssertTrue(app.buttons[label].isHittable, label)
        }
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "relay-private-setup"; shot.lifetime = .keepAlways; add(shot)
        let toggle = app.switches["relay.private.enabled"].firstMatch
        toggle.switches.firstMatch.tap()
        XCTAssertEqual(toggle.value as? String, "0")
        XCTAssertFalse(app.buttons["relay.private.scan"].exists)
        XCTAssertFalse(app.buttons["relay.private.gateway.edit"].exists)
        let standard = app.textFields["settings.relayURL"]
        for _ in 0..<4 where !standard.isHittable { app.swipeUp() }
        XCTAssertTrue(standard.isHittable)
        let ordinary = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        ordinary.name = "relay-standard-restored"; ordinary.lifetime = .keepAlways; add(ordinary)
        app.buttons["通信"].tap()
        XCTAssertTrue(app.buttons["settings.link.calls"].waitForExistence(timeout: 4))
        app.buttons["设备"].tap()
        XCTAssertTrue(app.navigationBars["云端 Relay"].waitForExistence(timeout: 4))
        app.buttons["首页"].tap()
        XCTAssertTrue(app.buttons["sms-compose"].waitForExistence(timeout: 4))
        XCTAssertFalse(app.buttons["首页"].exists)
        XCTAssertEqual(app.buttons.matching(identifier: "设置").count, 1)
    }

    @MainActor func testRelayUnconfirmedLinkIsDiscardedWhenSwitchingOff() {
        let app = launchSettings()
        defer { app.terminate() }
        openPrivateSetup(app)
        let link = app.secureTextFields["relay.private.link"]
        app.buttons["粘贴配置链接"].tap()
        XCTAssertTrue(link.waitForExistence(timeout: 4))
        link.tap()
        link.typeText("not-an-invite")
        app.buttons["检查配置"].tap()
        XCTAssertTrue(app.staticTexts["请扫描自建 Relay 生成的配置二维码。"].waitForExistence(timeout: 4))
        XCTAssertFalse(app.buttons["relay.private.apply"].exists)
        link.tap()
        link.typeText("discard-me")
        XCTAssertTrue(app.buttons["检查配置"].isEnabled)
        let toggle = app.switches["relay.private.enabled"].firstMatch.switches.firstMatch
        // On the short cover display the keyboard takes up the lower half.
        // Drag the form itself until the entire switch clears the navigation bar.
        let navBottom = app.navigationBars.firstMatch.frame.maxY
        let form = app.collectionViews.firstMatch
        for _ in 0..<3 {
            if toggle.isHittable && toggle.frame.minY >= navBottom { break }
            form.coordinate(withNormalizedOffset: CGVector(dx: 0.45, dy: 0.2))
                .press(forDuration: 0.08, thenDragTo: form.coordinate(withNormalizedOffset: CGVector(dx: 0.45, dy: 0.55)))
        }
        XCTAssertTrue(toggle.isHittable)
        XCTAssertGreaterThanOrEqual(toggle.frame.minY, navBottom)
        toggle.tap()
        // The secure keyboard and Form row can leave the AX tree on different
        // frames. Check the committed switch state before opening a new draft.
        XCTAssertTrue(link.waitForNonExistence(timeout: 4))
        XCTAssertEqual(app.switches["relay.private.enabled"].firstMatch.value as? String, "0")
        toggle.tap()
        XCTAssertTrue(app.buttons["relay.private.scan"].waitForExistence(timeout: 4))
        XCTAssertFalse(link.exists)
        XCTAssertFalse(app.staticTexts["请扫描自建 Relay 生成的配置二维码。"].exists)
        app.buttons["粘贴配置链接"].tap()
        XCTAssertTrue(link.waitForExistence(timeout: 4))
        XCTAssertFalse(app.buttons["检查配置"].isEnabled)
    }

    @MainActor func testEnglishRelaySwitchAndSettingsTabs() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone)
        let app = launchSettings(english: true)
        defer { app.terminate() }
        openPrivateSetup(app)
        XCTAssertTrue(app.switches["relay.private.enabled"].firstMatch.label.contains("Use Self-Hosted Relay"))
        XCTAssertEqual(app.buttons["relay.private.scan"].label, "Scan Relay QR Code")
        for name in ["Home", "Devices", "Phone", "Display", "Support"] {
            let item = app.buttons[name]
            XCTAssertTrue(item.isHittable, name)
            XCTAssertGreaterThanOrEqual(min(item.frame.width, item.frame.height), 44, name)
        }
        app.buttons["Home"].tap()
        XCTAssertTrue(app.buttons["sms-compose"].waitForExistence(timeout: 5))
    }

    @MainActor func testRelaySwitchAtAccessibilitySize() {
        let app = launchSettings(largeType: true)
        defer { app.terminate() }
        open("relay", in: app)
        let toggle = app.switches["relay.private.enabled"].firstMatch
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        XCTAssertTrue(toggle.isHittable)
        toggle.switches.firstMatch.tap()
        let scan = app.buttons["relay.private.scan"]
        XCTAssertTrue(scan.waitForExistence(timeout: 4))
        for _ in 0..<3 where !scan.isHittable { app.swipeUp() }
        XCTAssertTrue(scan.isHittable)
        XCTAssertGreaterThanOrEqual(scan.frame.height, 44)
        XCTAssertFalse(app.textFields["settings.relayURL"].exists)
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "relay-private-large"; shot.lifetime = .keepAlways; add(shot)
        back(app)
        XCTAssertTrue(app.navigationBars["设置"].waitForExistence(timeout: 4))
    }

    // A clipboard-writing test must never replace a tester's clipboard on a live phone.
    @MainActor func testRelayPromptCopiesFromPreviewAndExpandsWithoutStartingSetup() {
        let app = launchSettings()
        defer { app.terminate() }
        openPrivateSetup(app)
        let copy = app.buttons["relay.private.prompt.copy"]
        let expand = app.buttons["relay.private.prompt.expand"]
        let text = app.descendants(matching: .any).matching(identifier: "relay.private.prompt.text").firstMatch
        for _ in 0..<6 where !copy.isHittable { app.swipeUp() }
        XCTAssertTrue(copy.isHittable && expand.isHittable)
        XCTAssertTrue(text.exists)
        let height = text.frame.height
        // AX can report 43.999999999999886 after converting scaled screen coordinates.
        XCTAssertGreaterThanOrEqual(copy.frame.height, 44 - 0.001)
        XCTAssertGreaterThanOrEqual(expand.frame.height, 44 - 0.001)
        XCTAssertFalse(copy.frame.intersects(expand.frame))
        copy.tap()
        let feedback = NSPredicate(format: "label CONTAINS %@", "已复制全文")
        XCTAssertTrue(app.buttons.matching(feedback).firstMatch.waitForExistence(timeout: 2))
        XCTAssertEqual(text.frame.height, height, accuracy: 1)
        expand.tap()
        let grown = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            text.frame.height > height + 60
        }, object: text)
        XCTAssertEqual(XCTWaiter.wait(for: [grown], timeout: 10), .completed)
        XCTAssertTrue(copy.isHittable && expand.isHittable)
        XCTAssertFalse(app.keyboards.firstMatch.exists)
        XCTAssertFalse(app.buttons["relay.private.apply"].exists)
        expand.tap()
        let collapsed = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            abs(text.frame.height - height) <= 1
        }, object: text)
        XCTAssertEqual(XCTWaiter.wait(for: [collapsed], timeout: 10), .completed)
    }

    @MainActor func testRelayPromptOptionalHostDoesNotApplyConfiguration() {
        let app = launchSettings()
        defer { app.terminate() }
        openPrivateSetup(app)
        let copy = app.buttons["relay.private.prompt.copy"]
        for _ in 0..<6 where !copy.isHittable { app.swipeUp() }
        XCTAssertTrue(copy.isHittable)
        let options = app.buttons["指定部署参数（可选）"]
        XCTAssertTrue(options.isHittable)
        options.tap()
        let field = app.textFields["relay.private.prompt.address"]
        XCTAssertTrue(field.waitForExistence(timeout: 3))
        field.tap()
        field.typeText("relay.example")
        XCTAssertTrue(copy.exists)
        field.typeText("/path")
        XCTAssertTrue(app.staticTexts["relay.private.prompt.invalid"].waitForExistence(timeout: 2))
        XCTAssertFalse(copy.exists)
        XCTAssertFalse(app.buttons["relay.private.apply"].exists)
    }

    @MainActor func testCustomGatewayEditorValidatesAndCancelsWithoutChangingSettings() {
        let app = launchSettings()
        defer { app.terminate() }
        openPrivateSetup(app)
        let edit = app.buttons["relay.private.gateway.edit"]
        for _ in 0..<10 where !edit.isHittable { app.swipeUp() }
        XCTAssertTrue(edit.isHittable)
        edit.tap()
        let control = app.segmentedControls["relay.gateway.source"]
        XCTAssertTrue(control.waitForExistence(timeout: 4))
        control.buttons["自定义"].tap()
        let field = app.textFields["relay.gateway.address"]
        XCTAssertTrue(field.waitForExistence(timeout: 3))
        field.tap()
        field.typeText("https://wake.example:9443")
        let save = app.buttons["relay.gateway.save"]
        XCTAssertTrue(save.isEnabled)
        field.typeText("/healthz")
        XCTAssertFalse(save.isEnabled)
        app.buttons["relay.gateway.cancel"].tap()
        XCTAssertTrue(edit.waitForExistence(timeout: 3))
        XCTAssertFalse(app.staticTexts["https://wake.example:9443"].exists)
    }
    #endif

    @MainActor func testSettingsIconRowsKeepAlignedTapTargets() {
        let app = launchSettings()
        defer { app.terminate() }
        let keys = UIDevice.current.userInterfaceIdiom == .phone
            ? ["mode", "relay", "status"] : ["calls", "widgets", "preferences"]
        let rows = keys.map { app.buttons["settings.link.\($0)"] }
        for row in rows {
            XCTAssertTrue(row.waitForExistence(timeout: 4))
            XCTAssertGreaterThanOrEqual(row.frame.height, 44)
            XCTAssertEqual(row.frame.minX, rows[0].frame.minX, accuracy: 1)
            XCTAssertEqual(row.frame.maxX, rows[0].frame.maxX, accuracy: 1)
        }
        for (above, below) in zip(rows, rows.dropFirst()) {
            XCTAssertLessThanOrEqual(above.frame.maxY, below.frame.minY + 1)
        }
    }

    @MainActor func testNamedDeviceOpensFromHomeAndDeviceList() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launchEnvironment["AIRSIM_UI_FIXTURE"] = "sms-navigation"
        app.launchEnvironment["AIRSIM_UI_DUAL_SMS"] = "1"
        app.launchEnvironment["AIRSIM_UI_SMS_SIM"] = "1"
        app.launch()
        defer { app.terminate() }
        XCTAssertTrue(app.buttons["sms-compose"].waitForExistence(timeout: 10))
        let inbox = XCTAttachment(screenshot: app.screenshot())
        inbox.name = "SMS inbox"; inbox.lifetime = .keepAlways; add(inbox)
        app.buttons["设置"].tap()
        let device = app.buttons["settings.primaryDevice"]
        XCTAssertTrue(device.waitForExistence(timeout: 5))
        XCTAssertTrue(device.label.contains("工作手机"))
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "Paired device"; shot.lifetime = .keepAlways; add(shot)
        device.tap()
        XCTAssertTrue(app.textFields["settings.deviceName"].waitForExistence(timeout: 5))
        back(app)
        open("connections", in: app)
        let listDevice = app.buttons["settings.device.sms-sim-fixture"]
        XCTAssertTrue(listDevice.waitForExistence(timeout: 5))
        XCTAssertTrue(listDevice.label.contains("工作手机"))
        listDevice.tap()
        XCTAssertTrue(app.textFields["settings.deviceName"].waitForExistence(timeout: 5))
    }

    @MainActor private func launchSettings(emptyPairingScan: Bool = false, largeType: Bool = false,
                                           english: Bool = false) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        let title = english ? "Settings" : "设置"
        app.launchArguments = ["-AppleLanguages", english ? "(en)" : "(zh-Hans)",
                               "-AppleLocale", english ? "en_US" : "zh_CN",
                               "-airsim.language", english ? "en" : "zh"]
        if largeType {
            app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        }
        app.launchEnvironment["AIRSIM_UI_FIXTURE"] = "sms-navigation"
        if emptyPairingScan { app.launchEnvironment["AIRSIM_UI_EMPTY_PAIRING"] = "1" }
        app.launchInboxAndTapTab(title)
        XCTAssertTrue(app.navigationBars[title].waitForExistence(timeout: 5))
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "settings-home"; shot.lifetime = .keepAlways; add(shot)
        return app
    }

    @MainActor private func open(_ id: String, in app: XCUIApplication) {
        let row = app.buttons["settings.link.\(id)"]
        if UIDevice.current.userInterfaceIdiom == .phone,
           let section = ["connections": "设备", "calls": "通信", "widgets": "外观",
                          "preferences": "外观", "help": "支持", "about": "支持", "sponsor": "支持"][id],
           !app.buttons[section].isSelected {
            app.buttons[section].tap()
        }
        let form = app.collectionViews.firstMatch
        for _ in 0..<18 {
            if row.exists && row.isHittable {
                // A very large row can be partially behind native glass bars.
                // Scroll its center into the viewport before resolving the hit point.
                let frame = form.exists ? form.frame : app.frame
                var viewport = frame.intersection(app.frame).insetBy(dx: 8, dy: 8)
                // Duo places system bars on a vertical edge. Only subtract the
                // edge a bar actually occupies; never treat a sidebar as a header.
                for bar in [app.navigationBars.firstMatch, app.tabBars.firstMatch] where bar.exists {
                    let bounds = bar.frame
                    if bounds.width > bounds.height, bounds.height < frame.height * 0.4 {
                        if bounds.midY < frame.midY {
                            let top = max(viewport.minY, bounds.maxY + 8)
                            viewport = CGRect(x: viewport.minX, y: top, width: viewport.width, height: max(0, viewport.maxY - top))
                        } else {
                            viewport.size.height = max(0, min(viewport.maxY, bounds.minY - 8) - viewport.minY)
                        }
                    } else if bounds.width < frame.width * 0.3 {
                        if bounds.midX < frame.midX {
                            let left = max(viewport.minX, bounds.maxX + 8)
                            viewport = CGRect(x: left, y: viewport.minY, width: max(0, viewport.maxX - left), height: viewport.height)
                        } else {
                            viewport.size.width = max(0, min(viewport.maxX, bounds.minX - 8) - viewport.minX)
                        }
                    }
                }
                let visible = row.frame.intersection(viewport)
                if !visible.isNull, viewport.contains(CGPoint(x: row.frame.midX, y: row.frame.midY)) {
                    // Let XCTest resolve the element's hit point after layout.
                    // Absolute app coordinates can become stale when Duo swaps
                    // displays or changes orientation as the keyboard appears.
                    row.tap()
                    return
                }
            }
            let scroller = form.exists ? form : app
            scroller.coordinate(withNormalizedOffset: CGVector(dx: 0.45, dy: 0.72))
                .press(forDuration: 0.1, thenDragTo: scroller.coordinate(withNormalizedOffset: CGVector(dx: 0.45, dy: 0.35)))
        }
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "unreachable-\(id)"; shot.lifetime = .keepAlways; add(shot)
        XCTFail("Navigation entry is not reachable: \(id)")
    }

    @MainActor private func back(_ app: XCUIApplication) {
        app.systemBackButton.tap()
    }

    @MainActor func testEmptyDiscoveryOffersManualPairingAndNeverSubmits() {
        let app = launchSettings(emptyPairingScan: true)
        defer { app.terminate() }
        open("connections", in: app)
        open("add", in: app)
        open("pairAuto", in: app)
        XCTAssertTrue(app.navigationBars["自动发现配对"].waitForExistence(timeout: 5))
        let fallback = app.buttons["pairingManualFallback"]
        let form = app.collectionViews.firstMatch
        for _ in 0..<3 {
            if fallback.waitForExistence(timeout: 4) && fallback.isHittable { break }
            form.swipeUp()
        }
        XCTAssertTrue(fallback.isHittable)
        fallback.tap()
        XCTAssertTrue(app.navigationBars["手动地址配对"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.textFields["manualPairingHost"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.textFields["manualPairingPort"].exists)
        let submit = app.buttons["连接并加密配对"]
        if !submit.exists { form.swipeUp() }
        XCTAssertTrue(submit.exists)
        XCTAssertFalse(submit.isEnabled)
        XCTAssertFalse(fallback.exists)
        back(app)
        XCTAssertTrue(app.navigationBars["添加设备"].waitForExistence(timeout: 3))
    }

    @MainActor func testCategoriesAndManualPairingPreserveNavigation() {
        let app = launchSettings(); defer { app.terminate() }
        open("connections", in: app)
        XCTAssertTrue(app.navigationBars["连接与设备"].waitForExistence(timeout: 3))
        open("add", in: app)
        open("pairManual", in: app)
        XCTAssertTrue(app.textFields["manualPairingHost"].waitForExistence(timeout: 3))
        let connect = app.buttons["连接并加密配对"]
        // A short Duo window lazily creates the bottom Form rows after scrolling.
        for _ in 0..<6 where !connect.exists {
            let form = app.collectionViews.firstMatch
            form.coordinate(withNormalizedOffset: CGVector(dx: 0.45, dy: 0.75))
                .press(forDuration: 0.1, thenDragTo: form.coordinate(withNormalizedOffset: CGVector(dx: 0.45, dy: 0.35)))
        }
        XCTAssertTrue(connect.exists)
        XCTAssertFalse(connect.isEnabled)
        back(app)
        XCTAssertTrue(app.navigationBars["添加设备"].waitForExistence(timeout: 3))
        back(app); back(app)
        open("widgets", in: app)
        open("widgetGuide", in: app)
        XCTAssertTrue(app.staticTexts["添加小组件"].waitForExistence(timeout: 3))
        back(app); back(app)
        open("preferences", in: app)
        XCTAssertTrue(app.navigationBars["外观与偏好"].waitForExistence(timeout: 3))
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "settings-preferences"; shot.lifetime = .keepAlways; add(shot)
    }

    @MainActor func testFeedbackDraftSurvivesRangePreviewAndReturn() {
        let app = launchSettings(); defer { app.terminate() }
        open("help", in: app); open("feedback", in: app)
        let text = app.textFields["settings.feedbackDescription"]
        XCTAssertTrue(text.waitForExistence(timeout: 3))
        text.tap()
        if let previous = text.value as? String, previous != text.placeholderValue {
            text.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: previous.count))
        }
        text.typeText("settings draft retained")
        XCTAssertEqual(text.value as? String, "settings draft retained")
        if #available(iOS 27.0, *) {
            let dismiss = app.buttons["settings.finishEditing"]
            XCTAssertTrue(dismiss.waitForExistence(timeout: 4))
            dismiss.tap()
            XCTAssertTrue(dismiss.waitForNonExistence(timeout: 4))
        } else if app.toolbars.buttons["完成"].exists {
            app.toolbars.buttons["完成"].tap()
        }
        open("feedbackPreview", in: app)
        XCTAssertTrue(app.navigationBars["上传内容范围"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["settings draft retained"].waitForExistence(timeout: 3))
        back(app)
        XCTAssertEqual(app.textFields["settings.feedbackDescription"].value as? String, "settings draft retained")
        // This journey deliberately never taps Upload.
    }

    @MainActor func testBluetoothModeAllowsManualCloudSelfTestWithoutRunningIt() {
        let app = launchSettings(); defer { app.terminate() }
        open("help", in: app); open("diagnostics", in: app); open("cloudCheck", in: app)
        let run = app.buttons["运行云端模式自检"]
        XCTAssertTrue(run.waitForExistence(timeout: 3))
        XCTAssertTrue(run.isEnabled)
        XCTAssertTrue(app.buttons["cloudCheck.wake.run"].exists)
        XCTAssertTrue(app.buttons["cloudCheck.relay.run"].exists)
        #if targetEnvironment(simulator)
        // LabeledContent exposes the host as a label or a combined row value,
        // depending on the OS. Do not append the default HTTPS port to either.
        let defaultPort = NSPredicate(format: "label ENDSWITH %@ OR value ENDSWITH %@", ":443", ":443")
        XCTAssertFalse(app.descendants(matching: .any).matching(defaultPort).firstMatch.exists)
        let addresses = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        addresses.name = "relay-diagnostic-addresses"; addresses.lifetime = .keepAlways; add(addresses)
        #endif
        // No live Relay request, call, SMS or feedback upload in this test.
    }
}


extension SettingsJourneyUITests {
    @MainActor func testLargeTypeCategoryNavigationAndScreenshots() {
        let app = launchSettings(largeType: true)
        defer { app.terminate() }
        for (id, title) in [("connections", "连接与设备"), ("calls", "来电与短信"),
                            ("widgets", "灵动岛与小组件"), ("preferences", "外观与偏好"),
                            ("help", "帮助与诊断"), ("about", "关于 AirSIM")] {
            open(id, in: app)
            XCTAssertTrue(app.navigationBars[title].waitForExistence(timeout: 3))
            let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            shot.name = "settings-large-\(id)"; shot.lifetime = .keepAlways; add(shot)
            back(app)
        }
    }
}


extension SettingsJourneyUITests {
    @MainActor func testLandscapeSettingsCategories() {
        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }
        testLargeTypeCategoryNavigationAndScreenshots()
    }
}


final class CallSMSMultitaskingUITests: XCTestCase {
    @MainActor private func launchCall(openNotification: Bool = false) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launchEnvironment["AIRSIM_UI_FIXTURE"] = "sms-navigation"
        app.launchEnvironment["AIRSIM_UI_CALL"] = "active"
        if openNotification { app.launchEnvironment["AIRSIM_UI_SMS_NOTIFICATION"] = "1" }
        app.launch()
        // A previous unit-test host may have requested notification permission.
        // Handle that simulator-only system prompt before asserting hit targets.
        let alert = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.firstMatch
        if alert.waitForExistence(timeout: 1),
           alert.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "AirSIM")).firstMatch.exists,
           alert.buttons["允许"].exists {
            alert.buttons["允许"].tap()
        }
        return app
    }

    @MainActor func testMinimizeAllowsSwitchingTabsAndRestoringCall() {
        let app = launchCall()
        defer { app.terminate() }
        XCTAssertTrue(app.buttons["call.minimize"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.tabBars.buttons["短信"].isHittable)
        app.buttons["call.minimize"].tap()
        XCTAssertTrue(app.buttons["call.return"].waitForExistence(timeout: 5))
        app.tabBars.buttons["联系人"].tap()
        XCTAssertTrue(app.searchFields.firstMatch.waitForExistence(timeout: 5))
        app.tabBars.buttons["短信"].tap()
        XCTAssertTrue(app.buttons["sms-compose"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["call.return"].isHittable)
        app.buttons["call.return"].tap()
        XCTAssertTrue(app.buttons["call.messages"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["挂断"].isHittable)
    }

    @MainActor func testReplyDraftAndKeyboardSurviveReturningToCall() {
        let app = launchCall()
        defer { app.terminate() }
        XCTAssertTrue(app.buttons["call.messages"].waitForExistence(timeout: 10))
        app.buttons["call.messages"].tap()
        let row = app.fixtureConversationRow
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.tap()
        let reply = app.descendants(matching: .any).matching(identifier: "sms.reply").firstMatch
        XCTAssertTrue(reply.waitForExistence(timeout: 5))
        reply.tap(); reply.typeText("draft during call")
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["call.return"].isHittable)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "call-sms-reply-with-keyboard"; screenshot.lifetime = .keepAlways; add(screenshot)
        app.buttons["call.return"].tap()
        XCTAssertTrue(app.buttons["call.messages"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["挂断"].isHittable)
        XCTAssertFalse(app.keyboards.firstMatch.exists)
        app.buttons["call.messages"].tap()
        XCTAssertTrue(reply.waitForExistence(timeout: 5))
        XCTAssertEqual(reply.value as? String, "draft during call")
        XCTAssertTrue(app.buttons["call.return"].isHittable)
        // Draft only: do not send an SMS or initiate a call from this fixture.
    }

    @MainActor func testSMSNotificationOpensConversationUnderOngoingCall() {
        let app = launchCall(openNotification: true)
        defer { app.terminate() }
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "sms.reply").firstMatch.waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["call.return"].isHittable)
        XCTAssertFalse(app.buttons["call.minimize"].exists)
        app.buttons["call.return"].tap()
        XCTAssertTrue(app.buttons["call.minimize"].waitForExistence(timeout: 5))
    }
}
