import Foundation
import NoteCore
import Testing

struct SettingsStoreTests {
    @Test func settingsStoreReturnsDefaultWhenMissingAndRoundTripsSavedValues() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("note-settings-tests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let configURL = dir.appendingPathComponent("config.json")
        let store = SettingsStore(configURL: configURL)

        let defaults = await store.load()
        #expect(defaults.notesDirectoryPath.hasSuffix("Documents/MeetingNotes"))
        #expect(defaults.selectedPreset == .agy)
        #expect(defaults.autoSummarizeAfterRecording == true)
        #expect(defaults.summaryTimeoutSeconds == 300)
        #expect(!defaults.promptPresets.isEmpty)

        var modified = defaults
        modified.notesDirectoryPath = "/tmp/custom-vault/Meetings"
        modified.selectedPreset = .claude
        modified.autoSummarizeAfterRecording = false
        modified.summaryTimeoutSeconds = 180
        modified.customCommandTemplate = "my-llm --file \"{transcript_file}\" \"{prompt}\""
        try await store.save(modified)

        let reloaded = await store.load()
        #expect(reloaded == modified)
    }
}
