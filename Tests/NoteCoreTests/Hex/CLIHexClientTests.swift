import Foundation
import NoteCore
import Testing

struct CLIHexClientTests {
    private func loadFixture(_ name: String) throws -> String {
        let url = try #require(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures"))
        return try String(contentsOf: url, encoding: .utf8)
    }

    @Test func parsesStatusJsonFixture() async throws {
        let fixture = try loadFixture("hex-status-recording")
        let runner = StubCommandRunner { _, args, _ in
            #expect(args == ["status", "--json"])
            return CommandResult(exitCode: 0, stdout: fixture, stderr: "")
        }
        let client = CLIHexClient(
            runner: runner,
            binaryURLProvider: { URL(fileURLWithPath: "/usr/bin/true") }
        )

        let status = try await client.status()
        #expect(status.daemonRunning == true)
        #expect(status.meetingState == .recording)
        #expect(status.meetingID == "1790000500000-1002")
    }

    @Test func parsesMeetingsShowJsonFixture() async throws {
        let fixture = try loadFixture("hex-meetings-show")
        let runner = StubCommandRunner { _, args, _ in
            #expect(args == ["meetings", "show", "1790000500000-1002", "--json"])
            return CommandResult(exitCode: 0, stdout: fixture, stderr: "")
        }
        let client = CLIHexClient(
            runner: runner,
            binaryURLProvider: { URL(fileURLWithPath: "/usr/bin/true") }
        )

        let segments = try await client.fetchTranscript(id: "1790000500000-1002", fromMs: nil)
        #expect(segments.count == 2)
        #expect(segments[0].offsetMs == 1250)
        #expect(segments[0].speaker == "Them")
        #expect(segments[0].text == "배포 일정은 다음 주 목요일로 맞추는 게 좋겠습니다.")
        #expect(segments[1].offsetMs == 5200)
        #expect(segments[1].speaker == "You")
        #expect(segments[1].text == "좋아요, 그럼 QA 마감은 화요일 오후까지로 잡죠.")
    }

    @Test func transcriptStreamSurvivesTransientPollFailureAndMergesSegmentRevisions() async throws {
        let pollCounter = PollState()
        let runner = StubCommandRunner { _, args, _ in
            guard args.prefix(3) == ["meetings", "show", "mtg-live"] else {
                return CommandResult(exitCode: 0, stdout: "{}", stderr: "")
            }
            let call = pollCounter.next()
            switch call {
            case 1:
                let json = """
                {
                  "version": 1,
                  "entries": [
                    { "source": "microphone", "start_ms": 1000, "text": "첫 번째 발화" },
                    { "source": "system", "start_ms": 4000, "text": "두 번째 발화 진행" }
                  ]
                }
                """
                return CommandResult(exitCode: 0, stdout: json, stderr: "")
            case 2:
                return CommandResult(exitCode: 1, stdout: "", stderr: "temporary lock")
            default:
                let json = """
                {
                  "version": 1,
                  "entries": [
                    { "source": "system", "start_ms": 4000, "text": "두 번째 발화 보정 완료" },
                    { "source": "microphone", "start_ms": 9000, "text": "세 번째 신규 발화" }
                  ]
                }
                """
                return CommandResult(exitCode: 0, stdout: json, stderr: "")
            }
        }

        let client = CLIHexClient(
            runner: runner,
            pollInterval: .milliseconds(25),
            binaryURLProvider: { URL(fileURLWithPath: "/usr/bin/true") }
        )

        var emissions: [[TranscriptSegment]] = []
        let session = MeetingSession(id: "mtg-live", startedAt: Date())
        for try await snapshot in client.transcriptStream(session: session) {
            emissions.append(snapshot)
            if emissions.count >= 2 {
                break
            }
        }

        #expect(emissions.count == 2)
        #expect(emissions[0].count == 2)
        #expect(emissions[1].count == 3)
        #expect(emissions[1][0].text == "첫 번째 발화")
        #expect(emissions[1][1].text == "두 번째 발화 보정 완료")
        #expect(emissions[1][2].text == "세 번째 신규 발화")
    }

