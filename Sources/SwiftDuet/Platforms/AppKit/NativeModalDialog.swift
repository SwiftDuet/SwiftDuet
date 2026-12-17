import AppKit

// MARK: - NativeModalDialog

/// A ``ModalDialog`` on macOS: an `NSAlert`, shown as a sheet of a window.
///
/// The alert is never run with `runModal()`. A dialog is shown by a main-actor task, and the nested run loop of
/// `runModal()` wouldn't run any other until the user answered: the bridge would stop.
///
/// `NSAlert` puts its first button at the trailing end and gives it the Return key, so the buttons are added in the
/// reverse order of the actions, the primary first. It gives the Escape key to a button titled “Cancel”, whatever the
/// dialog's cancel action is, so the dialog takes the Escape key itself, while it's the key window, and chooses the
/// cancel action's button, or nothing if there's none. The Return key in a field of the accessory view reaches no
/// button, so the dialog takes it too, and chooses the primary button.
///
/// The fields are the alert's accessory view: a column, each field under its title, if it has one.
@MainActor
final class NativeModalDialog: PlatformModalDialog {
    /// AppKit's alert.
    let alert = NSAlert()
    /// The fields in which the user types, in the request's order.
    let textFields: [NSTextField]
    /// The index of the button that the Escape key chooses, in the alert's order, or `nil` if it chooses none.
    let escapeButton: Int?
    /// The window the alert is a sheet of, while it's shown.
    private var sheetWindow: NSWindow?
    /// The window that holds the sheet when the dialog's window isn't on the screen, while it's shown (``SheetHost``).
    private var hostWindow: NSWindow?
    /// The monitor that takes the Escape and Return keys, while the alert is shown.
    private var keyMonitor: Any?
    /// What to call when the dialog ends; `nil` before it's shown and after it ended.
    private var completion: (@MainActor (ModalDialogAnswer) -> Void)?

    /// Creates the alert of `request`, without showing it.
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
            // Laid out now, the alert places its icon for its final height; otherwise, the sheet leaves the icon where
            // it was for the height without fields, over the title and, with several fields, over the first.
            alert.layout()
        }
    }

    /// The width of the fields, and of their titles, which wrap.
    private static let columnWidth: CGFloat = 260
    /// The space between a title and its field: the focus ring is drawn a few points outside the field.
    private static let titleSpacing: CGFloat = 8
    /// The space between a field and the next field's title.
    private static let fieldSpacing: CGFloat = 12

    /// The accessory view: the text fields in a column, each under its field's title, if it has one.
    ///
    /// The views are placed with frames, not with Auto Layout: in a stack view, the first title was squashed, and cut,
    /// when the first of several fields had the keyboard.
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
            // The Tab key goes through the fields from the top.
            alert.window.recalculateKeyViewLoop()
            alert.window.makeFirstResponder(first)
        }
    }

    /// Dismisses the alert, without choosing a button.
    func cancel() {
        guard completion != nil else {
            return
        }
        let sheetWindow = sheetWindow
        // Ending the sheet calls its handler, which finds the dialog ended.
        end(with: ModalDialogAnswer(button: nil, texts: texts))
        if let sheetWindow, alert.window.sheetParent != nil {
            sheetWindow.endSheet(alert.window, returnCode: .abort)
        }
    }

    /// The answer of the alert's `response`: the action of the button it names, which ``run(on:completion:)`` added in
    /// the reverse order, or none.
    func answer(for response: NSApplication.ModalResponse) -> ModalDialogAnswer {
        let position = response.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
        let count = alert.buttons.count
        let button = (0 ..< count).contains(position) ? count - 1 - position : nil
        return .init(button: button, texts: texts)
    }

    /// The texts of the fields, in their order.
    private var texts: [String] {
        textFields.map(\.stringValue)
    }

    /// Chooses a button when a key that does goes down in the alert, as ``response(toKey:modifiers:characters:)`` says,
    /// and keeps the key from the alert.
    ///
    /// - Returns: Whether the event was taken.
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

    /// What a key does in the alert, as its button's index in the alert's order.
    enum KeyResponse: Equatable {
        /// The alert handles the key.
        case ignored
        /// The key does nothing.
        case taken
        /// The key clicks the button at this index of the alert's buttons.
        case click(Int)
    }

    /// What a key does in the alert. The Escape key, or Command-period, chooses the cancel action's button, or nothing,
    /// and is kept from the alert, whose text fields would otherwise complete words with it. The Return key, or Enter,
    /// chooses the primary button while a field is edited: the fields would otherwise keep it. Neither is taken while
    /// the field holds text that an input method is composing, which the key ends.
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
        // 36 is Return, and 76 Enter, on the numeric keypad.
        if keyCode == 36 || keyCode == 76, isPlain, edited != nil {
            return .click(0)
        }
        return .ignored
    }

    /// Passes on the answer, the first time it's called, stops taking the Escape and Return keys, and closes the
    /// window that held the sheet, if the dialog made one.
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
