import AppKit

// MARK: - NativeShareSheet

/// macOS ``ShareSheet`` backed by `NSSharingServicePicker`, shown beside an area of the window's page.
///
/// The picker belongs to the page's view, so it also works in the popover of a status item's window.
@MainActor
final class NativeShareSheet: NSObject, PlatformShareSheet, NSSharingServicePickerDelegate {
    /// macOS always has a share sheet.
    nonisolated static let isAvailable = true

    /// Picker shown last, kept because it carries out the chosen service after its delegate, and with it the sheet, is
    /// done.
    private static var lastPicker: NSSharingServicePicker?

    /// Items, title and anchor.
    let sheet: ShareSheet
    /// Type name of the owning window, used in log messages.
    private let ownerName: String
    /// Picker on the screen, if any.
    private var picker: NSSharingServicePicker?
    /// What to call when the user chooses; `nil` before the sheet is shown and after it ended.
    private var completion: (@MainActor (ShareOutcome) -> Void)?

    /// Creates a share sheet for `owner` without presenting it yet.
    init(_ sheet: ShareSheet, owner: Window) {
        self.sheet = sheet
        ownerName = String(describing: type(of: owner))
    }

    /// Items as the picker takes them.
    var pickerItems: [Any] {
        sheet.items.map { item in
            switch item {
            case let .text(text): text as NSString
            case let .link(url), let .file(url): url as NSURL
            }
        }
    }

    /// Returns the area from which the picker opens.
    ///
    /// AppKit takes an empty rectangle for the whole view, so the result always has an area.
    ///
    /// - Parameters:
    ///   - anchor: Area asked for, or `nil`.
    ///   - pointer: Position of the pointer.
    ///   - bounds: Visible area of the page. All three are in the page's coordinates.
    /// - Returns: Visible part of `anchor`, or a point at the pointer or in the middle of the page.
    static func area(for anchor: Rect?, pointer: CGPoint, in bounds: CGRect) -> CGRect {
        if let anchor {
            let area = CGRect(
                x: anchor.origin.x,
                y: anchor.origin.y,
                width: max(anchor.size.width, 1),
                height: max(anchor.size.height, 1)
            ).intersection(bounds)
            if !area.isEmpty {
                return area
            }
        }
        let point = bounds.contains(pointer) ? pointer : CGPoint(x: bounds.midX, y: bounds.midY)
        return CGRect(origin: point, size: CGSize(width: 1, height: 1))
    }

    // MARK: Showing

    /// Shows the picker over `window`'s page, after restoring the window if it's minimised.
    func run(on window: NativeWindow, completion: @escaping @MainActor (ShareOutcome) -> Void) {
        self.completion = completion
        if window.window.isMiniaturized {
            window.window.deminiaturize(nil)
        }
        let view = window.webView.webView
        guard let shownWindow = view.window else {
            SDLogger.swiftDuet.warning("\(ownerName) can't share: its page isn't on the screen")
            end(with: .failed)
            return
        }
        let pointer = view.convert(shownWindow.mouseLocationOutsideOfEventStream, from: nil)
        let picker = NSSharingServicePicker(items: pickerItems)
        picker.delegate = self
        self.picker = picker
        Self.lastPicker = picker
        picker.show(
            relativeTo: Self.area(for: sheet.anchor, pointer: pointer, in: view.bounds),
            of: view,
            // Below the area: the page's view has its origin at the top.
            preferredEdge: view.isFlipped ? .maxY : .minY
        )
    }

    /// Receives the user's choice, or `nil` if the picker was dismissed, before the service is carried out.
    func sharingServicePicker(_: NSSharingServicePicker, didChoose service: NSSharingService?) {
        guard let service else {
            end(with: .cancelled)
            return
        }
        if let title = sheet.title, !title.isEmpty {
            service.subject = title
        }
        end(with: .shared)
    }

    /// Closes the picker, which macOS 12 doesn't allow: there, its menu stays until the user dismisses it.
    func cancel() {
        guard completion != nil else {
            return
        }
        let picker = picker
        end(with: .cancelled)
        if #available(macOS 13, *) {
            picker?.close()
        }
    }

    /// Passes on the outcome, the first time it's called.
    private func end(with outcome: ShareOutcome) {
        picker = nil
        completion.take()?(outcome)
    }
}
