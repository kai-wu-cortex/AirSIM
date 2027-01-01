import Foundation
import Combine

struct AppUpdateResult {
    let message: String
    let candidate: AppUpdateCandidate?
}

struct AppUpdateResultInbox {
    private var pending: AppUpdateResult?
    mutating func receive(_ result: AppUpdateResult) { pending = result }
    mutating func takeIfIdle(isActive: Bool, callBusy: Bool, hasModal: Bool) -> AppUpdateResult? {
        guard isActive, !callBusy, !hasModal else { return nil }
        defer { pending = nil }
        return pending
    }
}

@MainActor
final class AppUpdateController: ObservableObject {
    @Published private(set) var checking = false
    @Published private(set) var status = "尚未检查应用更新"
    @Published private(set) var pendingUpdate: AppUpdateCandidate?
    @Published private(set) var needsNotes: Bool
    @Published private(set) var androidChecking = false
    @Published private(set) var androidStatus = "尚未检查安卓端版本"
    @Published private(set) var latestAndroidRelease: AndroidStandaloneRelease?
    @Published private(set) var pendingAndroidRelease: AndroidStandaloneRelease?
    @Published private(set) var androidRemindersEnabled: Bool
    private let fetchAndroid: () async throws -> AppRelease
    let installed: String
    let build: Int
    private let defaults: UserDefaults
    private let permitsExternalUpdates: Bool
    private let fetch: () async throws -> [AppRelease]
    private let now: () -> Date

    init(defaults: UserDefaults = .standard,
         installed: String = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "",
         build: Int = Int(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "") ?? 0,
         now: @escaping () -> Date = Date.init,
         permitsExternalUpdates: Bool = !AppUpdateChannel.isAppStoreDistribution,
         fetch: @escaping () async throws -> [AppRelease] = AppReleaseClient.fetch,
         fetchAndroid: @escaping () async throws -> AppRelease = AppReleaseClient.fetchLatest) {
        self.defaults = defaults; self.installed = installed; self.build = build
        self.now = now; self.fetch = fetch
        self.permitsExternalUpdates = permitsExternalUpdates
        self.fetchAndroid = fetchAndroid
        androidRemindersEnabled = defaults.object(forKey: "airsim.android-update.reminders") as? Bool ?? true
        needsNotes = AppReleasePolicy.needsNotes(installed: Self.notesID(installed, build),
            seen: defaults.string(forKey: "airsim.app-update.notes-seen"))
        if let data = defaults.data(forKey: "airsim.android-update.cached-release"),
           let release = try? JSONDecoder().decode(AppRelease.self, from: data),
           let candidate = AndroidStandaloneReleasePolicy.select(release) {
            latestAndroidRelease = candidate
            androidStatus = "上次检查的正式版本：\(candidate.version)"
            pendingAndroidRelease = androidRemindersEnabled
                && defaults.string(forKey: "airsim.android-update.notified") != candidate.identity ? candidate : nil
        }
    }

    func setAndroidReminders(_ enabled: Bool) {
        androidRemindersEnabled = enabled
        defaults.set(enabled, forKey: "airsim.android-update.reminders")
        pendingAndroidRelease = enabled ? latestAndroidRelease.flatMap {
            defaults.string(forKey: "airsim.android-update.notified") == $0.identity ? nil : $0
        } : nil
    }

    func acknowledgeAndroidRelease(_ release: AndroidStandaloneRelease) {
        defaults.set(release.identity, forKey: "airsim.android-update.notified")
        if pendingAndroidRelease == release { pendingAndroidRelease = nil }
    }

