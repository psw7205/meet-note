import Foundation

public struct SummaryRequest: Equatable, Sendable {
    public let transcriptText: String
    public let preset: SummarizerPresetID
    public let prompt: String
    public let customTemplate: String?
    public let timeoutSeconds: Int

    public init(
        transcriptText: String,
        preset: SummarizerPresetID,
        prompt: String,
        customTemplate: String? = nil,
        timeoutSeconds: Int = 300
    ) {
        self.transcriptText = transcriptText
        self.preset = preset
        self.prompt = prompt
        self.customTemplate = customTemplate
        self.timeoutSeconds = timeoutSeconds
    }
}

public enum SummaryError: Error, Equatable, Sendable {
    case cliNotFound(String)
    case emptyTranscript
    case failed(exitCode: Int32, stderr: String)
    case timedOut(seconds: Int)
    case cancelled
    case emptyOutput
}

public protocol Summarizer: Sendable {
    func summarize(_ request: SummaryRequest) async throws -> String
    func isAvailable(preset: SummarizerPresetID, customTemplate: String?) -> Bool
}
