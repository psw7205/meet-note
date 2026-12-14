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
    public let sessionID: String?
    public let needsStop: Bool

    init(note: MeetingNote?, sessionID: String?, needsStop: Bool) {
        self.note = note
        self.sessionID = sessionID
        self.needsStop = needsStop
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

    public var onNotesChanged: (() -> Void)? {
        didSet { summaries.onNotesChanged = onNotesChanged }
    }

    private let store: MarkdownNoteStore
    private let hexClient: HexClient
    public let summaries: SummaryCoordinator
    private let flushDebounce: Duration

    private var activeNote: MeetingNote?
    private var recordingStartedAt: Date?
    private var streamTask: Task<Void, Never>?
    private var timerTask: Task<Void, Never>?
    private var flushTask: Task<Void, Never>?
    private var hasPendingFlush = false

    public init(
        store: MarkdownNoteStore = MarkdownNoteStore(),
        hexClient: HexClient = CLIHexClient(),
        summarizer: Summarizer = CLISummarizer(),
        flushDebounce: Duration = .seconds(5)
    ) {
        self.store = store
        self.hexClient = hexClient
        self.summaries = SummaryCoordinator(store: store, summarizer: summarizer)
        self.flushDebounce = flushDebounce
    }

    public func dismissError() {
        lastError = nil
    }

    public func startRecording(in directory: URL) async {
        guard phase == .idle, recoverableSession == nil else { return }
        lastError = nil
        phase = .starting
        liveSegments = []
        let session: MeetingSession
        do {
            session = try await hexClient.startMeeting()
        } catch {
            phase = .idle
            lastError = describeHexError(error)
            return
        }

        do {
            let note = try await createNote(for: session, in: directory)
            beginActiveSession(note: note, session: session, initialSegments: [])
            onNotesChanged?()
        } catch {
            lastError = "녹음 노트 생성 실패: \(error.localizedDescription)"
            do {
                try await hexClient.stopMeeting(id: session.id)
            } catch {
                lastError = "노트를 만들지 못했고 녹음 중지도 확인할 수 없습니다. \(describeHexError(error))"
                recoverableSession = RecoverableSession(note: nil, sessionID: session.id, needsStop: true)
            }
            phase = .idle
        }
    }

    private func createNote(for session: MeetingSession, in directory: URL) async throws -> MeetingNote {
        try await store.createRecordingNote(
            in: directory, date: session.startedAt,
            title: MarkdownNoteStore.defaultTitle(for: session.startedAt), hexID: session.id
        )
    }

    public func stopRecording(settings: AppSettings) async {
        guard case .recording(let noteID, let sessionID) = phase, let note = activeNote else { return }
        let duration = Self.formatDuration(seconds: elapsedSeconds)
        phase = .stopping(noteID: noteID)
        lastError = nil
        do {
            try await hexClient.stopMeeting(id: sessionID)
        } catch {
            phase = .recording(noteID: noteID, sessionID: sessionID)
            lastError = "녹음 중지를 확인하지 못했습니다. \(describeHexError(error))"
            return
        }

        phase = .finalizing(noteID: noteID)
        await stopBackgroundRecordingTasks()
        let latestNote = activeNote ?? note
        activeNote = nil
        recordingStartedAt = nil
        elapsedSeconds = 0
        resumeAutoScroll()
        await finalize(latestNote, sessionID: sessionID, duration: duration, settings: settings)
    }

    private func finalize(_ note: MeetingNote, sessionID: String?, duration: String?, settings: AppSettings) async {
        var segments = liveSegments
        if let sessionID {
            do {
                let remote = try await hexClient.fetchTranscript(id: sessionID, fromMs: nil)
                if !remote.isEmpty { segments = remote }
            } catch {
                lastError = "최종 전사 조회 실패: \(describeHexError(error))"
                var pending = note
                if !liveSegments.isEmpty {
                    do {
                        pending = try await store.updateTranscript(
                            of: note, segments: liveSegments, durationText: duration, status: .recording
                        )
                    } catch {
                        lastError = "최종 전사 조회와 임시 저장 실패: \(error.localizedDescription)"
                    }
                }
                recoverableSession = RecoverableSession(note: pending, sessionID: sessionID, needsStop: false)
                phase = .idle
                return
            }
        }
        liveSegments = segments
        let seconds = (segments.last?.offsetMs ?? note.segments.last?.offsetMs ?? 0) / 1000
        let estimated = seconds > 0 ? seconds : max(0, Int(Date().timeIntervalSince(note.date)))
        do {
            let durationText = duration ?? Self.formatDuration(seconds: estimated)
            let saved: MeetingNote
            if segments.isEmpty {
                saved = try await store.updateStatus(of: note, to: .transcribed, durationText: durationText)
            } else {
                saved = try await store.updateTranscript(
                    of: note, segments: segments, durationText: durationText, status: .transcribed
                )
            }
            recoverableSession = nil
            liveSegments = []
            phase = .idle
            onNotesChanged?()
            await summaries.summarizeIfEnabled(saved, settings: settings)
        } catch {
            lastError = "전사 파일 저장 실패: \(error.localizedDescription)"
            recoverableSession = RecoverableSession(note: note, sessionID: sessionID, needsStop: false)
            phase = .idle
        }
    }

    public func pauseAutoScroll() {
        isAutoScrollPaused = true
    }

    public func resumeAutoScroll() {
        isAutoScrollPaused = false
        unreadNewSegmentCount = 0
    }

    public func checkRecoverableSession(notes: [MeetingNote], hexStatus: HexStatus?) {
        guard phase == .idle else { return }
        let activeID = hexStatus?.daemonRunning == true && hexStatus?.meetingState == .recording
            ? hexStatus?.meetingID.flatMap { MeetingSession.isValidID($0) ? $0 : nil } : nil
        if let pending = recoverableSession {
            guard let id = pending.sessionID, hexStatus?.daemonRunning == true,
                  activeID != nil || hexStatus?.meetingState == .idle else { return }
            recoverableSession = RecoverableSession(note: pending.note, sessionID: id, needsStop: activeID == id)
            return
        }
        let note = notes.first {
            $0.origin == .managed && $0.status == .recording && (activeID == nil || $0.hexID == activeID)
        }
        if note != nil || activeID != nil {
            let id = activeID ?? note?.hexID.flatMap { MeetingSession.isValidID($0) ? $0 : nil }
            recoverableSession = RecoverableSession(note: note, sessionID: id, needsStop: activeID != nil)
        }
    }

    private func recoveryNote(_ recovery: RecoverableSession, in directory: URL) async -> MeetingNote? {
        if let existing = recovery.note { return existing }
        guard let sessionID = recovery.sessionID else { return nil }
        do {
            return try await createNote(for: MeetingSession(id: sessionID, startedAt: .now), in: directory)
        } catch {
            lastError = "복구 노트 생성 실패: \(error.localizedDescription)"
            return nil
        }
    }

    public func resumeRecoveredSession(in directory: URL) async {
        guard phase == .idle, let recovery = recoverableSession, recovery.needsStop, let id = recovery.sessionID else { return }
        phase = .starting
        do {
            let status = try await hexClient.status()
            guard status.daemonRunning, status.meetingState == .recording, status.meetingID == id else {
                phase = .idle
                checkRecoverableSession(notes: [], hexStatus: status)
                lastError = "Hex에서 이 회의의 녹음 상태를 확인할 수 없습니다."
                return
            }
        } catch {
            lastError = describeHexError(error)
            phase = .idle
            return
        }
        guard let note = await recoveryNote(recovery, in: directory) else {
            phase = .idle
            return
        }
        recoverableSession = nil
        lastError = nil
        beginActiveSession(
            note: note, session: MeetingSession(id: id, startedAt: note.date),
            initialSegments: note.segments
        )
        onNotesChanged?()
    }

    public func finalizeRecoveredSession(in directory: URL, settings: AppSettings) async {
        guard phase == .idle, let recovery = recoverableSession else { return }
        phase = .starting
        lastError = nil
        if let id = recovery.sessionID {
            do {
                let status = try await hexClient.status()
                guard status.daemonRunning else { throw HexError.daemonNotRunning }
                switch status.meetingState {
                case .recording where status.meetingID == id:
                    if !recovery.needsStop {
                        recoverableSession = RecoverableSession(note: recovery.note, sessionID: id, needsStop: true)
                        lastError = "Hex에서 아직 녹음 중입니다. 녹음을 이어보거나 종료해 주세요."
                        phase = .idle
                        return
                    }
                    try await hexClient.stopMeeting(id: id)
                case .idle:
                    break
                case .recording where status.meetingID.map(MeetingSession.isValidID) == true:
                    break
                default:
                    throw HexError.invalidResponse("Meeting is not ready to finalize")
                }
                recoverableSession = RecoverableSession(note: recovery.note, sessionID: id, needsStop: false)
            } catch {
                lastError = describeHexError(error)
                phase = .idle
                return
            }
        }
        guard let note = await recoveryNote(recovery, in: directory) else {
            phase = .idle
            return
        }
        phase = .finalizing(noteID: note.id)
        await finalize(note, sessionID: recovery.sessionID, duration: note.durationText, settings: settings)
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
        resumeAutoScroll()
        activeNote = note
        recordingStartedAt = session.startedAt
        liveSegments = initialSegments
        elapsedSeconds = max(0, Int(Date().timeIntervalSince(session.startedAt)))
        phase = .recording(noteID: note.id, sessionID: session.id)

        timerTask?.cancel()
        timerTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self, let startedAt = self.recordingStartedAt, !Task.isCancelled else { break }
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
                return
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
                    do {
                        self.activeNote = try await self.store.updateTranscript(
                            of: note, segments: self.liveSegments, durationText: nil, status: .recording
                        )
                    } catch {
                        self.lastError = "전사 자동 저장 실패: \(error.localizedDescription)"
                        self.hasPendingFlush = true
                    }
                }
                if !self.hasPendingFlush {
                    break
                }
            }
            self?.flushTask = nil
        }
    }

    private func stopBackgroundRecordingTasks() async {
        hasPendingFlush = false
        flushTask?.cancel()
        streamTask?.cancel()
        streamTask = nil
        timerTask?.cancel()
        timerTask = nil
        await flushTask?.value
        flushTask = nil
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
}
