import Darwin
import Foundation

public struct CommandResult: Equatable, Sendable {
    public let exitCode: Int32
    public let stdout: String
    public let stderr: String

    public init(exitCode: Int32, stdout: String, stderr: String) {
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
    }
}

public enum CommandError: Error, Equatable, Sendable {
    case executableNotFound(String)
    case timedOut(seconds: Int)
    case cancelled
    case launchFailed(String)
}

public protocol CommandRunner: Sendable {
    func run(
        executable: URL,
        arguments: [String],
        stdin: Data?,
        workingDirectory: URL?,
        environment: [String: String]?,
        timeout: Duration?
    ) async throws -> CommandResult
}

public final class ProcessCommandRunner: CommandRunner, @unchecked Sendable {
    public init() {}

    public func run(
        executable: URL,
        arguments: [String],
        stdin: Data? = nil,
        workingDirectory: URL? = nil,
        environment: [String: String]? = nil,
        timeout: Duration? = nil
    ) async throws -> CommandResult {
        guard FileManager.default.isExecutableFile(atPath: executable.path) else {
            throw CommandError.executableNotFound(executable.path)
        }
        if Task.isCancelled {
            throw CommandError.cancelled
        }

        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        if let workingDirectory {
            process.currentDirectoryURL = workingDirectory
        }
        if let environment {
            process.environment = environment
        }

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        let stdinPipe: Pipe?
        if stdin != nil {
            let pipe = Pipe()
            process.standardInput = pipe
            stdinPipe = pipe
        } else {
            process.standardInput = FileHandle.nullDevice
            stdinPipe = nil
        }

        let state = TerminationState()

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let ioGroup = DispatchGroup()
                let dataBox = OutputDataBox()

                let resumeOnce: @Sendable (Result<CommandResult, Error>) -> Void = { result in
                    guard state.tryClaimResume() else { return }
                    continuation.resume(with: result)
                }

                process.terminationHandler = { terminated in
                    if let reason = state.markFinishedAndGetReason() {
                        switch reason {
                        case .cancelled:
                            resumeOnce(.failure(CommandError.cancelled))
                        case .timedOut(let seconds):
                            resumeOnce(.failure(CommandError.timedOut(seconds: seconds)))
                        }
                        return
                    }

                    ioGroup.notify(queue: DispatchQueue.global(qos: .userInitiated)) {
                        if let reason = state.currentReason() {
                            switch reason {
                            case .cancelled:
                                resumeOnce(.failure(CommandError.cancelled))
                            case .timedOut(let seconds):
                                resumeOnce(.failure(CommandError.timedOut(seconds: seconds)))
                            }
                            return
                        }

                        let (outData, errData) = dataBox.snapshot()
                        let result = CommandResult(
                            exitCode: terminated.terminationStatus,
                            stdout: String(decoding: outData, as: UTF8.self),
                            stderr: String(decoding: errData, as: UTF8.self)
                        )
                        resumeOnce(.success(result))
                    }
                }

                state.setAbortCallback { reason in
                    Self.forceTerminate(process)
                    // Resume promptly even if a grandchild process inherited stdout/stderr and keeps pipes open.
                    DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 0.25) {
                        switch reason {
                        case .cancelled:
                            resumeOnce(.failure(CommandError.cancelled))
                        case .timedOut(let seconds):
                            resumeOnce(.failure(CommandError.timedOut(seconds: seconds)))
                        }
                    }
                }

                do {
                    try process.run()
                } catch {
                    _ = state.markFinishedAndGetReason()
                    resumeOnce(.failure(CommandError.launchFailed(error.localizedDescription)))
                    return
                }

                // Re-check cancellation in case onCancel raced between Task.isCancelled and process.run().
                if let reason = state.currentReason() {
                    Self.forceTerminate(process)
                    switch reason {
                    case .cancelled:
                        resumeOnce(.failure(CommandError.cancelled))
                    case .timedOut(let seconds):
                        resumeOnce(.failure(CommandError.timedOut(seconds: seconds)))
                    }
                    return
                }

