@testable import SwiftDuetBundler
import Foundation
import Testing

/// The `Info.plist` of `MacOSAppBundle`.
struct InfoPlistTests {
    /// A profile and its options, from a configuration file's text.
    private func profile(_ yaml: String) throws -> (Profile, MacOSAppBundleOptions) {
        var warnings: [String] = []
        let profile = try ProfileDocument(ConfigMapping.parsing(yaml: yaml, file: "Distribute.yaml"))
            .profile(named: "Mac", warnings: &warnings)
        guard case let .macOSAppBundle(options) = profile.format else {
            throw BundlerError("the format isn't MacOSAppBundle")
        }
        return (profile, options)
    }

    @Test func `The keys come from the profile, the icon and InfoPlist, in that order`() throws {
        let (profile, options) = try profile("""
        Mac:
          AppID: org.example.app
          Name: Example
          Version: "1.2.3"
          BuildNumber: 42
          Copyright: © Example
          MacOSAppBundle:
            Category: public.app-category.utilities
            InfoPlist:
              LSUIElement: true
              CFBundleDevelopmentRegion: pt
              Numbers: [1, 2.5, "3"]
              Nested: { A: x }
        """)
        let plist = try MacOSAppBundle.infoPlist(
            profile: profile,
            options: options,
            version: AppVersion("1.2.3-abc"),
            executableName: "Example",
            minimumSystemVersion: "14.0",
            iconKeys: ["CFBundleIconFile": "AppIcon"]
        )
        let expected: [String: Any] = [
            "CFBundleDevelopmentRegion": "pt",
            "CFBundleDisplayName": "Example",
            "CFBundleExecutable": "Example",
            "CFBundleIconFile": "AppIcon",
            "CFBundleIdentifier": "org.example.app",
            "CFBundleInfoDictionaryVersion": "6.0",
            "CFBundleName": "Example",
            "CFBundlePackageType": "APPL",
            "CFBundleShortVersionString": "1.2.3",
            "CFBundleVersion": "42",
            "LSApplicationCategoryType": "public.app-category.utilities",
            "LSMinimumSystemVersion": "14.0",
            "LSUIElement": true,
            "NSHighResolutionCapable": true,
            "NSHumanReadableCopyright": "© Example",
            "NSPrincipalClass": "NSApplication",
            "Numbers": [1, 2.5, "3"] as [Any],
            "Nested": ["A": "x"],
        ]
        #expect(NSDictionary(dictionary: plist).isEqual(to: expected))
    }

    /// The `Info.plist` that `bundle`, the text of a `MacOSAppBundle` in YAML's flow style, gives.
    private func plist(_ bundle: String) throws -> [String: Any] {
        let (profile, options) = try profile("""
        Mac:
          AppID: a
          Name: b
          Version: 1.0.0
          MacOSAppBundle: \(bundle)
        """)
        return try MacOSAppBundle.infoPlist(
            profile: profile,
            options: options,
            version: AppVersion("1.0.0"),
            executableName: "b",
            minimumSystemVersion: "14.0",
            iconKeys: [:]
        )
    }

    @Test func `The common keys have their own names`() throws {
        let plist = try plist("""
        {
            ApplicationIsAgent: true, ApplicationProhibitsMultipleInstances: true, DefaultLocalization: pt,
            Localizations: [pt, en], SupportsAutomaticTermination: true, SupportsSuddenTermination: false,
            AppTransportSecuritySettings: {
              AllowArbitraryLoads: false, AllowArbitraryLoadsInWebContent: true, AllowsArbitraryLoadsForMedia: true,
              AllowsLocalNetworking: true,
              ExceptionDomains: { example.org: { NSExceptionAllowsInsecureHTTPLoads: true } }
            }
          }
        """)
        let expected: [String: Any] = [
            "LSUIElement": true,
            "LSMultipleInstancesProhibited": true,
            "CFBundleDevelopmentRegion": "pt",
            "CFBundleLocalizations": ["pt", "en"],
            "NSSupportsAutomaticTermination": true,
            "NSSupportsSuddenTermination": false,
            "NSAppTransportSecurity": [
                "NSAllowsArbitraryLoads": false,
                "NSAllowsArbitraryLoadsInWebContent": true,
                "NSAllowsArbitraryLoadsForMedia": true,
                "NSAllowsLocalNetworking": true,
                "NSExceptionDomains": ["example.org": ["NSExceptionAllowsInsecureHTTPLoads": true]],
            ] as [String: Any],
        ]
        #expect(NSDictionary(dictionary: plist.filter { expected[$0.key] != nil }).isEqual(to: expected))
    }

    @Test func `The common keys that the profile doesn't give are left out`() throws {
        let plist = try plist("{}")
        #expect(plist["CFBundleDevelopmentRegion"] as? String == "en")
        for key in [
            "LSUIElement",
            "LSMultipleInstancesProhibited",
            "CFBundleLocalizations",
            "NSSupportsAutomaticTermination",
            "NSSupportsSuddenTermination",
            "NSAppTransportSecurity",
        ] {
            #expect(plist[key] == nil, "\(key)")
        }
    }

