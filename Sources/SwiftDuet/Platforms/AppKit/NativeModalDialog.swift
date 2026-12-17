import AppKit

// MARK: - NativeModalDialog

/// macOS ``ModalDialog`` backed by `NSAlert` presented as a window sheet.
///
/// The alert never uses `runModal()` because dialogs run inside a main-actor task, and `runModal()`'s nested run loop
/// would block other main-actor tasks (including the JS bridge) until dismissed.
///
/// Because `NSAlert` places its first button at the trailing edge and binds Return to it, buttons are added in reverse
/// action order so the primary button comes first. Furthermore, `NSAlert` automatically binds Escape to any button
/// titled "Cancel" regardless of the configured cancel action, so a local key monitor intercepts Escape and activates
/// the designated cancel button (or consumes Escape when none exists). The monitor also routes Return presses inside
/// accessory text fields directly to the primary button.
///
/// Any text fields are laid out vertically in an accessory view, each beneath its title label if non-empty.
@MainActor
final class NativeModalDialog: PlatformModalDialog {
    /// Underlying AppKit alert.
    let alert = NSAlert()
    /// Text fields in request order.
    let textFields: [NSTextField]
    /// Button index (in `alert.buttons` order) triggered by Escape, or `nil` if Escape does nothing.
    let escapeButton: Int?
    /// Window currently hosting the alert sheet, if shown.
    private var sheetWindow: NSWindow?
    /// The window that holds the sheet when the dialog's window isn't on the screen, while it's shown (``SheetHost``).
    private var hostWindow: NSWindow?
    /// The monitor that takes the Escape and Return keys, while the alert is shown.
    private var keyMonitor: Any?
    /// Completion callback invoked when the dialog closes; `nil` before presentation and after dismissal.
    private var completion: (@MainActor (ModalDialogAnswer) -> Void)?

    /// Creates an alert configured for `request` without presenting it yet.
    init(_ request: ModalDialogRequest) {
        alert.messageText = request.title
        alert.informativeText = request.message
        for title in request.buttons.reversed() {
            alert.addButton(withTitle: title)
        }
        for button in alert.buttons where button.keyEquivalent == "\u{1b}" {
            button.keyEquivalent = ""
        }
        escapeButton = request.cancelIndex.map { request.buttons.count - 1 - $0 }
        textFields = request.fields.map { field in
            let textField = field.hideCharacters ? NSSecureTextField() : NSTextField()
            textField.stringValue = field.initialValue
            return textField
        }
        if !textFields.isEmpty {
            alert.accessoryView = Self.column(of: request.fields, in: textFields)
            // Lay out now so the alert positions its icon for the final height; otherwise the sheet keeps the icon
            // positioned for a fieldless alert, floating over the title or first field.
            alert.layout()
        }
    }

    /// Width of fields and their wrapping labels.
    private static let columnWidth: CGFloat = 260
    /// Vertical gap between a title label and its text field (leaving room for the focus ring).
    private static let titleSpacing: CGFloat = 8
    /// Vertical gap between a text field and the next field's title.
    private static let fieldSpacing: CGFloat = 12

    /// Builds the accessory view containing text fields stacked with their optional title labels.
    ///
    /// Views are positioned with explicit frames rather than Auto Layout because `NSStackView` squashed and clipped the
    /// first title when the first of multiple fields gained focus.
    private static func column(of fields: [ModalDialogField], in textFields: [NSTextField]) -> NSView {
        var views: [(view: NSView, height: CGFloat, spacing: CGFloat)] = []
        for (field, textField) in zip(fields, textFields) {
            if !field.title.isEmpty {
                let title = NSTextField(wrappingLabelWithString: field.title)
                title.preferredMaxLayoutWidth = columnWidth
                let size = title.sizeThatFits(NSSize(width: columnWidth, height: .greatestFiniteMagnitude))
                views.append((title, ceil(size.height), titleSpacing))
            }
            views.append((textField, ceil(textField.fittingSize.height), fieldSpacing))
        }
        let height = views.map(\.height).reduce(0, +) + views.dropLast().map(\.spacing).reduce(0, +)
        let column = NSView(frame: NSRect(x: 0, y: 0, width: columnWidth, height: height))
        var top = height
        for (view, viewHeight, spacing) in views {
            top -= viewHeight
            view.frame = NSRect(x: 0, y: top, width: columnWidth, height: viewHeight)
            column.addSubview(view)
            top -= spacing
        }
        return column
    }

    // MARK: Showing

