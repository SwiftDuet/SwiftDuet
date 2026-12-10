@testable import SwiftDuet
import Foundation
import Testing
import WindowsLayer
import WinSDK

extension ScreenTests {
    /// Creates the system's dialogs without showing them, except where there's a screen.
    @MainActor
    @Suite(.serialized)
    struct Win32FileDialogTests {
        private let images = FileType("Images", extensions: ["png", "jpg"])
        private let text = FileType("Text", extensions: ["txt"])

        /// What the system's dialog for a request is like, read from what the layer is given.
        private struct Options {
            var isSaving: Bool
            var choosesDirectories: Bool
            var allowsMultipleSelection: Bool
            var showsHidden: Bool
            var followsLinks: Bool
            var addsToRecent: Bool
            var isStrictAboutFileTypes: Bool
            var folder: String?
            var fileName: String?
            var fileNameLabel: String?
            var defaultExtension: String?
            var identifier: Foundation.UUID?
            var fileTypes: [(name: String, pattern: String)]

            init(_ options: WLFileDialogOptions) {
                isSaving = options.isSaving
                choosesDirectories = options.choosesDirectories
                allowsMultipleSelection = options.allowsMultipleSelection
                showsHidden = options.showsHidden
                followsLinks = options.followsLinks
                addsToRecent = options.addsToRecent
                isStrictAboutFileTypes = options.isStrictAboutFileTypes
                folder = String(utf16: options.folder)
                fileName = String(utf16: options.fileName)
                fileNameLabel = String(utf16: options.fileNameLabel)
                defaultExtension = String(utf16: options.defaultExtension)
                identifier = options.identifier.map { bytes in
                    let uuid = UnsafeRawPointer(bytes).loadUnaligned(as: uuid_t.self)
                    return Foundation.UUID(uuid: uuid)
                }
                fileTypes = UnsafeBufferPointer(start: options.fileTypes, count: options.fileTypeCount).map {
                    (String(utf16: $0.name), String(utf16: $0.pattern))
                }
            }
        }

        /// What the system's dialog for a request is like.
        private func options(_ dialog: FileDialog<some Sendable>) -> Options {
            NativeFileDialog.withLayerOptions(of: dialog.request) { Options($0.pointee) }
        }

        /// The result of creating the system's dialog for a request, which is released at once.
        private func creationResult(_ dialog: FileDialog<some Sendable>) -> WLResult {
            var created: OpaquePointer?
            let result = NativeFileDialog.withLayerOptions(of: dialog.request) { WLFileDialogCreate($0, &created) }
            if let created {
                WLFileDialogRelease(created)
            }
            return result
        }

        @Test func presetsChooseFilesOrDirectories() {
            let file = options(.openFile)
            #expect(!file.isSaving)
            #expect(!file.choosesDirectories)
            #expect(!file.allowsMultipleSelection)
            #expect(options(.openFiles).allowsMultipleSelection)

            let directories = options(.openDirectories)
            #expect(directories.choosesDirectories)
            #expect(directories.allowsMultipleSelection)

            let save = options(.saveFile(name: "Notes"))
            #expect(save.isSaving)
            #expect(save.fileName == "Notes")
            #expect(!save.isStrictAboutFileTypes)
        }

