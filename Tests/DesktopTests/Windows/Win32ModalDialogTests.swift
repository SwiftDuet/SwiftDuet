@testable import SwiftDuet
import Foundation
import Testing
import WindowsLayer
import WinSDK

extension ScreenTests {
    /// Shows SwiftDuet's own modal dialogs over windows, and answers them as the user would, with the system's
    /// messages.
    @MainActor
    @Suite(.serialized, .enabled(if: Session.hasScreen, "dialogs need a session with a screen, unlike SSH's"))
    struct Win32ModalDialogTests {
        /// The native dialogs that a window's presenter created, and what their actions did.
        @MainActor
        final class Record {
            var dialogs: [NativeModalDialog] = []
            var actions: [String] = []
        }

        /// A dialog whose actions add their titles and what they receive to `record`.
        private func dialog(
            _ record: Record,
            inputs: [ModalDialogField] = [],
            actions titles: [String] = ["Keep", "Delete"],
            cancel: String? = "Keep"
        ) -> ModalDialog {
            .init(
                message: ModalDialogMessage("Delete the album?", "Its photos are deleted with it."),
                inputs: inputs,
                actions: titles.map { title in
                    ModalDialogAction(title) { values in
                        record.actions.append("\(title) \(values)")
                    }
                    .cancel(title == cancel)
                }
            )
        }

        /// A window on the screen whose presenter records its native dialogs.
        private func makeWindow(_ record: Record) async -> PageWindow {
            Session.prepare()
            let window = PageWindow(
                page: LiteralPage(html: "<!doctype html>"),
                title: "Albums",
                size: Size(width: 400, height: 300)
            )
            window.dialogs.makeModalDialog = { request in
                let dialog = NativeModalDialog(request)
                record.dialogs.append(dialog)
                return dialog
            }
            Desktop.shared.attach(window)
            window.show()
            await window.native?.settle()
            return window
        }

        /// Attaches a window on the screen whose presenter records its native dialogs, passes it to `body`, and closes
        /// it.
        private func withWindow(_ body: (PageWindow, Record) async throws -> Void) async throws {
            let record = Record()
            let window = await makeWindow(record)
            defer { window.close() }
            try await body(window, record)
        }

        /// Waits until the first dialog of `record` is on the screen, and returns its window.
        private func shownDialog(of record: Record) async throws -> HWND {
            var handle: HWND?
            let isShown = await wait {
                handle = record.dialogs.first?.handle?.assumingMemoryBound(to: HWND__.self)
                return handle.map { IsWindowVisible($0) } ?? false
            }
            #expect(isShown, "the dialog was not shown")
            return try #require(handle)
        }

        /// The identifier of a button's control.
        private func buttonIdentifier(_ index: Int) -> Int32 {
            WLModalDialogButtonID + Int32(index)
        }

        /// The identifier of a field's control.
        private func fieldIdentifier(_ index: Int) -> Int32 {
            WLModalDialogFieldID + Int32(index)
        }

        /// The identifier of a field's title.
        private func fieldTitleIdentifier(_ index: Int) -> Int32 {
            WLModalDialogFieldTitleID + Int32(index)
        }

        /// A control of a dialog.
        private func control(_ identifier: Int32, of dialog: HWND) -> HWND? {
            GetDlgItem(dialog, identifier)
        }

        /// Clicks a button of a dialog.
        private func click(button index: Int, of dialog: HWND) {
            PostMessageW(control(buttonIdentifier(index), of: dialog), UINT(BM_CLICK), 0, 0)
        }

        /// Presses a key in the control of a dialog that has the keyboard.
        private func press(_ key: Int32, in dialog: HWND) {
            PostMessageW(focusedControl(of: dialog), UINT(WM_KEYDOWN), WPARAM(key), 0)
        }

        /// The control of a dialog's thread that has the keyboard.
        private func focusedControl(of dialog: HWND) -> HWND? {
            var information = GUITHREADINFO()
            information.cbSize = DWORD(MemoryLayout<GUITHREADINFO>.size)
            guard GetGUIThreadInfo(GetWindowThreadProcessId(dialog, nil), &information) else {
                return nil
            }
            return information.hwndFocus
        }

