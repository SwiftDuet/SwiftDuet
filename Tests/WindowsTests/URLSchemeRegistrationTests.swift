@testable import SwiftDuet
import Foundation
import Testing

/// The registration of the application's URL schemes on Windows.
struct URLSchemeRegistrationTests {
    @Test func theCommandPassesTheURLToTheExecutableInQuotes() {
        #expect(
            URLSchemeRegistration.command(executable: #"C:\Program Files\Example\Example.exe"#)
                == #""C:\Program Files\Example\Example.exe" "%1""#
        )
    }
}