    @Test func stopMeetingWaitsUntilHexLeavesTranscribingState() async throws {
        let stateStep = PollState()
        let runner = StubCommandRunner { _, args, _ in
            if args.prefix(2) == ["meetings", "stop"] {
                return CommandResult(exitCode: 0, stdout: "", stderr: "")
            }
            if args == ["status", "--json"] {
                let step = stateStep.next()
                let stateName: String
                switch step {
                case 1: stateName = "stopping"
                case 2: stateName = "transcribing"
                default: stateName = "idle"
                }
                let json = """
                { "version": 1, "running": true, "meeting": { "id": "mtg-1", "state": "\(stateName)" } }
                """
                return CommandResult(exitCode: 0, stdout: json, stderr: "")
            }
            return CommandResult(exitCode: 0, stdout: "{}", stderr: "")
        }

        let client = CLIHexClient(
            runner: runner,
            pollInterval: .milliseconds(15),
            binaryURLProvider: { URL(fileURLWithPath: "/usr/bin/true") }
        )

        try await client.stopMeeting(id: "mtg-1")
        #expect(stateStep.current >= 3)
    }

    @Test func retryAfterLostStopResponseAcceptsOnlyConfirmedIdle() async throws {
        let runner = StubCommandRunner { _, args, _ in
            if args.first == "status" {
                return CommandResult(exitCode: 0, stdout: #"{"meeting":{"state":"idle"}}"#, stderr: "")
            }
            return CommandResult(exitCode: 1, stdout: "", stderr: "already stopped")
        }
        let client = CLIHexClient(runner: runner, binaryURLProvider: { URL(fileURLWithPath: "/usr/bin/true") })
        try await client.stopMeeting(id: "meeting")
    }

    @Test func unavailableStatusDoesNotConfirmStop() async {
        let runner = StubCommandRunner { _, args, _ in
            if args.first == "status" { throw HexError.daemonNotRunning }
            return CommandResult(exitCode: 0, stdout: "{}", stderr: "")
        }
        let client = CLIHexClient(runner: runner, binaryURLProvider: { URL(fileURLWithPath: "/usr/bin/true") })
        await #expect(throws: HexError.daemonNotRunning) {
            try await client.stopMeeting(id: "current")
        }
    }

    @Test func recordingRequiresAnExplicitIDAndNeverTargetsLatest() async throws {
        let client = CLIHexClient(
            runner: StubCommandRunner { _, args, _ in
                #expect(args == ["meetings", "record", "--json"] || args == ["status", "--json"])
                return CommandResult(exitCode: 0, stdout: "{}", stderr: "")
            }, binaryURLProvider: { URL(fileURLWithPath: "/usr/bin/true") }, environmentProvider: { [:] }
        )
        await #expect(throws: HexError.self) { try await client.stopMeeting(id: "latest") }
        await #expect(throws: HexError.self) { try await client.fetchTranscript(id: "", fromMs: nil) }
        await #expect(throws: HexError.self) { try await client.startMeeting() }
    }

    @Test func startUsesJSONMeetingIDBeforePollingStatus() async throws {
        let runner = StubCommandRunner { _, args, _ in
            #expect(args == ["meetings", "record", "--json"])
            return CommandResult(exitCode: 0, stdout: #"{"meeting":{"id":"actual"}}"#, stderr: "")
        }
        let client = CLIHexClient(
            runner: runner, binaryURLProvider: { URL(fileURLWithPath: "/usr/bin/true") }, environmentProvider: { [:] }
        )
        #expect(try await client.startMeeting().id == "actual")
    }

    @Test func startMeetingThrowsNotInstalledWhenBinaryMissing() async throws {
        let runner = StubCommandRunner { _, _, _ in
            CommandResult(exitCode: 0, stdout: "", stderr: "")
        }
        let client = CLIHexClient(
            runner: runner,
            binaryURLProvider: { nil }
        )

        await #expect(throws: HexError.notInstalled) {
            try await client.startMeeting()
        }
    }
}

private final class StubCommandRunner: CommandRunner, @unchecked Sendable {
    private let handler: @Sendable (URL, [String], Data?) async throws -> CommandResult

    init(handler: @escaping @Sendable (URL, [String], Data?) async throws -> CommandResult) {
        self.handler = handler
    }

    func run(
        executable: URL,
        arguments: [String],
        stdin: Data?,
        workingDirectory: URL?,
        environment: [String: String]?,
        timeout: Duration?
    ) async throws -> CommandResult {
        try await handler(executable, arguments, stdin)
    }
}

private final class PollState: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    var current: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }

    func next() -> Int {
        lock.lock()
        defer { lock.unlock() }
        count += 1
        return count
    }
}
