import Foundation
import NoteCore
import Testing

struct TranscriptSearchEngineTests {
    @Test func findsKoreanAndCaseInsensitiveMatchesAcrossSegments() {
        let segments = [
            TranscriptSegment(offsetMs: 0, speaker: "You", text: "배포 일정은 다음 주 목요일입니다. QA 준비해 주세요."),
            TranscriptSegment(offsetMs: 5000, speaker: "Them", text: "qa 마감은 화요일, 배포 점검은 수요일에 합시다."),
            TranscriptSegment(offsetMs: 9000, speaker: "You", text: "네, 알겠습니다."),
        ]

        let deployMatches = TranscriptSearchEngine.matches(in: segments, query: "배포")
        #expect(deployMatches.count == 2)
        #expect(deployMatches[0].segmentIndex == 0)
        #expect(deployMatches[1].segmentIndex == 1)

        let qaMatches = TranscriptSearchEngine.matches(in: segments, query: "QA")
        #expect(qaMatches.count == 2)
        #expect(qaMatches[0].segmentIndex == 0)
        #expect(qaMatches[1].segmentIndex == 1)

        #expect(TranscriptSearchEngine.matches(in: segments, query: "   ").isEmpty)
        #expect(TranscriptSearchEngine.matches(in: "Hello hello HELLO", query: "hello").count == 3)
    }
}
