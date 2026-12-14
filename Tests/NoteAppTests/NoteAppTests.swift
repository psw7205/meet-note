import NoteCore
import SwiftUI
import Testing
@testable import NoteApp

@MainActor
struct NoteAppTests {
    @Test func copyingPreviousSummaryIncludesOnlyItsMarkdown() throws {
        let original = "# 회의\n## 요약\n### 결정 사항\n- **목요일** 배포\n## 전사 원문\n발언"
        let raw = try SummarySectionUpdater.addSummary(
            in: original, newSummary: "금요일 배포", summarizer: "agy", promptName: "기본"
        )
        let note = MarkdownCodec.parse(markdown: raw, fileURL: URL(fileURLWithPath: "/meeting.md"), fallbackDate: .now)
        let previous = try #require(note.summaries.last)
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        previous.copy(to: pasteboard)
        #expect(pasteboard.string(forType: .string) == "### 결정 사항\n- **목요일** 배포")
    }

    @Test func searchUsesDisplayedTextAndDistinguishesRepeatedWords() async throws {
        let content = ReadingContent.markdown("### 결정 사항\n- **배포** 일정과 배포 담당자\n[문서](https://example.com)")
        guard case .markdown(let rows) = content else {
            Issue.record("Expected Markdown paragraphs")
            return
        }
        #expect(rows[0].isHeading)
        #expect(String(rows[0].text.characters) == "결정 사항")
        let results = await content.matches(query: "배포")
        #expect(results.map(\.segmentIndex) == [1, 1])
        #expect(Set(results.map(\.id)).count == 2)
        for result in results {
            let text = rows[result.segmentIndex].text
            let range = try #require(Range(result.range, in: text))
            #expect(String(text[range].characters) == "배포")
        }
        #expect(await content.matches(query: "example.com").isEmpty)
    }

    @Test func switchingSummaryDoesNotExposeThePreviousBodyWhileLoading() async {
        let note = MarkdownCodec.parse(
            markdown: "# 회의\n## 요약\n최신 일정\n## 전사 원문\n전사 내용",
            fileURL: URL(fileURLWithPath: "/history.md"), fallbackDate: .now
        )
        let latest = await PreparedNote.prepare(note, markdown: note.summaryMarkdown, reusing: nil)
        #expect(latest.markdown(for: "이전 일정") == nil)
        let previous = await PreparedNote.prepare(note, markdown: "이전 일정", reusing: latest)
        #expect(previous.markdown(for: "이전 일정") == .markdown("이전 일정"))
        #expect(previous.transcript(for: note.transcriptMarkdown) == .savedTranscript(note))
    }

    @Test func mixedTranscriptShowsAndSearchesUntimedLines() async throws {
        let note = MarkdownCodec.parse(
            markdown: "# 회의\n## 전사 원문\n[00:01] You: 첫 줄\n둘째 줄\n[00:02] Them: 셋째 줄",
            fileURL: URL(fileURLWithPath: "/mixed.md"), fallbackDate: .now
        )
        let prepared = await PreparedNote.prepare(note, markdown: "", reusing: nil)
        let content = try #require(prepared.transcript(for: note.transcriptMarkdown))
        let found = await SearchResults.find(ReaderSearch(content: content, query: "줄"))
        #expect(found.matches.map(\.segmentIndex) == [0, 1, 2])
        #expect(found.matches.dropFirst().first?.range == NSRange(location: 3, length: 1))
        #expect(await content.matches(query: "둘째").count == 1)
    }

    @Test func insertionKeepsDistinctParagraphAndSpeechTargets() async {
        let document = MeetingTextDocument()
        let storage = NSTextStorage()
        func targets(_ content: ReadingContent, query: String) async -> [NSRange] {
            _ = document.update(storage, with: content)
            let found = await SearchResults.find(ReaderSearch(content: content, query: query))
            return found.matches.map { document.range(for: $0) }
        }

        let old = ReadingContent.markdown("첫 줄\n반복\n반복")
        let new = ReadingContent.markdown("추가\n첫 줄\n반복\n반복", reusing: old)
        let before = await targets(old, query: "반복")
        let after = await targets(new, query: "반복")
        #expect(before.map(\.location) == [4, 7])
        #expect(after.map(\.location) == [7, 10])

        func transcript(_ lines: String) -> ReadingContent {
            .savedTranscript(MarkdownCodec.parse(
                markdown: "## 전사 원문\n" + lines, fileURL: URL(fileURLWithPath: "/meeting.md"), fallbackDate: .now
            ))
        }
        let first = transcript("[00:05] You: 이전\n[00:05] You: 다음")
        let revised = transcript("[00:01] Them: 추가\n[00:05] You: 수정\n[00:05] You: 다음")
        let original = await targets(first, query: "다음")
        let updated = await targets(revised, query: "다음")
        #expect(original.count == 1 && updated.count == 1)
        #expect(original != updated)
        #expect(updated.map { (storage.string as NSString).substring(with: $0) } == ["다음"])
    }

