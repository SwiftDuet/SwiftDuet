import Foundation
import SwiftDuet

/// Ordinary window, with a frame, that ``DocumentStatusItem`` opens with a click on its icon.
///
/// It activates the application once its page has loaded, rather than only showing itself: the click on the status
/// item doesn't activate it, so the window could otherwise open behind the application in front.
final class DocumentWindow: Window {
    /// HTML page with the document's text.
    override var page: any Page {
        LocalPage(index: Bundle.module.url(forResource: "document", withExtension: "html")!)
    }

    /// Creates the document window.
    init() {
        super.init(title: "SwiftDuet Lab: Document", size: Size(width: 640, height: 480))
    }

    /// Shows the window and activates the application, so that the window comes in front, with the keyboard.
    override func didLoad() {
        activate()
    }
}
