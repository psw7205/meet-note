import CoreServices
import Foundation

public final class FolderWatcher: @unchecked Sendable {
    private let directory: URL
    private let debounce: Duration
    private let onChange: @Sendable () -> Void
    private let queue = DispatchQueue(label: "com.note.folder-watcher")
    private let lock = NSLock()
    private var stream: FSEventStreamRef?
    private var pendingWorkItem: DispatchWorkItem?

    public init(directory: URL, debounce: Duration = .milliseconds(250), onChange: @escaping @Sendable () -> Void) {
        self.directory = directory
        self.debounce = debounce
        self.onChange = onChange
    }

    deinit {
        stop()
    }

    public func start() throws {
        stop()

        let fm = FileManager.default
        if !fm.fileExists(atPath: directory.path) {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        }

        let resolvedPath = directory.resolvingSymlinksInPath().standardizedFileURL.path
        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil,
            release: nil,
            copyDescription: nil
        )

        let callback: FSEventStreamCallback = { _, info, _, _, _, _ in
            guard let info else { return }
            let watcher = Unmanaged<FolderWatcher>.fromOpaque(info).takeUnretainedValue()
            watcher.scheduleCallback()
        }

        let flags = FSEventStreamCreateFlags(
            kFSEventStreamCreateFlagUseCFTypes
                | kFSEventStreamCreateFlagFileEvents
                | kFSEventStreamCreateFlagNoDefer
        )

        guard let createdStream = FSEventStreamCreate(
            kCFAllocatorDefault,
            callback,
            &context,
            [resolvedPath] as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            0.05,
            flags
        ) else {
            throw NoteStoreError.directoryUnavailable("Cannot watch directory: \(resolvedPath)")
        }

        FSEventStreamSetDispatchQueue(createdStream, queue)
        guard FSEventStreamStart(createdStream) else {
            FSEventStreamInvalidate(createdStream)
            FSEventStreamRelease(createdStream)
            throw NoteStoreError.directoryUnavailable("Failed to start FSEvents for: \(resolvedPath)")
        }

        lock.lock()
        stream = createdStream
        lock.unlock()
    }

    public func stop() {
        lock.lock()
        let activeStream = stream
        let work = pendingWorkItem
        stream = nil
        pendingWorkItem = nil
        lock.unlock()

        work?.cancel()
        if let activeStream {
            FSEventStreamStop(activeStream)
            FSEventStreamInvalidate(activeStream)
            FSEventStreamRelease(activeStream)
        }
    }

    private func scheduleCallback() {
        let comps = debounce.components
        let delaySeconds = Double(comps.seconds) + Double(comps.attoseconds) / 1e18
        let callback = onChange

        lock.lock()
        pendingWorkItem?.cancel()
        let item = DispatchWorkItem {
            callback()
        }
        pendingWorkItem = item
        lock.unlock()

        queue.asyncAfter(deadline: .now() + max(0.01, delaySeconds), execute: item)
    }
}
