import UIKit
import XCTest
@testable import AirSIM

final class DeviceBrandTests: XCTestCase {
    func testDevicePreviewDistinguishesCurrentLinksFromLastConfirmedRelay() {
        let device = AndroidAgentPresentation(id: "current", deviceName: "工作手机", phoneNumber: nil,
            agentKind: "standalone", cloudOnline: true, vowlanOnline: false, bluetoothOnline: true, isCurrent: true)
        let links = device.transportStatuses(cloudEnabled: true)
        XCTAssertEqual(links.map(\.title), ["VoWLAN", "VoBLE", L10n.t("云端")])
        XCTAssertEqual(links.map(\.status), [L10n.t("离线"), L10n.t("在线"), L10n.t("上次在线")])
        XCTAssertEqual(links.map(\.highlighted), [false, true, true])
        let localOnly = device.transportStatuses(cloudEnabled: false)
        XCTAssertEqual(localOnly.last?.status, L10n.t("关闭"))
        XCTAssertEqual(localOnly.map(\.highlighted), [false, true, false])
    }

    func testHardwareIdentityWinsOverDisplayName() {
        XCTAssertEqual(DeviceBrand.resolve(manufacturer: "HUAWEI", model: "BKL-AL20",
                                                  reportedName: "Samsung"), .huawei)
        XCTAssertEqual(DeviceBrand.resolve(manufacturer: nil, model: "SM-F766U",
                                                  reportedName: "工作手机"), .samsung)
        XCTAssertEqual(DeviceBrand.resolve(manufacturer: "unknown", model: "RMX3888",
                                                  reportedName: "测试"), .realme)
    }

    func testOfflineNamesAndFallbacks() {
        let devices: [String: DeviceBrand] = [
            "Xiaomi 2312DRA50C": .xiaomi, "客厅的Redmi 9": .xiaomi, "POCO X6": .xiaomi,
            "Redmi9": .xiaomi, "小米14 Pro": .xiaomi, "一加12": .oneplus,
            "ONEPLUS A6000": .oneplus, "HONOR BVL-AN00": .honor, "Google Pixel 8": .google,
            "AirSIM MU300": .hotspot, "U30 Air": .hotspot, "VIVO X60": .vivo,
            "Android 手机": .phone, "googlephone": .phone, "": .phone
        ]
        for (name, expected) in devices {
            XCTAssertEqual(DeviceBrand.resolve(manufacturer: nil, model: nil, reportedName: name), expected, name)
        }
    }

    @MainActor func testEveryBrandAssetIsInTheApp() {
        for brand in DeviceBrand.allCases {
            guard let asset = brand.assetName else { continue }
            XCTAssertNotNil(UIImage(named: asset, in: Bundle.main, compatibleWith: nil), asset)
        }
    }

    func testBrandFollowsSelectedIdentityEvenOffPageAndOffline() throws {
        let agents = (0..<7).map { index in
            AndroidAgentPresentation(id: String(index), deviceName: "工作手机", phoneNumber: nil,
                agentKind: "standalone", cloudOnline: index == 0, vowlanOnline: false, isCurrent: index == 0)
        }
        for id in ["6", "0"] {
            let snapshot = LiveActivityAgentSnapshot(agent: nil, pairedAgentCount: agents.count,
                agents: agents, currentID: id, page: 0, brandID: { $0.id == "6" ? "samsung" : "xiaomi" })
            let state = LiveActivityStateBuilder.make(call: nil, callerName: nil, moduleOnline: false,
                radio: nil, agent: snapshot, idleStartedAt: Date())
            let data = try JSONEncoder().encode(state)
            let restored = try JSONDecoder().decode(AirSIMCallActivityAttributes.ContentState.self, from: data)
                .liveActivityDisplayState(isStale: true)
            XCTAssertEqual(restored.currentDeviceBrand, id == "6" ? .samsung : .xiaomi)
            XCTAssertEqual(restored.agents?.first?.brandID, "xiaomi")
            XCTAssertEqual(restored.phase, id == "6" ? .offline : .cloudStandby)
        }
    }

    func testLegacyActivityDoesNotGuessBrandFromAliasOrFirstDevice() throws {
        typealias State = AirSIMCallActivityAttributes.ContentState
        let row = State.AgentSummary(id: "other", name: "Redmi", phoneNumber: nil, agentKind: nil,
            vowlanOnline: true, bluetoothOnline: false, cloudOnline: false, isCurrent: false)
        let legacy = State(callID: "", number: "", displayName: "", phase: .standby, startedAt: Date(),
                           agentDeviceName: "Samsung", agents: [row])
        let data = try JSONEncoder().encode(legacy)
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("agentBrandID"))
        var recovered = try JSONDecoder().decode(State.self, from: data)
        XCTAssertNil(recovered.currentDeviceBrand)
        recovered.agents?[0].brandID = "xiaomi"
        XCTAssertNil(recovered.currentDeviceBrand)
        let future = State(callID: "", number: "", displayName: "", phase: .standby, startedAt: Date(),
                           agentBrandID: "new-vendor")
        XCTAssertNil(try JSONDecoder().decode(State.self, from: JSONEncoder().encode(future)).currentDeviceBrand)
    }
}
