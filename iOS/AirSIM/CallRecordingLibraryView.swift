import AVFoundation
import Combine
import SwiftUI
import UIKit

@MainActor
struct CallRecordingLibraryView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var contacts: ContactStore
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject private var store = CallRecordingStore.shared
    @State private var selection: Playback?
    @State private var editMode: EditMode = .inactive
    @State private var selectedIDs = Set<UUID>()
    @State private var pendingDeletion: Set<UUID>?
    @State private var transfer: RecordingTransfer?
    @State private var operation: Task<Void, Never>?
    @State private var errorMessage: String?

    private struct Playback {
        let id: UUID
        let player: AVAudioPlayer
        var playing = true
    }

    var body: some View {
        library
            .environment(\.editMode, $editMode)
            .toolbar(editMode.isEditing ? .hidden : .automatic, for: .tabBar)
            .toolbar(editMode.isEditing ? .visible : .automatic, for: .bottomBar)
            .navigationTitle(editMode.isEditing
                ? local("已选 \(selectedIDs.count) 段", "\(selectedIDs.count) Selected")
                : local("通话录音", "Call Recordings"))
            .navigationBarTitleDisplayMode(.inline)
            .navigationBarBackButtonHidden(editMode.isEditing)
            .toolbar { editingToolbar }
            .disabled(operation != nil)
            .sheet(item: $transfer) { item in
                RecordingTransferSheet(transfer: item) {
                    errorMessage = local("分享失败，请重试。", "Unable to share. Try again.")
                }
            }
            .onDisappear { stop(); operation?.cancel() }
            .onChange(of: model.recordingPlaybackBlocked) { if $0 { stop() } }
            .onChange(of: scenePhase) { if $0 != .active { stop() } }
            .onChange(of: store.recordings.map(\.id)) { ids in
                if let selection, !ids.contains(selection.id) { stop() }
                selectedIDs.formIntersection(ids)
                if ids.isEmpty { editMode = .inactive }
            }
            .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)
                .receive(on: RunLoop.main)) { _ in stop() }
            .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification)
                .receive(on: RunLoop.main)) { event in
                if let reason = event.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                   reason == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue { stop() }
            }
            .confirmationDialog(deleteTitle, isPresented: Binding(
                get: { pendingDeletion != nil }, set: { if !$0 { pendingDeletion = nil } }
            ), titleVisibility: .visible, presenting: pendingDeletion) { ids in
                Button(local("删除录音", "Delete Recordings"), role: .destructive) { delete(ids) }
                Button(L10n.t("取消"), role: .cancel) {}
            } message: { _ in
                Text(local("仅删除 AirSIM 内的录音，无法恢复。通话记录和已导出的副本会保留。",
                           "This permanently deletes the recordings in AirSIM. Call history and exported copies are kept."))
            }
            .alert(local("通话录音", "Call Recordings"), isPresented: Binding(
                get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } }
            )) {
                Button(local("好", "OK")) {}
            } message: { Text(errorMessage ?? "") }
    }

    private var library: some View {
        List(selection: editMode.isEditing ? $selectedIDs : nil) {
            if store.recordings.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "waveform").font(.largeTitle).foregroundStyle(.secondary)
                    Text(local("暂无通话录音", "No Call Recordings")).font(.headline)
                    Text(local("在 AirSIM 通话接通后，轻点录音按钮即可开始。",
                               "Tap Record during a connected AirSIM call to get started."))
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .padding(.top, 64)
                .listRowBackground(Color.clear)
            } else {
                Section {
                    ForEach(store.recordings) { item in
                        recordingRow(item)
                            .tag(item.id)
                            .swipeActions(allowsFullSwipe: false) {
                                if !editMode.isEditing { deleteButton([item.id]) }
                            }
                    }
                } header: {
                    if model.recordingPlaybackBlocked {
                        Text(local("通话结束后可播放录音", "Playback is available after the call."))
                    }
                } footer: {
                    Text(local("录音保存在本机。导出或分享时只发送 WAV 音频文件。",
                               "Recordings are stored on this iPhone. Only WAV audio is exported or shared."))
                }
            }
        }
        .listStyle(.insetGrouped)
        .phoneListScrollEdges()
        .scrollContentBackground(.hidden)
        .background(PhoneBackdrop())
    }

    @ToolbarContentBuilder
    private var editingToolbar: some ToolbarContent {
        if editMode.isEditing {
            ToolbarItem(placement: .topBarLeading) {
                let all = selectedIDs.count == store.recordings.count
                Button(all ? local("取消全选", "Deselect All") : local("全选", "Select All")) {
                    selectedIDs = all ? [] : Set(store.recordings.map(\.id))
                }
                .disabled(operation != nil || store.recordings.isEmpty)
                .accessibilityIdentifier("recordings.selectAll")
            }
            ToolbarItemGroup(placement: .bottomBar) {
                exportButton(selectedIDs).labelStyle(.iconOnly)
                shareButton(selectedIDs).labelStyle(.iconOnly)
            }
            if #available(iOS 26, *) {
                ToolbarSpacer(.flexible, placement: .bottomBar)
            } else {
                ToolbarItem(placement: .bottomBar) { Spacer() }
            }
            ToolbarItem(placement: .bottomBar) {
                deleteButton(selectedIDs).labelStyle(.iconOnly)
            }
        }
        ToolbarItem(placement: .topBarTrailing) {
            if operation != nil {
                ProgressView()
            } else if !store.recordings.isEmpty {
                Button(editMode.isEditing ? L10n.t("取消") : local("选择", "Select")) {
                    stop()
                    selectedIDs.removeAll()
                    withAnimation { editMode = editMode.isEditing ? .inactive : .active }
                }
                .accessibilityIdentifier("recordings.select")
            }
        }
    }

    private func exportButton(_ ids: Set<UUID>) -> some View {
        Button { prepare(ids, for: .files) } label: {
            Label(local("导出到文件", "Save to Files"), systemImage: "folder")
        }
        .disabled(ids.isEmpty || operation != nil)
        .accessibilityIdentifier("recordings.export")
    }

    private func shareButton(_ ids: Set<UUID>) -> some View {
        Button { prepare(ids, for: .share) } label: {
            Label(local("分享", "Share"), systemImage: "square.and.arrow.up")
        }
        .disabled(ids.isEmpty || operation != nil)
        .accessibilityIdentifier("recordings.share")
    }

    private func deleteButton(_ ids: Set<UUID>) -> some View {
        Button(role: .destructive) { pendingDeletion = ids } label: {
            Label(local("删除", "Delete"), systemImage: "trash")
        }
        .disabled(ids.isEmpty || operation != nil)
        .accessibilityIdentifier("recordings.delete")
    }

    private func recordingRow(_ item: CallRecordingItem) -> some View {
        let current = selection?.id == item.id
        let playing = current && selection?.playing == true
        let name = item.number.flatMap { $0.isEmpty ? nil : contacts.displayName(for: $0) }
            ?? local("未知号码", "Unknown Number")
        let details = HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                Text(name).font(.body.weight(.medium)).lineLimit(1)
                Text(item.startedAt, format: .dateTime.year().month().day().hour().minute())
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            Text(elapsed(item.duration)).font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())

        return VStack(spacing: 4) {
            if editMode.isEditing {
                details
            } else {
                HStack(spacing: 4) {
                    Button { toggle(item) } label: {
                        HStack(spacing: 12) {
                            Image(systemName: playing ? "pause.circle.fill" : "play.circle.fill")
                                .font(.title).foregroundStyle(.tint)
                            details
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(model.recordingPlaybackBlocked)
                    .accessibilityLabel((playing ? local("暂停", "Pause") : local("播放", "Play")) + " " + name)
                    .accessibilityValue(item.startedAt.formatted(date: .abbreviated, time: .shortened) + " " + elapsed(item.duration))
                    Menu {
                        exportButton([item.id])
                        shareButton([item.id])
                        Divider()
                        deleteButton([item.id])
                    } label: {
                        Image(systemName: "ellipsis.circle").font(.title3)
                            .frame(width: 44, height: 44).contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel(local("录音操作", "Recording Actions") + " " + name)
                    .accessibilityIdentifier("recordings.more")
                }
            }
            if current, let selection {
                RecordingScrubber(player: selection.player, playing: selection.playing) {
                    if self.selection?.playing == true, self.selection?.player === selection.player { stop() }
                }
                .id(item.id)
                .disabled(model.recordingPlaybackBlocked)
            }
        }
    }

    private var deleteTitle: String {
        let count = pendingDeletion?.count ?? 0
        return count == 1 ? local("删除这段通话录音？", "Delete this recording?")
            : local("删除选中的 \(count) 段录音？", "Delete \(count) recordings?")
    }

    private func delete(_ ids: Set<UUID>) {
        guard operation == nil, !ids.isEmpty else { return }
        if let selection, ids.contains(selection.id) { stop() }
        operation = Task {
            defer { operation = nil }
            let failures = await store.delete(ids: ids)
            if failures.isEmpty {
                selectedIDs.removeAll()
                editMode = .inactive
            } else {
                if editMode.isEditing { selectedIDs = failures }
                errorMessage = local("\(failures.count) 段录音未能删除，请重试。",
                                     "Could not delete \(failures.count) recording(s). Try again.")
            }
        }
    }

    private func prepare(_ ids: Set<UUID>, for destination: RecordingTransfer.Destination) {
        guard operation == nil, !ids.isEmpty else { return }
        stop()
        let items = store.recordings.filter { ids.contains($0.id) }
        operation = Task {
            defer { operation = nil }
            do {
                guard items.count == ids.count else { throw CallRecordingError.noAudio }
                let files = try await CallRecordingExport.prepare(items)
                try Task.checkCancellation()
                transfer = RecordingTransfer(destination: destination, files: files)
            } catch is CancellationError {
                return
            } catch {
                errorMessage = local("无法准备录音文件，请检查录音和可用空间后重试。",
                                     "Unable to prepare the audio. Check the recordings and available storage, then try again.")
            }
        }
    }

    private func toggle(_ item: CallRecordingItem) {
        guard !model.recordingPlaybackBlocked, scenePhase == .active else { stop(); return }
        let callKit = CallKitController.shared
        guard !callKit.managesCurrentCall, !callKit.audioSessionIsActive else {
            stop()
            errorMessage = local("请等通话结束后再播放。", "Wait for the call to end before playing a recording.")
            return
        }
        if let current = selection, current.id == item.id, current.playing {
            current.player.pause()
            selection?.playing = false
            return
        }
        do {
            let player: AVAudioPlayer
            if let current = selection, current.id == item.id {
                player = current.player
            } else {
                stop()
                player = try AVAudioPlayer(contentsOf: item.url)
            }
            // A previous call may have left the inactive session in voice-chat mode.
            let session = AVAudioSession.sharedInstance()
            if session.category != .playback {
                try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            }
            guard player.play() else { throw CocoaError(.fileReadUnknown) }
            selection = Playback(id: item.id, player: player)
        } catch {
            stop()
            errorMessage = local("无法播放这段录音。", "Unable to play this recording.")
        }
    }

    private func stop() {
        // CallKit or background standby may have acquired the shared session.
        selection?.player.stop()
        selection = nil
    }
}

private struct RecordingTransfer: Identifiable {
    enum Destination { case files, share }
    let id = UUID()
    let destination: Destination
    let files: CallRecordingExport
}

private struct RecordingTransferSheet: UIViewControllerRepresentable {
    let transfer: RecordingTransfer
    let onFailure: () -> Void

    func makeUIViewController(context: Context) -> UIViewController {
        switch transfer.destination {
        case .files:
            return UIDocumentPickerViewController(forExporting: transfer.files.urls, asCopy: true)
        case .share:
            let controller = UIActivityViewController(activityItems: transfer.files.urls, applicationActivities: nil)
            controller.completionWithItemsHandler = { _, _, _, error in
                if error != nil { DispatchQueue.main.async { onFailure() } }
            }
            return controller
        }
    }

    func updateUIViewController(_ controller: UIViewController, context: Context) {}
}

private struct RecordingScrubber: View {
    let player: AVAudioPlayer
    let playing: Bool
    let finished: () -> Void
    @State private var position: TimeInterval = 0

    var body: some View {
        HStack(spacing: 12) {
            Text(elapsed(position)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            Slider(value: Binding(get: { position }, set: {
                position = $0
                player.currentTime = $0
            }), in: 0...max(0.01, player.duration))
            .accessibilityLabel(local("播放进度", "Playback Position"))
            .accessibilityValue(elapsed(position))
        }
        .task(id: playing) {
            position = player.currentTime
            while playing && !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: 200_000_000) } catch { return }
                guard player.isPlaying else { finished(); return }
                position = player.currentTime
            }
        }
    }
}

private func elapsed(_ seconds: TimeInterval) -> String {
    let total = Int(max(0, seconds))
    if total >= 3600 { return String(format: "%d:%02d:%02d", total / 3600, total / 60 % 60, total % 60) }
    return String(format: "%d:%02d", total / 60, total % 60)
}

private func local(_ zh: String, _ en: String) -> String {
    L10n.effectiveLanguage == .en ? en : zh
}
