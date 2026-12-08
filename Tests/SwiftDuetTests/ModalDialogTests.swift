@testable import SwiftDuet
import AppKit
import Foundation
import Testing

/// A modal dialog that is never shown: the test answers it.
@MainActor
final class FakeModalDialog: PlatformModalDialog {
    let request: ModalDialogRequest
    private(set) var window: NativeWindow?
    private(set) var wasCancelled = false
    private var completion: (@MainActor (ModalDialogAnswer) -> Void)?

    init(_ request: ModalDialogRequest) {
        self.request = request
    }

    func run(on window: NativeWindow, completion: @escaping @MainActor (ModalDialogAnswer) -> Void) {
        self.window = window
        self.completion = completion
    }

    func cancel() {
        wasCancelled = true
        end(.dismissed)
    }

    /// Ends the dialog as if the user had chosen the button `index`, with `text` in the field.
    func choose(_ index: Int, text: String = "") {
        end(ModalDialogAnswer(button: index, text: text))
    }

    /// Ends the dialog with `answer`.
    private func end(_ answer: ModalDialogAnswer) {
        let completion = completion
        self.completion = nil
        completion?(answer)
    }
}

/// The modal dialogs that a presenter would have shown.
@MainActor
final class FakeModalDialogs {
    private(set) var shown: [FakeModalDialog] = []

    /// Makes `presenter` create fake modal dialogs from now on.
    init(replacingThoseOf presenter: DialogPresenter) {
        presenter.makeModalDialog = { request in
            let dialog = FakeModalDialog(request)
            self.shown.append(dialog)
            return dialog
        }
    }

    /// Waits for the dialog number `index`, or fails if it isn't shown in time.
    func dialog(_ index: Int = 0) async throws -> FakeModalDialog {
        let deadline = Date.now.addingTimeInterval(20)
        while shown.count <= index, Date.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        return try #require(index < shown.count ? shown[index] : nil, "the dialog was not shown")
    }
}

/// What the actions of a dialog did, in order.
@MainActor
final class ActionLog {
    var entries: [String] = []
}

@MainActor
@Suite(.serialized)
struct ModalDialogTests {
    /// An attached, hidden window.
    private func attachedWindow() -> Window {
        Desktop.shared.terminatesAfterLastWindowClosed = false
        let window = LoggingWindow("window", log: CloseLog())
        Desktop.shared.attach(window)
        return window
    }

    /// Shows `dialog` over the hidden `window` through its presenter, which `Window.present(_:)` would only do for a
    /// visible window, and runs its actions.
    private func present(_ dialog: ModalDialog, over window: Window) async throws {
        let native = try #require(window.native)
        await dialog.present(through: window.dialogs, on: native, owner: "\(type(of: window))")
    }

    /// A dialog whose actions, `beforeAnyAction` included, add their names and what they receive to `log`.
    private func dialog(
        _ log: ActionLog,
        input: ModalDialogInput = .none,
        actions titles: [String],
        cancel: Set<String> = []
    ) -> ModalDialog {
        .init(
            message: ModalDialogMessage("Title", "Message"),
            input: input,
            beforeAnyAction: { log.entries.append("before") },
            actions: titles.map { title in
                ModalDialogAction(title) { value in
                    log.entries.append("\(title) \(value.map { "\($0)" } ?? "nil")")
                }
                .cancel(cancel.contains(title))
            }
        )
    }

    /// Runs `body` handling programming errors as in release builds, and returns the errors reported.
    private func recording(_ body: () async throws -> Void) async rethrows -> [String] {
        let recorder = ProgrammingErrorRecorder()
        try await ProgrammingErrors.$recorder.withValue(recorder, operation: body)
        return recorder.messages
    }

    // MARK: Presets and modifiers

    @Test func anAcknowledgementHasOneButtonThatIsntTheCancelAction() {
        let dialog = ModalDialog.acknowledgement(title: "Saved", message: "The album was saved.", okButtonTitle: "Fine")
        #expect(dialog.message == ModalDialogMessage("Saved", "The album was saved."))
        #expect(dialog.input == .none)
        #expect(dialog.actions.map(\.title) == ["Fine"])
        #expect(dialog.cancelIndex == nil)
    }

