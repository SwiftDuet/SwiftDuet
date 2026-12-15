@testable import SwiftDuet
import Testing

@MainActor
struct WindowOpacityTests {
    @Test func webviewsStartOpaque() {
        #expect(Window().webViewOpacity == 1)
    }

    @Test func opacitiesAreKeptBetweenZeroAndOne() {
        let window = Window()
        window.webViewOpacity = 0.25
        #expect(window.webViewOpacity == 0.25)
        window.webViewOpacity = -1
        #expect(window.webViewOpacity == 0)
        window.webViewOpacity = 3
        #expect(window.webViewOpacity == 1)
    }

    @Test func anOpacityThatIsNotANumberIsAProgrammingError() {
        let window = Window()
        window.webViewOpacity = 0.5
        let errors = ProgrammingErrorRecorder()
        ProgrammingErrors.$recorder.withValue(errors) {
            window.webViewOpacity = .nan
        }
        #expect(errors.messages == ["Window.webViewOpacity was set to a value that is not a number; it stays 0.5"])
        #expect(window.webViewOpacity == 0.5)
    }
}
