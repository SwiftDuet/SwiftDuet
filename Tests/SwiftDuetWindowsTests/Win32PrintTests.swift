@testable import SwiftDuet
import Foundation
import Testing
import WindowsLayerBindings

extension WindowsTests {
    /// What the print dialog asks of WebView2, without printing.
    @MainActor
    @Suite(.serialized)
    struct Win32PrintSettingsTests {
        /// A window that only names the dialogs.
        private let owner = PrintOwner()

        @Test func theApplicationsSettingsAreAskedOfEveryPrint() {
            let dialog = PrintDialog.print(.pdf(Data()))
                .orientation(.landscape)
                .printsBackgrounds(false)
                .win32 {
                    $0.printsHeaderAndFooter = true
                    $0.scaleFactor = 0.5
                }
            let settings = NativePrintDialog(dialog, owner: owner).requestedSettings
            #expect(settings.orientation == .landscape)
            #expect(!settings.printsBackgrounds)
            #expect(settings.printsHeaderAndFooter)
            #expect(settings.scaleFactor == 0.5)
            #expect(settings.printerName == nil)
        }

        @Test func withoutSettingsThePrinterChooses() {
            let settings = NativePrintDialog(.print(.pdf(Data())), owner: owner).requestedSettings
            #expect(settings.orientation == .default)
            #expect(settings.printsBackgrounds)
            #expect(!settings.printsHeaderAndFooter)
            #expect(settings.scaleFactor == 1)
        }

        @Test(arguments: [0.05, 2.5])
        func aScaleOutsideWebView2sRangeIsAProgrammingError(scale: Double) {
            let recorder = ProgrammingErrorRecorder()
            let settings = ProgrammingErrors.$recorder.withValue(recorder) {
                NativePrintDialog(.print(.pdf(Data())).win32 { $0.scaleFactor = scale }, owner: owner)
                    .requestedSettings
            }
            #expect(recorder.messages.count == 1)
            #expect(settings.scaleFactor == min(max(scale, 0.1), 2))
        }
    }

    /// Loads documents in the hidden webview that prints, and prints them to PDF files.
    @MainActor
    @Suite(.serialized, .enabled(if: Session.hasScreen, "WebView2 needs a session with a screen, unlike SSH's"))
    struct Win32PrintTests {
        private static let html = Data("<!doctype html><title>Report</title><p>Hello, paper</p>".utf8)

        /// Loads `document` in a hidden webview, and returns it, or `nil` if it didn't load.
        private func loaded(_ document: PrintDocument) async throws -> PrintWebView2? {
            Session.prepare()
            let owner = PrintOwner()
            let source = try #require(PageSource(printing: document, windowName: "PrintOwner"))
            let webView = try #require(PrintWebView2(source: source, owner: owner))
            var result: Bool?
            webView.load { result = $0 }
            #expect(await wait(atMost: .seconds(30)) { result != nil })
            if result != true {
                webView.tearDown()
                return nil
            }
            return webView
        }

        /// Prints `document` to a PDF file, and returns the file's bytes.
        private func printedToPDF(_ document: PrintDocument) async throws -> Data {
            let webView = try #require(try await loaded(document), "the document didn't load")
            defer { webView.tearDown() }
            let control = try #require(webView.control)
            let url = FileManager.default.temporaryDirectory.appending(path: "SwiftDuet-\(UUID()).pdf")
            defer { try? FileManager.default.removeItem(at: url) }
            var status: Win32PrintStatus?
            control.printToPDF(at: url.windowsPath, settings: Win32PrintSettings()) { status = $0 }
            #expect(await wait(atMost: .seconds(30)) { status != nil })
            #expect(status == .succeeded)
            return try Data(contentsOf: url)
        }

        /// The number of pages of a PDF file, counted from its page objects, which Chromium writes as `/Type /Page` and
        /// PDFium, which prints PDF documents, as `/Type/Page`.
        private func pageCount(of pdf: Data) -> Int {
            let text = String(decoding: pdf, as: UTF8.self)
            return text.matches(of: /\/Type\s*\/Page(?!s)/).count
        }

        @Test func aLiteralPageIsPrinted() async throws {
            let pdf = try await printedToPDF(.page(LiteralPage(html: Self.html)))
            #expect(pdf.starts(with: Data("%PDF".utf8)))
            #expect(pageCount(of: pdf) == 1)
        }

        @Test func aLocalPageIsPrintedWithWhatIsBesideIt() async throws {
            let directory = FileManager.default.temporaryDirectory.appending(path: "SwiftDuet-\(UUID())")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: directory) }
            try Data("""
            <!doctype html><link rel="stylesheet" href="print.css">
            <p>First page</p><p class="second">Second page</p>
            """.utf8).write(to: directory.appending(path: "index.html"))
            try Data(".second { break-before: page; }".utf8).write(to: directory.appending(path: "print.css"))

            let pdf = try await printedToPDF(.page(LocalPage(index: directory.appending(path: "index.html"))))
            #expect(pageCount(of: pdf) == 2)
        }

        @Test func aPDFDocumentIsPrinted() async throws {
            let source = try await printedToPDF(.page(LiteralPage(html: Data("""
            <!doctype html><p>One</p><p style="break-before: page">Two</p><p style="break-before: page">Three</p>
            """.utf8))))
            #expect(pageCount(of: source) == 3)

            let pdf = try await printedToPDF(.pdf(source))
            #expect(pdf.starts(with: Data("%PDF".utf8)))
            #expect(pageCount(of: pdf) == 3)
        }

        @Test func aDocumentThatCantBeReadDoesntLoad() async throws {
            let missing = URL(fileURLWithPath: #"C:\nonexistent\SwiftDuet.pdf"#)
            #expect(try await loaded(.pdfFile(missing)) == nil)
        }

        @Test func aPrinterThatDoesntExistIsUnavailable() async throws {
            let webView = try #require(try await loaded(.page(LiteralPage(html: Self.html))))
            defer { webView.tearDown() }
            var settings = Win32PrintSettings()
            settings.printerName = "SwiftDuet's printer that doesn't exist"
            var status: Win32PrintStatus?
            try #require(webView.control).print(settings) { status = $0 }
            #expect(await wait(atMost: .seconds(30)) { status != nil })
            #expect(status == .printerUnavailable)
        }
    }
}

/// A window that is never attached, which owns what the tests print.
private final class PrintOwner: Window {
    init() {
        super.init()
    }

    override var page: any Page {
        LiteralPage(html: "")
    }
}
