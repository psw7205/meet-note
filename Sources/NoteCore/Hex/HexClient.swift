import Foundation

public enum HexMeetingState: String, Equatable, Sendable {
    case idle
    case recording
    case stopping
    case transcribing
    case unknown
}

public struct HexStatus: Equatable, Sendable {
    public let daemonRunning: Bool
    public let meetingID: String?
    public let meetingState: HexMeetingState

    public init(daemonRunning: Bool, meetingID: String?, meetingState: HexMeetingState) {
        self.daemonRunning = daemonRunning
        self.meetingID = meetingID
        self.meetingState = meetingState
    }
}

public struct MeetingSession: Equatable, Sendable {
    public let id: String
    public let startedAt: Date

    static func isValidID(_ id: String) -> Bool {
        !id.isEmpty && id != "latest" && !id.hasPrefix("-") && !id.contains(where: \.isWhitespace)
    }

    public init(id: String, startedAt: Date) {
        self.id = id
        self.startedAt = startedAt
    }
}

public enum HexError: Error, Equatable, Sendable {
    case notInstalled
    case daemonNotRunning
    case commandFailed(code: Int32, stderr: String)
    case invalidResponse(String)
}

public protocol HexClient: Sendable {
    func isInstalled() -> Bool
    func status() async throws -> HexStatus
    func startMeeting() async throws -> MeetingSession
    func stopMeeting(id: String) async throws
    func fetchTranscript(id: String, fromMs: Int?) async throws -> [TranscriptSegment]
    func transcriptStream(session: MeetingSession) -> AsyncThrowingStream<[TranscriptSegment], Error>
    func openHexApp() throws
}
