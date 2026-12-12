import Foundation
import Observation

@MainActor
@Observable
public final class SummaryCoordinator {
    public private(set) var summarizingNoteIDs: Set<URL> = []
    public private(set) var summaryErrors: [URL: String] = [:]
    public var onNotesChanged: (() -> Void)?

    private let store: MarkdownNoteStore
    private let summarizer: Summarizer
    private var summaryTasks: [URL: (id: UUID, task: Task<Void, Never>)] = [:]

    public init(store: MarkdownNoteStore, summarizer: Summarizer = CLISummarizer()) {
        self.store = store
        self.summarizer = summarizer
    }

    public func summarizeIfEnabled(_ note: MeetingNote, settings: AppSettings) async {
        guard settings.autoSummarizeAfterRecording, !note.segments.isEmpty else { return }
        await summarize(
            note: note, preset: settings.selectedPreset,
            prompt: settings.activePromptPreset.body, settings: settings
        )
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

        let task = Task { [weak self] in
            guard let self else { return }
            let isCurrentRun: () -> Bool = { self.summaryTasks[note.id]?.id == runID }
            var currentNote = note
            do {
                currentNote = try await self.store.read(note)
                try Task.checkCancellation()
                guard currentNote.origin == .managed else { throw NoteStoreError.readOnlyExternalNote }
                let transcriptInput = currentNote.transcriptMarkdown.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !transcriptInput.isEmpty else { throw SummaryError.emptyTranscript }
                _ = try await self.store.updateSummary(
                    of: currentNote, summary: currentNote.summaryMarkdown, summarizer: preset.rawValue, status: .summarizing
                )
                guard isCurrentRun() else { return }
                self.onNotesChanged?()
                try Task.checkCancellation()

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

                _ = try await self.store.updateSummary(
                    of: currentNote,
                    summary: output,
                    summarizer: preset.rawValue,
                    status: .done
                )
            } catch {
                guard isCurrentRun() else { return }
                let cancelled = error is CancellationError || (error as? SummaryError) == .cancelled
                if !cancelled {
                    self.summaryErrors[note.id] = self.describeSummaryError(error)
                }
                let priorStatus: NoteStatus = currentNote.summaryMarkdown.isEmpty ? .transcribed : .done
                do {
                    _ = try await self.store.updateSummary(
                        of: currentNote, summary: currentNote.summaryMarkdown,
                        summarizer: cancelled ? currentNote.summarizer ?? preset.rawValue : preset.rawValue,
                        status: cancelled ? priorStatus : .failed
                    )
                } catch {
                    if isCurrentRun() {
                        self.summaryErrors[note.id] = "요약 상태 저장 실패: \(error.localizedDescription)"
                    }
                }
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
        summaryTasks[noteID]?.task.cancel()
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
