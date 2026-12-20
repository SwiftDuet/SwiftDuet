@testable import SwiftDuetBundler
import Testing

/// `MacOSAppBundle.Notarization`: its credentials, its checks of the signature, and the errors of the notary service.
struct NotarizationTests {
    /// A file with a virtual profile, `Base`, whose bundle is signed with a certificate, to which each test adds one.
    private let file = """
    Base:
      AppID: org.example.app
      Name: Example
      Version: 1.2.3
      MacOSAppBundle:
        Signature: { Identity: "Developer ID Application: Example (ABCDE12345)" }
    """

    /// The `MacOSAppBundle` options of a profile, `Mac`, that inherits `Base` and has the given lines.
    private func options(_ lines: String, warnings: inout [String]) throws(BundlerError) -> MacOSAppBundleOptions {
        let text = file + "\n\"Mac: Base\":\n" + lines.split(separator: "\n").map { "  " + $0 }.joined(separator: "\n")
        let profile = try ProfileDocument(ConfigMapping.parsing(yaml: text + "\n", file: "Distribute.yaml"))
            .profile(named: "Mac", warnings: &warnings)
        guard case let .macOSAppBundle(options) = profile.format else {
            throw BundlerError("the format isn't MacOSAppBundle")
        }
        return options
    }

    /// The error that reading a profile with the given lines gives, or `nil`.
    private func error(_ lines: String) -> String? {
        var warnings: [String] = []
        do {
            _ = try options(lines, warnings: &warnings)
            return nil
        }
        catch {
            return error.message
        }
    }

