import Foundation
import MIMETypes

// MARK: - PageSource

/// What a webview needs to load a ``Page``.
struct PageSource {
    /// Where the page is loaded from.
    let url: URL
    /// The page's origin, the only one allowed to talk to the backend: SwiftDuet's own, or that of an ``ExternalPage``.
    let origin: Origin
    /// What SwiftDuet serves at its own origin while the page is shown.
    let content: SchemeResponse.Content

    /// Creates a source with the given URL, origin and content.
    init(url: URL, origin: Origin, content: SchemeResponse.Content) {
        self.url = url
        self.origin = origin
        self.content = content
    }

    /// Works out how to load `page` in the window named `windowName`. A page that can't be loaded is a programming
    /// error, and gives `nil`. An ``ExternalPage``, which is for development, has the bridge on any host, so that its
    /// server can run on another machine; in release builds, a warning says so, and it starts at its URL, with its
    /// query. Any other page is served from SwiftDuet's origin, starting at its ``Page/startPath``, with its
    /// ``Page/startQueryItems``.
    init?(_ page: any Page, windowName: String) {
        if let external = page as? ExternalPage {
            guard let externalOrigin = Origin(external.url) else {
                programmingError(
                    "\(windowName): an external page needs a URL with a host, but received \(external.url)"
                )
                return nil
            }
            origin = externalOrigin
            content = .none
            url = external.url
            #if !DEBUG
                SDLogger.swiftDuet.warning(
                    "\(windowName): \(external.url) is an external page, which is meant for development only"
                )
            #endif
            return
        }
        origin = .app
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
    /// Works out how a webview loads `document` to print it, for the window named `windowName`: a page as a window
    /// would, and a PDF document served at the root of SwiftDuet's origin, or beside its file. A document that can't be
    /// loaded is a programming error, and gives `nil`.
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
