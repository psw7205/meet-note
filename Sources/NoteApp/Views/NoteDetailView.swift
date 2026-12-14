import AppKit
import NoteCore
import SwiftUI

struct NoteDetailView: View {
    let appState: AppState
    let note: MeetingNote

    private enum ReadingMode { case summary, transcript }
    @State private var section: ReadingMode
    @State private var summaryNumber: Int
    @State private var prepared: PreparedNote?
    @State private var showErrorDetails = false

    init(appState: AppState, note: MeetingNote) {
        self.appState = appState
        self.note = note
        let showTranscript = note.summaryMarkdown.isEmpty && (!note.transcriptMarkdown.isEmpty || note.status == .recording)
        // Seed the selection once per meeting so reloads preserve the reader's choices.
        section = showTranscript ? .transcript : .summary
        summaryNumber = note.summaries.count
    }

    private var isSummarizing: Bool {
        appState.summaries.summarizingNoteIDs.contains(note.id)
    }

    private var selectedSummary: SummaryVersion? {
        guard summaryNumber > 0, summaryNumber <= note.summaries.count else { return note.summaries.first }
        return note.summaries[note.summaries.count - summaryNumber]
    }

    private var canSummarize: Bool {
        !isSummarizing && !note.transcriptMarkdown.isEmpty && note.status != .recording
            && appState.coordinator.phase.activeNoteID != note.id
    }

    private var markdown: String {
        note.origin == .externalReadOnly ? note.rawMarkdown : selectedSummary?.markdown ?? ""
    }

    var body: some View {
        VStack(spacing: 0) {
            NoteHeading(appState: appState, note: note)
                .padding(.horizontal, 24)
                .padding(.vertical, 18)

            if note.origin == .externalReadOnly {
                reader
            } else {
                summaryStatus
                if section == .summary, let selectedSummary, note.summaries.count > 1 || selectedSummary.createdAt != nil {
                    SummaryHistory(
                        summaries: note.summaries, selection: $summaryNumber, selectedLabel: selectedSummary.label
                    )
                }
                if section == .summary && note.summaries.isEmpty {
                    if !isSummarizing && appState.summaries.summaryErrors[note.id] == nil {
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
                    reader
                }
            }
        }
        .onChange(of: note.summaries.count) { previous, count in
            summaryNumber = count
            if count > previous { section = .summary }
        }
        .task(id: [markdown, note.transcriptMarkdown]) {
            let content = await PreparedNote.prepare(note, markdown: markdown, reusing: prepared)
            guard !Task.isCancelled else { return }
            prepared = content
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
                    if note.origin == .managed, let selectedSummary {
                        Button("요약 복사", systemImage: "doc.on.doc") {
                            selectedSummary.copy(to: .general)
                        }
                        Divider()
                    }
                    NoteFileActions(note: note)
                }
                .menuIndicator(.hidden)
                .help("더보기")
            }
        }
    }

    private var reader: some View {
        let showTranscript = note.origin == .managed && section == .transcript
        let content = showTranscript ? prepared?.transcript(for: note.transcriptMarkdown) : prepared?.markdown(for: markdown)
        return MeetingReader(content: content)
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
                            Task { await appState.summarize(note: note, prompt: prompt) }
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
                    appState.summaries.cancelSummarization(for: note.id)
                }
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 12)
        } else if let error = appState.summaries.summaryErrors[note.id] {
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

private struct SummaryHistory: View {
    let summaries: [SummaryVersion]
    @Binding var selection: Int
    let selectedLabel: String

    var body: some View {
        HStack(spacing: 12) {
            if summaries.count > 1 {
                Menu {
                    Picker("요약 기록", selection: $selection) {
                        // New versions are prepended, so numbering from the oldest keeps IDs stable.
                        ForEach((1...summaries.count).reversed(), id: \.self) { number in
                            let version = summaries[summaries.count - number]
                            Text("\(versionTitle(number)) - \(version.label)").tag(number)
                        }
                    }
                    .pickerStyle(.inline)
                } label: {
                    Label("요약 기록 (\(summaries.count))", systemImage: "clock.arrow.circlepath")
                }
                .fixedSize()
                .accessibilityIdentifier("summary.history")
                Text(versionTitle(selection)).fontWeight(.medium)
            }
            Text(selectedLabel)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .help(selectedLabel)
            Spacer()
        }
        .font(.subheadline)
        .padding(.horizontal, 24)
        .padding(.bottom, 8)
    }

    private func versionTitle(_ number: Int) -> String {
        number == summaries.count ? "최신" : "버전 \(number)"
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
                                appState.library.editingTitleNoteID = note.id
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
                    if note.summaries.count == 1, note.summaries.first?.createdAt == nil, let summarizer = note.summarizer {
                        Text("· \(summarizer)")
                    }
                }
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func finishEditing() {
        appState.library.finishEditing(note, title: draft)
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        draft = trimmed.isEmpty ? note.title : trimmed
    }
}

extension SummaryVersion {
    fileprivate var label: String {
        let date = createdAt?.formatted(date: .abbreviated, time: .standard) ?? "기존 요약"
        return [date, summarizer, promptName].compactMap { $0 }.joined(separator: " / ")
    }

    @MainActor func copy(to pasteboard: NSPasteboard) {
        pasteboard.clearContents()
        pasteboard.setString(markdown, forType: .string)
    }
}
