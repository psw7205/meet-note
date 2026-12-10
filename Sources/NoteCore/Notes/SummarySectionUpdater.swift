import Foundation

public enum SummarySectionUpdater {
    public static func replaceSummary(
        in rawMarkdown: String,
        newSummary: String,
        summarizer: String,
        status: NoteStatus
    ) throws -> String {
        try assertManaged(rawMarkdown)

        let updatedFM = upsertFrontmatterFields(
            in: rawMarkdown,
            updates: [("summarizer", summarizer), ("status", status.rawValue)]
        )
        let trimmedSummary = newSummary.trimmingCharacters(in: .whitespacesAndNewlines)

        if let start = updatedFM.range(of: MarkdownCodec.summaryStartMarker),
           let end = updatedFM.range(of: MarkdownCodec.summaryEndMarker, range: start.upperBound..<updatedFM.endIndex)
        {
            let replacement = trimmedSummary.isEmpty ? "\n" : "\n\(trimmedSummary)\n"
            return String(updatedFM[..<start.upperBound]) + replacement + String(updatedFM[end.lowerBound...])
        }

        guard let summaryHeading = updatedFM.range(of: "(?m)^##\\s+요약\\s*$", options: .regularExpression) else {
            throw NoteStoreError.invalidMarkdownStructure
        }
        let afterHeading = updatedFM[summaryHeading.upperBound...]
        if let nextHeading = afterHeading.range(of: "(?m)^##\\s+", options: .regularExpression) {
            let prefix = String(updatedFM[..<summaryHeading.upperBound])
            let tail = String(updatedFM[nextHeading.lowerBound...])
            let body = trimmedSummary.isEmpty ? "\n\n" : "\n\(trimmedSummary)\n\n"
            return prefix + body + tail
        }

        let prefix = String(updatedFM[..<summaryHeading.upperBound])
        let body = trimmedSummary.isEmpty ? "\n" : "\n\(trimmedSummary)\n"
        return prefix + body
    }

    public static func replaceTranscript(
        in rawMarkdown: String,
        segments: [TranscriptSegment],
        durationText: String?,
        status: NoteStatus
    ) throws -> String {
        try assertManaged(rawMarkdown)

        var updates: [(String, String)] = [("status", status.rawValue)]
        if let durationText, !durationText.isEmpty {
            updates.insert(("duration", durationText), at: 0)
        }
        let updatedFM = upsertFrontmatterFields(in: rawMarkdown, updates: updates)
        let formatted = MarkdownCodec.formatSegments(segments)

        if let start = updatedFM.range(of: MarkdownCodec.transcriptStartMarker),
           let end = updatedFM.range(of: MarkdownCodec.transcriptEndMarker, range: start.upperBound..<updatedFM.endIndex)
        {
            let replacement = formatted.isEmpty ? "\n" : "\n\(formatted)\n"
            return String(updatedFM[..<start.upperBound]) + replacement + String(updatedFM[end.lowerBound...])
        }

        guard let transcriptHeading = updatedFM.range(of: "(?m)^##\\s+전사 원문\\s*$", options: .regularExpression) else {
            throw NoteStoreError.invalidMarkdownStructure
        }
        let prefix = String(updatedFM[..<transcriptHeading.upperBound])
        let body = formatted.isEmpty ? "\n" : "\n\(formatted)\n"
        return prefix + body
    }

    public static func replaceTitle(in rawMarkdown: String, newTitle: String) throws -> String {
        try assertManaged(rawMarkdown)
        let cleaned = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else {
            throw NoteStoreError.invalidMarkdownStructure
        }
        if let headingRange = rawMarkdown.range(of: "(?m)^#\\s+.*$", options: .regularExpression) {
            return rawMarkdown.replacingCharacters(in: headingRange, with: "# \(cleaned)")
        }
        let (_, body) = MarkdownCodec.splitFrontmatter(rawMarkdown)
        if let bodyRange = rawMarkdown.range(of: body) {
            return String(rawMarkdown[..<bodyRange.lowerBound]) + "# \(cleaned)\n\n" + body
        }
        return "# \(cleaned)\n\n" + rawMarkdown
    }

    private static func assertManaged(_ rawMarkdown: String) throws {
        let (fm, body) = MarkdownCodec.splitFrontmatter(rawMarkdown)
        let hasHexID = fm["hex_id"].map { !$0.isEmpty } ?? false
        let hasTranscriptHeading = body.range(of: "(?m)^##\\s+전사 원문\\s*$", options: .regularExpression) != nil
        guard hasHexID || hasTranscriptHeading else {
            throw NoteStoreError.readOnlyExternalNote
        }
    }

    private static func upsertFrontmatterFields(in markdown: String, updates: [(String, String)]) -> String {
        guard markdown.hasPrefix("---\n") || markdown.hasPrefix("---\r\n") else {
            let fmLines = ["---"] + updates.map { "\($0.0): \($0.1)" } + ["---", ""]
            return fmLines.joined(separator: "\n") + markdown
        }
        let headerLen = markdown.hasPrefix("---\r\n") ? 5 : 4
        let startIdx = markdown.index(markdown.startIndex, offsetBy: headerLen)
        let remainder = markdown[startIdx...]
        guard let endRange = remainder.range(of: "(?m)^---\\s*$", options: .regularExpression) else {
            return markdown
        }

        let yamlContent = String(remainder[..<endRange.lowerBound])
        var lines = yamlContent.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(String.init)
        if lines.last == "" {
            lines.removeLast()
        }

        for (key, value) in updates {
            let prefix = "\(key):"
            if let existingIdx = lines.firstIndex(where: { $0.trimmingCharacters(in: .whitespaces).hasPrefix(prefix) }) {
                lines[existingIdx] = "\(key): \(value)"
            } else {
                lines.append("\(key): \(value)")
            }
        }

        let rebuiltYAML = lines.joined(separator: "\n") + "\n"
        return String(markdown[..<startIdx]) + rebuiltYAML + String(markdown[endRange.lowerBound...])
    }
}
