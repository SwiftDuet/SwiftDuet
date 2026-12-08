import Foundation
import SwiftDuet

/// The window in which to try the dialogs: modal dialogs made in the page, file dialogs and printing.
///
/// Everything that happens, such as an action running or a dialog being ignored, is added to ``events``, which the page
/// shows.
@Exposed("Web/DialogsWindow.js")
final class DialogsWindow: Window {
    /// What happened, the latest last.
    @Tell var events: [String] = []
    /// The title of the modal dialogs whose own title is empty.
    @Tell var defaultDialogTitle = ""

    /// The page with the controls and the events.
    override var page: any Page {
        LocalPage(index: Bundle.module.url(forResource: "index", withExtension: "html")!)
    }

    /// Creates the window.
    init() {
        super.init(title: "SwiftDuet Lab", size: Size(width: 760, height: 720))
        defaultDialogTitle = Desktop.shared.defaultDialogTitle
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
    ///   - title: The title; empty for ``Desktop/defaultDialogTitle``.
    ///   - message: The message.
    ///   - input: The kind of input: `none`, `text`, `integer` or `double`.
    ///   - initialValue: The field's value when the dialog opens, as Swift reads the input's type, or `nil` for an
    /// empty field.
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
        input: String,
        initialValue: String?,
        buttons: [String],
        cancelIndex: Int?,
        runsBeforeAnyAction: Bool,
        presentAfter: Double,
        dismissAfter: Double?,
        presentsTwice: Bool
    ) {
        let actions = buttons.enumerated().map { index, button in
            ModalDialogAction(button) { [weak self] value in
                self?.log("Action “\(button)” ran, with \(Self.describe(value))")
            }
            .cancel(index == cancelIndex)
        }
        let dialog = ModalDialog(
            message: ModalDialogMessage(title, message),
            input: Self.input(input, initialValue: initialValue),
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
            secondaryAction: { [weak self] _ in self?.log("The secondary action ran") },
            primaryAction: { [weak self] _ in self?.log("The primary action ran") }
        )
        present(dialog, named: title, after: 0, dismissAfter: nil)
    }

    /// Sets ``Desktop/defaultDialogTitle``.
    @Invocable func setDefaultDialogTitle(_ title: String) {
        Desktop.shared.defaultDialogTitle = title
        defaultDialogTitle = title
        log("The default dialog title is “\(title)”")
    }

    /// Presents `dialog` after `delay` seconds, and cancels the task after `dismissAfter` seconds, if given, logging
    /// what happens; `name` names it in the events.
    private func present(_ dialog: ModalDialog, named name: String, after delay: Double, dismissAfter: Double?) {
        let name = name.isEmpty ? "(no title)" : name
        let task = Task {
            if delay > 0 {
                log("“\(name)” will be presented in \(delay.formatted()) s")
                try? await Task.sleep(for: .seconds(delay))
            }
            log("Presenting “\(name)”")
            await present(dialog)
            log("present(_:) of “\(name)” returned")
        }
        if let dismissAfter {
            Task {
                try? await Task.sleep(for: .seconds(delay + dismissAfter))
                log("Cancelling the task of “\(name)”")
                task.cancel()
            }
        }
    }

    /// The input of `kind`, which starts with `initialValue` read as its type.
    private static func input(_ kind: String, initialValue: String?) -> ModalDialogInput {
        switch kind {
        case "text": .text(initialValue)
        case "integer": .integer(initialValue.flatMap { Int($0) })
        case "double": .double(initialValue.flatMap { Double($0) })
        default: .none
        }
    }

    /// How an action's value reads in the events.
    private static func describe(_ value: Any?) -> String {
        switch value {
        case nil: "nil"
        case let text as String: "the String “\(text)”"
        case let .some(other): "\(type(of: other)) \(other)"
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
