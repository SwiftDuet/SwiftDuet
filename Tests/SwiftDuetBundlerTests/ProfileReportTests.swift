@testable import SwiftDuetBundler
import Foundation
import Testing

/// Checking a profile without building, as an editor of the configuration file does.
struct ProfileReportTests {
    /// A directory with no files, which the paths of the profiles are relative to.
    private let directory = "/Projects/Example"

    /// The profiles that every test starts from: `Base`, virtual, and a profile of each platform.
    private let yaml = """
    Base:
      AppID: org.example.app
      Name: Example
      Version: 1.0.0
    "Mac: Base":
      MacOSAppBundle: {}
    "Windows: Base":
      WindowsExeFolder: {}
    "Linux: Base":
      LinuxElfFolder: {}
    """

    /// Checks a profile of a configuration file's text.
    private func check(
        _ name: String,
        of yaml: String,
        in directory: String = "/Projects/Example",
        environment: [String: String] = [:]
    ) throws -> ProfileReport {
        try ProfileDocument(ConfigMapping.parsing(yaml: yaml, file: "Distribute.yaml"))
            .check(name, configurationDirectory: directory, environment: environment)
    }

    @Test(arguments: ["Mac", "Windows", "Linux"])
    func `A right profile of any platform has neither errors nor warnings`(name: String) throws {
        let report = try check(name, of: yaml)
        #expect(report.errors.isEmpty)
        #expect(report.warnings.isEmpty)
        #expect(report.profile?.appID == "org.example.app")
    }

    @Test func `What a virtual profile lacks isn't an error`() throws {
        let report = try check("Base", of: "Base:\n  Name: Example\n  Nmae: x\n")
        #expect(report.errors.isEmpty)
        #expect(report.warnings
            == ["Base.Nmae isn't a key that sd-cli bundle knows, and is ignored; did you mean Name?"])
        #expect(report.profile == nil)
    }

    @Test func `A value of the wrong type is an error in a virtual profile too`() throws {
        let report = try check("Base", of: "Base:\n  DeadStrip: sometimes\n")
        #expect(report.errors.map(\.message) == ["Base.DeadStrip must be true or false, not a string"])
    }

    @Test func `A key that no profile gives is an error`() throws {
        let report = try check("Mac", of: "Mac:\n  Name: Example\n  Version: 1.0.0\n  MacOSAppBundle: {}\n")
        #expect(report.errors.map(\.message) == ["the profile Mac needs AppID, in itself or in a parent"])
        #expect(report.profile == nil)
    }

    @Test func `A parent that doesn't exist and a cycle are errors`() throws {
        #expect(try check("Mac", of: "\"Mac: Base\":\n  Name: x\n").errors.map(\.message)
            == ["the profile Mac inherits from Base, which doesn't exist"])
        #expect(try check("A", of: "\"A: B\": {}\n\"B: A\": {}\n").errors.map(\.message)
            == ["the profiles inherit in a cycle: A → B → A"])
    }

    @Test func `Every file that doesn't exist has an error, and the version one of its own`() throws {
        let report = try check("Mac", of: yaml.replacing("1.0.0", with: "1.0").replacing("{}\n\"W", with: """
        
            Icns: Missing.icns
            Signature:
              Identity: "-"
              Entitlements: App.entitlements
        "W
        """))
        #expect(report.errors.map(\.message) == [
            "the version, 1.0, doesn't start with X.Y.Z, three numbers separated by full stops",
            "Mac.MacOSAppBundle.Icns names \(directory)/Missing.icns, which doesn't exist",
            "Mac.MacOSAppBundle.Signature.Entitlements names \(directory)/App.entitlements, which doesn't exist",
        ])
        #expect(report.profile != nil)
    }

    @Test func `The warnings are those of the format, the build and the archive`() throws {
        let report = try check("Mac", of: """
        Mac:
          AppID: org.example.app
          Name: Example
          Version: 1.0.0
          Optimization: unchecked
          MacOSAppBundle:
            ZipArchive:
              FileName: Example.tar
        """)
        #expect(report.errors.isEmpty)
        #expect(report.warnings.count == 2)
        #expect(report.warnings.contains { $0.contains("Example.tar, which doesn't end in") })
    }

    @Test func `A variable that isn't set is an error, and one that is goes into the profile`() throws {
        let yaml = yaml.replacing("Name: Example", with: "Name: ($APP_NAME)")
        #expect(try check("Mac", of: yaml).errors.map(\.message)
            == ["($APP_NAME) needs the environment variable APP_NAME, which isn't set"])
        #expect(try check("Mac", of: yaml, environment: ["APP_NAME": "Shown"]).profile?.displayName == "Shown")
    }
}