    @Test func promptEditsPersistLastValueAndIgnoreDeletedPreset() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let configURL = dir.appendingPathComponent("config.json")
        let store = SettingsStore(configURL: configURL)
        let state = AppState(settingsStore: store)
        var draft = state.settings
        let oldID = draft.activePromptPresetID
        let preset = PromptPreset(name: "새 프롬프트", body: "원본")
        draft.promptPresets = [preset]
        draft.activePromptPresetID = preset.id
        draft[promptBody: oldID] = "이전 입력"
        #expect(draft.activePromptPreset.body == "원본")
        for text in ["첫", "중간", "마지막 입력"] {
            draft[promptBody: preset.id] = text
            state.saveSettings(draft)
        }
        #expect(state.settings.activePromptPreset.body == "마지막 입력")
        #expect(!FileManager.default.fileExists(atPath: configURL.path))
        await state.pendingSettingsSave?.value
        #expect(try await store.load() == draft)
    }

    @Test func searchesPlainTranscriptWithoutSpeakerLabels() async {
        let note = MarkdownCodec.parse(
            markdown: "# 회의\n## 전사 원문\n이전 발언\n배포는 목요일입니다.",
            fileURL: URL(fileURLWithPath: "/meeting.md"), fallbackDate: .now
        )
        let content = ReadingContent.savedTranscript(note)
        let results = await content.matches(query: "목요일")
        #expect(results.map(\.segmentIndex) == [1])
    }

    @Test func selectionSurvivesReloadAndExternalFileStaysReadOnly() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let state = AppState(settingsStore: SettingsStore(configURL: directory.appendingPathComponent("config.json")))
        let library = state.library
        let file = directory.appendingPathComponent("external.md")
        try "# 외부 문서\n기획".write(to: file, atomically: true, encoding: .utf8)
        await library.open(directory)
        let external = try #require(library.selectedNote)
        #expect(!state.canTrash(external))
        _ = try await library.store.createRecordingNote(in: directory, date: .now, title: "회의", hexID: "id")
        await library.reload()
        #expect(library.selectedNote?.id == external.id)
        library.query = "회의"
        library.query = "기획"
        for _ in 0..<50 where library.filteredNotes.map(\.id) != [external.id] {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(library.filteredNotes.map(\.id) == [external.id])
    }

    @Test func detailFitsNarrowPaneWithLongTitle() {
        _ = NSApplication.shared
        let note = MarkdownCodec.parse(
            markdown: "# \(String(repeating: "긴 회의 제목 ", count: 10))\n## 요약\n### 결정 사항\n- 목요일 배포\n## 전사 원문\n[00:00] You: 안녕하세요",
            fileURL: URL(fileURLWithPath: "/meeting.md"), fallbackDate: .now
        )
        let detail = NSHostingView(rootView: NoteDetailView(appState: AppState(), note: note))
        let size = detail.fittingSize
        #expect(size.width <= 420)
        #expect(size.height <= 520)
    }

    @Test func recordingButtonHelpShowsProgressDuringTransitions() {
        let noteID = URL(fileURLWithPath: "/meeting.md")
        let recording = RecordingPhase.recording(noteID: noteID, sessionID: "session")
        #expect(RecordingPhase.idle.buttonHelp == "녹음 시작 (⇧⌘R)")
        #expect(RecordingPhase.starting.buttonHelp == "녹음 준비 중")
        #expect(recording.buttonHelp == "녹음 중지 (⇧⌘R)")
        #expect(RecordingPhase.stopping(noteID: noteID).buttonHelp == "전사 저장 중")
        #expect(RecordingPhase.finalizing(noteID: noteID).buttonHelp == "전사 저장 중")
    }

    @Test func reopeningSidebarKeepsDetailWithinWindow() async throws {
        func findSplitView(in view: NSView) -> NSSplitView? {
            if let split = view as? NSSplitView { return split }
            return view.subviews.lazy.compactMap(findSplitView).first
        }

        let window = try #require(NSApp.windows.first { $0.identifier?.rawValue == "main" })
        let content = try #require(window.contentView)
        let split = try #require(findSplitView(in: content))
        let controller = try #require(split.delegate as? NSSplitViewController)
        let sidebar = try #require(controller.splitViewItems.first { $0.behavior == .sidebar })
        let detail = try #require(split.arrangedSubviews.last)
        let originalFrame = window.frame
        let wasCollapsed = sidebar.isCollapsed
        defer {
            sidebar.isCollapsed = wasCollapsed
            window.setFrame(originalFrame, display: true)
        }

        // SwiftUI updates the window minimum size as the sidebar finishes collapsing.
        await NSAnimationContext.runAnimationGroup { _ in
            sidebar.animator().isCollapsed = true
        }
        try #require(sidebar.isCollapsed)
        window.setContentSize(NSSize(width: 980, height: 660))
        window.layoutIfNeeded()
        let width = split.bounds.width
        try #require(width == 980)

        var maximumWidth = detail.frame.width
        let token = NotificationCenter.default.addObserver(of: detail, for: .frameDidChange) { _ in
            maximumWidth = max(maximumWidth, detail.frame.width)
        }
        defer { NotificationCenter.default.removeObserver(token) }
        await NSAnimationContext.runAnimationGroup { _ in
            sidebar.animator().isCollapsed = false
        }
        #expect(!sidebar.isCollapsed)
        #expect(split.bounds.width == width)
        #expect(maximumWidth <= width)
    }
}
