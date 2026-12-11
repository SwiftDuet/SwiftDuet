@testable import SwiftDuetBundler
import Testing

/// The version's numeric start, which every version needs.
struct AppVersionTests {
    @Test(arguments: [
        ("1.2.3", "1.2.3"),
        ("3.5.2-d5487fbb2c65", "3.5.2"),
        ("1.2.0-beta.1", "1.2.0"),
        ("1.0.0+d5487fbb2c65", "1.0.0"),
        ("10.20.30.40", "10.20.30"),
    ])
    func `The numeric start is found, and the whole version kept`(text: String, numeric: String) throws {
        let version = try AppVersion(text)
        #expect(version.text == text)
        #expect(version.numeric == numeric)
    }

    @Test(arguments: ["1.2", "release-3", "v1.2.3", "d5487fbb2c65", "1.2.x"])
    func `A version that doesn't start with X.Y.Z is an error`(text: String) {
        #expect(
            throws: BundlerError(
                "the version, \(text), doesn't start with X.Y.Z, three numbers separated by full stops"
            )
        ) {
            try AppVersion(text)
        }
    }
}