    /// Shows the alert as a sheet of `window`, after restoring it if it's minimised, or of a ``SheetHost`` if it isn't
    /// on the screen, as a status item's window, in a popover, never is.
    func run(on window: NativeWindow, completion: @escaping @MainActor (ModalDialogAnswer) -> Void) {
        self.completion = completion
        var sheetWindow = window.window
        if !SheetHost.canHoldSheet(sheetWindow) {
            sheetWindow = SheetHost.make()
            hostWindow = sheetWindow
        }
        if sheetWindow.isMiniaturized {
            sheetWindow.deminiaturize(nil)
        }
        self.sheetWindow = sheetWindow
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let isTaken = MainActor.assumeIsolated {
                self?.takes(event) ?? false
            }
            return isTaken ? nil : event
        }
        alert.beginSheetModal(for: sheetWindow) { [weak self] response in
            guard let self else {
                return
            }
            end(with: answer(for: response))
        }
        if let first = textFields.first {
            // Rebuild the key view loop so Tab traverses all fields from top to bottom.
            alert.window.recalculateKeyViewLoop()
            alert.window.makeFirstResponder(first)
        }
    }

    /// Dismisses the alert sheet programmatically without selecting a button.
    func cancel() {
        guard completion != nil else {
            return
        }
        let sheetWindow = sheetWindow
        // Ending the sheet invokes its completion handler, which sees the dialog has already ended.
        end(with: ModalDialogAnswer(button: nil, texts: texts))
        if let sheetWindow, alert.window.sheetParent != nil {
            sheetWindow.endSheet(alert.window, returnCode: .abort)
        }
    }

    /// Maps an `NSAlert` modal response back to a ``ModalDialogAnswer`` (accounting for reversed button insertion).
    func answer(for response: NSApplication.ModalResponse) -> ModalDialogAnswer {
        let position = response.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
        let count = alert.buttons.count
        let button = (0 ..< count).contains(position) ? count - 1 - position : nil
        return .init(button: button, texts: texts)
    }

    /// Current text field values in request order.
    private var texts: [String] {
        textFields.map(\.stringValue)
    }

    /// Intercepts Escape and Return key events targeted at the alert when handled by
    /// ``response(toKey:modifiers:characters:)``.
    ///
    /// - Returns: `true` if the event was consumed and should not propagate to AppKit.
    private func takes(_ event: NSEvent) -> Bool {
        guard event.window === alert.window else {
            return false
        }
        switch response(
            toKey: event.keyCode,
            modifiers: event.modifierFlags,
            characters: event.charactersIgnoringModifiers
        ) {
        case .ignored:
            return false
        case .taken:
            return true
        case let .click(button):
            alert.buttons[button].performClick(nil)
            return true
        }
    }

    /// Action taken for an intercepted key event in the alert.
    enum KeyResponse: Equatable {
        /// Pass the key event through to AppKit as normal.
        case ignored
        /// Consume the key event without clicking any button.
        case taken
        /// Click the button at the given index (in `alert.buttons` order).
        case click(Int)
    }

    /// Determines how to handle a key-down event inside the alert.
    ///
    /// Escape or Command-Period triggers the cancel button (or is consumed if none exists so text fields do not invoke
    /// auto-complete). Return or Enter triggers the primary button when editing a text field. Both are ignored while an
    /// input method is actively composing marked text.
    func response(toKey keyCode: UInt16, modifiers: NSEvent.ModifierFlags, characters: String?) -> KeyResponse {
        let editor = alert.window.firstResponder as? NSTextView
        let edited = textFields.first { $0 === editor?.delegate }
        if let editor, edited != nil, editor.hasMarkedText() {
            return .ignored
        }
        let modifiers = modifiers.intersection(.deviceIndependentFlagsMask)
        let isPlain = modifiers.isDisjoint(with: [.command, .option, .control])
        let isEscape = keyCode == 53 && isPlain
        let isCommandPeriod = characters == "." && modifiers.contains(.command)
        if isEscape || isCommandPeriod {
            return escapeButton.map(KeyResponse.click) ?? .taken
        }
        // Key code 36 is Return; 76 is numeric keypad Enter.
        if keyCode == 36 || keyCode == 76, isPlain, edited != nil {
            return .click(0)
        }
        return .ignored
    }

    /// Passes on the answer, the first time it's called, stops taking the Escape and Return keys, and closes the window
    /// that held the sheet, if the dialog made one.
    private func end(with answer: ModalDialogAnswer) {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
        sheetWindow = nil
        if let hostWindow {
            self.hostWindow = nil
            SheetHost.close(hostWindow)
        }
        let completion = completion
        self.completion = nil
        completion?(answer)
    }
}
