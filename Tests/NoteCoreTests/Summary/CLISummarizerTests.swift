import Foundation
import NoteCore
import Testing

struct CLISummarizerTests {
    @Test func agyPresetRunsInIsolatedTempCwdWithStdinAndDisableSlashCommandsFlag() async throws {
        let capture = InvocationCapture()
        let runner = RecordingCommandRunner(capture: capture) {
            CommandResult(exitCode: 0, stdout: "### 핵심 요약\n- 테스트 통과\n", stderr: "")
        }

        let summarizer = CLISummarizer(
            runner: runner,
            executableResolver: { name in
                name == "agy" ? URL(fileURLWithPath: "/usr/local/bin/agy") : nil
            }
        )

        let transcript = "[00:00] You: 배포 일정을 확인합시다."
        let summary = try await summarizer.summarize(
            SummaryRequest(
                transcriptText: transcript,
                preset: .agy,
                prompt: "회의록을 요약해줘",
                customTemplate: nil,
                timeoutSeconds: 60
            )
        )

        #expect(summary == "### 핵심 요약\n- 테스트 통과")
        let recorded = try #require(capture.last)
        #expect(recorded.arguments == ["--disable-slash-commands"])
        let stdinText = try #require(recorded.stdin.flatMap { String(data: $0, encoding: .utf8) })
        #expect(stdinText.hasPrefix("회의록을 요약해줘"))
        #expect(stdinText.hasSuffix(transcript))
        let cwd = try #require(recorded.workingDirectory)
        #expect(cwd.lastPathComponent.hasPrefix("note-summary-"))
        #expect(!FileManager.default.fileExists(atPath: cwd.path))
    }

    @Test func claudePresetSeparatesPromptFromEmptyToolList() async throws {
        let capture = InvocationCapture()
        let runner = RecordingCommandRunner(capture: capture) {
            CommandResult(exitCode: 0, stdout: "요약", stderr: "")
        }
        let summarizer = CLISummarizer(
            runner: runner,
            executableResolver: { name in
                name == "claude" ? URL(fileURLWithPath: "/usr/local/bin/claude") : nil
            }
        )
        let transcript = "[00:00] You: 다음 주에 배포합니다."
        _ = try await summarizer.summarize(
            SummaryRequest(transcriptText: transcript, preset: .claude, prompt: "핵심만 정리")
        )

        let recorded = try #require(capture.last)
        #expect(recorded.arguments.dropLast() == ["-p", "--tools", "", "--"])
        let prompt = try #require(recorded.arguments.last)
        #expect(prompt.hasPrefix("핵심만 정리"))
        #expect(!prompt.contains(transcript))
        #expect(recorded.stdin == Data(transcript.utf8))
    }

    @Test func largeTranscriptOver200KBPassesViaStdinWithoutArgMaxFailure() async throws {
        let baseLine = "[01:23] You: 장시간 회의 전사 텍스트 테스트 문장입니다. 배포와 QA 일정을 조율합니다.\n"
        let repeatCount = (250_000 / baseLine.utf8.count) + 1
        let largeTranscript = String(repeating: baseLine, count: repeatCount)
        #expect(largeTranscript.utf8.count > 200_000)

        let summarizer = CLISummarizer(
            runner: ProcessCommandRunner(),
            executableResolver: { _ in URL(fileURLWithPath: "/bin/cat") }
        )

        // Use custom template running /bin/cat on stdin (by reading stdin directly via /bin/cat)
        let summary = try await summarizer.summarize(
            SummaryRequest(
                transcriptText: largeTranscript,
                preset: .custom,
                prompt: "요약",
                customTemplate: "/bin/cat",
                timeoutSeconds: 10
            )
        )

        #expect(summary.utf8.count > 200_000)
        #expect(summary.contains("장시간 회의 전사 텍스트 테스트 문장입니다."))
    }

