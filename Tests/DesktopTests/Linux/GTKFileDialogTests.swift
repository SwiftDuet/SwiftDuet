@testable import SwiftDuet
import Foundation
import Testing

extension ScreenTests {
    /// Creates GTK's file dialogs, and shows them where there's a display.
    @MainActor
    @Suite(.serialized)
    struct GTKFileDialogTests {
        private let images = FileType("Images", extensions: ["png", "jpg"])
        private let text = FileType("Text", extensions: ["txt"])

        /// What GTK's dialog for a request is like.
        private func options(_ dialog: FileDialog<some Sendable>) -> GTKFileDialog.Options {
            NativeFileDialog.options(of: dialog.request)
        }

        @Test func presetsChooseFilesOrDirectories() {
            #expect(options(.openFile).kind == .openFile)
            #expect(options(.openFiles).kind == .openFiles)
            #expect(options(.openDirectory).kind == .selectFolder)
            #expect(options(.openDirectories).kind == .selectFolders)
            let save = options(.saveFile(name: "Notes"))
            #expect(save.kind == .saveFile)
            #expect(save.initialName == "Notes")
            #expect(options(.saveFile()).initialName == nil)
        }

        @Test func modifiersBecomeOptions() {
            let folder = FileManager.default.temporaryDirectory
            let open = options(FileDialog.openFile.title("Title").buttonLabel("Choose").directory(folder).gtk {
                $0.isModal = false
            })
            #expect(open.title == "Title")
            #expect(open.acceptLabel == "Choose")
            #expect(open.initialFolder == folder.path(percentEncoded: false))
            #expect(!open.isModal)
            #expect(options(.openFile).isModal)
        }

        @Test func typesAreListedByNameAndExtensions() {
            let one = options(FileDialog.openFile.types([images])).filters
            #expect(one == [GTKFileDialog.Filter(name: "Images", extensions: ["png", "jpg"])])

            // A dialog that opens files accepts all the types at once.
            let open = options(FileDialog.openFile.types([images, text])).filters
            #expect(open.map(\.name) == ["Images, Text", "Images", "Text"])
            #expect(open.first?.extensions == ["png", "jpg", "txt"])

            let save = options(FileDialog.saveFile().types([images, text])).filters
            #expect(save.map(\.name) == ["Images", "Text"])
            #expect(options(.openFile).filters.isEmpty)
            #expect(options(FileDialog.openDirectory.types([text])).filters.isEmpty)
        }

        @Test func aDirectoryThatIsNotAFileURLIsAProgrammingError() throws {
            let url = try #require(URL(string: "https://example.com/"))
            let recorder = ProgrammingErrorRecorder()
            ProgrammingErrors.$recorder.withValue(recorder) {
                _ = NativeFileDialog(FileDialog.openFile.directory(url).request)
            }
            #expect(recorder.messages.count == 1)
        }

        @Test func aDialogDismissedBeforeItIsShownAnswersOnce() async throws {
            Session.prepare()
            let dialog = NativeFileDialog(FileDialog.openFile.request)
            var answers: [[URL]] = []
            dialog.run(on: nil) { answers.append($0) }
            dialog.cancel()
            dialog.cancel()
            try? await Task.sleep(for: .milliseconds(300))
            #expect(answers == [[]])
        }

        // MARK: On the screen

        @Test(.enabled(if: Session.hasScreen, "GTK needs a display"))
        func aDialogThatIsShownIsDismissed() async throws {
            Session.prepare()
            let dialog = NativeFileDialog(FileDialog.openFile.title("SwiftDuet").request)
            var answers: [[URL]] = []
            dialog.run(on: nil) { answers.append($0) }
            _ = await wait(atMost: .seconds(1)) { false }
            // The main actor goes on while the dialog is open.
            #expect(answers.isEmpty)
            dialog.cancel()
            #expect(answers == [[]])
            _ = await wait(atMost: .milliseconds(500)) { false }
            #expect(answers == [[]])
        }

        @Test(.enabled(if: Session.hasScreen, "GTK needs a display"))
        func aWindowThatClosesDismissesItsDialog() async throws {
            Session.prepare()
            let window = PageWindow(page: LiteralPage(html: ""), size: Size(width: 400, height: 300))
            Desktop.shared.attach(window)
            window.show()
            let answer = Task { await window.present(.openFile) }
            _ = await wait(atMost: .seconds(1)) { false }
            window.close()
            #expect(await answer.value == nil)
        }
    }
}
