import Foundation
import SwiftDuet

/// The window in which to try the dialogs: modal dialogs made in the page, file dialogs and printing.
///
/// Everything that happens, such as an action running or a dialog being ignored, is added to ``events``, which the page
/// shows. A text field of a modal dialog made in the page.
struct LabField: Codable {
    /// The title over the field; empty for none.
    var title: String
    /// The text in the field when the dialog opens.
    var initialValue: String
    /// Whether the field shows dots instead of the characters.
    var hideCharacters: Bool
}

@Exposed("Web/DialogsWindow.js")
final class DialogsWindow: Window {
    /// What happened, the latest last.
    @Tell var events: [String] = []
    /// The title of the modal dialogs whose own title is empty, ``StandardTexts/dialogTitle``.
    @Tell var dialogTitle = ""
    /// Whether ``Desktop/standardTexts`` has the lab's texts in Portuguese, rather than the platform's in English.
    @Tell var standardTextsArePortuguese = false

    /// The page with the controls and the events.
    override var page: any Page {
        LocalPage(index: Bundle.module.url(forResource: "index", withExtension: "html")!)
    }

    /// Creates the window.
    init() {
        super.init(title: "SwiftDuet Lab: Dialogs", size: Size(width: 760, height: 720))
        dialogTitle = Desktop.shared.standardTexts.dialogTitle
    }

    /// Adds an event, with the time, keeping the last 200.
    private func log(_ event: String) {
        let time = Date.now.formatted(date: .omitted, time: .standard)
        events.append("\(time)  \(event)")
        if events.count > 200 {
            events.removeFirst(events.count - 200)
        }
    }

    /// Empties the events.
    @Invocable func clearEvents() {
        events = []
    }

    // MARK: Modal dialogs

    /// Presents a modal dialog made in the page.
    ///
    /// - Parameters:
    ///   - title: The title; empty for ``StandardTexts/dialogTitle``.
    ///   - message: The message.
    ///   - fields: The text fields, in order.
    ///   - buttons: The buttons' titles, in order: the last is the primary one.
    ///   - cancelIndex: The index of the cancel action, or `nil` for none.
    ///   - runsBeforeAnyAction: Whether the dialog has a `beforeAnyAction`, which logs that it ran.
    ///   - presentAfter: The seconds to wait before presenting it, to hide or minimise the window meanwhile.
    ///   - dismissAfter: The seconds after which the task that presented it is cancelled, or `nil` for never.
    ///   - presentsTwice: Whether a second dialog is presented while the first is shown, which the window ignores.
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

    /// Presents a ``ModalDialog/acknowledgement(title:message:okButtonTitle:)``.
    @Invocable func presentAcknowledgement(title: String, message: String) {
        let dialog = ModalDialog.acknowledgement(title: title, message: message)
        present(dialog, named: title, after: 0, dismissAfter: nil)
    }

    /// Presents a ``ModalDialog/binaryOption(title:message:beforeAnyAction:secondaryTitle:secondaryAction:primaryTitle:primaryAction:)``
    /// whose actions log that they ran.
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

    /// Gives ``Desktop/standardTexts`` the lab's texts in Portuguese, or the platform's in English, keeping the dialog
    /// title, and reads the application's menu bar again.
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

    /// The standard texts in European Portuguese, with macOS's Quit, which has the application's name.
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

    /// Presents `dialog` after `delay` seconds, and cancels the task after `dismissAfter` seconds, if given, logging
    /// what happens; `name` names it in the events.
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

    /// Shows a dialog that opens a file.
    @Invocable func openFile() {
        Task {
            let url = await present(.openFile.title("Open a file"))
            log("openFile: \(url?.path ?? "nil")")
        }
    }

    /// Shows a dialog that opens files.
    @Invocable func openFiles() {
        Task {
            let urls = await present(.openFiles.title("Open files"))
            log("openFiles: \(urls.isEmpty ? "none" : urls.map(\.path).joined(separator: ", "))")
        }
    }

    /// Shows a dialog that opens a directory.
    @Invocable func openDirectory() {
        Task {
            let url = await present(.openDirectory.title("Open a directory"))
            log("openDirectory: \(url?.path ?? "nil")")
        }
    }

    /// Shows a dialog that saves a file.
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
