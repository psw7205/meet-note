import Foundation

public struct TranscriptMatch: Identifiable, Equatable, Sendable {
    public let id: String
    public let segmentIndex: Int
    public let range: Range<String.Index>

    public init(id: String, segmentIndex: Int, range: Range<String.Index>) {
        self.id = id
        self.segmentIndex = segmentIndex
        self.range = range
    }
}

public struct TranscriptSearchEngine: Sendable {
    public static func matches(in segments: [TranscriptSegment], query: String) -> [TranscriptMatch] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return [] }

        var results: [TranscriptMatch] = []
        for (index, segment) in segments.enumerated() {
            let ranges = matches(in: segment.text, query: needle)
            for (occurrence, range) in ranges.enumerated() {
                results.append(
                    TranscriptMatch(
                        id: "\(index)-\(occurrence)",
                        segmentIndex: index,
                        range: range
                    )
                )
            }
        }
        return results
    }

    public static func matches(in text: String, query: String) -> [Range<String.Index>] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return [] }

        var ranges: [Range<String.Index>] = []
        var searchStart = text.startIndex
        while searchStart < text.endIndex,
              let range = text.range(
                  of: needle,
                  options: [.caseInsensitive, .diacriticInsensitive],
                  range: searchStart..<text.endIndex
              )
        {
            ranges.append(range)
            searchStart = range.upperBound
        }
        return ranges
    }
}
