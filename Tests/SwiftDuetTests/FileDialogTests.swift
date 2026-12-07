@testable import SwiftDuet
import AppKit
import Foundation
import Testing
import UniformTypeIdentifiers

/// A file dialog that is never shown: the test answers it.
@MainActor
final class FakeFileDialog: PlatformFileDialog {
    let request: FileDialogRequest
    private(set) var window: NativeWindow?
    private(set) var wasCancelled = false
    private var completion: (@MainActor ([URL]) -> Void)?

    init(_ request: FileDialogRequest) {
        self.request = request
    }

    func run(on window: NativeWindow?, completion: @escaping @MainActor ([URL]) -> Void) {
        self.window = window
        self.completion = completion
    }

    func cancel() {
        wasCancelled = true
        choose([])
    }

    /// Ends the dialog as if the user had chosen `urls`, or cancelled if there are none.
    func choose(_ urls: [URL]) {
        let completion = completion
        self.completion = nil
        completion?(urls)
    }
}

/// The dialogs that a presenter would have shown.
@MainActor
final class FakeFileDialogs {
    private(set) var shown: [FakeFileDialog] = []

    /// Makes `presenter` create fake dialogs from now on.
    init(replacingThoseOf presenter: DialogPresenter) {
        presenter.makeDialog = { request in
            let dialog = FakeFileDialog(request)
            self.shown.append(dialog)
            return dialog
        }
    }

    /// Waits for the dialog number `index`, or fails if it isn't shown in time.
    func dialog(_ index: Int = 0) async throws -> FakeFileDialog {
        let deadline = Date.now.addingTimeInterval(20)
        while shown.count <= index, Date.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        return try #require(index < shown.count ? shown[index] : nil, "the dialog was not shown")
    }
}

@MainActor
struct FileDialogTests {
    private static let first = URL(fileURLWithPath: "/tmp/first.txt")
    private static let second = URL(fileURLWithPath: "/tmp/second.txt")

    /// An attached, hidden window.
    private func attachedWindow() -> Window {
        Desktop.shared.terminatesAfterLastWindowClosed = false
        let window = LoggingWindow("window", log: CloseLog())
        Desktop.shared.attach(window)
        return window
    }

    /// The macOS panel that would be shown for `dialog`.
    private func panel(_ dialog: FileDialog<some Sendable>) -> NSSavePanel {
        NativeFileDialog(dialog.request).panel
    }

    /// Runs `body` handling programming errors as in release builds, and returns the errors reported.
    private func recording(_ body: () -> Void) -> [String] {
        let recorder = ProgrammingErrorRecorder()
        ProgrammingErrors.$recorder.withValue(recorder, operation: body)
        return recorder.messages
    }

    // MARK: Presets and modifiers

    @Test func presetsChooseFilesOrDirectories() {
        for settings in [FileDialog.openFile.appKit, FileDialog.openFiles.appKit] {
            #expect(settings.canChooseFiles)
            #expect(!settings.canChooseDirectories)
            #expect(!settings.canCreateDirectories)
        }
        for settings in [FileDialog.openDirectory.appKit, FileDialog.openDirectories.appKit] {
            #expect(!settings.canChooseFiles)
            #expect(settings.canChooseDirectories)
            #expect(settings.canCreateDirectories)
        }
        let save = FileDialog.saveFile(name: "Notes.txt").appKit
        #expect(save.nameFieldStringValue == "Notes.txt")
        #expect(save.canCreateDirectories)
    }

    @Test func modifiersChangeTheMacOSSettings() {
        let directory = URL(fileURLWithPath: "/tmp", isDirectory: true)
        let text = FileType("Text", extensions: ["txt"])
        let settings = FileDialog.openFile
            .title("Title")
            .buttonLabel("Choose")
            .directory(directory)
            .types([text])
            .appKit { $0.showsHiddenFiles = true }
            .appKit
        #expect(settings.message == "Title")
        #expect(settings.prompt == "Choose")
        #expect(settings.directoryURL == directory)
        #expect(settings.allowedContentTypes == [text])
        #expect(!settings.showsContentTypes)
        #expect(settings.showsHiddenFiles)

        let several = FileDialog.saveFile().types([text, FileType("PDF", extensions: ["pdf"])]).appKit
        #expect(several.showsContentTypes)
    }

