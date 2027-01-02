import AVFoundation
import SwiftUI
import VisionKit

/// Scanner and manual input share the same parser. Nothing leaves the phone until
/// the user confirms the exact server origin. No URL handlers or clipboard reads.
struct PrivateRelaySettings<Standard: View>: View {
    @ObservedObject private var controller = PrivateRelayController.shared
    @Binding var gatewayEdit: WakeGatewayEdit?
    let pureLocal: Bool
    let blocked: Bool
    let signaling: Bool
    let enableSignaling: () -> Void
    let didChange: () -> Void
    @ViewBuilder let standard: () -> Standard
    @State private var busy = false
    @State private var editingID: String?
    @State private var message: String?
    // A Form may retain its offscreen rows. Give every new setup its own
    // editor so a discarded invite cannot reappear after a quick off/on.
    @State private var setupID: UUID?
    private var settingUp: Bool { setupID != nil }
    @State private var confirmRestore = false
    @State private var confirmResume = false
    @State private var confirmForget = false

    private var canEditGateway: Bool {
        controller.gatewayLoaded && !blocked && !busy && editingID == nil
            && (!controller.isSelected || controller.active != nil)
    }

    private func editGateway() {
        guard canEditGateway else { return }
        message = nil
        gatewayEdit = WakeGatewayEdit(deviceID: controller.active?.deviceID, custom: controller.customGateway)
    }

    var body: some View {
        modeSection
        if !controller.isSelected && settingUp {
            serverConfiguration
            deployment
        } else {
            Section {
                RelayPathMonitor(controller: controller, pureLocal: pureLocal, signaling: signaling, busy: busy || blocked) { enabled in
                    perform { try await controller.setWake(enabled) }
                }
            }
            if controller.isSelected {
                serverConfiguration
                deployment
            } else {
                standard()
            }
        }
        if controller.hasDeferredRevocations {
            recovery
        }
    }

    // The setup draft never selects an unverified server. The controller is
    // the only source of the committed mode, including incomplete migrations.
    private var modeSection: some View {
        Section {
            Toggle(isOn: Binding(get: { controller.isSelected || settingUp }, set: selectMode)) {
                Label(L10n.t("使用自建 Relay"), systemImage: "server.rack")
            }
            .accessibilityIdentifier("relay.private.enabled")
            .disabled(blocked || busy || (controller.isSelected && controller.profile == nil)
                      || controller.profile?.replacement != nil)
            .confirmationDialog("切回普通 Relay？", isPresented: $confirmRestore, titleVisibility: .visible) {
                Button("切回普通 Relay") { restore() }
                Button("取消", role: .cancel) {}
            } message: {
                Text("请让关联的安卓手机连接同一 Wi-Fi。将恢复原来的服务器、短信密钥和云端通知设置，并停用自建唤醒。自建连接保存在本机，以后可免扫码开启。")
            }
            .confirmationDialog("重新连接已保存的自建 Relay？", isPresented: $confirmResume, titleVisibility: .visible) {
                Button("连接并同步") {
                    perform {
                        try await controller.resumeSavedRelay()
                        didChange()
                    }
                }
                Button("扫描其他配置") { setupID = UUID() }
                Button("取消", role: .cancel) {}
            } message: {
                Text("将连接到 \(controller.savedOrigin ?? "")。已配对的安卓手机需在同一 Wi-Fi。唤醒默认关闭。")
            }
            if !controller.isSelected, !settingUp, controller.savedOrigin != nil {
                Button("忘记已保存的自建 Relay", role: .destructive) { confirmForget = true }
                    .disabled(busy || blocked)
                    .confirmationDialog("忘记后需重新扫码，当前普通 Relay 不受影响。", isPresented: $confirmForget,
                                        titleVisibility: .visible) {
                        Button("忘记自建 Relay", role: .destructive) {
                            perform { try controller.forgetSavedRelay() }
                        }
                    }
            }
            if controller.profile?.restoring == true {
                Button("重试切回普通 Relay") { restore() }.disabled(busy || blocked)
            }
            if busy { ProgressView("正在更新配置…") }
            if let message { Text(message).font(.footnote).foregroundStyle(.secondary) }
        } footer: {
            Text(L10n.t(modeNote)).accessibilityIdentifier("relay.private.modeNote")
        }
    }

