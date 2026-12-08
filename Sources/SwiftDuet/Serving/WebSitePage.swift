import Foundation

// MARK: - WebSitePage

/// A page of another web site, such as the login page of a service that gives the application a token only through a
/// page shown inside it.
///
/// Prefer the system's browser for logins: it keeps the user's sessions and password manager, and many services refuse
/// pages shown inside applications. Use this page for the services that need one.
///
/// The site isn't the application's, so it never talks to the backend: the page gets neither `be.js` nor the bridge,
/// whatever the window exposes, and asking it a question with `@Ask` is a programming error. SwiftDuet doesn't add a
/// `Content-Security-Policy` header: the site sends its own.
///
/// The page's main frame may go to any `http` or `https` URL, as a login does from the service to the provider of the
/// user's identity and back. A `mailto` link opens in the system, and links to other schemes are ignored, as they are
/// in the application's own pages.
///
/// The site ends a login by going to the application's `callback`, with the token or a code in the URL. A navigation
/// whose URL starts with the callback, with its scheme, origin and path, whatever its query and fragment, is cancelled
/// before anything is loaded, so the URL never leaves the application, and the window receives it in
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
/// A callback can be a URL of the application's own scheme, such as `myapp://oauth`, which the webview couldn't load,
/// or a local address, such as `http://127.0.0.1:8765/callback`, where nothing needs to answer. On Linux, a frame of
/// the page that goes to the callback is intercepted too, because WebKitGTK doesn't say which frame navigates.
///
/// The window starts at the URL as it is, with its query, if it has one. A URL whose scheme isn't `http` or `https`, or
/// that has no host, is a programming error; in release builds, the window shows nothing.
public struct WebSitePage: Page {
    /// The URL of the site's page where the window starts.
    public let url: URL

    /// The URL to which the site returns, whose navigations the window receives instead of loading them, or `nil` if it
    /// has none.
    public let callback: URL?

    /// Creates a page of another web site, which the webview loads from the given URL.
    ///
    /// - Parameters:
    ///   - url: The URL of the site's page where the window starts, such as a service's page to log in.
    ///   - callback: The URL to which the site returns, such as the `redirect_uri` of an OAuth login, or `nil` if it
    /// has none. The navigations that reach it are given to ``Window/didReachCallback(_:)``.
    public init(url: URL, callback: URL? = nil) {
        self.url = url
        self.callback = callback
    }

    /// Returns `404 Not Found`: the page comes from its own site, and SwiftDuet's origin serves nothing for it.
    ///
    /// - Parameter request: The request, at SwiftDuet's origin.
    /// - Returns: ``PageResponse/notFound``.
    public func response(to request: PageRequest) async throws -> PageResponse {
        .notFound
    }
}
