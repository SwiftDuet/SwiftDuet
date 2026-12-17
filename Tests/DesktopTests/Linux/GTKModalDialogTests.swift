@testable import SwiftDuet
import CGTK
import Foundation
import Testing

extension ScreenTests {
    /// Shows SwiftDuet's own modal dialogs inside windows, and answers them as the user would.
    @MainActor
    @Suite(.serialized, .enabled(if: Session.hasScreen, "GTK needs a display"))
    struct GTKModalDialogTests {
        /// The native dialogs that a window's presenter created, and what their actions did.
        @MainActor
        final class Record {
            var dialogs: [NativeModalDialog] = []
            var actions: [String] = []
        }

        /// A request with the given fields and buttons.
        private func request(
            fields: [ModalDialogField] = [],
            buttons: [String] = ["Cancel", "OK"],
            cancelIndex: Int? = 0
        ) -> ModalDialogRequest {
            .init(
                title: "Title",
                message: "Message",
                fields: fields,
                buttons: buttons,
                cancelIndex: cancelIndex
            )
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

        /// Attaches a window on the screen whose presenter records its native dialogs, passes it to `body`, and closes
        /// it.
        private func withWindow(_ body: (MenuWindow, Record) async throws -> Void) async throws {
            Session.prepare()
            let window = MenuWindow(page: LiteralPage(html: "<!doctype html>"), size: Size(width: 400, height: 300))
            let record = Record()
            window.dialogs.makeModalDialog = { request in
                let dialog = NativeModalDialog(request)
                record.dialogs.append(dialog)
                return dialog
            }
            Desktop.shared.attach(window)
            window.show()
            defer { window.close() }
            try await body(window, record)
        }

        /// Waits until the first dialog of `record` is on the screen, and returns it.
        private func shownDialog(of record: Record) async throws -> GTKModalDialog {
            let isShown = await wait {
                guard let dialog = record.dialogs.first?.dialog else {
                    return false
                }
                return GTKThread.sync { dialog.isShown }
            }
            #expect(isShown, "the dialog was not shown")
            return try #require(record.dialogs.first?.dialog)
        }

        // MARK: Layout

        @Test func theButtonsKeepTheActionsOrderWithThePrimaryLast() {
            Session.prepare()
            let dialog = NativeModalDialog(request(buttons: ["Cancel", "Don't Save", "Save"])).dialog
            let layout = GTKThread.sync {
                (dialog.buttonTitles, (0 ..< 3).map(dialog.isPrimary), dialog.texts.isEmpty)
            }
            #expect(layout.0 == ["Cancel", "Don't Save", "Save"])
            #expect(layout.1 == [false, false, true])
            #expect(layout.2)
        }

        @Test func thePrimaryButtonIsTheDefaultAndHasTheKeyboardWithoutAField() async throws {
            try await withWindow { window, record in
                async let presented: Void = window.present(dialog(record))
                let dialog = try await shownDialog(of: record)
                let keyboard = GTKThread.sync { (dialog.defaultButton, dialog.focusedButton, dialog.focusedField) }
                #expect(keyboard.0 == 1)
                #expect(keyboard.1 == 1)
                #expect(keyboard.2 == nil)
                GTKThread.sync {
                    _ = gtk_widget_activate(dialog.buttons[1])
                }
                await presented
            }
        }

        @Test func theFirstFieldHasTheKeyboard() async throws {
            try await withWindow { window, record in
                let fields = [ModalDialogField("Name", initialValue: "Album"), ModalDialogField("Owner")]
                async let presented: Void = window.present(dialog(record, inputs: fields))
                let dialog = try await shownDialog(of: record)
                let keyboard = GTKThread.sync { (dialog.defaultButton, dialog.focusedButton, dialog.focusedField) }
                #expect(keyboard.0 == 1)
                #expect(keyboard.1 == nil)
                #expect(keyboard.2 == 0)
                GTKThread.sync {
                    _ = gtk_widget_activate(dialog.buttons[1])
                }
                await presented
            }
        }

        @Test func theFieldsStartWithTheirValuesAndHideTheCharactersIfAsked() {
            Session.prepare()
            let fields = [
                ModalDialogField("Name", initialValue: "Holidays"),
                ModalDialogField(""),
                ModalDialogField("Password", initialValue: "secret", hideCharacters: true),
            ]
            let dialog = NativeModalDialog(request(fields: fields)).dialog
            let shown = GTKThread.sync { (dialog.fieldTitles, dialog.texts, dialog.hidesCharacters) }
            #expect(shown.0 == ["Name", "", "Password"])
            #expect(shown.1 == ["Holidays", "", "secret"])
            #expect(shown.2 == [false, false, true])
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
                GTKThread.sync {
                    dialog.texts = ["Holidays", "Ana"]
                    _ = gtk_widget_activate(dialog.buttons[1])
                }
                await presented
                #expect(record.actions == [#"Rename ["Holidays", "Ana"]"#])
                #expect(GTKThread.sync { dialog.hasEnded && !dialog.isShown })
            }
        }

