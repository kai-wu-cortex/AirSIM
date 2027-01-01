import Foundation

var checks = 0
func check(_ value: @autoclosure () -> Bool, _ why: String) {
    checks += 1
    guard value() else { fatalError(why) }
}
func release(_ tag: String, _ asset: String, draft: Bool = false, beta: Bool = false,
             host: String = "https://github.com/kai-wu-cortex/AirSIM/releases/download") -> AppRelease {
    AppRelease(tag_name: tag, draft: draft, prerelease: beta,
        assets: [.init(name: asset, browser_download_url: "\(host)/\(tag)/\(asset)")], body: "notes")
}
check(AppReleasePolicy.needsNotes(installed: "0.9.8#92", seen: nil), "first install notes missing")
check(!AppReleasePolicy.needsNotes(installed: "0.9.8#92", seen: "0.9.8#92"), "notes repeated")
check(AppReleasePolicy.needsNotes(installed: "0.9.8#93", seen: "0.9.8#92"), "new build notes missing")
let now = Date(timeIntervalSince1970: 100_000)
check(AppReleasePolicy.checkDue(lastAttempt: nil, now: now, manual: false, checking: false), "initial check")
check(!AppReleasePolicy.checkDue(lastAttempt: now, now: now.addingTimeInterval(1), manual: false, checking: false), "no polling")
check(AppReleasePolicy.checkDue(lastAttempt: now, now: now.addingTimeInterval(86_400), manual: false, checking: false), "daily check")
check(AppReleasePolicy.checkDue(lastAttempt: now, now: now, manual: true, checking: false), "manual check")
check(!AppReleasePolicy.checkDue(lastAttempt: nil, now: now, manual: true, checking: true), "single-flight check")
check(!AppReleasePolicy.checkDue(lastAttempt: now.addingTimeInterval(1), now: now, manual: false, checking: false), "clock rollback")
let stable = release("v0.10.0", "AirSIM-iOS-0.10.0-build100-sideload-unsigned.ipa")
let old = release("v0.9.8", "AirSIM-iOS-0.9.8-build92-unsigned.ipa")
let agent = release("v9.0.0", "airsim-avf-agent_9.0.0-1_arm64.deb")
let android = release("v8.0.0", "AirSIM-Android-Standalone-8.0.0.apk")
let draft = release("v7.0.0", "AirSIM-iOS-7.0.0-build105-unsigned.ipa", draft: true)
let beta = release("v6.0.0", "AirSIM-iOS-6.0.0-build106-unsigned.ipa", beta: true)
let found = AppReleasePolicy.select([agent, android, old, stable, draft, beta], installed: "0.9.8", build: 92)
check(found?.version == "0.10.0", "numeric order/platform/stable filtering")
check(found?.page.absoluteString == "https://github.com/kai-wu-cortex/AirSIM/releases/tag/v0.10.0", "canonical page")
check(AppReleasePolicy.select([old], installed: "0.9.8", build: 94) == nil, "no build downgrade")
let rebuild = release("v0.9.8", "AirSIM-iOS-0.9.8-build95-unsigned.ipa")
check(AppReleasePolicy.select([rebuild], installed: "0.9.8", build: 94)?.build == 95, "same version newer build")
let hotfix = release("v0.9.8.1", "AirSIM-iOS-0.9.8-build95-sideload-unsigned.ipa")
check(AppReleasePolicy.select([hotfix], installed: "0.9.8", build: 94)?.build == 95,
      "app hotfix tag must recognize unchanged iOS marketing version with a new build")
check(AppReleasePolicy.select([hotfix], installed: "0.9.8", build: 94)?.page.absoluteString
      == "https://github.com/kai-wu-cortex/AirSIM/releases/tag/v0.9.8.1", "hotfix must link its real release")