        @Test func settingsBecomeOptions() {
            let identifier = Foundation.UUID()
            let open = options(FileDialog.openFile.directory(URL(fileURLWithPath: #"C:\Users"#)).win32 {
                $0.forcesShowHidden = true
                $0.dereferencesLinks = false
                $0.addsToRecent = false
                $0.clientGUID = identifier
            })
            #expect(open.showsHidden)
            #expect(!open.followsLinks)
            #expect(!open.addsToRecent)
            #expect(open.identifier == identifier)
            #expect(open.folder?.hasPrefix(#"C:\Users"#) == true)

            let save = options(FileDialog.saveFile().types([text]).win32 {
                $0.isStrictAboutFileTypes = true
                $0.fileNameLabel = "Name:"
            })
            #expect(save.isStrictAboutFileTypes)
            #expect(save.fileNameLabel == "Name:")
            #expect(save.defaultExtension == "txt")
        }

        @Test func typesAreListedByNameAndPattern() {
            let one = options(FileDialog.openFile.types([images])).fileTypes
            #expect(one.map(\.name) == ["Images"])
            #expect(one.map(\.pattern) == ["*.png;*.jpg"])

            // A dialog that opens files accepts all the types at once.
            let open = options(FileDialog.openFile.types([images, text])).fileTypes
            #expect(open.map(\.name) == ["Images, Text", "Images", "Text"])
            #expect(open.map(\.pattern) == ["*.png;*.jpg;*.txt", "*.png;*.jpg", "*.txt"])

            let save = options(FileDialog.saveFile().types([images, text])).fileTypes
            #expect(save.map(\.name) == ["Images", "Text"])
            #expect(options(.openFile).fileTypes.isEmpty)
            #expect(options(FileDialog.openDirectory.types([text])).fileTypes.isEmpty)
        }

        @Test func everySettingIsAccepted() throws {
            let problems = ProblemRecorder()
            defer { problems.stop() }
            let save = FileDialog.saveFile(name: "Notes")
                .title("Title")
                .buttonLabel("Choose")
                .directory(FileManager.default.temporaryDirectory)
                .types([images, text])
                .win32 {
                    $0.fileNameLabel = "Name:"
                    $0.clientGUID = Foundation.UUID()
                    $0.forcesShowHidden = true
                    $0.dereferencesLinks = false
                    $0.addsToRecent = false
                    $0.isStrictAboutFileTypes = true
                }
            #expect(creationResult(save) >= 0)
            #expect(creationResult(FileDialog.openFiles.types([images, text])) >= 0)
            let folder = FileManager.default.temporaryDirectory
            #expect(creationResult(FileDialog.openDirectories.directory(folder)) >= 0)
            #expect(problems.messages.isEmpty, "\(problems.messages)")
        }

        @Test func aDirectoryThatIsNotAFileURLIsAProgrammingError() throws {
            let url = try #require(URL(string: "https://example.com/"))
            let recorder = ProgrammingErrorRecorder()
            ProgrammingErrors.$recorder.withValue(recorder) {
                _ = NativeFileDialog(FileDialog.openFile.directory(url).request)
            }
            #expect(recorder.messages.count == 1)
        }

        // The thread may show the dialog before it's dismissed, which a replacement may leave open.
        @Test(.enabled(if: Session.hasSystemFileDialog, "another application replaces Windows's dialog"))
        func aDialogDismissedBeforeItIsShownAnswersOnce() async throws {
            let dialog = NativeFileDialog(FileDialog.openFile.request)
            // The thread is busy, so the dialog waits for its turn.
            let window = try LayerWindow()
            defer { window.close() }
            var answers: [[URL]] = []
            dialog.run(on: nil) { answers.append($0) }
            dialog.cancel()
            dialog.cancel()
            try? await Task.sleep(for: .milliseconds(300))
            #expect(answers == [[]])
        }

        // MARK: On the screen

        /// The dialogs that are open on the thread of a window.
        private func openDialogs(onThreadOf handle: HWND?) -> [HWND] {
            final class List {
                var windows: [HWND] = []
            }
            let list = List()
            withExtendedLifetime(list) {
                let reference = LPARAM(Int(bitPattern: Unmanaged.passUnretained(list).toOpaque()))
                EnumThreadWindows(GetWindowThreadProcessId(handle, nil), { window, reference in
                    var name = [WCHAR](repeating: 0, count: 16)
                    let length = GetClassNameW(window, &name, Int32(name.count))
                    // The class of dialogs.
                    if String(decoding: name.prefix(Int(length)), as: UTF16.self) == "#32770", IsWindowVisible(window),
                       let window, let pointer = UnsafeRawPointer(bitPattern: Int(reference)) {
                        Unmanaged<List>.fromOpaque(pointer).takeUnretainedValue().windows.append(window)
                    }
                    return true
                }, reference)
            }
            return list.windows
        }

        /// Closes the dialogs that a test left open, with an issue for each.
        private func closeDialogs(onThreadOf handle: HWND?) {
            for dialog in openDialogs(onThreadOf: handle) {
                Issue.record("a dialog stayed open")
                PostMessageW(dialog, UINT(WM_CLOSE), 0, 0)
            }
        }

        @Test(
            .enabled(if: Session.hasScreen, "dialogs need a session with a screen, unlike SSH's"),
            .enabled(if: Session.hasSystemFileDialog, "another application replaces Windows's dialog")
        )
        func aDialogThatIsShownIsDismissed() async throws {
            let window = try LayerWindow()
            defer { window.close() }
            let handle = window.handle
            let dialog = NativeFileDialog(FileDialog.openFile.title("SwiftDuet").request)
            var answers: [[URL]] = []
            dialog.run(on: nil) { answers.append($0) }
            // The main actor goes on while the dialog is open, and the windows still answer.
            #expect(await wait { !openDialogs(onThreadOf: handle).isEmpty })
            #expect(window.geometry.frame.size.width > 0)
            #expect(answers.isEmpty)
            dialog.cancel()
            #expect(answers == [[]])
            _ = await wait(atMost: .seconds(5)) { openDialogs(onThreadOf: handle).isEmpty }
            closeDialogs(onThreadOf: handle)
            #expect(answers == [[]])
        }

        @Test(
            .enabled(if: Session.hasScreen, "dialogs need a session with a screen, unlike SSH's"),
            .enabled(if: Session.hasSystemFileDialog, "another application replaces Windows's dialog")
        )
        func aWindowThatClosesDismissesItsDialog() async throws {
            Session.prepare()
            let anchor = try LayerWindow()
            defer { anchor.close() }
            let anchorHandle = anchor.handle
            let window = PageWindow(page: LiteralPage(html: ""), size: Size(width: 400, height: 300))
            Desktop.shared.attach(window)
            window.show()
            let handle = window.native?.handle
            let answer = Task { await window.present(.openFile) }
            #expect(await wait { !openDialogs(onThreadOf: anchorHandle).isEmpty })
            window.close()
            #expect(await answer.value == nil)
            _ = await wait(atMost: .seconds(5)) {
                openDialogs(onThreadOf: anchorHandle).isEmpty && !IsWindow(handle)
            }
            closeDialogs(onThreadOf: anchorHandle)
            #expect(!IsWindow(handle))
        }
    }
}
