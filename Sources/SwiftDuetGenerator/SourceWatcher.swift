import Foundation
import PathWorks
#if canImport(CoreServices)
    import CoreServices
#elseif os(Linux) && canImport(Glibc)
    import Glibc
#endif

// MARK: - FileEvent

/// Filesystem change notification reported by FSEvents, inotify, or polling.
struct FileEvent: Equatable {
    /// Canonical path of the affected item.
    let path: String
    /// Whether the affected item is a directory.
    var isDirectory = false
    /// Whether the affected item is a symbolic link.
    var isSymbolicLink = false
    /// Whether the item was created, deleted, or renamed (rather than only modified).
    var changesStructure = false
    /// Whether filesystem events may have been dropped, requiring a full rescan.
    var needsRescan = false
}

// MARK: - SourceWatcher

/// Watches generator inputs and invokes a callback once a burst of filesystem edits settles.
///
/// Monitors the same Swift files scanned by ``Generator/generate(_:)`` (explicit `.swift` inputs and `.swift` files
/// recursively beneath input directories, following symlinks and skipping dot-prefixed entries). Triggers on `.swift`
/// creations, modifications, deletions, or renames, and on directory or symlink structural changes, ignoring unrelated
/// files such as generated outputs.
///
/// Uses FSEvents on macOS and inotify on Linux, falling back to modification-time polling elsewhere or when OS watchers
/// are unavailable.
///
/// ```swift
/// let watcher = SourceWatcher(inputs: ["Sources"]) {
///     regenerate()
/// }
/// watcher.start()
/// ```
@MainActor
package final class SourceWatcher {
    /// Mechanism used to monitor filesystem changes.
    package enum Method: Sendable {
        /// Platform-native notifications (FSEvents on macOS, inotify on Linux) with automatic polling fallback.
        case automatic
        /// Periodic modification-date comparison every `interval` seconds.
        case polling(interval: TimeInterval)
    }

    private let inputs: [String]
    private let currentDirectory: URL
    private let settleDelay: TimeInterval
    private let method: Method
    private let onChange: @MainActor () -> Void

    /// Watched directories and files from the most recent input collection.
    private var collection = SourceCollector.Collection()
    /// Pending debounced `onChange` task.
    private var pending: Task<Void, Never>?
    /// Periodic polling task when polling is active.
    private var polling: Task<Void, Never>?
    /// File timestamps/sizes and directories captured on the last poll.
    private var snapshot: Snapshot?
    #if canImport(CoreServices)
        /// Active FSEvents stream.
        private var stream: FileSystemEventStream?
    #elseif os(Linux) && canImport(Glibc)
        /// Active inotify stream.
        private var stream: InotifyStream?
    #endif

    /// Creates a source watcher. Call ``start()`` to begin monitoring.
    ///
    /// - Parameters:
    ///   - inputs: Source files and directories monitored by the generator.
    ///   - currentDirectory: Working directory used to resolve relative inputs (defaults to current working directory).
    ///   - settleDelay: Debounce window in seconds after the last change before invoking `onChange` (defaults to 200
    /// ms).
    ///   - method: Monitoring backend (defaults to ``Method/automatic``).
    ///   - onChange: Callback invoked once changes settle.
    package init(
        inputs: [String],
        currentDirectory: URL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath),
        settleDelay: TimeInterval = 0.2,
        method: Method = .automatic,
        onChange: @escaping @MainActor () -> Void
    ) {
        self.inputs = inputs
        self.currentDirectory = currentDirectory
        self.settleDelay = settleDelay
        self.method = method
        self.onChange = onChange
    }

    /// Starts watching.
    package func start() {
        refresh()
        switch method {
        case .automatic:
            #if canImport(CoreServices) || (os(Linux) && canImport(Glibc))
                break
            #else
                startPolling(every: 0.5)
            #endif
        case let .polling(interval):
            startPolling(every: interval)
        }
    }

    /// Rescans inputs and updates watches for newly added directories or symlinks.
    ///
    /// Call after regeneration in case an edit introduced new directories or followed symlinks.
    package func refresh() {
        var diagnostics: [GeneratorDiagnostic] = []
        let collection = SourceCollector.collection(
            of: inputs,
            currentDirectory: currentDirectory,
            diagnostics: &diagnostics
        )
        let rootsChanged = Self.roots(of: collection) != Self.roots(of: self.collection) || !isWatching
        self.collection = collection
        #if canImport(CoreServices)
            if case .automatic = method, polling == nil, rootsChanged {
                stream = FileSystemEventStream(roots: Self.roots(of: collection)) { [weak self] events in
                    self?.handle(events)
                }
                if stream == nil {
                    // FSEvents can be unavailable, for example in the sandbox of a SwiftPM plugin.
                    startPolling(every: 0.5)
                }
            }
        #elseif os(Linux) && canImport(Glibc)
            _ = rootsChanged
            if case .automatic = method, polling == nil {
                if stream == nil {
                    stream = InotifyStream { [weak self] events in
                        self?.handle(events)
                    }
                }
                // inotify can be unavailable, or run out of watches (`fs.inotify.max_user_watches`).
                if stream?.watch(Self.watchedDirectories(of: collection), symbolicLinks: collection.symbolicLinks)
                    != true {
                    stream = nil
                    startPolling(every: 0.5)
                }
            }
        #else
            _ = rootsChanged
        #endif
    }

    /// Stops monitoring and discards any pending settled callback.
    package func stop() {
        pending?.cancel()
        pending = nil
        polling?.cancel()
        polling = nil
        #if canImport(CoreServices) || (os(Linux) && canImport(Glibc))
            stream = nil
        #endif
    }

    /// Whether filesystem monitoring is currently active.
    private var isWatching: Bool {
        #if canImport(CoreServices) || (os(Linux) && canImport(Glibc))
            stream != nil
        #else
            polling != nil
        #endif
    }

    /// Schedules `onChange` if any event in `events` is relevant and the watcher has not already stopped (stream
    /// callbacks queued on the main queue may still fire after ``stop()``).
    private func handle(_ events: [FileEvent]) {
        guard isWatching else {
            return
        }
        let files = Set(collection.explicitFiles)
        guard events.contains(where: { Self.isRelevant($0, directories: collection.directories, files: files) }) else {
            return
        }
        settle()
    }

    /// Invokes `onChange` after `settleDelay` elapses without further changes.
    private func settle() {
        pending?.cancel()
        let delay = settleDelay
        pending = Task { [weak self] in
            try? await Task.sleep(nanoseconds: Self.nanoseconds(delay))
            guard !Task.isCancelled, let self else {
                return
            }
            pending = nil
            onChange()
        }
    }

    /// Starts polling inputs every `interval` seconds.
    private func startPolling(every interval: TimeInterval) {
        snapshot = Snapshot(collection)
        polling = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: Self.nanoseconds(interval))
                guard !Task.isCancelled, let self else {
                    return
                }
                poll()
            }
        }
    }

    /// Converts `seconds` to nanoseconds for `Task.sleep(nanoseconds:)`, clamped to `[0, 86400]`.
    private nonisolated static func nanoseconds(_ seconds: TimeInterval) -> UInt64 {
        .init(min(max(seconds, 0), 86400) * 1e9)
    }

    /// Compares current inputs against the last poll snapshot and schedules `onChange` on difference.
    private func poll() {
        var diagnostics: [GeneratorDiagnostic] = []
        let current = Snapshot(SourceCollector.collection(
            of: inputs,
            currentDirectory: currentDirectory,
            diagnostics: &diagnostics
        ))
        if current != snapshot {
            snapshot = current
            settle()
        }
    }

    // MARK: Rules

    /// Returns deduplicated top-level root directories for FSEvents recursive watching (collapsing subdirectories
    /// covered by an ancestor root, and including parent directories of explicit input files).
    static func roots(of collection: SourceCollector.Collection) -> [String] {
        let candidates = Set(collection.directories + collection.explicitFiles.map(\.removingLastPathComponent))
        return candidates.filter { candidate in
            !candidates.contains { other in other != candidate && candidate.hasPrefix(other + "/") }
        }.sorted()
    }

    /// Returns all directories that inotify must watch non-recursively (traversed directories plus parents of explicit
    /// files).
    static func watchedDirectories(of collection: SourceCollector.Collection) -> [String] {
        Set(collection.directories + collection.explicitFiles.map(\.removingLastPathComponent)).sorted()
    }

    /// Returns whether `event` affects files watched by the generator.
    ///
    /// - Parameters:
    ///   - event: Filesystem event.
    ///   - directories: Canonical paths of watched directories.
    ///   - files: Canonical paths of explicit input files.
    static func isRelevant(_ event: FileEvent, directories: [String], files: Set<String>) -> Bool {
        if files.contains(event.path) {
            return true
        }
        let isSwift = event.path.lastPathComponent?.separateExtension.ext == "swift"
        let matters = event.needsRescan || isSwift
            || ((event.isDirectory || event.isSymbolicLink) && event.changesStructure)
        guard matters else {
            return false
        }
        return directories.contains { directory in
            guard event.path == directory || event.path.hasPrefix(directory + "/") else {
                return false
            }
            let inside = event.path.dropFirst(directory.count).split(separator: "/")
            return !inside.contains { $0.hasPrefix(".") }
        }
    }
}

