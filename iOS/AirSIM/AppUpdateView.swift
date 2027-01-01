import SwiftUI
import CoreImage.CIFilterBuiltins

enum AppUpdatePresentation: Identifiable {
    case notes
    case result(AppUpdateResult)
    case android(AndroidStandaloneRelease)
    var id: String {
        switch self { case .notes: return "notes"; case .result: return "result"; case .android: return "android" }
    }
}

enum AppUpdateChannel {
    // Explicit distribution configuration, permanent for the shipped binary.
    // Not based on reviewer identity, remote flags or the time of review.
    static var isAppStoreDistribution: Bool {
        isAppStoreDistribution(channel: Bundle.main.object(forInfoDictionaryKey: "AirSIMDistributionChannel") as? String)
    }
    static func isAppStoreDistribution(channel: String?) -> Bool { channel == "appstore" }
    static var isTestFlight: Bool {
        Bundle.main.appStoreReceiptURL?.lastPathComponent == "sandboxReceipt"
            && Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision") == nil
    }
    static var title: String {
        if isTestFlight { return "TestFlight" }
        return isAppStoreDistribution ? "App Store" : "自签／侧载或其他安装渠道"
    }
}

struct AppUpdateSheet: View {
    let presentation: AppUpdatePresentation
    @ObservedObject var updates: AppUpdateController
    @Environment(\.dismiss) private var dismiss
    @State private var destination: Destination?

    private enum Destination: Int, Identifiable {
        case android, sponsor
        var id: Int { rawValue }
    }

    var body: some View {
        Group {
            switch presentation {
            case .notes:
                WhatsNewView(
                    version: AppInformation.version, english: L10n.effectiveLanguage == .en,
                    onContinue: {
                        updates.acknowledgeNotes()
                        dismiss()
                    },
                    onDownload: { destination = .android },
                    onSupport: { destination = .sponsor }
                )
                .sheet(item: $destination) { item in
                    NavigationStack {
                        Group {
                            switch item {
                            case .android: AndroidStandaloneDownloadView(updates: updates)
                            case .sponsor: SponsorView()
                            }
                        }
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                Button(L10n.effectiveLanguage == .en ? "Done" : "完成") { destination = nil }
                                    .accessibilityIdentifier("onboarding.sheet.done")
                            }
                        }
                    }
                }
            case .android(let release):
                NavigationStack {
                    AndroidStandaloneDownloadView(updates: updates, announcement: release)
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                Button("知道了") {
                                    updates.acknowledgeAndroidRelease(release)
                                    dismiss()
                                }
                            }
                        }
                }
            case .result(let result):
                NavigationStack {
                    List {
                        Section { Text(result.message) }
                        if let candidate = result.candidate {
                            Section("公开版本 \(candidate.version)（\(candidate.build)）") {
                                Text(candidate.notes.isEmpty ? "请查看发布页中的更新说明。" : candidate.notes)
                                    .textSelection(.enabled)
                                Link("查看 GitHub 发布说明", destination: candidate.page)
                            }
                            Section("如何更新") {
                                Text(AppUpdateChannel.isTestFlight
                                    ? "请打开 TestFlight 查看此 App 是否已有可用构建。GitHub 发布不代表 Apple 已处理完成或测试者可更新。"
                                    : "GitHub IPA 需要侧载工具重新签名后安装，不能直接安装。使用 TestFlight 的用户请在 TestFlight 中检查。")
                                Text("不会自动下载安装，也不会更改配对、通话或 AVF Agent。")
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .navigationTitle("应用更新")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("知道了") {
                                if let candidate = result.candidate { updates.acknowledgeUpdate(candidate) }
                                dismiss()
                            }
                        }
                    }
                }
            }
        }
        .interactiveDismissDisabled()
    }
}

struct AndroidStandaloneDownloadView: View {
    @ObservedObject var updates: AppUpdateController
    var announcement: AndroidStandaloneRelease? = nil
    @State private var copied = false
    private var release: AndroidStandaloneRelease? { announcement ?? updates.latestAndroidRelease }
    private var downloadURL: URL { release?.download ?? AndroidStandaloneReleasePolicy.latestPage }

