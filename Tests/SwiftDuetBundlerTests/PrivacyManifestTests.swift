@testable import SwiftDuetBundler
import Foundation
import PathWorks
import Testing

/// `MacOSAppBundle.PrivacyManifest`: reading it from the profile or a file, merging it with SwiftDuet's, and writing
/// it.
struct PrivacyManifestTests {
    /// The `MacOSAppBundle` options of a profile, `Mac`, whose format has the given lines, indented by four spaces.
    private func options(_ lines: String) throws(BundlerError) -> MacOSAppBundleOptions {
        var warnings: [String] = []
        let profile = try ProfileDocument(ConfigMapping.parsing(yaml: """
        Mac:
          AppID: org.example.app
          Name: Example
          Version: 1.0.0
          MacOSAppBundle:
        \(lines)
        """, file: "Distribute.yaml")).profile(named: "Mac", warnings: &warnings)
        guard case let .macOSAppBundle(options) = profile.format else {
            throw BundlerError("the format isn't MacOSAppBundle")
        }
        return options
    }

    /// The error that reading a profile with the given lines gives, or `nil`.
    private func error(_ lines: String) -> String? {
        do {
            _ = try options(lines)
            return nil
        }
        catch {
            return error.message
        }
    }

    /// SwiftDuet's checkout, this repository, whose `PrivacyManifests` the tests read.
    private static let repository = Paths.absolute("../../..", from: Paths.absolute(#filePath))

    // MARK: Reading the profile

    @Test func `The declarations take the categories by their short or full names`() throws {
        let options = try options("""
            PrivacyManifest:
              Tracking: true
              TrackingDomains: [tracker.example.com]
              CollectedDataTypes:
                - Type: NSPrivacyCollectedDataTypeEmailAddress
                  Linked: true
                  Purposes: [NSPrivacyCollectedDataTypePurposeAppFunctionality]
              AccessedAPITypes:
                FileTimestamp: [C617.1, 3B52.1]
                NSPrivacyAccessedAPICategoryDiskSpace: E174.1
        """)
        #expect(options.privacyManifest == .declared(PrivacyManifest(
            tracking: true,
            trackingDomains: ["tracker.example.com"],
            collectedDataTypes: [.init(
                type: "NSPrivacyCollectedDataTypeEmailAddress",
                linked: true,
                tracking: false,
                purposes: ["NSPrivacyCollectedDataTypePurposeAppFunctionality"]
            )],
            accessedAPITypes: [
                "NSPrivacyAccessedAPICategoryFileTimestamp": ["C617.1", "3B52.1"],
                "NSPrivacyAccessedAPICategoryDiskSpace": ["E174.1"],
            ]
        )))
    }

    @Test func `A string is the path of a file`() throws {
        #expect(try options("    PrivacyManifest: Privacy/PrivacyInfo.xcprivacy").privacyManifest
            == .file("Privacy/PrivacyInfo.xcprivacy"))
        #expect(try options("    InfoPlist: {}").privacyManifest == nil)
    }

    @Test func `A category that isn't Apple's is an error that lists them`() {
        #expect(error("""
            PrivacyManifest:
              AccessedAPITypes: { Defaults: [CA92.1] }
        """) == """
        Mac.MacOSAppBundle.PrivacyManifest.AccessedAPITypes.Defaults isn't a category of Apple's required-reason APIs: \
        one of FileTimestamp, SystemBootTime, DiskSpace, ActiveKeyboards, UserDefaults
        """)
    }

    @Test func `A category needs reasons, and collected data its type`() {
        #expect(error("""
            PrivacyManifest:
              AccessedAPITypes: { UserDefaults: [] }
        """)?.contains("needs a list of reasons") == true)
        #expect(error("""
            PrivacyManifest:
              CollectedDataTypes: [{ Linked: true }]
        """)?.hasPrefix("Mac.MacOSAppBundle.PrivacyManifest.CollectedDataTypes[0] needs Type") == true)
        #expect(error("""
            PrivacyManifest:
              CollectedDataTypes: [NSPrivacyCollectedDataTypeEmailAddress]
        """) == "Mac.MacOSAppBundle.PrivacyManifest.CollectedDataTypes[0] must be a dictionary, not a string")
    }

    // MARK: Merging and writing

    @Test func `Merging tracks if either does, and joins the rest without repeating it`() {
        let first = PrivacyManifest(
            trackingDomains: ["a.example"],
            collectedDataTypes: [.init(type: "Email", linked: false, tracking: false, purposes: ["P1"])],
            accessedAPITypes: ["UD": ["CA92.1"]]
        )
        let second = PrivacyManifest(
            tracking: true,
            trackingDomains: ["a.example", "b.example"],
            collectedDataTypes: [
                .init(type: "Email", linked: true, tracking: false, purposes: ["P1", "P2"]),
                .init(type: "Name", linked: false, tracking: true, purposes: []),
            ],
            accessedAPITypes: ["UD": ["CA92.1", "1C8F.1"], "Boot": ["35F9.1"]]
        )
        #expect(first.merging(second) == PrivacyManifest(
            tracking: true,
            trackingDomains: ["a.example", "b.example"],
            collectedDataTypes: [
                .init(type: "Email", linked: true, tracking: false, purposes: ["P1", "P2"]),
                .init(type: "Name", linked: false, tracking: true, purposes: []),
            ],
            accessedAPITypes: ["UD": ["CA92.1", "1C8F.1"], "Boot": ["35F9.1"]]
        ))
        #expect(PrivacyManifest().isEmpty)
        #expect(!first.isEmpty)
    }

    @Test func `The file it writes reads back the same, with the categories in order`() throws {
        let manifest = PrivacyManifest(
            trackingDomains: ["a.example"],
            collectedDataTypes: [.init(type: "Email", linked: true, tracking: false, purposes: ["P"])],
            accessedAPITypes: [
                "NSPrivacyAccessedAPICategoryUserDefaults": ["CA92.1"],
                "NSPrivacyAccessedAPICategoryDiskSpace": ["E174.1"],
            ]
        )
        let data = try manifest.data()
        #expect(try PrivacyManifest(propertyListData: data, name: "PrivacyInfo.xcprivacy") == manifest)
        let types = manifest.propertyList["NSPrivacyAccessedAPITypes"] as? [[String: Any]]
        #expect(types?.compactMap { $0["NSPrivacyAccessedAPIType"] as? String } == [
            "NSPrivacyAccessedAPICategoryDiskSpace",
            "NSPrivacyAccessedAPICategoryUserDefaults",
        ])
    }

    @Test func `A field of the wrong type inside an element of a file is an error`() {
        let reasons = """
        <plist version="1.0"><dict><key>NSPrivacyAccessedAPITypes</key><array><dict>
        <key>NSPrivacyAccessedAPIType</key><string>NSPrivacyAccessedAPICategoryUserDefaults</string>
        <key>NSPrivacyAccessedAPITypeReasons</key><string>CA92.1</string>
        </dict></array></dict></plist>
        """
        #expect(throws: BundlerError("""
        Bad.xcprivacy has NSPrivacyAccessedAPITypeReasons, in an element of NSPrivacyAccessedAPITypes, of the wrong type
        """)) {
            try PrivacyManifest(propertyListData: Data(reasons.utf8), name: "Bad.xcprivacy")
        }
        let linked = """
        <plist version="1.0"><dict><key>NSPrivacyCollectedDataTypes</key><array><dict>
        <key>NSPrivacyCollectedDataType</key><string>Email</string>
        <key>NSPrivacyCollectedDataTypeLinked</key><string>yes</string>
        </dict></array></dict></plist>
        """
        #expect(throws: BundlerError.self) {
            try PrivacyManifest(propertyListData: Data(linked.utf8), name: "Bad.xcprivacy")
        }
    }

    @Test func `An empty reason is an error`() {
        #expect(error("""
            PrivacyManifest:
              AccessedAPITypes: { FileTimestamp: [C617.1, " "] }
        """)?.contains("needs a list of reasons, such as [CA92.1], none of them empty") == true)
    }

    @Test func `A file that isn't a privacy manifest is an error`() {
        #expect(throws: BundlerError.self) {
            try PrivacyManifest(propertyListData: Data("not a plist".utf8), name: "Bad.xcprivacy")
        }
        #expect(throws: BundlerError.self) {
            try PrivacyManifest(
                propertyListData: Data(
                    #"<plist version="1.0"><dict><key>NSPrivacyTracking</key><string>no</string></dict></plist>"#
                        .utf8
                ),
                name: "Bad.xcprivacy"
            )
        }
    }

    // MARK: SwiftDuet's declarations

    @Test func `Each SwiftDuet product brings the modules it links`() {
        #expect(PrivacyManifest.swiftDuetModules(linkedBy: ["SwiftDuet"]) == ["SwiftDuet"])
        #expect(PrivacyManifest.swiftDuetModules(linkedBy: ["CassettePacking", "LoopbackRedirect"]) == [
            "Cassette",
            "CassettePacking",
            "LoopbackRedirect",
            "SwiftDuet",
        ])
        #expect(PrivacyManifest.swiftDuetModules(linkedBy: ["Unknown"]).isEmpty)
    }

    @Test func `SwiftDuet's manifests declare its uses of UserDefaults and of the boot time`() throws {
        let directory = Self.repository.appendingPathComponent(PrivacyManifest.swiftDuetDirectory)
        let swiftDuet = try PrivacyManifest(contentsOf: directory.appendingPathComponent("SwiftDuet.xcprivacy"))
        #expect(swiftDuet == PrivacyManifest(accessedAPITypes: [
            "NSPrivacyAccessedAPICategoryUserDefaults": ["CA92.1"],
            "NSPrivacyAccessedAPICategorySystemBootTime": ["35F9.1"],
        ]))
        let loopback = try PrivacyManifest(contentsOf: directory.appendingPathComponent("LoopbackRedirect.xcprivacy"))
        #expect(loopback == PrivacyManifest(accessedAPITypes: [
            "NSPrivacyAccessedAPICategorySystemBootTime": ["35F9.1"],
        ]))
    }

    @Test func `The application's manifest is its own with those of the SwiftDuet modules it links`() throws {
        let package = PackageGraph(
            name: "App",
            minimumMacOSVersion: "14.0",
            products: [PackageGraph.Product(name: "App", isExecutable: true, targets: ["App"])],
            targets: [PackageGraph.Target(
                name: "App",
                targetDependencies: [],
                productDependencies: [
                    PackageGraph.ProductReference(name: "LoopbackRedirect", package: "SwiftDuet"),
                    PackageGraph.ProductReference(name: "Yams", package: "Yams"),
                ]
            )],
            dependencies: [
                PackageGraph.Dependency(
                    identity: "swiftduet",
                    name: "SwiftDuet",
                    path: Self.repository,
                    traits: [],
                    dependencies: []
                ),
                PackageGraph.Dependency(identity: "yams", name: "Yams", path: "/Yams", traits: [], dependencies: []),
            ]
        )
        let context = try AssemblyContext(
            package: package,
            product: package.products[0],
            binDirectory: "/bin",
            version: AppVersion("1.0.0"),
            toolbox: Toolbox(finding: []),
            temporaryDirectory: "/tmp",
            outputDirectory: "/out",
            sandboxArguments: [],
            report: { _ in }
        )
        #expect(context.swiftDuetProducts == ["LoopbackRedirect"])
        let own = PrivacyManifest(accessedAPITypes: ["NSPrivacyAccessedAPICategorySystemBootTime": ["3D61.1"]])
        let (manifest, modules) = try context.privacyManifest(own: own)
        #expect(modules == ["LoopbackRedirect"])
        #expect(manifest.accessedAPITypes == ["NSPrivacyAccessedAPICategorySystemBootTime": ["3D61.1", "35F9.1"]])
    }
}
