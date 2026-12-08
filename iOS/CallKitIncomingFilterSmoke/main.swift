import Foundation

// CallKit is unavailable to native macOS executables. These are platform input
// fixtures from CXError.h; the iOS XCTest suite uses the real SDK declarations.
private let CXErrorDomainIncomingCall = "com.apple.CallKit.error.incomingcall"
private enum CXErrorCodeIncomingCallError {
    enum Code: Int {
        case unknown = 0, unentitled = 1, filteredByDoNotDisturb = 3, filteredByBlockList = 4
    }
}
private struct CXCallUpdate {}

// PRODUCTION_POLICY

@MainActor
enum PushDiagnostics {
    static func record(_ message: String, error: Error? = nil, fields: [String: String] = [:]) {}
}

@MainActor
private class HandlerProbe {
    var failures = [String]()
    func callKitDidFail(_ message: String) { failures.append(message) }
}

// Contacts and Watch are platform boundaries; filtering fixtures supply no
// number/name. The iOS caller-name suite exercises their real presentation types.
@MainActor
private final class AppModel: HandlerProbe {
    let contacts = ContactStore()
}
private struct ContactStore {
    struct Contact { let name: String }
    func contact(for number: String) -> Contact? { nil }
    static func normalized(_ value: String) -> String { value.filter(\.isNumber) }
}
private enum CallerNumber { static func display(_ value: String) -> String { value } }
private struct IncomingPush { var isVirtual = false }
@MainActor
private final class WatchCallCoordinator {
    static let shared = WatchCallCoordinator()
    func publishIncoming(_ call: IncomingPush, callerName: String) {
        fatalError("Filter fixtures must not publish caller details")
    }
}

@MainActor
private final class ProviderProbe {
    func reportCall(with uuid: UUID, updated update: CXCallUpdate) {
        fatalError("Filter fixtures must not update a system call")
    }
    func reportNewIncomingCall(with uuid: UUID, update: CXCallUpdate, completion: (Error?) -> Void) {
        fatalError("Smoke tests must never reach a real system presentation")
    }
}

@MainActor
private final class IncomingReportHarness {
    typealias RequiredSystemReporter = (UUID, CXCallUpdate, @escaping (Error?) -> Void) -> Void
    var currentUUID: UUID? = UUID()
    var currentDirection: String? = "incoming"
    var currentNumber: String?
    var currentState: String? = "incoming"
    var currentIncomingPush: IncomingPush?
    var incomingCallerName: String?
    var reportedCallerName: String?
    var callerNameTask: Task<Void, Never>?
    var callerNameResolver: ((String) async -> String?)?
    var callerDetailsReporter: ((UUID, CXCallUpdate) -> Void)?
    var incomingReportRequested = false
    var incomingReportFailed = false
    var incomingReportError: Error?
    var systemCallReported = false
    var incomingSystemReporter: RequiredSystemReporter?
    var incomingCallReporter: RequiredSystemReporter?
    var incomingReportCompletions = [(Error?) -> Void]()
    let provider = ProviderProbe()
    var handler: HandlerProbe? = HandlerProbe()
    var entitlementChecks = 0
    var resets = 0
    var reports = 0
    var completions = 0
    func update(number: String?, callerName: String?, genericHandle: Bool) -> CXCallUpdate { CXCallUpdate() }
    func debugLog(_ message: String) {}
    func disableCallKitIfUnentitled(_ error: Error) -> Bool { entitlementChecks += 1; return false }
    func resetCurrentCall() { resets += 1; currentUUID = nil }

    func submit(_ error: Error?) async -> Error? {
        incomingSystemReporter = { [weak self] _, _, done in self?.reports += 1; done(error) }
        return await withCheckedContinuation { continuation in
            incomingReportCompletions.append { [weak self] result in
                self?.completions += 1; continuation.resume(returning: result)
            }
            reportIncomingIfNeeded(number: nil, callerName: nil, source: "test")
        }
    }

    // PRODUCTION_REPORT
}

@main
struct FilterChecks {
    @MainActor static func main() async {
        for code in [CXErrorCodeIncomingCallError.Code.filteredByDoNotDisturb, .filteredByBlockList] {
            let report = IncomingReportHarness(), identity = report.currentUUID
            let error = NSError(domain: CXErrorDomainIncomingCall, code: code.rawValue)
            let result = await report.submit(error)
            precondition((result as NSError?) == error)
            precondition(report.handler?.failures.isEmpty == true, "System filtering must not present a failure alert")
            precondition(report.suppressesInAppIncomingRingtone, "Never bypass Focus or the block list")
            precondition(!report.systemCallReported && !report.incomingReportFailed)
            precondition(report.currentUUID == identity && report.resets == 0, "Filtering is not a remote hangup")
            precondition(report.entitlementChecks == 0, "Filtering must not disable CallKit globally")
            precondition(report.reports == 1 && report.completions == 1)
            precondition(report.incomingReportCompletions.isEmpty)
        }
        let realFailures = [
            NSError(domain: CXErrorDomainIncomingCall, code: CXErrorCodeIncomingCallError.Code.unknown.rawValue),
            NSError(domain: CXErrorDomainIncomingCall, code: CXErrorCodeIncomingCallError.Code.unentitled.rawValue),
            NSError(domain: "not-callkit", code: CXErrorCodeIncomingCallError.Code.filteredByDoNotDisturb.rawValue),
            NSError(domain: "not-callkit", code: CXErrorCodeIncomingCallError.Code.filteredByBlockList.rawValue),
        ]
        for error in realFailures {
            let report = IncomingReportHarness()
            let result = await report.submit(error)
            precondition((result as NSError?) == error)
            precondition(report.handler?.failures.count == 1, "Real failures must remain visible")
            precondition(report.handler?.failures.first?.hasPrefix("系统来电界面启动失败：") == true)
            precondition(report.incomingReportFailed && !report.suppressesInAppIncomingRingtone)
            precondition(report.reports == 1 && report.completions == 1)
        }
        let success = IncomingReportHarness()
        let result = await success.submit(nil)
        precondition(result == nil && success.systemCallReported)
        precondition(success.handler?.failures.isEmpty == true)
        precondition(success.suppressesInAppIncomingRingtone)
        precondition(success.reports == 1 && success.completions == 1)
        print("CallKit incoming-filter checks passed: 7 production report outcomes; 40 assertions")
    }
}
