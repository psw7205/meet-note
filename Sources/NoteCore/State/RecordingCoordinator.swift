import Foundation
import Observation

public enum RecordingPhase: Equatable, Sendable {
    case idle
    case starting
    case recording(noteID: URL, sessionID: String)
    case stopping(noteID: URL)
    case finalizing(noteID: URL)

    public var activeNoteID: URL? {
        switch self {
        case .idle, .starting:
            return nil
        case .recording(let noteID, _), .stopping(let noteID), .finalizing(let noteID):
            return noteID
        }
    }

    public var isRecording: Bool {
        if case .recording = self { return true }
        return false
    }
}

public struct RecoverableSession: Equatable, Sendable {
    public let note: MeetingNote?
    public let hexSessionID: String?

    public init(note: MeetingNote?, hexSessionID: String?) {
        self.note = note
        self.hexSessionID = hexSessionID
    }
}

@MainActor
@Observable
public final class RecordingCoordinator {
    public private(set) var phase: RecordingPhase = .idle
    public private(set) var liveSegments: [TranscriptSegment] = []
    public private(set) var elapsedSeconds: Int = 0
    public private(set) var unreadNewSegmentCount: Int = 0
    public private(set) var isAutoScrollPaused: Bool = false
    public private(set) var recoverableSession: RecoverableSession?
    public private(set) var lastError: String?
    public private(set) var summarizingNoteIDs: Set<URL> = []
    public private(set) var summaryErrors: [URL: String] = [:]
    public private(set) var editingTitleNoteID: URL?

    public var onNotesChanged: (() -> Void)?

    private let store: MarkdownNoteStore
    private let hexClient: HexClient
    private let summarizer: Summarizer
    private let flushDebounce: Duration

    private var activeNote: MeetingNote?
    private var recordingStartedAt: Date?
    private var streamTask: Task<Void, Never>?
    private var timerTask: Task<Void, Never>?
    private var flushTask: Task<Void, Never>?
    private var hasPendingFlush = false
    private var summaryTasks: [URL: (id: UUID, task: Task<Void, Never>)] = [:]

    public init(
        store: MarkdownNoteStore = MarkdownNoteStore(),
        hexClient: HexClient = CLIHexClient(),
        summarizer: Summarizer = CLISummarizer(),
        flushDebounce: Duration = .seconds(5)
    ) {
        self.store = store
        self.hexClient = hexClient
        self.summarizer = summarizer
        self.flushDebounce = flushDebounce
    }

    public func startRecording(in directory: URL) async {
        guard phase == .idle else { return }
        lastError = nil
        phase = .starting
        liveSegments = []
        elapsedSeconds = 0
        unreadNewSegmentCount = 0
        isAutoScrollPaused = false

        do {
            let session = try await hexClient.startMeeting()
            let now = session.startedAt
            let note = try store.createRecordingNote(
                in: directory,
                date: now,
                title: MarkdownNoteStore.defaultTitle(for: now),
                hexID: session.id
            )
            beginActiveSession(note: note, session: session, initialSegments: [])
            onNotesChanged?()
        } catch {
            phase = .idle
            lastError = describeHexError(error)
        }
    }

    public func stopRecording(settings: AppSettings) async {
        guard case .recording(let noteID, let sessionID) = phase else { return }
        phase = .stopping(noteID: noteID)
        stopBackgroundRecordingTasks()

        let durationText = Self.formatDuration(seconds: elapsedSeconds)

        do {
            try await hexClient.stopMeeting(id: sessionID)
        } catch {
            lastError = describeHexError(error)
        }

        phase = .finalizing(noteID: noteID)

        let finalSegments: [TranscriptSegment]
        if let fetched = try? await hexClient.fetchTranscript(id: sessionID, fromMs: nil), !fetched.isEmpty {
            finalSegments = fetched
        } else {
            finalSegments = liveSegments
        }

        var finalizedNote: MeetingNote?
        if let currentNote = activeNote {
            do {
                let updated = try store.updateTranscript(
                    of: currentNote,
                    segments: finalSegments,
                    durationText: durationText,
                    status: .transcribed
                )
                activeNote = updated
                finalizedNote = updated
                liveSegments = finalSegments
            } catch {
                lastError = "전사 파일 저장 실패: \(error.localizedDescription)"
            }
        }

        phase = .idle
        activeNote = nil
        recordingStartedAt = nil
        elapsedSeconds = 0
        unreadNewSegmentCount = 0
        isAutoScrollPaused = false
        onNotesChanged?()

        if settings.autoSummarizeAfterRecording, let note = finalizedNote, !note.segments.isEmpty {
            await summarize(
                note: note,
                preset: settings.selectedPreset,
                prompt: settings.activePromptPreset.body,
                settings: settings
            )
        }
    }

