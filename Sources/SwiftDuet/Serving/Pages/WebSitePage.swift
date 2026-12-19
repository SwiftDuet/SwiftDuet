import Foundation

// MARK: - WebSitePage

/// An external website page, such as a third-party sign-in flow that only returns tokens via an in-app web page.
///
/// Prefer the system browser for authentication whenever possible: it preserves user sessions and password managers,
/// and many providers block embedded webviews. Use `WebSitePage` only when a service requires an in-app flow.
///
/// Because external sites are not controlled by the application, SwiftDuet never injects `be.js` or the bridge,
/// regardless of what the window exposes, and `@Ask` calls are a programming error. SwiftDuet omits its own
/// `Content-Security-Policy` header so the site's headers apply.
///
/// Main-frame navigations may visit any `http` or `https` URL (such as redirects between an identity provider and the
/// service), `mailto` links open externally, and unsupported schemes are ignored.
///
/// When the site redirects to `callback` (matching scheme, origin, and path prefix regardless of query or fragment),
/// SwiftDuet cancels the navigation before any network request is made and passes the URL to
/// ``Window/didReachCallback(_:)``:
///
/// ```swift
/// final class LoginWindow: Window {
///     private(set) var code: String?
///
///     override var page: any Page {
///         WebSitePage(
///             url: URL(string: "https://example.com/oauth/authorize?client_id=app&redirect_uri=myapp://oauth")!,
///             callback: URL(string: "myapp://oauth")!
///         )
///     }
///
///     override func didReachCallback(_ url: URL) {
///         code = URLComponents(url: url, resolvingAgainstBaseURL: false)?
///             .queryItems?.first { $0.name == "code" }?.value
///         close()
///     }
/// }
/// ```
///
/// A callback may use a custom app scheme (such as `myapp://oauth`) or a loopback address (such as
/// `http://127.0.0.1:8765/callback`) without needing an active server there. On Linux, subframe callback navigations
/// are also intercepted because WebKitGTK does not distinguish frame targets.
///
/// Loads `url` verbatim, including any query string. Providing a non-`http`/`https` or hostless URL is a programming
/// error and leaves the window blank in release builds.
public struct WebSitePage: Page {
    /// Starting URL on the remote site.
    public let url: URL

    /// Callback URL prefix intercepted and delivered to the window instead of loading, or `nil` for none.
    public let callback: URL?

    /// Creates a page backed by an external website URL.
    ///
    /// - Parameters:
    ///   - url: Starting URL on the remote site, such as a third-party sign-in page.
    ///   - callback: Callback URL prefix (such as an OAuth `redirect_uri`) intercepted and passed to
    ///     ``Window/didReachCallback(_:)``, or `nil` for none.
    public init(url: URL, callback: URL? = nil) {
        self.url = url
        self.callback = callback
    }

    /// Returns `404 Not Found` because this page is loaded from its remote origin rather than SwiftDuet's custom
    /// scheme.
    ///
    /// - Parameter request: Incoming request at SwiftDuet's origin.
    /// - Returns: ``PageResponse/notFound``.
    public func response(to request: PageRequest) async throws -> PageResponse {
        .notFound
    }
}