    @Test func `InfoPlist replaces the common keys`() throws {
        let plist = try plist("""
        {
            ApplicationIsAgent: true, DefaultLocalization: pt,
            AppTransportSecuritySettings: { AllowsLocalNetworking: true },
            InfoPlist: {
              LSUIElement: false, CFBundleDevelopmentRegion: fr, NSAppTransportSecurity: { NSAllowsArbitraryLoads: true }
            }
          }
        """)
        #expect(plist["LSUIElement"] as? Bool == false)
        #expect(plist["CFBundleDevelopmentRegion"] as? String == "fr")
        #expect(plist["NSAppTransportSecurity"] as? [String: Bool] == ["NSAllowsArbitraryLoads": true])
    }

    @Test func `A common key with a value of another type is an error`() {
        #expect(throws: BundlerError.self) { try plist("{ ApplicationIsAgent: agent }") }
        #expect(throws: BundlerError.self) {
            try plist("{ AppTransportSecuritySettings: { AllowsLocalNetworking: 3 } }")
        }
    }

    @Test func `A null in an exception domain is an error`() {
        #expect(throws: BundlerError("""
        Mac.MacOSAppBundle.AppTransportSecuritySettings.ExceptionDomains.example.org.Empty has no value, which a \
        property list can't hold
        """)) {
            try plist("{ AppTransportSecuritySettings: { ExceptionDomains: { example.org: { Empty: } } } }")
        }
    }

    @Test func `Without a build number, CFBundleVersion is the whole version`() throws {
        let (profile, options) = try profile("""
        Mac:
          AppID: a
          Name: b
          Version: 1.0.0
          MacOSAppBundle: {}
        """)
        let plist = try MacOSAppBundle.infoPlist(
            profile: profile,
            options: options,
            version: AppVersion("1.0.0-beta.1"),
            executableName: "b",
            minimumSystemVersion: "14.0",
            iconKeys: [:]
        )
        #expect(plist["CFBundleVersion"] as? String == "1.0.0-beta.1")
        #expect(plist["CFBundleShortVersionString"] as? String == "1.0.0")
        #expect(plist["CFBundleIconFile"] == nil)
    }

    @Test func `A null in InfoPlist is an error`() throws {
        let (profile, options) = try profile("""
        Mac:
          AppID: a
          Name: b
          Version: 1.0.0
          MacOSAppBundle:
            InfoPlist: { Empty: }
        """)
        #expect(
            throws: BundlerError("Mac.MacOSAppBundle.InfoPlist.Empty has no value, which a property list can't hold")
        ) {
            try MacOSAppBundle.infoPlist(
                profile: profile,
                options: options,
                version: AppVersion("1.0.0"),
                executableName: "b",
                minimumSystemVersion: "14.0",
                iconKeys: [:]
            )
        }
    }

    @Test func `The minimum version is the profile's, else the package's, else SwiftDuet's`() throws {
        var swiftDuetReads = 0
        func swiftDuet(_ version: String?) -> () throws(BundlerError) -> String? {
            { () throws(BundlerError) -> String? in
                swiftDuetReads += 1
                return version
            }
        }
        #expect(
            try MacOSAppBundle.minimumSystemVersion(profile: "15.0", package: "14.0", swiftDuet: swiftDuet("13.0"))
                == "15.0"
        )
        #expect(
            try MacOSAppBundle.minimumSystemVersion(profile: nil, package: "14.0", swiftDuet: swiftDuet("13.0"))
                == "14.0"
        )
        #expect(swiftDuetReads == 0)
        #expect(
            try MacOSAppBundle.minimumSystemVersion(profile: nil, package: nil, swiftDuet: swiftDuet("13.0")) == "13.0"
        )
        #expect(swiftDuetReads == 1)
        #expect(throws: BundlerError.self) {
            try MacOSAppBundle.minimumSystemVersion(profile: nil, package: nil, swiftDuet: swiftDuet(nil))
        }
    }

    @Test func `A manifest's macOS platform is read without writing in the package's directory`() throws {
        let root = try FileSystem.temporaryDirectory()
        defer { try? FileManager.default.removeItem(atPath: root) }
        let swift = try Toolbox(finding: [.swift]).path(of: .swift)
        func minimumVersion(platforms: String) throws -> String? {
            let package = root.appendingPathComponent("Package")
            try? FileManager.default.removeItem(atPath: package)
            try FileSystem.createDirectory(package)
            try FileSystem.write(
                Data("""
                // swift-tools-version: 6.0
                import PackageDescription
                
                let package = Package(name: "Package", \(platforms)products: [], targets: [])
                """.utf8),
                to: package.appendingPathComponent("Package.swift")
            )
            let version = try PackageGraph.declaredMinimumMacOSVersion(
                ofPackageAt: package,
                swift: swift,
                extraArguments: ["--scratch-path", root.appendingPathComponent("Scratch")]
            )
            #expect(try FileManager.default.contentsOfDirectory(atPath: package) == ["Package.swift"])
            return version
        }
        #expect(try minimumVersion(platforms: "platforms: [.macOS(.v13), .iOS(.v16)], ") == "13.0")
        #expect(try minimumVersion(platforms: "platforms: [.iOS(.v16)], ") == nil)
        #expect(try minimumVersion(platforms: "") == nil)
    }
}
