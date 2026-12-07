@testable import SwiftDuetBundler
import Testing

/// The version's macros, and its numeric start.
struct AppVersionTests {
    /// A repository with a tag and a commit, or neither.
    private struct FakeGit: GitRepository {
        var tag: String?
        var commit = "d5487fbb2c65"

        func latestTag() throws(BundlerError) -> String {
            guard let tag else {
                throw BundlerError("no tag")
            }
            return tag
        }

        func shortCommitHash() throws(BundlerError) -> String {
            commit
        }
    }

    /// The error a version throws, or `nil`.
    private func error(_ declared: String, git: FakeGit) -> String? {
        do {
            _ = try AppVersion(declared, git: git)
            return nil
        }
        catch {
            return error.message
        }
    }

    @Test(arguments: [
        ("1.2.3", "v9.9.9", "1.2.3", "1.2.3"),
        ("#GitTag", "v3.5.2", "3.5.2", "3.5.2"),
        ("#GitTag", "3.5.2", "3.5.2", "3.5.2"),
        ("#GitTag-#GitCommit", "v3.5.2", "3.5.2-d5487fbb2c65", "3.5.2"),
        ("#GitTag", "v1.2.0-beta.1", "1.2.0-beta.1", "1.2.0"),
        ("1.0.0+#GitCommit", "", "1.0.0+d5487fbb2c65", "1.0.0"),
        ("10.20.30.40", "", "10.20.30.40", "10.20.30"),
    ])
    func `Macros are replaced, and the numeric start found`(
        declared: String,
        tag: String,
        text: String,
        numeric: String
    ) throws {
        let version = try AppVersion(declared, git: FakeGit(tag: tag))
        #expect(version.text == text)
        #expect(version.numeric == numeric)
    }

    @Test func `Whether a version uses macros`() {
        #expect(AppVersion.usesMacros("#GitTag"))
        #expect(AppVersion.usesMacros("1.0.0-#GitCommit"))
        #expect(!AppVersion.usesMacros("1.0.0"))
    }

    @Test func `A tag that doesn't start with X.Y.Z is an error`() {
        #expect(error("#GitTag", git: FakeGit(tag: "release-3")) ==
            "the latest git tag, release-3, doesn't start with X.Y.Z or vX.Y.Z")
        #expect(error("#GitTag", git: FakeGit(tag: "v1.2")) != nil)
    }

    @Test func `A repository without tags is an error`() {
        #expect(error("#GitTag", git: FakeGit(tag: nil)) == "no tag")
    }

    @Test func `A version that doesn't start with X.Y.Z is an error`() {
        #expect(error("1.2", git: FakeGit()) ==
            "the version, 1.2, doesn't start with X.Y.Z, three numbers separated by full stops")
        #expect(error("#GitCommit", git: FakeGit()) != nil)
    }
}
