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
    /// The texts of the fields, which the user may change.
    var texts: [String]
    private var completion: (@MainActor (ModalDialogAnswer) -> Void)?

    init(_ request: ModalDialogRequest) {
        self.request = request
        texts = request.fields.map(\.initialValue)
    }

    func run(on window: NativeWindow, completion: @escaping @MainActor (ModalDialogAnswer) -> Void) {
        self.window = window
        self.completion = completion
    }

    func cancel() {
        wasCancelled = true
        end(ModalDialogAnswer(button: nil, texts: texts))
    }

    /// Ends the dialog as if the user had chosen the button `index`, with the fields' ``texts``.
    func choose(_ index: Int) {
        end(ModalDialogAnswer(button: index, texts: texts))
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
        inputs: [ModalDialogField] = [],
        actions titles: [String],
        cancel: Set<String> = []
    ) -> ModalDialog {
        .init(
            message: ModalDialogMessage("Title", "Message"),
            inputs: inputs,
            beforeAnyAction: { log.entries.append("before") },
            actions: titles.map { title in
                ModalDialogAction(title) { values in
                    log.entries.append("\(title) \(values)")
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
        #expect(dialog.inputs.isEmpty)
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
            fields: [],
            buttons: ["Keep", "Delete"],
            cancelIndex: 0
        ))
        shown.choose(1)
        try await presented
        #expect(log.entries == ["before", "Delete []"])
    }

    @Test func anEmptyTitleIsTheDialogTitleOfTheStandardTexts() async throws {
        let window = attachedWindow()
        defer { window.close() }
        let dialogs = FakeModalDialogs(replacingThoseOf: window.dialogs)
        let original = Desktop.shared.standardTexts
        defer { Desktop.shared.standardTexts = original }
        #expect(original.dialogTitle == "Dialog")

        for (index, (title, shown)) in [("", "Dialog"), ("Saved", "Saved"), ("", "Clicker")].enumerated() {
            if shown == "Clicker" {
                Desktop.shared.standardTexts.dialogTitle = "Clicker"
            }
            async let presented: Void = present(.acknowledgement(title: title, message: "Message"), over: window)
            let dialog = try await dialogs.dialog(index)
            #expect(dialog.request.title == shown)
            dialog.choose(0)
            try await presented
        }
    }

    @Test func theActionsReceiveTheTextsOfTheFieldsInTheirOrder() async throws {
        let window = attachedWindow()
        defer { window.close() }
        let dialogs = FakeModalDialogs(replacingThoseOf: window.dialogs)
        let log = ActionLog()
        let fields = [
            ModalDialogField("Name", initialValue: "Album"),
            ModalDialogField(""),
            ModalDialogField("Password", hideCharacters: true),
        ]

        async let presented: Void = present(dialog(log, inputs: fields, actions: ["Rename"]), over: window)
        let shown = try await dialogs.dialog()
        #expect(shown.request.fields == fields)
        #expect(shown.texts == ["Album", "", ""])
        shown.texts = ["Holidays", "2026", "secret"]
        shown.choose(0)
        try await presented
        #expect(log.entries == ["before", #"Rename ["Holidays", "2026", "secret"]"#])
    }

    @Test func theFactoriesHaveNoFields() {
        #expect(ModalDialog.acknowledgement(message: "Saved").inputs.isEmpty)
        #expect(ModalDialog.binaryOption(message: "Leave?").inputs.isEmpty)
        #expect(ModalDialog(message: ModalDialogMessage("", ""), actions: [ModalDialogAction("OK")]).inputs.isEmpty)
    }

    @Test func aDismissedDialogGivesTheCancelActionTheTextsOfTheFields() async throws {
        let window = attachedWindow()
        let dialogs = FakeModalDialogs(replacingThoseOf: window.dialogs)
        let log = ActionLog()
        let fields = [ModalDialogField("Name", initialValue: "Album")]

        async let presented: Void = present(
            dialog(log, inputs: fields, actions: ["Keep", "Rename"], cancel: ["Keep"]),
            over: window
        )
        let shown = try await dialogs.dialog()
        shown.texts = ["Holi"]
        window.close()
        try await presented
        #expect(log.entries == ["before", #"Keep ["Holi"]"#])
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
        #expect(log.entries == ["before", "Keep []"])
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
        #expect(log.entries == ["before", "Keep []"])
    }

    @Test func aWindowShowsOneDialogAtATimeOfAnyKind() async throws {
        let window = attachedWindow()
        defer { window.close() }
        let files = FakeFileDialogs(replacingThoseOf: window.dialogs)
        let modals = FakeModalDialogs(replacingThoseOf: window.dialogs)
        let log = ActionLog()

        async let file = window.present(.openFile)
        let fileDialog = try await files.dialog()
        let fields = [ModalDialogField("Name", initialValue: "Album"), ModalDialogField("Owner")]
        try await present(dialog(log, inputs: fields, actions: ["Keep", "Delete"], cancel: ["Keep"]), over: window)
        #expect(modals.shown.isEmpty)
        #expect(log.entries == ["before", #"Keep ["Album", ""]"#])
        fileDialog.choose([])
        #expect(await file == nil)

        log.entries = []
        async let presented: Void = present(dialog(log, actions: ["OK"]), over: window)
        let modal = try await modals.dialog()
        #expect(await window.present(.openFile) == nil)
        #expect(files.shown.count == 1)
        modal.choose(0)
        try await presented
        #expect(log.entries == ["before", "OK []"])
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
            try await present(ModalDialog(message: ModalDialogMessage("", ""), actions: []), over: window)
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
                await window.present(dialog(
                    log,
                    inputs: [ModalDialogField("Name", initialValue: "Album")],
                    actions: ["Keep", "Delete"],
                    cancel: ["Keep"]
                ))
            }
            #expect(messages.count == 1)
            #expect(dialogs.shown.isEmpty)
            #expect(log.entries == ["before", #"Keep ["Album"]"#])
        }
    }

    // MARK: The macOS alert

    @Test func theAlertPutsThePrimaryButtonFirstWithReturnAndNoButtonWithEscape() {
        let request = ModalDialogRequest(
            title: "Save the changes?",
            message: "They're lost otherwise.",
            fields: [],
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
        #expect(dialog.textFields.isEmpty)
    }

    @Test func returnInAFieldChoosesThePrimaryButtonAndEscapeTheCancelAction() throws {
        let request = ModalDialogRequest(
            title: "Sign in",
            message: "",
            fields: [ModalDialogField("Username"), ModalDialogField("Password", hideCharacters: true)],
            buttons: ["Cancel", "Sign In"],
            cancelIndex: 0
        )
        let dialog = NativeModalDialog(request)
        let none = NSEvent.ModifierFlags()

        // No field is edited: the alert handles Return itself.
        dialog.alert.window.makeFirstResponder(nil)
        #expect(dialog.response(toKey: 36, modifiers: none, characters: "\r") == .ignored)
        #expect(dialog.response(toKey: 53, modifiers: none, characters: "\u{1b}") == .click(1))

        for field in dialog.textFields {
            #expect(dialog.alert.window.makeFirstResponder(field))
            #expect(dialog.response(toKey: 36, modifiers: none, characters: "\r") == .click(0))
            #expect(dialog.response(toKey: 76, modifiers: none, characters: "\u{3}") == .click(0))
            #expect(dialog.response(toKey: 36, modifiers: .command, characters: "\r") == .ignored)
            #expect(dialog.response(toKey: 53, modifiers: none, characters: "\u{1b}") == .click(1))
            #expect(dialog.response(toKey: 47, modifiers: .command, characters: ".") == .click(1))
            #expect(dialog.response(toKey: 0, modifiers: none, characters: "a") == .ignored)
        }

        // While an input method composes text, both keys are the field's; a password field takes none.
        #expect(dialog.alert.window.makeFirstResponder(dialog.textFields[0]))
        let editor = try #require(dialog.alert.window.firstResponder as? NSTextView)
        editor.setMarkedText(
            "か",
            selectedRange: NSRange(location: 1, length: 0),
            replacementRange: NSRange(location: NSNotFound, length: 0)
        )
        #expect(editor.hasMarkedText())
        #expect(dialog.response(toKey: 36, modifiers: none, characters: "\r") == .ignored)
        #expect(dialog.response(toKey: 53, modifiers: none, characters: "\u{1b}") == .ignored)
    }

    @Test func theAlertOfAWindowThatIsntOnTheScreenIsASheetOfOneThatIs() async throws {
        let window = attachedWindow()
        defer { window.close() }
        let native = try #require(window.native)
        #expect(!native.window.isVisible)
        let request = ModalDialogRequest(title: "", message: "", fields: [], buttons: ["OK"], cancelIndex: nil)
        let dialog = NativeModalDialog(request)
        var answers: [ModalDialogAnswer] = []
        dialog.run(on: native) { answers.append($0) }
        let host = try #require(dialog.alert.window.sheetParent)
        #expect(host !== native.window)
        #expect(host.isVisible)

        dialog.cancel()
        #expect(answers == [ModalDialogAnswer(button: nil, texts: [])])
        #expect(!host.isVisible)
    }

    @Test func withoutACancelActionEscapeIsTakenAndChoosesNothing() {
        let request = ModalDialogRequest(
            title: "",
            message: "",
            fields: [],
            buttons: ["Left", "Right"],
            cancelIndex: nil
        )
        let dialog = NativeModalDialog(request)
        #expect(dialog.response(toKey: 53, modifiers: [], characters: "\u{1b}") == .taken)
        #expect(dialog.response(toKey: 36, modifiers: [], characters: "\r") == .ignored)
    }

    @Test func theAlertAnswersWithTheActionOfTheButtonAndTheTextsOfTheFields() throws {
        let request = ModalDialogRequest(
            title: "",
            message: "",
            fields: [
                ModalDialogField("Name", initialValue: "Album"),
                ModalDialogField("", initialValue: "x"),
                ModalDialogField("Password", hideCharacters: true),
            ],
            buttons: ["Cancel", "Rename"],
            cancelIndex: nil
        )
        let dialog = NativeModalDialog(request)
        #expect(dialog.escapeButton == nil)
        #expect(dialog.textFields.map(\.stringValue) == ["Album", "x", ""])
        #expect(dialog.textFields.map { $0 is NSSecureTextField } == [false, false, true])

        let column = try #require(dialog.alert.accessoryView)
        let titles = column.subviews.compactMap { view in
            (view as? NSTextField).flatMap { $0.isEditable ? nil : $0.stringValue }
        }
        #expect(titles == ["Name", "Password"])
        #expect(column.subviews.count == 5)
        #expect(column.frame.width == 260)

        // From the top: each field 8 points under its title, and 12 under the field before it, nothing overlapping.
        let frames = column.subviews.map(\.frame)
        #expect(frames.first?.maxY == column.bounds.maxY)
        #expect(frames.last?.minY == 0)
        let gaps = zip(frames, frames.dropFirst()).map { $0.minY - $1.maxY }
        #expect(gaps == [8, 12, 12, 8])

        // The alert is laid out with its fields before it's shown, so that its icon covers none of them.
        let content = try #require(dialog.alert.window.contentView)
        #expect(column.window === dialog.alert.window)
        let fields = column.convert(column.bounds, to: content)
        #expect(content.bounds.contains(fields))
        #expect(content.subviews.allSatisfy { !($0 is NSImageView) || !$0.frame.intersects(fields) })

        dialog.textFields[0].stringValue = "Holidays"
        let texts = ["Holidays", "x", ""]
        #expect(dialog.answer(for: .alertFirstButtonReturn) == ModalDialogAnswer(button: 1, texts: texts))
        #expect(dialog.answer(for: .alertSecondButtonReturn) == ModalDialogAnswer(button: 0, texts: texts))
        #expect(dialog.answer(for: .abort) == ModalDialogAnswer(button: nil, texts: texts))
    }
}
