import Foundation

public enum NoteStatus: String, Codable, Equatable, Sendable {
    case recording
    case transcribed
    case summarizing
    case done
    case failed
}

public enum NoteOrigin: Equatable, Sendable {
    case managed
    case externalReadOnly
}

public struct TranscriptSegment: Identifiable, Equatable, Sendable {
    public let id: String
    public let offsetMs: Int
    public let speaker: String
    public let text: String

    public init(id: String? = nil, offsetMs: Int, speaker: String, text: String) {
        self.offsetMs = max(0, offsetMs)
        self.speaker = speaker
        self.text = text
        self.id = id ?? "\(max(0, offsetMs))-\(speaker)"
    }
}

public struct MeetingNote: Identifiable, Equatable, Sendable {
    public var id: URL { fileURL }
    public let fileURL: URL
    public let date: Date
    public let durationText: String?
    public let hexID: String?
    public let summarizer: String?
    public let status: NoteStatus
    public let origin: NoteOrigin
    public let title: String
    public let summaryMarkdown: String
    public let transcriptMarkdown: String
    public let segments: [TranscriptSegment]
    public let rawMarkdown: String

    public init(
        fileURL: URL,
        date: Date,
        durationText: String?,
        hexID: String?,
        summarizer: String?,
        status: NoteStatus,
        origin: NoteOrigin,
        title: String,
        summaryMarkdown: String,
        transcriptMarkdown: String,
        segments: [TranscriptSegment],
        rawMarkdown: String
    ) {
        self.fileURL = fileURL
        self.date = date
        self.durationText = durationText
        self.hexID = hexID
        self.summarizer = summarizer
        self.status = status
        self.origin = origin
        self.title = title
        self.summaryMarkdown = summaryMarkdown
        self.transcriptMarkdown = transcriptMarkdown
        self.segments = segments
        self.rawMarkdown = rawMarkdown
    }
}

public enum NoteStoreError: Error, Equatable, Sendable {
    case readOnlyExternalNote
    case invalidMarkdownStructure
    case directoryUnavailable(String)
}
