#!/bin/sh
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
OUT=$(mktemp -d "${TMPDIR:-/tmp}/airsim-device-capacity.XXXXXX")
trap 'rm -rf "$OUT"' EXIT
python3 - "$ROOT" "$OUT" <<'PYCODE'
from pathlib import Path
import sys
root,out=map(Path,sys.argv[1:])
def section(s,a,b): return s[s.index(a):s.index(b,s.index(a))]
a=(root/'AirSIM/VoWLANAuth.swift').read_text()
# Exercise the real persistence code; the endpoint fixture is only a transport value.
(out/'Auth.swift').write_text('import Foundation\nimport CryptoKit\n'+section(a,'struct VoWLANCredential:', 'struct VoWLANSignedRequest:')+section(a,'enum VoWLANAuthError:', 'struct VoWLANRequestSigner:')+a[a.index('struct VoWLANPairingRecord:'):])
(out/'Endpoint.swift').write_text("""import Foundation
struct VoWLANEndpoint: Equatable {
 let host: String; let controlPort: UInt16; let pcmPort: UInt16; let usesTLS: Bool
 init(host: String, controlPort: UInt16, pcmPort: UInt16, usesTLS: Bool = false) throws {
 self.host=host; self.controlPort=controlPort; self.pcmPort=pcmPort; self.usesTLS=usesTLS
 }
}
""")
w=(root/'Shared/AirSIMWidgetSnapshot.swift').read_text()
models=w[:w.index('struct AirSIMWidgetStore')]
s=(root/'Shared/AirSIMLiveActivityShared.swift').read_text()
models+=section(s,'struct AirSIMCallActivityAttributes:', 'enum LiveActivityVisualPolicy').replace(': ActivityAttributes {','{',1)
models+=section(s,'enum LiveActivitySIMNumberPreference {','enum LiveActivitySIMSignalPreference {')
s=(root/'AirSIM/APIModels.swift').read_text()
models+=section(s,'struct CallRecord:', 'struct CallStatus:')
models+=section(s,'struct ModemStatus:', 'struct NetworkTrafficSnapshot:')
models+=section(s,'struct AndroidAgentPresentation:', 'enum ModuleConnectionSummary:')
p=(root/'AirSIM/ConnectionModePreference.swift').read_text()
models+=section(p,'struct PairedAndroidDeviceRecord:', 'enum PairedAndroidDeviceStore')
s=(root/'AirSIM/LiveActivityController.swift').read_text()
models+=section(s,'struct LiveActivityAgentSnapshot:', 'struct LiveActivityEntry {')
(out/'Models.swift').write_text(models)
(out/'main.swift').write_text(r'''
import Foundation
let suite = "AirSIMTests.capacity." + UUID().uuidString
let defaults = UserDefaults(suiteName: suite)!
defer { defaults.removePersistentDomain(forName: suite) }
let epoch = Date(timeIntervalSince1970: 1700000000)
for i in 0..<100 {
 let credential = try VoWLANCredential(secret: Data(repeating: UInt8(i+1), count: 32))
 VoWLANPairingRecordStore.remember(agentID: "agent-\(i)", credential: credential, endpoint: nil,
   deviceName: "Phone \(i)", defaults: defaults, now: epoch.addingTimeInterval(Double(i)))
 let saved = VoWLANPairingRecordStore.records(defaults: defaults)
 precondition(saved.count == i+1, "adding device must not evict an older pairing")
 precondition(Set(saved.map(\.agentID)).count == i+1)
}
let reopened = UserDefaults(suiteName: suite)!
precondition(VoWLANPairingRecordStore.records(defaults: reopened).count == 100)
let rotated = try VoWLANCredential(secret: Data(repeating: 250, count: 32))
VoWLANPairingRecordStore.remember(agentID: "agent-5", credential: rotated, endpoint: nil,
 deviceName: "Renamed", defaults: defaults)
precondition(VoWLANPairingRecordStore.records(defaults: defaults).count == 100)
precondition(VoWLANPairingRecordStore.records(defaults: defaults).first { $0.agentID == "agent-5" }?.deviceName == "Renamed")
VoWLANPairingRecordStore.remove(agentID: "agent-6", defaults: defaults)
precondition(VoWLANPairingRecordStore.records(defaults: defaults).count == 99)
DispatchQueue.concurrentPerform(iterations: 32) { i in
 let credential = try! VoWLANCredential(secret: Data(repeating: UInt8(i+101), count: 32))
 VoWLANPairingRecordStore.remember(agentID: "parallel-\(i)", credential: credential, endpoint: nil,
 deviceName: "Concurrent", defaults: defaults)
}
precondition(VoWLANPairingRecordStore.records(defaults: defaults).count == 131)
let sharedCredential = try VoWLANCredential(secret:Data(repeating:249,count:32))
for id in ["shared-a", "shared-b"] {
 VoWLANPairingRecordStore.remember(agentID:id, credential:sharedCredential, endpoint:nil,deviceName:id,defaults:defaults)
}
let isolated = VoWLANPairingRecordStore.records(defaults:defaults)
precondition(isolated.count == 133 && Set(isolated.map(\.id)).count == 133)
// Old secret-only record IDs still load; updating one device retains its history.
let legacySuite = suite + ".legacy"
let legacyDefaults = UserDefaults(suiteName:legacySuite)!
defer { legacyDefaults.removePersistentDomain(forName:legacySuite) }
let oldRecord = VoWLANPairingRecord(id:"legacy-fingerprint",agentID:"legacy",deviceName:"Old",createdAt:epoch,lastSeenAt:epoch,endpoints:[])
legacyDefaults.set(try JSONEncoder().encode([oldRecord]),forKey:"airsim.vowlan.pairing-records.v1")
VoWLANPairingRecordStore.remember(agentID:"legacy",credential:sharedCredential,endpoint:nil,deviceName:"New",defaults:legacyDefaults)
let migrated = VoWLANPairingRecordStore.records(defaults:legacyDefaults)
precondition(migrated.count == 1 && migrated[0].createdAt == epoch && migrated[0].deviceName == "New")
let agents = (0..<100).map { AndroidAgentPresentation(id:"agent-\($0)", deviceName:"Phone \($0)",
 phoneNumber:nil, agentKind:"standalone", cloudOnline:true, vowlanOnline:false, isCurrent:$0==99) }
let savedDevices = agents.map { PairedAndroidDeviceRecord(id:$0.id,deviceName:$0.deviceName,agentKind:$0.agentKind) }
let visible = AndroidAgentPresentation.retainingSavedDevices(Array(agents.suffix(6)), records:savedDevices)
precondition(visible.count == 100)
precondition(visible.first { $0.id == "agent-0" }?.cloudOnline == false)
precondition(visible.first { $0.id == "agent-99" }?.isCurrent == true)
var currentID: String? = nil
var cycled = Set<String>()
for _ in 0..<agents.count {
 currentID = AndroidAgentCycle.nextID(in:agents,currentID:currentID)
 precondition(currentID != nil)
 cycled.insert(currentID!)
}
precondition(cycled == Set(agents.map(\.id)))
let currentSignals = ["agent-99":[SIMSignalSummary(id:0,title:"SIM 1",signal:nil,phoneNumber:"13800000000")]]
func published(_ snapshot: LiveActivityAgentSnapshot, showNumbers: Bool, privacy: Bool) -> AirSIMCallActivityAttributes.ContentState {
    LiveActivityStateBuilder.make(call:nil, callerName:nil, moduleOnline:true, radio:nil,
                                  agent:snapshot, idleStartedAt:epoch)
        .applyingSIMVisibility(showNumbers:showNumbers, showSignals:true, privacyMode:privacy)
}
for showNumbers in [true, false] {
 var visited: [String] = []
 let size = LiveActivityAgentPaging.capacity(showNumbers:showNumbers, signals:Array(currentSignals.values))
 precondition(size == (showNumbers ? 4 : 6))
 for page in 0..<LiveActivityAgentPaging.pageCount(for: agents.count, pageSize:size) {
    let snapshot = LiveActivityAgentSnapshot(agent:nil, pairedAgentCount:agents.count, agents:agents, currentID:"agent-99",
                                             page:page, signals:currentSignals, showNumbers:showNumbers,
                                             brandID: { $0.id == "agent-99" ? "xiaomi" : "samsung" })
    precondition((snapshot.currentSIMSignals ?? snapshot.agents.first(where: \.isCurrent)?.simSignals)?.first?.phoneNumber == "13800000000")
    precondition(snapshot.page == page && snapshot.pageSize == size)
    precondition(snapshot.agents.count == min(size, agents.count - page * size))
    precondition(snapshot.pairedAgentCount == 100 && snapshot.deviceName == "Phone 99")
    visited += snapshot.agents.map(\.id)
    let data = try JSONEncoder().encode(published(snapshot, showNumbers:showNumbers, privacy:false))
    precondition(data.count < 4096, "100 paired devices must not expand each ActivityKit update")
    let decoded = try JSONDecoder().decode(AirSIMCallActivityAttributes.ContentState.self, from:data)
    precondition(decoded.agentBrandID == "xiaomi")
    precondition(decoded.agents?.allSatisfy { $0.brandID == ($0.id == "agent-99" ? "xiaomi" : "samsung") } == true)
    precondition(decoded.agentsArePage == true && decoded.agents?.map(\.id) == snapshot.agents.map(\.id))
    precondition(decoded.agentPageSize == size)
 }
 precondition(visited == agents.map(\.id), "every device must be reachable through paging")
}
// Every visible device receives its own SIM numbers, even when not selected.
let dualSignals = Dictionary(uniqueKeysWithValues: agents.map { ($0.id, (0..<2).map { SIMSignalSummary(id:$0,title:"SIM \($0+1)",signal:nil,phoneNumber:"1380000000\($0)") }) })
let multi = LiveActivityAgentSnapshot(agent:nil,pairedAgentCount:agents.count,agents:agents,currentID:"agent-99",page:0,signals:dualSignals)
precondition(multi.pageSize == 4 && multi.agents.allSatisfy { $0.simSignals?.count == 2 })
let triple = dualSignals.values.map { $0 + [SIMSignalSummary(id:2,title:"SIM 3",signal:nil,phoneNumber:"13800000002")] }
precondition(LiveActivityAgentPaging.capacity(showNumbers:true, signals:triple) == 4)
precondition(LiveActivityAgentPaging.capacity(showNumbers:false, signals:triple) == 6)
let largestSignals = Dictionary(uniqueKeysWithValues: agents.map { ($0.id, (0..<8).map { SIMSignalSummary(id:$0,title:"SIM \($0+1)",signal:.init(level:4,observedAtMS:Date().timeIntervalSince1970*1000),phoneNumber:String(repeating:"1",count:32)) }) })
for (showNumbers, privacy) in [(true,false),(true,true),(false,false)] {
    let size = LiveActivityAgentPaging.capacity(showNumbers:showNumbers, signals:Array(largestSignals.values))
    var visited: [String] = []
    var maxBytes = 0
    for page in 0..<LiveActivityAgentPaging.pageCount(for:agents.count, pageSize:size) {
        let snapshot = LiveActivityAgentSnapshot(agent:nil, pairedAgentCount:agents.count, agents:agents,
                                                 currentID:"agent-99", page:page, signals:largestSignals, showNumbers:showNumbers,
                                                 brandID: { _ in "motorola" })
        let state = published(snapshot, showNumbers:showNumbers, privacy:privacy)
        let data = try JSONEncoder().encode(state)
        maxBytes = max(maxBytes, data.count)
        precondition(data.count + 100 < 4096, "multi-SIM state exceeds ActivityKit budget at \(data.count) bytes")
        precondition(state.agentPage == page && state.agentPageSize == size)
        let visible = state.agents ?? []
        visited += visible.map(\.id)
        let selected = state.agentSIMSignals ?? visible.first(where: \.isCurrent)?.simSignals
        precondition(selected?.count == 8 && visible.allSatisfy { $0.simSignals?.count == 8 })
        let expected = showNumbers ? (privacy ? "•••• 1111" : String(repeating:"1",count:32)) : nil
        precondition(selected?.allSatisfy { $0.phoneNumber == expected } == true)
    }
    precondition(visited == agents.map(\.id), "dense paging must preserve all device identities in order")
    print("Max multi-SIM ActivityKit bytes:", maxBytes, "page size:", size)
}
let legacy = AirSIMCallActivityAttributes.ContentState(callID:"",number:"",displayName:"",phase:.standby,startedAt:epoch)
let decodedLegacy = try JSONDecoder().decode(AirSIMCallActivityAttributes.ContentState.self, from: JSONEncoder().encode(legacy))
precondition(decodedLegacy.agentsArePage == nil)
var widget = AirSIMWidgetSnapshot.empty
widget.devices = agents.map { .init(id:$0.id,name:$0.deviceName,transport:"cloud",recentlyReachable:true,observedAt:epoch) }
let decodedWidget = try JSONDecoder().decode(AirSIMWidgetSnapshot.self, from: JSONEncoder().encode(widget))
precondition(decodedWidget.devices.count == 100)
print("Device capacity checks passed: 100 pairings, reload, rotation/removal, concurrent updates, complete paging, legacy decoding, widget roundtrip")
''')
PYCODE
xcrun swiftc "$ROOT/Shared/CallerNumber.swift" "$OUT/Auth.swift" "$OUT/Endpoint.swift" "$OUT/Models.swift" "$OUT/main.swift" -o "$OUT/checks"
"$OUT/checks"
