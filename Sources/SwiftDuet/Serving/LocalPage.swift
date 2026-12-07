import Foundation
import MIMETypes

// MARK: - LocalPage

/// A frontend bundled with the application: every file in the directory of its index file, or the part of one that a
/// range asks for.
///
/// The whole directory that contains the index file is served, including subdirectories, so the page can load its
/// scripts, styles and images with relative paths. Requests for paths outside that directory are refused with
/// `403 Forbidden`. The window starts at the index file, such as `/index.html`, with the query that
/// ``startQueryItems`` gives, which the page's scripts read from `location.search`. A request's query doesn't change
/// which file answers it, so `app.js?v=2` is `app.js`.
///
/// The file read last is kept open for the requests that follow, such as those of a video for its parts.
///
/// ```swift
/// override var page: any Page {
///     LocalPage(index: Bundle.module.url(forResource: "index", withExtension: "html", subdirectory: "Web")!)
/// }
///
/// LocalPage(index: settingsIndex, queryItems: [URLQueryItem(name: "tab", value: "general")])
/// ```
///
/// An index URL that isn't a file URL is a programming error; in release builds, the window shows nothing.
public struct LocalPage: Page {
    /// The most bytes that a response to a range request carries: media ask for the rest with other requests.
    static let partLimit = 1 << 20

    /// The file URL of the index file, such as `index.html`.
    public let index: URL
    /// The items of the query with which the window starts, such as `tab=general` in `/index.html?tab=general`.
    public let startQueryItems: [URLQueryItem]
    /// The directory of the index file, with its rules about paths.
    let directory: LocalDirectory
    /// The file read last, kept open for the requests that follow.
    let lastFile = LastFile()

    /// Creates a page that serves the directory of the given index file, and starts at it with the given query.
    ///
    /// - Parameters:
    ///   - index: The file URL of the index file, such as `index.html`.
    ///   - queryItems: The items of the query with which the window starts, without percent-encoding; none by default.
    public init(index: URL, queryItems: [URLQueryItem] = []) {
        self.index = index
        startQueryItems = queryItems
        directory = LocalDirectory(root: index.deletingLastPathComponent())
    }

    /// The path of the index file, such as `/index.html`, where the window starts.
    public var startPath: String {
        "/" + index.lastPathComponent
    }

    /// Returns a Boolean value that indicates whether two pages have the same index file and start with the same query.
    ///
    /// - Parameters:
    ///   - lhs: A page.
    ///   - rhs: Another page.
    /// - Returns: `true` if the pages have the same index file and query.
    public static func == (lhs: LocalPage, rhs: LocalPage) -> Bool {
        lhs.index == rhs.index && lhs.startQueryItems == rhs.startQueryItems
    }

    /// Hashes the index file and the query into the given hasher.
    ///
    /// - Parameter hasher: The hasher to use.
    public func hash(into hasher: inout Hasher) {
        hasher.combine(index)
        hasher.combine(startQueryItems)
    }

    /// Returns the file at the request's path, a part of it, or an error, read away from the main actor.
    ///
    /// - Parameter request: The request, at SwiftDuet's origin.
    /// - Returns: The file, the part of it that the request's range asks for, or ``PageResponse/notFound``.
    public func response(to request: PageRequest) async throws -> PageResponse {
        await lastFile.response(to: request, in: directory)
    }
}

// MARK: - LastFile

/// The file that a ``LocalPage`` read last, kept open so that the requests that follow for it, such as those of a video
/// for its parts, don't open it again. It's closed when another file is asked for, when reading it fails, and when the
/// page goes.
///
/// A file replaced while it's open, by renaming another in its place, is still read from the one that was opened, until
/// another file is asked for.
actor LastFile {
    /// The error of a file that changed while it was read.
    private struct FileChanged: Error {
    }

    /// The URL of the open file.
    private var url: URL?
    /// The open file.
    private var handle: FileHandle?
    /// How many times a file was opened, for tests.
    private(set) var openings = 0

    deinit {
        try? handle?.close()
    }

    /// The response to a request for a file in `directory`: all of it, or the part that the request's range asks for,
    /// of at most ``LocalPage/partLimit`` bytes. Only that part is read, and nothing for a `HEAD`. A file that can't be
    /// read is not found.
    func response(to request: PageRequest, in directory: LocalDirectory) -> PageResponse {
        let file: URL
        switch directory.resolve(percentEncodedPath: request.url.path(percentEncoded: true)) {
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

    /// The open file at `file`: the one read last, or the file opened in its place.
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

    /// Reads `bytes` of the open file. Throws if they can't all be read.
    private func read(_ bytes: Range<Int>, from handle: FileHandle) throws -> Data {
        try handle.seek(toOffset: UInt64(bytes.lowerBound))
        let data = try handle.read(upToCount: bytes.count) ?? Data()
        guard data.count == bytes.count else {
            throw FileChanged()
        }
        return data
    }

    /// Closes the open file, if there's one.
    private func close() {
        try? handle?.close()
        handle = nil
        url = nil
    }
}
