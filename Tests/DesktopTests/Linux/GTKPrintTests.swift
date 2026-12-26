@testable import SwiftDuet
import CGTK
import Foundation
import Testing

extension ScreenTests {
    /// Prints documents to PDF files, with GTK's printer that saves to files, and without the dialog.
    @MainActor
    @Suite(.serialized, .enabled(if: Session.hasScreen, "GTK needs a display"))
    struct GTKPrintTests {
        /// A page of one paper page.
        private static let html = "<!doctype html><p>Hello, paper</p>"

        /// Attaches a window that stays hidden, passes it to `body`, and closes it.
        private func withWindow(_ body: (Window) async throws -> Void) async throws {
            Session.prepare()
            let window = PageWindow(page: LiteralPage(html: "<!doctype html>"), size: Size(width: 200, height: 100))
            Desktop.shared.attach(window)
            defer { window.close() }
            try await body(window)
        }

        /// Prints `dialog` to a PDF file, without the dialog, and reads the file, if there's one.
        private func printed(_ dialog: PrintDialog, from window: Window) async throws -> (PrintOutcome, Data?) {
            let native = try #require(window.native)
            let url = FileManager.default.temporaryDirectory.appending(path: "SwiftDuet-\(UUID()).pdf")
            defer { try? FileManager.default.removeItem(at: url) }
            let printer = NativePrintDialog(dialog, owner: window)
            printer.savingURL = url
            let outcome = await withCheckedContinuation { continuation in
                printer.run(on: native) { continuation.resume(returning: $0) }
            }
            return (outcome, try? Data(contentsOf: url))
        }

        /// The number of pages of a PDF document, from its page objects.
        private func pageCount(of pdf: Data) -> Int {
            let text = String(decoding: pdf, as: UTF8.self)
            return text.matches(of: /\/Type\s*\/Page[^s]/).count
        }

        @Test func modifiersChangeTheGTKSettings() {
            let dialog = PrintDialog.print(.pdf(Data()))
                .orientation(.landscape)
                .showsDialog(false)
                .printsBackgrounds(false)
            #expect(dialog.gtk.orientation == .landscape)
            #expect(!dialog.gtk.showsDialog)
            #expect(!dialog.gtk.printsBackgrounds)
            let defaults = PrintDialog.print(.pdf(Data())).gtk
            #expect(defaults.orientation == nil && defaults.showsDialog && defaults.printsBackgrounds)
            #expect(defaults.title == nil)
        }

        @Test func aLiteralPageIsPrinted() async throws {
            try await withWindow { window in
                let (outcome, pdf) = try await printed(.print(.page(LiteralPage(html: Self.html))), from: window)
                #expect(outcome == .printed)
                let document = try #require(pdf)
                #expect(document.starts(with: Data("%PDF-".utf8)))
                #expect(pageCount(of: document) == 1)
            }
        }

        @Test func aLocalPageIsPrintedWithWhatIsBesideIt() async throws {
            let directory = FileManager.default.temporaryDirectory.appending(path: "SwiftDuet-\(UUID())")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: directory) }
            try Data("""
            <!doctype html><link rel="stylesheet" href="print.css">
            <p class="first">First page</p><p class="second">Second page</p>
            """.utf8).write(to: directory.appending(path: "index.html"))
            try Data(".second { break-before: page; }".utf8).write(to: directory.appending(path: "print.css"))
            try await withWindow { window in
                let page = LocalPage(index: directory.appending(path: "index.html"))
                let (outcome, pdf) = try await printed(.print(.page(page)), from: window)
                #expect(outcome == .printed)
                #expect(try pageCount(of: #require(pdf)) == 2)
            }
        }

        @Test func aPDFDocumentIsPrinted() async throws {
            try await withWindow { window in
                let (_, source) = try await printed(.print(.page(LiteralPage(html: Self.html))), from: window)
                let data = try #require(source)
                let (outcome, pdf) = try await printed(.print(.pdf(data)), from: window)
                #expect(outcome == .printed)
                let document = try #require(pdf)
                #expect(document.starts(with: Data("%PDF-".utf8)))
                #expect(pageCount(of: document) == 1)
            }
        }

        @Test func whatCantBeReadFails() async throws {
            try await withWindow { window in
                let (unreadable, _) = try await printed(.print(.pdf(Data("not a PDF".utf8))), from: window)
                #expect(unreadable == .failed)
                let missing = URL(fileURLWithPath: "/nonexistent/SwiftDuet.pdf")
                let (absent, _) = try await printed(.print(.pdfFile(missing)), from: window)
                #expect(absent == .failed)
            }
        }

        @Test func aPDFDocumentThatIsNotAFileIsAProgrammingError() async throws {
            try await withWindow { window in
                let url = try #require(URL(string: "https://example.com/invoice.pdf"))
                let recorder = ProgrammingErrorRecorder()
                let outcome = try await ProgrammingErrors.$recorder.withValue(recorder) {
                    try await printed(.print(.pdfFile(url)), from: window).0
                }
                #expect(outcome == .failed)
                #expect(recorder.messages.count == 1)
            }
        }

        /// In a Flatpak, the page is saved before it goes to the printer, which makes the copies. A file has no printer
        /// to make them.
        @Test(arguments: [nil, "file:///home/other.pdf"])
        func aPageSavedForAPrinterLeavesTheCopiesToIt(chosenFile: String?) throws {
            Session.prepare()
            let url = URL(fileURLWithPath: "/tmp/a b.pdf")
            let forThePrinter = ["n-copies": "3", "number-up": "2", "reverse": "true", "page-set": "even"]
            let forThePage = ["page-ranges": "0-1", "scale": "50"]
            let values = GTKThread.sync { () -> [String: String]? in
                guard let chosen = gtk_print_settings_new() else {
                    return nil
                }
                defer { g_object_unref(UnsafeMutableRawPointer(chosen)) }
                gtk_print_settings_set(chosen, "printer", "Laser")
                gtk_print_settings_set(chosen, "output-uri", chosenFile)
                for (key, value) in forThePrinter.merging(forThePage, uniquingKeysWith: { $1 }) {
                    gtk_print_settings_set(chosen, key, value)
                }
                guard let settings = GTKPrintDialog.settings(savingTo: url, from: chosen) else {
                    return nil
                }
                defer { g_object_unref(UnsafeMutableRawPointer(settings)) }
                let keys = ["printer", "output-uri"] + forThePrinter.keys + forThePage.keys
                return keys.reduce(into: [:]) { values, key in
                    values[key] = gtk_print_settings_get(settings, key).map { String(cString: $0) }
                }
            }
            var found = try #require(values)
            #expect(found.removeValue(forKey: "printer") != "Laser")
            #expect(found.removeValue(forKey: "output-uri") == "file:///tmp/a%20b.pdf")
            #expect(found == (chosenFile == nil ? forThePage : forThePage.merging(forThePrinter) { $1 }))
        }

        @Test func cancellingTheDialogEndsIt() async throws {
            try await withWindow { window in
                window.show()
                let native = try #require(window.native)
                let printer = NativePrintDialog(.print(.page(LiteralPage(html: Self.html))), owner: window)
                var outcomes: [PrintOutcome] = []
                printer.run(on: native) { outcomes.append($0) }
                _ = await wait(atMost: .seconds(1)) { false }
                #expect(outcomes.isEmpty)
                printer.cancel()
                #expect(outcomes == [.cancelled])
                _ = await wait(atMost: .milliseconds(500)) { false }
                #expect(outcomes == [.cancelled])
            }
        }
    }
}
