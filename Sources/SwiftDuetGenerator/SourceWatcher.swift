import Foundation
import PathWorks
#if canImport(CoreServices)
    import CoreServices
#elseif os(Linux) && canImport(Glibc)
    import Glibc
#endif

// MARK: - FileEvent

/// A change to a file or directory, as the file system reports it.
struct FileEvent: Equatable {
    /// The real path of what changed.
    let path: String
    /// Whether what changed is a directory.
    var isDirectory = false
    /// Whether what changed is a symbolic link.
    var isSymbolicLink = false
    /// Whether the item was created, removed or renamed, rather than only modified.
    var changesStructure = false
    /// Whether the file system lost track of the details, so everything must be looked at again.
    var needsRescan = false
}

// MARK: - SourceWatcher

/// Watches the generator's inputs, and calls a closure once a burst of changes to them has settled.
///
/// It watches the same files that ``Generator/generate(_:)`` reads: the Swift files given, and the Swift files under
/// the directories given, following symbolic links and skipping entries whose names start with `.`. A change is a Swift
/// file created, modified, removed or renamed, or a directory or symbolic link created, removed or renamed; changes to
/// other files, such as the ones the generator writes, are ignored.
///
/// On macOS it uses FSEvents, and on Linux inotify. Where they're unavailable, and on Windows until it has its own, it
/// compares the files' modification dates a few times a second.
///
/// ```swift
/// let watcher = SourceWatcher(inputs: ["Sources"]) {
///     regenerate()
/// }
/// watcher.start()
/// ```
@MainActor
package final class SourceWatcher {
    /// How the watcher learns about changes.
    package enum Method: Sendable {
        /// The platform's notifications: FSEvents on macOS, inotify on Linux, or polling where there are none.
        case automatic
        /// Comparing the files' modification dates every `interval`, in seconds.
        case polling(interval: TimeInterval)
    }

    private let inputs: [String]
    private let currentDirectory: URL
    private let settleDelay: TimeInterval
    private let method: Method
    private let onChange: @MainActor () -> Void

    /// The directories and files being watched, from the last time the inputs were collected.
    private var collection = SourceCollector.Collection()
    /// The call to `onChange` waiting for the changes to settle.
    private var pending: Task<Void, Never>?
    /// The task that polls for changes, when polling.
    private var polling: Task<Void, Never>?
    /// The modification dates of the Swift files and the directories seen by the last poll.
    private var snapshot: Snapshot?
    #if canImport(CoreServices)
        /// The FSEvents stream, when using FSEvents.
        private var stream: FileSystemEventStream?
    #elseif os(Linux) && canImport(Glibc)
        /// The inotify instance, when using inotify.
        private var stream: InotifyStream?
    #endif

    /// Creates a watcher. It does nothing until ``start()`` is called.
    ///
    /// - Parameters:
    ///   - inputs: The files and directories the generator reads.
    ///   - currentDirectory: The directory that relative inputs are relative to. The default is the process's current
    /// directory.
    ///   - settleDelay: How long to wait after the last change before calling `onChange`, in seconds, so that a burst
    /// of changes, such as an editor saving several files, calls it once. The default is 200 milliseconds.
    ///   - method: How to learn about changes. The default is ``Method/automatic``.
    ///   - onChange: The closure to call once the changes have settled.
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

    /// Looks at the inputs again, to watch the directories and files that appeared since the last time.
    ///
    /// Call it after regenerating, because a change may have added a directory or a symbolic link to follow.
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

    /// Stops watching. A change that is waiting to settle is dropped.
    package func stop() {
        pending?.cancel()
        pending = nil
        polling?.cancel()
        polling = nil
        #if canImport(CoreServices) || (os(Linux) && canImport(Glibc))
            stream = nil
        #endif
    }

    /// Whether the watcher is already listening to the file system.
    private var isWatching: Bool {
        #if canImport(CoreServices) || (os(Linux) && canImport(Glibc))
            stream != nil
        #else
            polling != nil
        #endif
    }

    /// Schedules `onChange` if any of `events` matters, unless the watcher has stopped: the events that the stream had
    /// already queued on the main queue can arrive after ``stop()``.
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

    /// Calls `onChange` once no other change has arrived for `settleDelay`.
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

    /// Starts comparing the inputs with what they were, every `interval`, in seconds.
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

    /// The nanoseconds of a time in seconds, for `Task.sleep(nanoseconds:)`: none for a negative time, and at most a
    /// day.
    private nonisolated static func nanoseconds(_ seconds: TimeInterval) -> UInt64 {
        .init(min(max(seconds, 0), 86400) * 1e9)
    }

    /// Compares the inputs with the last poll, and schedules `onChange` if they differ.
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

    /// The directories to give FSEvents: those watched, without the ones inside another, and the directories of the
    /// files given explicitly. FSEvents watches each one recursively.
    static func roots(of collection: SourceCollector.Collection) -> [String] {
        let candidates = Set(collection.directories + collection.explicitFiles.map(\.removingLastPathComponent))
        return candidates.filter { candidate in
            !candidates.contains { other in other != candidate && candidate.hasPrefix(other + "/") }
        }.sorted()
    }

    /// The directories to give inotify, which watches each one alone: every directory read, and the directories of the
    /// files given explicitly.
    static func watchedDirectories(of collection: SourceCollector.Collection) -> [String] {
        Set(collection.directories + collection.explicitFiles.map(\.removingLastPathComponent)).sorted()
    }

    /// Whether `event` may change what the generator reads.
    ///
    /// - Parameters:
    ///   - event: The change.
    ///   - directories: The real paths of the directories the generator reads.
    ///   - files: The real paths of the files given explicitly.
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

/// The modification dates and sizes of the Swift files and the list of directories, to compare between polls.
private struct Snapshot: Equatable {
    /// The modification date and size of each Swift file, by real path.
    let files: [String: [Double]]
    /// The real paths of the directories.
    let directories: [String]

    /// The state of the files and directories in `collection`.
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
    /// An FSEvents stream that reports the changes under some directories, on the main queue, until it's released.
    @MainActor
    final class FileSystemEventStream {
        private var stream: FSEventStreamRef?
        private let handler: @MainActor ([FileEvent]) -> Void

        /// Starts watching `roots`, each recursively, and calls `handler` with the changes.
        ///
        /// - Returns: `nil` if FSEvents can't watch them, or there are none.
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

        /// The change that FSEvents reports with `flags` for `path`.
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
    /// An inotify instance that reports the changes in some directories, each watched alone, on the main queue, until
    /// it's released.
    ///
    /// inotify names what changed only by the watch and the entry's name, so the stream keeps the path of each watch.
    /// It doesn't say whether an entry is a symbolic link either: the stream asks the file system for those created,
    /// and remembers those the collector followed, for when they're removed.
    @MainActor
    final class InotifyStream {
        /// The events that matter to the generator: entries created, modified, removed or renamed, and the watched
        /// directory itself removed or renamed.
        private static let mask = UInt32(
            IN_CREATE | IN_DELETE | IN_MODIFY | IN_ATTRIB | IN_CLOSE_WRITE | IN_MOVED_FROM | IN_MOVED_TO
                | IN_DELETE_SELF | IN_MOVE_SELF | IN_ONLYDIR | IN_EXCL_UNLINK
        )

        private let descriptor: Int32
        private let source: any DispatchSourceRead
        private let handler: @MainActor ([FileEvent]) -> Void
        /// The path of each watch's directory, by its descriptor.
        private var paths: [Int32: String] = [:]
        /// The paths of the symbolic links the collector followed.
        private var symbolicLinks: Set<String> = []

        /// Creates an inotify instance that watches nothing yet, and calls `handler` with the changes.
        ///
        /// - Returns: `nil` if inotify is unavailable.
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

        /// Watches exactly `directories`, adding the new ones and removing those no longer given.
        ///
        /// - Parameters:
        ///   - directories: The real paths of the directories to watch.
        ///   - symbolicLinks: The paths of the symbolic links the collector followed.
        /// - Returns: `false` if a directory that exists can't be watched, as when the user's watches run out.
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

        /// Reads the events waiting, and gives the handler those of the watched directories.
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

        /// The changes that inotify reports with `mask` for the entry `name` of the watch `watch`.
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
