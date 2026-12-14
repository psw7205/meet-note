import Foundation

public enum MarkdownCodec {
    public static let summaryStartMarker = "<!-- note:summary:start -->"
    public static let summaryEndMarker = "<!-- note:summary:end -->"
    public static let transcriptStartMarker = "<!-- note:transcript:start -->"
    public static let transcriptEndMarker = "<!-- note:transcript:end -->"

    public static func formatTimestamp(offsetMs: Int) -> String {
        let totalSeconds = max(0, offsetMs) / 1000
        let hours = totalSeconds / 3600
        let minutes = (totalSeconds % 3600) / 60
        let seconds = totalSeconds % 60
        if hours > 0 {
            return String(format: "[%d:%02d:%02d]", hours, minutes, seconds)
        }
        return String(format: "[%02d:%02d]", minutes, seconds)
    }

    public static func formatSegments(_ segments: [TranscriptSegment]) -> String {
        segments.map { segment in
            "\(formatTimestamp(offsetMs: segment.offsetMs)) \(segment.speaker): \(segment.text)"
        }.joined(separator: "\n")
    }

    public static func parse(markdown: String, fileURL: URL, fallbackDate: Date) -> MeetingNote {
        let (frontmatter, body) = splitFrontmatter(markdown)
        let date = frontmatter["date"].flatMap(parseISO8601Date) ?? fallbackDate
        let durationText = frontmatter["duration"].flatMap { $0.isEmpty ? nil : $0 }
        let hexID = frontmatter["hex_id"].flatMap { $0.isEmpty ? nil : $0 }
        let summarizer = frontmatter["summarizer"].flatMap { $0.isEmpty ? nil : $0 }
        let hasTranscriptHeading = body.range(of: "(?m)^##\\s+전사 원문\\s*$", options: .regularExpression) != nil

        let origin: NoteOrigin = (hexID != nil || hasTranscriptHeading) ? .managed : .externalReadOnly

        let summaryMarkdown = extractSection(
            in: body,
            startMarker: summaryStartMarker,
            endMarker: summaryEndMarker,
            heading: "## 요약"
        )
        let transcriptMarkdown = extractSection(
            in: body,
            startMarker: transcriptStartMarker,
            endMarker: transcriptEndMarker,
            heading: "## 전사 원문"
        )

        let segments = parseSegments(from: transcriptMarkdown)
        let status: NoteStatus = frontmatter["status"].flatMap(NoteStatus.init(rawValue:)) ?? (
            summaryMarkdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? .transcribed : .done
        )
        let title = extractTitle(from: body) ?? fileURL.deletingPathExtension().lastPathComponent

        return MeetingNote(
            fileURL: fileURL,
            date: date,
            durationText: durationText,
            hexID: hexID,
            summarizer: summarizer,
            status: status,
            origin: origin,
            title: title,
            summaryMarkdown: summaryMarkdown,
            transcriptMarkdown: transcriptMarkdown,
            segments: segments,
            rawMarkdown: markdown
        )
    }

    public static func serialize(note: MeetingNote) -> String {
        var fmLines: [String] = ["---"]
        fmLines.append("date: \(formatISO8601Date(note.date))")
        if let durationText = note.durationText, !durationText.isEmpty {
            fmLines.append("duration: \(durationText)")
        }
        if let hexID = note.hexID, !hexID.isEmpty {
            fmLines.append("hex_id: \(hexID)")
        }
        if let summarizer = note.summarizer, !summarizer.isEmpty {
            fmLines.append("summarizer: \(summarizer)")
        }
        fmLines.append("status: \(note.status.rawValue)")
        fmLines.append("---")

        let transcriptBody = note.segments.isEmpty ? note.transcriptMarkdown : formatSegments(note.segments)
        let summaryBody = note.summaryMarkdown.trimmingCharacters(in: .whitespacesAndNewlines)

        var lines: [String] = fmLines
        lines.append("# \(note.title)")
        lines.append("")
        lines.append("## 요약")
        lines.append(summaryStartMarker)
        if !summaryBody.isEmpty {
            lines.append(summaryBody)
        }
        lines.append(summaryEndMarker)
        lines.append("")
        lines.append("## 전사 원문")
        lines.append(transcriptStartMarker)
        if !transcriptBody.isEmpty {
            lines.append(transcriptBody)
        }
        lines.append(transcriptEndMarker)
        return lines.joined(separator: "\n") + "\n"
    }

