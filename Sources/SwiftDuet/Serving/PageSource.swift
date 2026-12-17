import Foundation
import MIMETypes

// MARK: - PageSource

/// Configuration needed by a webview to load a ``Page``.
struct PageSource {
    /// URL loaded into the webview.
    let url: URL
    /// Navigation rules and allowed origin (for bridge communication when enabled): SwiftDuet's own origin, or that of
    /// an ``ExternalPage`` or ``WebSitePage``.
    let rules: NavigationPolicy.Rules
    /// Content served by SwiftDuet at its own origin while the page is displayed.
    let content: SchemeResponse.Content
    /// Whether `be.js` and the bridge are injected (`true` for all pages except ``WebSitePage``).
    let hasBridge: Bool

    /// The page's origin.
    var origin: Origin {
        rules.origin
    }

    /// Creates a bridge-enabled page source for `url`, `origin`, and `content`.
    init(url: URL, origin: Origin, content: SchemeResponse.Content) {
        self.url = url
        rules = NavigationPolicy.Rules(origin: origin)
        self.content = content
        hasBridge = true
    }

    /// Resolves how to load `page` for `windowName`, returning `nil` on invalid configuration (logged as a programming
    /// error).
    ///
    /// An ``ExternalPage`` (intended for development) receives the bridge on any host so its dev server can run on
    /// another machine, and logs a warning in release builds. A ``WebSitePage`` loads directly from its URL without the
    /// bridge and allows main-frame navigation across the web. All other pages serve from SwiftDuet's origin using
    /// ``Page/startPath`` and ``Page/startQueryItems``.
    init?(_ page: any Page, windowName: String) {
        if let site = page as? WebSitePage {
            let scheme = site.url.scheme?.lowercased() ?? ""
            guard NavigationPolicy.webSchemes.contains(scheme), let siteOrigin = Origin(site.url) else {
                programmingError(
                    "\(windowName): a web site's page needs an http or https URL with a host, but received \(site.url)"
                )
                return nil
            }
            rules = NavigationPolicy.Rules(origin: siteOrigin, allowsWebOrigins: true, callback: site.callback)
            content = .none
            url = site.url
            hasBridge = false
            return
        }
        hasBridge = true
        if let external = page as? ExternalPage {
            guard let externalOrigin = Origin(external.url) else {
                programmingError(
                    "\(windowName): an external page needs a URL with a host, but received \(external.url)"
                )
                return nil
            }
            rules = NavigationPolicy.Rules(origin: externalOrigin)
            content = .none
            url = external.url
            #if !DEBUG
                SDLogger.swiftDuet.warning(
                    "\(windowName): \(external.url) is an external page, which is meant for development only"
                )
            #endif
            return
        }
        rules = NavigationPolicy.Rules(origin: .app)
        content = .page(page)
        if let local = page as? LocalPage, !local.index.isFileURL {
            programmingError("\(windowName): a local page needs a file URL, but received \(local.index)")
            return nil
        }
        var startPath = page.startPath
        if let question = startPath.firstIndex(of: "?") {
            programmingError(
                "\(windowName): a page's start path has no query, but is \"\(startPath)\": give the query with "
                    + "startQueryItems"
            )
            startPath = String(startPath[..<question])
        }
        if !startPath.hasPrefix("/") {
            programmingError("\(windowName): a page's start path must start with \"/\", but is \"\(startPath)\"")
            startPath = "/"
        }
        url = Origin.app.url(path: startPath, queryItems: page.startQueryItems)
    }
}

// MARK: - PageSource + Printing

extension PageSource {
    /// Resolves how to load a `PrintDocument` for printing in `windowName`: pages load normally, while PDF data or
    /// files are served from SwiftDuet's origin. Returns `nil` if the document URL is invalid (logged as a programming
    /// error).
    init?(printing document: PrintDocument, windowName: String) {
        switch document {
        case let .page(page):
            self.init(page, windowName: windowName)
        case let .pdf(data):
            self.init(
                url: Origin.app.url(path: "/"),
                origin: .app,
                content: .page(LiteralPage(data, mimeType: MIMEType.forExtension("pdf")))
            )
        case let .pdfFile(file):
            guard file.isFileURL else {
                programmingError("\(windowName): a PDF document to print needs a file URL, but received \(file)")
                return nil
            }
            self.init(LocalPage(index: file), windowName: windowName)
        }
    }
}
