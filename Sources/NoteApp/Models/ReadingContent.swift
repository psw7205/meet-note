import NoteCore
import SwiftUI

enum ReadingContent: Equatable, Sendable {
    case transcript([TranscriptSegment])
    case markdown([ReadingParagraph])
    case plainText([ReadingParagraph])

    static func markdown(_ text: String) -> Self {
        .markdown(text.split(whereSeparator: \.isNewline).map { ReadingParagraph(markdown: String($0)) })
    }

    static func savedTranscript(_ note: MeetingNote) -> Self {
        guard note.segments.isEmpty else { return .transcript(note.segments) }
        return .plainText(note.transcriptMarkdown.split(whereSeparator: \.isNewline).map {
            ReadingParagraph(text: AttributedString(String($0)))
        })
    }

    var isTranscript: Bool {
        if case .markdown = self { return false }
        return true
    }

    @concurrent func matches(query: String) async -> [TranscriptMatch] {
        switch self {
        case .transcript(let segments):
            return TranscriptSearchEngine.matches(in: segments, query: query)
        case .markdown(let rows), .plainText(let rows):
            return TranscriptSearchEngine.matches(in: rows, query: query) { String($0.text.characters) }
        }
    }
}

struct ReadingParagraph: Equatable, Sendable {
    let text: AttributedString
    let isHeading: Bool

    init(text: AttributedString) {
        self.text = text
        isHeading = false
    }

    init(markdown: String) {
        var line = markdown
        let hashes = line.prefix(while: { $0 == "#" }).count
        isHeading = (1...6).contains(hashes) && line.dropFirst(hashes).first == " "
        if isHeading {
            line.removeFirst(hashes + 1)
        } else if line.hasPrefix("- [ ] ") {
            line = "☐ " + line.dropFirst(6)
        } else if line.hasPrefix("- [x] ") || line.hasPrefix("- [X] ") {
            line = "☑ " + line.dropFirst(6)
        } else if line.hasPrefix("- ") || line.hasPrefix("* ") {
            line = "• " + line.dropFirst(2)
        }
        text = (try? AttributedString(markdown: line, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(line)
    }
}

struct ReaderSearch: Equatable, Sendable {
    let content: ReadingContent
    let query: String
}
