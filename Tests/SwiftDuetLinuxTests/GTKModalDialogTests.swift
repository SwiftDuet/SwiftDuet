@testable import SwiftDuet
import CGTK
import Foundation
import Testing

extension LinuxTests {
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

        /// A request with the given input and buttons.
        private func request(
            input: ModalDialogInput = .none,
            buttons: [String] = ["Cancel", "OK"],
            cancelIndex: Int? = 0
        ) -> ModalDialogRequest {
            .init(
                title: "Title",
                message: "Message",
                input: input,
                initialText: input.initialText,
                buttons: buttons,
                cancelIndex: cancelIndex
            )
        }

        /// A dialog whose actions add their titles and what they receive to `record`.
        private func dialog(
            _ record: Record,
            input: ModalDialogInput = .none,
            actions titles: [String] = ["Keep", "Delete"],
            cancel: String? = "Keep"
        ) -> ModalDialog {
            .init(
                message: ModalDialogMessage("Delete the album?", "Its photos are deleted with it."),
                input: input,
                actions: titles.map { title in
                    ModalDialogAction(title) { value in
                        record.actions.append("\(title) \(value.map { "\($0)" } ?? "nil")")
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
                (dialog.buttonTitles, (0 ..< 3).map(dialog.isPrimary), dialog.hasField)
            }
            #expect(layout.0 == ["Cancel", "Don't Save", "Save"])
            #expect(layout.1 == [false, false, true])
            #expect(!layout.2)
        }

        @Test func thePrimaryButtonIsTheDefaultAndHasTheKeyboardWithoutAField() async throws {
            try await withWindow { window, record in
                async let presented: Void = window.present(dialog(record))
                let dialog = try await shownDialog(of: record)
                let keyboard = GTKThread.sync { (dialog.defaultButton, dialog.focusedButton, dialog.isFieldFocused) }
                #expect(keyboard.0 == 1)
                #expect(keyboard.1 == 1)
                #expect(!keyboard.2)
                GTKThread.sync {
                    _ = gtk_widget_activate(dialog.buttons[1])
                }
                await presented
            }
        }

        @Test func theFieldHasTheKeyboard() async throws {
            try await withWindow { window, record in
                async let presented: Void = window.present(dialog(record, input: .text("Album")))
                let dialog = try await shownDialog(of: record)
                let keyboard = GTKThread.sync { (dialog.defaultButton, dialog.focusedButton, dialog.isFieldFocused) }
                #expect(keyboard.0 == 1)
                #expect(keyboard.1 == nil)
                #expect(keyboard.2)
                GTKThread.sync {
                    _ = gtk_widget_activate(dialog.buttons[1])
                }
                await presented
            }
        }

        @Test func theFieldStartsWithTheValueAndTakesNumbersForNumbers() {
            Session.prepare()
            let inputs: [(ModalDialogInput, String, Bool)] = [
                (.text("Holidays"), "Holidays", false),
                (.text(), "", false),
                (.integer(-12), "-12", true),
                (.double(), "", true),
            ]
            for (input, text, takesNumbers) in inputs {
                let dialog = NativeModalDialog(request(input: input)).dialog
                let field = GTKThread.sync { (dialog.hasField, dialog.text, dialog.takesNumbers) }
                #expect(field.0)
                #expect(field.1 == text)
                #expect(field.2 == takesNumbers)
            }
        }

        // MARK: Answers

        @Test func clickingAButtonRunsItsActionWithTheText() async throws {
            try await withWindow { window, record in
                async let presented: Void = window.present(dialog(record, input: .text("Album"), actions: [
                    "Cancel",
                    "Rename",
                ]))
                let dialog = try await shownDialog(of: record)
                GTKThread.sync {
                    dialog.text = "Holidays"
                    _ = gtk_widget_activate(dialog.buttons[1])
                }
                await presented
                #expect(record.actions == ["Rename Holidays"])
                #expect(GTKThread.sync { dialog.hasEnded && !dialog.isShown })
            }
        }

        @Test func theEscapeKeyChoosesTheCancelAction() async throws {
            try await withWindow { window, record in
                async let presented: Void = window.present(dialog(record, input: .integer(3)))
                let dialog = try await shownDialog(of: record)
                let isTaken = GTKThread.sync {
                    dialog.pressed(key: guint(GDK_KEY_Escape), modifiers: GdkModifierType(rawValue: 0))
                }
                #expect(isTaken)
                await presented
                #expect(record.actions == ["Keep 3"])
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
                #expect(record.actions == ["Keep nil"])
            }
        }

        @Test func closingTheWindowDismissesTheDialogAndRunsTheCancelActionWithTheText() async throws {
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
            async let presented: Void = window.present(dialog(record, input: .text()))
            let dialog = try await shownDialog(of: record)
            GTKThread.sync {
                dialog.text = "Draft"
            }
            window.close()
            await presented
            #expect(record.actions == ["Keep Draft"])
            #expect(GTKThread.sync { dialog.hasEnded })
        }

        // MARK: Modality

        @Test func theDialogIsDrawnInsideItsWindowAndKeepsTheUsersInputFromTheContent() async throws {
            try await withWindow { window, record in
                window.bar = MenuBar {
                    Menu("&File") {
                        MenuItem("&Open", shortcut: "o") {}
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
