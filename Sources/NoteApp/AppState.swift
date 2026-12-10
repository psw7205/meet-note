import AppKit
import Foundation
import NoteCore
import Observation

public enum HexAvailability: Equatable, Sendable {
    case checking
    case ready
    case daemonStopped
    case notInstalled
}

@MainActor
@Observable
public final class AppState {
    public var settings: AppSettings
    public private(set) var notes: [MeetingNote] = []
    public var sidebarQuery: String = ""
    public var selectedNoteID: URL?
    public var isViewingLiveRecording: Bool = false
    public private(set) var hexAvailability: HexAvailability = .checking
    public var inlineSearchTriggerCount: Int = 0
    public var bannerError: String?

    public let settingsStore: SettingsStore
    public let noteStore: MarkdownNoteStore
    public private(set) var hexClient: CLIHexClient
    public let summarizer: CLISummarizer
    public private(set) var coordinator: RecordingCoordinator

    private var folderWatcher: FolderWatcher?
    private var hasBootstrapped = false

    public init(
        settingsStore: SettingsStore = SettingsStore(),
        noteStore: MarkdownNoteStore = MarkdownNoteStore()
    ) {
        self.settingsStore = settingsStore
        self.noteStore = noteStore
        let loaded = settingsStore.load()
        self.settings = loaded

        let client = CLIHexClient(binaryPathOverride: loaded.hexBinaryPathOverride)
        let cliSummarizer = CLISummarizer()
        self.hexClient = client
        self.summarizer = cliSummarizer
        self.coordinator = RecordingCoordinator(
            store: noteStore,
            hexClient: client,
            summarizer: cliSummarizer
        )
        wireCoordinatorCallbacks()
    }

    public var filteredNotes: [MeetingNote] {
        noteStore.search(notes, query: sidebarQuery)
    }

    public var selectedNote: MeetingNote? {
        guard let selectedNoteID else { return nil }
        return notes.first(where: { $0.id == selectedNoteID })
    }

    public func bootstrap() async {
        guard !hasBootstrapped else { return }
        hasBootstrapped = true
        reloadNotes()
        restartFolderWatcher()
        await refreshHexStatus()
        await coordinator.checkRecoverableSession(in: settings.notesDirectoryURL)
    }

    public func reloadNotes() {
        do {
            let fresh = try noteStore.loadAll(in: settings.notesDirectoryURL)
            notes = RecordingCoordinator.mergeReloadedNotes(
                fresh,
                into: notes,
                preservingTitleOf: coordinator.editingTitleNoteID
            )
            if let current = selectedNoteID, !notes.contains(where: { $0.id == current }) {
                selectedNoteID = notes.first?.id
            } else if selectedNoteID == nil && !isViewingLiveRecording {
                selectedNoteID = notes.first?.id
            }
        } catch {
            bannerError = "노트 폴더를 불러오지 못했습니다: \(error.localizedDescription)"
        }
    }

    public func refreshHexStatus() async {
        guard hexClient.isInstalled() else {
            hexAvailability = .notInstalled
            return
        }
        do {
            let status = try await hexClient.status()
            hexAvailability = status.daemonRunning ? .ready : .daemonStopped
        } catch {
            hexAvailability = .daemonStopped
        }
    }

    public func toggleRecording() async {
        if coordinator.phase.isRecording {
            let activeID = coordinator.phase.activeNoteID
            await coordinator.stopRecording(settings: settings)
            isViewingLiveRecording = false
            reloadNotes()
            if let activeID {
                selectedNoteID = activeID
            }
        } else {
            await refreshHexStatus()
            await coordinator.startRecording(in: settings.notesDirectoryURL)
            if coordinator.phase.isRecording {
                isViewingLiveRecording = true
                selectedNoteID = coordinator.phase.activeNoteID
                reloadNotes()
            } else if let err = coordinator.lastError {
                bannerError = err
            }
        }
    }

    public func returnToLiveRecording() {
        guard coordinator.phase.isRecording else { return }
        isViewingLiveRecording = true
        selectedNoteID = coordinator.phase.activeNoteID
    }