check(AppReleasePolicy.select([rebuild], installed: "unknown", build: 94) == nil, "unknown installed version")
check(AppReleasePolicy.select([release("v1.0.0", "AirSIM-iOS-0.9.8-build99-unsigned.ipa")], installed: "0.9.8", build: 92) == nil, "tag/asset mismatch")
check(AppReleasePolicy.select([release("v1.0.0", "AirSIM-iOS-1.0.0-build99-unsigned.ipa", host: "https://evil.invalid")], installed: "0.9.8", build: 92) == nil, "untrusted host")
check(AppReleasePolicy.select([release("v1.0.0", "AirSIM-iOS-1.0.0-build90-unsigned.ipa")], installed: "0.9.8", build: 92) == nil, "known lower build")
let pendingAsset = AppRelease(tag_name: "v1.0.0", draft: false, prerelease: false,
    assets: [.init(name: "AirSIM-iOS-1.0.0-build100-unsigned.ipa", browser_download_url:
        "https://github.com/kai-wu-cortex/AirSIM/releases/download/v1.0.0/AirSIM-iOS-1.0.0-build100-unsigned.ipa", state: "starter")], body: nil)
check(AppReleasePolicy.select([pendingAsset], installed: "0.9.8", build: 92) == nil, "unfinished upload must not be offered")
do {
    _ = try JSONDecoder().decode([AppRelease].self, from: Data("{\"message\":\"API rate limit exceeded\"}".utf8))
    check(false, "GitHub error object must not parse as no updates")
} catch { check(true, "error rejected") }
print("AppReleasePolicy: \(checks) checks passed")

// Exercise persistent side effects and transport failures, not view/source text.
let suite = "AirSIM.UpdateTests.\(UUID().uuidString)"
let defaults = UserDefaults(suiteName: suite)!
let seenKey = "airsim.app-update.notes-seen"
await MainActor.run {
    let clean = AppUpdateController(defaults: defaults, installed: "0.9.8", build: 92,
                                    permitsExternalUpdates: false)
    check(clean.needsNotes, "first launch shows the bundled overview even without external update checks")
    check(defaults.string(forKey: seenKey) == nil, "an interrupted presentation must not mark the overview seen")
    defaults.set("0.9.8#92", forKey: seenKey)
    let upgrading = AppUpdateController(defaults: defaults, installed: "0.9.8", build: 92)
    check(upgrading.needsNotes, "old carousel acknowledgement must not suppress the new overview")
    check(defaults.string(forKey: seenKey) == "0.9.8#92", "only explicit acknowledgement can replace the previous marker")
}
var requests = 0
let controller = await MainActor.run {
    AppUpdateController(defaults: defaults, installed: "0.9.8", build: 92, now: { now }, fetch: {
        requests += 1; return [stable]
    })
}
await MainActor.run {
    check(controller.needsNotes, "notes pending before actual display")
    controller.acknowledgeNotes()
    check(!controller.needsNotes, "acknowledged notes remain pending")
    check(defaults.string(forKey: seenKey) == "0.9.8#92#overview", "overview marker includes version and build")
    check(AppUpdateController(defaults: defaults, installed: "0.9.9", build: 92).needsNotes,
          "new marketing version must show its own overview")
    check(!AppUpdateController(defaults: defaults, installed: "0.9.8", build: 92).needsNotes,
          "acknowledgement must survive process recreation")
    check(AppUpdateController(defaults: defaults, installed: "0.9.8", build: 93).needsNotes,
          "new build must show notes despite same marketing version")
}
let result = await controller.check(manual: false)
check(result?.candidate?.build == 100, "transport result not surfaced")
_ = await controller.check(manual: false)
check(requests == 1, "repeated foreground requests")
_ = await controller.check(manual: true)
check(requests == 2, "manual check must bypass cooldown")
await MainActor.run { controller.acknowledgeUpdate(result!.candidate!) }
let pending = controller.pendingUpdate
check(pending == nil, "same update must not be automatically repeated")
let failingSuite = "AirSIM.UpdateTests.\(UUID().uuidString)"
let failingDefaults = UserDefaults(suiteName: failingSuite)!
let failure = await MainActor.run {
    AppUpdateController(defaults: failingDefaults, installed: "0.9.8", build: 92, now: { now }, fetch: {
        throw URLError(.notConnectedToInternet)
    })
}
let failed = await failure.check(manual: true)
check(failed != nil && failed?.candidate == nil && failed?.message.contains("失败") == true,
      "offline failure must not claim latest version")
