@testable import SwiftDuetBundler
import Foundation
import PathWorks
import Testing

/// A profile's `DocumentTypes`: how it's checked, and what each format and the mailbox make of it.
struct DocumentTypesTests {
    /// A whole type, of the application's own format.
    private static let vending = """
    { Name: Vending & Co, Extensions: [vending, Vend], UTI: org.example.vending, \
    MIMEType: application/x-vending, Declaration: Exported }
    """
    /// A type of another application.
    private static let coins = """
    { Name: Coins, Extensions: [coins], UTI: com.other.coins, MIMEType: application/x-coins, \
    Declaration: Imported, ConformsTo: [public.json], Role: Viewer }
    """
    /// A type that the system knows.
    private static let png = """
    { Name: Image, Extensions: [png], UTI: public.png, MIMEType: image/png, Declaration: System }
    """

    /// The profile of the format `format`, with the given elements of `DocumentTypes`, and keys of the format.
    private func profile(
        _ types: [String],
        format: FormatKey = .linuxElfFolder,
        keys: String = "{}"
    ) throws(BundlerError) -> Profile {
        let yaml = """
        App:
          AppID: org.example.app
          Name: Example
          Version: "1.2.3"
          DocumentTypes: [\(types.joined(separator: ", "))]
          \(format.rawValue): \(keys)
        """
        var warnings: [String] = []
        let profile = try ProfileDocument(ConfigMapping.parsing(yaml: yaml, file: "Distribute.yaml"))
            .profile(named: "App", warnings: &warnings)
        #expect(warnings.isEmpty)
        return profile
    }

    /// The error that reading a profile with the given types throws, or `nil`.
    private func error(_ types: String..., format: FormatKey = .linuxElfFolder) -> String? {
        do {
            _ = try profile(types, format: format)
            return nil
        }
        catch {
            return error.message
        }
    }

    // MARK: The profile

    @Test func `The types are read in order, with their defaults`() throws {
        let types = try profile([Self.vending, Self.coins]).documentTypes
        #expect(types.map(\.name) == ["Vending & Co", "Coins"])
        #expect(types[0].extensions == ["vending", "Vend"])
        #expect(types[0].conformsTo == ["public.data", "public.content"])
        #expect(types[0].role == .editor)
        #expect(types[1].conformsTo == ["public.json"])
        #expect(types[1].role == .viewer)
        #expect(try profile([]).documentTypes.isEmpty)
    }

    @Test(arguments: [
        ("{ Extensions: [a], Declaration: System }", "needs Name"),
        ("{ Name: A, Declaration: System }", "needs Extensions"),
        ("{ Name: A, Extensions: [a] }", "needs Declaration"),
        ("{ Name: A, Extensions: [.a], Declaration: System }", "which isn't an extension"),
        ("{ Name: A, Extensions: ['*'], Declaration: System }", "which isn't an extension"),
        ("{ Name: A, Extensions: [a], Declaration: Mine }", "must be one of Exported, Imported, System"),
        ("{ Name: A, Extensions: [a], Declaration: System, UTI: image }", "which isn't a uniform type identifier"),
        ("{ Name: A, Extensions: [a], Declaration: System, UTI: org.a_b }", "which isn't a uniform type identifier"),
        ("{ Name: A, Extensions: [a], Declaration: Exported, UTI: public.png }", "use Declaration: System"),
        ("{ Name: A, Extensions: [a], Declaration: Imported, UTI: com.apple.x }", "use Declaration: System"),
        ("{ Name: A, Extensions: [a], Declaration: System, MIMEType: png }", "which isn't a MIME type"),
        ("{ Name: A, Extensions: [a], Declaration: System, MIMEType: text/a;b }", "which isn't a MIME type"),
    ])
    func `A type that isn't valid is an error`(type: String, message: String) {
        // The platform that needs no identifier, so that only the type's own error remains.
        let error = error(type, format: .windowsExeFolder)
        #expect(error?.hasPrefix("App.DocumentTypes[0]") == true)
        #expect(error?.contains(message) == true)
    }

    @Test func `Each platform needs only its own identifier`() {
        let withUTI = "{ Name: A, Extensions: [a], UTI: org.example.a, Declaration: Exported }"
        let withMIMEType = "{ Name: A, Extensions: [a], MIMEType: application/x-a, Declaration: Exported }"
        #expect(error(withUTI, format: .macOSAppBundle) == nil)
        #expect(error(withMIMEType, format: .macOSAppBundle)?.contains("needs UTI") == true)
        #expect(error(withMIMEType, format: .linuxElfFolder) == nil)
        #expect(error(withUTI, format: .linuxElfFolder)?.contains("needs MIMEType") == true)
    }

    @Test func `Two types can't have the same extension or UTI`() {
        let same = "{ Name: B, Extensions: [VEND], MIMEType: application/x-b, Declaration: Exported }"
        #expect(error(Self.vending, same)?.contains("the extension VEND, which another type") == true)
        let sameUTI = """
        { Name: B, Extensions: [b], UTI: org.example.Vending, MIMEType: application/x-b, Declaration: Exported }
        """
        #expect(error(Self.vending, sameUTI)?.contains("the UTI org.example.Vending, which another type") == true)
    }

    // MARK: macOS