    private var modeNote: String {
        if pureLocal { return "纯本地模式已阻止云端连接。关闭纯本地模式后可切换 Relay。" }
        if controller.profile?.replacement != nil { return "请先完成或撤销正在进行的更换，再切回普通 Relay。" }
        if controller.profile?.restoring == true { return "切换尚未完成。请让所有关联的安卓手机连接同一 Wi-Fi 后重试。" }
        if controller.isSelected {
            if controller.active == nil { return "自建 Relay 尚未就绪，普通 Relay 已暂停。" }
            if !signaling { return "已选择自建 Relay，云端通知已关闭。可在下方恢复连接。" }
            return "云端通话和短信使用自建服务器。需要锁屏提醒时，可单独开启唤醒。"
        }
        if settingUp { return "等待扫码或粘贴配置。确认前保留普通 Relay 的设置。" }
        if !signaling { return "已选择普通 Relay，云端通知已关闭。仅在使用自己的服务器时打开此开关。" }
        return "普通 Relay 自带推送。仅在使用自己的服务器时打开此开关。"
    }

    private func selectMode(_ enabled: Bool) {
        guard !blocked, !busy else { return }
        message = nil
        if enabled {
            if controller.savedOrigin != nil { confirmResume = true }
            else { setupID = UUID() }
        } else if controller.isSelected {
            confirmRestore = true
        } else {
            setupID = nil
        }
    }

    private func restore() {
        perform {
            try await controller.restore(keepingIdentity: true)
            editingID = nil
            setupID = nil
            didChange()
        }
    }

    private var serverConfiguration: some View {
        Section {
            if let profile = controller.profile {
                RelayAddressRow(title: profile.replacement == nil ? "自建 Relay 地址" : "原自建 Relay 地址",
                                address: profile.origin, symbol: "server.rack")
                    .accessibilityIdentifier("relay.private.origin")
                profileActions(profile)
            } else if controller.isSelected {
                Text("请解锁 iPhone 后重新打开设置以读取密钥。")
            } else {
                editor(for: nil).id(setupID)
            }
            if !controller.gatewayLoaded {
                Text("无法读取保存的唤醒网关，请解锁 iPhone 后重试。").font(.footnote).foregroundStyle(.secondary)
            }
            WakeGatewayRow(gateway: controller.wakeGateway, custom: controller.customGateway != nil,
                           origin: controller.active?.origin, paused: pureLocal || !signaling,
                           blocked: blocked || busy, canEdit: canEditGateway, edit: editGateway)
                .id(controller.wakeGateway)
                .id(controller.active?.deviceID)
        } header: {
            Text(L10n.t("服务器配置"))
        } footer: {
            Text(controller.isSelected
                ? "网关地址需与自建 Relay 的 WAKE_GATEWAY_URL 一致。检查连接只验证服务是否可达，锁屏提醒还需开启上方的唤醒开关。"
                : "自建 Relay 的配置码有效期为 5 分钟。官方唤醒由 AirSIM 开发者维护，按需开启，无需自行部署网关。")
        }
    }

    private var deployment: some View {
        Section {
            PrivateRelayDeploymentBox(gateway: controller.wakeGateway, canEdit: canEditGateway, edit: editGateway)
        } footer: {
            Text("提示词自动填入 App 标识，只附加你选填的公开参数。不会复制配对码或密钥。")
        }
    }