    @Test func modifiersChangeTheWindowsSettings() {
        let directory = URL(fileURLWithPath: "/tmp", isDirectory: true)
        let text = FileType("Text", extensions: ["txt"])
        let settings = FileDialog.saveFile(name: "Notes")
            .title("Title")
            .buttonLabel("Choose")
            .directory(directory)
            .types([text])
            .win32 { $0.forcesShowHidden = true }
            .win32
        #expect(settings.title == "Title")
        #expect(settings.okButtonLabel == "Choose")
        #expect(settings.folder == directory)
        #expect(settings.fileTypes == [text])
        #expect(settings.fileName == "Notes")
        #expect(settings.forcesShowHidden)
    }

    @Test func modifiersLeaveTheOriginalUnchanged() {
        let original = FileDialog.openFile
        _ = original.title("Title").appKit { $0.showsHiddenFiles = true }
        #expect(original.appKit.message == nil)
        #expect(!original.appKit.showsHiddenFiles)
    }

    @Test(arguments: ["", ".png", "*", "*.png", "tar.gz", "a/b"])
    func extensionsWithDotsOrWildcardsAreAProgrammingError(fileExtension: String) {
        var type: FileType?
        let messages = recording { type = FileType("Images", extensions: [fileExtension, "jpg"]) }
        #expect(messages.count == 1)
        #expect(type?.extensions == ["jpg"])
    }

    // MARK: Panels

    @Test func dialogsThatOpenAreOpenPanels() throws {
        let file = try #require(panel(.openFile) as? NSOpenPanel)
        #expect(file.canChooseFiles)
        #expect(!file.canChooseDirectories)
        #expect(!file.allowsMultipleSelection)

        let files = try #require(panel(.openFiles) as? NSOpenPanel)
        #expect(files.canChooseFiles)
        #expect(files.allowsMultipleSelection)

        let directory = try #require(panel(.openDirectory) as? NSOpenPanel)
        #expect(!directory.canChooseFiles)
        #expect(directory.canChooseDirectories)
        #expect(!directory.allowsMultipleSelection)

        let directories = try #require(panel(.openDirectories) as? NSOpenPanel)
        #expect(directories.canChooseDirectories)
        #expect(directories.allowsMultipleSelection)

        let both = try #require(panel(.openFile.appKit { $0.canChooseDirectories = true }) as? NSOpenPanel)
        #expect(both.canChooseFiles)
        #expect(both.canChooseDirectories)
    }

    @Test func panelsThatOpenTakeTheSettings() throws {
        let images = FileType("Images", extensions: ["png", "jpg", "jpeg"])
        let dialog = FileDialog.openFile.title("Title").buttonLabel("Choose").types([images]).appKit {
            $0.identifier = "images"
            $0.canCreateDirectories = true
            $0.showsHiddenFiles = true
            $0.treatsFilePackagesAsDirectories = true
            $0.resolvesAliases = false
        }
        let panel = try #require(panel(dialog) as? NSOpenPanel)
        #expect(panel.message == "Title")
        #expect(panel.prompt == "Choose")
        #expect(panel.identifier?.rawValue == "images")
        #expect(panel.allowedContentTypes == [.png, .jpeg])
        #expect(panel.canCreateDirectories)
        #expect(panel.showsHiddenFiles)
        #expect(panel.treatsFilePackagesAsDirectories)
        #expect(!panel.resolvesAliases)
        #expect(!panel.preventsApplicationTerminationWhenModal)
    }

    @Test func dialogsThatChooseDirectoriesIgnoreTheTypes() throws {
        let dialog = FileDialog.openDirectory.types([FileType("Text", extensions: ["txt"])])
        let panel = try #require(panel(dialog) as? NSOpenPanel)
        #expect(panel.allowedContentTypes.isEmpty)
        #expect(!panel.canChooseFiles)
        #expect(panel.canChooseDirectories)
    }

