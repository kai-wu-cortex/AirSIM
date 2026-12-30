import AVFoundation
import SwiftUI
import VisionKit

/// Scanner and manual input share the same parser. Nothing leaves the phone until
/// the user confirms the exact server origin. No URL handlers or clipboard reads.
struct PrivateRelaySettings: View {
    @ObservedObject private var controller = PrivateRelayController.shared
    let pureLocal: Bool
    let blocked: Bool
    let signaling: Bool
    let enableSignaling: () -> Void
    let didChange: () -> Void
    @State private var busy = false
    @State private var scanning = false
    @State private var manual = false
    @State private var raw = ""
    @State private var preview: PrivateRelayInvite?
    @State private var message: String?
    @State private var confirmRestore = false

    var body: some View {
        Section {
            RelayPathMonitor(controller: controller, pureLocal: pureLocal, signaling: signaling, busy: busy || blocked) { enabled in
                perform { try await controller.setWake(enabled) }
            }
        }
        Section {
            if controller.hasDeferredRevocations {
                Text("原自建服务器已停止投递。旧唤醒授权待撤销，开启云端连接后会在前台重试。授权最长 30 天到期。")
                    .font(.footnote).foregroundStyle(.secondary)
                Button("重试撤销旧授权") { perform { try await controller.retryRevocations() } }
            }
            if controller.isSelected {
                if let profile = controller.profile {
                    LabeledContent("自建服务器", value: profile.origin)
                        .accessibilityIdentifier("relay.private.origin")
                    if profile.restoring == true {
                        Text("恢复尚未完成，已暂停自动同步。请将关联的安卓手机连接到同一 Wi-Fi 后重试。")
                            .font(.footnote).foregroundStyle(.secondary)
                    } else if profile.pending {
                        Button("重试同步到安卓") { install(nil) }
                    } else {
                        if profile.agents.isEmpty {
                            Text("服务器已配置。请在设备列表添加新版 Android Standalone，配对时开启云端连接。")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                        if !signaling {
                            Button("恢复自建 Relay 连接") { enableSignaling() }
                        }
                        if controller.relayWakeConfirmed == false && profile.wakeEnabled {
                            Text("中继未确认唤醒，请关闭后重新开启。")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                        if profile.wake != nil && !profile.wakeEnabled {
                            Button(profile.wake?.retiring == true ? "重试撤销唤醒" : "取消未完成的唤醒授权") {
                                perform { try await controller.setWake(false) }
                            }
                        }
                    }
                    Button(profile.restoring == true ? "重试恢复原来的 Relay" : "恢复原来的 Relay", role: .destructive) { confirmRestore = true }
                        .confirmationDialog("恢复之前的服务器和短信密钥？请确保关联的安卓手机都在同一 Wi-Fi。", isPresented: $confirmRestore, titleVisibility: .visible) {
                            Button("恢复原配置", role: .destructive) {
                                perform { try await controller.restore(); didChange() }
                            }
                        }
                } else {
                    Text("请解锁 iPhone 后重新打开设置以读取密钥。")
                }
            } else {
                Button {
                    Task {
                        guard DataScannerViewController.isSupported,
                              await AVCaptureDevice.requestAccess(for: .video), DataScannerViewController.isAvailable else {
                            message = "相机不可用，请粘贴服务器生成的配置链接。"
                            manual = true
                            return
                        }
                        scanning = true
                    }
                } label: { Label("扫描自建 Relay 二维码", systemImage: "qrcode.viewfinder") }
                .accessibilityIdentifier("relay.private.scan")
                .sheet(isPresented: $scanning) {
                    NavigationStack {
                        RelayQRScanner { value in
                            scanning = false
                            if let value { parse(value) }
                            else { message = "无法启动扫描，请粘贴配置链接。"; manual = true }
                        }
                        .navigationTitle("扫描自建 Relay")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar { ToolbarItem(placement: .cancellationAction) {
                            Button("取消") { scanning = false }
                        } }
                    }
                }
                DisclosureGroup("粘贴配置链接", isExpanded: $manual) {
                    SecureField("airsim://relay/v1?…", text: $raw)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .accessibilityIdentifier("relay.private.link")
                    Button("检查配置") { parse(raw); raw = "" }.disabled(raw.isEmpty)
                }
                if let preview {
                    LabeledContent("将连接到", value: preview.origin)
                    let fresh = controller.canConfigureBeforePairing
                    Text(fresh ? "确认你信任此服务器。将开启自建 Relay，随后请添加安卓手机。官方唤醒默认关闭。" :
                         "确认你信任此服务器。将通过同一 Wi-Fi 同步已配对且允许云端连接的 Standalone 手机。官方唤醒默认关闭。")
                        .font(.footnote).foregroundStyle(.secondary)
                    Button(fresh ? "确认配置，稍后添加设备" : signaling ? "确认并同步" : "开启自建 Relay 并同步") {
                        install(preview, beforePairing: fresh)
                    }
                        .accessibilityIdentifier("relay.private.apply")
                    Button("取消", role: .cancel) { self.preview = nil }
                }
            }
            if busy { ProgressView("正在验证配置…") }
            if let message { Text(message).font(.footnote).foregroundStyle(.secondary) }
        } header: {
            Text("自建 Relay")
        } footer: {
            Text(controller.isSelected
                ? "开启官方唤醒后，官方网关仅代发加密事件与通知。通话音频仍由自建服务器转发。"
                : "在服务器运行部署命令，5 分钟内扫描二维码。已配对的新版安卓手机请先连接到同一 Wi-Fi。")
        }
        .disabled(blocked || busy)

        // Reading a local template is safe even when changing the Relay is blocked.
        Section {
            PrivateRelayDeploymentBox()
        } footer: {
            Text("复制后粘贴给能操作服务器的 AI 助手。提示词不包含你的配置，复制不会启动部署。")
        }
    }

    private func parse(_ value: String) {
        preview = nil
        message = nil
        do { preview = try PrivateRelayInvite(value); manual = false }
        catch { message = error.localizedDescription }
    }

    private func install(_ invite: PrivateRelayInvite?, beforePairing: Bool = false) {
        perform {
            try await controller.install(invite, beforePairing: beforePairing)
            preview = nil
            didChange()
        }
    }

    private func perform(_ operation: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true
        message = nil
        Task { @MainActor in
            defer { busy = false }
            do { try await operation() }
            catch let failure as PrivateRelayError { message = failure.localizedDescription }
            catch { message = "未完成配置，请检查手机连接、Relay 地址和证书后重试。" }
        }
    }
}

private struct PrivateRelayDeploymentBox: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var expanded = false
    @State private var copiedAt: Date?

    private var actions: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
            : AnyLayout(HStackLayout(spacing: 8))
        return layout {
            Button {
                expanded.toggle()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: expanded ? "chevron.up" : "chevron.down")
                        .accessibilityHidden(true)
                    Text(expanded ? "收起" : "展开全文")
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityIdentifier("relay.private.prompt.expand")
            if !typeSize.isAccessibilitySize { Spacer(minLength: 0) }
            Button {
                UIPasteboard.general.string = PrivateRelayDeploymentPrompt.text
                copiedAt = Date()
                UIAccessibility.post(notification: .announcement, argument: "已复制完整部署提示词")
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: copiedAt == nil ? "doc.on.doc" : "checkmark")
                        .accessibilityHidden(true)
                    Text(copiedAt == nil ? "复制提示词" : "已复制全文")
                }
                .fontWeight(.semibold)
                .frame(minHeight: 30)
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
            .accessibilityHint("复制全部内容，无需先展开")
            .accessibilityIdentifier("relay.private.prompt.copy")
            .task(id: copiedAt) {
                guard copiedAt != nil else { return }
                do { try await Task.sleep(nanoseconds: 2_500_000_000) } catch { return }
                copiedAt = nil
            }
        }
        .font(.subheadline)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("AI 一键部署自建 Relay", systemImage: "sparkles")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            // Keep both actions in reach when the long instructions expand.
            actions
            Text(verbatim: PrivateRelayDeploymentPrompt.text)
                .font(.subheadline)
                .lineLimit(expanded ? nil : 3)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(Color(uiColor: .tertiarySystemFill), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .accessibilityIdentifier("relay.private.prompt.text")
        }
        .padding(.vertical, 4)
    }
}

