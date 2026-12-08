import WindowsLayerBindings

// MARK: - NativeModalDialog

/// A ``ModalDialog`` on Windows: a dialog of SwiftDuet's own, made of the system's controls, over the window, which
/// receives none of the user's clicks and keys while it's shown.
///
/// Neither `TaskDialogIndirect` nor `MessageBox` has text fields. The dialog is a ``Win32ModalDialog``, on the windows'
/// thread, which answers asynchronously, so the main actor goes on meanwhile, as it does with a sheet on macOS.
@MainActor
final class NativeModalDialog: PlatformModalDialog {
    /// The dialog, on the windows' thread.
    let dialog: Win32ModalDialog
    /// The initial values of the fields, the texts of a dialog that the windows' thread can no longer answer.
    private let initialValues: [String]
    /// What to call when the dialog ends; `nil` before it's shown and after it ended.
    private var completion: (@MainActor (ModalDialogAnswer) -> Void)?

    /// Creates the dialog of `request`, without showing it.
    init(_ request: ModalDialogRequest) {
        dialog = Win32ModalDialog(Self.options(of: request))
        initialValues = request.fields.map(\.initialValue)
    }

    /// What the dialog of a request is like.
    static func options(of request: ModalDialogRequest) -> Win32ModalDialog.Options {
        var options = Win32ModalDialog.Options()
        options.title = request.title
        options.message = request.message
        options.fields = request.fields.map { field in
            .init(title: field.title, initialValue: field.initialValue, hidesCharacters: field.hideCharacters)
        }
        options.buttons = request.buttons
        options.cancelIndex = request.cancelIndex
        return options
    }

    // MARK: Showing

    /// Shows the dialog over `window`, after restoring the window if it's minimised.
    func run(on window: NativeWindow, completion: @escaping @MainActor (ModalDialogAnswer) -> Void) {
        self.completion = completion
        dialog.show(over: window.window) { [weak self] answer in
            self?.end(with: ModalDialogAnswer(button: answer.button, texts: answer.texts))
        }
    }

    /// Dismisses the dialog, without choosing a button, with the texts of its fields.
    func cancel() {
        guard completion != nil else {
            return
        }
        let texts = dialog.dismiss() ?? initialValues
        end(with: ModalDialogAnswer(button: nil, texts: texts))
    }

    /// Passes on the answer, the first time it's called.
    private func end(with answer: ModalDialogAnswer) {
        let completion = completion
        self.completion = nil
        completion?(answer)
    }
}
