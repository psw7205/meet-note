import Foundation
import NoteCore
import Testing

struct MarkdownCodecTests {
    @Test func parsesManagedNoteWithFrontmatterMarkersAndSegments() {
        let markdown = """
        ---
        date: 2026-12-10T14:00:00+09:00
        duration: 58m
        hex_id: 1790000500000-1002
        summarizer: agy
        status: done
        ---
        # 2026-12-10 스프린트 미팅

        ## 요약
        <!-- note:summary:start -->
        ### 핵심 요약
        - 배포 일정 확정
        <!-- note:summary:end -->

        ## 전사 원문
        <!-- note:transcript:start -->
        [00:00] You: 배포 일정 정리합시다.
        [1:02:05] Them: 다음 주 목요일로 맞추죠.
        <!-- note:transcript:end -->
        """
        let url = URL(fileURLWithPath: "/tmp/2026-12-10_1400-sprint.md")
        let fallback = Date(timeIntervalSince1970: 0)

        let note = MarkdownCodec.parse(markdown: markdown, fileURL: url, fallbackDate: fallback)

        #expect(note.origin == .managed)
        #expect(note.status == .done)
        #expect(note.durationText == "58m")
        #expect(note.hexID == "1790000500000-1002")
        #expect(note.summarizer == "agy")
        #expect(note.title == "2026-12-10 스프린트 미팅")
        #expect(note.summaryMarkdown.contains("배포 일정 확정"))
        #expect(note.segments.count == 2)
        #expect(note.segments[0].offsetMs == 0)
        #expect(note.segments[0].speaker == "You")
        #expect(note.segments[0].text == "배포 일정 정리합시다.")
        #expect(note.segments[1].offsetMs == 3_725_000)
        #expect(note.segments[1].speaker == "Them")
        #expect(note.segments[1].text == "다음 주 목요일로 맞추죠.")
    }

    @Test func parsesExternalMarkdownWithoutHexIdOrTranscriptAsReadOnly() {
        let markdown = """
        # 개인 메모

        그냥 일반 마크다운 파일입니다.
        """
        let url = URL(fileURLWithPath: "/tmp/random-note.md")
        let fallback = Date(timeIntervalSince1970: 1_700_000_000)

        let note = MarkdownCodec.parse(markdown: markdown, fileURL: url, fallbackDate: fallback)

        #expect(note.origin == .externalReadOnly)
        #expect(note.title == "개인 메모")
        #expect(note.date == fallback)
        #expect(note.hexID == nil)
        #expect(note.segments.isEmpty)
    }

    @Test func parsesExternalMarkdownWithoutHeadingUsingFilenameAsTitle() {
        let markdown = "헤딩이 없는 일반 텍스트 노트"
        let url = URL(fileURLWithPath: "/tmp/scratchpad.md")
        let fallback = Date(timeIntervalSince1970: 1_700_000_000)

        let note = MarkdownCodec.parse(markdown: markdown, fileURL: url, fallbackDate: fallback)

        #expect(note.origin == .externalReadOnly)
        #expect(note.title == "scratchpad")
    }

    @Test func formatTimestampSwitchesToHoursAtOneHour() {
        #expect(MarkdownCodec.formatTimestamp(offsetMs: 0) == "[00:00]")
        #expect(MarkdownCodec.formatTimestamp(offsetMs: 65_000) == "[01:05]")
        #expect(MarkdownCodec.formatTimestamp(offsetMs: 3_725_000) == "[1:02:05]")
    }
}
