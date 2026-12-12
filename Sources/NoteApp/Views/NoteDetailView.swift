import AppKit
import NoteCore
import SwiftUI

struct NoteDetailView: View {
    let appState: AppState
    let note: MeetingNote

    private enum ReadingMode { case summary, transcript }
    @State private var section: ReadingMode
    @State private var showErrorDetails = false

    init(appState: AppState, note: MeetingNote) {
        self.appState = appState
        self.note = note
        let showTranscript = note.summaryMarkdown.isEmpty && (!note.transcriptMarkdown.isEmpty || note.status == .recording)
        _section = State(initialValue: showTranscript ? .transcript : .summary)
    }

    private var isSummarizing: Bool {
        appState.coordinator.summarizingNoteIDs.contains(note.id)
    }

    private var canSummarize: Bool {
        !isSummarizing && !note.transcriptMarkdown.isEmpty && appState.coordinator.phase.activeNoteID != note.id
    }

    var body: some View {
        VStack(spacing: 0) {
            NoteHeading(appState: appState, note: note)
                .padding(.horizontal, 24)
                .padding(.vertical, 18)

            if note.origin == .externalReadOnly {
                MeetingReader(content: .markdown(note.rawMarkdown))
            } else {
                summaryStatus
                if section == .summary && note.summaryMarkdown.isEmpty {
                    if !isSummarizing && appState.coordinator.summaryErrors[note.id] == nil {
                        ContentUnavailableView {
                            Label("요약이 없습니다", systemImage: "text.alignleft")
                        } actions: {
                            Button("요약 생성") {
                                Task { await appState.summarize(note: note) }
                            }
                            .disabled(!canSummarize)
                        }
                    } else {
                        Spacer()
                    }
                } else {
                    MeetingReader(content: section == .summary ? .markdown(note.summaryMarkdown) : .savedTranscript(note))
                }
            }
        }
        .navigationTitle(note.origin == .managed ? "회의록" : "읽기 전용")
        .toolbar {
            if note.origin == .managed {
                ToolbarItem(placement: .principal) {
                    Picker("보기", selection: $section) {
                        Text("요약").tag(ReadingMode.summary)
                        Text("전사 원문").tag(ReadingMode.transcript)
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .fixedSize()
                }
                ToolbarItem {
                    summaryMenu
                }
            }
            ToolbarItem {
                Menu("더보기", systemImage: "ellipsis.circle") {
                    if note.origin == .managed && !note.summaryMarkdown.isEmpty {
                        Button("요약 복사", systemImage: "doc.on.doc") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(note.summaryMarkdown, forType: .string)
                        }
                        Divider()
                    }
                    NoteFileActions(appState: appState, note: note)
                }
                .menuIndicator(.hidden)
                .help("더보기")
            }
        }
    }

    private var summaryMenu: some View {
        let label = note.summaryMarkdown.isEmpty ? "요약 생성" : "다시 요약"
        return Menu(label, systemImage: "sparkles") {
            ForEach(SummarizerPresetID.allCases) { preset in
                let available = appState.isSummarizerAvailable(preset)
                Button(available ? "\(preset.displayName)로 요약" : "\(preset.displayName) (사용 불가)") {
                    Task { await appState.summarize(note: note, preset: preset) }
                }
                .disabled(!available)
            }
            if appState.settings.promptPresets.count > 1 {
                Divider()
                Menu("프롬프트 선택 (\(appState.settings.selectedPreset.displayName))") {
                    ForEach(appState.settings.promptPresets) { prompt in
                        Button(prompt.name) {
                            Task { await appState.summarize(note: note, prompt: prompt.body) }
                        }
                    }
                }
            }
        }
        .help(label)
        .disabled(!canSummarize)
    }

    @ViewBuilder
    private var summaryStatus: some View {
        if isSummarizing {
            HStack {
                ProgressView().controlSize(.small)
                Text("요약 생성 중…")
                Spacer()
                Button("취소") {
                    appState.coordinator.cancelSummarization(for: note.id)
                }
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 12)
        } else if let error = appState.coordinator.summaryErrors[note.id] {
            HStack(alignment: .top) {
                DisclosureGroup("요약 실패", isExpanded: $showErrorDetails) {
                    ScrollView {
                        Text(error)
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 100)
                }
                Button("재시도") {
                    Task { await appState.summarize(note: note) }
                }
                .disabled(!canSummarize)
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 12)
        }
    }
}

private struct NoteHeading: View {
    let appState: AppState
    let note: MeetingNote
    @State private var draft = ""
    @FocusState private var editing: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Group {
                if note.origin == .managed {
                    TextField("회의 제목", text: $draft)
                        .textFieldStyle(.plain)
                        .focused($editing)
                        .onSubmit { editing = false }
                        .onChange(of: note.title, initial: true) { _, title in
                            if !editing { draft = title }
                        }
                        .onChange(of: editing) { _, focused in
                            if focused {
                                appState.coordinator.markEditingTitle(note.id)
                            } else {
                                finishEditing()
                            }
                        }
                        .onDisappear(perform: finishEditing)
                } else {
                    Text(note.title).lineLimit(2)
                }
            }
            .font(.title.weight(.semibold))

            HStack {
                Text(note.date, format: .dateTime.year().month().day().hour().minute())
                if note.origin == .externalReadOnly {
                    Label("읽기 전용", systemImage: "lock")
                } else {
                    if let duration = note.durationText { Text("· \(duration)") }
                    if let summarizer = note.summarizer { Text("· \(summarizer)") }
                }
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func finishEditing() {
        guard appState.coordinator.editingTitleNoteID == note.id else { return }
        guard let current = appState.notes.first(where: { $0.id == note.id }), current.origin == .managed else {
            appState.coordinator.markEditingTitle(nil)
            return
        }
        appState.updateTitle(of: current, to: draft)
        draft = appState.notes.first(where: { $0.id == note.id })?.title ?? current.title
    }
}