    @ViewBuilder
    private func profileActions(_ profile: PrivateRelayProfile) -> some View {
        Group {
            if let replacement = profile.replacement {
                RelayAddressRow(title: "待确认的新地址", address: replacement.origin, symbol: "arrow.right")
                    .accessibilityIdentifier("relay.private.target")
                Text(profile.wake != nil
                     ? "正在等待关闭原来的唤醒通道。安卓配置未改动，可继续更换或退回，无需重新扫码。"
                     : "更换尚未完成，自动同步已暂停。请让所有关联手机连接同一 Wi-Fi。")
                    .font(.footnote).foregroundStyle(.secondary)
                if signaling {
                    Button("继续更换") { resume(undo: false) }
                        .accessibilityIdentifier("relay.private.resume")
                    Button("退回上一个自建 Relay") { resume(undo: true) }
                        .accessibilityIdentifier("relay.private.undo")
                } else { reconnect }
            } else if profile.restoring == true {
                Text("恢复尚未完成，已暂停自动同步。请将关联的安卓手机连接到同一 Wi-Fi 后重试。")
                    .font(.footnote).foregroundStyle(.secondary)
            } else if profile.pending {
                Button("重试同步到安卓") {
                    perform { try await controller.install(nil); didChange() }
                }
            } else {
                if profile.agents.isEmpty {
                    Text("服务器已配置。请在设备列表添加新版 Android Standalone，配对时开启云端连接。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if !signaling {
                    reconnect
                } else if editingID == profile.deviceID {
                    editor(for: profile.deviceID)
                } else {
                    Button {
                        message = nil
                        editingID = profile.deviceID
                    } label: { Label("更换自建 Relay", systemImage: "arrow.triangle.2.circlepath") }
                    .accessibilityIdentifier("relay.private.replace")
                }
                if let grant = profile.wake, profile.wakeEnabled, controller.gatewayLoaded, grant.gateway != controller.wakeGateway {
                    Text("现有授权仍属于原网关。请先关闭唤醒，确认自建 Relay 已配置新网关，再重新开启。")
                        .font(.footnote).foregroundStyle(.secondary)
                } else if controller.relayWakeConfirmed == false && profile.wakeEnabled {
                    Text("中继未确认唤醒，请关闭后重新开启。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if profile.wake != nil && !profile.wakeEnabled {
                    Button(profile.wake?.retiring == true ? "重试撤销唤醒" : "取消未完成的唤醒授权") {
                        perform { try await controller.setWake(false) }
                    }
                }
            }
        }.disabled(blocked || busy)
    }

    private var reconnect: some View {
        Button("恢复自建 Relay 连接") { enableSignaling() }
    }

    private var recovery: some View {
        Section {
            Text("原自建服务器已停止投递。旧唤醒授权待撤销，开启云端连接后会在前台重试。授权最长 30 天到期。")
                .font(.footnote).foregroundStyle(.secondary)
            Button("重试撤销旧授权") { perform { try await controller.retryRevocations() } }
        }.disabled(blocked || busy)
    }

    private func editor(for source: String?) -> some View {
        PrivateRelayEditor(current: source == nil ? nil : controller.active?.origin,
                           fresh: source == nil && controller.canConfigureBeforePairing,
                           signaling: signaling, cancel: { editingID = nil; message = nil }) { invite, fresh in
            perform {
                if let source {
                    defer { if controller.profile?.replacement != nil { editingID = nil; didChange() } }
                    try await controller.replace(invite, from: source)
                    editingID = nil
                    message = "已更换自建 Relay。如需锁屏提醒，请重新开启唤醒。"
                } else {
                    try await controller.install(invite, beforePairing: fresh)
                }
                didChange()
            }
        }
        .disabled(blocked || busy)
    }

    private func resume(undo: Bool) {
        perform {
            try await controller.resumeReplacement(undo: undo)
            editingID = nil
            if controller.active?.wake?.retiring == true {
                message = "已退回原自建 Relay。请先重试撤销唤醒，再按需开启。"
            } else if controller.active?.wakeEnabled == true {
                message = "已退回原自建 Relay。"
            } else {
                message = "已完成同步。如需锁屏提醒，请重新开启唤醒。"
            }
            didChange()
        }
    }

    private func perform(_ operation: @escaping @MainActor () async throws -> Void) {
        guard !busy, !blocked else { return }
        busy = true
        message = nil
        Task { @MainActor in
            defer {
                if controller.isSelected { setupID = nil }
                busy = false
            }
            do { try await operation() }
            catch let failure as PrivateRelayError { message = failure.localizedDescription }
            catch { message = "未完成配置，请检查手机连接、Relay 地址和证书后重试。" }
        }
    }
}

private struct RelayAddressRow: View {
    let title: String
    let address: String
    let symbol: String

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Label(title, systemImage: symbol).font(.subheadline.weight(.medium))
            // Keep the scheme and host together on compact widths where
            // possible. Larger type and custom hosts may wrap without clipping.
            Text(verbatim: address)
                .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 3)
        .accessibilityElement(children: .combine)
    }
}

