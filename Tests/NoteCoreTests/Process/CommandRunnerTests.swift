import Foundation
import NoteCore
import Testing

struct CommandRunnerTests {
    @Test func repeatedPollingReleasesPipeDescriptors() async throws {
        func descriptorCount() throws -> Int {
            try FileManager.default.contentsOfDirectory(atPath: "/dev/fd").count
        }
        let before = try descriptorCount()
        let runner = ProcessCommandRunner()
        for _ in 0..<80 {
            let result = try await runner.run(
                executable: URL(fileURLWithPath: "/bin/echo"), arguments: ["poll"], timeout: .seconds(5)
            )
            #expect(result.stdout == "poll\n")
        }
        // Other suites can open files in the same test process.
        #expect(try descriptorCount() < before + 32)
    }

    @Test func timeoutStillAppliesAfterParentExitsWithInheritedPipes() async {
        let start = ContinuousClock.now
        await #expect(throws: CommandError.timedOut(seconds: 1)) {
            try await ProcessCommandRunner().run(
                executable: URL(fileURLWithPath: "/bin/sh"),
                arguments: ["-c", "/bin/sleep 3 & echo sent; exit 0"], timeout: .milliseconds(200)
            )
        }
        #expect(ContinuousClock.now - start < .seconds(2))
    }

    @Test func runsProcessWithStdinAndCapturesStdoutAndStderr() async throws {
        let runner = ProcessCommandRunner()
        let input = "안녕하세요, 실시간 전사 테스트입니다.\n두 번째 줄"
        let result = try await runner.run(
            executable: URL(fileURLWithPath: "/bin/cat"),
            arguments: [],
            stdin: Data(input.utf8),
            workingDirectory: nil,
            environment: nil,
            timeout: .seconds(5)
        )

        #expect(result.exitCode == 0)
        #expect(result.stdout == input)
        #expect(result.stderr.isEmpty)
    }

    @Test func terminatesProcessOnTimeout() async throws {
        let runner = ProcessCommandRunner()
        let start = ContinuousClock.now
        do {
            _ = try await runner.run(
                executable: URL(fileURLWithPath: "/bin/sleep"),
                arguments: ["10"],
                stdin: nil,
                workingDirectory: nil,
                environment: nil,
                timeout: .milliseconds(200)
            )
            Issue.record("Expected CommandError.timedOut")
        } catch let error as CommandError {
            if case .timedOut = error {
                #expect(ContinuousClock.now - start < .seconds(2))
            } else {
                Issue.record("Unexpected CommandError: \(error)")
            }
        }
    }

    @Test func terminatesProcessOnTaskCancellation() async throws {
        let runner = ProcessCommandRunner()
        let task = Task {
            try await runner.run(
                executable: URL(fileURLWithPath: "/bin/sleep"),
                arguments: ["10"],
                stdin: nil,
                workingDirectory: nil,
                environment: nil,
                timeout: .seconds(30)
            )
        }

        try await Task.sleep(for: .milliseconds(100))
        task.cancel()

        do {
            _ = try await task.value
            Issue.record("Expected CommandError.cancelled")
        } catch let error as CommandError {
            #expect(error == .cancelled)
        } catch is CancellationError {
            // Also acceptable if cancelled before launch
        }
    }

    @Test func executesInSpecifiedWorkingDirectory() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("note-cmd-cwd-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let runner = ProcessCommandRunner()
        let result = try await runner.run(
            executable: URL(fileURLWithPath: "/bin/pwd"),
            arguments: [],
            stdin: nil,
            workingDirectory: dir,
            environment: nil,
            timeout: .seconds(5)
        )

        let actualPath = URL(fileURLWithPath: result.stdout.trimmingCharacters(in: .whitespacesAndNewlines))
            .resolvingSymlinksInPath().path
        let expected = dir.resolvingSymlinksInPath().path
        #expect(result.exitCode == 0)
        #expect(actualPath == expected)
    }

    @Test func timeoutReturnsEvenWhenGrandchildKeepsStdoutOpen() async throws {
        let runner = ProcessCommandRunner()
        let start = ContinuousClock.now
        do {
            _ = try await runner.run(
                executable: URL(fileURLWithPath: "/bin/zsh"),
                arguments: ["-c", "(/bin/sleep 5) & echo started; /bin/sleep 5"],
                stdin: nil,
                workingDirectory: nil,
                environment: nil,
                timeout: .milliseconds(200)
            )
            Issue.record("Expected CommandError.timedOut")
        } catch let error as CommandError {
            if case .timedOut = error {
                #expect(ContinuousClock.now - start < .seconds(2))
            } else {
                Issue.record("Unexpected CommandError: \(error)")
            }
        }
    }

    @Test func largeStdinDoesNotCrashWithSIGPIPEWhenProcessExitsEarly() async throws {
        let runner = ProcessCommandRunner()
        let huge = Data(repeating: UInt8(ascii: "A"), count: 512_000)
        let result = try await runner.run(
            executable: URL(fileURLWithPath: "/usr/bin/true"),
            arguments: [],
            stdin: huge,
            workingDirectory: nil,
            environment: nil,
            timeout: .seconds(5)
        )
        #expect(result.exitCode == 0)
    }
}