    public func pauseAutoScroll() {
        isAutoScrollPaused = true
    }

    public func resumeAutoScroll() {
        isAutoScrollPaused = false
        unreadNewSegmentCount = 0
    }

    public func summarize(
        note: MeetingNote,
        preset: SummarizerPresetID,
        prompt: String,
        settings: AppSettings
    ) async {
        guard note.origin == .managed else { return }
        cancelSummarization(for: note.id)

        let runID = UUID()
        summaryErrors.removeValue(forKey: note.id)
        summarizingNoteIDs.insert(note.id)

        let latestRaw = (try? String(contentsOf: note.fileURL, encoding: .utf8)) ?? note.rawMarkdown
        let currentNote = MarkdownCodec.parse(markdown: latestRaw, fileURL: note.fileURL, fallbackDate: note.date)
        let transcriptInput = currentNote.transcriptMarkdown.trimmingCharacters(in: .whitespacesAndNewlines)

        let task = Task { [weak self] in
            guard let self else { return }
            let isCurrentRun: () -> Bool = { self.summaryTasks[note.id]?.id == runID }
            do {
                if isCurrentRun() {
                    _ = try? self.store.updateSummary(
                        of: currentNote,
                        summary: currentNote.summaryMarkdown,
                        summarizer: preset.rawValue,
                        status: .summarizing
                    )
                    self.onNotesChanged?()
                }

                let output = try await self.summarizer.summarize(
                    SummaryRequest(
                        transcriptText: transcriptInput,
                        preset: preset,
                        prompt: prompt,
                        customTemplate: preset == .custom ? settings.customCommandTemplate : nil,
                        timeoutSeconds: settings.summaryTimeoutSeconds
                    )
                )
                try Task.checkCancellation()
                guard isCurrentRun() else { return }

                _ = try self.store.updateSummary(
                    of: currentNote,
                    summary: output,
                    summarizer: preset.rawValue,
                    status: .done
                )
                self.summaryErrors.removeValue(forKey: note.id)
            } catch is CancellationError {
                guard isCurrentRun() else { return }
                _ = try? self.store.updateSummary(
                    of: currentNote,
                    summary: currentNote.summaryMarkdown,
                    summarizer: currentNote.summarizer ?? preset.rawValue,
                    status: currentNote.summaryMarkdown.isEmpty ? .transcribed : .done
                )
            } catch let error as SummaryError where error == .cancelled {
                guard isCurrentRun() else { return }
                _ = try? self.store.updateSummary(
                    of: currentNote,
                    summary: currentNote.summaryMarkdown,
                    summarizer: currentNote.summarizer ?? preset.rawValue,
                    status: currentNote.summaryMarkdown.isEmpty ? .transcribed : .done
                )
            } catch {
                guard isCurrentRun() else { return }
                self.summaryErrors[note.id] = self.describeSummaryError(error)
                _ = try? self.store.updateSummary(
                    of: currentNote,
                    summary: currentNote.summaryMarkdown,
                    summarizer: preset.rawValue,
                    status: .failed
                )
            }

            if isCurrentRun() {
                self.summarizingNoteIDs.remove(note.id)
                self.summaryTasks.removeValue(forKey: note.id)
                self.onNotesChanged?()
            }
        }

        summaryTasks[note.id] = (runID, task)
        await task.value
    }

    public func cancelSummarization(for noteID: URL) {
        if let existing = summaryTasks.removeValue(forKey: noteID) {
            existing.task.cancel()
        }
        summarizingNoteIDs.remove(noteID)
    }

    public func checkRecoverableSession(in directory: URL) async {
        guard phase == .idle else { return }
        let notes = (try? store.loadAll(in: directory)) ?? []
        let recordingNotes = notes.filter { $0.origin == .managed && $0.status == .recording }
        let hexStatus = try? await hexClient.status()
        let activeHexID: String? = (hexStatus?.meetingState == .recording) ? hexStatus?.meetingID : nil

        let matchedNote: MeetingNote?
        if let activeHexID {
            matchedNote = recordingNotes.first(where: { $0.hexID == activeHexID })
        } else {
            matchedNote = recordingNotes.first
        }

        if matchedNote != nil || activeHexID != nil {
            recoverableSession = RecoverableSession(note: matchedNote, hexSessionID: activeHexID)
        } else {
            recoverableSession = nil
        }
    }

