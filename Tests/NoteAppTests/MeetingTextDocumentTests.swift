import AppKit
import NoteCore
import Testing
@testable import NoteApp

@MainActor
struct MeetingTextDocumentTests {
    private func makeTextWindow() throws -> (NSWindow, NSTextView) {
        let scroll = SelectableMeetingText.makeScrollView(isTranscript: true)
        scroll.frame = NSRect(x: 0, y: 0, width: 670, height: 460)
        let window = NSWindow(contentRect: scroll.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = scroll
        let view = try #require(scroll.documentView as? NSTextView)
        return (window, view)
    }

    @Test func readOnlyMeetingTextDoesNotAttachEditorToolbar() throws {
        let (window, view) = try makeTextWindow()
        window.makeFirstResponder(view)
        #expect(!view.isEditable)
        #expect(view.isSelectable)
        #expect(view.isRichText)
        #expect(!view.usesInspectorBar)
        #expect(!view.usesRuler)
        #expect(!view.usesFontPanel)
        #expect(!view.importsGraphics)
        #expect(!view.allowsDocumentBackgroundColorChange)
        #expect(!view.usesFindBar)
        #expect(!view.usesFindPanel)
        #expect(window.titlebarAccessoryViewControllers.isEmpty)
    }

    @Test func refreshingLiveSearchKeepsFollowingTheEndAfterResume() async throws {
        let (window, view) = try makeTextWindow()
        let coordinator = SelectableMeetingText.Coordinator()
        let segments = (0..<100).map { TranscriptSegment(offsetMs: $0 * 2000, speaker: "You", text: "\($0)번 일정") }
        let content = ReadingContent.transcript(segments)
        let results = await SearchResults.find(ReaderSearch(content: content, query: "일정"))
        func update(_ content: ReadingContent, results: SearchResults?, request: Int, followsEnd: Bool) {
            coordinator.update(
                view, content: content, results: results, current: results?.matches.first,
                jumpRequest: request, followsEnd: followsEnd
            )
        }

        update(content, results: results, request: 1, followsEnd: false)
        window.layoutIfNeeded()
        update(content, results: results, request: 1, followsEnd: true)
        try #require(view.visibleRect.minY > 0)

        let last = TranscriptSegment(offsetMs: 200_000, speaker: "Them", text: "마지막")
        let updated = ReadingContent.transcript(segments + [last])
        update(updated, results: nil, request: 1, followsEnd: true)
        let refreshed = await SearchResults.find(ReaderSearch(content: updated, query: "일정"))
        update(updated, results: refreshed, request: 1, followsEnd: true)
        #expect(view.bounds.height - view.visibleRect.maxY <= 60)
        update(updated, results: refreshed, request: 2, followsEnd: false)
        #expect(view.visibleRect.minY <= 60)
    }

    @Test func distantSearchResultIsVisibleAndHighlightedInLongTranscript() async throws {
        let (window, view) = try makeTextWindow()
        let layout = try #require(view.textLayoutManager)
        let content = ReadingContent.transcript((0..<5400).map { index in
            TranscriptSegment(offsetMs: index * 2000, speaker: "You", text: "\(index)번 배포 일정")
        })
        let results = await SearchResults.find(ReaderSearch(content: content, query: "배포"))
        let coordinator = SelectableMeetingText.Coordinator()
        coordinator.update(view, content: content, results: nil, current: nil, jumpRequest: 0, followsEnd: false)
        window.layoutIfNeeded()
        layout.textViewportLayoutController.layoutViewport()
        for (index, match) in [results.matches.last, results.matches.first, results.matches.last].enumerated() {
            coordinator.update(view, content: content, results: results, current: match, jumpRequest: index + 1, followsEnd: false)
        }
        let target = (view.string as NSString).range(of: "배포", options: .backwards)
        let visible = try #require(layout.textViewportLayoutController.viewportRange)
        let start = layout.offset(from: layout.documentRange.location, to: visible.location)
        let end = layout.offset(from: layout.documentRange.location, to: visible.endLocation)
        #expect(start > 0 && start <= target.location && end >= target.upperBound)
        var highlighted: Int?
        layout.enumerateRenderingAttributes(from: visible.location, reverse: false) { manager, attributes, range in
            if attributes[.backgroundColor] as? NSColor == .systemYellow {
                highlighted = manager.offset(from: manager.documentRange.location, to: range.location)
            }
            return true
        }
        #expect(highlighted == target.location)
    }

    @Test func copiesAcrossParagraphsAndFindsDisplayedUnicode() async throws {
        let content = ReadingContent.markdown("### 일정\n- **목요일** 배포\n[문서](https://example.com) 확인")
        let view = NSTextView(usingTextLayoutManager: true)
        let storage = try #require(view.textStorage)
        let document = MeetingTextDocument()
        _ = document.update(storage, with: content)
        let results = await SearchResults.find(ReaderSearch(content: content, query: "목요일"))
        let match = try #require(results.matches.first)
        let range = document.range(for: match)
        #expect((view.string as NSString).substring(with: range) == "목요일")
        view.setSelectedRange(NSRange(location: 1, length: storage.length - 4))
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        #expect(view.writeSelection(to: pasteboard, types: view.writablePasteboardTypes))
        #expect(pasteboard.string(forType: .string) == "정\n• 목요일 배포\n문서")
    }

    @Test func newAndCorrectedTurnsKeepAnEarlierSelection() throws {
        let view = NSTextView(usingTextLayoutManager: true)
        let storage = try #require(view.textStorage)
        let document = MeetingTextDocument()
        let first = TranscriptSegment(offsetMs: 0, speaker: "You", text: "처음 발언")
        let second = TranscriptSegment(offsetMs: 2000, speaker: "Them", text: "두 번째 발언")
        let last = TranscriptSegment(offsetMs: 4000, speaker: "You", text: "세 번째")
        let corrected = TranscriptSegment(offsetMs: 4000, speaker: "You", text: "정정된 세 번째")
        _ = document.update(storage, with: .transcript([first, second]))
        let selection = (view.string as NSString).range(of: "처음 발언\n[00:02]\tThem\n두 번째")
        try #require(selection.location != NSNotFound)
        view.setSelectedRange(selection)
        _ = document.update(storage, with: .transcript([first, second, last]))
        #expect(view.selectedRange() == selection)
        _ = document.update(storage, with: .transcript([first, second, corrected]))
        #expect(view.selectedRange() == selection)
        #expect(view.string.hasSuffix("정정된 세 번째"))
    }
}
