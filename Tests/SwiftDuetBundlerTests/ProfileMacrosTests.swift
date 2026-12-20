@testable import SwiftDuetBundler
import Testing

/// The macros of git, `#GitTag` and `#GitCommit`, and of the environment, `($VAR)`, in every string of a profile.
struct ProfileMacrosTests {
    /// A repository with a tag, or none, and a commit, which counts how many times git is asked.
    private final class FakeGit: GitRepository {
        /// The latest tag, or `nil` for a repository without tags.
        let tag: String?
        /// The commit's short hash.
        let commit = "d5487fbb2c65"
        /// How many times the tag was asked for.
        var tagRequests = 0
        /// How many times the commit was asked for.
        var commitRequests = 0

        /// Creates a repository with a tag, or none.
        init(tag: String? = "v3.5.2") {
            self.tag = tag
        }

        /// The tag, or an error without one.
        func latestTag() throws(BundlerError) -> String {
            tagRequests += 1
            guard let tag else {
                throw BundlerError("no tag")
            }
            return tag
        }

        /// The commit.
        func shortCommitHash() throws(BundlerError) -> String {
            commitRequests += 1
            return commit
        }
    }

    /// The profile `Mac`, which inherits from `Base` and has the given lines, indented by two spaces.
    private func profile(
        _ lines: String,
        git: FakeGit,
        environment: [String: String] = [:]
    ) throws(BundlerError) -> Profile {
        var warnings: [String] = []
        return try ProfileDocument(ConfigMapping.parsing(yaml: """
        Base:
          AppID: org.example.app
          Name: Example
          Version: "1.2.3"
          MacOSAppBundle: {}
        
        "Mac: Base":
        \(lines)
        """, file: "Distribute.yaml")).profile(named: "Mac", warnings: &warnings, git: git, environment: environment)
    }

    // MARK: Replacing

    @Test(arguments: [
        ("#GitTag", "v3.5.2", "3.5.2"),
        ("#GitTag", "V3.5.2", "3.5.2"),
        ("#GitTag", "3.5.2", "3.5.2"),
        ("#GitTag", "v1.2.0-beta.1", "1.2.0-beta.1"),
        ("#GitTag", "very-first", "very-first"),
        ("#GitTag", "release-3", "release-3"),
        ("#GitTag-#GitCommit", "v3.5.2", "3.5.2-d5487fbb2c65"),
        ("1.0.0+#GitCommit", "v3.5.2", "1.0.0+d5487fbb2c65"),
        ("MyApp-#GitTag (#GitTag).zip", "v3.5.2", "MyApp-3.5.2 (3.5.2).zip"),
        ("No macros", "v3.5.2", "No macros"),
    ])
    func `Every macro of a text is replaced, and the tag loses the v before its number`(
        text: String,
        tag: String,
        expected: String
    ) throws {
        var macros = ProfileMacros(repository: FakeGit(tag: tag), environment: [:])
        #expect(try macros.replacing(in: text) == expected)
    }

    @Test(arguments: [
        ("($CHANNEL)", "beta"),
        ("Example-($CHANNEL)-($_N2).zip", "Example-beta-7.zip"),
        ("#GitTag-($CHANNEL)", "3.5.2-beta"),
        ("(($CHANNEL))", "(beta)"),
        ("[($EMPTY)]", "[]"),
        ("($SECRET)", "a#GitTag($CHANNEL)"),
    ])
    func `An environment variable's value replaces its macro, and isn't searched for macros`(
        text: String,
        expected: String
    ) throws {
        var macros = ProfileMacros(repository: FakeGit(), environment: [
            "CHANNEL": "beta",
            "_N2": "7",
            "EMPTY": "",
            "SECRET": "a#GitTag($CHANNEL)",
        ])
        #expect(try macros.replacing(in: text) == expected)
    }

    @Test(arguments: [
        "#gittag",
        "$CHANNEL",
        "${CHANNEL}",
        "$(CHANNEL)",
        "(CHANNEL)",
        "($CHANNEL",
        "($)",
        "($2)",
        "($A-B)",
        "($ A)",
        "(",
        "#",
        "-Wl,-rpath,$ORIGIN",
    ])
    func `What isn't exactly a macro stays as it is`(text: String) throws {
        var macros = ProfileMacros(repository: NoGitRepository(), environment: [:])
        #expect(try macros.replacing(in: text) == text)
    }

