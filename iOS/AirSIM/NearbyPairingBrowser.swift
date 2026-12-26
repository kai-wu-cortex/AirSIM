import Combine
import CoreBluetooth
import Foundation

/// A short-lived routing hint, never an identity or proof of consent.
struct NearbyPairingDevice: Identifiable, Equatable, Sendable {
    let id: UUID
    let tag: String
    let hosts: [String]
    let port: UInt16
    let rssi: Int

    /// Android scan response: version, big-endian port, Wi-Fi/hotspot IPv4 slots,
    /// then the first two bytes of the pairing session UUID. Only slot 2 may be empty.
    static func decode(id: UUID, payload: Data, rssi: Int) -> Self? {
        guard payload.count == 13, payload.first == 1, (-126 ... -1).contains(rssi) else { return nil }
        let bytes = Array(payload)
        let port = UInt16(bytes[1]) << 8 | UInt16(bytes[2])
        guard port != 0 else { return nil }
        var hosts: [String] = []
        for offset in [3, 7] {
            let octets = bytes[offset..<(offset + 4)]
            if offset == 7 && octets.allSatisfy({ $0 == 0 }) { break }
            // BLE cannot opt into VPN, custom subnets or public direct routes.
            let a = bytes[offset], b = bytes[offset + 1]
            guard a == 10 || (a == 172 && (16...31).contains(b)) || (a == 192 && b == 168) else { return nil }
            let host = octets.map(String.init).joined(separator: ".")
            if !hosts.contains(host) { hosts.append(host) }
        }
        return Self(id: id, tag: String(format: "%02X%02X", bytes[11], bytes[12]),
                    hosts: hosts, port: port, rssi: rssi)
    }
}

/// RSSI is noisy. Require a stronger signal for entry than for staying on screen.
/// Use monotonic timestamps so clock adjustments cannot keep a stale address alive.
struct NearbyPairingCache {
    private struct Entry {
        var device: NearbyPairingDevice
        var seen: TimeInterval
    }
    private var entries: [UUID: Entry] = [:]
    private static let lifetime: TimeInterval = 6

    mutating func observe(id: UUID, payload: Data, rssi: Int, now: TimeInterval) {
        guard let candidate = NearbyPairingDevice.decode(id: id, payload: payload, rssi: rssi) else { return }
        if let previous = entries[id], previous.seen > now { return }
        var strength = rssi
        if let previous = entries[id], now - previous.seen < Self.lifetime,
           previous.device.tag == candidate.tag {
            strength = (previous.device.rssi * 2 + rssi) / 3
            if strength < -75 { entries[id] = nil; return }
        } else {
            entries[id] = nil
            guard rssi >= -65 else { return }
        }
        let device = NearbyPairingDevice(id: id, tag: candidate.tag, hosts: candidate.hosts,
                                         port: candidate.port, rssi: strength)
        entries[id] = Entry(device: device, seen: now)
    }

    mutating func visible(at now: TimeInterval) -> [NearbyPairingDevice] {
        entries = entries.filter { now - $0.value.seen < Self.lifetime }
        return entries.values.map(\.device).sorted {
            if $0.rssi != $1.rssi { return $0.rssi > $1.rssi }
            return $0.id.uuidString < $1.id.uuidString
        }
    }
}

/// Foreground only. This central has no restoration identifier, never connects
/// to peripherals and never stops or changes the VoBLE call radio's scan.
@MainActor
final class NearbyPairingBrowser: NSObject, ObservableObject {
    @Published private(set) var devices: [NearbyPairingDevice] = []
    @Published private(set) var stateText = ""
    private static let service = CBUUID(string: "7E57A110-CCCF-4DBB-8F7C-65A9CAAD4F51")
    private var central: CBCentralManager?
    private var cache = NearbyPairingCache()
    private var ticker: Task<Void, Never>?
    private var english: Bool { L10n.effectiveLanguage == .en }

    deinit { ticker?.cancel() }

    func start() {
        guard central == nil, NSClassFromString("XCTestCase") == nil,
              ProcessInfo.processInfo.environment["AIRSIM_UI_EMPTY_PAIRING"] != "1" else { return }
        stateText = english ? "Checking Bluetooth…" : "正在检查蓝牙…"
        central = CBCentralManager(delegate: self, queue: .main, options: [
            CBCentralManagerOptionShowPowerAlertKey: false
        ])
    }

    func stop() {
        central?.delegate = nil
        if let central, central.isScanning { central.stopScan() }
        central = nil
        resetResults()
        stateText = ""
    }

    func restart() {
        stop()
        start()
    }

    private func resetResults() {
        ticker?.cancel()
        ticker = nil
        cache = NearbyPairingCache()
        devices = []
    }

    private func refresh() {
        let next = cache.visible(at: ProcessInfo.processInfo.systemUptime)
        if devices != next { devices = next }
    }
}

extension NearbyPairingBrowser: @preconcurrency CBCentralManagerDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        guard self.central === central else { return }
        resetResults()
        switch central.state {
        case .poweredOn:
            stateText = english ? "Looking for nearby Android phones…" : "正在发现附近的安卓手机…"
            central.scanForPeripherals(withServices: [Self.service], options: [
                CBCentralManagerScanOptionAllowDuplicatesKey: true
            ])
            // Coalesce repeated advertisements instead of animating every RSSI sample.
            ticker = Task { [weak self] in
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
                    guard !Task.isCancelled, let self else { return }
                    self.refresh()
                }
            }
        case .unauthorized:
            stateText = english ? "Allow Bluetooth for AirSIM in Settings." : "请在系统设置中允许 AirSIM 使用蓝牙。"
        case .poweredOff:
            stateText = english ? "Turn on Bluetooth to find nearby phones." : "打开蓝牙即可发现附近的手机。"
        case .unsupported:
            stateText = english ? "Bluetooth unavailable. Try Wi-Fi discovery." : "此设备不支持蓝牙发现，请使用局域网发现。"
        default:
            stateText = english ? "Waiting for Bluetooth…" : "正在等待蓝牙就绪…"
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        guard self.central === central, central.state == .poweredOn, central.isScanning,
              let values = advertisementData[CBAdvertisementDataServiceDataKey] as? [CBUUID: Data],
              let payload = values[Self.service] else { return }
        cache.observe(id: peripheral.identifier, payload: payload, rssi: RSSI.intValue,
                      now: ProcessInfo.processInfo.systemUptime)
    }
}
