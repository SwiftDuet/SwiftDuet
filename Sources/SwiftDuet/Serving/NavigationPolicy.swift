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
    }

    /// Schemes whose URLs are opened in the system's browser or mail client.
    static let externalSchemes: Set<String> = ["http", "https", "mailto"]

    /// Decides what happens to a navigation to `url` from a page whose origin is `appOrigin`.
    static func decide(_ url: URL, target: Target, appOrigin: Origin) -> Decision {
        if target == .subframe {
            return .allow
        }
        let isAppOrigin = Origin(url) == appOrigin
        if isAppOrigin {
            return target == .mainFrame
                ? .allow
                : .ignore("new windows are created in Swift, so the request to open \(url) in a new window was ignored")
        }
        if let scheme = url.scheme?.lowercased(), externalSchemes.contains(scheme) {
            return .openExternally
        }
        return .ignore("navigation to \(url) was ignored, because only http, https and mailto URLs are opened")
    }
}
