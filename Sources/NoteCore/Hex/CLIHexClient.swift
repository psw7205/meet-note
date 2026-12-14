import Foundation

public final class CLIHexClient: HexClient {
    private let runner: CommandRunner
    private let pollInterval: Duration
    private let binaryURLProvider: @Sendable () -> URL?
    private let environmentProvider: @Sendable () -> [String: String]

    public init(
        runner: CommandRunner = ProcessCommandRunner(),
        pollInterval: Duration = .seconds(1.5),
        binaryPathOverride: String? = nil,
        binaryURLProvider: (@Sendable () -> URL?)? = nil,
        environmentProvider: (@Sendable () -> [String: String])? = nil
    ) {
        self.runner = runner
        self.pollInterval = pollInterval
        let envProvider = environmentProvider ?? { ShellPathResolver.resolvedEnvironment() }
        self.environmentProvider = envProvider
        self.binaryURLProvider = binaryURLProvider ?? {
            ShellPathResolver.findExecutable(named: "hex", overridePath: binaryPathOverride, environment: envProvider())
        }
    }

    public func isInstalled() -> Bool {
        binaryURLProvider() != nil
    }

    public func status() async throws -> HexStatus {
        let binary = try requireBinary()
        let result = try await runHex(binary, arguments: ["status", "--json"], timeout: .seconds(10))
        if result.exitCode != 0 {
            return HexStatus(daemonRunning: false, meetingID: nil, meetingState: .idle)
        }
        return try Self.parseStatus(from: result.stdout)
    }

    public func startMeeting() async throws -> MeetingSession {
        let binary = try requireBinary()
        let recordResult = try await runHex(binary, arguments: ["meetings", "record", "--json"], timeout: .seconds(20))
        guard recordResult.exitCode == 0 else {
            let lower = recordResult.stderr.lowercased()
            if lower.contains("not running") || lower.contains("connection refused") || lower.contains("offline") {
                throw HexError.daemonNotRunning
            }
            throw HexError.commandFailed(code: recordResult.exitCode, stderr: recordResult.stderr)
        }

        if let id = Self.extractMeetingID(from: recordResult.stdout), MeetingSession.isValidID(id) {
            return MeetingSession(id: id, startedAt: Date())
        }
        if let current = try? await status(), current.daemonRunning, current.meetingState == .recording,
           let id = current.meetingID, MeetingSession.isValidID(id) {
            return MeetingSession(id: id, startedAt: Date())
        }
        throw HexError.invalidResponse("Recording started but the meeting ID is unavailable. Check Hex.")
    }

    public func stopMeeting(id: String) async throws {
        guard MeetingSession.isValidID(id) else { throw HexError.invalidResponse("Missing meeting ID") }
        let binary = try requireBinary()
        let args = ["meetings", "stop", "--id", id]
        let result = try await runHex(binary, arguments: args, timeout: .seconds(20))
        guard result.exitCode == 0 else {
            if let current = try? await status(), current.daemonRunning, current.meetingState == .idle {
                return
            }
            throw HexError.commandFailed(code: result.exitCode, stderr: result.stderr)
        }

        // Wait until Hex finishes stopping/transcribing so the caller gets the finalized transcript.
        let deadline = ContinuousClock.now + .seconds(120)
        while ContinuousClock.now < deadline {
            try Task.checkCancellation()
            let current = try await status()
            guard current.daemonRunning else { throw HexError.daemonNotRunning }
            switch current.meetingState {
            case .idle:
                return
            case .recording where current.meetingID != nil && current.meetingID != id:
                return
            case .unknown:
                throw HexError.invalidResponse("Unknown meeting state after stop")
            default:
                try await Task.sleep(for: pollInterval)
            }
        }
        throw HexError.invalidResponse("Meeting stop timed out")
    }

    public func fetchTranscript(id: String, fromMs: Int?) async throws -> [TranscriptSegment] {
        guard MeetingSession.isValidID(id) else { throw HexError.invalidResponse("Missing meeting ID") }
        let binary = try requireBinary()
        var args = ["meetings", "show", id, "--json"]
        if let fromMs, fromMs > 0 {
            let fromSeconds = fromMs / 1000
            args.append(contentsOf: ["--from", "\(fromSeconds)"])
        }
        let result = try await runHex(binary, arguments: args, timeout: .seconds(15))
        guard result.exitCode == 0 else {
            throw HexError.commandFailed(code: result.exitCode, stderr: result.stderr)
        }
        return try Self.parseTranscriptEntries(from: result.stdout, meetingID: id)
    }

    public func transcriptStream(session: MeetingSession) -> AsyncThrowingStream<[TranscriptSegment], Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                var merged: [TranscriptSegment] = []
                var consecutiveFailures = 0