struct WakeGatewayEdit: Identifiable {
    let id = UUID()
    let deviceID: String?
    let custom: String?
}

struct WakeGatewayEditor: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var controller: PrivateRelayController
    let edit: WakeGatewayEdit
    @State private var custom: Bool
    @State private var address: String
    @State private var confirming = false
    @State private var saving = false
    @State private var failure: String?

    init(controller: PrivateRelayController, edit: WakeGatewayEdit) {
        self.controller = controller
        self.edit = edit
        _custom = State(initialValue: edit.custom != nil || controller.officialGateway == nil)
        _address = State(initialValue: edit.custom ?? "")
    }

    private var destination: String? {
        custom ? PrivateRelayFormat.enteredGateway(address) : controller.officialGateway
    }

    private var validation: String? {
        if custom && destination == nil { return PrivateRelayError.invalidGateway.localizedDescription }
        if let destination, controller.conflictsWithPrivateRelay(destination) {
            return PrivateRelayError.gatewayConflict.localizedDescription
        }
        return nil
    }

    private var confirmation: String {
        let target = destination.map { "将使用 \($0)。" } ?? "将清除自定义网关。"
        let notice = controller.active?.wake == nil ? "" : "原唤醒授权会被撤销。"
        return target + notice + "保存后唤醒保持关闭，需在云端 Relay 页面手动开启。"
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("网关来源", selection: $custom) {
                        Text("官方默认").tag(false)
                        Text("自定义").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("relay.gateway.source")
                    if custom {
                        TextField("https://wake.example.com", text: $address)
                            .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                            .accessibilityLabel("自定义唤醒网关地址")
                            .accessibilityIdentifier("relay.gateway.address")
                    } else {
                        Text(verbatim: controller.officialGateway ?? "此版本未提供默认网关")
                            .font(.callout.monospacedDigit()).textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } header: {
                    Text("网关地址")
                } footer: {
                    if let validation, !address.isEmpty {
                        Text(validation).foregroundStyle(.red)
                    } else {
                        Text("官方唤醒由 AirSIM 开发者维护。你只需部署自建 Relay。若选择自定义网关，请与中继的 WAKE_GATEWAY_URL 保持一致。")
                    }
                }
                Section {
                    Label("仅使用你信任的网关", systemImage: "lock.shield")
                    Text("开启唤醒后，所选网关会接收这台 iPhone 的推送令牌、DeviceCheck 证明和加密事件。网关需要与 App 匹配的 Apple 推送和设备验证配置。")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                if let failure { Text(failure).foregroundStyle(.red).font(.footnote) }
                if saving { ProgressView("正在更新唤醒网关…") }
            }
            .disabled(saving)
            .navigationTitle("唤醒网关")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }.disabled(saving)
                        .accessibilityIdentifier("relay.gateway.cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(custom ? "保存" : "恢复默认") { confirming = true }
                        .disabled(saving || validation != nil || destination == controller.wakeGateway)
                        .accessibilityIdentifier("relay.gateway.save")
                }
            }
            .interactiveDismissDisabled(saving)
            .alert("确认更改唤醒网关？", isPresented: $confirming) {
                Button("取消", role: .cancel) {}
                Button("确认更改") { save() }
            } message: { Text(confirmation) }
            .onChange(of: custom) { _ in failure = nil }
            .onChange(of: address) { _ in failure = nil }
        }
    }

    private func save() {
        guard !saving, validation == nil else { return }
        let next = custom ? destination : nil
        saving = true
        failure = nil
        Task { @MainActor in
            defer { saving = false }
            do {
                try await controller.changeWakeGateway(next, for: edit.deviceID)
                dismiss()
            } catch { failure = error.localizedDescription }
        }
    }
}

private struct WakeGatewayRow: View {
    let gateway: String?
    let custom: Bool
    let origin: String?
    let paused: Bool
    let blocked: Bool
    let canEdit: Bool
    let edit: () -> Void
    @Environment(\.scenePhase) private var phase
    @State private var checking = false
    @State private var result: PrivateRelayClient.GatewayCheck?
    @State private var checked: Date?