let automaticRetry = await failure.check(manual: false)
check(automaticRetry == nil, "failure must not trigger foreground request storm")

// A suspended real controller operation proves coalescing while transport is in flight.
let concurrentSuite = "AirSIM.UpdateTests.\(UUID().uuidString)"
let concurrentDefaults = UserDefaults(suiteName: concurrentSuite)!
var waiting: CheckedContinuation<[AppRelease], Never>?
let concurrent = await MainActor.run {
    AppUpdateController(defaults: concurrentDefaults, installed: "0.9.8", build: 92, now: { now }, fetch: {
        await withCheckedContinuation { waiting = $0 }
    })
}
let inFlight = Task { await concurrent.check(manual: false) }
for _ in 0..<10_000 { if waiting != nil { break }; await Task.yield() }
check(waiting != nil, "fixture transport did not enter")
let duplicate = await concurrent.check(manual: true)
check(duplicate == nil && concurrent.checking, "manual duplicate must join/skip while checking")
waiting!.resume(returning: [stable])
let completed = await inFlight.value
check(completed?.candidate?.build == 100 && !concurrent.checking, "single in-flight result missing")
var inbox = AppUpdateResultInbox()
inbox.receive(completed!) // Transport returned after a call began.
check(inbox.takeIfIdle(isActive: true, callBusy: true, hasModal: false) == nil,
      "late manual result must not cover a call")
check(inbox.takeIfIdle(isActive: false, callBusy: false, hasModal: false) == nil,
      "manual result must not present in background")
check(inbox.takeIfIdle(isActive: true, callBusy: false, hasModal: true) == nil,
      "manual result must wait for another sheet")
check(inbox.takeIfIdle(isActive: true, callBusy: false, hasModal: false)?.candidate?.build == 100,
      "delayed result must survive call/background/modal and show once idle")
check(inbox.takeIfIdle(isActive: true, callBusy: false, hasModal: false) == nil,
      "manual result must not be shown twice")
let storeSuite = "AirSIM.UpdateTests.Store.\(UUID().uuidString)"
check(AppUpdateChannel.isAppStoreDistribution(channel: "appstore"), "explicit App Store channel")
for channel: String? in [nil, "", "sideload", "$(AIRSIM_DISTRIBUTION_CHANNEL)"] {
    check(!AppUpdateChannel.isAppStoreDistribution(channel: channel), "legacy/self-signed builds keep external update policy")
}
let storeDefaults = UserDefaults(suiteName: storeSuite)!
var storeRequests = 0
let storeController = await MainActor.run {
    AppUpdateController(defaults: storeDefaults, installed: "0.9.8", build: 209,
                        now: { now }, permitsExternalUpdates: false, fetch: {
        storeRequests += 1
        return [stable]
    })
}
let automaticStoreResult = await storeController.check(manual: false)
let manualStoreResult = await storeController.check(manual: true)
check(automaticStoreResult == nil, "App Store foreground must not offer external updates")
check(manualStoreResult?.candidate == nil && manualStoreResult?.message.contains("App Store") == true,
      "App Store manual check must direct users to the store without an IPA candidate")
check(storeRequests == 0, "App Store distribution must never fetch external releases")
check(storeDefaults.object(forKey: "airsim.app-update.attempt") == nil,
      "disabled external checking must not write a fetch attempt")
storeDefaults.removePersistentDomain(forName: storeSuite)
defaults.removePersistentDomain(forName: suite)
failingDefaults.removePersistentDomain(forName: failingSuite)
concurrentDefaults.removePersistentDomain(forName: concurrentSuite)

