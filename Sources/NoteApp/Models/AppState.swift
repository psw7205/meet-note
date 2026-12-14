import Foundation
import NoteCore
import Observation

enum HexAvailability {
    case checking, ready, daemonStopped, notInstalled
}

@MainActor
@Observable
final class AppState {
    private(set) var settings: AppSettings = .default
    private(set) var ready = false
    private(set) var hexAvailability: HexAvailability = .checking
    private(set) var coordinator: RecordingCoordinator
    let library: NoteLibrary
    var summaries: SummaryCoordinator { coordinator.summaries }
    var bannerError: String? { library.errorMessage ?? coordinator.lastError }

    private let settingsStore: SettingsStore
    private var hexClient: CLIHexClient
    private let summarizer = CLISummarizer()
    private var availablePresets = Set<SummarizerPresetID>()
    private var started = false
    @ObservationIgnored private(set) var pendingSettingsSave: Task<Void, Never>?

    init(settingsStore: SettingsStore = SettingsStore()) {
        self.settingsStore = settingsStore
        let store = MarkdownNoteStore()
        library = NoteLibrary(store: store)
        let client = CLIHexClient()
        hexClient = client
        coordinator = RecordingCoordinator(store: store, hexClient: client, summarizer: summarizer)
        connectLibrary()
    }

    var isViewingLiveRecording: Bool {
        coordinator.phase.isRecording && library.selectedNoteID == coordinator.phase.activeNoteID
    }

    var canToggleRecording: Bool {
        ready && (coordinator.phase.isRecording || (coordinator.phase == .idle && coordinator.recoverableSession == nil))
    }

    func bootstrap() async {
        guard !started else { return }
        started = true
        #if DEBUG
        let environment = ProcessInfo.processInfo.environment
        if let directory = environment["NOTE_TEST_DIRECTORY"] {
            settings.notesDirectoryPath = directory
            await library.open(settings.notesDirectoryURL)
            return
        }
        if environment["XCTestConfigurationFilePath"] != nil { return }
        #endif
        do {
            settings = try await settingsStore.load()
        } catch {
            settings.autoSummarizeAfterRecording = false
            library.errorMessage = "설정을 읽지 못해 자동 요약을 껐습니다. 설정을 변경하기 전에 config.json을 확인하세요."
        }
        if settings.hexBinaryPathOverride != nil { configureHex() }
        await library.open(settings.notesDirectoryURL)
        await refreshHexStatus()
        availablePresets = await Self.installedPresets(using: summarizer)
        ready = true
    }

    @concurrent private static func installedPresets(using summarizer: CLISummarizer) async -> Set<SummarizerPresetID> {
        Set(SummarizerPresetID.allCases.filter { summarizer.isAvailable(preset: $0) })
    }

    private func connectLibrary() {
        coordinator.onNotesChanged = { [weak library] in
            Task { await library?.reload() }
        }
    }

    private func configureHex() {
        hexClient = CLIHexClient(binaryPathOverride: settings.hexBinaryPathOverride)
        coordinator = RecordingCoordinator(store: library.store, hexClient: hexClient, summarizer: summarizer)
        connectLibrary()
    }

    func refreshHexStatus() async {
        let client = hexClient
        do {
            let status = try await client.status()
            guard client === hexClient else { return }
            hexAvailability = status.daemonRunning ? .ready : .daemonStopped
            coordinator.checkRecoverableSession(notes: library.notes, hexStatus: status)
        } catch {
            guard client === hexClient else { return }
            hexAvailability = (error as? HexError) == .notInstalled ? .notInstalled : .daemonStopped
            coordinator.checkRecoverableSession(notes: library.notes, hexStatus: nil)
        }
    }

    func toggleRecording() async {
        guard canToggleRecording else { return }
        if coordinator.phase.isRecording {
            library.selectedNoteID = coordinator.phase.activeNoteID
            await coordinator.stopRecording(settings: settings)
        } else {
            await coordinator.startRecording(in: settings.notesDirectoryURL)
            if coordinator.phase.isRecording {
                hexAvailability = .ready
                returnToLiveRecording()
            } else {
                await refreshHexStatus()
            }
        }
    }

    func returnToLiveRecording() {
        guard coordinator.phase.isRecording else { return }
        library.query = ""
        library.selectedNoteID = coordinator.phase.activeNoteID
    }

    func dismissError() {
        if library.errorMessage != nil {
            library.errorMessage = nil
        } else {
            coordinator.dismissError()
        }
    }

    func summarize(note: MeetingNote, preset: SummarizerPresetID? = nil, prompt: PromptPreset? = nil) async {
        await summaries.summarize(
            note: note, preset: preset ?? settings.selectedPreset,
            prompt: prompt ?? settings.activePromptPreset, settings: settings
        )
    }

    func canTrash(_ note: MeetingNote) -> Bool {
        note.origin == .managed && coordinator.phase.activeNoteID != note.id
            && !summaries.summarizingNoteIDs.contains(note.id)
            && coordinator.recoverableSession?.note?.id != note.id
    }

    func saveSettings(_ updated: AppSettings) {
        guard updated != settings else { return }
        let directoryChanged = updated.notesDirectoryPath != settings.notesDirectoryPath
        let hexChanged = updated.hexBinaryPathOverride != settings.hexBinaryPathOverride
        let editingText = updated.promptPresets != settings.promptPresets
            || updated.customCommandTemplate != settings.customCommandTemplate
        let deferWrite = editingText && updated.autoSummarizeAfterRecording == settings.autoSummarizeAfterRecording
        settings = updated
        pendingSettingsSave?.cancel()
        pendingSettingsSave = Task {
            if deferWrite { try? await Task.sleep(for: .milliseconds(300)) }
            guard !Task.isCancelled else { return }
            do {
                try await settingsStore.save(updated)
            } catch {
                library.errorMessage = "설정 저장 실패: \(error.localizedDescription)"
            }
            if !Task.isCancelled { pendingSettingsSave = nil }
        }
        if hexChanged { configureHex() }
        if directoryChanged || hexChanged {
            Task {
                guard settings.notesDirectoryPath == updated.notesDirectoryPath else { return }
                if directoryChanged { await library.open(updated.notesDirectoryURL) }
                await refreshHexStatus()
            }
        }
    }

    func openHexApp() {
        do {
            try hexClient.openHexApp()
            Task {
                try? await Task.sleep(for: .seconds(1))
                await refreshHexStatus()
            }
        } catch {
            library.errorMessage = "Hex 앱을 실행하지 못했습니다: \(error.localizedDescription)"
        }
    }

    func isSummarizerAvailable(_ preset: SummarizerPresetID) -> Bool {
        if preset == .custom {
            return summarizer.isAvailable(preset: preset, customTemplate: settings.customCommandTemplate)
        }
        return availablePresets.contains(preset)
    }
}
