@testable import SwiftDuetBundler
import Foundation
import Testing
import WindowsIdentity

/// `WindowsExeFolder.MSIX`: its rules, the package's manifest and images, and the arguments of the tools.
struct WindowsMSIXTests {
    /// Lines of `WindowsExeFolder` with a signature, which sideloading needs.
    private static let signature = "    Signature: { Subject: Example Ltd }\n"
    /// Keys of an `MSIX` for one or more architectures.
    private static let bundle = """
    FileName: Example.msixbundle, Publisher: "CN=Example Ltd, C=PT", PublisherDisplayName: Example
    """

    /// The format of a profile whose `MSIX` has the given keys, in flow style, with other lines, indented by four
    /// spaces, in its `WindowsExeFolder`, and others, by two, in the profile.
    private func format(
        _ keys: String = bundle,
        lines: String = signature,
        profileLines: String = "  Icon: Icon.png",
        appID: String = "org.example.app",
        version: String = "1.2.3"
    ) throws(BundlerError) -> WindowsExeFolder {
        var warnings: [String] = []
        let profile = try ProfileDocument(ConfigMapping.parsing(yaml: """
        Windows:
          AppID: \(appID)
          Name: Example & Co
          Version: "\(version)"
          BuildNumber: 42
        \(profileLines)
          WindowsExeFolder:
        \(lines)
            MSIX: { \(keys) }
        """, file: "Distribute.yaml")).profile(named: "Windows", warnings: &warnings)
        guard warnings.isEmpty, case let .windowsExeFolder(options) = profile.format else {
            throw BundlerError("unexpected warnings or format: \(warnings)")
        }
        return WindowsExeFolder(profile: profile, options: options, configurationDirectory: "/Package")
    }

    /// The error a closure throws, or an empty string.
    private func error(_ body: () throws(BundlerError) -> some Any) -> String {
        do {
            _ = try body()
            return ""
        }
        catch {
            return error.message
        }
    }

    /// The error of a format with the given keys and lines, or an empty string.
    private func error(_ keys: String, lines: String = signature) -> String {
        error { () throws(BundlerError) in try format(keys, lines: lines) }
    }

    /// The error of the checks before building, or an empty string.
    private func checkError(_ make: () throws(BundlerError) -> WindowsExeFolder) -> String {
        error { () throws(BundlerError) in
            let format = try make()
            try format.checkPackageValues(version: AppVersion(format.profile.version))
        }
    }

    /// The manifest of a format, for x86_64.
    private func manifest(_ format: WindowsExeFolder) throws -> String {
        try format.packageManifest(
            #require(format.options.msix),
            executable: "Example.exe",
            version: "1.2.3.42",
            architecture: .x86_64
        )
    }

    // MARK: Options

    @Test func `The keys left out have their defaults`() throws {
        let msix = try #require(format().options.msix)
        #expect(msix.distribution == .sideload)
        #expect(msix.isBundle)
        #expect(msix.identityName == nil && msix.description == nil)
        #expect(msix.minimumSystemVersion == "10.0.19041.0")
        let company = try format(
            "FileName: Example.MSIX, Publisher: CN=Example",
            lines: Self.signature + "    CompanyName: Example Ltd"
        )
        #expect(company.options.msix?.publisherDisplayName == "Example Ltd")
        #expect(company.options.msix?.isBundle == false)
    }

