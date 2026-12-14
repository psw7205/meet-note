import Foundation

public actor MarkdownNoteStore {
    private struct FileVersion: Equatable {
        let inode: ino_t
        let modified: timespec
        let changed: timespec
        let size: off_t

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.inode == rhs.inode && lhs.size == rhs.size
                && lhs.modified.tv_sec == rhs.modified.tv_sec && lhs.modified.tv_nsec == rhs.modified.tv_nsec
                && lhs.changed.tv_sec == rhs.changed.tv_sec && lhs.changed.tv_nsec == rhs.changed.tv_nsec
        }

        init?(_ url: URL) {
            var info = stat()
            guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
            inode = info.st_ino
            modified = info.st_mtimespec
            changed = info.st_ctimespec
            size = info.st_size
        }
    }

    private var cache: [URL: (version: FileVersion, note: MeetingNote)] = [:]

    public init() {}

    public func read(_ note: MeetingNote) throws -> MeetingNote {
        let raw = try readMarkdown(at: note.fileURL)
        return MarkdownCodec.parse(markdown: raw, fileURL: note.fileURL, fallbackDate: note.date)
    }

    private func readMarkdown(at url: URL) throws -> String {
        guard url.resolvingSymlinksInPath().path == url.path else {
            throw NoteStoreError.readOnlyExternalNote
        }
        return try String(contentsOf: url, encoding: .utf8)
    }

    public func loadAll(in directory: URL) throws -> [MeetingNote] {
        let resolvedDir = directory.resolvingSymlinksInPath().standardizedFileURL
        let fm = FileManager.default
        if !fm.fileExists(atPath: resolvedDir.path) {
            try fm.createDirectory(at: resolvedDir, withIntermediateDirectories: true)
            cache.removeAll()
            return []
        }

        let items: [URL]
        do {
            items = try fm.contentsOfDirectory(
                at: resolvedDir,
                includingPropertiesForKeys: [],
                options: [.skipsHiddenFiles]
            )
        } catch {
            throw NoteStoreError.directoryUnavailable(error.localizedDescription)
        }

        var next: [URL: (version: FileVersion, note: MeetingNote)] = [:]
        for item in items where item.pathExtension.lowercased() == "md" {
            try Task.checkCancellation()
            guard let version = FileVersion(item) else { continue }
            let url = item.standardizedFileURL
            if let cached = cache[url], cached.version == version {
                next[url] = cached
                continue
            }
            guard let raw = try? readMarkdown(at: url) else { continue }
            let modified = version.modified
            let fallback = Date(timeIntervalSince1970: Double(modified.tv_sec) + Double(modified.tv_nsec) / 1e9)
            next[url] = (version, MarkdownCodec.parse(markdown: raw, fileURL: url, fallbackDate: fallback))
        }
        cache = next
        return next.values.map(\.note).sorted { lhs, rhs in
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
        let displayTitle = title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? Self.defaultTitle(for: date)
            : title.trimmingCharacters(in: .whitespacesAndNewlines)

        let draft = MeetingNote(
            fileURL: fileURL,
            date: date,
            durationText: nil,
            hexID: hexID,
            status: .recording,
            origin: .managed,
            title: displayTitle,
            summaries: [],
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
        let currentRaw = try readMarkdown(at: note.fileURL)
        let updatedRaw = try SummarySectionUpdater.replaceTitle(in: currentRaw, newTitle: newTitle)
        try saveAtomic(updatedRaw, to: note.fileURL)
        return MarkdownCodec.parse(markdown: updatedRaw, fileURL: note.fileURL, fallbackDate: note.date)
    }

    func updateStatus(of note: MeetingNote, to status: NoteStatus, durationText: String? = nil) throws -> MeetingNote {
        let current = try read(note)
        guard note.origin == .managed, current.hexID == note.hexID else { throw NoteStoreError.contentChanged }
        let updated = try SummarySectionUpdater.updateStatus(in: current.rawMarkdown, status: status, durationText: durationText)
        try saveAtomic(updated, to: note.fileURL)
        return MarkdownCodec.parse(markdown: updated, fileURL: note.fileURL, fallbackDate: note.date)
    }

    public func addSummary(
        of note: MeetingNote,
        summary: String,
        summarizer: String,
        promptName: String
    ) throws -> MeetingNote {
        guard note.origin == .managed else {
            throw NoteStoreError.readOnlyExternalNote
        }
        let current = try read(note)
        guard current.hexID == note.hexID, current.summaries == note.summaries,
              current.transcriptMarkdown == note.transcriptMarkdown else { throw NoteStoreError.contentChanged }
        let updatedRaw = try SummarySectionUpdater.addSummary(
            in: current.rawMarkdown,
            newSummary: summary,
            summarizer: summarizer,
            promptName: promptName
        )
        let updated = MarkdownCodec.parse(markdown: updatedRaw, fileURL: note.fileURL, fallbackDate: note.date)
        guard updated.transcriptMarkdown == current.transcriptMarkdown,
              updated.summaries.count == current.summaries.count + 1,
              updated.summaries.dropFirst().elementsEqual(current.summaries) else {
            throw NoteStoreError.invalidMarkdownStructure
        }
        try saveAtomic(updatedRaw, to: note.fileURL)
        return updated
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
        let current = try read(note)
        guard current.hexID == note.hexID, current.transcriptMarkdown == note.transcriptMarkdown else {
            throw NoteStoreError.contentChanged
        }
        if !current.transcriptMarkdown.isEmpty, !current.hasStructuredTranscript,
           !MarkdownCodec.formatSegments(segments).hasPrefix(current.transcriptMarkdown) {
            throw NoteStoreError.contentChanged
        }
        let updatedRaw = try SummarySectionUpdater.replaceTranscript(
            in: current.rawMarkdown,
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
        while FileManager.default.fileExists(atPath: candidate.path)
            || (try? FileManager.default.destinationOfSymbolicLink(atPath: candidate.path)) != nil {
            candidate = directory.appendingPathComponent("\(baseName)-\(suffix).md")
            suffix += 1
        }
        return candidate
    }
}
