import Foundation

public struct ShellPathResolver: Sendable {
    private static let cacheLock = NSLock()
    nonisolated(unsafe) private static var cachedLoginPath: String?

    public static func resolvedEnvironment(base: [String: String] = ProcessInfo.processInfo.environment) -> [String: String] {
        var env = base
        let home = base["HOME"] ?? FileManager.default.homeDirectoryForCurrentUser.path
        let fallbackEntries = [
            "/opt/homebrew/bin",
            "/opt/homebrew/sbin",
            "/usr/local/bin",
            "\(home)/.local/bin",
            "\(home)/.cargo/bin",
            "\(home)/.opencode/bin",
            "\(home)/.bun/bin",
            "/usr/bin",
            "/bin",
            "/usr/sbin",
            "/sbin",
        ]

        var combined: [String] = []
        if let loginPath = loadLoginShellPath() {
            combined.append(contentsOf: loginPath.split(separator: ":").map(String.init))
        }
        if let currentPath = base["PATH"] {
            combined.append(contentsOf: currentPath.split(separator: ":").map(String.init))
        }
        combined.append(contentsOf: fallbackEntries)

        var seen: Set<String> = []
        let deduped = combined.filter { entry in
            guard !entry.isEmpty else { return false }
            return seen.insert(entry).inserted
        }
        env["PATH"] = deduped.joined(separator: ":")
        return env
    }

    public static func findExecutable(
        named name: String,
        overridePath: String? = nil,
        environment: [String: String] = resolvedEnvironment()
    ) -> URL? {
        let fm = FileManager.default
        if let overridePath, !overridePath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let expanded = (overridePath as NSString).expandingTildeInPath
            if fm.isExecutableFile(atPath: expanded) {
                return URL(fileURLWithPath: expanded)
            }
        }

        if name.contains("/") {
            let expanded = (name as NSString).expandingTildeInPath
            return fm.isExecutableFile(atPath: expanded) ? URL(fileURLWithPath: expanded) : nil
        }

        let pathValue = environment["PATH"] ?? ""
        for dir in pathValue.split(separator: ":") {
            let candidate = URL(fileURLWithPath: String(dir)).appendingPathComponent(name)
            if fm.isExecutableFile(atPath: candidate.path) {
                return candidate
            }
        }
        return nil
    }

    private static func loadLoginShellPath() -> String? {
        cacheLock.lock()
        if let cached = cachedLoginPath {
            cacheLock.unlock()
            return cached
        }
        cacheLock.unlock()

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-lc", "printf %s \"$PATH\""]
        let outPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = FileHandle.nullDevice

        do {
            try process.run()
        } catch {
            return nil
        }

        let deadline = Date().addingTimeInterval(2.0)
        while process.isRunning && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.02)
        }
        if process.isRunning {
            process.terminate()
            return nil
        }

        let data = outPipe.fileHandleForReading.readDataToEndOfFile()
        let path = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let path, !path.isEmpty {
            cacheLock.lock()
            cachedLoginPath = path
            cacheLock.unlock()
            return path
        }
        return nil
    }
}