    /// Companion Android APK discovery is independent of the iOS distribution
    /// channel. It never downloads, installs, or offers an external iOS update.
    func checkAndroid(manual: Bool) async {
        guard manual || androidRemindersEnabled,
              AppReleasePolicy.checkDue(lastAttempt: defaults.object(forKey: "airsim.android-update.attempt") as? Date,
                now: now(), manual: manual, checking: androidChecking) else { return }
        androidChecking = true
        defaults.set(now(), forKey: "airsim.android-update.attempt")
        defer { androidChecking = false }
        do {
            let release = try await fetchAndroid()
            try Task.checkCancellation()
            let candidate = AndroidStandaloneReleasePolicy.select(release)
            latestAndroidRelease = candidate
            pendingAndroidRelease = androidRemindersEnabled ? candidate.flatMap {
                defaults.string(forKey: "airsim.android-update.notified") == $0.identity ? nil : $0
            } : nil
            if let candidate {
                // Cache only validated release metadata; no paired-device data.
                let cached = AppRelease(tag_name: release.tag_name, draft: false, prerelease: false,
                    assets: release.assets.filter { $0.browser_download_url == candidate.download.absoluteString }, body: nil)
                defaults.set(try JSONEncoder().encode(cached), forKey: "airsim.android-update.cached-release")
                androidStatus = "最新正式发布：\(candidate.version)"
            } else {
                defaults.removeObject(forKey: "airsim.android-update.cached-release")
                androidStatus = "最新正式 Release 暂无可用的 Standalone 安装包，请稍后重试。"
            }
        } catch is CancellationError {
            // Keep a cancelled check retryable on the next foreground entry.
            defaults.removeObject(forKey: "airsim.android-update.attempt")
        } catch {
            if Task.isCancelled {
                defaults.removeObject(forKey: "airsim.android-update.attempt")
                return
            }
            androidStatus = "检查安卓更新失败，请稍后重试；已保存的下载地址可能不是最新版。"
        }
    }

    // This overview replaces the old carousel, including on development
    // installs that still share the previous marketing and build versions.
    private static func notesID(_ version: String, _ build: Int) -> String {
        "\(version)#\(build)#overview"
    }

    func acknowledgeNotes() {
        defaults.set(Self.notesID(installed, build), forKey: "airsim.app-update.notes-seen")
        needsNotes = false
    }
    func acknowledgeUpdate(_ candidate: AppUpdateCandidate) {
        defaults.set(candidate.identity, forKey: "airsim.app-update.notified")
        if pendingUpdate == candidate { pendingUpdate = nil }
    }
    func check(manual: Bool) async -> AppUpdateResult? {
        guard permitsExternalUpdates else {
            pendingUpdate = nil
            status = "请在 App Store 或 TestFlight 中检查更新。"
            return manual ? AppUpdateResult(message: status, candidate: nil) : nil
        }
        guard AppReleasePolicy.checkDue(lastAttempt: defaults.object(forKey: "airsim.app-update.attempt") as? Date,
            now: now(), manual: manual, checking: checking) else { return nil }
        checking = true
        defaults.set(now(), forKey: "airsim.app-update.attempt") // Failures are throttled too.
        defer { checking = false }
        do {
            let releases = try await fetch()
            try Task.checkCancellation()
            let candidate = AppReleasePolicy.select(releases, installed: installed, build: build)
            pendingUpdate = candidate.flatMap {
                defaults.string(forKey: "airsim.app-update.notified") == $0.identity ? nil : $0
            }
            status = candidate.map { "发现应用新版 \($0.version)（\($0.build)）" }
                ?? "未发现比当前更新的公开应用版本"
            return AppUpdateResult(message: status, candidate: candidate)
        } catch is CancellationError {
            return nil
        } catch {
            if Task.isCancelled { return nil }
            status = "检查失败，请检查网络或稍后重试；这不表示当前已是最新版。"
            return AppUpdateResult(message: status, candidate: nil)
        }
    }
}

enum AppReleaseClient {
    static func fetch() async throws -> [AppRelease] {
        let data = try await fetchData(path: "releases?per_page=100")
        return try await Task.detached(priority: .utility) {
            try JSONDecoder().decode([AppRelease].self, from: data)
        }.value
    }
    static func fetchLatest() async throws -> AppRelease {
        let data = try await fetchData(path: "releases/latest")
        return try JSONDecoder().decode(AppRelease.self, from: data)
    }
    private static func fetchData(path: String) async throws -> Data {
        let url = URL(string: "https://api.github.com/repos/kai-wu-cortex/AirSIM/\(path)")!
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        request.setValue("AirSIM-App-Update", forHTTPHeaderField: "User-Agent")
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForResource = 20
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let (stream, response) = try await session.bytes(for: request)
        guard let response = response as? HTTPURLResponse, response.statusCode == 200,
              response.url?.host == "api.github.com" else { throw URLError(.badServerResponse) }
        var data = Data()
        for try await byte in stream {
            guard data.count < 4 * 1_024 * 1_024 else { throw URLError(.dataLengthExceedsMaximum) }
            data.append(byte)
        }
        return data
    }
}
