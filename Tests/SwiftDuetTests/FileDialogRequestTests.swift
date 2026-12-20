@testable import SwiftDuet
import Foundation
import Testing

/// What the file dialogs of every platform do alike with a request.
struct FileDialogRequestTests {
    private let images = FileType("Images", extensions: ["png", "jpg"])
    private let text = FileType("Text", extensions: ["txt"])
    private let anything = FileType("Anything", extensions: [])

    @Test func openingSeveralTypesListsThemAllTogetherFirst() {
        let request = FileDialog.openFile.request
        let all = FileType("Images, Text", extensions: ["png", "jpg", "txt"])
        #expect(request.filters(for: [images, anything, text]) == [all, images, text])
        #expect(FileDialog.openFiles.request.filters(for: [images, text]) == [all, images, text])
        // One type needs no other, and one without extensions isn't listed.
        #expect(request.filters(for: [images, anything]) == [images])
        #expect(request.filters(for: [anything]).isEmpty)
    }

    @Test func savingListsEachTypeAndDirectoriesNone() {
        #expect(FileDialog.saveFile().request.filters(for: [images, text]) == [images, text])
        #expect(FileDialog.openDirectory.request.filters(for: [images, text]).isEmpty)
        #expect(FileDialog.openDirectories.request.filters(for: [images]).isEmpty)
    }

    @Test func dialogsStartOnlyInFileURLs() throws {
        let directory = URL(fileURLWithPath: "/tmp", isDirectory: true)
        let site = try #require(URL(string: "https://example.com/"))
        let recorder = ProgrammingErrorRecorder()
        ProgrammingErrors.$recorder.withValue(recorder) {
            #expect(FileDialogRequest.startingDirectory(nil) == nil)
            #expect(FileDialogRequest.startingDirectory(directory) == directory)
            #expect(recorder.messages.isEmpty)
            #expect(FileDialogRequest.startingDirectory(site) == nil)
        }
        #expect(recorder.messages == [
            "a file dialog needs a file URL for its directory, but received https://example.com/",
        ])
    }
}