    @Test func `The keys that a package needs, and their values, are checked`() {
        #expect(error("Publisher: CN=A, PublisherDisplayName: A").contains("MSIX needs FileName, the package's name"))
        #expect(error("FileName: A.zip, Publisher: CN=A, PublisherDisplayName: A").contains("must end in .msix"))
        #expect(error("FileName: A.msix, PublisherDisplayName: A").contains("MSIX needs Publisher"))
        #expect(error("FileName: A.msix, Publisher: Example Ltd, PublisherDisplayName: A")
            .contains("isn't a distinguished name"))
        #expect(error("FileName: A.msix, Publisher: CN=A").contains("needs PublisherDisplayName"))
        let valid = "FileName: A.msix, Publisher: CN=A, PublisherDisplayName: A"
        #expect(error(valid) == "")
        #expect(error(valid + ", IdentityName: a_b").contains("MSIX.IdentityName is a_b"))
        #expect(error(valid + ", Description: \" a\"").contains("MSIX.Description must have"))
        #expect(error(valid + ", MinimumSystemVersion: \"10.0\"").contains("isn't a version of Windows"))
        #expect(error(valid + ", MinimumSystemVersion: 10.0.17763.0").contains("needs 10.0.19041.0"))
        #expect(error(valid + ", MinimumSystemVersion: 10.0.22000.0") == "")
        #expect(error(valid + ", Distribution: AppStore") != "")
    }

    @Test func `The format's other keys must allow a package`() {
        let one = "FileName: A.msix, Publisher: CN=A, PublisherDisplayName: A"
        let bundle = "FileName: A.msixbundle, Publisher: CN=A, PublisherDisplayName: A"
        let both = Self.signature + "    Architectures: [x86_64, arm64]"
        #expect(error(one, lines: both).contains("an .msix holds a single architecture"))
        #expect(error(bundle, lines: both) == "")
        #expect(error(one, lines: Self.signature + "    Packaging: wrappe").contains("MSIX and Packaging: wrappe"))
        #expect(error(one, lines: Self.signature + "    ZipArchive: { FileName: A.zip }")
            .contains("MSIX and ZipArchive"))
        #expect(error(one, lines: "").contains("MSIX needs Signature"))
        #expect(error(one + ", Distribution: Store", lines: "") == "")
    }

    @Test func `The profile's values must fit in the manifest`() {
        #expect(checkError { () throws(BundlerError) in try format() } == "")
        #expect(checkError { () throws(BundlerError) in try format(profileLines: "") }
            .contains("needs the profile's Icon"))
        #expect(checkError { () throws(BundlerError) in try format(appID: "org.example.my_app") }
            .contains("by default AppID, is org.example.my_app"))
        #expect(checkError { () throws(BundlerError) in
            try format(profileLines: "  Icon: Icon.png\n  URLSchemes: [x]")
        }.contains("2 to 39 characters"))
        #expect(checkError { () throws(BundlerError) in
            try format(profileLines: """
              Icon: Icon.png
              DocumentTypes: [{ Name: A, Extensions: ["a%b"], Declaration: Exported }]
            """)
        }.contains("without %"))
        #expect(checkError { () throws(BundlerError) in
            try format(
                lines: Self.signature + "    Packaging: static",
                profileLines: "  Icon: Icon.png\n  Configuration: debug"
            )
        }.contains("which wrappe would pack"))
    }

    // MARK: Version

    @Test func `The version ends in the build number, or in zero for the Store`() throws {
        let version = try AppVersion("1.2.3")
        #expect(try WindowsExeFolder.packageVersion(version, buildNumber: 42, for: .sideload) == "1.2.3.42")
        #expect(try WindowsExeFolder.packageVersion(version, buildNumber: nil, for: .sideload) == "1.2.3.0")
        #expect(try WindowsExeFolder.packageVersion(version, buildNumber: 42, for: .store) == "1.2.3.0")
        let early = try AppVersion("0.9.0")
        #expect(try WindowsExeFolder.packageVersion(early, buildNumber: 1, for: .sideload) == "0.9.0.1")
        #expect(error { () throws(BundlerError) in
            try WindowsExeFolder.packageVersion(early, buildNumber: 1, for: .store)
        }.contains("the Store takes none that begins with 0"))
    }

    // MARK: Result

    @Test func `The output directory gets the package, made of each architecture's folder`() throws {
        let format = try format(lines: Self.signature + "    Architectures: [x86_64, arm64]")
        #expect(format.containerFileName == "Example.msixbundle")
        #expect(format.archive == nil)
        #expect(format.parts.count == 2)
        #expect(Set(format.requiredTools).isSuperset(of: [.makeappx, .makepri, .magick, .signtool]))
    }

    @Test func `A package to sideload without the Visual C++ runtime has a warning`() throws {
        #expect(try format().warnings.first?.contains("AddVisualC++Runtime: true") == true)
        #expect(try format(lines: Self.signature + "    AddVisualC++Runtime: true").warnings.isEmpty)
        let store = "FileName: A.msix, Distribution: Store, Publisher: CN=A, PublisherDisplayName: A"
        #expect(try format(store).warnings.isEmpty)
    }

    // MARK: Manifest

    @Test func `The manifest identifies the application and describes it`() throws {
        let xml = try manifest(format())
        #expect(xml.contains("""
        <Identity Name="org.example.app" Publisher="CN=Example Ltd, C=PT" Version="1.2.3.42" \
        ProcessorArchitecture="x64"/>
        """))
        #expect(xml.contains("<DisplayName>Example &amp; Co</DisplayName>"))
        #expect(xml.contains("<Description>Example &amp; Co</Description>"))
        #expect(xml.contains(#"MinVersion="10.0.19041.0" MaxVersionTested="10.0.26100.0""#))
        #expect(xml.contains(#"Executable="Example.exe" uap10:RuntimeBehavior="packagedClassicApp""#))
        #expect(xml.contains(#"<rescap:Capability Name="runFullTrust"/>"#))
        #expect(xml.contains("Microsoft.VCLibs.140.00.UWPDesktop"))
        #expect(!xml.contains("windows.protocol") && !xml.contains("windows.fileTypeAssociation"))
        #expect(try XMLDocumentCheck.isWellFormed(xml))
    }

    @Test func `With the Visual C++ runtime in the package, it needs no other`() throws {
        let xml = try manifest(format(lines: Self.signature + "    AddVisualC++Runtime: true"))
        #expect(!xml.contains("PackageDependency"))
    }

    @Test func `A newer minimum than the version tested raises it`() throws {
        let xml = try manifest(format("""
        FileName: A.msix, Publisher: CN=A, PublisherDisplayName: A, MinimumSystemVersion: 10.0.30000.0
        """))
        #expect(xml.contains(#"MinVersion="10.0.30000.0" MaxVersionTested="10.0.30000.0""#))
    }

    @Test func `The manifest declares the URL schemes and the document types`() throws {
        let xml = try manifest(format(profileLines: """
          Icon: Icon.png
          URLSchemes: [Example-App]
          DocumentTypes:
            - Name: Example Document
              Extensions: [EXM, exm2]
              MIMEType: application/x-Example
              Declaration: Exported
              Icon: Doc.png
            - { Name: PNG, Extensions: [png], Declaration: System }
        """))
        #expect(xml.contains(#"<uap3:Protocol Name="example-app" Parameters="&quot;%1&quot;"/>"#))
        #expect(xml.contains(#"<uap3:FileTypeAssociation Name="exm" Parameters="&quot;%1&quot;">"#))
        #expect(xml.contains(#"<uap:FileType ContentType="application/x-example">.exm</uap:FileType>"#))
        #expect(xml.contains(#"<uap:FileType ContentType="application/x-example">.exm2</uap:FileType>"#))
        #expect(xml.contains(#"<uap:Logo>Assets\Document-1.png</uap:Logo>"#))
        #expect(xml.contains("<uap:FileType>.png</uap:FileType>"))
        #expect(!xml.contains("Document-2"))
        #expect(try XMLDocumentCheck.isWellFormed(xml))
    }

    @Test func `The manifest gives the clicks on notifications to the class that SwiftDuet registers`() throws {
        let xml = try manifest(format())
        let classID = ToastActivator.classID(applicationID: "org.example.app")
        #expect(UUID(uuidString: classID) != nil)
        #expect(xml.contains(#"<com:Class Id="\#(classID)""#))
        #expect(xml.contains(#"ToastActivatorCLSID="\#(classID)""#))
        #expect(xml.contains(#"Arguments="-ToastActivated""#))
    }

    @Test func `An extension that can't name an association has a digest instead`() throws {
        let format = try format(profileLines: """
          Icon: Icon.png
          DocumentTypes: [{ Name: C++, Extensions: [c++], Declaration: System }]
        """)
        let name = WindowsExeFolder.associationName(of: format.profile.documentTypes[0])
        #expect(name.hasPrefix("type-") && name.count == 21)
        #expect(name == name.lowercased())
    }

    // MARK: Tools

    @Test func `The tools get their arguments`() {
        #expect(WindowsExeFolder.packArguments(folder: "C:/Work/A", package: "C:/Out/A.msix")
            == ["pack", "/o", "/h", "SHA256", "/d", #"C:\Work\A"#, "/p", #"C:\Out\A.msix"#])
        #expect(WindowsExeFolder.bundleArguments(packages: "C:/Work", version: "1.2.3.0", bundle: "C:/A.msixbundle")
            == ["bundle", "/o", "/bv", "1.2.3.0", "/d", #"C:\Work"#, "/p", #"C:\A.msixbundle"#])
        let image = WindowsExeFolder.PackageImage(name: "Tile.scale-200.png", size: 300, iconSize: 150)
        let arguments = WindowsExeFolder.imageArguments([image], from: "C:/Icon.png", in: "C:/Assets")
        #expect(arguments.joined(separator: " ") == """
        C:/Icon.png -background none -gravity center ( +clone -resize 150x150 -extent 300x300 -write \
        C:/Assets/Tile.scale-200.png +delete ) null:
        """)
    }

    @Test func `Each image has a name of its own and the size that its name says`() {
        let images = WindowsExeFolder.applicationImages
        #expect(Set(images.map(\.name)).count == images.count)
        #expect(images.first { $0.name == "Square44x44Logo.scale-125.png" }?.size == 55)
        #expect(images.first { $0.name == "StoreLogo.scale-125.png" }?.size == 63)
        #expect(images.first { $0.name == "Square150x150Logo.scale-200.png" }?.size == 300)
        #expect(images.contains { $0.name == "Square44x44Logo.targetsize-16_altform-unplated.png" && $0.size == 16 })
    }

    // MARK: Icons

    @Test func `The largest image of an icon file is found`() throws {
        /// The directory entry of an image.
        func entry(width: UInt8, depth: UInt8) -> [UInt8] {
            [width, width, 0, 0, 1, 0, depth, 0] + [UInt8](repeating: 0, count: 8)
        }
        let file: [UInt8] = [0, 0, 1, 0, 3, 0]
            + entry(width: 48, depth: 32) + entry(width: 0, depth: 8) + entry(width: 0, depth: 32)
        #expect(try IconFile.largestImage(in: file) == 2)
        let png = Array("\u{89}PNG\r\n\u{1A}\n".utf8)
        #expect(error { () throws(BundlerError) in try IconFile.largestImage(in: png) } != "")
    }
}

/// Reads XML as `makeappx` does, to find mistakes in the text that the bundler writes.
private enum XMLDocumentCheck {
    /// Whether every element of `xml` that opens closes in order, without a parser, which Foundation has in another
    /// module outside Apple's platforms.
    static func isWellFormed(_ xml: String) throws -> Bool {
        var open: [Substring] = []
        for tag in xml.matches(of: /<(\/?)([A-Za-z0-9:]+)(?:[^>"]|"[^"]*")*?(\/?)>/) {
            if !tag.output.1.isEmpty {
                guard open.popLast() == tag.output.2 else {
                    return false
                }
            }
            else if tag.output.3.isEmpty {
                open.append(tag.output.2)
            }
        }
        return open.isEmpty
    }
}