    var body: some View {
        List {
            Section {
                Label("AirSIM Android Standalone", systemImage: "iphone.and.arrow.right.inward")
                    .font(.headline)
                Text("在安卓手机上安装独立版，再返回 AirSIM 完成配对。")
                if let release { LabeledContent("正式发布版本", value: release.version) }
                Text(updates.androidStatus).font(.footnote).foregroundStyle(.secondary)
            } header: { Text(announcement == nil ? "安卓端下载" : "安卓新版已发布") }
            Section {
                AndroidDownloadQRCodeView(url: downloadURL, isDirectDownload: release != nil)
                    .id(downloadURL)
            } header: { Text("安卓手机扫码下载") }
            Section {
                Link(destination: downloadURL) {
                    Label(release == nil ? "打开 GitHub 最新发布页" : "下载 Standalone APK", systemImage: "arrow.down.circle")
                }
                Button {
                    UIPasteboard.general.url = downloadURL
                    copied = true
                } label: {
                    Label(copied ? "已复制下载地址" : "复制下载地址", systemImage: "doc.on.doc")
                }
                ShareLink(item: downloadURL) { Label("分享给安卓手机", systemImage: "square.and.arrow.up") }
                if let release { Link("查看此版本发布说明", destination: release.page) }
                Text("APK 需要在安卓手机上打开安装。请先对照安卓端的当前版本，测试版可能高于公开版本。发布页中请选择文件名含 Standalone 的 APK。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section {
                Toggle("提醒安卓端新版本", isOn: Binding(get: { updates.androidRemindersEnabled },
                    set: { updates.setAndroidReminders($0) }))
                Button(updates.androidChecking ? "正在检查安卓更新…" : "检查安卓更新") {
                    Task { await updates.checkAndroid(manual: true) }
                }.disabled(updates.androidChecking)
                if announcement == nil, let pending = updates.pendingAndroidRelease {
                    Button("此版本已知晓") { updates.acknowledgeAndroidRelease(pending) }
                }
            } footer: {
                Text("打开或回到 AirSIM 时检查 GitHub 正式 Release，自动检查最多每天一次，同一版本只提醒一次。此提示不代表已核实每台安卓手机的安装版本；不会自动安装。")
            }
        }
        .navigationTitle("安卓下载与更新")
        .navigationBarTitleDisplayMode(.inline)
        .task { await updates.checkAndroid(manual: false) }
        .onChange(of: downloadURL) { _ in copied = false }
    }
}


/// Local rendering keeps the encoded address identical to the download/share actions.
/// Integer scaling and a white quiet zone keep the code scannable in either theme.
enum AndroidDownloadQRCode {
    static func image(for url: URL) -> CGImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(url.absoluteString.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 8, y: 8))
        return CIContext().createCGImage(scaled, from: scaled.extent)
    }
}

private struct AndroidDownloadQRCodeView: View {
    let url: URL
    let isDirectDownload: Bool
    @State private var code: CGImage?
    @State private var rendered = false

    var body: some View {
        VStack(spacing: 12) {
            if let code {
                Image(decorative: code, scale: 1)
                    .resizable()
                    .interpolation(.none)
                    .aspectRatio(1, contentMode: .fit)
                    .frame(maxWidth: 240)
                    .padding(20)
                    .background(.white, in: RoundedRectangle(cornerRadius: 16))
                    .accessibilityHidden(true)
            } else if rendered {
                Label("二维码暂时无法生成，请使用下方下载地址。", systemImage: "qrcode")
                    .foregroundStyle(.secondary)
            } else {
                ProgressView("正在生成二维码…")
                    .frame(height: 240)
            }
            Text(isDirectDownload ? "用安卓手机相机或扫码工具扫描，下载 Standalone APK。"
                                  : "扫码打开 GitHub 最新发布页，选择 Standalone APK 下载。")
                .font(.subheadline)
                .multilineTextAlignment(.center)
            Text("如果扫码工具无法下载，请选择在浏览器中打开。")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .task(id: url) {
            code = AndroidDownloadQRCode.image(for: url)
            rendered = true
        }
    }
}