// MARK: - Snapshot

/// Modification timestamps, file sizes, and directory list used to detect changes between polls.
private struct Snapshot: Equatable {
    /// Modification timestamp and file size keyed by canonical file path.
    let files: [String: [Double]]
    /// Canonical directory paths.
    let directories: [String]

    /// Captures a snapshot of the files and directories in `collection`.
    init(_ collection: SourceCollector.Collection) {
        var files: [String: [Double]] = [:]
        for url in collection.files {
            let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
            let date = (attributes?[.modificationDate] as? Date)?.timeIntervalSinceReferenceDate ?? 0
            let size = (attributes?[.size] as? NSNumber)?.doubleValue ?? 0
            files[url.path] = [date, size]
        }
        self.files = files
        directories = collection.directories
    }
}

// MARK: - FileSystemEventStream

#if canImport(CoreServices)
    /// Active FSEvents stream reporting changes beneath `roots` on the main queue until deallocated.
    @MainActor
    final class FileSystemEventStream {
        private var stream: FSEventStreamRef?
        private let handler: @MainActor ([FileEvent]) -> Void

        /// Starts recursive FSEvents monitoring on `roots`, forwarding events to `handler`.
        ///
        /// - Returns: `nil` if `roots` is empty or FSEvents cannot start.
        init?(roots: [String], handler: @escaping @MainActor ([FileEvent]) -> Void) {
            self.handler = handler
            guard !roots.isEmpty else {
                return nil
            }
            var context = FSEventStreamContext(
                version: 0,
                info: Unmanaged.passUnretained(self).toOpaque(),
                retain: nil,
                release: nil,
                copyDescription: nil
            )
            let callback: FSEventStreamCallback = { _, info, count, paths, flags, _ in
                guard let info else {
                    return
                }
                let list = unsafeBitCast(paths, to: NSArray.self)
                var events: [FileEvent] = []
                for index in 0 ..< count {
                    guard let path = list[index] as? String else {
                        continue
                    }
                    events.append(FileSystemEventStream.event(path: path, flags: flags[index]))
                }
                MainActor.assumeIsolated {
                    Unmanaged<FileSystemEventStream>.fromOpaque(info).takeUnretainedValue().handler(events)
                }
            }
            let options = FSEventStreamCreateFlags(
                kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes |
                    kFSEventStreamCreateFlagNoDefer
            )
            // swiftformat:disable:next acronyms
            let sinceNow = FSEventStreamEventId(kFSEventStreamEventIdSinceNow)
            guard let stream = FSEventStreamCreate(
                nil,
                callback,
                &context,
                roots as CFArray,
                sinceNow,
                0.05,
                options
            ) else {
                return nil
            }
            FSEventStreamSetDispatchQueue(stream, DispatchQueue.main)
            guard FSEventStreamStart(stream) else {
                FSEventStreamInvalidate(stream)
                FSEventStreamRelease(stream)
                return nil
            }
            self.stream = stream
        }

        /// Stops the stream.
        isolated deinit {
            if let stream {
                FSEventStreamStop(stream)
                FSEventStreamInvalidate(stream)
                FSEventStreamRelease(stream)
            }
        }

        /// Converts FSEvents `flags` for `path` into a `FileEvent`.
        nonisolated static func event(path: String, flags: FSEventStreamEventFlags) -> FileEvent {
            /// Whether `flags` has `flag`.
            func has(_ flag: Int) -> Bool {
                flags & FSEventStreamEventFlags(flag) != 0
            }
            return .init(
                path: path,
                isDirectory: has(kFSEventStreamEventFlagItemIsDir),
                isSymbolicLink: has(kFSEventStreamEventFlagItemIsSymlink),
                changesStructure: has(kFSEventStreamEventFlagItemCreated) || has(kFSEventStreamEventFlagItemRemoved)
                    || has(kFSEventStreamEventFlagItemRenamed),
                needsRescan: has(kFSEventStreamEventFlagMustScanSubDirs) || has(kFSEventStreamEventFlagRootChanged)
                    || has(kFSEventStreamEventFlagUserDropped) || has(kFSEventStreamEventFlagKernelDropped)
            )
        }
    }
