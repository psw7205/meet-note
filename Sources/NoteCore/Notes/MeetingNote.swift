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

public struct SummaryVersion: Equatable, Sendable {
    public let createdAt: Date?
    public let summarizer: String?
    public let promptName: String?
    public let markdown: String
}

public struct MeetingNote: Identifiable, Equatable, Sendable {
    public var id: URL { fileURL }
    public var hasStructuredTranscript: Bool {
        !segments.isEmpty && segments.count == transcriptMarkdown.split(whereSeparator: \.isNewline).count
    }
    public let fileURL: URL
    public let date: Date
    public let durationText: String?
    public let hexID: String?
    public var summarizer: String? { summaries.first?.summarizer }
    public let status: NoteStatus
    public let origin: NoteOrigin
    public let title: String
    public let summaries: [SummaryVersion]
    public var summaryMarkdown: String { summaries.first?.markdown ?? "" }
    public let transcriptMarkdown: String
    public let segments: [TranscriptSegment]
    public let rawMarkdown: String

    public init(
        fileURL: URL,
        date: Date,
        durationText: String?,
        hexID: String?,
        status: NoteStatus,
        origin: NoteOrigin,
        title: String,
        summaries: [SummaryVersion],
        transcriptMarkdown: String,
        segments: [TranscriptSegment],
        rawMarkdown: String
    ) {
        self.fileURL = fileURL
        self.date = date
        self.durationText = durationText
        self.hexID = hexID
        self.status = status
        self.origin = origin
        self.title = title
        self.summaries = summaries
        self.transcriptMarkdown = transcriptMarkdown
        self.segments = segments
        self.rawMarkdown = rawMarkdown
    }
}

public enum NoteStoreError: LocalizedError, Equatable, Sendable {
    case readOnlyExternalNote
    case contentChanged
    case invalidMarkdownStructure
    case directoryUnavailable(String)

    public var errorDescription: String? {
        switch self {
        case .readOnlyExternalNote: "읽기 전용 문서입니다."
        case .contentChanged: "기존 내용을 덮어쓸 수 없습니다. 회의록 파일을 확인해 주세요."
        case .invalidMarkdownStructure: "회의록의 Markdown 구조를 확인해 주세요."
        case .directoryUnavailable(let message): message
        }
    }
}

extension MeetingNote {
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
                status: note.status,
                origin: note.origin,
                title: editingExisting.title,
                summaries: note.summaries,
                transcriptMarkdown: note.transcriptMarkdown,
                segments: note.segments,
                rawMarkdown: note.rawMarkdown
            )
        }
    }
}
