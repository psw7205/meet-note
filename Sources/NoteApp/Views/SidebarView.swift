import NoteCore
import SwiftUI

struct SidebarView: View {
    @Bindable var appState: AppState

    var body: some View {
        let notes = appState.filteredNotes
        List(notes, selection: $appState.selectedNoteID) { note in
            NoteRowView(
                note: note,
                isLive: appState.coordinator.phase.isRecording && appState.coordinator.phase.activeNoteID == note.id,
                isSummarizing: appState.coordinator.summarizingNoteIDs.contains(note.id)
            )
            .tag(note.id)
            .contextMenu {
                NoteFileActions(appState: appState, note: note)
                Divider()
                Button("휴지통으로 이동", role: .destructive) {
                    appState.trashNote(note)
                }
                .disabled(!appState.canTrash(note))
            }
        }
        .listStyle(.sidebar)
        .overlay {
            if notes.isEmpty {
                if appState.sidebarQuery.isEmpty {
                    Text("저장된 회의가 없습니다")
                        .foregroundStyle(.secondary)
                } else {
                    ContentUnavailableView.search(text: appState.sidebarQuery)
                }
            }
        }
    }
}

struct NoteFileActions: View {
    let appState: AppState
    let note: MeetingNote

    var body: some View {
        Button("Finder에서 보기", systemImage: "folder") { appState.revealInFinder(note) }
        Button("기본 편집기로 열기", systemImage: "square.and.pencil") { appState.openInDefaultEditor(note) }
        Button("터미널에서 폴더 열기", systemImage: "terminal") { appState.openTerminalAtDirectory(of: note) }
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
                    Image(systemName: "record.circle.fill").foregroundStyle(.red)
                } else if note.origin == .externalReadOnly {
                    Image(systemName: "lock").foregroundStyle(.secondary)
                }
                Text(note.title)
                    .font(.headline)
                    .lineLimit(1)
            }
            HStack(spacing: 6) {
                Text(note.date, format: .dateTime.month().day().hour().minute())
                if let duration = note.durationText {
                    Text("· \(duration)")
                }
                Spacer(minLength: 0)
                Text(status)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
        .padding(.vertical, 5)
        .accessibilityElement(children: .combine)
    }

    private var status: String {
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
}