// Android companion releases are not gated by the iOS App Store update policy.
let apk = release("v0.9.8.29", "AirSIM-Android-Standalone-0.9.8.29.apk")
let nextAPK = release("v0.9.8.30", "AirSIM-Android-Standalone-0.9.8.30.apk")
let androidCandidate = AndroidStandaloneReleasePolicy.select(apk)!
check(androidCandidate.version == "0.9.8.29", "real published Android asset format")
check(androidCandidate.download.lastPathComponent == "AirSIM-Android-Standalone-0.9.8.29.apk", "standalone download URL")
check(androidCandidate.page.lastPathComponent == "v0.9.8.29", "version-specific release notes")
for invalid in [
    release("v0.9.8.29", "AirSIM-Android-AVF-0.9.8.29.apk"),
    release("v0.9.8.29", "AirSIM-Android-Standalone-0.9.8.28.apk"),
    release("v0.9.8.29", "AirSIM-Android-Standalone-0.9.8.29.apk", draft: true),
    release("v0.9.8.29", "AirSIM-Android-Standalone-0.9.8.29.apk", beta: true),
    release("v0.9.8.29", "AirSIM-iOS-0.9.8-build208-unsigned.ipa"),
    release("v0.9.8.29", "AirSIM-Android-Standalone-0.9.8.29.apk", host: "https://evil.invalid")
] { check(AndroidStandaloneReleasePolicy.select(invalid) == nil, "invalid Android candidate rejected") }
for url in [
    androidCandidate.download.absoluteString + "?download=1",
    androidCandidate.download.absoluteString + "#fragment",
    androidCandidate.download.absoluteString.replacingOccurrences(of: "https:", with: "http:"),
    androidCandidate.download.absoluteString.replacingOccurrences(of: "github.com/", with: "github.com:444/"),
    androidCandidate.download.absoluteString.replacingOccurrences(of: "github.com/", with: "user@github.com/"),
    androidCandidate.download.absoluteString.replacingOccurrences(of: "kai-wu-cortex", with: "someone-else")
] {
    let altered = AppRelease(tag_name: apk.tag_name, draft: false, prerelease: false,
        assets: [.init(name: apk.assets[0].name, browser_download_url: url)], body: nil)
    check(AndroidStandaloneReleasePolicy.select(altered) == nil, "APK URL trust boundary")
}
let unfinishedAPK = AppRelease(tag_name: apk.tag_name, draft: false, prerelease: false,
    assets: [.init(name: apk.assets[0].name, browser_download_url: apk.assets[0].browser_download_url, state: "starter")], body: nil)
check(AndroidStandaloneReleasePolicy.select(unfinishedAPK) == nil, "unfinished APK rejected")
let ambiguousAPK = AppRelease(tag_name: apk.tag_name, draft: false, prerelease: false,
    assets: [apk.assets[0], apk.assets[0]], body: nil)