    /// The `Info.plist` of a bundle with the given types.
    private func infoPlist(_ types: [String], keys: String = "{}") throws -> [String: Any] {
        let profile = try profile(types, format: .macOSAppBundle, keys: keys)
        guard case let .macOSAppBundle(options) = profile.format else {
            throw BundlerError("the format isn't MacOSAppBundle")
        }
        return try MacOSAppBundle.infoPlist(
            profile: profile,
            options: options,
            version: AppVersion("1.2.3"),
            executableName: "Example",
            minimumSystemVersion: "14.0",
            iconKeys: [:]
        )
    }

    @Test func `Info.plist refers to every type, and declares those that aren't the system's`() throws {
        let plist = try infoPlist([Self.vending, Self.coins, Self.png])
        let documents = try #require(plist["CFBundleDocumentTypes"] as? [[String: Any]])
        #expect(documents.map { $0["CFBundleTypeName"] as? String } == ["Vending & Co", "Coins", "Image"])
        #expect(documents.map { $0["CFBundleTypeRole"] as? String } == ["Editor", "Viewer", "Editor"])
        #expect(documents.map { $0["LSHandlerRank"] as? String } == ["Owner", "Default", "Default"])
        #expect(documents.map { $0["LSItemContentTypes"] as? [String] }
            == [["org.example.vending"], ["com.other.coins"], ["public.png"]])

        let exported = try #require(plist["UTExportedTypeDeclarations"] as? [[String: Any]])
        #expect(exported.count == 1)
        #expect(exported[0]["UTTypeIdentifier"] as? String == "org.example.vending")
        #expect(exported[0]["UTTypeDescription"] as? String == "Vending & Co")
        #expect(exported[0]["UTTypeConformsTo"] as? [String] == ["public.data", "public.content"])
        #expect(exported[0]["UTTypeTagSpecification"] as? [String: [String]] == [
            "public.filename-extension": ["vending", "Vend"],
            "public.mime-type": ["application/x-vending"],
        ])
        let imported = try #require(plist["UTImportedTypeDeclarations"] as? [[String: Any]])
        #expect(imported.map { $0["UTTypeIdentifier"] as? String } == ["com.other.coins"])
    }

    @Test func `Info.plist has none of the keys without types, and InfoPlist replaces them`() throws {
        let none = try infoPlist([])
        #expect(none["CFBundleDocumentTypes"] == nil)
        #expect(none["UTExportedTypeDeclarations"] == nil)
        let system = try infoPlist([Self.png])
        #expect(system["UTExportedTypeDeclarations"] == nil)
        #expect(system["UTImportedTypeDeclarations"] == nil)
        let replaced = try infoPlist(
            [Self.vending],
            keys: "{ InfoPlist: { CFBundleDocumentTypes: [{ CFBundleTypeName: Mine }] } }"
        )
        let documents = replaced["CFBundleDocumentTypes"] as? [[String: Any]]
        #expect(documents?.map { $0["CFBundleTypeName"] as? String } == ["Mine"])
    }

    // MARK: Linux

    @Test func `The desktop entry takes files, and lists the MIME types`() throws {
        func lines(_ keys: String) throws -> [Substring] {
            let profile = try profile([Self.vending, Self.png], keys: keys)
            guard case let .linuxElfFolder(options) = profile.format else {
                throw BundlerError("the format isn't LinuxElfFolder")
            }
            return try LinuxElfFolder.desktopEntry(
                profile: profile,
                options: options,
                version: AppVersion("1.2.3"),
                executableName: "example"
            ).split(separator: "\n")
        }
        #expect(try lines("{}").contains("Exec=example %U"))
        #expect(try lines("{}").contains("MimeType=application/x-vending;image/png;"))
        #expect(try lines("{ DesktopEntry: { MimeType: [text/plain, image/png] } }")
            .contains("MimeType=text/plain;image/png;application/x-vending;"))
    }

    @Test func `The MIME types that aren't the system's are declared in XML`() throws {
        #expect(try DocumentType.sharedMIMEInfo(for: profile([Self.vending, Self.png]).documentTypes) == """
        <?xml version="1.0" encoding="UTF-8"?>
        <mime-info xmlns="http://www.freedesktop.org/standards/shared-mime-info">
          <mime-type type="application/x-vending">
            <comment>Vending &amp; Co</comment>
            <glob pattern="*.vending"/>
            <glob pattern="*.vend"/>
          </mime-type>
        </mime-info>
        
        """)
        #expect(try DocumentType.sharedMIMEInfo(for: profile([Self.png]).documentTypes) == nil)
    }

    // MARK: The mailbox

    @Test func `AppIdentity has the types, an empty array without them`() throws {
        let version = try AppVersion("1.2.3")
        let declaration = "public static let documentTypes: \(Mailbox.documentTypesType)"
        let windowsOnly = "{ Name: Notes, Extensions: [note], Declaration: Exported }"
        let types = try profile([Self.vending, windowsOnly], format: .windowsExeFolder)
        #expect(Mailbox.source(for: types, version: version, module: "SDBundlerMailbox").contains("""
            \(declaration) = [
                (
                    name: "Vending & Co",
                    extensions: ["vending", "Vend"],
                    mimeType: "application/x-vending",
                    iconID: nil
                ),
                (
                    name: "Notes",
                    extensions: ["note"],
                    mimeType: nil,
                    iconID: nil
                ),
            ]
        
        """))
        let empty = try Mailbox.source(for: profile([]), version: version, module: "SDBundlerMailbox")
        #expect(empty.contains("\(declaration) = []\n"))
    }
}
