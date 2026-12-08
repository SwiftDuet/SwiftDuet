import Foundation

/// What happens to a navigation in the webview (section 4.1 of the design).
enum NavigationPolicy {
    enum Target {
        case mainFrame
        case subframe
        case newWindow
    }

    enum Decision: Equatable {
        case allow
        /// Cancel the navigation and open the URL in the system's browser or mail client.
        case openExternally
        /// Cancel the navigation and write the reason to the log.
        case ignore(String)
        /// Cancel the navigation, which reached the page's callback, and give its URL to the window.
        case intercept
    }

    /// What the page that the webview shows allows: the navigations of a ``WebSitePage`` aren't those of the
    /// application's own pages.
    struct Rules: Sendable, Hashable {
        /// The page's origin: SwiftDuet's own, or that of an ``ExternalPage`` or a ``WebSitePage``.
        let origin: Origin
        /// Whether the main frame may go to any `http` or `https` origin, as a ``WebSitePage``'s may.
        let allowsWebOrigins: Bool
        /// The URL whose navigations are given to the window instead of loaded, as a ``WebSitePage`` says, or `nil`.
        let callback: URL?

        /// Creates the rules of a page of `origin`, which may go to any web origin or not, and has a callback or not.
        init(origin: Origin, allowsWebOrigins: Bool = false, callback: URL? = nil) {
            self.origin = origin
            self.allowsWebOrigins = allowsWebOrigins
            self.callback = callback
        }
    }

    /// Schemes whose URLs are opened in the system's browser or mail client.
    static let externalSchemes: Set<String> = ["http", "https", "mailto"]

    /// The schemes of the web, to which a ``WebSitePage``'s main frame may go.
    static let webSchemes: Set<String> = ["http", "https"]

    /// Decides what happens to a navigation to `url` from a page of SwiftDuet's or of an ``ExternalPage``, whose origin
    /// is `appOrigin`.
    static func decide(_ url: URL, target: Target, appOrigin: Origin) -> Decision {
        decide(url, target: target, rules: Rules(origin: appOrigin))
    }

    /// Decides what happens to a navigation to `url` from a page that follows `rules`.
    ///
    /// A navigation that reaches the callback is intercepted, unless it's a frame's. Frames go where they like. The
    /// main frame stays in the page's origin, or, for a ``WebSitePage``, on the web. Anything else opens in the system
    /// if it's `http`, `https` or `mailto`, and is ignored otherwise.
    static func decide(_ url: URL, target: Target, rules: Rules) -> Decision {
        if target != .subframe, let callback = rules.callback, reaches(url, callback: callback) {
            return .intercept
        }
        if target == .subframe {
            return .allow
        }
        if Origin(url) == rules.origin {
            return target == .mainFrame
                ? .allow
                : .ignore("new windows are created in Swift, so the request to open \(url) in a new window was ignored")
        }
        let scheme = url.scheme?.lowercased() ?? ""
        if rules.allowsWebOrigins, target == .mainFrame, webSchemes.contains(scheme) {
            return .allow
        }
        if externalSchemes.contains(scheme) {
            return .openExternally
        }
        return .ignore("navigation to \(url) was ignored, because only http, https and mailto URLs are opened")
    }

    /// Whether `url` reaches `callback`: it has the same scheme and origin, and its path is the callback's or goes on
    /// from it, whatever its query and fragment.
    ///
    /// A callback without a host, such as `com.example.app:/oauth`, matches the URLs of its scheme without one.
    static func reaches(_ url: URL, callback: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == callback.scheme?.lowercased() else {
            return false
        }
        let origin = Origin(url)
        guard origin == Origin(callback) else {
            return false
        }
        var prefix = callback.path(percentEncoded: true)
        if prefix.hasSuffix("/") {
            prefix.removeLast()
        }
        let path = url.path(percentEncoded: true)
        return prefix.isEmpty || path == prefix || path.hasPrefix(prefix + "/")
    }
}
