@testable import SwiftDuetBundler
import Testing

/// Reading the configuration file: YAML, profile keys, inheritance and the schema.
struct ConfigurationTests {
    /// The profiles of a configuration file's text.
    private func document(_ yaml: String) throws(BundlerError) -> ProfileDocument {
        try ProfileDocument(ConfigMapping.parsing(yaml: yaml, file: "Distribute.yaml"))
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

    // MARK: YAML

    @Test func `Scalars keep YAML's types, and quoted ones are strings`() throws {
        let root = try ConfigMapping.parsing(
            yaml: "A: true\nB: \"true\"\nC: 12\nD: 1.5\nE:\nF: 1.2.3\nG: '7'",
            file: "x.yaml"
        )
        #expect(root["A"] == .scalar(ConfigScalar("true", kind: .bool)))
        #expect(root["B"] == .scalar(ConfigScalar("true", kind: .string)))
        #expect(root["C"] == .scalar(ConfigScalar("12", kind: .int)))
        #expect(root["D"] == .scalar(ConfigScalar("1.5", kind: .float)))
        #expect(root["E"]?.isNull == true)
        #expect(root["F"] == .scalar(ConfigScalar("1.2.3", kind: .string)))
        #expect(root["G"] == .scalar(ConfigScalar("7", kind: .string)))
        #expect(root.keys == ["A", "B", "C", "D", "E", "F", "G"])
    }

    @Test func `An unquoted key with parents gets a hint about quotes`() {
        let message = error { () throws(BundlerError) in
            try ConfigMapping.parsing(yaml: "Mac: Base:\n  Name: x\n", file: "Distribute.yaml")
        }
        #expect(message?.contains("isn't valid YAML") == true)
        #expect(message?.contains("in quotes") == true)
    }

    @Test func `A repeated key is an error`() {
        let message = error { () throws(BundlerError) in
            try ConfigMapping.parsing(yaml: "Mac:\n  Name: a\n  Name: b\n", file: "Distribute.yaml")
        }
        #expect(message != nil)
    }

    @Test func `The top level must be a dictionary`() {
        let message = error { () throws(BundlerError) in
            try ConfigMapping.parsing(yaml: "- a\n- b\n", file: "Distribute.yaml")
        }
        #expect(message == "Distribute.yaml must be a dictionary of profiles")
    }

    // MARK: Profile keys

    @Test func `A key names a profile and its parents`() throws {
        #expect(try ProfileKey("Mac") == ProfileKey("Mac"))
        let key = try ProfileKey("Mac: Base,  Release ")
        #expect(key.name == "Mac")
        #expect(key.parents == ["Base", "Release"])
        #expect(try ProfileKey("Mac").parents.isEmpty)
    }

    @Test(arguments: [": Base", "Mac: Base,", "Mac: Base, Base"])
    func `Malformed keys are errors`(key: String) {
        #expect(error { () throws(BundlerError) in try ProfileKey(key) } != nil)
    }

    // MARK: Inheritance

    @Test func `Parents apply from left to right, and the profile over them`() throws {
        let profiles = try document("""
        Father:
          A: father
          B: father
        Mother:
          B: mother
          C: mother
        "Child: Father, Mother":
          C: child
        """)
        let values = try profiles.resolve("Child")
        #expect(values.keys == ["A", "B", "C"])
        #expect(values["A"]?.text == "father")
        #expect(values["B"]?.text == "mother")
        #expect(values["C"]?.text == "child")
    }

    @Test func `Dictionaries merge key by key, and lists are replaced`() throws {
        let profiles = try document("""
        Base:
          MacOSAppBundle:
            Category: tools
            Architectures: [arm64, x86_64]
            InfoPlist: { A: 1, B: 2 }
        "Mac: Base":
          MacOSAppBundle:
            Architectures: [arm64]
            InfoPlist: { B: 3 }
        """)
        let format = try #require(profiles.resolve("Mac")["MacOSAppBundle"]?.mapping)
        #expect(format["Category"]?.text == "tools")
        #expect(format["Architectures"]?.texts == ["arm64"])
        #expect(format["InfoPlist"]?.mapping?["A"]?.text == "1")
        #expect(format["InfoPlist"]?.mapping?["B"]?.text == "3")
    }

    @Test func `Inheritance can go several levels deep`() throws {
        let profiles = try document("""
        A:
          X: a
        "B: A":
          Y: b
        "C: B":
          Z: c
        """)
        #expect(try profiles.resolve("C").keys == ["X", "Y", "Z"])
    }

    @Test func `A cycle is an error`() throws {
        let profiles = try document("\"A: B\":\n  X: 1\n\"B: A\":\n  Y: 2\n")
        #expect(error { () throws(BundlerError) in
            try profiles.resolve("A")
        } == "the profiles inherit in a cycle: A → B → A")
    }

    @Test func `A missing parent is an error`() throws {
        let profiles = try document("\"Mac: Base\":\n  X: 1\n")
        #expect(error { () throws(BundlerError) in try profiles.resolve("Mac") }
            == "the profile Mac inherits from Base, which doesn't exist")
    }

    @Test func `A profile declared twice is an error`() {
        let message = error { () throws(BundlerError) in try document("Mac:\n  X: 1\n\"Mac: Base\":\n  Y: 2\n") }
        #expect(message == "the profile Mac is declared twice")
    }

    // MARK: Several files

    /// The profiles of several configuration files' texts, applied in order.
    private func documents(_ yamls: String...) throws(BundlerError) -> ProfileDocument {
        var documents: [ProfileDocument] = []
        for yaml in yamls {
            try documents.append(document(yaml))
        }
        return .layering(documents)
    }

    @Test func `A later file adds keys to a profile and changes them, merged key by key`() throws {
        let profiles = try documents("""
        Base:
          A: base
        "Mac: Base":
          B: first
          MacOSAppBundle: { Category: tools, Architectures: [arm64, x86_64] }
        """, """
        Mac:
          B: second
          C: second
          MacOSAppBundle: { Architectures: [arm64] }
        """)
        let values = try profiles.resolve("Mac")
        #expect(values.keys == ["A", "B", "MacOSAppBundle", "C"])
        #expect(values["A"]?.text == "base")
        #expect(values["B"]?.text == "second")
        #expect(values["C"]?.text == "second")
        #expect(values["MacOSAppBundle"]?.mapping?["Category"]?.text == "tools")
        #expect(values["MacOSAppBundle"]?.mapping?["Architectures"]?.texts == ["arm64"])
        #expect(profiles.names == ["Base", "Mac"])
    }

    @Test func `A later file's parents apply over the earlier declarations, before its own keys`() throws {
        let profiles = try documents("""
        Mac:
          A: first
          B: first
        """, """
        Signing:
          A: signing
          B: signing
        "Mac: Signing":
          B: second
        """)
        let values = try profiles.resolve("Mac")
        #expect(values["A"]?.text == "signing")
        #expect(values["B"]?.text == "second")
        #expect(profiles.names == ["Mac", "Signing"])
    }

    @Test func `A profile can inherit from one in a later file`() throws {
        let profiles = try documents("\"Mac: Base\":\n  B: mac\n", "Base:\n  A: base\n")
        let values = try profiles.resolve("Mac")
        #expect(values["A"]?.text == "base")
        #expect(values["B"]?.text == "mac")
    }

    @Test func `A cycle through a later file's parents is an error`() throws {
        let profiles = try documents("\"Base: Mac\":\n  X: 1\nMac:\n  Y: 2\n", "\"Mac: Base\":\n  Z: 3\n")
        #expect(error { () throws(BundlerError) in try profiles.resolve("Mac") }
            == "the profiles inherit in a cycle: Mac → Base → Mac")
    }

    @Test func `A concrete profile can get its format from a later file`() throws {
        let profiles = try documents("Mac:\n  AppID: org.example.app\n", "Mac:\n  MacOSAppBundle:\n")
        #expect(profiles.concreteProfileNames() == ["Mac"])
    }

    @Test func `A profile with nothing in it is empty`() throws {
        #expect(try document("Base:\n").resolve("Base").isEmpty)
    }

    // MARK: Choosing and checking a profile

    /// A file with a virtual profile, `Base`, and a concrete one for each platform.
    private let file = """
    Base:
      AppID: org.example.app
      Name: Example
      Version: 1.2.3
    "Mac: Base":
      MacOSAppBundle: {}
    "Windows: Base":
      WindowsExeFolder: {}
    """

    @Test func `A profile that isn't chosen or doesn't exist is an error that lists this platform's`() throws {
        let profiles = try document(file)
        var warnings: [String] = []
        let expected = Platform.host == .macOS ? "; choose one with -p: Mac" : nil
        for name in [nil, "Nothing"] {
            let message = error { () throws(BundlerError) in try profiles.profile(named: name, warnings: &warnings) }
            #expect(message?.hasPrefix("profile not selected or not found") == true)
            if let expected {
                #expect(message?.hasSuffix(expected) == true)
            }
        }
        #expect(profiles.concreteProfileNames() == ["Mac", "Windows"])
    }

    @Test func `A virtual profile makes nothing`() throws {
        var warnings: [String] = []
        let message = error { () throws(BundlerError) in
            try document(file).profile(named: "Base", warnings: &warnings)
        }
        #expect(message?.hasPrefix("profile not selected or not found: Base is virtual") == true)
    }

    @Test func `A concrete profile has its values and the defaults`() throws {
        var warnings: [String] = []
        let profile = try document(file).profile(named: "Mac", warnings: &warnings)
        #expect(warnings.isEmpty)
        #expect(profile.appID == "org.example.app")
        #expect(profile.displayName == "Example")
        #expect(profile.version == "1.2.3")
        #expect(profile.configuration == .release)
        #expect(profile.licences == LicencesOptions())
        guard case let .macOSAppBundle(options) = profile.format else {
            Issue.record("the format isn't MacOSAppBundle")
            return
        }
        #expect(options.architectures == [.arm64, .x86_64])
        #expect(options.signature == nil)
    }

    @Test func `A required key missing after inheritance is an error`() throws {
        var warnings: [String] = []
        let message = error { () throws(BundlerError) in
            try document("Mac:\n  AppID: a\n  Name: b\n  MacOSAppBundle: {}\n").profile(
                named: "Mac",
                warnings: &warnings
            )
        }
        #expect(message == "the profile Mac needs Version, in itself or in a parent")
    }

    @Test func `Two formats in a profile are an error`() throws {
        var warnings: [String] = []
        let message = error { () throws(BundlerError) in
            try document(file + "\n\"Both: Mac\":\n  LinuxElfFolder: {}\n").profile(named: "Both", warnings: &warnings)
        }
        #expect(message?.contains("has more than one format") == true)
    }

    @Test func `Unknown keys are warnings, with the closest known key`() throws {
        var warnings: [String] = []
        _ = try document(file + "\n\"Typo: Mac\":\n  Copyrigth: x\n  MacOSAppBundle:\n    Architecture: [arm64]\n")
            .profile(named: "Typo", warnings: &warnings)
        // MacOSAppBundle keeps its place from Mac, before the keys that Typo adds.
        #expect(warnings == [
            "Typo.MacOSAppBundle.Architecture isn't a key that sd-cli bundle knows, and is ignored; did you mean Architectures?",
            "Typo.Copyrigth isn't a key that sd-cli bundle knows, and is ignored; did you mean Copyright?",
        ])
    }

    @Test(arguments: [
        ("Licenses: yes please", "Bad.Licenses must be true or false, or a dictionary"),
        ("BuildNumber: -1", "Bad.BuildNumber must be an integer of zero or more"),
        ("Configuration: fast", "Bad.Configuration must be one of release, debug"),
        ("Traits: Fast", "Bad.Traits must be a list of strings"),
        (
            "MacOSAppBundle:\n    Architectures: [ppc]",
            "Bad.MacOSAppBundle.Architectures must be a list of arm64, x86_64"
        ),
        ("MacOSAppBundle:\n    InfoPlist: [a]", "Bad.MacOSAppBundle.InfoPlist must be a dictionary, not a list"),
    ])
    func `Values of the wrong type are errors`(line: String, expected: String) throws {
        var warnings: [String] = []
        let message = error { () throws(BundlerError) in
            try document(file + "\n\"Bad: Mac\":\n  \(line)\n").profile(named: "Bad", warnings: &warnings)
        }
        #expect(message?.hasPrefix(expected) == true)
    }

    @Test func `A signature's defaults depend on whether it's ad-hoc`() throws {
        var warnings: [String] = []
        let profiles = try document(file + """
        
        "AdHoc: Mac":
          MacOSAppBundle:
            Signature: { Identity: "-" }
        "Real: Mac":
          MacOSAppBundle:
            Signature: { Identity: "Developer ID Application: Example" }
        "Wrong: Mac":
          MacOSAppBundle:
            Signature: { Identity: "-", Timestamp: true }
        "Empty: Mac":
          MacOSAppBundle:
            Signature: { HardenedRuntime: true }
        """)
        guard case let .macOSAppBundle(adHoc) = try profiles.profile(named: "AdHoc", warnings: &warnings).format,
              case let .macOSAppBundle(real) = try profiles.profile(named: "Real", warnings: &warnings).format else {
            Issue.record("the format isn't MacOSAppBundle")
            return
        }
        #expect(adHoc.signature?.isAdHoc == true)
        #expect(adHoc.signature?.hardenedRuntime == false)
        #expect(adHoc.signature?.timestamp == false)
        #expect(real.signature?.hardenedRuntime == true)
        #expect(real.signature?.timestamp == true)
        #expect(error { () throws(BundlerError) in try profiles.profile(named: "Wrong", warnings: &warnings) }
            == "Wrong.MacOSAppBundle.Signature can't have a timestamp with an ad-hoc signature")
        #expect(error { () throws(BundlerError) in try profiles.profile(named: "Empty", warnings: &warnings) }?
            .hasPrefix("Empty.MacOSAppBundle.Signature needs Identity") == true)
    }
}
