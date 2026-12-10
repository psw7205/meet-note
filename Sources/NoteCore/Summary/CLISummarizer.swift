import Foundation

public final class CLISummarizer: Summarizer, @unchecked Sendable {
    private let runner: CommandRunner
    private let executableResolver: @Sendable (String) -> URL?
    private let environmentProvider: @Sendable () -> [String: String]

    public init(
        runner: CommandRunner = ProcessCommandRunner(),
        executableResolver: (@Sendable (String) -> URL?)? = nil,
        environmentProvider: (@Sendable () -> [String: String])? = nil
    ) {
        self.runner = runner
        let envProvider = environmentProvider ?? { ShellPathResolver.resolvedEnvironment() }
        self.environmentProvider = envProvider
        self.executableResolver = executableResolver ?? { name in
            ShellPathResolver.findExecutable(named: name, environment: envProvider())
        }
    }

    public func isAvailable(preset: SummarizerPresetID, customTemplate: String? = nil) -> Bool {
        switch preset {
        case .agy:
            return executableResolver("agy") != nil
        case .claude:
            return executableResolver("claude") != nil
        case .codex:
            return executableResolver("codex") != nil
        case .custom:
            let trimmed = (customTemplate ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return !trimmed.isEmpty
        }
    }

    public func summarize(_ request: SummaryRequest) async throws -> String {
        let trimmedTranscript = request.transcriptText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTranscript.isEmpty else {
            throw SummaryError.emptyTranscript
        }

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("note-summary-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: tempDir)
        }

        let timeout = Duration.seconds(max(1, request.timeoutSeconds))
        let baseEnv = environmentProvider()
        let stdinData = Data(request.transcriptText.utf8)

        let result: CommandResult
        do {
            switch request.preset {
            case .agy:
                guard let bin = executableResolver("agy") else {
                    throw SummaryError.cliNotFound("agy")
                }
                result = try await runner.run(
                    executable: bin,
                    arguments: ["-p", "--disable-slash-commands", Self.stdinPrompt(request.prompt)],
                    stdin: stdinData,
                    workingDirectory: tempDir,
                    environment: baseEnv,
                    timeout: timeout
                )

            case .claude:
                guard let bin = executableResolver("claude") else {
                    throw SummaryError.cliNotFound("claude")
                }
                result = try await runner.run(
                    executable: bin,
                    arguments: ["-p", "--tools", "", Self.stdinPrompt(request.prompt)],
                    stdin: stdinData,
                    workingDirectory: tempDir,
                    environment: baseEnv,
                    timeout: timeout
                )

            case .codex:
                guard let bin = executableResolver("codex") else {
                    throw SummaryError.cliNotFound("codex")
                }
                let combinedStdin = Data("\(Self.stdinPrompt(request.prompt))\n\n---\n\n\(request.transcriptText)".utf8)
                result = try await runner.run(
                    executable: bin,
                    arguments: ["exec", "--skip-git-repo-check", "-"],
                    stdin: combinedStdin,
                    workingDirectory: tempDir,
                    environment: baseEnv,
                    timeout: timeout
                )

            case .custom:
                let template = (request.customTemplate ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !template.isEmpty else {
                    throw SummaryError.cliNotFound("custom")
                }
                let transcriptFile = tempDir.appendingPathComponent("transcript.txt")
                try stdinData.write(to: transcriptFile, options: [.atomic])

                // Bind template placeholders through environment variables to avoid shell-injection from prompt text.
                var env = baseEnv
                env["NOTE_PROMPT"] = request.prompt
                env["NOTE_TRANSCRIPT_FILE"] = transcriptFile.path
                let commandString = template
                    .replacingOccurrences(of: "{prompt}", with: "${NOTE_PROMPT}")
                    .replacingOccurrences(of: "{transcript_file}", with: "${NOTE_TRANSCRIPT_FILE}")

                result = try await runner.run(
                    executable: URL(fileURLWithPath: "/bin/zsh"),
                    arguments: ["-c", commandString],
                    stdin: stdinData,
                    workingDirectory: tempDir,
                    environment: env,
                    timeout: timeout
                )
            }
        } catch let error as SummaryError {
            throw error
        } catch let error as CommandError {
            switch error {
            case .executableNotFound(let name):
                throw SummaryError.cliNotFound(name)
            case .timedOut(let seconds):
                throw SummaryError.timedOut(seconds: seconds)
            case .cancelled:
                throw SummaryError.cancelled
            case .launchFailed(let message):
                throw SummaryError.failed(exitCode: -1, stderr: message)
            }
        } catch is CancellationError {
            throw SummaryError.cancelled
        }

        guard result.exitCode == 0 else {
            throw SummaryError.failed(exitCode: result.exitCode, stderr: result.stderr.trimmingCharacters(in: .whitespacesAndNewlines))
        }

        let output = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !output.isEmpty else {
            throw SummaryError.emptyOutput
        }
        return output
    }

    private static func stdinPrompt(_ prompt: String) -> String {
        """
        \(prompt)

        (전사 원문은 표준 입력(stdin)으로 전달됩니다. 도구를 호출하거나 파일을 수정하지 말고 마크다운 요약 본문만 출력하세요.)
        """
    }
}
