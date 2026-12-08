@testable import SwiftDuet
import AppKit
import Foundation
import Testing

/// The clipboard on macOS, over a pasteboard of the tests' own, so that the user's clipboard is never touched.
@MainActor
struct AppKitClipboardTests {
    @Test func textIsReadAsWritten() async {
        await withClipboard { clipboard, _ in
            clipboard.setText("Olá, 🌍")
            #expect(await clipboard.text() == "Olá, 🌍")
            #expect(await clipboard.pngImage() == nil)
            #expect(await clipboard.fileURLs() == nil)
        }
    }

    @Test func anImageIsWrittenInPNGAndTIFF() async throws {
        try await withClipboard { clipboard, pasteboard in
            let png = try Self.png()
            clipboard.setPNGImage(png)
            #expect(pasteboard.data(forType: .png) == png)
            let tiff = try #require(pasteboard.data(forType: .tiff))
            #expect(NSBitmapImageRep(data: tiff)?.pixelsWide == 3)
            #expect(await clipboard.pngImage() == png)
            #expect(await clipboard.text() == nil)
        }
    }

    @Test func anImageInTIFFIsReadAsPNG() async throws {
        try await withClipboard { clipboard, pasteboard in
            let tiff = try #require(NSBitmapImageRep(data: Self.png())?.tiffRepresentation)
            pasteboard.clearContents()
            pasteboard.setData(tiff, forType: .tiff)
            let png = try #require(await clipboard.pngImage())
            #expect(png.starts(with: Clipboard.pngSignature))
            #expect(NSBitmapImageRep(data: png)?.pixelsHigh == 2)
        }
    }

    @Test func filesAreReadAsWritten() async {
        await withClipboard { clipboard, _ in
            let urls = [URL(filePath: "/tmp/a.txt"), URL(filePath: "/tmp/b c.txt")]
            clipboard.setFileURLs(urls)
            #expect(await clipboard.fileURLs() == urls)
        }
    }

    /// The Finder copies a file's name as text and its icon as an image, beside its URL.
    @Test func filesHideTheTextAndTheImageThatComeWithThem() async throws {
        try await withClipboard { clipboard, pasteboard in
            let item = NSPasteboardItem()
            item.setString(URL(filePath: "/tmp/a.txt").absoluteString, forType: .fileURL)
            item.setString("a.txt", forType: .string)
            try item.setData(Self.png(), forType: .png)
            pasteboard.clearContents()
            pasteboard.writeObjects([item])
            #expect(await clipboard.fileURLs() == [URL(filePath: "/tmp/a.txt")])
            #expect(await clipboard.text() == nil)
            #expect(await clipboard.pngImage() == nil)
        }
    }

    @Test func aURLThatIsntAFileIsNotAFile() async {
        await withClipboard { clipboard, pasteboard in
            pasteboard.clearContents()
            pasteboard.writeObjects([URL(string: "https://example.com")! as NSURL])
            #expect(await clipboard.fileURLs() == nil)
        }
    }

    @Test func writingReplacesWhatTheClipboardHad() async throws {
        try await withClipboard { clipboard, _ in
            clipboard.setFileURLs([URL(filePath: "/tmp/a.txt")])
            try clipboard.setPNGImage(Self.png())
            #expect(await clipboard.fileURLs() == nil)
            clipboard.setText("text")
            #expect(await clipboard.pngImage() == nil)
            #expect(await clipboard.text() == "text")
        }
    }

    @Test func clearingEmptiesTheClipboard() async {
        await withClipboard { clipboard, pasteboard in
            clipboard.setText("text")
            clipboard.clear()
            #expect(await clipboard.text() == nil)
            #expect(pasteboard.pasteboardItems?.isEmpty ?? true)
        }
    }

    @Test func anImageThatCantBeDecodedLeavesTheClipboardAsItWas() async {
        await withClipboard { clipboard, _ in
            clipboard.setText("kept")
            clipboard.setPNGImage(Data(Clipboard.pngSignature + [1, 2, 3]))
            #expect(await clipboard.text() == "kept")
        }
    }

    @Test func usingItBeforeTheApplicationRunsIsAProgrammingErrorReportedOnce() async {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.setString("kept", forType: .string)
        let clipboard = Clipboard(native: NativeClipboard(pasteboard: pasteboard), isAvailable: { false })
        let recorder = ProgrammingErrorRecorder()
        await ProgrammingErrors.$recorder.withValue(recorder) {
            #expect(await clipboard.text() == nil)
            clipboard.setText("lost")
            clipboard.clear()
        }
        #expect(recorder.messages.count == 1)
        #expect(pasteboard.string(forType: .string) == "kept")
    }

    @Test func whatIsntAPNGImageOrAFileIsAProgrammingError() async {
        await withClipboard { clipboard, pasteboard in
            clipboard.setText("kept")
            let recorder = ProgrammingErrorRecorder()
            ProgrammingErrors.$recorder.withValue(recorder) {
                clipboard.setPNGImage(Data("GIF89a".utf8))
                clipboard.setFileURLs([])
                clipboard.setFileURLs([URL(filePath: "/tmp/a.txt"), URL(string: "https://example.com")!])
            }
            #expect(recorder.messages.count == 3)
            #expect(pasteboard.string(forType: .string) == "kept")
        }
    }

    /// Runs `body` with a clipboard over a pasteboard of its own, which is released afterwards.
    private func withClipboard(
        _ body: (Clipboard, NSPasteboard) async throws -> Void
    ) async rethrows {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let clipboard = Clipboard(native: NativeClipboard(pasteboard: pasteboard), isAvailable: { true })
        try await body(clipboard, pasteboard)
    }

    /// A PNG image of 3 by 2 pixels, partly transparent.
    private static func png() throws -> Data {
        let image = try #require(
            NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: 3,
                pixelsHigh: 2,
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            )
        )
        image.setColor(NSColor(deviceRed: 1, green: 0, blue: 0, alpha: 0.5), atX: 1, y: 1)
        return try #require(image.representation(using: .png, properties: [:]))
    }
}