    @Test func hangingSummarizerTerminatesOnTimeoutAndCleansUpTempDir() async throws {
        let markerDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("note-hang-check-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: markerDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: markerDir) }
        let cwdFile = markerDir.appendingPathComponent("cwd.txt")

        let summarizer = CLISummarizer(runner: ProcessCommandRunner())

        do {
            _ = try await summarizer.summarize(
                SummaryRequest(
                    transcriptText: "[00:00] You: 테스트",
                    preset: .custom,
                    prompt: "요약",
                    customTemplate: "pwd > \"\(cwdFile.path)\"; /bin/sleep 10",
                    timeoutSeconds: 1
                )
            )
            Issue.record("Expected SummaryError.timedOut")
        } catch let error as SummaryError {
            #expect(error == .timedOut(seconds: 1))
            if let capturedCwd = try? String(contentsOf: cwdFile, encoding: .utf8)
                .trimmingCharacters(in: .whitespacesAndNewlines), !capturedCwd.isEmpty
            {
                #expect(!FileManager.default.fileExists(atPath: capturedCwd))
            }
        }
    }

    @Test func customTemplateSubstitutesTranscriptFileAndCleansUpAfterExecution() async throws {
        let summarizer = CLISummarizer(runner: ProcessCommandRunner())
        let transcript = "[00:10] Them: 임시 파일 전달 검증"

        let output = try await summarizer.summarize(
            SummaryRequest(
                transcriptText: transcript,
                preset: .custom,
                prompt: "핵심만",
                customTemplate: "printf '%s\\n' \"{transcript_file}\"; /bin/cat \"{transcript_file}\"",
                timeoutSeconds: 10
            )
        )

        let lines = output.split(separator: "\n", maxSplits: 1).map(String.init)
        #expect(lines.count == 2)
        let tempPath = lines[0]
        #expect(lines[1] == transcript)
        #expect(!FileManager.default.fileExists(atPath: tempPath))
    }

    @Test func emptyTranscriptThrowsEmptyTranscriptBeforeSpawningProcess() async throws {
        let capture = InvocationCapture()
        let runner = RecordingCommandRunner(capture: capture) {
            CommandResult(exitCode: 0, stdout: "should not run", stderr: "")
        }
        let summarizer = CLISummarizer(
            runner: runner,
            executableResolver: { _ in URL(fileURLWithPath: "/usr/local/bin/agy") }
        )

        await #expect(throws: SummaryError.emptyTranscript) {
            try await summarizer.summarize(
                SummaryRequest(
                    transcriptText: "   \n\t  ",
                    preset: .agy,
                    prompt: "요약",
                    customTemplate: nil,
                    timeoutSeconds: 30
                )
            )
        }
        #expect(capture.callCount == 0)
    }

    @Test func codexPresetUsesSkipGitRepoCheckAndPassesPromptAndTranscriptViaStdin() async throws {
        let capture = InvocationCapture()
        let runner = RecordingCommandRunner(capture: capture) {
            CommandResult(exitCode: 0, stdout: "### 핵심 요약\n- 코덱스 요약", stderr: "")
        }
        let summarizer = CLISummarizer(
            runner: runner,
            executableResolver: { name in
                name == "codex" ? URL(fileURLWithPath: "/usr/local/bin/codex") : nil
            }
        )

        let summary = try await summarizer.summarize(
            SummaryRequest(
                transcriptText: "[00:00] You: 코덱스 테스트 발화",
                preset: .codex,
                prompt: "핵심만 정리",
                customTemplate: nil,
                timeoutSeconds: 60
            )
        )

        #expect(summary == "### 핵심 요약\n- 코덱스 요약")
        let recorded = try #require(capture.last)
        #expect(recorded.arguments == ["exec", "--skip-git-repo-check", "-"])
        let stdinText = try #require(recorded.stdin.flatMap { String(data: $0, encoding: .utf8) })
        #expect(stdinText.contains("핵심만 정리"))
        #expect(stdinText.contains("코덱스 테스트 발화"))
    }
}

private struct RecordedInvocation: Sendable {
    let executable: URL
    let arguments: [String]
    let stdin: Data?
    let workingDirectory: URL?
}

private final class InvocationCapture: @unchecked Sendable {
    private let lock = NSLock()
    private var invocations: [RecordedInvocation] = []

    var callCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return invocations.count
    }

    var last: RecordedInvocation? {
        lock.lock()
        defer { lock.unlock() }
        return invocations.last
    }

    func append(_ invocation: RecordedInvocation) {
        lock.lock()
        invocations.append(invocation)
        lock.unlock()
    }
}

private final class RecordingCommandRunner: CommandRunner, @unchecked Sendable {
    private let capture: InvocationCapture
    private let response: @Sendable () -> CommandResult

    init(capture: InvocationCapture, response: @escaping @Sendable () -> CommandResult) {
        self.capture = capture
        self.response = response
    }

    func run(
        executable: URL,
        arguments: [String],
        stdin: Data?,
        workingDirectory: URL?,
        environment: [String: String]?,
        timeout: Duration?
    ) async throws -> CommandResult {
        capture.append(
            RecordedInvocation(
                executable: executable,
                arguments: arguments,
                stdin: stdin,
                workingDirectory: workingDirectory
            )
        )
        return response()
    }
}
