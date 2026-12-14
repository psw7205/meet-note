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

    @Test func fileCreationFailureStopsHexOrKeepsSessionRecoverable() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("not-a-directory")
        try Data().write(to: file)
        let hex = FakeHexClient()
        let coordinator = RecordingCoordinator(hexClient: hex)
        await coordinator.startRecording(in: file)
        #expect(hex.currentStatus.meetingState == .idle)
        #expect(coordinator.lastError != nil)

        hex.stopFails = true
        await coordinator.startRecording(in: file)
        #expect(coordinator.recoverableSession?.sessionID == "fake-session-1")
        hex.stopFails = false
        await coordinator.finalizeRecoveredSession(in: file, settings: .default)
        #expect(hex.currentStatus.meetingState == .idle)
        #expect(coordinator.recoverableSession?.needsStop == false)
        hex.stopFails = true
        await coordinator.finalizeRecoveredSession(in: dir, settings: .default)
        #expect(hex.currentStatus.meetingState == .idle)
        #expect(coordinator.recoverableSession == nil)
    }

    @Test func failedStopKeepsLiveSessionUntilRetry() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let hex = FakeHexClient()
        let store = MarkdownNoteStore()
        let coordinator = RecordingCoordinator(store: store, hexClient: hex, summarizer: FakeSummarizer(result: "완료"))
        await coordinator.startRecording(in: dir)
        hex.finalTranscript = [TranscriptSegment(offsetMs: 0, speaker: "You", text: "회의")]
        hex.stopFails = true
        await coordinator.stopRecording(settings: .default)
        #expect(coordinator.phase.isRecording)
        let unfinished = try await store.loadAll(in: dir)
        #expect(unfinished.first?.status == .recording)
        hex.stopFails = false
        await coordinator.stopRecording(settings: .default)
        #expect(coordinator.phase == .idle)
        let saved = try await store.loadAll(in: dir)
        #expect(saved.first?.status == .done)
    }

    @Test func failedFinalFetchSavesPendingSpeechWithoutCompletingTheMeeting() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let hex = FakeHexClient()
        let store = MarkdownNoteStore()
        let coordinator = RecordingCoordinator(store: store, hexClient: hex)
        await coordinator.startRecording(in: dir)
        hex.emitLive([TranscriptSegment(offsetMs: 0, speaker: "You", text: "마지막 발언")])
        for _ in 0..<50 where coordinator.liveSegments.isEmpty {
            try await Task.sleep(for: .milliseconds(10))
        }
        hex.fetchFails = true
        await coordinator.stopRecording(settings: .default)
        let pending = try #require(await store.loadAll(in: dir).first)
        #expect(pending.status == .recording)
        #expect(pending.segments.first?.text == "마지막 발언")
        #expect(coordinator.recoverableSession?.needsStop == false)
    }

    @Test func failedFlushIsVisibleAndFinalSaveCanBeRetried() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let hex = FakeHexClient()
        let coordinator = RecordingCoordinator(hexClient: hex, flushDebounce: .milliseconds(15))
        await coordinator.startRecording(in: dir)
        let url = try #require(coordinator.phase.activeNoteID)
        let original = try Data(contentsOf: url)
        try "외부 문서".write(to: url, atomically: true, encoding: .utf8)
        hex.emitLive([TranscriptSegment(offsetMs: 0, speaker: "You", text: "복구할 발언")])
        for _ in 0..<50 where coordinator.lastError == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(coordinator.lastError != nil)
        var settings = AppSettings.default
        settings.autoSummarizeAfterRecording = false
        await coordinator.stopRecording(settings: settings)
        #expect(coordinator.recoverableSession?.note?.id == url)
        #expect(try String(contentsOf: url, encoding: .utf8) == "외부 문서")
        try original.write(to: url)
        await coordinator.finalizeRecoveredSession(in: dir, settings: settings)
        #expect(try String(contentsOf: url, encoding: .utf8).contains("복구할 발언"))
        #expect(coordinator.recoverableSession == nil)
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
        let automatic = try #require(try await store.loadAll(in: dir).first)
        #expect(automatic.summaries.map(\.promptName) == [settings.activePromptPreset.name])
        let prompt = PromptPreset(name: "결정 사항", body: "결정 내용만 정리")
        await coordinator.summaries.summarize(note: automatic, preset: .claude, prompt: prompt, settings: settings)
        let manual = try await store.read(automatic)
        #expect(manual.summaries.map(\.promptName) == [prompt.name, settings.activePromptPreset.name])
        #expect(manual.summaries.map(\.summarizer) == ["claude", "agy"])
        #expect(!manual.rawMarkdown.contains(prompt.body))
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

    @Test func reconnectRequiresExplicitStopBeforeFinalizingRecoveredRecording() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = MarkdownNoteStore()
        let note = try await store.createRecordingNote(in: dir, date: .now, title: "회의", hexID: "active")
        let hex = FakeHexClient()
        let coordinator = RecordingCoordinator(store: store, hexClient: hex)
        coordinator.checkRecoverableSession(notes: [note], hexStatus: nil)
        hex.currentStatus = HexStatus(daemonRunning: false, meetingID: nil, meetingState: .idle)
        await coordinator.finalizeRecoveredSession(in: dir, settings: .default)
        #expect(try await store.read(note).status == .recording)
        hex.currentStatus = HexStatus(daemonRunning: true, meetingID: "active", meetingState: .recording)
        await coordinator.finalizeRecoveredSession(in: dir, settings: .default)
        #expect(hex.currentStatus.meetingState == .recording)
        #expect(coordinator.recoverableSession?.needsStop == true)
        #expect(try await store.read(note).status == .recording)
        await coordinator.finalizeRecoveredSession(in: dir, settings: .default)
        #expect(hex.currentStatus.meetingState == .idle)
        #expect(try await store.read(note).status == .transcribed)
    }

    @Test func statusRefreshReconcilesPendingRecovery() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let note = try await MarkdownNoteStore().createRecordingNote(in: dir, date: .now, title: "회의", hexID: "active")
        let coordinator = RecordingCoordinator(hexClient: FakeHexClient())
        coordinator.checkRecoverableSession(notes: [note], hexStatus: nil)
        coordinator.checkRecoverableSession(
            notes: [note], hexStatus: HexStatus(daemonRunning: true, meetingID: "active", meetingState: .recording)
        )
        #expect(coordinator.recoverableSession?.needsStop == true)
    }

    @Test func detectsCrashRecoverySessionFromUnfinishedRecordingNoteOrActiveHex() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = MarkdownNoteStore()
        let unfinished = try await store.createRecordingNote(in: dir, date: Date(), title: "크래시된 미팅", hexID: "hex-crashed")
        _ = try await store.updateTranscript(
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

        coordinator.checkRecoverableSession(notes: try await store.loadAll(in: dir), hexStatus: hex.currentStatus)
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
        let n1 = try await store.createRecordingNote(in: dir, date: Date(), title: "편집 중인 로컬 제목", hexID: "1")
        let n2 = try await store.createRecordingNote(in: dir, date: Date().addingTimeInterval(60), title: "다른 노트", hexID: "2")

        let n1Disk = try await store.updateTitle(of: n1, to: "외부에서 덮어쓴 제목")
        let n2Disk = try await store.updateTitle(of: n2, to: "외부에서 갱신된 다른 노트")

        let merged = MeetingNote.mergeReloadedNotes(
            [n2Disk, n1Disk],
            into: [n2, n1],
            preservingTitleOf: n1.id
        )

        let mergedN1 = try #require(merged.first(where: { $0.id == n1.id }))
        let mergedN2 = try #require(merged.first(where: { $0.id == n2.id }))
        #expect(mergedN1.title == "편집 중인 로컬 제목")
        #expect(mergedN2.title == "외부에서 갱신된 다른 노트")
    }

    @Test func threeHourMeetingKeepsAllSpeechAcrossFlushAndFinalFetch() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = MarkdownNoteStore()
        let hex = FakeHexClient()
        hex.startedAt = Date().addingTimeInterval(-3 * 3600)
        let coordinator = RecordingCoordinator(store: store, hexClient: hex, flushDebounce: .milliseconds(20))
        var settings = AppSettings.default
        settings.autoSummarizeAfterRecording = false

        await coordinator.startRecording(in: dir)
        let file = try #require(coordinator.phase.activeNoteID)
        let speech = (0..<5400).map { index in
            TranscriptSegment(offsetMs: index * 2000, speaker: index.isMultiple(of: 2) ? "You" : "Them", text: "발언 \(index)")
        }
        for count in stride(from: 300, through: 5100, by: 300) {
            hex.emitLive(Array(speech.prefix(count)))
            await Task.yield()
        }
        let deadline = ContinuousClock.now + .seconds(5)
        while ContinuousClock.now < deadline {
            if try String(contentsOf: file, encoding: .utf8).contains("발언 5099") { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        let pending = try #require(try await store.loadAll(in: dir).first)
        #expect(pending.status == .recording)
        #expect(pending.segments.count == 5100)
        hex.finalTranscript = speech
        await coordinator.stopRecording(settings: settings)

        let saved = try #require(try await store.loadAll(in: dir).first)
        #expect(saved.status == .transcribed)
        #expect(saved.durationText == "3h 0m")
        #expect(saved.segments.count == speech.count)
        #expect(saved.segments.last?.text == "발언 5399")
        #expect(saved.segments.last?.offsetMs == 10_798_000)
        #expect(saved.transcriptMarkdown == MarkdownCodec.formatSegments(speech))
        #expect(coordinator.recoverableSession == nil)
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

        coordinator.checkRecoverableSession(notes: try await store.loadAll(in: dir), hexStatus: hex.currentStatus)
        #expect(coordinator.recoverableSession?.note == nil)
        #expect(coordinator.recoverableSession?.sessionID == "hex-orphan")

        var settings = AppSettings.default
        settings.autoSummarizeAfterRecording = false
        await coordinator.finalizeRecoveredSession(in: dir, settings: settings)

        let notes = try await store.loadAll(in: dir)
        #expect(notes.count == 1)
        let saved = try #require(notes.first)
        #expect(saved.hexID == "hex-orphan")
        #expect(saved.status == .transcribed)
        #expect(saved.durationText == "2m")
        #expect(saved.transcriptMarkdown.contains("고아 세션 마지막 발화"))

        // Also verify activeHexID matches the corresponding unfinished note rather than an older unrelated one.
        let older = try await store.createRecordingNote(in: dir, date: Date().addingTimeInterval(-3600), title: "옛 미완료", hexID: "hex-old")
        let matching = try await store.createRecordingNote(in: dir, date: Date(), title: "현재 미완료", hexID: "hex-active")
        _ = older
        hex.currentStatus = HexStatus(daemonRunning: true, meetingID: "hex-active", meetingState: .recording)
        coordinator.checkRecoverableSession(notes: try await store.loadAll(in: dir), hexStatus: hex.currentStatus)
        #expect(coordinator.recoverableSession?.note?.fileURL == matching.fileURL)
    }

    @Test func recoveryWithoutNewSpeechKeepsMixedTranscriptAndNotesVerbatim() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let body = "# 회의\n## 전사 원문\n[00:01] You: 첫 줄\n둘째 줄\n## 메모\n메모 원본\n"
        let file = dir.appendingPathComponent("mixed.md")
        try "---\nstatus: recording\n---\n\(body)".write(to: file, atomically: true, encoding: .utf8)
        let store = MarkdownNoteStore()
        let coordinator = RecordingCoordinator(store: store, hexClient: FakeHexClient())
        coordinator.checkRecoverableSession(notes: try await store.loadAll(in: dir), hexStatus: nil)
        var settings = AppSettings.default
        settings.autoSummarizeAfterRecording = false
        await coordinator.finalizeRecoveredSession(in: dir, settings: settings)
        let saved = try String(contentsOf: file, encoding: .utf8)
        #expect(saved.contains("status: transcribed"))
        #expect(saved.hasSuffix(body))
    }

    @Test func failedAndCancelledRetriesLeaveHistoryIntact() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = MarkdownNoteStore()
        let file = dir.appendingPathComponent("retry.md")
        try "# 회의\n## 요약\n처음\n## 전사 원문\n발언".write(to: file, atomically: true, encoding: .utf8)
        let base = try #require(try await store.loadAll(in: dir).first)
        let note = try await store.addSummary(of: base, summary: "최근", summarizer: "agy", promptName: "기본")
        let coordinator = SummaryCoordinator(store: store, summarizer: FakeSummarizer(result: " "))
        await coordinator.summarize(note: note, preset: .agy, prompt: AppSettings.defaultPromptPreset, settings: .default)
        let failed = try await store.read(note)
        #expect(failed.status == .failed)
        #expect(failed.summaries == note.summaries)

        coordinator.onNotesChanged = { [weak coordinator] in
            coordinator?.cancelSummarization(for: note.id)
        }
        await coordinator.summarize(note: failed, preset: .agy, prompt: AppSettings.defaultPromptPreset, settings: .default)
        let cancelled = try await store.read(note)
        #expect(cancelled.status == .done)
        #expect(cancelled.summaries == note.summaries)
    }

    @Test(arguments: [true, false])
    func externalSummaryEditSurvivesCancellationOrCompletion(cancel: Bool) async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("edited.md")
        try "# 회의\n## 요약\n기존 요약\n## 전사 원문\n발언".write(to: file, atomically: true, encoding: .utf8)
        let store = MarkdownNoteStore()
        let note = try #require(try await store.loadAll(in: dir).first)
        let coordinator = SummaryCoordinator(store: store, summarizer: EditingSummarizer(file: file, cancel: cancel))
        await coordinator.summarize(note: note, preset: .custom, prompt: AppSettings.defaultPromptPreset, settings: .default)
        let result = try await store.read(note)
        #expect(result.summaryMarkdown == "외부에서 편집")
        #expect(result.transcriptMarkdown == "발언")
        #expect((coordinator.summaryErrors[note.id] == nil) == cancel)
    }

    @Test func cancellingSummaryRestoresSavedNoteStatus() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = MarkdownNoteStore()
        let draft = try await store.createRecordingNote(in: dir, date: Date(), title: "회의", hexID: "meeting")
        let note = try await store.updateTranscript(
            of: draft, segments: [TranscriptSegment(offsetMs: 0, speaker: "You", text: "회의 시작")],
            durationText: "1m", status: .transcribed
        )
        let coordinator = SummaryCoordinator(store: store, summarizer: SequencedFakeSummarizer())
        coordinator.onNotesChanged = {
            if coordinator.summarizingNoteIDs.contains(note.id) {
                coordinator.cancelSummarization(for: note.id)
            }
        }
        await coordinator.summarize(note: note, preset: .agy, prompt: AppSettings.defaultPromptPreset, settings: .default)
        coordinator.onNotesChanged = nil

        let saved = try #require(await store.loadAll(in: dir).first)
        #expect(saved.status == .transcribed)
        #expect(saved.transcriptMarkdown == note.transcriptMarkdown)
        #expect(coordinator.summarizingNoteIDs.isEmpty)
    }

    @Test func restartingSummarizationDoesNotLetCancelledFirstTaskClearNewTaskState() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = MarkdownNoteStore()
        let base = try await store.createRecordingNote(in: dir, date: Date(), title: "동시 요약 테스트", hexID: "h-sum")
        let note = try await store.updateTranscript(
            of: base,
            segments: [TranscriptSegment(offsetMs: 1000, speaker: "You", text: "요약할 내용")],
            durationText: "1m",
            status: .transcribed
        )

        let summarizer = SequencedFakeSummarizer()
        let coordinator = SummaryCoordinator(store: store, summarizer: summarizer)
        let settings = AppSettings.default

        let firstTask = Task {
            await coordinator.summarize(note: note, preset: .agy, prompt: settings.activePromptPreset, settings: settings)
        }
        try await Task.sleep(for: .milliseconds(30))

        let secondTask = Task {
            await coordinator.summarize(note: note, preset: .claude, prompt: PromptPreset(name: "결정 사항", body: "2차"), settings: settings)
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
    var startedAt = Date()
    var fetchFails = false
    var stopFails = false
    var currentStatus = HexStatus(daemonRunning: true, meetingID: nil, meetingState: .idle)
    var finalTranscript: [TranscriptSegment] = []

    func isInstalled() -> Bool { true }
    func status() async throws -> HexStatus { currentStatus }

    func startMeeting() async throws -> MeetingSession {
        currentStatus = HexStatus(daemonRunning: true, meetingID: "fake-session-1", meetingState: .recording)
        return MeetingSession(id: "fake-session-1", startedAt: startedAt)
    }

    func stopMeeting(id: String) async throws {
        if stopFails { throw HexError.daemonNotRunning }
        currentStatus = HexStatus(daemonRunning: true, meetingID: nil, meetingState: .idle)
        lock.withLock {
            continuation?.finish()
            continuation = nil
        }
    }

    func fetchTranscript(id: String, fromMs: Int?) async throws -> [TranscriptSegment] {
        if fetchFails { throw HexError.daemonNotRunning }
        return finalTranscript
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

private struct EditingSummarizer: Summarizer {
    let file: URL
    let cancel: Bool

    func summarize(_ request: SummaryRequest) async throws -> String {
        let raw = try String(contentsOf: file, encoding: .utf8)
        try raw.replacingOccurrences(of: "기존 요약", with: "외부에서 편집")
            .write(to: file, atomically: true, encoding: .utf8)
        if cancel { throw SummaryError.cancelled }
        return "자동 요약"
    }

    func isAvailable(preset: SummarizerPresetID, customTemplate: String?) -> Bool { true }
}