    @Test func dialogsThatSaveAreSavePanels() {
        let dialog = FileDialog.saveFile(name: "Drawing")
            .types([FileType("My Images", extensions: ["png"]), FileType("Photos", extensions: ["jpg", "heic"])])
            .appKit {
                $0.nameFieldLabel = "Name:"
                $0.allowsOtherFileTypes = true
            }
        let native = NativeFileDialog(dialog.request)
        let panel = native.panel
        #expect(!(panel is NSOpenPanel))
        #expect(panel.nameFieldStringValue == "Drawing")
        #expect(panel.nameFieldLabel == "Name:")
        #expect(panel.allowedContentTypes == [.png, .jpeg, .heic])
        #expect(panel.allowsOtherFileTypes)
        #expect(panel.canCreateDirectories)
        #expect(!panel.showsTagField)
        #expect(!panel.preventsApplicationTerminationWhenModal)
        if #available(macOS 15, *) {
            #expect(panel.showsContentTypes)
            // A type of its own is named after its FileType; the types of one FileType are told apart by the system.
            #expect(native.panel(panel, displayNameFor: .png) == "My Images")
            #expect(native.panel(panel, displayNameFor: .jpeg) == nil)
        }
    }

    @Test func withoutSettingsPanelsKeepTheSystemsOwn() {
        let save = panel(.saveFile())
        #expect(save.nameFieldStringValue == NSSavePanel().nameFieldStringValue)
        #expect(save.prompt == NSSavePanel().prompt)
        #expect(save.allowedContentTypes.isEmpty)
        let open = panel(.openFile)
        #expect(open.message == NSOpenPanel().message)
        #expect(open.prompt == NSOpenPanel().prompt)
        #expect(open.allowedContentTypes.isEmpty)
    }

    @Test func extensionsThatNoApplicationDeclaresAreTypesToo() throws {
        let dialog = FileDialog.openFile.types([FileType("Odd", extensions: ["swiftduetodd"])])
        let type = try #require(panel(dialog).allowedContentTypes.first)
        #expect(type.tags[.filenameExtension] == ["swiftduetodd"])
    }

    @Test func aDirectoryThatIsNotAFileURLIsAProgrammingError() throws {
        let url = try #require(URL(string: "https://example.com/"))
        let messages = recording { _ = panel(.openFile.directory(url)) }
        #expect(messages.count == 1)
    }

    // MARK: Answers

    @Test func dialogsOfOneURLAnswerIt() async throws {
        let window = attachedWindow()
        defer { window.close() }
        let dialogs = FakeFileDialogs(replacingThoseOf: window.dialogs)

        async let file = window.present(.openFile)
        try await dialogs.dialog(0).choose([Self.first])
        #expect(await file == Self.first)

        async let directory = window.present(.openDirectory)
        try await dialogs.dialog(1).choose([Self.first])
        #expect(await directory == Self.first)

        async let target = window.present(.saveFile(name: "Notes.txt"))
        try await dialogs.dialog(2).choose([Self.second])
        #expect(await target == Self.second)

        #expect(dialogs.shown.map(\.request.kind) == [.openFile, .openDirectory, .saveFile])
        #expect(dialogs.shown.allSatisfy { $0.window === window.native })
    }

    @Test func dialogsOfSeveralURLsAnswerThemAll() async throws {
        let window = attachedWindow()
        defer { window.close() }
        let dialogs = FakeFileDialogs(replacingThoseOf: window.dialogs)

        async let files = window.present(.openFiles)
        try await dialogs.dialog(0).choose([Self.first, Self.second])
        #expect(await files == [Self.first, Self.second])

        async let directories = window.present(.openDirectories)
        try await dialogs.dialog(1).choose([Self.second])
        #expect(await directories == [Self.second])
    }

    @Test func cancelledDialogsAnswerNothing() async throws {
        let window = attachedWindow()
        defer { window.close() }
        let dialogs = FakeFileDialogs(replacingThoseOf: window.dialogs)

        async let file = window.present(.openFile)
        try await dialogs.dialog(0).choose([])
        #expect(await file == nil)

        async let files = window.present(.openFiles)
        try await dialogs.dialog(1).choose([])
        #expect(await files == [])
    }

    @Test func desktopShowsDialogsWithoutAWindow() async throws {
        let presenter = Desktop.shared.dialogs
        let makeDialog = presenter.makeDialog
        defer { presenter.makeDialog = makeDialog }
        let dialogs = FakeFileDialogs(replacingThoseOf: presenter)

        async let file = Desktop.shared.present(.openFile)
        let dialog = try await dialogs.dialog()
        #expect(dialog.window == nil)
        dialog.choose([Self.first])
        #expect(await file == Self.first)
    }

    // MARK: Rules

    @Test func aDialogOfADetachedWindowIsAProgrammingError() async {
        let window = LoggingWindow("window", log: CloseLog())
        let dialogs = FakeFileDialogs(replacingThoseOf: window.dialogs)
        let recorder = ProgrammingErrorRecorder()
        let answer = await ProgrammingErrors.$recorder.withValue(recorder) {
            await window.present(.openFile)
        }
        #expect(answer == nil)
        #expect(recorder.messages.count == 1)
        #expect(dialogs.shown.isEmpty)
    }

    @Test func aSecondDialogIsIgnored() async throws {
        let window = attachedWindow()
        defer { window.close() }
        let dialogs = FakeFileDialogs(replacingThoseOf: window.dialogs)

        async let file = window.present(.openFile)
        let dialog = try await dialogs.dialog()
        #expect(await window.present(.openFiles) == [])
        #expect(dialogs.shown.count == 1)

        dialog.choose([Self.first])
        #expect(await file == Self.first)
    }

    @Test func closingTheWindowDismissesItsDialog() async throws {
        let window = attachedWindow()
        let dialogs = FakeFileDialogs(replacingThoseOf: window.dialogs)

        async let file = window.present(.openFile)
        let dialog = try await dialogs.dialog()
        window.close()
        #expect(dialog.wasCancelled)
        #expect(await file == nil)

        // Attached again, the window can show dialogs again.
        Desktop.shared.attach(window)
        defer { window.close() }
        async let again = window.present(.openFile)
        try await dialogs.dialog(1).choose([Self.first])
        #expect(await again == Self.first)
    }

    @Test func cancellingTheTaskDismissesTheDialog() async throws {
        let window = attachedWindow()
        defer { window.close() }
        let dialogs = FakeFileDialogs(replacingThoseOf: window.dialogs)

        let task = Task { await window.present(.openFile) }
        let dialog = try await dialogs.dialog()
        task.cancel()
        #expect(await task.value == nil)
        #expect(dialog.wasCancelled)
    }

    @Test func aCancelledTaskShowsNoDialog() async {
        let window = attachedWindow()
        defer { window.close() }
        let dialogs = FakeFileDialogs(replacingThoseOf: window.dialogs)

        let task = Task { await window.present(.openFile) }
        task.cancel()
        #expect(await task.value == nil)
        #expect(dialogs.shown.isEmpty)
    }

    // MARK: File inputs

    @Test(arguments: [
        (false, false, FileDialogKind.openFile),
        (true, false, .openFiles),
        (false, true, .openDirectory),
        (true, true, .openDirectories),
    ])
    func fileInputsAskForWhatTheyAccept(multiple: Bool, directories: Bool, kind: FileDialogKind) async throws {
        let window = attachedWindow()
        defer { window.close() }
        let dialogs = FakeFileDialogs(replacingThoseOf: window.dialogs)

        async let urls = window.chooseFilesForPage(allowsMultiple: multiple, allowsDirectories: directories)
        let dialog = try await dialogs.dialog()
        #expect(dialog.request.kind == kind)
        dialog.choose([Self.first])
        #expect(await urls == [Self.first])
    }

    @Test func fileInputsOfADetachedWindowChooseNothing() async {
        let window = LoggingWindow("window", log: CloseLog())
        #expect(await window.chooseFilesForPage(allowsMultiple: false, allowsDirectories: false) == [])
    }
}
