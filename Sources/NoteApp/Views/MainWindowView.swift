import NoteCore
import SwiftUI

struct MainWindowView: View {
    let appState: AppState

    var body: some View {
        @Bindable var library = appState.library
        NavigationSplitView {
            SidebarView(appState: appState)
                .navigationSplitViewColumnWidth(min: 230, ideal: 275, max: 360)
        } detail: {
            detail
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .navigationSplitViewColumnWidth(min: 550, ideal: 705)
                .safeAreaInset(edge: .top, spacing: 0) {
                    WindowNotices(appState: appState)
                }
                .toolbar {
                    ToolbarItem(placement: .primaryAction) {
                        RecordingButton(appState: appState)
                            .labelStyle(.iconOnly)
                    }
                }
        }
        .searchable(text: $library.query, placement: .sidebar, prompt: "모든 회의 검색")
    }

    @ViewBuilder
    private var detail: some View {
        if appState.isViewingLiveRecording {
            LiveMeetingReader(coordinator: appState.coordinator)
                .navigationTitle("실시간 전사")
        } else if let note = appState.library.selectedNote {
            NoteDetailView(appState: appState, note: note)
                .id(note.id)
        } else if appState.library.notes.isEmpty {
            ContentUnavailableView(
                "첫 회의를 기록하세요", systemImage: "waveform",
                description: Text("녹음을 시작하면 여기에 실시간 전사가 표시됩니다.")
            )
        } else {
            ContentUnavailableView("회의를 선택하세요", systemImage: "doc.text")
        }
    }
}

private struct LiveMeetingReader: View {
    let coordinator: RecordingCoordinator

    var body: some View {
        MeetingReader(content: .transcript(coordinator.liveSegments), live: coordinator)
    }
}

extension RecordingPhase {
    fileprivate var buttonTitle: String {
        switch self {
        case .idle: "녹음 시작"
        case .starting: "녹음 준비 중"
        case .recording: "녹음 중지"
        case .stopping, .finalizing: "전사 저장 중"
        }
    }

    var buttonHelp: String {
        switch self {
        case .idle, .recording: "\(buttonTitle) (⇧⌘R)"
        case .starting, .stopping, .finalizing: buttonTitle
        }
    }
}

struct RecordingButton: View {
    let appState: AppState
    var beforeStart: (() -> Void)?

    var body: some View {
        let phase = appState.coordinator.phase
        Button {
            if phase == .idle { beforeStart?() }
            Task { await appState.toggleRecording() }
        } label: {
            switch phase {
            case .idle:
                Label(phase.buttonTitle, systemImage: "record.circle")
            case .recording:
                Label(phase.buttonTitle, systemImage: "stop.circle.fill")
                    .foregroundStyle(.red)
            case .starting, .stopping, .finalizing:
                Label(phase.buttonTitle, systemImage: "clock")
            }
        }
        .accessibilityIdentifier("recording.toggle")
        .disabled(!appState.canToggleRecording)
        .help(phase.buttonHelp)
    }
}

private struct WindowNotices: View {
    let appState: AppState

    var body: some View {
        VStack(spacing: 0) {
            if appState.coordinator.phase.isRecording {
                HStack {
                    Label("녹음 중", systemImage: "record.circle.fill")
                        .foregroundStyle(.red)
                    Text(RecordingCoordinator.formatElapsedClock(seconds: appState.coordinator.elapsedSeconds))
                        .monospacedDigit()
                    Spacer()
                    if !appState.isViewingLiveRecording {
                        Button("실시간 전사로 돌아가기", action: appState.returnToLiveRecording)
                    }
                }
                .padding(.horizontal)
                .padding(.vertical, 8)
            } else {
                HexStatusBanner(
                    availability: appState.hexAvailability,
                    onRefresh: { Task { await appState.refreshHexStatus() } },
                    onOpenHex: appState.openHexApp
                )
            }

            if let recovered = appState.coordinator.recoverableSession {
                VStack(alignment: .leading, spacing: 8) {
                    Text("마치지 않은 녹음이 있습니다")
                        .font(.headline)
                    if let note = recovered.note {
                        Text(note.title).lineLimit(1)
                    }
                    HStack {
                        if recovered.needsStop {
                            Button("녹음 이어보기") {
                                Task {
                                    await appState.coordinator.resumeRecoveredSession(in: appState.settings.notesDirectoryURL)
                                    appState.returnToLiveRecording()
                                }
                            }
                        }
                        Button(recovered.needsStop ? "종료 및 저장" : "저장 재시도") {
                            Task {
                                await appState.coordinator.finalizeRecoveredSession(
                                    in: appState.settings.notesDirectoryURL, settings: appState.settings
                                )
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .disabled(appState.coordinator.phase != .idle)
                .padding()
            }

            if let error = appState.bannerError {
                HStack {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text(error).lineLimit(3).help(error).textSelection(.enabled)
                    Spacer()
                    Button("닫기", action: appState.dismissError)
                }
                .padding(.horizontal)
                .padding(.vertical, 8)
            }
        }
        .background(.regularMaterial)
    }
}
