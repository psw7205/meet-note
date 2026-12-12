import Foundation
import NoteCore
import Testing

@MainActor
struct RecordingCoordinatorTests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("note-coord-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test func startRecordingCreatesFileFlushesLiveSegmentsAndAutoSummarizesOnStop() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = MarkdownNoteStore()
        let hex = FakeHexClient()
        let summarizer = FakeSummarizer(result: "### 핵심 요약\n- 자동 요약 완료")
        let coordinator = RecordingCoordinator(
            store: store,
            hexClient: hex,
            summarizer: summarizer,
            flushDebounce: .milliseconds(20)
        )

        await coordinator.startRecording(in: dir)

        guard case .recording(let noteID, let sessionID) = coordinator.phase else {
            Issue.record("Expected recording phase, got \(coordinator.phase)")
            return
        }
        #expect(sessionID == "fake-session-1")
        #expect(FileManager.default.fileExists(atPath: noteID.path))

        let liveSeg = TranscriptSegment(offsetMs: 1000, speaker: "You", text: "실시간 전사 1")
        hex.emitLive([liveSeg])
        try await Task.sleep(for: .milliseconds(120))

        let flushedDisk = try String(contentsOf: noteID, encoding: .utf8)
        #expect(flushedDisk.contains("실시간 전사 1"))
        #expect(flushedDisk.contains("status: recording"))

        hex.finalTranscript = [
            liveSeg,
            TranscriptSegment(offsetMs: 5000, speaker: "Them", text: "확정 전사 2"),
        ]

        var settings = AppSettings.default
        settings.notesDirectoryPath = dir.path
        settings.autoSummarizeAfterRecording = true

        await coordinator.stopRecording(settings: settings)

        #expect(coordinator.phase == .idle)
        let finalRaw = try String(contentsOf: noteID, encoding: .utf8)
        #expect(finalRaw.contains("status: done"))
        #expect(finalRaw.contains("- 자동 요약 완료"))
        #expect(finalRaw.contains("실시간 전사 1"))
        #expect(finalRaw.contains("확정 전사 2"))
    }

    @Test func autoScrollPauseAccumulatesUnreadCountAndResetsOnResume() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = MarkdownNoteStore()
        let hex = FakeHexClient()
        let summarizer = FakeSummarizer(result: "요약")
        let coordinator = RecordingCoordinator(
            store: store,
            hexClient: hex,
            summarizer: summarizer,
            flushDebounce: .milliseconds(20)
        )

        await coordinator.startRecording(in: dir)
        coordinator.pauseAutoScroll()
        #expect(coordinator.isAutoScrollPaused == true)

        hex.emitLive([
            TranscriptSegment(offsetMs: 1000, speaker: "You", text: "하나"),
            TranscriptSegment(offsetMs: 2000, speaker: "Them", text: "둘"),
            TranscriptSegment(offsetMs: 3000, speaker: "You", text: "셋"),
        ])
        try await Task.sleep(for: .milliseconds(80))

        #expect(coordinator.unreadNewSegmentCount == 3)
        coordinator.resumeAutoScroll()
        #expect(coordinator.isAutoScrollPaused == false)
        #expect(coordinator.unreadNewSegmentCount == 0)

        var settings = AppSettings.default
        settings.autoSummarizeAfterRecording = false
        await coordinator.stopRecording(settings: settings)
    }

    @Test func detectsCrashRecoverySessionFromUnfinishedRecordingNoteOrActiveHex() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = MarkdownNoteStore()
        let unfinished = try store.createRecordingNote(in: dir, date: Date(), title: "크래시된 미팅", hexID: "hex-crashed")
        _ = try store.updateTranscript(
            of: unfinished,
            segments: [TranscriptSegment(offsetMs: 2000, speaker: "You", text: "중간 저장된 발화")],
            durationText: nil,
            status: .recording
        )

        let hex = FakeHexClient()
        hex.currentStatus = HexStatus(daemonRunning: true, meetingID: nil, meetingState: .idle)
        hex.finalTranscript = [TranscriptSegment(offsetMs: 2000, speaker: "You", text: "중간 저장된 발화")]

        let coordinator = RecordingCoordinator(
            store: store,
            hexClient: hex,
            summarizer: FakeSummarizer(result: "복구 요약"),
            flushDebounce: .milliseconds(20)
        )

        await coordinator.checkRecoverableSession(in: dir)
        let recovered = try #require(coordinator.recoverableSession)
        #expect(recovered.note?.fileURL == unfinished.fileURL)

        var settings = AppSettings.default
        settings.autoSummarizeAfterRecording = false
        await coordinator.finalizeRecoveredSession(in: dir, settings: settings)

        #expect(coordinator.recoverableSession == nil)
        let disk = try String(contentsOf: unfinished.fileURL, encoding: .utf8)
        #expect(disk.contains("status: transcribed"))
        #expect(disk.contains("중간 저장된 발화"))
    }

    @Test func externalFolderReloadSkipsOverwritingNoteCurrentlyEditingTitle() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = MarkdownNoteStore()
        let n1 = try store.createRecordingNote(in: dir, date: Date(), title: "편집 중인 로컬 제목", hexID: "1")
        let n2 = try store.createRecordingNote(in: dir, date: Date().addingTimeInterval(60), title: "다른 노트", hexID: "2")

        let n1Disk = try store.updateTitle(of: n1, to: "외부에서 덮어쓴 제목")
        let n2Disk = try store.updateTitle(of: n2, to: "외부에서 갱신된 다른 노트")

        let merged = RecordingCoordinator.mergeReloadedNotes(
            [n2Disk, n1Disk],
            into: [n2, n1],
            preservingTitleOf: n1.id
        )

        let mergedN1 = try #require(merged.first(where: { $0.id == n1.id }))
        let mergedN2 = try #require(merged.first(where: { $0.id == n2.id }))
        #expect(mergedN1.title == "편집 중인 로컬 제목")
        #expect(mergedN2.title == "외부에서 갱신된 다른 노트")
    }

    @Test func continuousSpeechStillFlushesToDiskPeriodicallyWithoutStarvation() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = MarkdownNoteStore()
        let hex = FakeHexClient()
        let coordinator = RecordingCoordinator(
            store: store,
            hexClient: hex,
            summarizer: FakeSummarizer(result: "요약"),
            flushDebounce: .milliseconds(50)
        )

        await coordinator.startRecording(in: dir)
        guard case .recording(let noteID, _) = coordinator.phase else {
            Issue.record("Expected recording phase")
            return
        }

        // Emit faster than flushDebounce (every 15ms for 180ms): pure cancel-debounce starves forever.
        var accumulated: [TranscriptSegment] = []
        for i in 1...12 {
            accumulated.append(TranscriptSegment(offsetMs: i * 1000, speaker: "You", text: "연속발화-\(i)"))
            hex.emitLive(accumulated)
            try await Task.sleep(for: .milliseconds(15))
        }

        let diskDuringRecording = try String(contentsOf: noteID, encoding: .utf8)
        #expect(diskDuringRecording.contains("연속발화-1"))

        var settings = AppSettings.default
        settings.autoSummarizeAfterRecording = false
        await coordinator.stopRecording(settings: settings)
    }

    @Test func finalizeRecoveredSessionCreatesNoteWhenActiveHexHasNoLocalFileAndMatchesByHexID() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = MarkdownNoteStore()
        let hex = FakeHexClient()
        hex.currentStatus = HexStatus(daemonRunning: true, meetingID: "hex-orphan", meetingState: .recording)
        hex.finalTranscript = [
            TranscriptSegment(offsetMs: 0, speaker: "You", text: "고아 세션 첫 발화"),
            TranscriptSegment(offsetMs: 125_000, speaker: "Them", text: "고아 세션 마지막 발화"),
        ]

        let coordinator = RecordingCoordinator(
            store: store,
            hexClient: hex,
            summarizer: FakeSummarizer(result: "요약"),
            flushDebounce: .milliseconds(20)
        )

        await coordinator.checkRecoverableSession(in: dir)
        #expect(coordinator.recoverableSession?.note == nil)
        #expect(coordinator.recoverableSession?.hexSessionID == "hex-orphan")

        var settings = AppSettings.default
        settings.autoSummarizeAfterRecording = false
        await coordinator.finalizeRecoveredSession(in: dir, settings: settings)

        let notes = try store.loadAll(in: dir)
        #expect(notes.count == 1)
        let saved = try #require(notes.first)
        #expect(saved.hexID == "hex-orphan")
        #expect(saved.status == .transcribed)
        #expect(saved.durationText == "2m")
        #expect(saved.transcriptMarkdown.contains("고아 세션 마지막 발화"))

        // Also verify activeHexID matches the corresponding unfinished note rather than an older unrelated one.
        let older = try store.createRecordingNote(in: dir, date: Date().addingTimeInterval(-3600), title: "옛 미완료", hexID: "hex-old")
        let matching = try store.createRecordingNote(in: dir, date: Date(), title: "현재 미완료", hexID: "hex-active")
        _ = older
        hex.currentStatus = HexStatus(daemonRunning: true, meetingID: "hex-active", meetingState: .recording)
        await coordinator.checkRecoverableSession(in: dir)
        #expect(coordinator.recoverableSession?.note?.fileURL == matching.fileURL)
    }

    @Test func cancellingSummaryRestoresSavedNoteStatus() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = MarkdownNoteStore()
        let draft = try store.createRecordingNote(in: dir, date: Date(), title: "회의", hexID: "meeting")
        let note = try store.updateTranscript(
            of: draft, segments: [TranscriptSegment(offsetMs: 0, speaker: "You", text: "회의 시작")],
            durationText: "1m", status: .transcribed
        )
        let coordinator = RecordingCoordinator(store: store, hexClient: FakeHexClient(), summarizer: SequencedFakeSummarizer())
        coordinator.onNotesChanged = {
            if coordinator.summarizingNoteIDs.contains(note.id) {
                coordinator.cancelSummarization(for: note.id)
            }
        }
        await coordinator.summarize(note: note, preset: .agy, prompt: "요약", settings: .default)
        coordinator.onNotesChanged = nil

        let saved = try #require(store.loadAll(in: dir).first)
        #expect(saved.status == .transcribed)
        #expect(saved.transcriptMarkdown == note.transcriptMarkdown)
        #expect(coordinator.summarizingNoteIDs.isEmpty)
    }

    @Test func restartingSummarizationDoesNotLetCancelledFirstTaskClearNewTaskState() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = MarkdownNoteStore()
        let base = try store.createRecordingNote(in: dir, date: Date(), title: "동시 요약 테스트", hexID: "h-sum")
        let note = try store.updateTranscript(
            of: base,
            segments: [TranscriptSegment(offsetMs: 1000, speaker: "You", text: "요약할 내용")],
            durationText: "1m",
            status: .transcribed
        )

        let summarizer = SequencedFakeSummarizer()
        let coordinator = RecordingCoordinator(
            store: store,
            hexClient: FakeHexClient(),
            summarizer: summarizer,
            flushDebounce: .milliseconds(20)
        )
        let settings = AppSettings.default

        let firstTask = Task {
            await coordinator.summarize(note: note, preset: .agy, prompt: "1차", settings: settings)
        }
        try await Task.sleep(for: .milliseconds(30))

        let secondTask = Task {
            await coordinator.summarize(note: note, preset: .claude, prompt: "2차", settings: settings)
        }
        await firstTask.value
        await secondTask.value

        let disk = try String(contentsOf: note.fileURL, encoding: .utf8)
        #expect(disk.contains("status: done"))
        #expect(disk.contains("2차 요약 성공"))
        #expect(!coordinator.summarizingNoteIDs.contains(note.id))
    }
}

