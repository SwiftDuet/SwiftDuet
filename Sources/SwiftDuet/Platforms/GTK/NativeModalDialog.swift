import Foundation

// MARK: - NativeModalDialog

/// A ``ModalDialog`` on Linux: a dialog of SwiftDuet's own, drawn inside the window over its content, and modal only
/// for it.
///
/// The dialog is a ``GTKModalDialog``, on GTK's thread, which answers asynchronously, so the main actor goes on
/// meanwhile, as it does with a sheet on macOS.
@MainActor
final class NativeModalDialog: PlatformModalDialog {
    /// The dialog, on GTK's thread.
    let dialog: GTKModalDialog
    /// What to call when the dialog ends; `nil` before it's shown and after it ended.
    private var completion: (@MainActor (ModalDialogAnswer) -> Void)?

    /// Creates the dialog of `request`, without showing it.
    init(_ request: ModalDialogRequest) {
        dialog = GTKThread.sync {
            GTKModalDialog(request)
        }
    }

    // MARK: Showing

    /// Shows the dialog over `window`'s content, after restoring the window if it's minimised.
    func run(on window: NativeWindow, completion: @escaping @MainActor (ModalDialogAnswer) -> Void) {
        self.completion = completion
        let dialog = dialog
        let parent = window.window
        GTKThread.post { [weak self] in
            dialog.show(over: parent) { answer in
                Task { @MainActor in
                    self?.end(with: answer)
                }
            }
        }
    }

    /// Dismisses the dialog, without choosing a button, with the texts of its fields.
    func cancel() {
        guard completion != nil else {
            return
        }
        let dialog = dialog
        let texts = GTKThread.sync {
            dialog.dismiss()
        }
        end(with: ModalDialogAnswer(button: nil, texts: texts))
    }

    /// Passes on the answer, the first time it's called.
    private func end(with answer: ModalDialogAnswer) {
        let completion = completion
        self.completion = nil
        completion?(answer)
    }
}
