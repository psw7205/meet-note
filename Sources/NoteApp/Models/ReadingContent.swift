import NoteCore
import SwiftUI

enum ReadingContent: Equatable, Sendable {
    case transcript([TranscriptSegment])
    case markdown([ReadingParagraph])
    case plainText([ReadingParagraph])

    static func markdown(_ text: String, reusing previous: ReadingContent? = nil) -> Self {
        .markdown(paragraphs(text, markdown: true, previous: previous))
    }

    static func savedTranscript(_ note: MeetingNote, reusing previous: ReadingContent? = nil) -> Self {
        if note.hasStructuredTranscript { return .transcript(note.segments) }
        return .plainText(paragraphs(note.transcriptMarkdown, markdown: false, previous: previous))
    }

    private static func paragraphs(_ source: String, markdown: Bool, previous: ReadingContent?) -> [ReadingParagraph] {
        var reusable: [String: [ReadingParagraph]] = [:]
        switch (markdown, previous) {
        case (true, .markdown(let rows)), (false, .plainText(let rows)):
            reusable = Dictionary(grouping: rows.reversed(), by: \.source)
        default:
            break
        }
        var result: [ReadingParagraph] = []
        for line in source.split(whereSeparator: \.isNewline) {
            if Task.isCancelled { return [] }
            let raw = String(line)
            result.append(reusable[raw]?.popLast() ?? ReadingParagraph(source: raw, markdown: markdown))
        }
        return result
    }

    func rowID(at index: Int) -> String {
        switch self {
        case .transcript(let rows): rows[index].id
        case .markdown(let rows), .plainText(let rows): rows[index].id
        }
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

struct ReadingParagraph: Identifiable, Equatable, Sendable {
    let id = UUID().uuidString
    let source: String
    let text: AttributedString
    let isHeading: Bool

    init(source: String, markdown: Bool) {
        self.source = source
        guard markdown else {
            text = AttributedString(source)
            isHeading = false
            return
        }
        var line = source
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

struct PreparedNote: Sendable {
    let markdown: ReadingContent
    let transcript: ReadingContent

    @concurrent static func prepare(_ note: MeetingNote, reusing previous: Self?) async -> Self {
        let text = note.origin == .externalReadOnly ? note.rawMarkdown : note.summaryMarkdown
        return Self(
            markdown: .markdown(text, reusing: previous?.markdown),
            transcript: .savedTranscript(note, reusing: previous?.transcript)
        )
    }
}

struct SearchResults: Sendable {
    let search: ReaderSearch
    let matches: [TranscriptMatch]
    let byRow: [Int: [TranscriptMatch]]

    @concurrent static func find(_ search: ReaderSearch) async -> Self {
        let matches = await search.content.matches(query: search.query)
        return Self(search: search, matches: matches, byRow: Dictionary(grouping: matches, by: \.segmentIndex))
    }
}
