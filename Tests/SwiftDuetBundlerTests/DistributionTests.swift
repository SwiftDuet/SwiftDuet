@testable import SwiftDuetBundler
import Foundation
import PathWorks
import Testing

/// `MacOSAppBundle.Distribution`: `Internal` by default, and what `DeveloperID` and `AppStore` require of the profile.
struct DistributionTests {
    /// A Mac App Store profile that satisfies every rule, to which a test adds or changes lines.
    private static let store = """
    Distribution: AppStore
    Category: public.app-category.productivity
    Signature:
      Identity: "Apple Distribution: Example (ABCDE12345)"
      ProvisioningProfile: Store.provisionprofile
    InstallerPackage:
      FileName: Example.pkg
      Identity: "3rd Party Mac Developer Installer: Example (ABCDE12345)"
    """

    /// A profile, `Mac`, whose format has the given lines.
    private func bundle(_ lines: String, warnings: inout [String]) throws(BundlerError) -> MacOSAppBundle {
        let indented = lines.split(separator: "\n", omittingEmptySubsequences: false).map { "    " + $0 }
        let profile = try ProfileDocument(ConfigMapping.parsing(yaml: """
        Mac:
          AppID: org.example.app
          Name: Example
          Version: 1.0.0
          MacOSAppBundle:
        \(indented.joined(separator: "\n"))
        """, file: "Distribute.yaml")).profile(named: "Mac", warnings: &warnings)
        guard case let .macOSAppBundle(options) = profile.format else {
            throw BundlerError("the format isn't MacOSAppBundle")
        }
        return .init(profile: profile, options: options, configurationDirectory: "/Project")
    }

    /// The bundle of a profile with the given lines.
    private func bundle(_ lines: String) throws(BundlerError) -> MacOSAppBundle {
        var warnings: [String] = []
        return try bundle(lines, warnings: &warnings)
    }

    /// The error that reading a profile with the given lines gives, or `nil`.
    private func error(_ lines: String) -> String? {
        do {
            _ = try bundle(lines)
            return nil
        }
        catch {
            return error.message
        }
    }

    // MARK: Internal

    @Test func `Without Distribution, a profile is Internal and needs nothing`() throws {
        let bundle = try bundle("Architectures: [arm64]")
        #expect(bundle.options.distribution == .internal)
        #expect(bundle.warnings.isEmpty)
    }

    @Test func `Internal warns about notarisation and installer packages, which are for the other channels`() throws {
        let bundle = try bundle("""
        Signature: { Identity: "Developer ID Application: Example (ABCDE12345)" }
        Notarization: { KeychainProfile: Example }
        InstallerPackage: { FileName: Example.pkg }
        """)
        #expect(bundle.warnings.count == 2)
        #expect(bundle.warnings.contains { $0.contains("Notarization is for an application that others will run") })
        #expect(bundle.warnings.contains { $0.contains("InstallerPackage is for the App Store") })
    }

    // MARK: DeveloperID

