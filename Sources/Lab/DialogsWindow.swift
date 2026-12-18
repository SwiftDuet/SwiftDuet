import Foundation
import SwiftDuet

/// A text field of a modal dialog presented from the page.
struct LabField: Codable {
    /// Label displayed above the field, or empty for none.
    var title: String
    /// Initial text populated when the dialog opens.
    var initialValue: String
    /// Whether characters are masked.
    var hideCharacters: Bool
}

/// Demonstration window for testing modal dialogs, file dialogs, and printing.
///
/// Events such as actions running or ignored dialogs are appended to ``events`` and shown on the page.
@Exposed("Web/DialogsWindow.js")
final class DialogsWindow: Window {
    /// Logged events in chronological order.
    @Tell var events: [String] = []
    /// Fallback title used for modal dialogs with an empty title (`StandardTexts/dialogTitle`).
    @Tell var dialogTitle = ""
    /// Whether ``Desktop/standardTexts`` currently uses the lab's Portuguese strings instead of the platform's English
    /// defaults.
    @Tell var standardTextsArePortuguese = false

    /// HTML page hosting the dialog controls and event log.
    override var page: any Page {
        LocalPage(index: Bundle.module.url(forResource: "index", withExtension: "html")!)
    }

    /// Creates the window.
    init() {
        super.init(title: "SwiftDuet Lab: Dialogs", size: Size(width: 760, height: 720))
        dialogTitle = Desktop.shared.standardTexts.dialogTitle
    }

    /// Appends a timestamped event, retaining only the most recent 200 entries.
    private func log(_ event: String) {
        let time = Date.now.formatted(date: .omitted, time: .standard)
        events.append("\(time)  \(event)")
        if events.count > 200 {
            events.removeFirst(events.count - 200)
        }
    }

    /// Clears the event log.
    @Invocable func clearEvents() {
        events = []
    }

    // MARK: Modal dialogs

    /// Presents a modal dialog configured from the page.
    ///
    /// - Parameters:
    ///   - title: Dialog title, or empty to fall back to ``StandardTexts/dialogTitle``.
    ///   - message: Dialog body message.
    ///   - fields: Text input fields, in display order.
    ///   - buttons: Button titles in order; the last button is the primary action.
    ///   - cancelIndex: Index of the cancel action button, or `nil` for none.
    ///   - runsBeforeAnyAction: Whether to attach a `beforeAnyAction` callback that logs when invoked.
    ///   - presentAfter: Delay in seconds before presenting, allowing the window to be hidden or minimised beforehand.
    ///   - dismissAfter: Delay in seconds after which the presenting task is cancelled, or `nil` to keep it open.
    ///   - presentsTwice: Whether to attempt presenting a second dialog while the first is active (which should be
    /// ignored).
    @Invocable(arguments: .object)
    func presentModalDialog(
        title: String,
        message: String,
        fields: [LabField],
        buttons: [String],
        cancelIndex: Int?,
        runsBeforeAnyAction: Bool,
        presentAfter: Double,
        dismissAfter: Double?,
        presentsTwice: Bool
    ) {
        let actions = buttons.enumerated().map { index, button in
            ModalDialogAction(button) { [weak self] values in
                self?.log("Action “\(button)” ran, with \(values)")
            }
            .cancel(index == cancelIndex)
        }
        let dialog = ModalDialog(
            message: ModalDialogMessage(title, message),
            inputs: fields.map { ModalDialogField(
                $0.title,
                initialValue: $0.initialValue,
                hideCharacters: $0.hideCharacters
            ) },
            beforeAnyAction: { [weak self] in
                if runsBeforeAnyAction {
                    self?.log("beforeAnyAction ran")
                }
            },
            actions: actions
        )
        present(dialog, named: title, after: presentAfter, dismissAfter: dismissAfter)
        if presentsTwice {
            present(dialog, named: "\(title) (the second)", after: presentAfter + 0.5, dismissAfter: nil)
        }
    }

    /// Presents a ``ModalDialog/acknowledgement(title:message:okButtonTitle:)`` alert.
    @Invocable func presentAcknowledgement(title: String, message: String) {
        let dialog = ModalDialog.acknowledgement(title: title, message: message)
        present(dialog, named: title, after: 0, dismissAfter: nil)
    }

    /// Presents a ``ModalDialog/binaryOption(title:message:beforeAnyAction:secondaryTitle:secondaryAction:primaryTitle:primaryAction:)``
    /// whose callbacks log to ``events``.
    @Invocable func presentBinaryOption(title: String, message: String) {
        let dialog = ModalDialog.binaryOption(
            title: title,
            message: message,
            beforeAnyAction: { [weak self] in self?.log("beforeAnyAction ran") },
            secondaryAction: { [weak self] values in self?.log("The secondary action ran, with \(values)") },
            primaryAction: { [weak self] values in self?.log("The primary action ran, with \(values)") }
        )
        present(dialog, named: title, after: 0, dismissAfter: nil)
    }

