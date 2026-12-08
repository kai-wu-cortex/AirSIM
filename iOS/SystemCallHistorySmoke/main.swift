import Foundation
// Only the platform reason enum is substituted; the production session and
// CallRecord identity/slot policy are compiled unchanged by the runner.
enum CXCallEndedReason { case failed, remoteEnded, answeredElsewhere }
// PRODUCTION_MODELS
// PRODUCTION_SESSION
// PRODUCTION_CONTROLLER
var checks = 0
func check(_ condition: @autoclosure () -> Bool, _ label: String) {
    checks += 1
    precondition(condition(), label)
}
let uuid = UUID(), now = Date()
var session = SystemCallHistorySession(uuid: uuid, direction: "outgoing", number: "10000")
session.bindOutgoingTarget(agentID: "redmi", slotIndex: nil)
var failure = session.ended(at: now, reason: .failed, answerAccepted: false)
check(failure.sourceAgentID == "redmi", "preflight failure retains selected device")
check(failure.physicalSIMSlotIndex == nil, "unknown SIM stays unknown")
check(failure.state == "failed", "failed attempt not a connected call")
check(failure.connectedAt == nil, "does not invent connection")
check(failure.id != "callkit:\(uuid.uuidString.lowercased())", "failure has scoped identity")
session.bindOutgoingTarget(agentID: "redmi", slotIndex: 1)
session.bindOutgoingTarget(agentID: "other", slotIndex: 0)
failure = session.ended(at: now, reason: .failed, answerAccepted: false)
check(failure.sourceAgentID == "redmi", "device change cannot retarget captured attempt")
check(failure.slotIndex == 1, "device change cannot overwrite SIM")
session.bindOutgoingTarget(agentID: "redmi", slotIndex: -1)
check(session.slotIndex == 1, "unknown slot cannot erase confirmed slot")
var observed = CallRecord(id: "device-call", index: 0, direction: "outgoing", state: "active", number: "10000", startedAt: now, updatedAt: now, endedAt: nil, missed: false, slotIndex: 1)
session.observe(observed, agentID: "redmi")
let ended = session.ended(at: now, reason: .remoteEnded, answerAccepted: false)
check(ended.sourceCallID == "device-call", "backend identity replaces provisional identity")
check(ended.connectedAt != nil, "actual active state provides connection evidence")
session.observe(observed, agentID: "other")
check(session.agentID == "redmi", "foreign observation rejected")
var incoming = SystemCallHistorySession(uuid: UUID(), direction: "incoming", number: "10000")
incoming.bindOutgoingTarget(agentID: "wrong", slotIndex: 0)
check(incoming.agentID == nil, "outgoing binding never touches incoming")
var unknown = SystemCallHistorySession(uuid: UUID(), direction: "outgoing", number: "10000")
unknown.bindOutgoingTarget(agentID: "", slotIndex: 1)
check(unknown.agentID == nil, "empty device is not identity evidence")
let old = unknown.ended(at: now, reason: .failed, answerAccepted: false)
check(old.sourceAgentID == nil, "truly unknown source remains unknown")
let controller = Controller()
controller.currentUUID = uuid
controller.historySession = SystemCallHistorySession(uuid: uuid, direction: "outgoing", number: "10000")
controller.bindOutgoingHistory(systemUUID: UUID(), agentID: "wrong", slotIndex: 0)
check(controller.historySession?.agentID == nil, "stale async result rejected")
controller.bindOutgoingHistory(systemUUID: uuid, agentID: "redmi", slotIndex: 1)
check(controller.historySession?.agentID == "redmi", "matching UUID binds source")
controller.currentUUID = UUID()
controller.bindOutgoingHistory(systemUUID: uuid, agentID: "wrong", slotIndex: 0)
check(controller.historySession?.agentID == "redmi", "old UUID cannot update new system call")
print("SystemCallHistorySmoke passed: \(checks) checks")
