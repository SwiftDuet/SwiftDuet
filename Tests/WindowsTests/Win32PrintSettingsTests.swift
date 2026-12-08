@testable import SwiftDuet
import Foundation
import Testing
import WindowsLayerBindings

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

/// A window that is never attached, which owns the dialogs.
private final class PrintOwner: Window {
    init() {
        super.init()
    }

    override var page: any Page {
        LiteralPage(html: "")
    }
}
