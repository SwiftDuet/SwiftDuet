import Foundation

// MARK: - ExternalPage

/// A page loaded directly from a URL, for development only.
///
/// Use this page with a development server that reloads the page as you edit it, such as Vite. The page talks to the
/// backend whatever its host, so the development server can run on another machine than the application. SwiftDuet
/// doesn't add a `Content-Security-Policy` header, so test the final build with a ``LocalPage`` before distributing it.
/// In release builds, a warning in the log says that the page is meant for development.
///
/// ```swift
/// ExternalPage(url: URL(string: "http://localhost:5173/index.html")!)
/// ExternalPage(url: URL(string: "http://192.168.1.20:5173/index.html")!)   // a development server on another machine
/// ExternalPage(url: URL(string: "http://localhost:5173/index.html?tab=general")!)
/// ```
///
/// The window starts at the URL as it is, with its query, if it has one.
///
/// A URL without a host is a programming error; in release builds, the window shows nothing.
public struct ExternalPage: Page {
    /// The URL of the page, such as that of a development server.
    public let url: URL

    /// Creates a page that the webview loads from the given URL.
    ///
    /// - Parameter url: The URL of the page, such as that of a development server.
    public init(url: URL) {
        self.url = url
    }

    /// Returns `404 Not Found`: the page comes from its own server, and SwiftDuet's origin serves nothing for it.
    ///
    /// - Parameter request: The request, at SwiftDuet's origin.
    /// - Returns: ``PageResponse/notFound``.
    public func response(to request: PageRequest) async throws -> PageResponse {
        .notFound
    }
}
