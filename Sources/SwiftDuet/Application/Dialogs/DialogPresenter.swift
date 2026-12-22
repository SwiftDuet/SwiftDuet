import Foundation

// MARK: - PlatformDialog

/// Platform dialog abstraction managed by ``DialogPresenter`` (file chooser, print dialog, share sheet, or modal
/// alert).
@MainActor
protocol PlatformDialog: AnyObject, Sendable {
    /// Dismisses the dialog programmatically as cancelled (no-op if already finished).
    func cancel()
}

// MARK: - PlatformFileDialog

/// Platform file/directory chooser interface implemented by each backend's `NativeFileDialog`.
@MainActor
protocol PlatformFileDialog: PlatformDialog {
    /// Presents the file dialog over `window` (or standalone if `nil`), invoking `completion` once when dismissed.
    func run(on window: NativeWindow?, completion: @escaping @MainActor ([URL]) -> Void)
}

// MARK: - PlatformPrintDialog

/// Platform print dialog and print execution interface implemented by each backend's `NativePrintDialog`.
@MainActor
protocol PlatformPrintDialog: PlatformDialog {
    /// Prepares the document, shows the print dialog over `window` (if configured), prints, and invokes `completion`
    /// once with the outcome.
    func run(on window: NativeWindow, completion: @escaping @MainActor (PrintOutcome) -> Void)
}

// MARK: - PlatformShareSheet

/// Platform share sheet interface implemented by each backend's `NativeShareSheet`.
@MainActor
protocol PlatformShareSheet: PlatformDialog {
    /// Shows the sheet over `window` (unminimising if needed), invoking `completion` once with the outcome.
    func run(on window: NativeWindow, completion: @escaping @MainActor (ShareOutcome) -> Void)
}

// MARK: - PlatformModalDialog

/// Platform modal alert/input dialog interface implemented by each backend's `NativeModalDialog`.
@MainActor
protocol PlatformModalDialog: PlatformDialog {
    /// Presents the dialog over `window` (unminimising if needed), invoking `completion` once when dismissed;
    /// ``cancel()`` completes with `button: nil`.
    func run(on window: NativeWindow, completion: @escaping @MainActor (ModalDialogAnswer) -> Void)
}

// MARK: - DialogPresenter

/// Serialises file, print, share, and modal dialog presentation for a window or ``Desktop`` (showing one at a time).
@MainActor
final class DialogPresenter {
    /// Factory constructing the platform file dialog (replaced in tests).
    var makeDialog: (FileDialogRequest) -> any PlatformFileDialog = { NativeFileDialog($0) }
    /// Factory constructing the platform print dialog for a window (replaced in tests).
    var makePrintDialog: (PrintDialog, Window) -> any PlatformPrintDialog = { NativePrintDialog($0, owner: $1) }
    /// Factory constructing the platform share sheet for a window (replaced in tests).
    var makeShareSheet: (ShareSheet, Window) -> any PlatformShareSheet = { NativeShareSheet($0, owner: $1) }
    /// Factory constructing the platform modal dialog (replaced in tests).
    var makeModalDialog: (ModalDialogRequest) -> any PlatformModalDialog = { NativeModalDialog($0) }
    /// Currently presented dialog, if any.
    private var current: any PlatformDialog?

    /// Presents a file dialog over `window` (or standalone when `nil`) and awaits selected URLs.
    ///
    /// Concurrent presentations while another dialog is open log a warning naming `owner` and return `[]`. Cancelling
    /// the awaiting task dismisses the dialog.
    ///
    /// - Returns: Selected URLs, or `[]` if cancelled, dismissed, or ignored.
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

    /// Presents a print dialog over `owner`'s native window, prints the document, and awaits the outcome.
    ///
    /// Concurrent presentations log a warning and return ``PrintOutcome/cancelled``. Cancelling the awaiting task
    /// dismisses the dialog.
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

    /// Presents a share sheet over `owner`'s native window and awaits the outcome.
    ///
    /// Concurrent presentations log a warning and return ``ShareOutcome/cancelled``. Cancelling the awaiting task
    /// dismisses the sheet where the system allows it, and stops waiting for it everywhere.
    func present(_ sheet: ShareSheet, on window: NativeWindow, owner: Window) async -> ShareOutcome {
        await show(
            what: "a share sheet",
            owner: "\(type(of: owner))",
            ignored: .cancelled
        ) {
            let native = makeShareSheet(sheet, owner)
            return (native, { native.run(on: window, completion: $0) })
        }
    }

    /// Presents a modal dialog over `window` and awaits the user's response.
    ///
    /// Concurrent presentations log a warning naming `owner` and return ``ModalDialogAnswer/dismissed``. Cancelling the
    /// awaiting task dismisses the dialog.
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

    /// Dismisses the currently presented dialog, if any, as if the user had cancelled it.
    func cancel() {
        current?.cancel()
    }

    /// Presents a dialog created by `make` and awaits its result, returning `ignored` if another dialog is already open
    /// or the task is cancelled. `what` and `owner` describe the dialog and its owner in the warning log.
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
