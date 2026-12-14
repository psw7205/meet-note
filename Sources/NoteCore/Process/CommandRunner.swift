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

public final class ProcessCommandRunner: CommandRunner {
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

        let execution = CommandExecution(process: process)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                execution.start(stdin: stdin, timeout: timeout, continuation: continuation)
            }
        } onCancel: {
            execution.cancel()
        }
    }
}

// All mutable state and pipe callbacks are confined to queue. A child can exit
// before its descendants release the pipes, so EOF and exit are separate events.
private final class CommandExecution: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.note.command")
    private let process: Process
    private var continuation: CheckedContinuation<CommandResult, Error>?
    private var cancelled = false
    private var timer: DispatchWorkItem?
    private var readers: [Int32: DispatchSourceRead] = [:]
    private var writer: DispatchSourceWrite?
    private var written = 0
    private var stdout = Data()
    private var stderr = Data()
    private var exitCode: Int32?

    init(process: Process) {
        self.process = process
    }

    func start(stdin: Data?, timeout: Duration?, continuation: CheckedContinuation<CommandResult, Error>) {
        queue.async { [self] in
            guard !cancelled else {
                continuation.resume(throwing: CommandError.cancelled)
                return
            }
            self.continuation = continuation
            let out = Pipe()
            let err = Pipe()
            let input = stdin.map { _ in Pipe() }
            process.standardOutput = out
            process.standardError = err
            process.standardInput = input ?? FileHandle.nullDevice
            process.terminationHandler = { [weak self] child in
                self?.didExit(child.terminationStatus)
            }
            do {
                try process.run()
            } catch {
                finish(.failure(CommandError.launchFailed(error.localizedDescription)))
                return
            }

            drain(out.fileHandleForReading, into: \.stdout)
            drain(err.fileHandleForReading, into: \.stderr)
            if let stdin, let input { write(stdin, to: input.fileHandleForWriting) }
            if let timeout {
                let parts = timeout.components
                let delay = Double(parts.seconds) + Double(parts.attoseconds) / 1e18
                let item = DispatchWorkItem { [weak self] in
                    self?.abort(.timedOut(seconds: max(1, Int(ceil(delay)))))
                }
                timer = item
                queue.asyncAfter(deadline: .now() + max(0, delay), execute: item)
            }
        }
    }

    func cancel() {
        queue.async { [self] in
            cancelled = true
            abort(.cancelled)
        }
    }

    private func didExit(_ status: Int32) {
        queue.async { [self] in
            exitCode = status
            completeIfReady()
        }
    }

    private func drain(_ handle: FileHandle, into output: ReferenceWritableKeyPath<CommandExecution, Data>) {
        let fd = handle.fileDescriptor
        _ = fcntl(fd, F_SETFL, O_NONBLOCK)
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        readers[fd] = source
        source.setCancelHandler { try? handle.close() }
        source.setEventHandler { [weak self] in
            guard let self else { return }
            var buffer = [UInt8](repeating: 0, count: 65536)
            let count = Darwin.read(fd, &buffer, buffer.count)
            if count > 0 {
                self[keyPath: output].append(contentsOf: buffer.prefix(count))
            } else if count == 0 {
                self.readers.removeValue(forKey: fd)?.cancel()
                self.completeIfReady()
            } else if errno != EAGAIN && errno != EINTR {
                self.abort(.launchFailed(String(cString: strerror(errno))))
            }
        }
        source.resume()
    }

    private func write(_ data: Data, to handle: FileHandle) {
        guard !data.isEmpty else {
            try? handle.close()
            return
        }
        let fd = handle.fileDescriptor
        _ = fcntl(fd, F_SETNOSIGPIPE, 1)
        _ = fcntl(fd, F_SETFL, O_NONBLOCK)
        let source = DispatchSource.makeWriteSource(fileDescriptor: fd, queue: queue)
        writer = source
        source.setCancelHandler { try? handle.close() }
        source.setEventHandler { [weak self] in
            guard let self else { return }
            let count = data.withUnsafeBytes { bytes in
                Darwin.write(fd, bytes.baseAddress?.advanced(by: self.written), bytes.count - self.written)
            }
            if count < 0 && (errno == EAGAIN || errno == EINTR) { return }
            if count > 0 { self.written += count }
            if count <= 0 || self.written == data.count {
                self.writer?.cancel()
                self.writer = nil
            }
        }
        source.resume()
    }

    private func completeIfReady() {
        guard let exitCode, readers.isEmpty else { return }
        finish(.success(CommandResult(
            exitCode: exitCode, stdout: String(decoding: stdout, as: UTF8.self),
            stderr: String(decoding: stderr, as: UTF8.self)
        )))
    }

    private func abort(_ error: CommandError) {
        guard continuation != nil else { return }
        if process.isRunning {
            let pid = process.processIdentifier
            process.terminate()
            queue.asyncAfter(deadline: .now() + 0.2) { [process] in
                if process.isRunning && pid > 0 { kill(pid, SIGKILL) }
            }
        }
        finish(.failure(error))
    }

    private func finish(_ result: Result<CommandResult, Error>) {
        timer?.cancel()
        timer = nil
        for reader in readers.values { reader.cancel() }
        readers.removeAll()
        writer?.cancel()
        writer = nil
        continuation?.resume(with: result)
        continuation = nil
    }
}