private struct RelayQRScanner: UIViewControllerRepresentable {
    let result: (String?) -> Void
    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        var result: ((String?) -> Void)?
        init(_ result: @escaping (String?) -> Void) { self.result = result }

        func dataScanner(_ dataScanner: DataScannerViewController, didAdd addedItems: [RecognizedItem],
                         allItems: [RecognizedItem]) {
            for item in addedItems {
                guard case .barcode(let code) = item, let text = code.payloadStringValue else { continue }
                dataScanner.stopScanning()
                finish(text)
                return
            }
        }

        func dataScanner(_ dataScanner: DataScannerViewController, becameUnavailableWithError error: DataScannerViewController.ScanningUnavailable) {
            finish(nil)
        }

        func finish(_ text: String?) { let action = result; result = nil; action?(text) }
    }

    func makeCoordinator() -> Coordinator { Coordinator(result) }
    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])],
                            recognizesMultipleItems: false, isHighlightingEnabled: true)
        scanner.delegate = context.coordinator
        Task { @MainActor [weak scanner, coordinator = context.coordinator] in
            do { try scanner?.startScanning() } catch { coordinator.finish(nil) }
        }
        return scanner
    }
    func updateUIViewController(_ controller: DataScannerViewController, context: Context) {}
    static func dismantleUIViewController(_ controller: DataScannerViewController, coordinator: Coordinator) {
        coordinator.result = nil
        controller.stopScanning()
    }
}
