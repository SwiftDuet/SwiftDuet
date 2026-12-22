@testable import SwiftDuet
import Foundation
import Testing

/// What a share sheet holds, and what it refuses before it's shown.
struct ShareSheetTests {
    private static let link = URL(string: "https://example.com/albums/42")!

    /// Makes a file, which `body` can share, and deletes it afterwards.
    private func withFile(_ body: (URL) throws -> Void) throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("SwiftDuet-\(UUID()).txt")
        try Data("Hello".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        try body(url)
    }

    /// Checks `sheet`, and gives the outcome that refuses it with the programming errors.
    private func refusal(of sheet: ShareSheet, isAvailable: Bool = true) -> (ShareOutcome?, [String]) {
        let recorder = ProgrammingErrorRecorder()
        let outcome = ProgrammingErrors.$recorder.withValue(recorder) {
            sheet.refusal(windowName: "AlbumWindow", isAvailable: isAvailable)
        }
        return (outcome, recorder.messages)
    }

    // MARK: Making it

    @Test func theItemsKeepTheirOrder() {
        let items: [ShareItem] = [.text("One"), .link(Self.link), .text("Two")]
        #expect(ShareSheet.share(.text("One"), .link(Self.link), .text("Two")).items == items)
        #expect(ShareSheet.share(items).items == items)
    }

    @Test func theModifiersChangeACopy() {
        let sheet = ShareSheet.share(.text("Hello"))
        let area = Rect(x: 1, y: 2, width: 3, height: 4)
        let changed = sheet.title("Greeting").anchor(area)
        #expect(sheet.title == nil)
        #expect(sheet.anchor == nil)
        #expect(changed.title == "Greeting")
        #expect(changed.anchor == area)
        #expect(changed.items == sheet.items)
        #expect(changed.title(nil).anchor(nil) == sheet)
    }

    @Test func theTitleFallsBackToTheFileAndTheWindow() {
        let file = URL(fileURLWithPath: "/tmp/Report.pdf")
        let sheet = ShareSheet.share(.text("Hello"), .file(file))
        #expect(sheet.title("March").resolvedTitle(windowTitle: "Album") == "March")
        #expect(sheet.resolvedTitle(windowTitle: "Album") == "Report.pdf")
        #expect(sheet.title("").resolvedTitle(windowTitle: "Album") == "Report.pdf")
        #expect(ShareSheet.share(.text("Hello")).resolvedTitle(windowTitle: "Album") == "Album")
        #expect(!ShareSheet.share(.text("Hello")).resolvedTitle(windowTitle: "").isEmpty)
    }

    @Test func oneLinkStaysApartFromTheTexts() {
        let (text, link) = ShareSheet.share(.text("One"), .link(Self.link), .text("Two")).textAndLink
        #expect(text == "One\nTwo")
        #expect(link == Self.link)
    }

    @Test func severalLinksGoWithTheTexts() throws {
        let other = try #require(URL(string: "https://example.org"))
        let (text, link) = ShareSheet.share(.link(Self.link), .text("Both"), .link(other)).textAndLink
        #expect(text == "Both\nhttps://example.com/albums/42\nhttps://example.org")
        #expect(link == nil)
    }

    @Test func filesAreNeitherTextNorLink() {
        let (text, link) = ShareSheet.share(.file(URL(fileURLWithPath: "/tmp/Report.pdf"))).textAndLink
        #expect(text == nil)
        #expect(link == nil)
    }

    // MARK: Refusing it

    @Test func validItemsAreAccepted() throws {
        try withFile { file in
            let (outcome, errors) = refusal(of: .share(.text("Hello"), .link(Self.link), .file(file)))
            #expect(outcome == nil)
            #expect(errors.isEmpty)
        }
    }

    @Test(arguments: [
        ShareSheet.share([]),
        .share(.link(URL(string: "ftp://example.com/file")!)),
        .share(.link(URL(string: "mailto:someone@example.com")!)),
        .share(.link(URL(fileURLWithPath: "/tmp/Report.pdf"))),
        .share(.text("Hello"), .file(URL(string: "https://example.com/report.pdf")!)),
    ])
    func mistakesAreProgrammingErrorsEverywhere(sheet: ShareSheet) {
        for isAvailable in [true, false] {
            let (outcome, errors) = refusal(of: sheet, isAvailable: isAvailable)
            #expect(outcome == .failed)
            #expect(errors.count == 1)
            #expect(errors.first?.contains("AlbumWindow") == true)
        }
    }

    @Test func aMissingFileFails() {
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent("SwiftDuet-\(UUID()).txt")
        let (outcome, errors) = refusal(of: .share(.file(missing)))
        #expect(outcome == .failed)
        #expect(errors.isEmpty)
    }

    @Test func aDirectoryFails() {
        let (outcome, errors) = refusal(of: .share(.file(FileManager.default.temporaryDirectory)))
        #expect(outcome == .failed)
        #expect(errors.isEmpty)
    }

    @Test func aSystemWithoutAShareSheetIsUnavailable() {
        let (outcome, errors) = refusal(of: .share(.text("Hello")), isAvailable: false)
        #expect(outcome == .unavailable)
        #expect(errors.isEmpty)
    }

    #if os(macOS)
        @Test func macOSHasAShareSheet() {
            #expect(ShareSheet.isAvailable)
        }
    #elseif os(Linux)
        @Test func linuxHasNoShareSheet() {
            #expect(!ShareSheet.isAvailable)
        }
    #endif
}