    static func splitFrontmatter(_ markdown: String) -> ([String: String], String) {
        let normalized = markdown
        guard normalized.hasPrefix("---\n") || normalized.hasPrefix("---\r\n") else {
            return ([:], normalized)
        }
        let startIdx = normalized.index(normalized.startIndex, offsetBy: 4)
        let remainder = normalized[startIdx...]
        guard let endRange = remainder.range(of: "(?m)^---\\s*$", options: .regularExpression) else {
            return ([:], normalized)
        }

        let yamlBlock = remainder[..<endRange.lowerBound]
        var dict: [String: String] = [:]
        for rawLine in yamlBlock.split(whereSeparator: \.isNewline) {
            let line = String(rawLine)
            guard let colonIdx = line.firstIndex(of: ":") else { continue }
            let key = line[..<colonIdx].trimmingCharacters(in: .whitespaces)
            let value = line[line.index(after: colonIdx)...].trimmingCharacters(in: .whitespaces)
            if !key.isEmpty {
                dict[key] = value
            }
        }

        var bodyStart = endRange.upperBound
        while bodyStart < normalized.endIndex && normalized[bodyStart].isNewline {
            bodyStart = normalized.index(after: bodyStart)
        }
        return (dict, String(normalized[bodyStart...]))
    }

    static func extractTitle(from body: String) -> String? {
        for rawLine in body.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("# ") {
                let value = String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                if !value.isEmpty {
                    return value
                }
            }
        }
        return nil
    }

    static func extractSection(in body: String, startMarker: String, endMarker: String, heading: String) -> String {
        if let start = body.range(of: startMarker),
           let end = body.range(of: endMarker, range: start.upperBound..<body.endIndex)
        {
            return String(body[start.upperBound..<end.lowerBound])
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }

        guard let range = sectionRange(in: body, heading: heading) else { return "" }
        return String(body[range]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func sectionRange(in text: String, heading: String) -> Range<String.Index>? {
        let pattern = "(?m)^" + NSRegularExpression.escapedPattern(for: heading) + "[ \\t]*$"
        guard let header = text.range(of: pattern, options: .regularExpression) else { return nil }
        let next = text[header.upperBound...].range(of: #"(?m)^##[ \t]+"#, options: .regularExpression)
        return header.upperBound..<(next?.lowerBound ?? text.endIndex)
    }

    static func parseSegments(from transcriptMarkdown: String) -> [TranscriptSegment] {
        var result: [TranscriptSegment] = []
        var occurrences: [String: Int] = [:]
        let pattern = #"^\[(?:(\d+):)?(\d{1,2}):(\d{2})\]\s+([^:]+):\s*(.*)$"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }

        for rawLine in transcriptMarkdown.split(whereSeparator: \.isNewline) {
            let line = String(rawLine)
            let nsRange = NSRange(line.startIndex..<line.endIndex, in: line)
            guard let match = regex.firstMatch(in: line, range: nsRange) else { continue }

            let hours: Int
            if let hRange = Range(match.range(at: 1), in: line), let h = Int(line[hRange]) {
                hours = h
            } else {
                hours = 0
            }
            guard let mRange = Range(match.range(at: 2), in: line), let minutes = Int(line[mRange]),
                  let sRange = Range(match.range(at: 3), in: line), let seconds = Int(line[sRange]),
                  let spRange = Range(match.range(at: 4), in: line),
                  let textRange = Range(match.range(at: 5), in: line)
            else { continue }

            guard hours < Int.max / 3_600_000 - 1 else { continue }
            let offsetMs = ((hours * 3600) + (minutes * 60) + seconds) * 1000
            let speaker = String(line[spRange]).trimmingCharacters(in: .whitespaces)
            let text = String(line[textRange])
            let key = "\(offsetMs)-\(speaker)"
            let occurrence = occurrences[key, default: 0]
            occurrences[key] = occurrence + 1
            result.append(TranscriptSegment(id: "\(key)-\(occurrence)", offsetMs: offsetMs, speaker: speaker, text: text))
        }
        return result
    }

    static func parseISO8601Date(_ raw: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: raw) {
            return date
        }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: raw)
    }

    static func formatISO8601Date(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        formatter.timeZone = .current
        return formatter.string(from: date)
    }
}