    @Test func `A variable that isn't set is an error`() {
        var macros = ProfileMacros(repository: FakeGit(), environment: [:])
        #expect(throws: BundlerError("($CHANNEL) needs the environment variable CHANNEL, which isn't set")) {
            try macros.replacing(in: "Example-($CHANNEL)")
        }
    }

    @Test func `git is asked about each macro once, and not at all without macros`() throws {
        let git = FakeGit()
        var macros = ProfileMacros(repository: git, environment: [:])
        _ = try macros.replacing(in: "plain")
        #expect(git.tagRequests == 0)
        #expect(git.commitRequests == 0)
        _ = try macros.replacing(in: "#GitTag-#GitCommit")
        _ = try macros.replacing(in: "#GitTag #GitTag")
        _ = try macros.replacing(in: "#GitCommit")
        #expect(git.tagRequests == 1)
        #expect(git.commitRequests == 1)
    }

    @Test func `A repository without tags is an error, and without a repository too`() {
        var macros = ProfileMacros(repository: FakeGit(tag: nil), environment: [:])
        #expect(throws: BundlerError("no tag")) {
            try macros.replacing(in: "#GitTag")
        }
        var withoutRepository = ProfileMacros(repository: NoGitRepository(), environment: [:])
        #expect(throws: BundlerError(
            "#GitCommit needs the package's git repository, which sd-cli bundle wasn't given"
        )) {
            try withoutRepository.replacing(in: "#GitCommit")
        }
    }

    // MARK: In a profile

    @Test func `Every string of a profile has its macros replaced, after inheritance, and the keys keep theirs`()
    throws {
        let git = FakeGit()
        let profile = try profile("""
          Version: "#GitTag-#GitCommit"
          Copyright: "© #GitTag Example"
          SwiftBuildFlags: [-DCOMMIT=#GitCommit]
          MacOSAppBundle:
            InfoPlist:
              "#GitTag": "built from #GitCommit"
              Nested: { Tags: ["#GitTag", 7] }
              "($CHANNEL)": ($CHANNEL)
            ZipArchive: { FileName: Example-#GitTag-($CHANNEL).zip }
        """, git: git, environment: ["CHANNEL": "beta"])
        #expect(profile.version == "3.5.2-d5487fbb2c65")
        #expect(profile.copyright == "© 3.5.2 Example")
        #expect(profile.swiftBuildFlags == ["-DCOMMIT=d5487fbb2c65"])
        guard case let .macOSAppBundle(options) = profile.format else {
            Issue.record("the format isn't MacOSAppBundle")
            return
        }
        #expect(options.infoPlist.keys == ["#GitTag", "Nested", "($CHANNEL)"])
        #expect(options.infoPlist["($CHANNEL)"]?.text == "beta")
        #expect(options.infoPlist["#GitTag"]?.text == "built from d5487fbb2c65")
        #expect(options.infoPlist["Nested"] == .mapping(ConfigMapping([
            "Tags": .sequence([.scalar(ConfigScalar("3.5.2")), .scalar(ConfigScalar("7", kind: .int))]),
        ])))
        #expect(options.zipArchive?.fileName == "Example-3.5.2-beta.zip")
        #expect(git.tagRequests == 1)
        #expect(git.commitRequests == 1)
    }

    @Test func `A profile without macros never asks git`() throws {
        let git = FakeGit(tag: nil)
        let profile = try profile("  Copyright: © 2026 Example", git: git)
        #expect(profile.version == "1.2.3")
        #expect(git.tagRequests == 0)
        #expect(git.commitRequests == 0)
    }

    @Test func `Values are checked with their macros replaced`() {
        #expect(throws: BundlerError("Mac.MacOSAppBundle.ZipArchive.FileName must be a file's name, without /")) {
            try profile("""
              MacOSAppBundle:
                ZipArchive: { FileName: Example-#GitTag.zip }
            """, git: FakeGit(tag: "release/3"))
        }
    }
}