#endif

// MARK: - InotifyStream

#if os(Linux) && canImport(Glibc)
    /// Active inotify instance reporting non-recursive directory changes on the main queue until deallocated.
    ///
    /// Because inotify identifies events only by watch descriptor and entry name, each watch descriptor maps to its
    /// directory path, newly created symlinks are queried via `lstat`, and followed symlinks collected earlier are
    /// tracked so deletions remain identifiable.
    @MainActor
    final class InotifyStream {
        /// Event mask covering creations, modifications, deletions, renames, and watched directory removal/moves.
        private static let mask = UInt32(
            IN_CREATE | IN_DELETE | IN_MODIFY | IN_ATTRIB | IN_CLOSE_WRITE | IN_MOVED_FROM | IN_MOVED_TO
                | IN_DELETE_SELF | IN_MOVE_SELF | IN_ONLYDIR | IN_EXCL_UNLINK
        )

        private let descriptor: Int32
        private let source: any DispatchSourceRead
        private let handler: @MainActor ([FileEvent]) -> Void
        /// Directory path mapped by watch descriptor.
        private var paths: [Int32: String] = [:]
        /// Paths of symlinks followed during collection.
        private var symbolicLinks: Set<String> = []

        /// Creates an idle inotify instance forwarding events to `handler`.
        ///
        /// - Returns: `nil` if inotify cannot be initialised.
        init?(handler: @escaping @MainActor ([FileEvent]) -> Void) {
            let descriptor = inotify_init1(Int32(IN_NONBLOCK | IN_CLOEXEC))
            guard descriptor >= 0 else {
                return nil
            }
            self.descriptor = descriptor
            self.handler = handler
            source = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: .main)
            source.setCancelHandler {
                close(descriptor)
            }
            source.setEventHandler { [weak self] in
                MainActor.assumeIsolated {
                    self?.read()
                }
            }
            source.resume()
        }

        /// Stops watching, and closes the instance.
        isolated deinit {
            source.cancel()
        }

        /// Syncs watches to `directories`, adding new entries and removing stale watches.
        ///
        /// - Parameters:
        ///   - directories: Canonical directory paths to monitor.
        ///   - symbolicLinks: Followed symlink paths recorded during collection.
        /// - Returns: `false` if watching an existing directory fails (e.g. due to watch limits).
        func watch(_ directories: [String], symbolicLinks: [String]) -> Bool {
            self.symbolicLinks = Set(symbolicLinks)
            var watched: [Int32: String] = [:]
            for directory in directories {
                // Adding a directory already watched gives its watch back, even when it was renamed.
                let watch = inotify_add_watch(descriptor, directory, Self.mask)
                guard watch >= 0 else {
                    // A directory removed since it was collected is no loss: its removal is an event of its parent's.
                    if errno == ENOENT || errno == ENOTDIR {
                        continue
                    }
                    return false
                }
                watched[watch] = directory
            }
            for watch in paths.keys where watched[watch] == nil {
                inotify_rm_watch(descriptor, watch)
            }
            paths = watched
            return true
        }

        /// Reads pending inotify events and dispatches converted `FileEvent` values to `handler`.
        private func read() {
            var events: [FileEvent] = []
            // A buffer aligned for `inotify_event`, which holds at least one event with the longest name.
            let capacity = 64 * 1024
            let buffer = UnsafeMutableRawBufferPointer.allocate(
                byteCount: capacity,
                alignment: MemoryLayout<inotify_event>.alignment
            )
            defer { buffer.deallocate() }
            while true {
                let count = Glibc.read(descriptor, buffer.baseAddress, capacity)
                guard count > 0 else {
                    break
                }
                var offset = 0
                while offset + MemoryLayout<inotify_event>.size <= count {
                    let header = buffer.load(fromByteOffset: offset, as: inotify_event.self)
                    let nameStart = offset + MemoryLayout<inotify_event>.size
                    let name = header.len == 0 ? "" : String(
                        cString: buffer.baseAddress!
                            .advanced(by: nameStart).assumingMemoryBound(to: CChar.self)
                    )
                    events += self.events(watch: header.wd, mask: header.mask, name: name)
                    offset = nameStart + Int(header.len)
                }
            }
            if !events.isEmpty {
                handler(events)
            }
        }

        /// Translates an inotify event for `name` under `watch` with `mask` into `FileEvent` values.
        private func events(watch: Int32, mask: UInt32, name: String) -> [FileEvent] {
            /// Whether `mask` has `flag`.
            func has(_ flag: Int32) -> Bool {
                mask & UInt32(flag) != 0
            }
            if has(IN_Q_OVERFLOW) {
                // Events were lost, so every directory must be looked at again.
                return paths.values.map { FileEvent(path: $0, isDirectory: true, needsRescan: true) }
            }
            if has(IN_IGNORED) {
                // The watch is gone, because its directory was removed or the stream stopped watching it.
                paths[watch] = nil
                return []
            }
            guard let directory = paths[watch] else {
                return []
            }
            if name.isEmpty {
                // The watched directory itself.
                guard has(IN_DELETE_SELF) || has(IN_MOVE_SELF) else {
                    return []
                }
                return [FileEvent(path: directory, isDirectory: true, needsRescan: true)]
            }
            let path = directory.appendingPathComponent(name)
            let changesStructure = has(IN_CREATE) || has(IN_DELETE) || has(IN_MOVED_FROM) || has(IN_MOVED_TO)
            var status = stat()
            let isSymbolicLink = symbolicLinks.contains(path)
                || (lstat(path, &status) == 0 && status.st_mode & S_IFMT == S_IFLNK)
            return [FileEvent(
                path: path,
                isDirectory: has(IN_ISDIR),
                isSymbolicLink: isSymbolicLink,
                changesStructure: changesStructure
            )]
        }
    }
#endif