    @Test func aBinaryOptionHasTheSecondaryAsItsCancelActionAndThePrimaryLast() {
        let dialog = ModalDialog.binaryOption(message: "Leave?", primaryTitle: "Leave")
        #expect(dialog.actions.map(\.title) == ["Cancel", "Leave"])
        #expect(dialog.actions.map(\.isCancel) == [true, false])
        #expect(dialog.cancelIndex == 0)
    }

    @Test func theCancelModifierLeavesTheOriginalUnchanged() {
        let original = ModalDialogAction("Keep")
        #expect(original.cancel().isCancel)
        #expect(!original.cancel().cancel(false).isCancel)
        #expect(!original.isCancel)
    }

    // MARK: Answers

    @Test func theChosenButtonRunsBeforeAnyActionAndThenItsAction() async throws {
        let window = attachedWindow()
        defer { window.close() }
        let dialogs = FakeModalDialogs(replacingThoseOf: window.dialogs)
        let log = ActionLog()

        async let presented: Void = present(dialog(log, actions: ["Keep", "Delete"], cancel: ["Keep"]), over: window)
        let shown = try await dialogs.dialog()
        #expect(shown.window === window.native)
        #expect(shown.request == ModalDialogRequest(
            title: "Title",
            message: "Message",
            input: .none,
            initialText: "",
            buttons: ["Keep", "Delete"],
            cancelIndex: 0
        ))
        shown.choose(1)
        try await presented
        #expect(log.entries == ["before", "Delete nil"])
    }

    @Test func anEmptyTitleIsTheDesktopsDefaultDialogTitle() async throws {
        let window = attachedWindow()
        defer { window.close() }
        let dialogs = FakeModalDialogs(replacingThoseOf: window.dialogs)
        let original = Desktop.shared.defaultDialogTitle
        defer { Desktop.shared.defaultDialogTitle = original }
        #expect(original == "Dialog")

        for (index, (title, shown)) in [("", "Dialog"), ("Saved", "Saved"), ("", "Clicker")].enumerated() {
            if shown == "Clicker" {
                Desktop.shared.defaultDialogTitle = "Clicker"
            }
            async let presented: Void = present(.acknowledgement(title: title, message: "Message"), over: window)
            let dialog = try await dialogs.dialog(index)
            #expect(dialog.request.title == shown)
            dialog.choose(0)
            try await presented
        }
    }

    @Test func aTextInputGivesTheActionsTheText() async throws {
        let window = attachedWindow()
        defer { window.close() }
        let dialogs = FakeModalDialogs(replacingThoseOf: window.dialogs)
        let log = ActionLog()

        async let presented: Void = present(dialog(log, input: .text("Album"), actions: ["Rename"]), over: window)
        let shown = try await dialogs.dialog()
        #expect(shown.request.input == .text("Album"))
        #expect(shown.request.initialText == "Album")
        shown.choose(0, text: "Holidays")
        try await presented
        #expect(log.entries == ["before", "Rename Holidays"])
    }

    @Test func aNumberInputGivesTheActionsTheNumberOrNil() async throws {
        let window = attachedWindow()
        defer { window.close() }
        let dialogs = FakeModalDialogs(replacingThoseOf: window.dialogs)
        let log = ActionLog()

        let answers: [(ModalDialogInput, String, String)] = [
            (.integer(7), "42", "OK 42"),
            (.integer(), "4.5", "OK nil"),
            (.double(), " 2.5 ", "OK 2.5"),
            (.double(1), "", "OK nil"),
        ]
        for (index, (input, text, entry)) in answers.enumerated() {
            log.entries = []
            async let presented: Void = present(dialog(log, input: input, actions: ["OK"]), over: window)
            try await dialogs.dialog(index).choose(0, text: text)
            try await presented
            #expect(log.entries == ["before", entry])
        }
    }

    // MARK: Inputs

    @Test func theFieldStartsWithTheValueOrEmpty() {
        #expect(ModalDialogInput.none.initialText == "")
        #expect(ModalDialogInput.text().initialText == "")
        #expect(ModalDialogInput.text("Holidays").initialText == "Holidays")
        #expect(ModalDialogInput.integer().initialText == "")
        #expect(ModalDialogInput.integer(-1234).initialText == "-1234")
        #expect(ModalDialogInput.double().initialText == "")
        let separator = Locale.current.decimalSeparator ?? "."
        #expect(ModalDialogInput.double(1234.5).initialText == "1234\(separator)5")
    }

    @Test(arguments: [0, 1234.5, -0.1, 3.141592653589793, 1e20, 1.5e-30])
    func aDoubleIsReadBackAsItWasWritten(number: Double) {
        let input = ModalDialogInput.double(number)
        #expect(input.value(of: input.initialText) as? Double == number)
    }

    @Test func theTextIsReadAsTheInputsType() {
        #expect(ModalDialogInput.none.value(of: "text") == nil)
        #expect(ModalDialogInput.text().value(of: " a b ") as? String == " a b ")
        #expect(ModalDialogInput.integer().value(of: " 12 ") as? Int == 12)
        #expect(ModalDialogInput.integer().value(of: "1.0") == nil)
        #expect(ModalDialogInput.integer().value(of: "") == nil)
        #expect(ModalDialogInput.integer().value(of: "99999999999999999999") == nil)
        #expect(ModalDialogInput.double().value(of: "2.5") as? Double == 2.5)
        #expect(ModalDialogInput.double().value(of: "inf") == nil)
        #expect(ModalDialogInput.double().value(of: "two") == nil)
        let separator = Locale.current.decimalSeparator ?? "."
        #expect(ModalDialogInput.double().value(of: "2\(separator)5") as? Double == 2.5)
    }

    @Test func closingTheWindowRunsTheCancelAction() async throws {
        let window = attachedWindow()
        let dialogs = FakeModalDialogs(replacingThoseOf: window.dialogs)
        let log = ActionLog()

        async let presented: Void = present(dialog(log, actions: ["Keep", "Delete"], cancel: ["Keep"]), over: window)
        let shown = try await dialogs.dialog()
        window.close()
        try await presented
        #expect(shown.wasCancelled)
        #expect(log.entries == ["before", "Keep nil"])
    }

    @Test func aDismissedDialogWithoutACancelActionRunsNothing() async throws {
        let window = attachedWindow()
        let dialogs = FakeModalDialogs(replacingThoseOf: window.dialogs)
        let log = ActionLog()

        async let presented: Void = present(dialog(log, actions: ["Keep", "Delete"]), over: window)
        let shown = try await dialogs.dialog()
        #expect(shown.request.cancelIndex == nil)
        window.close()
        try await presented
        #expect(log.entries.isEmpty)
    }

    @Test func cancellingTheTaskDismissesTheDialog() async throws {
        let window = attachedWindow()
        defer { window.close() }
        let dialogs = FakeModalDialogs(replacingThoseOf: window.dialogs)
        let log = ActionLog()
        let native = try #require(window.native)
        let modal = dialog(log, actions: ["Keep", "Delete"], cancel: ["Keep"])

        let task = Task { await modal.present(through: window.dialogs, on: native, owner: "window") }
        let shown = try await dialogs.dialog()
        task.cancel()
        await task.value
        #expect(shown.wasCancelled)
        #expect(log.entries == ["before", "Keep nil"])
    }

    @Test func aWindowShowsOneDialogAtATimeOfAnyKind() async throws {
        let window = attachedWindow()
        defer { window.close() }
        let files = FakeFileDialogs(replacingThoseOf: window.dialogs)
        let modals = FakeModalDialogs(replacingThoseOf: window.dialogs)
        let log = ActionLog()

        async let file = window.present(.openFile)
        let fileDialog = try await files.dialog()
        try await present(dialog(log, actions: ["Keep", "Delete"], cancel: ["Keep"]), over: window)
        #expect(modals.shown.isEmpty)
        #expect(log.entries == ["before", "Keep nil"])
        fileDialog.choose([])
        #expect(await file == nil)

        log.entries = []
        async let presented: Void = present(dialog(log, actions: ["OK"]), over: window)
        let modal = try await modals.dialog()
        #expect(await window.present(.openFile) == nil)
        #expect(files.shown.count == 1)
        modal.choose(0)
        try await presented
        #expect(log.entries == ["before", "OK nil"])
    }

    // MARK: Programming errors

    @Test func severalCancelActionsAreAProgrammingErrorThatLeavesNone() async throws {
        let window = attachedWindow()
        let dialogs = FakeModalDialogs(replacingThoseOf: window.dialogs)
        let log = ActionLog()

        let messages = try await recording {
            async let presented: Void = present(
                dialog(log, actions: ["Keep", "Later", "Delete"], cancel: ["Keep", "Later"]),
                over: window
            )
            let shown = try await dialogs.dialog()
            #expect(shown.request.cancelIndex == nil)
            window.close()
            try await presented
        }
        #expect(messages.count == 1)
        #expect(log.entries.isEmpty)
    }

    @Test func aDialogWithoutActionsIsAProgrammingErrorAndIsntShown() async throws {
        let window = attachedWindow()
        defer { window.close() }
        let dialogs = FakeModalDialogs(replacingThoseOf: window.dialogs)

        let messages = try await recording {
            try await present(ModalDialog(message: ModalDialogMessage("", ""), input: .none, actions: []), over: window)
        }
        #expect(messages.count == 1)
        #expect(dialogs.shown.isEmpty)
    }

    @Test func presentingFromAHiddenOrDetachedWindowIsAProgrammingErrorThatRunsTheCancelAction() async {
        let hidden = attachedWindow()
        defer { hidden.close() }
        let detached = LoggingWindow("detached", log: CloseLog())
        for window in [hidden, detached] {
            let dialogs = FakeModalDialogs(replacingThoseOf: window.dialogs)
            let log = ActionLog()
            let messages = await recording {
                await window.present(dialog(log, actions: ["Keep", "Delete"], cancel: ["Keep"]))
            }
            #expect(messages.count == 1)
            #expect(dialogs.shown.isEmpty)
            #expect(log.entries == ["before", "Keep nil"])
        }
    }

    // MARK: The macOS alert

    @Test func theAlertPutsThePrimaryButtonFirstWithReturnAndNoButtonWithEscape() {
        let request = ModalDialogRequest(
            title: "Save the changes?",
            message: "They're lost otherwise.",
            input: .none,
            initialText: "",
            buttons: ["Cancel", "Don't Save", "Save"],
            cancelIndex: 0
        )
        let dialog = NativeModalDialog(request)
        #expect(dialog.alert.messageText == "Save the changes?")
        #expect(dialog.alert.informativeText == "They're lost otherwise.")
        #expect(dialog.alert.buttons.map(\.title) == ["Save", "Don't Save", "Cancel"])
        #expect(dialog.alert.buttons[0].keyEquivalent == "\r")
        #expect(!dialog.alert.buttons.contains { $0.keyEquivalent == "\u{1b}" })
        #expect(dialog.escapeButton == 2)
        #expect(dialog.alert.accessoryView == nil)
        #expect(dialog.textField == nil)
    }

    @Test func theAlertAnswersWithTheActionOfTheButton() {
        let request = ModalDialogRequest(
            title: "",
            message: "",
            input: .text("Album"),
            initialText: "Album",
            buttons: ["Cancel", "Rename"],
            cancelIndex: nil
        )
        let dialog = NativeModalDialog(request)
        #expect(dialog.escapeButton == nil)
        let field = try? #require(dialog.textField)
        #expect(dialog.alert.accessoryView === field)
        #expect(field?.stringValue == "Album")
        field?.stringValue = "Holidays"
        #expect(dialog.answer(for: .alertFirstButtonReturn) == ModalDialogAnswer(button: 1, text: "Holidays"))
        #expect(dialog.answer(for: .alertSecondButtonReturn) == ModalDialogAnswer(button: 0, text: "Holidays"))
        #expect(dialog.answer(for: .abort) == ModalDialogAnswer(button: nil, text: "Holidays"))
    }
}
