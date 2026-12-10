import NoteCore
import SwiftUI

struct SidebarView: View {
    @Bindable var appState: AppState

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 8) {
                Button {
                    Task { await appState.toggleRecording() }
                } label: {
                    HStack {
                        if appState.coordinator.phase.isRecording {
                            Image(systemName: "stop.circle.fill")
                            Text("녹음 중지 · \(RecordingCoordinator.formatElapsedClock(seconds: appState.coordinator.elapsedSeconds))")
                                .monospacedDigit()
                        } else if appState.coordinator.phase != .idle {
                            ProgressView()
                                .controlSize(.small)
                            Text("처리 중...")
                        } else {
                            Image(systemName: "record.circle.fill")
                            Text("녹음 시작")
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
                }
                .buttonStyle(.borderedProminent)
                .tint(appState.coordinator.phase.isRecording ? .red : .accentColor)
                .disabled(appState.coordinator.phase != .idle && !appState.coordinator.phase.isRecording)

                if appState.coordinator.phase.isRecording && !appState.isViewingLiveRecording {
                    Button {
                        appState.returnToLiveRecording()
                    } label: {
                        HStack(spacing: 6) {
                            Circle()
                                .fill(.red)
                                .frame(width: 8, height: 8)
                            Text("진행 중 녹음으로 돌아가기")
                                .font(.caption.weight(.medium))
                            Spacer()
                            Image(systemName: "arrow.right")
                                .font(.caption2)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .background(.red.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
                    }
                    .buttonStyle(.plain)
                }

                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    TextField("미팅 검색...", text: $appState.sidebarQuery)
                        .textFieldStyle(.plain)
                    if !appState.sidebarQuery.isEmpty {
                        Button {
                            appState.sidebarQuery = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
            }
            .padding(10)

            Divider()

            if appState.filteredNotes.isEmpty {
                ContentUnavailableView(
                    appState.sidebarQuery.isEmpty ? "미팅 노트가 없습니다" : "검색 결과가 없습니다",
                    systemImage: appState.sidebarQuery.isEmpty ? "doc.text" : "magnifyingglass",
                    description: Text(appState.sidebarQuery.isEmpty ? "상단의 녹음 시작 버튼으로 새 미팅을 기록하세요." : "다른 키워드로 검색해 보세요.")
                )
            } else {
                List(appState.filteredNotes, selection: Binding(
                    get: { appState.selectedNoteID },
                    set: { newID in
                        if let newID, let note = appState.notes.first(where: { $0.id == newID }) {
                            appState.selectNote(note)
                        } else {
                            appState.selectedNoteID = newID
                        }
                    }
                )) { note in
                    NoteRowView(
                        note: note,
                        isLive: appState.coordinator.phase.activeNoteID == note.id && appState.coordinator.phase.isRecording,
                        isSummarizing: appState.coordinator.summarizingNoteIDs.contains(note.id)
                    )
                    .tag(note.id)
                    .contextMenu {
                        Button("Finder에서 보기") {
                            appState.revealInFinder(note)
                        }
                        Button("기본 에디터로 열기") {
                            appState.openInDefaultEditor(note)
                        }
                        Button("터미널에서 폴더 열기") {
                            appState.openTerminalAtDirectory(of: note)
                        }
                        Divider()
                        Button("휴지통으로 이동", role: .destructive) {
                            appState.trashNote(note)
                        }
                    }
                }
                .listStyle(.sidebar)
            }
        }
    }
}

private struct NoteRowView: View {
    let note: MeetingNote
    let isLive: Bool
    let isSummarizing: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                if isLive {
                    Circle()
                        .fill(.red)
                        .frame(width: 7, height: 7)
                } else if note.origin == .externalReadOnly {
                    Image(systemName: "lock.fill")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Text(note.title)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
            }

            HStack(spacing: 6) {
                Text(Self.dateFormatter.string(from: note.date))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                if let duration = note.durationText, !duration.isEmpty {
                    Text("· \(duration)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text(statusLabel)
                    .font(.caption2)
                    .foregroundStyle(statusColor)
            }
        }
        .padding(.vertical, 3)
    }

    private var statusLabel: String {
        if isLive { return "녹음 중" }
        if isSummarizing { return "요약 중" }
        if note.origin == .externalReadOnly { return "읽기 전용" }
        switch note.status {
        case .recording: return "미완료"
        case .transcribed: return "전사만"
        case .summarizing: return "요약 중"
        case .done: return "요약됨"
        case .failed: return "요약 실패"
        }
    }

    private var statusColor: Color {
        if isLive { return .red }
        if isSummarizing { return .blue }
        switch note.status {
        case .done: return .green
        case .failed: return .orange
        default: return .secondary
        }
    }

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "MM/dd HH:mm"
        return formatter
    }()
}
