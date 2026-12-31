@testable import SwiftDuetBundler
import Foundation
import PathWorks
import Testing

/// The profile's `Licenses` key: what it reads, what it checks, and what it copies.
struct LicencesOptionsTests {
    /// A file with a concrete profile for macOS, with `lines` after its identity.
    private func profile(_ lines: String, warnings: inout [String]) throws(BundlerError) -> Profile {
        let yaml = """
        Mac:
          AppID: org.example.app
          Name: Example
          Version: 1.2.3
          MacOSAppBundle: {}
        \(lines)
        """
        return try ProfileDocument(ConfigMapping.parsing(yaml: yaml, file: "Distribute.yaml"))
            .profile(named: "Mac", warnings: &warnings)
    }

    /// The error a closure throws, or `nil`.
    private func error(_ body: () throws(BundlerError) -> some Any) -> String? {
        do {
            _ = try body()
            return nil
        }
        catch {
            return error.message
        }
    }

    /// Writes `files`, relative to `root`, each with its own path as its text.
    private func write(_ files: [String], in root: String) throws {
        for file in files {
            let path = root.appendingPathComponent(file)
            try FileSystem.createDirectory(Paths.url(path).deletingLastPathComponent().path)
            try FileSystem.write(Data(file.utf8), to: path)
        }
    }

    // MARK: Reading

    @Test func `Without Licenses, SwiftDuet's licenses go and nothing is copied`() throws {
        var warnings: [String] = []
        #expect(try profile("", warnings: &warnings).licences == LicencesOptions(swiftDuetLicences: true, copy: []))
        #expect(warnings.isEmpty)
    }

    @Test(arguments: [true, false])
    func `A Boolean stands for SwiftDuetLicenses`(flag: Bool) throws {
        var warnings: [String] = []
        let licenses = try profile("  Licenses: \(flag)", warnings: &warnings).licences
        #expect(licenses == LicencesOptions(swiftDuetLicences: flag, copy: []))
        #expect(warnings.isEmpty)
    }

    @Test func `A dictionary has SwiftDuetLicenses, true by default, and Copy`() throws {
        var warnings: [String] = []
        let copy = try profile("  Licenses:\n    Copy: [A.txt, Third/Party]", warnings: &warnings).licences
        #expect(copy == LicencesOptions(swiftDuetLicences: true, copy: ["A.txt", "Third/Party"]))
        let both = try profile(
            "  Licenses:\n    SwiftDuetLicenses: false\n    Copy: [A.txt]",
            warnings: &warnings
        ).licences
        #expect(both == LicencesOptions(swiftDuetLicences: false, copy: ["A.txt"]))
        #expect(warnings.isEmpty)
    }

    @Test func `A child's Copy replaces the parent's, and its dictionary adds to the parent's`() throws {
        let yaml = """
        Base:
          AppID: org.example.app
          Name: Example
          Version: 1.2.3
          Licenses:
            SwiftDuetLicenses: false
            Copy: [A.txt]
        "Mac: Base":
          MacOSAppBundle: {}
          Licenses:
            Copy: [B.txt]
        """
        var warnings: [String] = []
        let licenses = try ProfileDocument(ConfigMapping.parsing(yaml: yaml, file: "Distribute.yaml"))
            .profile(named: "Mac", warnings: &warnings).licences
        #expect(licenses == LicencesOptions(swiftDuetLicences: false, copy: ["B.txt"]))
    }

    @Test func `Git's macros are replaced in Copy`() throws {
        struct Repository: GitRepository {
            func latestTag() throws(BundlerError) -> String {
                "v3.5.2"
            }

            func shortCommitHash() throws(BundlerError) -> String {
                "0123456789ab"
            }
        }
        var warnings: [String] = []
        let yaml = """
        Mac:
          AppID: org.example.app
          Name: Example
          Version: 1.2.3
          MacOSAppBundle: {}
          Licenses:
            Copy: [Notices-#GitTag]
        """
        let licenses = try ProfileDocument(ConfigMapping.parsing(yaml: yaml, file: "Distribute.yaml"))
            .profile(named: "Mac", warnings: &warnings, git: Repository()).licences
        #expect(licenses.copy == ["Notices-3.5.2"])
    }