    // MARK: Standard texts

    /// Switches ``Desktop/standardTexts`` between the lab's Portuguese strings and the default English strings
    /// (preserving
    /// ``StandardTexts/dialogTitle``), and rebuilds the menu bar.
    @Invocable func setStandardTextsInPortuguese(_ isPortuguese: Bool) {
        var texts = isPortuguese ? Self.portugueseTexts : StandardTexts()
        texts.dialogTitle = Desktop.shared.standardTexts.dialogTitle
        Desktop.shared.standardTexts = texts
        Desktop.shared.updateMenuBar()
        standardTextsArePortuguese = isPortuguese
        log(isPortuguese ? "The standard texts are in Portuguese" : "The standard texts are the platform's, in English")
    }

    /// Sets ``StandardTexts/dialogTitle``.
    @Invocable func setDialogTitle(_ title: String) {
        Desktop.shared.standardTexts.dialogTitle = title
        dialogTitle = title
        log("The dialog title is “\(title)”")
    }

    /// European Portuguese standard texts, including macOS's application-specific Quit title.
    private static var portugueseTexts: StandardTexts {
        let name = ProcessInfo.processInfo.processName
        var texts = StandardTexts()
        texts.about = "&Acerca do \(name)"
        texts.settings = "Defi&nições…"
        texts.hide = "&Ocultar \(name)"
        #if os(macOS)
            texts.quit = "&Sair do \(name)"
        #else
            texts.quit = "&Sair"
        #endif
        texts.services = "Serviços"
        texts.hideOthers = "Ocultar outras"
        texts.showAll = "Mostrar todas"
        texts.undo = "&Desfazer"
        texts.redo = "&Refazer"
        texts.cut = "Cor&tar"
        texts.copy = "&Copiar"
        texts.paste = "C&olar"
        texts.delete = "&Apagar"
        texts.selectAll = "&Selecionar tudo"
        texts.close = "&Fechar"
        texts.minimize = "Minimizar"
        texts.zoom = "Zoom"
        texts.toggleFullScreen = "Entrar em ecrã completo"
        texts.bringAllToFront = "Passar tudo para a frente"
        texts.fileMenu = "&Ficheiro"
        texts.editMenu = "&Editar"
        texts.windowMenu = "&Janela"
        texts.helpMenu = "Aj&uda"
        texts.okButton = "OK"
        texts.cancelButton = "Cancelar"
        return texts
    }

    /// Presents `dialog` after `delay` seconds, optionally cancelling the presenting task after `dismissAfter` seconds,
    /// logging lifecycle events under `name`.
    private func present(_ dialog: ModalDialog, named name: String, after delay: Double, dismissAfter: Double?) {
        let name = name.isEmpty ? "(no title)" : name
        let task = Task {
            if delay > 0 {
                log("“\(name)” will be presented in \(delay.formatted()) s")
                try? await Task.sleep(nanoseconds: UInt64(delay * 1e9))
            }
            log("Presenting “\(name)”")
            await present(dialog)
            log("present(_:) of “\(name)” returned")
        }
        if let dismissAfter {
            Task {
                try? await Task.sleep(nanoseconds: UInt64(max(0, delay + dismissAfter) * 1e9))
                log("Cancelling the task of “\(name)”")
                task.cancel()
            }
        }
    }

    // MARK: File dialogs

    /// Shows an open-file dialog.
    @Invocable func openFile() {
        Task {
            let url = await present(.openFile.title("Open a file"))
            log("openFile: \(url?.path ?? "nil")")
        }
    }

    /// Shows a multi-file open dialog.
    @Invocable func openFiles() {
        Task {
            let urls = await present(.openFiles.title("Open files"))
            log("openFiles: \(urls.isEmpty ? "none" : urls.map(\.path).joined(separator: ", "))")
        }
    }

    /// Shows a directory picker dialog.
    @Invocable func openDirectory() {
        Task {
            let url = await present(.openDirectory.title("Open a directory"))
            log("openDirectory: \(url?.path ?? "nil")")
        }
    }

    /// Shows a save-file dialog.
    @Invocable func saveFile() {
        Task {
            let text = FileType("Text", extensions: ["txt"])
            let url = await present(.saveFile(name: "Notes.txt").title("Save a file").types([text]))
            log("saveFile: \(url?.path ?? "nil")")
        }
    }

    // MARK: Printing

    /// Prints a short page.
    @Invocable func printPage() {
        let page = LiteralPage(html: """
        <!doctype html>
        <title>SwiftDuet Lab</title>
        <h1>SwiftDuet Lab</h1>
        <p>A page printed from the lab, at \(Date.now.formatted()).</p>
        """)
        Task {
            let outcome = await present(.print(.page(page)))
            log("print: \(outcome)")
        }
    }
}
