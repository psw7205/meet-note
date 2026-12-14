import Foundation
import NoteCore
import Testing

struct MarkdownNoteStoreTests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("note-store-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test func createRecordingNoteSanitizesKoreanEmojiSpecialCharsAndResolvesSameMinuteCollision() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = MarkdownNoteStore()
        var components = DateComponents()
        components.year = 2026
        components.month = 12
        components.day = 10
        components.hour = 14
        components.minute = 5
        components.timeZone = .current
        let date = try #require(Calendar.current.date(from: components))

        let first = try await store.createRecordingNote(
            in: dir,
            date: date,
            title: "팀/주간:미팅 🚀",
            hexID: "hex-1"
        )
        let second = try await store.createRecordingNote(
            in: dir,
            date: date,
            title: "팀/주간:미팅 🚀",
            hexID: "hex-2"
        )

        #expect(first.fileURL != second.fileURL)
        #expect(!first.fileURL.lastPathComponent.contains("/"))
        #expect(!first.fileURL.lastPathComponent.contains(":"))
        #expect(first.fileURL.lastPathComponent.hasPrefix("2026-12-10_1405-"))
        #expect(first.fileURL.lastPathComponent.hasSuffix(".md"))
        #expect(second.fileURL.lastPathComponent.hasSuffix("-2.md"))
        #expect(FileManager.default.fileExists(atPath: first.fileURL.path))
        #expect(FileManager.default.fileExists(atPath: second.fileURL.path))

        let reloadedFirst = try String(contentsOf: first.fileURL, encoding: .utf8)
        #expect(reloadedFirst.contains("hex_id: hex-1"))
    }

    @Test func remoteSnapshotCannotEraseHandwrittenTranscriptLines() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("mixed.md")
        let original = "# 회의\n## 전사 원문\n[00:00] You: 발언\n직접 적은 발언"
        try original.write(to: file, atomically: true, encoding: .utf8)
        let store = MarkdownNoteStore()
        let note = try #require(try await store.loadAll(in: dir).first)
        await #expect(throws: NoteStoreError.contentChanged) {
            try await store.updateTranscript(of: note, segments: note.segments, durationText: nil, status: .transcribed)
        }
        #expect(try String(contentsOf: file, encoding: .utf8) == original)
    }

    @Test func ignoresSymlinksAndRejectsReplacedFilesBeforeEditing() async throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let dir = root.appendingPathComponent("notes")
        let store = MarkdownNoteStore()
        let original = try await store.createRecordingNote(in: dir, date: .now, title: "회의", hexID: "id")
        let loaded = try #require(try await store.loadAll(in: dir).first)
        let outside = root.appendingPathComponent("outside.md")
        let fm = FileManager.default
        try fm.moveItem(at: original.fileURL, to: outside)
        try fm.createSymbolicLink(at: original.fileURL, withDestinationURL: outside)
        #expect(try await store.loadAll(in: dir).isEmpty)
        await #expect(throws: NoteStoreError.readOnlyExternalNote) { try await store.updateTitle(of: loaded, to: "변경") }
        #expect(try String(contentsOf: outside, encoding: .utf8) == original.rawMarkdown)
    }

    @Test func reloadDetectsSameLengthReplacementWithRestoredDateAndDeletion() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("item.md")
        try "# One".write(to: file, atomically: true, encoding: .utf8)
        let store = MarkdownNoteStore()
        let first = try #require(try await store.loadAll(in: dir).first)
        #expect(try await store.loadAll(in: dir) == [first])
        try "# Two".write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: first.date], ofItemAtPath: file.path)
        #expect(try await store.loadAll(in: dir).first?.title == "Two")
        try FileManager.default.removeItem(at: file)
        #expect(try await store.loadAll(in: dir).isEmpty)
    }

    @Test func loadAllScansOnlyTopLevelMarkdownFilesFlatlySortedByDateDescending() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let subDir = dir.appendingPathComponent("nested", isDirectory: true)
        let obsidianDir = dir.appendingPathComponent(".obsidian", isDirectory: true)
        try FileManager.default.createDirectory(at: subDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: obsidianDir, withIntermediateDirectories: true)

        try "# Nested".write(to: subDir.appendingPathComponent("nested.md"), atomically: true, encoding: .utf8)
        try "# Obsidian".write(to: obsidianDir.appendingPathComponent("config.md"), atomically: true, encoding: .utf8)
        try "# Hidden".write(to: dir.appendingPathComponent(".hidden.md"), atomically: true, encoding: .utf8)
        try "plain text".write(to: dir.appendingPathComponent("readme.txt"), atomically: true, encoding: .utf8)

        let store = MarkdownNoteStore()
        let olderDate = Date(timeIntervalSince1970: 1_700_000_000)
        let newerDate = Date(timeIntervalSince1970: 1_700_010_000)

        let older = try await store.createRecordingNote(in: dir, date: olderDate, title: "이전 미팅", hexID: "old")
        let newer = try await store.createRecordingNote(in: dir, date: newerDate, title: "최신 미팅", hexID: "new")

        let notes = try await store.loadAll(in: dir)
        #expect(notes.count == 2)
        #expect(notes[0].fileURL == newer.fileURL)
        #expect(notes[1].fileURL == older.fileURL)
    }

    @Test func updateTitleMutatesHeadingOnlyAndKeepsFilenameImmutable() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = MarkdownNoteStore()
        let created = try await store.createRecordingNote(in: dir, date: Date(), title: "초기 제목", hexID: "h1")
        let updated = try await store.updateTitle(of: created, to: "확정된 스프린트 제목")

        #expect(updated.fileURL == created.fileURL)
        #expect(updated.title == "확정된 스프린트 제목")
        let disk = try String(contentsOf: created.fileURL, encoding: .utf8)
        #expect(disk.contains("# 확정된 스프린트 제목"))
    }

    @Test func missingFileIsNotRecreatedFromAStaleSnapshot() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = MarkdownNoteStore()
        let note = try await store.createRecordingNote(in: dir, date: .now, title: "회의", hexID: "id")
        try FileManager.default.removeItem(at: note.fileURL)
        await #expect(throws: CocoaError.self) {
            try await store.updateTitle(of: note, to: "편집 중")
        }
        #expect(!FileManager.default.fileExists(atPath: note.fileURL.path))
    }

    @Test func repeatedSummariesSurviveReloadAndKeepLegacyMetadata() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("meeting.md")
        let tail = "## 개인 메모\n보존\n\n## 전사 원문\n[00:00] You: 발언\n"
        let original = "---\nsummarizer: agy\n---\n# 회의\n## 요약\n최초 기록\n\n" + tail
        try original.write(to: file, atomically: true, encoding: .utf8)
        let store = MarkdownNoteStore()
        let legacy = try #require(try await store.loadAll(in: dir).first)
        #expect(try String(contentsOf: file, encoding: .utf8) == original)
        let body = "## 결정\n- 일정 확정\n\n### 할 일\n- [ ] 공유"
        let first = try await store.addSummary(of: legacy, summary: body, summarizer: "codex", promptName: "팀 | 개발")
        let second = try await store.addSummary(of: first, summary: body, summarizer: "claude", promptName: "기본")
        _ = try await store.updateTitle(of: second, to: "변경")

        let loaded = try await MarkdownNoteStore().loadAll(in: dir)
        #expect(loaded.count == 1)
        let note = try #require(loaded.first)
        #expect(note.summaries.map(\.markdown) == [body, body, "최초 기록"])
        #expect(note.summaries.map(\.summarizer) == ["claude", "codex", "agy"])
        #expect(note.summaries.map(\.promptName) == ["기본", "팀 | 개발", nil])
        #expect(note.summaries.compactMap(\.createdAt).count == 2)
        #expect(note.summaries.last?.createdAt == nil)
        #expect(note.rawMarkdown.hasSuffix(tail))
        #expect(await store.search(loaded, query: "최초 기록") == loaded)
        let serialized = MarkdownCodec.serialize(note: note)
        #expect(MarkdownCodec.parse(markdown: serialized, fileURL: file, fallbackDate: .now).summaries == note.summaries)

        let edited = note.rawMarkdown.replacingOccurrences(of: "최초 기록", with: "외부 수정")
        try edited.write(to: file, atomically: true, encoding: .utf8)
        await #expect(throws: NoteStoreError.contentChanged) {
            try await store.addSummary(of: note, summary: "충돌", summarizer: "agy", promptName: "기본")
        }
        #expect(try String(contentsOf: file, encoding: .utf8) == edited)
    }

    @Test func ambiguousTranscriptInSummaryLeavesMeetingUntouched() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("meeting.md")
        let original = "# 회의\n## 요약\n작성 중인 내용\n## 전사 원문\n실제 발언\n"
        try original.write(to: file, atomically: true, encoding: .utf8)
        let store = MarkdownNoteStore()
        let note = try #require(try await store.loadAll(in: dir).first)
        await #expect(throws: NoteStoreError.invalidMarkdownStructure) {
            try await store.addSummary(
                of: note, summary: "## 전사 원문\n다른 발언", summarizer: "custom", promptName: "기본"
            )
        }
        #expect(try String(contentsOf: file, encoding: .utf8) == original)
    }

    @Test func searchMatchesAcrossTitleSummaryAndTranscriptCaseInsensitively() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = MarkdownNoteStore()
        let n1 = try await store.createRecordingNote(in: dir, date: Date(), title: "아키텍처 리뷰", hexID: "1")
        let n2Base = try await store.createRecordingNote(in: dir, date: Date().addingTimeInterval(60), title: "주간 동기화", hexID: "2")
        let n2 = try await store.addSummary(of: n2Base, summary: "Kubernetes 업그레이드 확정", summarizer: "agy", promptName: "기본")
        let n3Base = try await store.createRecordingNote(in: dir, date: Date().addingTimeInterval(120), title: "1:1 미팅", hexID: "3")
        let n3 = try await store.updateTranscript(
            of: n3Base,
            segments: [TranscriptSegment(offsetMs: 1000, speaker: "You", text: "배포 파이프라인 개선")],
            durationText: "10m",
            status: .transcribed
        )

        let all = [n1, n2, n3]
        #expect(await store.search(all, query: "아키텍처").map(\.fileURL) == [n1.fileURL])
        #expect(await store.search(all, query: "kubernetes").map(\.fileURL) == [n2.fileURL])
        #expect(await store.search(all, query: "파이프라인").map(\.fileURL) == [n3.fileURL])
        #expect(await store.search(all, query: "   ").count == 3)
    }
}
