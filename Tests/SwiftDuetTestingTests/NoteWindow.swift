import Foundation
import SwiftDuet

// MARK: - NoteWindow

/// A window declared in the test target itself, whose `TestPage` members the plugin generates without
/// `@testable import`.
@Exposed
final class NoteWindow: Window {
    /// The note.
    @Tell var note = ""
    /// The note's words, by position.
    @Tell var words: [Int: String] = [:]

    override var page: any Page {
        LiteralPage(html: "")
    }

    /// Writes `text` in the note.
    @Invocable func write(_ text: String) {
        note = text
        words = Dictionary(
            uniqueKeysWithValues: text.split(separator: " ").map(String.init).enumerated()
                .map { ($0, $1) }
        )
    }
}

// MARK: - BrowserWindow

/// A window that shows someone else's web site, which doesn't talk to the window.
@Exposed
final class BrowserWindow: Window {
    /// The site's address.
    @Tell var address = "https://www.swift.org"

    override var page: any Page {
        WebSitePage(url: URL(string: address)!)
    }
}
