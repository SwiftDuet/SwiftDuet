import Foundation
import SwiftDuet

/// Status item whose click opens an ordinary window, with a frame, for a document, rather than a popover.
///
/// It overrides ``StatusItem/didClick()`` and, since it has a menu but no window, sets
/// ``StatusItem/opensMenuOnClick`` to `false`, so that the primary click opens the document and the secondary click,
/// or one with Control, opens the menu.
final class DocumentStatusItem: StatusItem {
    /// Document window opened by a click on the icon.
    private lazy var document = DocumentWindow()

    /// A document symbol on macOS, the lab's ticket elsewhere, or the theme's text document icon on Linux.
    override var icon: StatusItemIcon {
        .png(Bundle.module.url(forResource: "ticket", withExtension: "png")!)
            .appleSFSymbol("doc.text")
            .gtk { $0.themeName = "text-x-generic" }
    }

    /// Says what a click does.
    override var toolTip: String? {
        "SwiftDuet Lab: click to open the document"
    }

    /// Opens the document, as a click does, or removes the item.
    override var menu: Menu? {
        Menu {
            MenuItem("&Open Document") {
                self.openDocument()
            }
            MenuItem.separator
            MenuItem("&Remove Icon") {
                Desktop.shared.detach(self)
            }
        }
    }

    /// Gives the primary click to ``didClick()``, leaving the menu to the secondary click.
    override var opensMenuOnClick: Bool {
        false
    }

    /// Opens the document window instead of showing a popover.
    override func didClick() {
        openDocument()
    }

    /// Attaches the document window if it's closed, or brings it to the front if it's open.
    private func openDocument() {
        if document.isAttached {
            document.activate()
        }
        else {
            Desktop.shared.attach(document)
        }
    }
}