    @Test func `A keychain profile is the credentials, and the ticket is stapled by default`() throws {
        var warnings: [String] = []
        let options = try options("""
        MacOSAppBundle:
          Notarization: { KeychainProfile: Example }
        """, warnings: &warnings)
        #expect(warnings.isEmpty)
        #expect(options.notarization == MacOSAppBundleOptions.Notarization(
            credentials: .keychainProfile("Example", keychain: nil),
            timeout: nil,
            staples: true
        ))
        #expect(options.notarization?.credentials.arguments { "/Project/" + $0 } == ["--keychain-profile", "Example"])
    }

    @Test func `An API key gives its file, its ID and its issuer, and the paths are resolved`() throws {
        var warnings: [String] = []
        let options = try options("""
        MacOSAppBundle:
          Notarization:
            APIKey: Keys/AuthKey.p8
            APIKeyID: KEY123
            APIIssuer: 69a6de7e-0000-47e3-e053-5b8c7c11a4d1
            Timeout: 30m
            Staple: false
        """, warnings: &warnings)
        #expect(options.notarization?.timeout == "30m")
        #expect(options.notarization?.staples == false)
        #expect(options.notarization?.credentials.arguments { "/Project/" + $0 } == [
            "--key",
            "/Project/Keys/AuthKey.p8",
            "--key-id",
            "KEY123",
            "--issuer",
            "69a6de7e-0000-47e3-e053-5b8c7c11a4d1",
        ])
    }

    @Test(arguments: [
        ("Notarization: {}", "Mac.MacOSAppBundle.Notarization needs credentials"),
        (
            "Notarization: { KeychainProfile: a, APIKey: b.p8, APIKeyID: c }",
            "Mac.MacOSAppBundle.Notarization has KeychainProfile and APIKey"
        ),
        ("Notarization: { APIKey: b.p8 }", "Mac.MacOSAppBundle.Notarization.APIKey needs APIKeyID"),
        (
            "Notarization: { KeychainProfile: a, APIKeyID: c }",
            "Mac.MacOSAppBundle.Notarization has KeychainProfile, which can't go with APIKeyID or APIIssuer"
        ),
        (
            "Notarization: { APIKey: b.p8, APIKeyID: c, Keychain: k.keychain-db }",
            "Mac.MacOSAppBundle.Notarization.Keychain goes only with KeychainProfile"
        ),
        ("Notarization: { KeychainProfile: a, Timeout: soon }", "Mac.MacOSAppBundle.Notarization.Timeout must be"),
        ("Notarization: { KeychainProfile: a, Timeout: m }", "Mac.MacOSAppBundle.Notarization.Timeout must be"),
        (
            "Signature: { Identity: \"-\" }\n  Notarization: { KeychainProfile: a }",
            "Mac.MacOSAppBundle.Notarization needs Signature with a Developer ID Application certificate"
        ),
        (
            "Signature: { HardenedRuntime: false }\n  Notarization: { KeychainProfile: a }",
            "Mac.MacOSAppBundle.Notarization needs the hardened runtime"
        ),
        (
            "Signature: { Timestamp: false }\n  Notarization: { KeychainProfile: a }",
            "Mac.MacOSAppBundle.Notarization needs a secure timestamp"
        ),
    ])
    func `Credentials, timeouts and signatures that can't be notarised are errors`(
        line: String,
        expected: String
    ) {
        #expect(error("MacOSAppBundle:\n  " + line)?.hasPrefix(expected) == true)
    }

    @Test(arguments: ["3600", "60m", "1h", "90s"])
    func `Timeouts take notarytool's form`(timeout: String) {
        #expect(error("MacOSAppBundle:\n  Notarization: { KeychainProfile: a, Timeout: \"\(timeout)\" }") == nil)
    }

    @Test func `An identity that isn't Developer ID's gives a warning, and a hash doesn't`() throws {
        var warnings: [String] = []
        let profile = { (identity: String) throws(BundlerError) -> MacOSAppBundle in
            let options = try options("""
            MacOSAppBundle:
              Signature: { Identity: "\(identity)" }
              Notarization: { KeychainProfile: a }
            """, warnings: &warnings)
            let base = Profile(
                name: "Mac",
                appID: "a",
                displayName: "A",
                version: "1.0.0",
                buildNumber: nil,
                product: nil,
                configuration: .release,
                traits: .defaults,
                swiftBuildFlags: [],
                icon: nil,
                copyright: nil,
                licences: LicencesOptions(),
                format: .macOSAppBundle(options)
            )
            return MacOSAppBundle(profile: base, options: options, configurationDirectory: "/Project")
        }
        /// The warnings about the identity, apart from the one that Distribution: Internal gives for Notarization.
        func identityWarnings(_ identity: String) throws -> [String] {
            try profile(identity).warnings.filter { $0.contains("will likely refuse") }
        }
        #expect(try identityWarnings("Apple Development: Example (ABCDE12345)").count == 1)
        #expect(try identityWarnings("Developer ID Application: Example (ABCDE12345)").isEmpty)
        #expect(try identityWarnings("0123456789ABCDEF0123456789ABCDEF01234567").isEmpty)
        #expect(try profile("Developer ID Application: Example (ABCDE12345)").warnings.contains {
            $0.contains("Distribution: DeveloperID")
        })
        let bundle = try profile("Developer ID Application: Example (ABCDE12345)")
        #expect(bundle.requiredTools.contains(.notarytool))
        #expect(bundle.requiredTools.contains(.stapler))
        #expect(bundle.requiredTools.contains(.ditto))
    }

    @Test func `The notary log's issues are listed in the error, with their files and architectures`() {
        let log = """
        {"status": "Invalid", "issues": [
          {"severity": "error", "path": "Example.zip/Example.app/Contents/MacOS/Example", "architecture": "arm64",
           "message": "The executable does not have the hardened runtime enabled."},
          {"severity": "warning", "path": null, "message": "Something else."}
        ]}
        """
        #expect(MacOSAppBundle.issues(inLog: log) == """
        :
        - Example.zip/Example.app/Contents/MacOS/Example (arm64): The executable does not have the hardened runtime \
        enabled.
        - warning: Something else.
        """)
        #expect(MacOSAppBundle.issues(inLog: #"{"issues": null}"#) == ", with no issues in its log")
        #expect(MacOSAppBundle.issues(inLog: "not JSON\n") == ":\nnot JSON")
    }
}
