import NoteCore
import SwiftUI
import Testing
@testable import NoteApp

@MainActor
struct NoteAppTests {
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
}