    public func resumeRecoveredSession(in directory: URL) async {
        guard let recovered = recoverableSession else { return }
        recoverableSession = nil

        let sessionID = recovered.hexSessionID ?? recovered.note?.hexID ?? "latest"
        let note: MeetingNote
        if let existing = recovered.note {
            note = existing
        } else {
            let now = Date()
            guard let created = try? store.createRecordingNote(
                in: directory,
                date: now,
                title: MarkdownNoteStore.defaultTitle(for: now),
                hexID: sessionID
            ) else {
                lastError = "복구 노트 생성에 실패했습니다."
                return
            }
            note = created
        }

        let session = MeetingSession(id: sessionID, startedAt: note.date)
        beginActiveSession(note: note, session: session, initialSegments: note.segments)
        onNotesChanged?()
    }

    public func finalizeRecoveredSession(in directory: URL, settings: AppSettings) async {
        guard phase == .idle, let recovered = recoverableSession else { return }
        recoverableSession = nil

        let sessionID = recovered.hexSessionID ?? recovered.note?.hexID

        let targetNote: MeetingNote
        if let existing = recovered.note {
            targetNote = existing
        } else if let sessionID {
            let now = Date()
            guard let created = try? store.createRecordingNote(
                in: directory,
                date: now,
                title: MarkdownNoteStore.defaultTitle(for: now),
                hexID: sessionID
            ) else {
                lastError = "복구 노트 생성에 실패했습니다."
                return
            }
            targetNote = created
        } else {
            onNotesChanged?()
            return
        }

        phase = .finalizing(noteID: targetNote.id)
        defer { phase = .idle }

        if let hexID = recovered.hexSessionID {
            try? await hexClient.stopMeeting(id: hexID)
        }

        let fetched: [TranscriptSegment]
        if let sessionID,
           let remote = try? await hexClient.fetchTranscript(id: sessionID, fromMs: nil),
           !remote.isEmpty
        {
            fetched = remote
        } else {
            fetched = targetNote.segments
        }

        let durationText: String
        if let existingDuration = targetNote.durationText, !existingDuration.isEmpty {
            durationText = existingDuration
        } else if let lastOffsetMs = fetched.last?.offsetMs, lastOffsetMs > 0 {
            durationText = Self.formatDuration(seconds: lastOffsetMs / 1000)
        } else {
            let durationSeconds = max(0, Int(Date().timeIntervalSince(targetNote.date)))
            durationText = Self.formatDuration(seconds: durationSeconds)
        }

        if let updated = try? store.updateTranscript(
            of: targetNote,
            segments: fetched,
            durationText: durationText,
            status: .transcribed
        ) {
            onNotesChanged?()
            if settings.autoSummarizeAfterRecording && !updated.segments.isEmpty {
                await summarize(
                    note: updated,
                    preset: settings.selectedPreset,
                    prompt: settings.activePromptPreset.body,
                    settings: settings
                )
            }
        }
    }

    public func markEditingTitle(_ noteID: URL?) {
        editingTitleNoteID = noteID
    }

    public static func mergeReloadedNotes(
        _ fresh: [MeetingNote],
        into existing: [MeetingNote],
        preservingTitleOf editingNoteID: URL?
    ) -> [MeetingNote] {
        guard let editingNoteID,
              let editingExisting = existing.first(where: { $0.id == editingNoteID })
        else {
            return fresh
        }

        return fresh.map { note in
            guard note.id == editingNoteID else { return note }
            return MeetingNote(
                fileURL: note.fileURL,
                date: note.date,
                durationText: note.durationText,
                hexID: note.hexID,
                summarizer: note.summarizer,
                status: note.status,
                origin: note.origin,
                title: editingExisting.title,
                summaryMarkdown: note.summaryMarkdown,
                transcriptMarkdown: note.transcriptMarkdown,
                segments: note.segments,
                rawMarkdown: note.rawMarkdown
            )
        }
    }

