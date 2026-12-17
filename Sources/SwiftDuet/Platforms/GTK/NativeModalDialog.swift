import Foundation

// MARK: - NativeModalDialog

/// A Linux ``ModalDialog`` rendered as a custom SwiftDuet overlay inside the parent window and modal only to that
/// window.
///
/// The underlying ``GTKModalDialog`` lives on the GTK thread and responds asynchronously without blocking the main
/// actor, matching macOS sheet behaviour.
@MainActor
final class NativeModalDialog: PlatformModalDialog {
    /// The underlying dialog managed on the GTK thread.
    let dialog: GTKModalDialog
    /// Completion callback invoked when the dialog closes; `nil` before presentation and after dismissal.
    private var completion: (@MainActor (ModalDialogAnswer) -> Void)?

    /// Creates a modal dialog for `request` without presenting it yet.
    init(_ request: ModalDialogRequest) {
        dialog = GTKThread.sync {
            GTKModalDialog(request)
        }
    }

    // MARK: Showing

    /// Presents the dialog over `window`'s content after restoring the window if minimised.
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

    /// Dismisses the dialog programmatically without selecting a button and passes the current field values in the
    /// answer.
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

    /// Invokes the completion callback on first call and clears it afterwards.
    private func end(with answer: ModalDialogAnswer) {
        let completion = completion
        self.completion = nil
        completion?(answer)
    }
}