check(AndroidStandaloneReleasePolicy.select(ambiguousAPK) == nil, "ambiguous APK rejected")
let androidSuite = "AirSIM.AndroidUpdateTests.\(UUID().uuidString)"
let androidDefaults = UserDefaults(suiteName: androidSuite)!
var androidRequests = 0
var newest = apk
var androidFetchFails = false
let companion = await MainActor.run {
    AppUpdateController(defaults: androidDefaults, installed: "0.9.8", build: 212,
        now: { now }, permitsExternalUpdates: false, fetch: { fatalError("iOS external update should remain disabled") },
        fetchAndroid: { androidRequests += 1; if androidFetchFails { throw URLError(.notConnectedToInternet) }; return newest })
}
await companion.checkAndroid(manual: false)
check(companion.latestAndroidRelease == androidCandidate, "App Store channel can discover companion APK")
check(companion.pendingAndroidRelease == androidCandidate, "first official APK announcement queued")
await companion.checkAndroid(manual: false)
check(androidRequests == 1, "Android foreground checks throttled")
await companion.acknowledgeAndroidRelease(androidCandidate)
await companion.checkAndroid(manual: true)
check(companion.pendingAndroidRelease == nil && androidRequests == 2, "same release announced only once")
let restoredCompanion = await MainActor.run { AppUpdateController(defaults: androidDefaults, fetchAndroid: { apk }) }
check(restoredCompanion.latestAndroidRelease == androidCandidate, "validated download cached across restart")
check(restoredCompanion.pendingAndroidRelease == nil, "ack survives process restart")
newest = nextAPK
await companion.checkAndroid(manual: true)
check(companion.pendingAndroidRelease?.version == "0.9.8.30", "next GitHub release queues a new announcement")
await companion.setAndroidReminders(false)
check(companion.pendingAndroidRelease == nil, "disabled reminders clear pending announcement")
let requestsBeforeDisabled = androidRequests
await companion.checkAndroid(manual: false)
check(androidRequests == requestsBeforeDisabled, "disabled automatic checks do not fetch")
await companion.checkAndroid(manual: true)
check(androidRequests == requestsBeforeDisabled + 1 && companion.pendingAndroidRelease == nil,
      "manual download discovery works with reminders off")
await companion.setAndroidReminders(true)
check(companion.pendingAndroidRelease?.version == "0.9.8.30", "enabling reminders restores unseen release")
androidFetchFails = true
await companion.checkAndroid(manual: true)
check(companion.androidStatus.contains("失败"), "network failure is not reported as up to date")
check(companion.latestAndroidRelease?.version == "0.9.8.30", "offline download cache retained")
let failureRequestCount = androidRequests
await companion.checkAndroid(manual: false)
check(androidRequests == failureRequestCount, "failed automatic checks throttled")
androidFetchFails = false
newest = release("v0.9.8.31", "AirSIM-Android-AVF-0.9.8.31.apk")
await companion.checkAndroid(manual: true)
check(companion.latestAndroidRelease == nil && companion.pendingAndroidRelease == nil,
      "latest release without standalone does not offer stale or AVF APK")
check(companion.androidStatus.contains("暂无"), "missing APK explained")
check(androidDefaults.data(forKey: "airsim.android-update.cached-release") == nil, "obsolete cache removed")
let androidConcurrentSuite = "AirSIM.AndroidConcurrent.\(UUID().uuidString)"
let androidConcurrentDefaults = UserDefaults(suiteName: androidConcurrentSuite)!
var androidContinuation: CheckedContinuation<AppRelease, Error>?
var concurrentAndroidRequests = 0
let androidConcurrent = await MainActor.run {
    AppUpdateController(defaults: androidConcurrentDefaults, fetchAndroid: {
        concurrentAndroidRequests += 1
        return try await withCheckedThrowingContinuation { androidContinuation = $0 }
    })
}
let androidTask = Task { await androidConcurrent.checkAndroid(manual: false) }
for _ in 0..<100 where androidContinuation == nil { try await Task.sleep(nanoseconds: 1_000_000) }
check(androidContinuation != nil, "Android fixture request started")
await androidConcurrent.checkAndroid(manual: true)
check(concurrentAndroidRequests == 1, "concurrent manual and automatic check single flight")
androidTask.cancel()
androidContinuation?.resume(returning: apk)
await androidTask.value
check(androidConcurrent.latestAndroidRelease == nil, "cancelled request cannot publish stale result")
check(androidConcurrentDefaults.object(forKey: "airsim.android-update.attempt") == nil, "cancelled check retryable")
check(!androidConcurrent.androidChecking, "cancellation releases in-flight state")
androidDefaults.removePersistentDomain(forName: androidSuite)
androidConcurrentDefaults.removePersistentDomain(forName: androidConcurrentSuite)

print("App updates including lifecycle: \(checks) checks passed")