    private var status: String {
        guard gateway != nil else { return "未配置" }
        guard let origin else { return "自建 Relay 未就绪" }
        guard !paused else { return "已暂停" }
        if gateway == origin { return "地址冲突" }
        if checking { return "检查中…" }
        switch result {
        case .none: return "待检查"
        case .missing: return "未配置"
        case .relayUnavailable: return "无法验证自建 Relay"
        case .notAdvertised: return "自建 Relay 未配置唤醒"
        case .mismatch: return "网关地址不匹配"
        case .unavailable: return "网关不可用"
        case .reachable: return "网关可达"
        }
    }

    var body: some View {
        RelayAddressRow(title: custom ? "自定义唤醒网关" : "官方唤醒网关", address: gateway ?? "未配置", symbol: "lock.shield")
            .accessibilityIdentifier("relay.private.gateway")
        Button(action: edit) { Label("编辑唤醒网关", systemImage: "pencil") }
            .accessibilityIdentifier("relay.private.gateway.edit")
            .disabled(!canEdit || checking)
        LabeledContent("网关连接") {
            VStack(alignment: .trailing) {
                Text(status).accessibilityIdentifier("relay.private.gateway.status")
                if let checked, !paused, !checking {
                    Text(checked, style: .time).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        if let origin, let gateway, origin != gateway, !paused {
            Button("检查网关连接") { checking = true }
                .accessibilityIdentifier("relay.private.gateway.check")
                .disabled(blocked || checking)
                .task(id: checking && !blocked && phase == .active) {
                    guard checking, !blocked, phase == .active else { return }
                    let check = try? await PrivateRelayClient().checkGateway(pinned: gateway, origin: origin,
                                                                            bundle: Bundle.main.bundleIdentifier)
                    guard !Task.isCancelled else { return }
                    result = check
                    checked = Date()
                    checking = false
                }
                .onDisappear { checking = false; result = nil; checked = nil }
                .onChange(of: phase) { _ in checking = false; result = nil; checked = nil }
                .onChange(of: blocked) { if $0 { checking = false } }
        }
    }
}

private struct PrivateRelayEditor: View {
    let current: String?
    let fresh: Bool
    let signaling: Bool
    let cancel: () -> Void
    let apply: (PrivateRelayInvite, Bool) -> Void
    @State private var scanning = false
    @State private var manual = false
    @State private var raw = ""
    @State private var address = ""
    @State private var preview: PrivateRelayInvite?
    @State private var message: String?

    var body: some View {
        if current != nil {
            TextField("新服务器 HTTPS 地址（可选）", text: $address)
                .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                .accessibilityIdentifier("relay.private.address")
                .onChange(of: address) { _ in preview = nil; message = nil }
            Text("扫描新服务器的二维码或粘贴配置链接即可带入地址。手动填写时，地址需与配置码一致。")
                .font(.footnote).foregroundStyle(.secondary)
        }
        if let preview {
            RelayAddressRow(title: "将连接到", address: preview.origin, symbol: "server.rack")
                .accessibilityIdentifier("relay.private.preview")
            Text(confirmNote).font(.footnote).foregroundStyle(.secondary)
            Button(confirmTitle) {
                do {
                    try preview.validateDestination(address, replacing: current)
                    apply(preview, fresh)
                } catch { self.preview = nil; message = error.localizedDescription }
            }
            .accessibilityIdentifier("relay.private.apply")
            Button("重新选择") { self.preview = nil; message = nil }
        } else {
            scanButton
            DisclosureGroup(L10n.t("粘贴配置链接"), isExpanded: $manual) {
                SecureField("airsim://relay/v1?…", text: $raw)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .submitLabel(.done)
                    .accessibilityIdentifier("relay.private.link")
                Button("检查配置") { parse(raw) }.disabled(raw.isEmpty)
            }
        }
        if let message { Text(message).font(.footnote).foregroundStyle(.secondary) }
        if current != nil || preview != nil {
            Button("取消", role: .cancel) {
                raw = ""; preview = nil; message = nil; manual = false
                cancel()
            }.accessibilityIdentifier("relay.private.cancel")
        }
    }

    private var confirmTitle: String {
        if current != nil { return "确认更换自建 Relay" }
        if fresh { return "确认配置，稍后添加设备" }
        return signaling ? "确认并同步" : "开启自建 Relay 并同步"
    }

    private var confirmNote: String {
        if current != nil {
            return "请确认你信任新服务器，先补收旧服务器上的短信。所有关联安卓手机需连接同一 Wi-Fi。更换后唤醒将关闭，旧消息队列不会迁移。"
        }
        return fresh ? "确认你信任此服务器。将开启自建 Relay，随后请添加安卓手机。唤醒默认关闭。" :
            "确认你信任此服务器。将通过同一 Wi-Fi 同步已配对且允许云端连接的 Standalone 手机。唤醒默认关闭。"
    }

    private var scanButton: some View {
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
        } label: { Label(L10n.t("扫描自建 Relay 二维码"), systemImage: "qrcode.viewfinder") }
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
    }

    private func parse(_ value: String) {
        raw = ""
        preview = nil
        message = nil
        do {
            let invite = try PrivateRelayInvite(value)
            try invite.validateDestination(address, replacing: current)
            preview = invite
            manual = false
        } catch { message = error.localizedDescription }
    }
}

private struct PrivateRelayDeploymentBox: View {
    let gateway: String?
    let canEdit: Bool
    let edit: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var address = ""
    @State private var includeGateway = false
    @State private var expanded = false
    @State private var copiedAt: Date?

    private func actions(_ prompt: String) -> some View {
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
                UIPasteboard.general.string = prompt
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
        let prompt = PrivateRelayDeploymentPrompt.make(bundleID: Bundle.main.bundleIdentifier, address: address,
                                                        gateway: gateway, includeGateway: includeGateway)
        VStack(alignment: .leading, spacing: 10) {
            Label("AI 一键部署自建 Relay", systemImage: "sparkles")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            Text("复制给能操作你服务器的 AI，部署完成后回到这里扫码。")
                .font(.footnote).foregroundStyle(.secondary)
            DisclosureGroup {
                VStack(alignment: .leading, spacing: 10) {
                    TextField("域名或公网 IPv4，可含端口", text: $address)
                        .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                        .textFieldStyle(.roundedBorder)
                        .accessibilityIdentifier("relay.private.prompt.address")
                    Text("留空由 AI 确认公网地址。指定非默认端口时需已有 HTTPS 反向代理。")
                        .font(.footnote).foregroundStyle(.secondary)
                    Toggle("提示词中包含唤醒网关", isOn: $includeGateway)
                        .accessibilityIdentifier("relay.private.prompt.gateway")
                    if includeGateway {
                        if let gateway {
                            Text(verbatim: gateway).font(.footnote.monospacedDigit())
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Button(gateway == nil ? "设置唤醒网关" : "编辑唤醒网关", action: edit)
                            .disabled(!canEdit)
                            .accessibilityIdentifier("relay.private.prompt.gateway.edit")
                        Text("自动填入本机选定的网关地址。只部署自建 Relay，无需 Apple 密钥。唤醒需在 iPhone 上手动开启。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }.padding(.top, 8)
            } label: {
                Text("指定部署参数（可选）")
                    .frame(minHeight: 44)
                    .accessibilityIdentifier("relay.private.prompt.options")
            }
            .buttonStyle(.borderless)
            if let prompt {
                actions(prompt)
                Text(verbatim: prompt)
                    .font(.subheadline)
                    .lineLimit(expanded ? nil : 3)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .background(Color(uiColor: .tertiarySystemFill), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .accessibilityIdentifier("relay.private.prompt.text")
            } else {
                Text(includeGateway && gateway == nil ? "请先设置唤醒网关，或关闭上方选项。" : "请填写自己服务器的域名或公网 IPv4（可含端口），勿填官方唤醒地址。")
                    .font(.footnote).foregroundStyle(.red)
                    .accessibilityIdentifier("relay.private.prompt.invalid")
            }
        }
        .onChange(of: prompt) { _ in copiedAt = nil }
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
