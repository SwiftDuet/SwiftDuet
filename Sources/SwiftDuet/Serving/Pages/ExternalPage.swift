import Foundation

// MARK: - ExternalPage

/// A page loaded directly from a URL, intended for development only.
///
/// Useful with hot-reloading development servers such as Vite. Because the page's origin is allowed to communicate with
/// the backend regardless of host, the server may run on a separate machine. SwiftDuet omits its
/// `Content-Security-Policy` header here, so verify release builds with ``LocalPage`` before shipping. Release builds
/// log a warning when using an external page.
///
/// ```swift
/// ExternalPage(url: URL(string: "http://localhost:5173/index.html")!)
/// ExternalPage(url: URL(string: "http://192.168.1.20:5173/index.html")!)   // remote dev server
/// ExternalPage(url: URL(string: "http://localhost:5173/index.html?tab=general")!)
/// ```
///
/// Loads `url` verbatim, including any query string. Passing a hostless URL is a programming error and leaves the
/// window blank in release builds.
public struct ExternalPage: Page {
    /// Page URL, such as a development server endpoint.
    public let url: URL

    /// Creates an external page loaded from `url`.
    ///
    /// - Parameter url: Page URL, such as a development server endpoint.
    public init(url: URL) {
        self.url = url
    }

    /// Returns `404 Not Found` because this page is loaded from its own server rather than SwiftDuet's custom scheme.
    ///
    /// - Parameter request: Incoming request at SwiftDuet's origin.
    /// - Returns: ``PageResponse/notFound``.
    public func response(to request: PageRequest) async throws -> PageResponse {
        .notFound
    }
}
