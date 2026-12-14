import Foundation
import NoteCore
import Testing

struct SettingsStoreTests {
    @Test func legacyAgyTemplateUsesTheCurrentDefaultWhenLoaded() throws {
        var settings = AppSettings.default
        settings.customCommandTemplate = #"agy -p --disable-slash-commands "{prompt}""#
        let data = try JSONEncoder().encode(settings)
        let updated = try JSONDecoder().decode(AppSettings.self, from: data)
        #expect(updated.customCommandTemplate != settings.customCommandTemplate)
        #expect(updated.customCommandTemplate == AppSettings.default.customCommandTemplate)
    }

    @Test func partialSettingsPreserveOptOutAndInvalidFilesAreNotTreatedAsFirstLaunch() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let store = SettingsStore(configURL: file)
        try #"{"selectedPreset":"claude","autoSummarizeAfterRecording":false}"#.write(to: file, atomically: true, encoding: .utf8)
        let partial = try await store.load()
        #expect(partial.selectedPreset == .claude)
        #expect(!partial.autoSummarizeAfterRecording)
        #expect(partial.summaryTimeoutSeconds == 300)
        try "{}".write(to: file, atomically: true, encoding: .utf8)
        #expect(try await !store.load().autoSummarizeAfterRecording)
        try "{".write(to: file, atomically: true, encoding: .utf8)
        await #expect(throws: DecodingError.self) { try await store.load() }
        #expect(try String(contentsOf: file, encoding: .utf8) == "{")
    }

    @Test func settingsStoreReturnsDefaultWhenMissingAndRoundTripsSavedValues() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("note-settings-tests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let configURL = dir.appendingPathComponent("config.json")
        let store = SettingsStore(configURL: configURL)

        let defaults = try await store.load()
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

        let reloaded = try await store.load()
        #expect(reloaded == modified)
    }
}
