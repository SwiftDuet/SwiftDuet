import Foundation

// MARK: - PlatformDialog

/// A dialog of the platform that a ``DialogPresenter`` shows: a file dialog, a print dialog or a modal dialog.
@MainActor
protocol PlatformDialog: AnyObject, Sendable {
    /// Dismisses the dialog, as if the user had cancelled it. Does nothing if it has already ended.
    func cancel()
}

// MARK: - PlatformFileDialog

/// A file dialog of the platform. Each port provides a `NativeFileDialog` that adopts it.
@MainActor
protocol PlatformFileDialog: PlatformDialog {
    /// Shows the dialog over `window`, or on its own if there's none, and returns at once. When the dialog ends,
    /// `completion` is called, once, with the URLs the user chose, or none if it was cancelled.
    func run(on window: NativeWindow?, completion: @escaping @MainActor ([URL]) -> Void)
}

// MARK: - PlatformPrintDialog

/// A print dialog of the platform, with the document it prints. Each port provides a `NativePrintDialog` that adopts
/// it.
@MainActor
protocol PlatformPrintDialog: PlatformDialog {
    /// Prepares the document, shows the dialog over `window` and prints, and returns at once. When it ends,
    /// `completion` is called, once, with the outcome.
    func run(on window: NativeWindow, completion: @escaping @MainActor (PrintOutcome) -> Void)
}

// MARK: - PlatformModalDialog

/// A modal dialog of the platform, with the texts of a ``ModalDialog``. Each port provides a `NativeModalDialog` that
/// adopts it.
@MainActor
protocol PlatformModalDialog: PlatformDialog {
    /// Shows the dialog over `window`, after restoring it if it's minimised, and returns at once. When the dialog ends,
    /// `completion` is called, once, with the button the user chose and the text entered; ``cancel()`` answers with no
    /// button.
    func run(on window: NativeWindow, completion: @escaping @MainActor (ModalDialogAnswer) -> Void)
}

// MARK: - DialogPresenter

/// Shows the dialogs of a window, or those of ``Desktop``, one at a time, whether they choose files, print or ask.
@MainActor
final class DialogPresenter {
    /// Creates the platform's file dialog. Tests replace it, so that no dialog is shown.
    var makeDialog: (FileDialogRequest) -> any PlatformFileDialog = { NativeFileDialog($0) }
    /// Creates the platform's print dialog for the given window. Tests replace it, so that nothing is printed.
    var makePrintDialog: (PrintDialog, Window) -> any PlatformPrintDialog = { NativePrintDialog($0, owner: $1) }
    /// Creates the platform's modal dialog. Tests replace it, so that no dialog is shown.
    var makeModalDialog: (ModalDialogRequest) -> any PlatformModalDialog = { NativeModalDialog($0) }
    /// The dialog being shown.
    private var current: any PlatformDialog?

    /// Shows a file dialog over `window`, or on its own if there's none, and waits for the user.
    ///
    /// A dialog asked for while another is shown is ignored, with a warning that names `owner`. Cancelling the task
    /// dismisses the dialog.
    ///
    /// - Returns: The URLs the user chose, or none if the dialog was cancelled, dismissed or ignored.
    func present(_ request: FileDialogRequest, on window: NativeWindow?, owner: String) async -> [URL] {
        await show(
            what: "a file dialog",
            owner: owner,
            ignored: []
        ) {
            let dialog = makeDialog(request)
            return (dialog, { dialog.run(on: window, completion: $0) })
        }
    }

    /// Shows a print dialog over the native window of `owner`, prints, and waits for the outcome.
    ///
    /// A dialog asked for while another is shown is ignored, with a warning. Cancelling the task dismisses the dialog.
    ///
    /// - Returns: The outcome; ``PrintOutcome/cancelled`` if the dialog was cancelled, dismissed or ignored.
    func present(_ dialog: PrintDialog, on window: NativeWindow, owner: Window) async -> PrintOutcome {
        await show(
            what: "a print dialog",
            owner: "\(type(of: owner))",
            ignored: .cancelled
        ) {
            let native = makePrintDialog(dialog, owner)
            return (native, { native.run(on: window, completion: $0) })
        }
    }

    /// Shows a modal dialog over `window` and waits for the user.
    ///
    /// A dialog asked for while another is shown is ignored, with a warning that names `owner`. Cancelling the task
    /// dismisses the dialog.
    ///
    /// - Returns: The button the user chose, if any, and the texts of the fields; ``ModalDialogAnswer/dismissed`` if
    /// the dialog wasn't shown.
    func present(_ request: ModalDialogRequest, on window: NativeWindow, owner: String) async -> ModalDialogAnswer {
        await show(
            what: "a modal dialog",
            owner: owner,
            ignored: .dismissed
        ) {
            let dialog = makeModalDialog(request)
            return (dialog, { dialog.run(on: window, completion: $0) })
        }
    }

    /// Dismisses the dialog being shown, if there's one, as if the user had cancelled it.
    func cancel() {
        current?.cancel()
    }

    /// Makes a dialog and the function that starts it with `make`, unless one is shown or the task is cancelled, starts
    /// it, and waits for its answer; `ignored` is the answer otherwise. `what` and `owner` name the dialog and its
    /// owner in the warning.
    private func show<Answer: Sendable>(
        what: String,
        owner: String,
        ignored: Answer,
        make: () -> (any PlatformDialog, (@escaping @MainActor (Answer) -> Void) -> Void)
    ) async -> Answer {
        guard current == nil else {
            SDLogger.swiftDuet.warning("\(owner) ignored \(what), because it's already showing a dialog")
            return ignored
        }
        guard !Task.isCancelled else {
            return ignored
        }
        let (dialog, start) = make()
        current = dialog
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                start { [weak self] answer in
                    if self?.current === dialog {
                        self?.current = nil
                    }
                    continuation.resume(returning: answer)
                }
            }
        } onCancel: {
            Task { @MainActor in
                dialog.cancel()
            }
        }
    }
}