                // Drain stdout and stderr concurrently so large outputs never deadlock on the 64KB pipe buffer.
                ioGroup.enter()
                DispatchQueue.global(qos: .userInitiated).async {
                    let data = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
                    dataBox.setStdout(data)
                    ioGroup.leave()
                }

                ioGroup.enter()
                DispatchQueue.global(qos: .userInitiated).async {
                    let data = stderrPipe.fileHandleForReading.readDataToEndOfFile()
                    dataBox.setStderr(data)
                    ioGroup.leave()
                }

                if let stdin, let stdinPipe {
                    DispatchQueue.global(qos: .userInitiated).async {
                        let writer = stdinPipe.fileHandleForWriting
                        // Suppress SIGPIPE if the child exits early before reading all stdin.
                        _ = fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1)
                        try? writer.write(contentsOf: stdin)
                        try? writer.close()
                    }
                }

                if let timeout {
                    let comps = timeout.components
                    let seconds = max(1, Int(ceil(Double(comps.seconds) + Double(comps.attoseconds) / 1e18)))
                    let delay = Double(comps.seconds) + Double(comps.attoseconds) / 1e18
                    let timer = DispatchWorkItem {
                        state.triggerAbort(.timedOut(seconds))
                    }
                    state.setTimer(timer)
                    DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + max(0.01, delay), execute: timer)
                }
            }
        } onCancel: {
            state.triggerAbort(.cancelled)
        }
    }

    private static func forceTerminate(_ process: Process) {
        guard process.isRunning else { return }
        let pid = process.processIdentifier
        process.terminate()
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.2) {
            if process.isRunning && pid > 0 {
                kill(pid, SIGKILL)
            }
        }
    }
}

private final class OutputDataBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stdout = Data()
    private var stderr = Data()

    func setStdout(_ data: Data) {
        lock.lock()
        stdout = data
        lock.unlock()
    }

    func setStderr(_ data: Data) {
        lock.lock()
        stderr = data
        lock.unlock()
    }

    func snapshot() -> (Data, Data) {
        lock.lock()
        defer { lock.unlock() }
        return (stdout, stderr)
    }
}

private final class TerminationState: @unchecked Sendable {
    enum StopReason: Sendable {
        case cancelled
        case timedOut(Int)
    }

    private let lock = NSLock()
    private var finished = false
    private var resumed = false
    private var reason: StopReason?
    private var timer: DispatchWorkItem?
    private var abortCallback: (@Sendable (StopReason) -> Void)?

    func setAbortCallback(_ callback: @escaping @Sendable (StopReason) -> Void) {
        lock.lock()
        abortCallback = callback
        let existingReason = reason
        let alreadyFinished = finished
        lock.unlock()

        if let existingReason, !alreadyFinished {
            callback(existingReason)
        }
    }

    func setTimer(_ item: DispatchWorkItem) {
        lock.lock()
        if finished || reason != nil {
            item.cancel()
        } else {
            timer = item
        }
        lock.unlock()
    }

    func triggerAbort(_ newReason: StopReason) {
        lock.lock()
        guard !finished, reason == nil else {
            lock.unlock()
            return
        }
        reason = newReason
        timer?.cancel()
        timer = nil
        let callback = abortCallback
        lock.unlock()

        callback?(newReason)
    }

    func currentReason() -> StopReason? {
        lock.lock()
        defer { lock.unlock() }
        return reason
    }

    func tryClaimResume() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !resumed else { return false }
        resumed = true
        timer?.cancel()
        timer = nil
        return true
    }

    func markFinishedAndGetReason() -> StopReason? {
        lock.lock()
        defer { lock.unlock() }
        finished = true
        timer?.cancel()
        timer = nil
        return reason
    }
}
