import Foundation

public actor MarkdownNoteStore {
    public init() {}

    public func read(_ note: MeetingNote) throws -> MeetingNote {
        let raw = try String(contentsOf: note.fileURL, encoding: .utf8)
        return MarkdownCodec.parse(markdown: raw, fileURL: note.fileURL, fallbackDate: note.date)
    }

    public func loadAll(in directory: URL) throws -> [MeetingNote] {
        let resolvedDir = directory.resolvingSymlinksInPath().standardizedFileURL
        let fm = FileManager.default
        if !fm.fileExists(atPath: resolvedDir.path) {
            try fm.createDirectory(at: resolvedDir, withIntermediateDirectories: true)
            return []
        }

        let keys: [URLResourceKey] = [.isRegularFileKey, .contentModificationDateKey]
        let items: [URL]
        do {
            items = try fm.contentsOfDirectory(
                at: resolvedDir,
                includingPropertiesForKeys: keys,
                options: [.skipsHiddenFiles]
            )
        } catch {
            throw NoteStoreError.directoryUnavailable(error.localizedDescription)
        }

        var notes: [MeetingNote] = []
        for rawURL in items {
            try Task.checkCancellation()
            let url = rawURL.resolvingSymlinksInPath().standardizedFileURL
            guard url.pathExtension.lowercased() == "md" else { continue }
            let values = try? url.resourceValues(forKeys: Set(keys))
            guard values?.isRegularFile == true else { continue }
            guard let raw = try? String(contentsOf: url, encoding: .utf8) else { continue }
            let fallbackDate = values?.contentModificationDate ?? Date()
            notes.append(MarkdownCodec.parse(markdown: raw, fileURL: url, fallbackDate: fallbackDate))
        }

        return notes.sorted { lhs, rhs in
            if lhs.date != rhs.date {
                return lhs.date > rhs.date
            }
            return lhs.fileURL.lastPathComponent > rhs.fileURL.lastPathComponent
        }
    }

    public func createRecordingNote(
        in directory: URL,
        date: Date,
        title: String,
        hexID: String?
    ) throws -> MeetingNote {
        let resolvedDir = directory.resolvingSymlinksInPath().standardizedFileURL
        let fm = FileManager.default
        if !fm.fileExists(atPath: resolvedDir.path) {
            try fm.createDirectory(at: resolvedDir, withIntermediateDirectories: true)
        }

        let fileURL = nextAvailableFileURL(in: resolvedDir, date: date, title: title)
            .resolvingSymlinksInPath()
            .standardizedFileURL
        let displayTitle = title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? Self.defaultTitle(for: date)
            : title.trimmingCharacters(in: .whitespacesAndNewlines)

        let draft = MeetingNote(
            fileURL: fileURL,
            date: date,
            durationText: nil,
            hexID: hexID,
            summarizer: nil,
            status: .recording,
            origin: .managed,
            title: displayTitle,
            summaryMarkdown: "",
            transcriptMarkdown: "",
            segments: [],
            rawMarkdown: ""
        )
        let serialized = MarkdownCodec.serialize(note: draft)
        try saveAtomic(serialized, to: fileURL)
        let canonicalURL = fileURL.resolvingSymlinksInPath().standardizedFileURL
        return MarkdownCodec.parse(markdown: serialized, fileURL: canonicalURL, fallbackDate: date)
    }

    public func saveAtomic(_ content: String, to url: URL) throws {
        let fm = FileManager.default
        let dir = url.deletingLastPathComponent()
        if !fm.fileExists(atPath: dir.path) {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }

        let tmpURL = dir.appendingPathComponent(".note-tmp-\(UUID().uuidString)")
        guard let data = content.data(using: .utf8) else {
            throw NoteStoreError.invalidMarkdownStructure
        }
        try data.write(to: tmpURL, options: [.atomic])
        do {
            if fm.fileExists(atPath: url.path) {
                _ = try fm.replaceItemAt(url, withItemAt: tmpURL)
            } else {
                try fm.moveItem(at: tmpURL, to: url)
            }
        } catch {
            try? fm.removeItem(at: tmpURL)
            throw error
        }
    }

    public func updateTitle(of note: MeetingNote, to newTitle: String) throws -> MeetingNote {
        guard note.origin == .managed else {
            throw NoteStoreError.readOnlyExternalNote
        }
        let currentRaw = try String(contentsOf: note.fileURL, encoding: .utf8)
        let updatedRaw = try SummarySectionUpdater.replaceTitle(in: currentRaw, newTitle: newTitle)
        try saveAtomic(updatedRaw, to: note.fileURL)
        return MarkdownCodec.parse(markdown: updatedRaw, fileURL: note.fileURL, fallbackDate: note.date)
    }

    public func updateSummary(
        of note: MeetingNote,
        summary: String,
        summarizer: String,
        status: NoteStatus
    ) throws -> MeetingNote {
        guard note.origin == .managed else {
            throw NoteStoreError.readOnlyExternalNote
        }
        let currentRaw = try String(contentsOf: note.fileURL, encoding: .utf8)
        let updatedRaw = try SummarySectionUpdater.replaceSummary(
            in: currentRaw,
            newSummary: summary,
            summarizer: summarizer,
            status: status
        )
        try saveAtomic(updatedRaw, to: note.fileURL)
        return MarkdownCodec.parse(markdown: updatedRaw, fileURL: note.fileURL, fallbackDate: note.date)
    }

    public func updateTranscript(
        of note: MeetingNote,
        segments: [TranscriptSegment],
        durationText: String?,
        status: NoteStatus
    ) throws -> MeetingNote {
        guard note.origin == .managed else {
            throw NoteStoreError.readOnlyExternalNote
        }
        let currentRaw = try String(contentsOf: note.fileURL, encoding: .utf8)
        let updatedRaw = try SummarySectionUpdater.replaceTranscript(
            in: currentRaw,
            segments: segments,
            durationText: durationText,
            status: status
        )
        try saveAtomic(updatedRaw, to: note.fileURL)
        return MarkdownCodec.parse(markdown: updatedRaw, fileURL: note.fileURL, fallbackDate: note.date)
    }

    public func trash(_ note: MeetingNote) throws {
        guard try read(note).origin == .managed else { throw NoteStoreError.readOnlyExternalNote }
        try FileManager.default.trashItem(at: note.fileURL, resultingItemURL: nil)
    }

    public nonisolated func search(_ notes: [MeetingNote], query: String) async -> [MeetingNote] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return notes }
        return notes.filter { note in
            guard !Task.isCancelled else { return false }
            return note.title.localizedCaseInsensitiveContains(needle)
                || note.summaryMarkdown.localizedCaseInsensitiveContains(needle)
                || note.transcriptMarkdown.localizedCaseInsensitiveContains(needle)
                || note.rawMarkdown.localizedCaseInsensitiveContains(needle)
        }
    }

    public static func defaultTitle(for date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return "\(formatter.string(from: date)) 미팅"
    }

    static func sanitizeSlug(_ raw: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_ "))
        let filteredScalars = raw.unicodeScalars.map { scalar -> Character in
            if allowed.contains(scalar) {
                return Character(scalar)
            }
            return "-"
        }
        let collapsed = String(filteredScalars)
            .replacingOccurrences(of: #"\s+"#, with: "-", options: .regularExpression)
            .replacingOccurrences(of: #"-+"#, with: "-", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "-_"))

        if collapsed.isEmpty {
            return "meeting"
        }
        if collapsed.count > 48 {
            return String(collapsed.prefix(48)).trimmingCharacters(in: CharacterSet(charactersIn: "-_"))
        }
        return collapsed
    }

    private func nextAvailableFileURL(in directory: URL, date: Date, title: String) -> URL {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd_HHmm"
        let prefix = formatter.string(from: date)
        let slug = Self.sanitizeSlug(title)
        let baseName = "\(prefix)-\(slug)"

        var candidate = directory.appendingPathComponent("\(baseName).md")
        var suffix = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = directory.appendingPathComponent("\(baseName)-\(suffix).md")
            suffix += 1
        }
        return candidate
    }
}