        @Test func theEscapeKeyChoosesTheCancelAction() async throws {
            try await withWindow { window, record in
                let fields = [ModalDialogField("Copies", initialValue: "3")]
                async let presented: Void = window.present(dialog(record, inputs: fields))
                let dialog = try await shownDialog(of: record)
                let isTaken = GTKThread.sync {
                    dialog.pressed(key: guint(GDK_KEY_Escape), modifiers: GdkModifierType(rawValue: 0))
                }
                #expect(isTaken)
                await presented
                #expect(record.actions == [#"Keep ["3"]"#])
            }
        }

        @Test func withoutACancelActionTheEscapeKeyDoesNothing() async throws {
            try await withWindow { window, record in
                async let presented: Void = window.present(dialog(record, cancel: nil))
                let dialog = try await shownDialog(of: record)
                let isTaken = GTKThread.sync {
                    dialog.pressed(key: guint(GDK_KEY_Escape), modifiers: GdkModifierType(rawValue: 0))
                }
                #expect(isTaken)
                _ = await wait(atMost: .milliseconds(300)) { false }
                #expect(GTKThread.sync { dialog.isShown })
                #expect(record.actions.isEmpty)
                GTKThread.sync {
                    _ = gtk_widget_activate(dialog.buttons[0])
                }
                await presented
                #expect(record.actions == ["Keep []"])
            }
        }

        @Test func closingTheWindowDismissesTheDialogAndRunsTheCancelActionWithTheTexts() async throws {
            Session.prepare()
            let window = PageWindow(page: LiteralPage(html: "<!doctype html>"), size: Size(width: 400, height: 300))
            let record = Record()
            window.dialogs.makeModalDialog = { request in
                let dialog = NativeModalDialog(request)
                record.dialogs.append(dialog)
                return dialog
            }
            Desktop.shared.attach(window)
            window.show()
            async let presented: Void = window.present(dialog(record, inputs: [ModalDialogField("Name")]))
            let dialog = try await shownDialog(of: record)
            GTKThread.sync {
                dialog.texts = ["Draft"]
            }
            window.close()
            await presented
            #expect(record.actions == [#"Keep ["Draft"]"#])
            #expect(GTKThread.sync { dialog.hasEnded })
        }

        // MARK: Modality

        @Test func theDialogIsDrawnInsideItsWindowAndKeepsTheUsersInputFromTheContent() async throws {
            try await withWindow { window, record in
                window.bar = MenuBar {
                    Menu("&File") {
                        MenuItem("&Open", shortcut: "o") {
                        }
                    }
                }
                let parent = try #require(window.native?.window)
                let toplevels: @Sendable () -> UInt32 = { g_list_model_get_n_items(gtk_window_get_toplevels()) }
                let before = GTKThread.sync(toplevels)
                #expect(GTKThread.sync { parent.acceptsInput })

                async let presented: Void = window.present(.acknowledgement(message: "Done"))
                let dialog = try await shownDialog(of: record)
                #expect(GTKThread.sync(toplevels) == before)
                #expect(!GTKThread.sync { parent.acceptsInput })
                GTKThread.sync {
                    _ = gtk_widget_activate(dialog.buttons[0])
                }
                await presented
                #expect(GTKThread.sync { parent.acceptsInput })
            }
        }
    }
}