    public static func formatDuration(seconds: Int) -> String {
        let clamped = max(0, seconds)
        let hours = clamped / 3600
        let minutes = (clamped % 3600) / 60
        if hours > 0 {
            return "\(hours)h \(minutes)m"
        }
        if minutes > 0 {
            return "\(minutes)m"
        }
        return "\(clamped)s"
    }

    public static func formatElapsedClock(seconds: Int) -> String {
        let clamped = max(0, seconds)
        let hours = clamped / 3600
        let minutes = (clamped % 3600) / 60
        let secs = clamped % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        }
        return String(format: "%02d:%02d", minutes, secs)
    }

    private func beginActiveSession(note: MeetingNote, session: MeetingSession, initialSegments: [TranscriptSegment]) {
        activeNote = note
        recordingStartedAt = session.startedAt
        liveSegments = initialSegments
        elapsedSeconds = max(0, Int(Date().timeIntervalSince(session.startedAt)))
        phase = .recording(noteID: note.id, sessionID: session.id)

        timerTask?.cancel()
        timerTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self, let startedAt = self.recordingStartedAt, self.phase.isRecording else { break }
                self.elapsedSeconds = max(0, Int(Date().timeIntervalSince(startedAt)))
            }
        }

        streamTask?.cancel()
        let stream = hexClient.transcriptStream(session: session)
        streamTask = Task { [weak self] in
            guard let self else { return }
            do {
                for try await snapshot in stream {
                    guard !Task.isCancelled else { break }
                    let previousCount = self.liveSegments.count
                    self.liveSegments = snapshot
                    if self.isAutoScrollPaused && snapshot.count > previousCount {
                        self.unreadNewSegmentCount += (snapshot.count - previousCount)
                    }
                    self.scheduleDebouncedFlush()
                }
            } catch is CancellationError {
                // Normal stop
            } catch {
                self.lastError = "실시간 전사 수신 지연: \(self.describeHexError(error))"
            }
        }
    }

    private func scheduleDebouncedFlush() {
        // Throttle + trailing flush: never starve disk flushes during continuous multi-hour speech.
        hasPendingFlush = true
        guard flushTask == nil else { return }
        let interval = flushDebounce
        flushTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: interval)
                guard !Task.isCancelled, let self else { break }
                guard self.hasPendingFlush else { break }
                self.hasPendingFlush = false
                if let note = self.activeNote {
                    if let updated = try? self.store.updateTranscript(
                        of: note,
                        segments: self.liveSegments,
                        durationText: nil,
                        status: .recording
                    ) {
                        self.activeNote = updated
                    }
                }
                if !self.hasPendingFlush {
                    break
                }
            }
            self?.flushTask = nil
        }
    }

    private func stopBackgroundRecordingTasks() {
        hasPendingFlush = false
        flushTask?.cancel()
        flushTask = nil
        streamTask?.cancel()
        streamTask = nil
        timerTask?.cancel()
        timerTask = nil
    }

    private func describeHexError(_ error: Error) -> String {
        if let hexError = error as? HexError {
            switch hexError {
            case .notInstalled:
                return "Hex CLI가 설치되어 있지 않습니다 (brew install --cask anomalyco/tap/hex)."
            case .daemonNotRunning:
                return "Hex 앱이 실행 중이지 않습니다. 먼저 Hex를 실행해 주세요."
            case .commandFailed(let code, let stderr):
                return "Hex 명령 실패 (exit \(code)): \(stderr)"
            case .invalidResponse(let msg):
                return "Hex 응답 파싱 오류: \(msg)"
            }
        }
        return error.localizedDescription
    }

    private func describeSummaryError(_ error: Error) -> String {
        if let summaryError = error as? SummaryError {
            switch summaryError {
            case .cliNotFound(let name):
                return "요약 CLI '\(name)'를 PATH에서 찾을 수 없습니다."
            case .emptyTranscript:
                return "전사 원문이 비어 있어 요약할 수 없습니다."
            case .failed(let code, let stderr):
                return stderr.isEmpty ? "요약 CLI 실패 (exit \(code))" : "exit \(code): \(stderr)"
            case .timedOut(let seconds):
                return "요약 시간이 \(seconds)초를 초과해 중단되었습니다."
            case .cancelled:
                return "요약이 취소되었습니다."
            case .emptyOutput:
                return "요약 CLI가 빈 결과를 반환했습니다."
            }
        }
        return error.localizedDescription
    }
}
