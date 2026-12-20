import Foundation
import MIMETypes

// MARK: - LocalPage

/// A bundled frontend served from the directory containing its index file, supporting range requests.
///
/// Serves the entire directory containing `index` (including subdirectories) so relative script, stylesheet, and asset
/// paths resolve cleanly. Requests outside that directory fail with `403 Forbidden`. The window starts at `index` (such
/// as `/index.html`) with ``startQueryItems`` available via `location.search`. Request query strings do not affect file
/// resolution (`app.js?v=2` resolves to `app.js`).
///
/// The most recently accessed file handle is kept open to speed up subsequent sequential or range reads (such as media
/// playback).
///
/// ```swift
/// override var page: any Page {
///     LocalPage(index: Bundle.module.url(forResource: "index", withExtension: "html", subdirectory: "Web")!)
/// }
///
/// LocalPage(index: settingsIndex, queryItems: [URLQueryItem(name: "tab", value: "general")])
/// ```
///
/// Pass `overrides` to intercept requests in code, whether or not a matching file exists on disk. It is called before
/// serving from the directory, and returning `nil` falls through to the files:
///
/// ```swift
/// LocalPage(index: index) { request in
///     guard request.path == "/receipt.json" else {
///         return nil
///     }
///     return try await PageResponse(machine.receipt(), fileExtension: "json")
/// }
/// ```
///
/// Responses from `overrides` follow the rules of ``Page/response(to:)`` (for example, returning a partial response
/// when ``PageRequest/range`` is set). Because closures cannot be compared, pages that differ only in `overrides` are
/// equal, so ``Window/updatePage()`` keeps the page that is already loaded.
///
/// Passing a non-file URL for `index` is a programming error and leaves the window blank in release builds.
public struct LocalPage: Page {
    /// Maximum byte size returned per range response; media players request subsequent chunks on demand.
    static let partLimit = 1 << 20

    /// File URL of the index document, such as `index.html`.
    public let index: URL
    /// Initial query items appended when opening the window, such as `tab=general` in `/index.html?tab=general`.
    public let startQueryItems: [URLQueryItem]
    /// Optional handler invoked before serving files from disk; returns `nil` to fall through to the directory.
    let overrides: @Sendable (PageRequest) async throws -> PageResponse?
    /// Sandboxed root directory containing the index file.
    let directory: LocalDirectory
    /// Most recently read file, kept open for subsequent range requests.
    let lastFile = LastFile()

    /// Creates a page serving the directory that contains `index`.
    ///
    /// - Parameters:
    ///   - index: File URL of the index document, such as `index.html`.
    ///   - queryItems: Unencoded initial query items appended when the window opens. Defaults to empty.
    ///   - overrides: Handler invoked before serving files from disk; return `nil` to fall through to the directory.
    ///     Defaults to answering no requests.
    public init(
        index: URL,
        queryItems: [URLQueryItem] = [],
        overrides: @escaping @Sendable (PageRequest) async throws -> PageResponse? = { _ in nil }
    ) {
        self.index = index
        startQueryItems = queryItems
        self.overrides = overrides
        directory = LocalDirectory(root: index.deletingLastPathComponent())
    }

    /// Initial path of the index file (such as `/index.html`).
    public var startPath: String {
        "/" + index.lastPathComponent
    }

    /// Returns whether two local pages share the same index file and initial query items.
    ///
    /// `overrides` is ignored because closures cannot be compared.
    ///
    /// - Parameters:
    ///   - lhs: A page to compare.
    ///   - rhs: Another page to compare.
    /// - Returns: `true` if the index file and query items match.
    public static func == (lhs: LocalPage, rhs: LocalPage) -> Bool {
        lhs.index == rhs.index && lhs.startQueryItems == rhs.startQueryItems
    }

    /// Hashes the index URL and initial query items into `hasher`.
    ///
    /// - Parameter hasher: The hasher to update.
    public func hash(into hasher: inout Hasher) {
        hasher.combine(index)
        hasher.combine(startQueryItems)
    }

    /// Returns the response from `overrides` if it handles `request`, or else serves the requested file (or byte
    /// range) off the main actor.
    ///
    /// - Parameter request: Incoming request at SwiftDuet's origin.
    /// - Returns: The override response, matching file response, requested byte slice, or ``PageResponse/notFound``.
    public func response(to request: PageRequest) async throws -> PageResponse {
        if let answer = try await overrides(request) {
            return answer
        }
        return await lastFile.response(to: request, in: directory)
    }
}

// MARK: - LastFile

/// Caches the most recently accessed file handle for ``LocalPage`` so follow-up range requests (such as media seeking)
/// avoid reopening the file. Closed when switching files, on read errors, or when the page is deallocated.
///
/// If a file is atomically replaced while open, reads continue from the unlinked open descriptor until another file is
/// requested.
actor LastFile {
    /// Error raised when a cached open file shrinks or changes mid-read.
    private struct FileChanged: Error {
    }

    /// URL of the currently open file.
    private var url: URL?
    /// Active open file handle.
    private var handle: FileHandle?
    /// Open count recorded for test assertions.
    private(set) var openings = 0

    deinit {
        try? handle?.close()
    }

    /// Responds to a request inside `directory` with the whole file or a byte range capped at ``LocalPage/partLimit``.
    ///
    /// Reads only the requested slice (or nothing for `HEAD` requests) and returns `notFound` if the file cannot be
    /// read.
    func response(to request: PageRequest, in directory: LocalDirectory) -> PageResponse {
        let file: URL
        switch directory.resolve(percentEncodedPath: request.url.encodedPath) {
        case let .file(found):
            file = found
        case .notFound:
            return .notFound
        case .forbidden:
            return .init(status: 403)
        }
        let type = MIMEType.forExtension(file.pathExtension)
        do {
            let handle = try open(file)
            let length = try Int(handle.seekToEnd())
            guard let range = request.range else {
                let body = request.method == .head ? Data() : try read(0 ..< length, from: handle)
                return .init(body, mimeType: type)
            }
            guard let bytes = range.bytes(in: length) else {
                return .rangeNotSatisfiable(length: length)
            }
            let part = bytes.prefix(LocalPage.partLimit)
            return try .part(read(part, from: handle), at: part.lowerBound, of: length, mimeType: type)
        }
        catch {
            close()
            return .notFound
        }
    }

    /// Returns the cached handle for `file` if already open, or closes the old handle and opens `file`.
    private func open(_ file: URL) throws -> FileHandle {
        if file == url, let handle {
            return handle
        }
        close()
        let handle = try FileHandle(forReadingFrom: file)
        openings += 1
        url = file
        self.handle = handle
        return handle
    }

    /// Reads `bytes` from `handle`, throwing `FileChanged` if fewer bytes than expected are returned.
    private func read(_ bytes: Range<Int>, from handle: FileHandle) throws -> Data {
        try handle.seek(toOffset: UInt64(bytes.lowerBound))
        let data = try handle.read(upToCount: bytes.count) ?? Data()
        guard data.count == bytes.count else {
            throw FileChanged()
        }
        return data
    }

    /// Closes the cached file handle if one is open.
    private func close() {
        try? handle?.close()
        handle = nil
        url = nil
    }
}
