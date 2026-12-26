import XCTest
@testable import AirSIM

final class NearbyPairingBrowserTests: XCTestCase {
    private let id = UUID()
    private let packet = Data([1, 0x1d, 0xb0, 192, 168, 1, 4, 192, 168, 43, 1, 0xab, 0xcd])

    @MainActor func testUnitTestHostNeverStartsRealBluetooth() async {
        let browser = NearbyPairingBrowser()
        browser.start()
        browser.restart()
        XCTAssertTrue(browser.stateText.isEmpty)
        XCTAssertTrue(browser.devices.isEmpty)
        browser.stop()
    }

    func testAndroidPacketAndZeroPaddedSecondAddress() throws {
        let device = try XCTUnwrap(NearbyPairingDevice.decode(id: id, payload: packet, rssi: -43))
        XCTAssertEqual(device, NearbyPairingDevice(id: id, tag: "ABCD",
            hosts: ["192.168.1.4", "192.168.43.1"], port: 7600, rssi: -43))
        let single = Data([1, 0xff, 0xff, 10, 1, 2, 3, 0, 0, 0, 0, 0, 1])
        let hotspot = try XCTUnwrap(NearbyPairingDevice.decode(id: id, payload: single, rssi: -63))
        XCTAssertEqual(hotspot.hosts, ["10.1.2.3"])
        XCTAssertEqual(hotspot.port, 65535)
        XCTAssertEqual(hotspot.tag, "0001")
        var duplicate = packet
        duplicate.replaceSubrange(7..<11, with: packet[3..<7])
        XCTAssertEqual(NearbyPairingDevice.decode(id: id, payload: duplicate, rssi: -55)?.hosts, ["192.168.1.4"])
    }

    func testRejectsInvalidPacketsAndUntrustedDestinations() {
        for bad in [packet.dropLast(), packet + Data([0]), Data([2]) + packet.dropFirst(),
                    Data([1, 0, 0]) + packet.dropFirst(3)] {
            XCTAssertNil(NearbyPairingDevice.decode(id: id, payload: bad, rssi: -40))
        }
        for badRSSI in [0, 127, -127, -250] {
            XCTAssertNil(NearbyPairingDevice.decode(id: id, payload: packet, rssi: badRSSI))
        }
        for bad in [[127, 0], [169, 254], [100, 64], [172, 15], [172, 32], [192, 169], [8, 8], [0, 0]] {
            for offset in [3, 7] {
                var invalid = packet
                invalid.replaceSubrange(offset..<(offset + 2), with: bad.map(UInt8.init))
                XCTAssertNil(NearbyPairingDevice.decode(id: id, payload: invalid, rssi: -45))
            }
        }
        var valid = packet
        valid.replaceSubrange(3..<11, with: [172, 16, 0, 1, 172, 31, 0, 1] as [UInt8])
        XCTAssertEqual(NearbyPairingDevice.decode(id: id, payload: valid, rssi: -50)?.hosts.count, 2)
    }

    func testDistanceHysteresisSortingAndExpiry() {
        var cache = NearbyPairingCache()
        cache.observe(id: id, payload: packet, rssi: -70, now: 10)
        XCTAssertTrue(cache.visible(at: 10).isEmpty)
        cache.observe(id: id, payload: packet, rssi: -60, now: 11)
        cache.observe(id: id, payload: packet, rssi: -75, now: 12)
        let other = UUID()
        cache.observe(id: other, payload: packet, rssi: -43, now: 13)
        XCTAssertEqual(cache.visible(at: 13).map(\.id), [other, id])
        XCTAssertEqual(cache.visible(at: 13).last?.rssi, -65)
        cache.observe(id: id, payload: packet, rssi: -105, now: 14)
        XCTAssertEqual(cache.visible(at: 14).map(\.id), [other])
        cache.observe(id: other, payload: packet, rssi: 127, now: 18)
        XCTAssertTrue(cache.visible(at: 19).isEmpty)
    }

    func testNewWindowNeverInheritsProximityFromOldWindow() {
        var cache = NearbyPairingCache()
        cache.observe(id: id, payload: packet, rssi: -32, now: 10)
        var changed = packet
        changed[11] = 0x42
        cache.observe(id: id, payload: changed, rssi: -70, now: 11)
        XCTAssertTrue(cache.visible(at: 11).isEmpty)
        cache.observe(id: id, payload: changed, rssi: -50, now: 12)
        cache.observe(id: id, payload: packet, rssi: -30, now: 10)
        XCTAssertEqual(cache.visible(at: 12).first?.tag, "42CD")
        cache.observe(id: id, payload: changed, rssi: -70, now: 20)
        XCTAssertTrue(cache.visible(at: 20).isEmpty)
    }
}