    @Test func `DeveloperID needs a Developer ID Application certificate, and warns without notarisation`() throws {
        #expect(error("Distribution: DeveloperID") == """
        Mac.MacOSAppBundle.Distribution: DeveloperID needs Signature with a Developer ID Application certificate
        """)
        #expect(error("""
        Distribution: DeveloperID
        Signature: { Identity: "Apple Development: Example (ABCDE12345)" }
        """)?.contains("needs a Developer ID Application certificate, and the signing identity is") == true)
        let bundle = try bundle("""
        Distribution: DeveloperID
        Signature: { Identity: "Developer ID Application: Example (ABCDE12345)" }
        """)
        #expect(bundle.warnings.count == 1)
        #expect(bundle.warnings.first?.contains("without Notarization") == true)
        #expect(try self.bundle("""
        Distribution: DeveloperID
        Signature: { Identity: 0123456789ABCDEF0123456789ABCDEF01234567 }
        Notarization: { KeychainProfile: Example }
        """).warnings.isEmpty)
    }

    @Test func `DeveloperID takes a disk image, and refuses an installer package`() throws {
        #expect(error("""
        Distribution: DeveloperID
        Signature: { Identity: "Developer ID Application: Example (ABCDE12345)" }
        InstallerPackage: { FileName: Example.pkg }
        """)?.contains("InstallerPackage is for Distribution: AppStore") == true)
        #expect(try bundle("""
        Distribution: DeveloperID
        Signature: { Identity: "Developer ID Application: Example (ABCDE12345)" }
        DiskImage: { FileName: Example.dmg }
        """).containerFileName == "Example.dmg")
    }

    // MARK: AppStore

    @Test func `A complete App Store profile is sandboxed, and makes an installer package`() throws {
        let bundle = try bundle(Self.store)
        #expect(bundle.warnings.isEmpty)
        #expect(bundle.containerFileName == "Example.pkg")
        #expect(try bundle.requestedEntitlements()["com.apple.security.app-sandbox"] as? Bool == true)
        #expect(bundle.requiredTools.contains(.productbuild))
    }

    @Test func `AppStore needs its certificate, its provisioning profile and a category`() {
        #expect(error(Self.store.replacingOccurrences(
            of: "Apple Distribution: Example (ABCDE12345)",
            with: "Developer ID Application: Example (ABCDE12345)"
        ))?.contains("needs an Apple Distribution certificate") == true)
        #expect(error(Self.store.replacingOccurrences(of: "  ProvisioningProfile: Store.provisionprofile\n", with: ""))?
            .contains("needs Signature.ProvisioningProfile") == true)
        #expect(error(Self.store.replacingOccurrences(of: "Category: public.app-category.productivity\n", with: ""))?
            .contains("needs Category") == true)
    }

    @Test func `AppStore refuses notarisation, disk images, Sandbox false and an unsigned package`() {
        #expect(error(Self.store + "\nNotarization: { KeychainProfile: Example }")?
            .contains("Notarization is for Distribution: DeveloperID") == true)
        #expect(error(
            Self.store.replacingOccurrences(of: "InstallerPackage", with: "DiskImage")
                .replacingOccurrences(of: "Example.pkg", with: "Example.dmg")
        )?
            .contains("DiskImage is for Distribution: DeveloperID or Internal") == true)
        #expect(error(Self.store + "\nCapabilities: { Sandbox: false }")?
            .contains("runs in the App Sandbox: remove Sandbox: false") == true)
        let unsigned = Self.store.components(separatedBy: "InstallerPackage:")[0]
            + "InstallerPackage: { FileName: Example.pkg }"
        #expect(error(unsigned)?.contains("InstallerPackage needs Identity with Distribution: AppStore") == true)
    }

    @Test func `AppStore without an installer package warns that App Store Connect needs one`() throws {
        let lines = Self.store.components(separatedBy: "InstallerPackage:")[0]
        let bundle = try bundle(lines)
        #expect(bundle.warnings.count == 1)
        #expect(bundle.warnings.first?.contains("App Store Connect takes an installer package") == true)
    }

    @Test func `AppStore refuses SwiftDuet's ApplePrivateAPIs trait`() throws {
        let bundle = try bundle(Self.store)
        let product = PackageGraph.Product(name: "App", isExecutable: true, targets: ["App"])
        func package(traits: [String]) -> PackageGraph {
            .init(
                name: "App",
                minimumMacOSVersion: nil,
                products: [product],
                targets: [],
                dependencies: [PackageGraph.Dependency(
                    identity: "swiftduet",
                    name: "SwiftDuet",
                    path: "/SwiftDuet",
                    traits: traits,
                    dependencies: []
                )]
            )
        }
        #expect(throws: BundlerError.self) {
            try bundle.checkPackage(package(traits: ["ApplePrivateAPIs"]), product: product)
        }
        try bundle.checkPackage(package(traits: ["WithAppleSwiftLog"]), product: product)
    }

    // MARK: Containers

    @Test func `A bundle goes in a disk image or an installer package, not in both`() {
        #expect(error("""
        DiskImage: { FileName: Example.dmg }
        InstallerPackage: { FileName: Example.pkg }
        """) == "Mac.MacOSAppBundle has DiskImage and InstallerPackage: a bundle goes in one of them")
    }

    @Test func `A disk image's volume is the name by default, with a link to Applications`() throws {
        let bundle = try bundle("""
        DiskImage: { FileName: Example.dmg }
        ZipArchive: { FileName: Example.zip }
        """)
        #expect(bundle.options.diskImage == MacOSAppBundleOptions.DiskImage(
            fileName: "Example.dmg",
            volumeName: nil,
            applicationsLink: true
        ))
        #expect(bundle.containerFileName == "Example.dmg")
        #expect(bundle.archive?.fileName == "Example.zip")
        #expect(bundle.requiredTools.contains(.diskutil))
        #expect(bundle.warnings.isEmpty)
        #expect(try self.bundle("DiskImage: { FileName: Example.img }").warnings == [
            "Mac.MacOSAppBundle.DiskImage.FileName is Example.img, which doesn't end in .dmg",
        ])
    }

    @Test func `A disk image copies files under their names, and directories' contents, to its root`() throws {
        let directory = try FileSystem.temporaryDirectory()
        defer { try? FileSystem.remove(directory) }
        try FileSystem.createDirectory(directory.appendingPathComponents(["Extras", "Licenses"]))
        try FileSystem.write(Data("a".utf8), to: directory.appendingPathComponent("ReadMe.rtf"))
        try FileSystem.write(Data("b".utf8), to: directory.appendingPathComponents(["Extras", "Licenses", "A.txt"]))
        try FileSystem.write(Data("c".utf8), to: directory.appendingPathComponents(["Extras", "Guide.pdf"]))

        func bundle(_ copy: String, link: Bool = true) throws -> MacOSAppBundle {
            var warnings: [String] = []
            let profile = try ProfileDocument(ConfigMapping.parsing(yaml: """
            Mac:
              AppID: org.example.app
              Name: Example
              Version: 1.0.0
              MacOSAppBundle:
                DiskImage: { FileName: Example.dmg, ApplicationsLink: \(link), Copy: \(copy) }
            """, file: "Distribute.yaml")).profile(named: "Mac", warnings: &warnings)
            guard case let .macOSAppBundle(options) = profile.format else {
                throw BundlerError("the format isn't MacOSAppBundle")
            }
            return .init(profile: profile, options: options, configurationDirectory: directory)
        }

        let image = try bundle("[ReadMe.rtf, Extras]")
        #expect(image.options.diskImage?.copy == ["ReadMe.rtf", "Extras"])
        #expect(image.namedFiles.filter { $0.key == "MacOSAppBundle.DiskImage.Copy" }.map(\.path) == [
            "ReadMe.rtf",
            "Extras",
        ])
        let copies = try image.diskImageCopies(#require(image.options.diskImage))
        #expect(copies.map(\.destination) == ["ReadMe.rtf", "Guide.pdf", "Licenses/A.txt"])
        #expect(copies.map(\.source) == [
            directory.appendingPathComponent("ReadMe.rtf"),
            directory.appendingPathComponents(["Extras", "Guide.pdf"]),
            directory.appendingPathComponents(["Extras", "Licenses", "A.txt"]),
        ])

        // A file can't take the bundle's place, nor the link's while there is one.
        try FileSystem.createDirectory(directory.appendingPathComponents(["Clash", "Example.APP"]))
        try FileSystem.write(Data("d".utf8), to: directory.appendingPathComponents(["Clash", "Example.APP", "x"]))
        try FileSystem.write(Data("e".utf8), to: directory.appendingPathComponent("Applications"))
        #expect(throws: BundlerError.self) {
            try bundle("[Clash]").diskImageCopies(#require(bundle("[Clash]").options.diskImage))
        }
        let link = try bundle("[Applications]")
        let file = directory.appendingPathComponent("Applications")
        #expect(throws: BundlerError("""
        Mac.MacOSAppBundle.DiskImage.Copy would write Applications from \(file), and Applications from the link to \
        /Applications, into the same place: rename one
        """)) {
            try link.diskImageCopies(#require(link.options.diskImage))
        }
        let noLink = try bundle("[Applications]", link: false)
        #expect(try noLink.diskImageCopies(#require(noLink.options.diskImage)).map(\.destination) == ["Applications"])
        #expect(throws: BundlerError("Mac.MacOSAppBundle.DiskImage.Copy has an empty path")) {
            try bundle("['']")
        }
    }

    @Test func `A disk image takes hidden files, such as the Finder's layout and its background`() throws {
        let directory = try FileSystem.temporaryDirectory()
        defer { try? FileSystem.remove(directory) }
        try FileSystem.createDirectory(directory.appendingPathComponents(["Layout", ".background"]))
        try FileSystem.write(Data("a".utf8), to: directory.appendingPathComponents(["Layout", ".DS_Store"]))
        try FileSystem.write(Data("b".utf8), to: directory.appendingPathComponents(["Layout", ".background", "B.png"]))
        try FileSystem.write(Data("c".utf8), to: directory.appendingPathComponent(".VolumeIcon.icns"))
        var warnings: [String] = []
        let profile = try ProfileDocument(ConfigMapping.parsing(yaml: """
        Mac:
          AppID: org.example.app
          Name: Example
          Version: 1.0.0
          MacOSAppBundle:
            DiskImage: { FileName: Example.dmg, Copy: [Layout, .VolumeIcon.icns] }
        """, file: "Distribute.yaml")).profile(named: "Mac", warnings: &warnings)
        guard case let .macOSAppBundle(options) = profile.format, let diskImage = options.diskImage else {
            throw BundlerError("the format isn't MacOSAppBundle with DiskImage")
        }
        let image = MacOSAppBundle(profile: profile, options: options, configurationDirectory: directory)
        #expect(try image.diskImageCopies(diskImage).map(\.destination) == [
            ".DS_Store",
            ".background/B.png",
            ".VolumeIcon.icns",
        ])
    }

    @Test func `A .DS_Store anywhere is a Finder's layout, which goes in through a writable image`() {
        #expect(MacOSAppBundle.isFinderLayout((destination: ".DS_Store", source: "/a/.DS_Store")))
        #expect(MacOSAppBundle.isFinderLayout((destination: "Docs/.DS_Store", source: "/a/Docs/.DS_Store")))
        #expect(!MacOSAppBundle.isFinderLayout((destination: ".background/B.png", source: "/a/B.png")))
        #expect(MacOSAppBundle.diskutilArguments(
            volumeName: "Example",
            source: "/s",
            image: "/t/DiskImage.sparsebundle",
            format: "UDSB"
        ) == [
            "image",
            "create",
            "from",
            "--format",
            "UDSB",
            "--volumeName",
            "Example",
            "/s",
            "/t/DiskImage.sparsebundle",
        ])
    }

    @Test func `The tools' arguments make an APFS image and a package for Applications`() {
        #expect(MacOSAppBundle.diskutilArguments(volumeName: "Example", source: "/s", image: "/o/Example.dmg") == [
            "image",
            "create",
            "from",
            "--format",
            "ULFO",
            "--volumeName",
            "Example",
            "/s",
            "/o/Example.dmg",
        ])
        #expect(MacOSAppBundle.productbuildArguments(bundle: "/a/Example.app", identity: "I", package: "/o/E.pkg") == [
            "--component",
            "/a/Example.app",
            "/Applications",
            "--sign",
            "I",
            "/o/E.pkg",
        ])
        #expect(MacOSAppBundle.productbuildArguments(bundle: "/a/Example.app", identity: nil, package: "/o/E.pkg") == [
            "--component",
            "/a/Example.app",
            "/Applications",
            "/o/E.pkg",
        ])
    }

    @Test func `The compliance check needs nm and plutil, unless it's turned off`() throws {
        var bundle = try bundle("Architectures: [arm64]")
        #expect(bundle.requiredTools.contains(.nm))
        #expect(bundle.requiredTools.contains(.plutil))
        bundle.checksAppleCompliance = false
        #expect(!bundle.requiredTools.contains(.nm))
        #expect(Bundler.Options(manifest: "P", configurations: ["D"], profile: nil, output: "O").checksAppleCompliance)
    }
}
