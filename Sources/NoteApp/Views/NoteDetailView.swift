import AppKit
import NoteCore
import SwiftUI

struct NoteDetailView: View {
    @Bindable var appState: AppState
    let note: MeetingNote

    enum DetailTab: String, CaseIterable, Identifiable {
        case summary = "요약"
        case transcript = "전사 원문"
        var id: String { rawValue }
    }

    @State private var activeTab: DetailTab = .summary
    @State private var draftTitle: String = ""
    @State private var editingSnapshot: MeetingNote?
    @FocusState private var isTitleFocused: Bool

    @State private var isSearchVisible = false
    @State private var searchQuery = ""
    @State private var currentMatchIndex = 0
    @State private var showErrorDetails = false

    private var isSummarizing: Bool {
        appState.coordinator.summarizingNoteIDs.contains(note.id)
    }

    private var summaryError: String? {
        appState.coordinator.summaryErrors[note.id]
    }

    private var transcriptMatches: [TranscriptMatch] {
        TranscriptSearchEngine.matches(in: note.segments, query: searchQuery)
    }

    private var summaryMatches: [Range<String.Index>] {
        TranscriptSearchEngine.matches(in: note.summaryMarkdown, query: searchQuery)
    }

    private var currentMatchCount: Int {
        activeTab == .summary ? summaryMatches.count : transcriptMatches.count
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar

            if isSearchVisible {
                InlineSearchBar(
                    query: $searchQuery,
                    matchCount: currentMatchCount,
                    currentIndex: clampedMatchIndex,
                    onPrevious: { stepMatch(by: -1) },
                    onNext: { stepMatch(by: 1) },
                    onClose: {
                        isSearchVisible = false
                        searchQuery = ""
                    }
                )
            }

            if note.origin == .externalReadOnly {
                externalReadOnlyView
            } else {
                managedContentView
            }
        }
        .onAppear {
            syncDraftState()
        }
        .onChange(of: note.id) { _, _ in
            if let previous = editingSnapshot, previous.id != note.id {
                appState.updateTitle(of: previous, to: draftTitle)
                editingSnapshot = nil
            }
            appState.coordinator.markEditingTitle(nil)
            isTitleFocused = false
            syncDraftState()
            isSearchVisible = false
            searchQuery = ""
            currentMatchIndex = 0
            showErrorDetails = false
        }
        .onChange(of: note.title) { _, newTitle in
            if !isTitleFocused {
                draftTitle = newTitle
            }
        }
        .onChange(of: isTitleFocused) { _, focused in
            if focused {
                editingSnapshot = note
                appState.coordinator.markEditingTitle(note.id)
            } else {
                let target = editingSnapshot ?? note
                editingSnapshot = nil
                appState.updateTitle(of: target, to: draftTitle)
                appState.coordinator.markEditingTitle(nil)
            }
        }
        .onChange(of: appState.inlineSearchTriggerCount) { _, _ in
            isSearchVisible = true
        }
    }

    private var headerBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 8) {
                if note.origin == .managed {
                    TextField("미팅 제목", text: $draftTitle)
                        .font(.title3.weight(.semibold))
                        .textFieldStyle(.plain)
                        .focused($isTitleFocused)
                        .onSubmit {
                            appState.updateTitle(of: note, to: draftTitle)
                            isTitleFocused = false
                        }
                } else {
                    Text(note.title)
                        .font(.title3.weight(.semibold))
                    Label("읽기 전용 (외부 .md)", systemImage: "lock.fill")
                        .font(.caption)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(.secondary.opacity(0.15), in: Capsule())
                        .foregroundStyle(.secondary)
                }

                Spacer()

                if note.origin == .managed {
                    Menu {
                        ForEach(SummarizerPresetID.allCases) { preset in
                            Button {
                                Task { await appState.summarize(note: note, preset: preset) }
                            } label: {
                                let available = appState.isSummarizerAvailable(preset)
                                Text(available ? "\(preset.displayName)로 요약" : "\(preset.displayName) (미설치)")
                            }
                            .disabled(!appState.isSummarizerAvailable(preset))
                        }

                        if appState.settings.promptPresets.count > 1 {
                            Divider()
                            Menu("프롬프트 선택 (\(appState.settings.selectedPreset.displayName))") {
                                ForEach(appState.settings.promptPresets) { promptPreset in
                                    Button(promptPreset.name) {
                                        Task {
                                            await appState.summarize(
                                                note: note,
                                                preset: appState.settings.selectedPreset,
                                                prompt: promptPreset.body
                                            )
                                        }
                                    }
                                }
                            }
                        }
                    } label: {
                        Label(
                            note.summaryMarkdown.isEmpty ? "요약" : "재요약",
                            systemImage: "sparkles"
                        )
                    }
                    .disabled(isSummarizing || note.transcriptMarkdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }

                Button {
                    isSearchVisible.toggle()
                    if !isSearchVisible { searchQuery = "" }
                } label: {
                    Image(systemName: "magnifyingglass")
                }
                .buttonStyle(.bordered)
                .help("본문 내 검색 (⌘F)")

                Button {
                    appState.revealInFinder(note)
                } label: {
                    Image(systemName: "folder")
                }
                .buttonStyle(.bordered)
                .help("Finder에서 보기")

                Button {
                    appState.openInDefaultEditor(note)
                } label: {
                    Image(systemName: "square.and.pencil")
                }
                .buttonStyle(.bordered)
                .help("기본 에디터로 열기")

                Button {
                    appState.openTerminalAtDirectory(of: note)
                } label: {
                    Image(systemName: "terminal")
                }
                .buttonStyle(.bordered)
                .help("터미널에서 폴더 열기")
            }

            HStack(spacing: 10) {
                Text(Self.metaDateFormatter.string(from: note.date))
                if let duration = note.durationText {
                    Text("· \(duration)")
                }
                if let summarizer = note.summarizer {
                    Text("· \(summarizer)")
                }
                Spacer()
                if note.origin == .managed {
                    Picker("", selection: $activeTab) {
                        ForEach(DetailTab.allCases) { tab in
                            Text(tab.rawValue).tag(tab)
                        }
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 200)
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.bar)
        .overlay(alignment: .bottom) { Divider() }
    }

    @ViewBuilder
    private var managedContentView: some View {
        VStack(spacing: 0) {
            if isSummarizing {
                HStack(spacing: 10) {
                    ProgressView()
                        .controlSize(.small)
                    Text("\(appState.settings.selectedPreset.displayName)로 요약 생성 중...")
                        .font(.subheadline)
                    Spacer()
                    Button("취소") {
                        appState.coordinator.cancelSummarization(for: note.id)
                    }
                    .buttonStyle(.bordered)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(.blue.opacity(0.1))
                .overlay(alignment: .bottom) { Divider() }
            }

            if let errorText = summaryError {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Image(systemName: "exclamationmark.circle.fill")
                            .foregroundStyle(.red)
                        Text("요약 실패")
                            .font(.subheadline.weight(.semibold))
                        Spacer()
                        Button(showErrorDetails ? "로그 숨기기" : "상세 보기") {
                            showErrorDetails.toggle()
                        }
                        .buttonStyle(.borderless)
                        Button("재시도") {
                            Task { await appState.summarize(note: note) }
                        }
                        .buttonStyle(.bordered)
                    }
                    if showErrorDetails {
                        Text(errorText)
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(.red.opacity(0.08))
                .overlay(alignment: .bottom) { Divider() }
            }

            switch activeTab {
            case .summary:
                summaryTabView
            case .transcript:
                transcriptTabView
            }
        }
    }

    @ViewBuilder
    private var summaryTabView: some View {
        if note.summaryMarkdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            ContentUnavailableView {
                Label("아직 요약이 없습니다", systemImage: "sparkles")
            } description: {
                Text("개인 구독 CLI(\(appState.settings.selectedPreset.displayName))로 전사 원문을 요약할 수 있습니다.")
            } actions: {
                Button("지금 요약 실행") {
                    Task { await appState.summarize(note: note) }
                }
                .buttonStyle(.borderedProminent)
                .disabled(isSummarizing || note.transcriptMarkdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Spacer()
                        Button {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(note.summaryMarkdown, forType: .string)
                        } label: {
                            Label("요약 복사", systemImage: "doc.on.doc")
                                .font(.caption)
                        }
                        .buttonStyle(.bordered)
                    }

                    Text(renderedSummary)
                        .font(.body)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(16)
            }
        }
    }

    @ViewBuilder
    private var transcriptTabView: some View {
        if note.segments.isEmpty && note.transcriptMarkdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            ContentUnavailableView(
                "전사 원문이 비어 있습니다",
                systemImage: "text.alignleft"
            )
        } else if !note.segments.isEmpty {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(Array(note.segments.enumerated()), id: \.element.id) { index, segment in
                            TranscriptSegmentRow(
                                segment: segment,
                                highlightQuery: isSearchVisible ? searchQuery : "",
                                isActiveMatch: activeTranscriptMatchIndex == index
                            )
                            .id(segment.id)
                        }
                    }
                    .padding(16)
                }
                .onChange(of: currentMatchIndex) { _, _ in
                    scrollToTranscriptMatch(proxy: proxy)
                }
                .onChange(of: searchQuery) { _, _ in
                    currentMatchIndex = 0
                    scrollToTranscriptMatch(proxy: proxy)
                }
            }
        } else {
            ScrollView {
                Text(note.transcriptMarkdown)
                    .font(.body)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
            }
        }
    }

    private var externalReadOnlyView: some View {
        ScrollView {
            Text(renderedMarkdown(note.rawMarkdown, highlight: isSearchVisible ? searchQuery : ""))
                .font(.body)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
        }
    }

    private var renderedSummary: AttributedString {
        renderedMarkdown(note.summaryMarkdown, highlight: isSearchVisible ? searchQuery : "")
    }

    private func renderedMarkdown(_ source: String, highlight: String) -> AttributedString {
        let trimmedHighlight = highlight.trimmingCharacters(in: .whitespacesAndNewlines)
        var attributed: AttributedString
        if trimmedHighlight.isEmpty,
           let parsed = try? AttributedString(
               markdown: source,
               options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
           )
        {
            attributed = parsed
        } else {
            attributed = AttributedString(source)
        }

        if !trimmedHighlight.isEmpty {
            for range in TranscriptSearchEngine.matches(in: source, query: trimmedHighlight) {
                if let attrRange = Range(range, in: attributed) {
                    attributed[attrRange].backgroundColor = .yellow.opacity(0.4)
                }
            }
        }
        return attributed
    }

    private var clampedMatchIndex: Int {
        guard currentMatchCount > 0 else { return 0 }
        return min(max(0, currentMatchIndex), currentMatchCount - 1)
    }

    private var activeTranscriptMatchIndex: Int? {
        guard activeTab == .transcript, !transcriptMatches.isEmpty else { return nil }
        return transcriptMatches[clampedMatchIndex].segmentIndex
    }

    private func stepMatch(by delta: Int) {
        guard currentMatchCount > 0 else { return }
        currentMatchIndex = (clampedMatchIndex + delta + currentMatchCount) % currentMatchCount
    }

    private func scrollToTranscriptMatch(proxy: ScrollViewProxy) {
        guard let segIdx = activeTranscriptMatchIndex, note.segments.indices.contains(segIdx) else { return }
        withAnimation(.easeInOut(duration: 0.2)) {
            proxy.scrollTo(note.segments[segIdx].id, anchor: .center)
        }
    }

    private func syncDraftState() {
        draftTitle = note.title
        if note.summaryMarkdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !note.segments.isEmpty {
            activeTab = .transcript
        } else {
            activeTab = .summary
        }
    }

    private static let metaDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter
    }()
}
