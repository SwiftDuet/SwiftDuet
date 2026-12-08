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
/// cancel action's button, or nothing if there's none.
@MainActor
final class NativeModalDialog: PlatformModalDialog {
    /// AppKit's alert.
    let alert = NSAlert()
    /// The field in which the user types, or `nil` if the dialog has none.
    let textField: NSTextField?
    /// The index of the button that the Escape key chooses, in the alert's order, or `nil` if it chooses none.
    let escapeButton: Int?
    /// The window the alert is a sheet of, while it's shown.
    private var sheetWindow: NSWindow?
    /// The monitor that takes the Escape key, while the alert is shown.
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
        switch request.input {
        case .none:
            textField = nil
        case .text, .integer, .double:
            let field = NSTextField(string: request.initialText)
            field.frame = NSRect(x: 0, y: 0, width: 260, height: 22)
            alert.accessoryView = field
            textField = field
        }
    }

    // MARK: Showing

    /// Shows the alert as a sheet of `window`, after restoring it if it's minimised.
    func run(on window: NativeWindow, completion: @escaping @MainActor (ModalDialogAnswer) -> Void) {
        self.completion = completion
        let sheetWindow = window.window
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
        if let textField {
            alert.window.makeFirstResponder(textField)
        }
    }

    /// Dismisses the alert, without choosing a button.
    func cancel() {
        guard completion != nil else {
            return
        }
        let sheetWindow = sheetWindow
        // Ending the sheet calls its handler, which finds the dialog ended.
        end(with: ModalDialogAnswer(button: nil, text: textField?.stringValue ?? ""))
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
        return .init(button: button, text: textField?.stringValue ?? "")
    }

    /// Chooses the cancel action's button when the Escape key, or Command-period, goes down in the alert, and keeps
    /// either from the alert, whose text field would otherwise complete words with it.
    ///
    /// - Returns: Whether the event was taken.
    private func takes(_ event: NSEvent) -> Bool {
        guard event.window === alert.window else {
            return false
        }
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let isEscape = event.keyCode == 53 && modifiers.isDisjoint(with: [.command, .option, .control])
        let isCommandPeriod = event.charactersIgnoringModifiers == "." && modifiers.contains(.command)
        guard isEscape || isCommandPeriod else {
            return false
        }
        if let escapeButton {
            alert.buttons[escapeButton].performClick(nil)
        }
        return true
    }

    /// Passes on the answer, the first time it's called, and stops taking the Escape key.
    private func end(with answer: ModalDialogAnswer) {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
        sheetWindow = nil
        let completion = completion
        self.completion = nil
        completion?(answer)
    }
}
