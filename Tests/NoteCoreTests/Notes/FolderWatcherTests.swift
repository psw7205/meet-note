import Foundation
import NoteCore
import Testing

struct FolderWatcherTests {
    @Test func folderWatcherDebouncesExternalFileCreation() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("note-watcher-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let counter = LockedCounter()
        let watcher = FolderWatcher(directory: dir, debounce: .milliseconds(50)) {
            counter.increment()
        }
        try await watcher.start()
        defer { watcher.stop() }

        try "# First".write(to: dir.appendingPathComponent("a.md"), atomically: true, encoding: .utf8)
        try "# Second".write(to: dir.appendingPathComponent("b.md"), atomically: true, encoding: .utf8)

        try await Task.sleep(for: .milliseconds(250))

        #expect(counter.value >= 1)
        #expect(counter.value <= 2)
    }

    @Test func folderWatcherDetectsInPlaceFileModification() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("note-watcher-inplace-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let noteURL = dir.appendingPathComponent("existing.md")
        try "# Existing\n".write(to: noteURL, atomically: true, encoding: .utf8)

        let counter = LockedCounter()
        let watcher = FolderWatcher(directory: dir, debounce: .milliseconds(50)) {
            counter.increment()
        }
        try await watcher.start()
        defer { watcher.stop() }

        try await Task.sleep(for: .milliseconds(100))
        let before = counter.value

        // In-place append (non-atomic write, as used by many editors/shells).
        let handle = try FileHandle(forWritingTo: noteURL)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("외부 에디터 수정 내용\n".utf8))
        try handle.close()

        try await Task.sleep(for: .milliseconds(450))
        #expect(counter.value > before)
    }
}

private final class LockedCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    var value: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }

    func increment() {
        lock.lock()
        count += 1
        lock.unlock()
    }
}
