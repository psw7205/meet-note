import Foundation
import NoteCore
import Testing

struct SummarySectionUpdaterTests {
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
