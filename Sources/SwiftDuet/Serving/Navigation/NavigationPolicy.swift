import Foundation

/// Decides how a navigation inside a webview is handled (section 4.1 of the design).
enum NavigationPolicy {
    enum Target {
        case mainFrame
        case subframe
        case newWindow
    }

    enum Decision: Equatable {
        case allow
        /// Cancel the navigation and open the URL in the system browser or mail client.
        case openExternally
        /// Cancel the navigation and log the reason.
        case ignore(String)
        /// Cancel the navigation because it matched the page callback, and forward its URL to the window.
        case intercept
    }

    /// Navigation rules for the active page: a ``WebSitePage`` permits broader navigation than application-owned pages.
    struct Rules: Sendable, Hashable {
        /// The page's origin: SwiftDuet's own origin, or that of an ``ExternalPage`` or ``WebSitePage``.
        let origin: Origin
        /// Whether main-frame navigations may load arbitrary `http` or `https` origins, as in ``WebSitePage``.
        let allowsWebOrigins: Bool
        /// Optional callback URL prefix intercepted and delivered to the window instead of loaded, as used by
        /// ``WebSitePage``.
        let callback: URL?

        /// Creates navigation rules for `origin`, optionally permitting web origins and a callback URL prefix.
        init(origin: Origin, allowsWebOrigins: Bool = false, callback: URL? = nil) {
            self.origin = origin
            self.allowsWebOrigins = allowsWebOrigins
            self.callback = callback
        }
    }

    /// URL schemes opened in the system browser or mail client.
    static let externalSchemes: Set<String> = ["http", "https", "mailto"]

    /// Web URL schemes permitted for a ``WebSitePage``'s main frame.
    static let webSchemes: Set<String> = ["http", "https"]

    /// Determines how a navigation to `url` from a SwiftDuet-served page or ``ExternalPage`` (whose origin is
    /// `appOrigin`) should be handled.
    static func decide(_ url: URL, target: Target, appOrigin: Origin) -> Decision {
        decide(url, target: target, rules: Rules(origin: appOrigin))
    }

    /// Determines how a navigation to `url` should be handled under `rules`.
    ///
    /// Navigations matching the callback URL are intercepted unless targeting a subframe (subframes navigate freely).
    /// Main-frame navigations remain within the page's origin (or any `http`/`https` origin for a ``WebSitePage``);
    /// other `http`, `https`, and `mailto` URLs open externally, and anything else is ignored.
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

    /// Returns whether `url` matches `callback` by sharing its scheme and origin and having `callback`'s path (or a
    /// sub-path beneath it), ignoring query items and fragments.
    ///
    /// A hostless callback such as `com.example.app:/oauth` matches hostless URLs of the same scheme.
    static func reaches(_ url: URL, callback: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == callback.scheme?.lowercased() else {
            return false
        }
        let origin = Origin(url)
        guard origin == Origin(callback) else {
            return false
        }
        var prefix = callback.encodedPath
        if prefix.hasSuffix("/") {
            prefix.removeLast()
        }
        let path = url.encodedPath
        return prefix.isEmpty || path == prefix || path.hasPrefix(prefix + "/")
    }
}

// MARK: - NavigationPolicy.Decision + Window

@MainActor
extension NavigationPolicy.Decision {
    /// Executes the decision on a navigation to `url` in `window`'s webview: opens it externally, logs why it's
    /// ignored, or forwards the callback. Allowing or cancelling the navigation itself is the webview's part.
    ///
    /// - Parameters:
    ///   - url: Where the navigation goes.
    ///   - window: The window whose page navigates, if it still exists.
    ///   - openExternally: Opens a URL in the system browser or mail client.
    func apply(to url: URL, in window: Window?, openExternally: (URL) -> Void) {
        switch self {
        case .allow:
            break
        case .openExternally:
            openExternally(url)
        case let .ignore(reason):
            SDLogger.swiftDuet.warning("\(window.logName): \(reason)")
        case .intercept:
            window?.callbackReached(url)
        }
    }
}
