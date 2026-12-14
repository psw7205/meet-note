import Foundation

public enum SummarySectionUpdater {
    public static func addSummary(
        in rawMarkdown: String,
        newSummary: String,
        summarizer: String,
        promptName: String
    ) throws -> String {
        try assertManaged(rawMarkdown)
        let content = newSummary.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !content.isEmpty else { throw SummaryError.emptyOutput }
        guard !summarizer.contains(where: \.isNewline), !promptName.contains(where: \.isNewline),
              !summarizer.contains(" | "),
              ![content, summarizer, promptName].contains(where: { $0.contains("<!-- note:") }) else {
            throw NoteStoreError.invalidMarkdownStructure
        }

        var updated = upsertFrontmatterFields(
            in: rawMarkdown,
            updates: [("summarizer", summarizer), ("status", NoteStatus.done.rawValue)]
        )
        let block = MarkdownCodec.summaryBlock(SummaryVersion(
            createdAt: .now, summarizer: summarizer, promptName: promptName, markdown: content
        ))

        func includingLegacySummary(_ previous: Substring) -> String {
            let trimmed = previous.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return block }
            let (fields, _) = MarkdownCodec.splitFrontmatter(rawMarkdown)
            let legacy = SummaryVersion(
                createdAt: nil, summarizer: fields["summarizer"], promptName: nil,
                markdown: previous.trimmingCharacters(in: .newlines)
            )
            return block + "\n\n" + MarkdownCodec.summaryBlock(legacy)
        }

        if let first = try MarkdownCodec.summaryRanges(in: updated).first {
            let previous = MarkdownCodec.summaryContent(updated[first])
            if MarkdownCodec.versionHeader(in: previous.trimmingCharacters(in: .whitespacesAndNewlines)) != nil {
                updated.insert(contentsOf: block + "\n\n", at: first.lowerBound)
            } else {
                updated.replaceSubrange(first, with: includingLegacySummary(previous))
            }
        } else if let section = MarkdownCodec.sectionRange(in: updated, heading: "## 요약") {
            let blocks = includingLegacySummary(updated[section])
            updated.replaceSubrange(section, with: "\n\(blocks)\n\n")
        } else {
            guard let transcript = updated.range(of: #"(?m)^##[ \t]+전사 원문[ \t]*$"#, options: .regularExpression) else {
                throw NoteStoreError.invalidMarkdownStructure
            }
            updated.insert(contentsOf: "## 요약\n\(block)\n\n", at: transcript.lowerBound)
        }
        return updated
    }

    static func updateStatus(in raw: String, status: NoteStatus, durationText: String? = nil) throws -> String {
        try assertManaged(raw)
        var updates = [("status", status.rawValue)]
        if let durationText, !durationText.isEmpty {
            updates.append(("duration", durationText))
        }
        return upsertFrontmatterFields(in: raw, updates: updates)
    }

    public static func replaceTranscript(
        in rawMarkdown: String,
        segments: [TranscriptSegment],
        durationText: String?,
        status: NoteStatus
    ) throws -> String {
        let updatedFM = try updateStatus(in: rawMarkdown, status: status, durationText: durationText)
        let formatted = MarkdownCodec.formatSegments(segments)

        if let start = updatedFM.range(of: MarkdownCodec.transcriptStartMarker),
           let end = updatedFM.range(of: MarkdownCodec.transcriptEndMarker, range: start.upperBound..<updatedFM.endIndex)
        {
            let replacement = formatted.isEmpty ? "\n" : "\n\(formatted)\n"
            return String(updatedFM[..<start.upperBound]) + replacement + String(updatedFM[end.lowerBound...])
        }

        guard let range = MarkdownCodec.sectionRange(in: updatedFM, heading: "## 전사 원문") else {
            throw NoteStoreError.invalidMarkdownStructure
        }
        return updatedFM.replacingCharacters(in: range, with: "\n\(formatted)\n\n")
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
        let newline = markdown.hasPrefix("---\r\n") ? "\r\n" : "\n"
        let startIdx = markdown.index(markdown.startIndex, offsetBy: 4)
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

        let rebuiltYAML = lines.joined(separator: newline) + newline
        return String(markdown[..<startIdx]) + rebuiltYAML + String(markdown[endRange.lowerBound...])
    }
}
