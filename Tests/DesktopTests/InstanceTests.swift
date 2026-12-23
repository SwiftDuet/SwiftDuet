@testable import SwiftDuet
import Foundation
import Testing

/// A delegate that writes down what it's asked, and asks for a single instance if told to.
@MainActor
private final class RecordingDelegate: DesktopDelegate {
    var isSingleInstance = false
    var opened: [[URL]] = []
    var reopenings: [Bool] = []

    func open(urls: [URL]) {
        opened.append(urls)
    }

    func shouldReopen(hasVisibleWindows: Bool) -> Bool {
        reopenings.append(hasVisibleWindows)
        return false
    }
}

extension ScreenTests {
    /// The application's identity and instances, as the core reads them for the platforms.
    @MainActor
    @Suite(.serialized)
    struct InstanceTests {
        /// Runs `body` with a recording delegate, an identifier and schemes, and puts back the desktop's own
        /// afterwards.
        private func withDesktop(
            applicationID: String?,
            urlSchemes: [String] = [],
            _ body: (RecordingDelegate) -> Void
        ) {
            let desktop = Desktop.shared
            let saved = (desktop.delegate, desktop.applicationID, desktop.urlSchemes)
            defer { (desktop.delegate, desktop.applicationID, desktop.urlSchemes) = saved }
            let delegate = RecordingDelegate()
            desktop.delegate = delegate
            desktop.applicationID = applicationID
            desktop.urlSchemes = urlSchemes
            body(delegate)
        }

        @Test func aSingleInstanceIsFoundByTheApplicationsIdentifier() {
            withDesktop(applicationID: "org.example.App") { delegate in
                #expect(Desktop.shared.singleInstanceID == nil)
                delegate.isSingleInstance = true
                #expect(Desktop.shared.singleInstanceID == "org.example.App")
            }
        }

        @Test(arguments: [nil, "Example"])
        func aSingleInstanceWithoutAValidIdentifierIsAProgrammingError(applicationID: String?) {
            withDesktop(applicationID: applicationID) { delegate in
                delegate.isSingleInstance = true
                let errors = ProgrammingErrorRecorder()
                let identifier = ProgrammingErrors.$recorder.withValue(errors) {
                    Desktop.shared.singleInstanceID
                }
                #expect(identifier == nil)
                #expect(errors.messages.count == 1)
                #expect(errors.messages.first?.contains("Desktop.shared.applicationID can't name it") == true)
            }
        }

        @Test func aSchemeThatIsntOneIsAProgrammingErrorAndLeftOut() {
            withDesktop(applicationID: nil, urlSchemes: ["myapp", "my app", "other"]) { _ in
                let errors = ProgrammingErrorRecorder()
                let schemes = ProgrammingErrors.$recorder.withValue(errors) {
                    Desktop.shared.validURLSchemes
                }
                #expect(schemes == ["myapp", "other"])
                #expect(errors.messages == [#"Desktop.shared.urlSchemes has "my app", which isn't a URL scheme"#])
            }
        }

        @Test func documentTypesNeedAValidIdentifier() {
            let saved = Desktop.shared.documentTypes
            defer { Desktop.shared.documentTypes = saved }
            withDesktop(applicationID: nil) { _ in
                let errors = ProgrammingErrorRecorder()
                ProgrammingErrors.$recorder.withValue(errors) {
                    Desktop.shared.documentTypes = []
                    #expect(Desktop.shared.documentTypesID == nil)
                    #expect(errors.messages.isEmpty)
                    Desktop.shared.documentTypes = [DocumentType("Notes", extensions: ["note"])]
                    #expect(Desktop.shared.documentTypesID == nil)
                    #expect(errors.messages.count == 1)
                    Desktop.shared.applicationID = "org.example.App"
                    #expect(Desktop.shared.documentTypesID == "org.example.App")
                    #expect(errors.messages.count == 1)
                }
            }
        }

        @Test func anotherInstanceOpensItsURLsOrAsksToReopen() throws {
            let url = try #require(URL(string: "myapp://callback?code=1234"))
            withDesktop(applicationID: "org.example.App") { delegate in
                Desktop.shared.anotherInstanceDidLaunch(opening: [url])
                #expect(delegate.opened == [[url]])
                #expect(delegate.reopenings.isEmpty)

                Desktop.shared.anotherInstanceDidLaunch(opening: [])
                #expect(delegate.opened.count == 1)
                #expect(delegate.reopenings.count == 1)
            }
        }
    }
}
