import Foundation
import NoteCore
import Testing

struct SummarySectionUpdaterTests {
    @Test func insertingMissingSummaryPreservesTranscriptAndFollowingSections() throws {
        let body = "## 전사 원문\n[00:01] You: 첫 줄\n둘째 줄\n## 메모\n보존\n"
        let updated = try SummarySectionUpdater.replaceSummary(
            in: "# 회의\n\(body)", newSummary: "결론", summarizer: "custom", status: .done
        )
        #expect(updated.hasSuffix(body))
        let note = MarkdownCodec.parse(markdown: updated, fileURL: URL(fileURLWithPath: "/a.md"), fallbackDate: .now)
        #expect(note.summaryMarkdown == "결론")
    }

    @Test func replacingUnmarkedTranscriptStopsAtNextHeading() throws {
        let tail = "## 메모\n보존\n"
        let updated = try SummarySectionUpdater.replaceTranscript(
            in: "# 회의\n## 전사 원문\n이전 내용\n\(tail)",
            segments: [TranscriptSegment(offsetMs: 0, speaker: "You", text: "교체")],
            durationText: "2s", status: .transcribed
        )
        #expect(updated.hasSuffix(tail))
        #expect(updated.contains("You: 교체"))
        #expect(!updated.contains("이전 내용"))
    }

    @Test func windowsNewlinesPreserveFirstFrontmatterKey() throws {
        let raw = "---\r\nhex_id: abc\r\nstatus: recording\r\n---\r\n# 회의\r\n## 전사 원문\r\n내용\r\n"
        let file = URL(fileURLWithPath: "/a.md")
        #expect(MarkdownCodec.parse(markdown: raw, fileURL: file, fallbackDate: .now).hexID == "abc")
        let updated = try SummarySectionUpdater.replaceSummary(
            in: raw, newSummary: "요약", summarizer: "custom", status: .done
        )
        let note = MarkdownCodec.parse(markdown: updated, fileURL: file, fallbackDate: .now)
        #expect(note.hexID == "abc")
        #expect(note.status == .done)
        #expect(note.transcriptMarkdown == "내용")
        #expect(updated.hasSuffix("## 전사 원문\r\n내용\r\n"))
    }

    @Test func replaceSummaryPreservesTranscriptByteForByteWithMarkers() throws {
        let transcriptBlock = """
        ## 전사 원문
        <!-- note:transcript:start -->
        [00:00] You: 특수문자 & 공백   그대로   유지되어야 함.
        [00:15] Them: 두 번째 줄 그대로.
        <!-- note:transcript:end -->
        """
        let original = """
        ---
        date: 2026-12-10T14:00:00+09:00
        duration: 58m
        hex_id: mtg-1
        summarizer: agy
        status: transcribed
        ---
        # 주간 회의

        ## 요약
        <!-- note:summary:start -->
        이전 요약
        <!-- note:summary:end -->

        \(transcriptBlock)
        """

        let updated = try SummarySectionUpdater.replaceSummary(
            in: original,
            newSummary: "### 핵심 요약\n- 새 요약 내용",
            summarizer: "claude",
            status: .done
        )

        #expect(updated.contains("summarizer: claude"))
        #expect(updated.contains("status: done"))
        #expect(updated.contains("- 새 요약 내용"))
        #expect(!updated.contains("이전 요약"))
        #expect(updated.hasSuffix(transcriptBlock))
    }

    @Test func replaceSummaryWorksWhenExternalEditorRemovedCommentMarkers() throws {
        let transcriptTail = """
        ## 전사 원문
        [00:00] You: 마커 없이도 이 구간은 바이트 단위로 유지.
        [00:12] Them: 네, 절대 건드리면 안 됩니다.
        """
        let original = """
        ---
        date: 2026-12-10T14:00:00+09:00
        hex_id: mtg-2
        status: done
        ---
        # 옵시디언 편집본

        ## 요약
        사용자가 옵시디언에서 마커를 지워버린 요약

        \(transcriptTail)
        """

        let updated = try SummarySectionUpdater.replaceSummary(
            in: original,
            newSummary: "### 핵심 요약\n- 재요약 성공",
            summarizer: "codex",
            status: .done
        )

        #expect(updated.contains("summarizer: codex"))
        #expect(updated.contains("- 재요약 성공"))
        #expect(!updated.contains("마커를 지워버린 요약"))
        #expect(updated.hasSuffix(transcriptTail))
    }

    @Test func replaceSummaryRefusesExternalReadOnlyNote() {
        let external = """
        # 외부 노트

        그냥 일반 마크다운입니다.
        """

        #expect(throws: NoteStoreError.readOnlyExternalNote) {
            try SummarySectionUpdater.replaceSummary(
                in: external,
                newSummary: "요약",
                summarizer: "agy",
                status: .done
            )
        }
    }
}