private final class SequencedFakeSummarizer: Summarizer, @unchecked Sendable {
    private let lock = NSLock()
    private var call = 0

    func summarize(_ request: SummaryRequest) async throws -> String {
        let index = lock.withLock {
            call += 1
            return call
        }
        if index == 1 {
            // Simulate slow cancellation unwind so first task finishes catching after second starts.
            do {
                try await Task.sleep(for: .seconds(5))
            } catch {
                try? await Task.sleep(for: .milliseconds(80))
                throw SummaryError.cancelled
            }
            return "1차 요약"
        }
        try await Task.sleep(for: .milliseconds(20))
        return "### 핵심 요약\n- 2차 요약 성공"
    }

    func isAvailable(preset: SummarizerPresetID, customTemplate: String?) -> Bool { true }
}

private final class FakeHexClient: HexClient, @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: AsyncThrowingStream<[TranscriptSegment], Error>.Continuation?
    var currentStatus = HexStatus(daemonRunning: true, meetingID: nil, meetingState: .idle)
    var finalTranscript: [TranscriptSegment] = []

    func isInstalled() -> Bool { true }
    func status() async throws -> HexStatus { currentStatus }

    func startMeeting() async throws -> MeetingSession {
        currentStatus = HexStatus(daemonRunning: true, meetingID: "fake-session-1", meetingState: .recording)
        return MeetingSession(id: "fake-session-1", startedAt: Date())
    }

    func stopMeeting(id: String) async throws {
        currentStatus = HexStatus(daemonRunning: true, meetingID: nil, meetingState: .idle)
        lock.withLock {
            continuation?.finish()
            continuation = nil
        }
    }

    func fetchTranscript(id: String, fromMs: Int?) async throws -> [TranscriptSegment] {
        finalTranscript
    }

    func transcriptStream(session: MeetingSession) -> AsyncThrowingStream<[TranscriptSegment], Error> {
        AsyncThrowingStream { cont in
            lock.lock()
            self.continuation = cont
            lock.unlock()
        }
    }

    func emitLive(_ segments: [TranscriptSegment]) {
        lock.lock()
        let cont = continuation
        lock.unlock()
        cont?.yield(segments)
    }

    func openHexApp() throws {}
}

private final class FakeSummarizer: Summarizer, @unchecked Sendable {
    let result: String
    init(result: String) { self.result = result }

    func summarize(_ request: SummaryRequest) async throws -> String {
        result
    }

    func isAvailable(preset: SummarizerPresetID, customTemplate: String?) -> Bool {
        true
    }
}