        /// The text of a window.
        private func text(of window: HWND?) -> String {
            var buffer = [WCHAR](repeating: 0, count: 256)
            let length = GetWindowTextW(window, &buffer, Int32(buffer.count))
            return .init(decoding: buffer.prefix(Int(length)), as: UTF16.self)
        }

        /// Sets the text of a field of a dialog.
        private func setText(_ text: String, field index: Int, of dialog: HWND) {
            let units = Array(text.utf16) + [0]
            SetWindowTextW(control(fieldIdentifier(index), of: dialog), units)
        }

        // MARK: Layout

        @Test func theButtonsKeepTheActionsOrderWithThePrimaryLast() async throws {
            try await withWindow { window, record in
                async let presented: Void = window.present(dialog(
                    record,
                    actions: ["Cancel", "Don't Save", "Save"],
                    cancel: "Cancel"
                ))
                let dialog = try await shownDialog(of: record)
                let frames = (0 ..< 3).map { index in
                    var frame = RECT()
                    GetWindowRect(control(buttonIdentifier(index), of: dialog), &frame)
                    return frame
                }
                #expect((0 ..< 3).map { text(of: control(buttonIdentifier($0), of: dialog)) } == [
                    "Cancel",
                    "Don't Save",
                    "Save",
                ])
                #expect(frames[0].left < frames[1].left && frames[1].left < frames[2].left)
                #expect(Set(frames.map(\.top)).count == 1)
                #expect(text(of: dialog) == "Albums")
                click(button: 0, of: dialog)
                await presented
                #expect(record.actions == ["Cancel []"])
            }
        }

        @Test func thePrimaryButtonIsTheDefaultAndHasTheKeyboardWithoutAField() async throws {
            try await withWindow { window, record in
                async let presented: Void = window.present(dialog(record))
                let dialog = try await shownDialog(of: record)
                let defaultButton = SendMessageW(dialog, UINT(DM_GETDEFID), 0, 0)
                #expect(Int32(defaultButton & 0xFFFF) == buttonIdentifier(1))
                #expect(focusedControl(of: dialog) == control(buttonIdentifier(1), of: dialog))
                press(VK_RETURN, in: dialog)
                await presented
                #expect(record.actions == ["Delete []"])
            }
        }

        @Test func theFirstFieldHasTheKeyboardAndReturnChoosesThePrimaryButton() async throws {
            try await withWindow { window, record in
                let fields = [ModalDialogField("Name", initialValue: "Album"), ModalDialogField("Owner")]
                async let presented: Void = window.present(dialog(record, inputs: fields))
                let dialog = try await shownDialog(of: record)
                #expect(focusedControl(of: dialog) == control(fieldIdentifier(0), of: dialog))
                press(VK_RETURN, in: dialog)
                await presented
                #expect(record.actions == [#"Delete ["Album", ""]"#])
            }
        }

        @Test func theFieldsStartWithTheirValuesAndHideTheCharactersIfAsked() async throws {
            try await withWindow { window, record in
                let fields = [
                    ModalDialogField("Name", initialValue: "Holidays"),
                    ModalDialogField(""),
                    ModalDialogField("Password", initialValue: "secret", hideCharacters: true),
                ]
                async let presented: Void = window.present(dialog(record, inputs: fields))
                let dialog = try await shownDialog(of: record)
                let titles = (0 ..< 3).map { text(of: control(fieldTitleIdentifier($0), of: dialog)) }
                let texts = (0 ..< 3).map { text(of: control(fieldIdentifier($0), of: dialog)) }
                let hidden = (0 ..< 3).map { index in
                    let style = GetWindowLongW(control(fieldIdentifier(index), of: dialog), GWL_STYLE)
                    return style & Int32(ES_PASSWORD) != 0
                }
                #expect(titles == ["Name", "", "Password"])
                #expect(texts == ["Holidays", "", "secret"])
                #expect(hidden == [false, false, true])
                click(button: 0, of: dialog)
                await presented
            }
        }

        // MARK: Answers

        @Test func clickingAButtonRunsItsActionWithTheTexts() async throws {
            try await withWindow { window, record in
                let fields = [ModalDialogField("Name", initialValue: "Album"), ModalDialogField("Owner")]
                async let presented: Void = window.present(dialog(record, inputs: fields, actions: [
                    "Cancel",
                    "Rename",
                ]))
                let dialog = try await shownDialog(of: record)
                setText("Holidays", field: 0, of: dialog)
                setText("Ana", field: 1, of: dialog)
                click(button: 1, of: dialog)
                await presented
                #expect(record.actions == [#"Rename ["Holidays", "Ana"]"#])
                #expect(!IsWindow(dialog))
            }
        }

        @Test func theEscapeKeyChoosesTheCancelAction() async throws {
            try await withWindow { window, record in
                let fields = [ModalDialogField("Copies", initialValue: "3")]
                async let presented: Void = window.present(dialog(record, inputs: fields))
                let dialog = try await shownDialog(of: record)
                press(VK_ESCAPE, in: dialog)
                await presented
                #expect(record.actions == [#"Keep ["3"]"#])
            }
        }

        @Test func withoutACancelActionTheEscapeKeyDoesNothingAndTheCloseButtonIsDisabled() async throws {
            try await withWindow { window, record in
                async let presented: Void = window.present(dialog(record, cancel: nil))
                let dialog = try await shownDialog(of: record)
                let state = GetMenuState(GetSystemMenu(dialog, false), UINT(SC_CLOSE), UINT(MF_BYCOMMAND))
                #expect(state & UINT(MF_GRAYED) != 0)
                press(VK_ESCAPE, in: dialog)
                PostMessageW(dialog, UINT(WM_CLOSE), 0, 0)
                _ = await wait(atMost: .milliseconds(300)) { false }
                #expect(IsWindowVisible(dialog))
                #expect(record.actions.isEmpty)
                click(button: 0, of: dialog)
                await presented
                #expect(record.actions == ["Keep []"])
            }
        }

        @Test func closingTheWindowDismissesTheDialogAndRunsTheCancelActionWithTheTexts() async throws {
            let record = Record()
            let window = await makeWindow(record)
            async let presented: Void = window.present(dialog(record, inputs: [ModalDialogField("Name")]))
            let dialog = try await shownDialog(of: record)
            setText("Draft", field: 0, of: dialog)
            window.close()
            await presented
            #expect(record.actions == [#"Keep ["Draft"]"#])
            #expect(!IsWindow(dialog))
        }

        @Test func cancellingTheTaskDismissesTheDialog() async throws {
            try await withWindow { window, record in
                let task = Task { await window.present(dialog(record)) }
                let dialog = try await shownDialog(of: record)
                task.cancel()
                await task.value
                #expect(record.actions == ["Keep []"])
                #expect(!IsWindow(dialog))
            }
        }

        // MARK: Modality

        @Test func theOwnerReceivesNoInputWhileTheDialogIsShown() async throws {
            try await withWindow { window, record in
                let owner = try #require(window.native?.handle)
                #expect(IsWindowEnabled(owner))
                async let presented: Void = window.present(.acknowledgement(message: "Done"))
                let dialog = try await shownDialog(of: record)
                #expect(!IsWindowEnabled(owner))
                #expect(GetWindow(dialog, UINT(GW_OWNER)) == owner)
                click(button: 0, of: dialog)
                await presented
                #expect(IsWindowEnabled(owner))
            }
        }

        @Test func aMinimisedWindowIsRestoredFirst() async throws {
            try await withWindow { window, record in
                let owner = try #require(window.native?.handle)
                ShowWindow(owner, SW_MINIMIZE)
                #expect(await wait { IsIconic(owner) })
                async let presented: Void = window.present(.acknowledgement(message: "Done"))
                let dialog = try await shownDialog(of: record)
                #expect(!IsIconic(owner))
                click(button: 0, of: dialog)
                await presented
            }
        }
    }
}
