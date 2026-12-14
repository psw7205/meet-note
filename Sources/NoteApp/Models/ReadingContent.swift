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
        var reusable: [String: ReadingParagraph] = [:]
        switch (markdown, previous) {
        case (true, .markdown(let rows)), (false, .plainText(let rows)):
            for row in rows { reusable[row.source] = row }
        default:
            break
        }
        var result: [ReadingParagraph] = []
        for line in source.split(whereSeparator: \.isNewline) {
            if Task.isCancelled { return [] }
            let raw = String(line)
            result.append(reusable[raw] ?? ReadingParagraph(source: raw, markdown: markdown))
        }
        return result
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
    private let markdownSource: String
    private let transcriptSource: String
    private let markdown: ReadingContent
    private let transcript: ReadingContent

    func markdown(for source: String) -> ReadingContent? {
        source == markdownSource ? markdown : nil
    }

    func transcript(for source: String) -> ReadingContent? {
        source == transcriptSource ? transcript : nil
    }

    @concurrent static func prepare(_ note: MeetingNote, markdown: String, reusing previous: Self?) async -> Self {
        Self(
            markdownSource: markdown,
            transcriptSource: note.transcriptMarkdown,
            markdown: previous?.markdown(for: markdown) ?? .markdown(markdown, reusing: previous?.markdown),
            transcript: previous?.transcript(for: note.transcriptMarkdown) ?? .savedTranscript(note, reusing: previous?.transcript)
        )
    }
}

struct SearchResults: Sendable {
    struct Match: Sendable, Equatable {
        let segmentIndex: Int
        let range: NSRange
    }

    let search: ReaderSearch
    let matches: [Match]

    @concurrent static func find(_ search: ReaderSearch) async -> Self {
        let matches = await search.content.matches(query: search.query)
        var locations: [Match] = []
        locations.reserveCapacity(matches.count)
        for match in matches {
            if Task.isCancelled { break }
            let range: NSRange
            switch search.content {
            case .transcript(let segments):
                range = NSRange(match.range, in: segments[match.segmentIndex].text)
            case .markdown(let rows), .plainText(let rows):
                range = NSRange(match.range, in: String(rows[match.segmentIndex].text.characters))
            }
            locations.append(Match(segmentIndex: match.segmentIndex, range: range))
        }
        return Self(search: search, matches: locations)
    }
}