    @Test(arguments: [
        ("  Licenses: yes please", "Mac.Licenses must be true or false, or a dictionary, not a string"),
        ("  Licenses: [A.txt]", "Mac.Licenses must be true or false, or a dictionary, not a list"),
        (
            "  Licenses:\n    SwiftDuetLicenses: 1",
            "Mac.Licenses.SwiftDuetLicenses must be true or false, not an integer"
        ),
        ("  Licenses:\n    Copy: A.txt", "Mac.Licenses.Copy must be a list of strings"),
        ("  Licenses:\n    Copy: ['']", "Mac.Licenses.Copy has an empty path"),
    ])
    func `Licenses of the wrong type are errors`(lines: String, expected: String) {
        var warnings: [String] = []
        let message = error { () throws(BundlerError) in try profile(lines, warnings: &warnings) }
        #expect(message == expected)
    }

    @Test func `A misspelled key of Licenses is a warning with the closest key`() throws {
        var warnings: [String] = []
        _ = try profile("  Licenses:\n    Copi: [A.txt]", warnings: &warnings)
        #expect(warnings ==
            ["Mac.Licenses.Copi isn't a key that sd-cli bundle knows, and is ignored; did you mean Copy?"])
    }

    // MARK: What Copy brings

    @Test func `A file keeps its name and a directory's contents go in under their paths`() throws {
        let root = try FileSystem.temporaryDirectory()
        defer { try? FileSystem.remove(root) }
        try write(["Notice.txt", "Third/A/LICENSE", "Third/B.txt", "Third/.hidden"], in: root)
        try FileSystem.createDirectory(root.appendingPathComponent("Third/Empty"))

        let files = try Licences.copiedFiles(of: [
            root.appendingPathComponent("Notice.txt"),
            root.appendingPathComponent("Third"),
        ])
        #expect(files.map(\.destination) == ["Notice.txt", ".hidden", "A/LICENSE", "B.txt"])
        #expect(files.map(\.source) == [
            root.appendingPathComponent("Notice.txt"),
            root.appendingPathComponent("Third/.hidden"),
            root.appendingPathComponent("Third/A/LICENSE"),
            root.appendingPathComponent("Third/B.txt"),
        ])
    }

    @Test func `Two files for the same place are an error that names both, whatever the case of the letters`() {
        let key = "Mac.Licenses.Copy"
        #expect(error { () throws(BundlerError) in
            try Licences.checkNoClash([("A.txt", "/x/A.txt"), ("B.txt", "/x/B.txt")], key: key)
        } == nil)
        #expect(error { () throws(BundlerError) in
            try Licences.checkNoClash([("LICENSE", "/x/LICENSE"), ("License", "/y/License")], key: key)
        } ==
            "Mac.Licenses.Copy would write License from /y/License, and LICENSE from /x/LICENSE, into the same place: rename one")
        #expect(error { () throws(BundlerError) in
            try Licences.checkNoClash([("A", "/x/A"), ("A/B.txt", "/y/A/B.txt")], key: key)
        } != nil)
        #expect(error { () throws(BundlerError) in
            try Licences.checkNoClash([("SwiftDuet.txt", "/x/SwiftDuet.txt")], reserved: ["SwiftDuet.txt"], key: key)
        } == "Mac.Licenses.Copy would write SwiftDuet.txt from /x/SwiftDuet.txt, and SwiftDuet.txt from "
            + "SwiftDuet's license SwiftDuet.txt, into the same place: rename one")
    }

    // MARK: Copying

    /// A context for a package with SwiftDuet in `swiftDuet`, which reports its messages to `messages`.
    private func context(swiftDuet: String?, messages: Messages) throws(BundlerError) -> AssemblyContext {
        let package = PackageGraph(
            name: "App",
            minimumMacOSVersion: "14.0",
            products: [PackageGraph.Product(name: "App", isExecutable: true, targets: ["App"])],
            targets: [PackageGraph.Target(name: "App", targetDependencies: [], productDependencies: [])],
            dependencies: swiftDuet.map {
                [PackageGraph.Dependency(
                    identity: "swiftduet",
                    name: "SwiftDuet",
                    path: $0,
                    traits: [],
                    dependencies: []
                )]
            } ?? []
        )
        return try AssemblyContext(
            package: package,
            product: package.executableProduct(named: "App"),
            binDirectory: "/",
            version: AppVersion("1.2.3"),
            toolbox: Toolbox(finding: [Tool.swift]),
            temporaryDirectory: "/",
            outputDirectory: "/",
            sandboxArguments: [],
            report: { messages.append($0) }
        )
    }

    /// The messages of a run, which a `@Sendable` closure can add to.
    final class Messages: @unchecked Sendable {
        private(set) var texts: [String] = []

        func append(_ message: BundlerMessage) {
            switch message {
            case let .progress(text): texts.append(text)
            case let .warning(text): texts.append("warning: " + text)
            }
        }
    }

    @Test func `The licenses of SwiftDuet and what Copy names go into one directory`() throws {
        let root = try FileSystem.temporaryDirectory()
        defer { try? FileSystem.remove(root) }
        try write(["SwiftDuet/Licenses/macOS/SwiftDuet.txt", "Notice.txt", "Third/A/LICENSE", "Third/B.txt"], in: root)
        let messages = Messages()
        let context = try context(swiftDuet: root.appendingPathComponent("SwiftDuet"), messages: messages)
        let directory = root.appendingPathComponent("Out/Licenses")

        try context.copyLicenses(
            for: .macOS,
            to: directory,
            licenses: LicencesOptions(copy: ["Notice.txt", "Third"]),
            copying: [root.appendingPathComponent("Notice.txt"), root.appendingPathComponent("Third")],
            key: "Mac.Licenses.Copy"
        )
        #expect(try FileSystem.files(below: directory) == ["A/LICENSE", "B.txt", "Notice.txt", "SwiftDuet.txt"])
        #expect(try String(decoding: FileSystem.read(directory.appendingPathComponent("A/LICENSE")), as: UTF8.self)
            == "Third/A/LICENSE")
        #expect(messages.texts.first == "Copied the licenses: SwiftDuet.txt")
        #expect(messages.texts.count == 3)
    }

    @Test func `Without SwiftDuetLicenses only what Copy names is copied, and without either nothing is`() throws {
        let root = try FileSystem.temporaryDirectory()
        defer { try? FileSystem.remove(root) }
        try write(["SwiftDuet/Licenses/macOS/SwiftDuet.txt", "Notice.txt"], in: root)
        let context = try context(swiftDuet: root.appendingPathComponent("SwiftDuet"), messages: Messages())

        let only = root.appendingPathComponent("Only")
        try context.copyLicenses(
            for: .macOS,
            to: only,
            licenses: LicencesOptions(swiftDuetLicences: false, copy: ["Notice.txt"]),
            copying: [root.appendingPathComponent("Notice.txt")],
            key: "Mac.Licenses.Copy"
        )
        #expect(try FileSystem.files(below: only) == ["Notice.txt"])

        let none = root.appendingPathComponent("None")
        try context.copyLicenses(
            for: .macOS,
            to: none,
            licenses: LicencesOptions(swiftDuetLicences: false),
            copying: [],
            key: "Mac.Licenses.Copy"
        )
        #expect(!FileSystem.exists(none))
    }

    @Test func `A file of Copy that SwiftDuet's license would overwrite is an error`() throws {
        let root = try FileSystem.temporaryDirectory()
        defer { try? FileSystem.remove(root) }
        try write(["SwiftDuet/Licenses/macOS/SwiftDuet.txt", "Mine/SwiftDuet.txt"], in: root)
        let context = try context(swiftDuet: root.appendingPathComponent("SwiftDuet"), messages: Messages())
        let directory = root.appendingPathComponent("Out")
        let message = error { () throws(BundlerError) in
            try context.copyLicenses(
                for: .macOS,
                to: directory,
                licenses: LicencesOptions(copy: ["Mine"]),
                copying: [root.appendingPathComponent("Mine")],
                key: "Mac.Licenses.Copy"
            )
        }
        #expect(message?.hasPrefix("Mac.Licenses.Copy would write SwiftDuet.txt from ") == true)
        #expect(!FileSystem.exists(directory))
    }

    @Test func `A package without SwiftDuet warns, and still gets what Copy names`() throws {
        let root = try FileSystem.temporaryDirectory()
        defer { try? FileSystem.remove(root) }
        try write(["Notice.txt"], in: root)
        let messages = Messages()
        let context = try context(swiftDuet: nil, messages: messages)
        let directory = root.appendingPathComponent("Out")
        try context.copyLicenses(
            for: .macOS,
            to: directory,
            licenses: LicencesOptions(copy: ["Notice.txt"]),
            copying: [root.appendingPathComponent("Notice.txt")],
            key: "Mac.Licenses.Copy"
        )
        #expect(try FileSystem.files(below: directory) == ["Notice.txt"])
        #expect(messages.texts.first?.hasPrefix("warning: the package doesn't depend on SwiftDuet") == true)
    }
}