    public func selectNote(_ note: MeetingNote) {
        selectedNoteID = note.id
        isViewingLiveRecording = (coordinator.phase.activeNoteID == note.id && coordinator.phase.isRecording)
    }

    public func updateTitle(of note: MeetingNote, to newTitle: String) {
        guard note.origin == .managed else { return }
        let trimmed = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        if coordinator.editingTitleNoteID == note.id {
            coordinator.markEditingTitle(nil)
        }
        guard !trimmed.isEmpty, trimmed != note.title else { return }
        do {
            _ = try noteStore.updateTitle(of: note, to: trimmed)
            reloadNotes()
        } catch {
            bannerError = "제목 저장 실패: \(error.localizedDescription)"
        }
    }

    public func summarize(note: MeetingNote, preset: SummarizerPresetID? = nil, prompt: String? = nil) async {
        let chosenPreset = preset ?? settings.selectedPreset
        let chosenPrompt = prompt ?? settings.activePromptPreset.body
        await coordinator.summarize(
            note: note,
            preset: chosenPreset,
            prompt: chosenPrompt,
            settings: settings
        )
        reloadNotes()
    }

    public func trashNote(_ note: MeetingNote) {
        do {
            try noteStore.trash(note)
            if selectedNoteID == note.id {
                selectedNoteID = nil
            }
            reloadNotes()
        } catch {
            bannerError = "파일 삭제 실패: \(error.localizedDescription)"
        }
    }

    public func saveSettings(_ updated: AppSettings) {
        let directoryChanged = updated.notesDirectoryPath != settings.notesDirectoryPath
        let hexPathChanged = updated.hexBinaryPathOverride != settings.hexBinaryPathOverride
        settings = updated
        do {
            try settingsStore.save(updated)
        } catch {
            bannerError = "설정 저장 실패: \(error.localizedDescription)"
        }

        if hexPathChanged && coordinator.phase == .idle {
            hexClient = CLIHexClient(binaryPathOverride: updated.hexBinaryPathOverride)
            coordinator = RecordingCoordinator(
                store: noteStore,
                hexClient: hexClient,
                summarizer: summarizer
            )
            wireCoordinatorCallbacks()
            Task { await refreshHexStatus() }
        }
        if directoryChanged {
            selectedNoteID = nil
            reloadNotes()
            restartFolderWatcher()
        }
    }

    public func openHexApp() {
        do {
            try hexClient.openHexApp()
            Task {
                try? await Task.sleep(for: .seconds(1))
                await refreshHexStatus()
            }
        } catch {
            bannerError = "Hex 앱을 실행하지 못했습니다: \(error.localizedDescription)"
        }
    }

    public func revealInFinder(_ note: MeetingNote) {
        NSWorkspace.shared.activateFileViewerSelecting([note.fileURL])
    }

    public func openInDefaultEditor(_ note: MeetingNote) {
        NSWorkspace.shared.open(note.fileURL)
    }

    public func openTerminalAtDirectory(of note: MeetingNote) {
        let directory = note.fileURL.deletingLastPathComponent()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        process.arguments = ["-a", "Terminal", directory.path]
        try? process.run()
    }

    public func isSummarizerAvailable(_ preset: SummarizerPresetID) -> Bool {
        summarizer.isAvailable(preset: preset, customTemplate: settings.customCommandTemplate)
    }

    public func triggerInlineSearch() {
        inlineSearchTriggerCount += 1
    }

    private func wireCoordinatorCallbacks() {
        coordinator.onNotesChanged = { [weak self] in
            self?.reloadNotes()
        }
    }

    private func restartFolderWatcher() {
        folderWatcher?.stop()
        let watcher = FolderWatcher(directory: settings.notesDirectoryURL, debounce: .milliseconds(250)) { [weak self] in
            Task { @MainActor [weak self] in
                self?.reloadNotes()
            }
        }
        try? watcher.start()
        folderWatcher = watcher
    }
}