                while !Task.isCancelled {
                    let fromMs: Int? = merged.last.map { max(0, $0.offsetMs - 5_000) }
                    do {
                        let incoming = try await fetchTranscript(id: session.id, fromMs: fromMs)
                        consecutiveFailures = 0
                        let updated = Self.mergeSegments(existing: merged, incoming: incoming)
                        if updated != merged {
                            merged = updated
                            continuation.yield(merged)
                        }
                    } catch is CancellationError {
                        break
                    } catch {
                        consecutiveFailures += 1
                        if consecutiveFailures >= 10 {
                            continuation.finish(throwing: error)
                            return
                        }
                    }

                    do {
                        try await Task.sleep(for: pollInterval)
                    } catch {
                        break
                    }
                }
                continuation.finish()
            }

            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }

    public func openHexApp() throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        process.arguments = ["-a", "Hex"]
        try process.run()
    }

    private func requireBinary() throws -> URL {
        guard let url = binaryURLProvider() else {
            throw HexError.notInstalled
        }
        return url
    }

    private func runHex(_ binary: URL, arguments: [String], timeout: Duration) async throws -> CommandResult {
        try await runner.run(
            executable: binary,
            arguments: arguments,
            stdin: nil,
            workingDirectory: nil,
            environment: environmentProvider(),
            timeout: timeout
        )
    }

    static func mergeSegments(
        existing: [TranscriptSegment],
        incoming: [TranscriptSegment]
    ) -> [TranscriptSegment] {
        guard !incoming.isEmpty else { return existing }
        var result = existing
        for segment in incoming {
            let key = (segment.offsetMs, segment.speaker)
            if let index = result.firstIndex(where: { ($0.offsetMs, $0.speaker) == key }) {
                result[index] = segment
            } else {
                result.append(segment)
            }
        }
        return result.sorted { lhs, rhs in
            if lhs.offsetMs != rhs.offsetMs {
                return lhs.offsetMs < rhs.offsetMs
            }
            return lhs.id < rhs.id
        }
    }

    static func parseStatus(from jsonString: String) throws -> HexStatus {
        guard let data = jsonString.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            throw HexError.invalidResponse("Invalid status JSON")
        }

        let meetingObj = root["meeting"] as? [String: Any]
        let meetingID = (meetingObj?["id"] as? String) ?? (root["meeting_id"] as? String)
        let rawState = (meetingObj?["state"] as? String)
            ?? (root["state"] as? String)
            ?? "unknown"
        let normalizedState = rawState.lowercased()

        let runningFlag = (root["running"] as? Bool)
            ?? (root["daemon_running"] as? Bool)
            ?? (normalizedState != "offline" && normalizedState != "stopped")

        let state: HexMeetingState
        switch normalizedState {
        case "recording": state = .recording
        case "stopping": state = .stopping
        case "transcribing": state = .transcribing
        case "idle", "ready", "offline", "stopped": state = .idle
        default: state = .unknown
        }

        return HexStatus(daemonRunning: runningFlag, meetingID: meetingID, meetingState: state)
    }

    static func parseTranscriptEntries(from jsonString: String, meetingID: String) throws -> [TranscriptSegment] {
        guard let data = jsonString.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            throw HexError.invalidResponse("Invalid meetings show JSON")
        }

        if let meeting = root["meeting"] as? [String: Any], let id = meeting["id"] as? String, id != meetingID {
            throw HexError.invalidResponse("Unexpected meeting ID")
        }
        guard let rawEntries = (root["entries"] as? [[String: Any]])
            ?? (root["segments"] as? [[String: Any]])
            ?? (root["turns"] as? [[String: Any]])
            else { throw HexError.invalidResponse("Missing transcript entries") }

        var segments: [TranscriptSegment] = []
        for entry in rawEntries {
            guard let text = entry["text"] as? String else { continue }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }

            let offsetMs: Int
            if let ms = entry["start_ms"] as? Int {
                offsetMs = ms
            } else if let ms = entry["offset_ms"] as? Int {
                offsetMs = ms
            } else if let msDouble = entry["start_ms"] as? Double {
                offsetMs = Int(msDouble)
            } else {
                offsetMs = 0
            }

            let speaker = resolveSpeaker(speaker: entry["speaker"] as? String, source: entry["source"] as? String)
            segments.append(TranscriptSegment(id: "\(offsetMs)-\(speaker)", offsetMs: offsetMs, speaker: speaker, text: trimmed))
        }
        return segments
    }

    private static func resolveSpeaker(speaker: String?, source: String?) -> String {
        if let speaker, !speaker.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return speaker.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        switch source?.lowercased() {
        case "microphone", "mic", "you", "local":
            return "You"
        case "system", "loopback", "them", "remote":
            return "Them"
        case let other? where !other.isEmpty:
            return other
        default:
            return "Speaker"
        }
    }

    private static func extractMeetingID(from output: String) -> String? {
        guard let data = output.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        if let id = root["id"] as? String { return id }
        if let meeting = root["meeting"] as? [String: Any], let id = meeting["id"] as? String { return id }
        return nil
    }
}
