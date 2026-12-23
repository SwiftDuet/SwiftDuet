@testable import SwiftDuetBundler
import Foundation
import PathWorks
import Testing

/// The icons in a profile's `DocumentTypes`: how they're checked, which one each platform takes, and what each format
/// makes of it.
struct DocumentIconsTests {
    /// The profile of the format `format`, with a type for each of `icons`, which are the lines of its icons' keys.
    ///
    /// - Parameters:
    ///   - icons: The icons' keys of each type, in YAML's flow style (such as `Icon: Document.png`).
    ///   - declaration: The `Declaration` of every type.
    ///   - format: The profile's format.
    ///   - lines: Other lines of the profile.
    private func profile(
        _ icons: [String],
        declaration: String = "Exported",
        format: FormatKey,
        lines: String = ""
    ) throws(BundlerError) -> Profile {
        let types = icons.enumerated().map { index, icons in
            let type = declaration == "System" ? "public.type\(index)" : "org.example.type\(index)"
            return """
            { Name: Type \(index), Extensions: [ext\(index), other\(index)], UTI: \(type), \
            MIMEType: application/x-type\(index), Declaration: \(declaration)\(icons.isEmpty ? "" : ", ")\(icons) }
            """
        }
        let yaml = """
        App:
          AppID: org.example.app
          Name: Example
          Version: "1.2.3"
          DocumentTypes: [\(types.joined(separator: ", "))]
        \(lines.isEmpty ? "  \(format.rawValue): {}" : lines)
        """
        var warnings: [String] = []
        let profile = try ProfileDocument(ConfigMapping.parsing(yaml: yaml, file: "Distribute.yaml"))
            .profile(named: "App", warnings: &warnings)
        #expect(warnings.isEmpty)
        return profile
    }

    /// The error that reading a profile with the given icon throws, or `nil`.
    private func error(_ icons: String, declaration: String = "Exported") -> String? {
        do {
            _ = try profile([icons], declaration: declaration, format: .macOSAppBundle)
            return nil
        }
        catch {
            return error.message
        }
    }

    // MARK: The profile

    @Test func `Every way of giving an icon is read`() throws {
        let icons = try profile([
            "",
            "Icon: A.png",
            "MacOSIcon: auto, WindowsIcon: A.ico, FreeDesktopIcon: A.svg",
            "MacOSIcon: A.ICNS",
            "MacOSIcon: { Background: B.png, Image: I.png, Text: Paint }",
            "MacOSIcon: { Text: 2026 }, FreeDesktopIcon: { SVGIcon: A.svg, PNGIcons: { 16: 16.png, 32: 32.png } }",
        ], format: .macOSAppBundle).documentTypes.map(\.icons)
        #expect(icons == [
            DocumentIcons(),
            DocumentIcons(shared: "A.png"),
            DocumentIcons(macOS: .automatic, windows: "A.ico", freeDesktop: .init(svg: "A.svg")),
            DocumentIcons(macOS: .icns("A.ICNS")),
            DocumentIcons(macOS: .layers(.init(background: "B.png", image: "I.png", text: "Paint"))),
            DocumentIcons(
                macOS: .layers(.init(text: "2026")),
                freeDesktop: .init(svg: "A.svg", pngs: [16: "16.png", 32: "32.png"])
            ),
        ])
    }

    @Test(arguments: [
        ("Icon: ''", "Icon must be the path of a PNG"),
        ("MacOSIcon: A.png", "MacOSIcon must be auto, the path of an .icns file, or a dictionary with"),
        ("MacOSIcon: {}", "MacOSIcon must be auto, the path of an .icns file, or a dictionary with"),
        ("MacOSIcon: { Image: '' }", "MacOSIcon.Image must be the path of a PNG"),
        ("WindowsIcon: A.png", "WindowsIcon must be the path of an .ico file"),
        ("FreeDesktopIcon: A.png", "FreeDesktopIcon must be the path of an .svg file, or a dictionary with"),
        ("FreeDesktopIcon: {}", "FreeDesktopIcon must be the path of an .svg file, or a dictionary with"),
        ("FreeDesktopIcon: { SVGIcon: A.png }", "FreeDesktopIcon.SVGIcon must be the path of an .svg file"),
        ("FreeDesktopIcon: { PNGIcons: { 17: A.png } }", "PNGIcons.17 must be a size in pixels that hicolor has"),
        ("FreeDesktopIcon: { PNGIcons: { 16: '' } }", "PNGIcons.16 must be the path of a PNG of 16 by 16 pixels"),
    ])
    func `An icon that isn't valid is an error`(icon: String, message: String) {
        let error = error(icon)
        #expect(error?.hasPrefix("App.DocumentTypes[0].") == true)
        #expect(error?.contains(message) == true, "\(error ?? "no error")")
    }

    @Test func `A type that the system knows can't have layers, only a whole icon`() {
        #expect(error("MacOSIcon: { Text: Paint }", declaration: "System")?
            .contains("MacOSIcon has layers, which macOS takes only from a type's declaration") == true)
        #expect(error("MacOSIcon: { Text: Paint }", declaration: "Imported") == nil)
        #expect(error("MacOSIcon: A.icns", declaration: "System") == nil)
        #expect(error("MacOSIcon: auto", declaration: "System") == nil)
    }

    // MARK: macOS

    /// The format of a bundle for macOS, with a type for each of `icons`.
    private func macOS(
        _ icons: String...,
        declaration: String = "Exported",
        lines: String = ""
    ) throws -> MacOSAppBundle {
        let profile = try profile(icons, declaration: declaration, format: .macOSAppBundle, lines: lines)
        guard case let .macOSAppBundle(options) = profile.format else {
            throw BundlerError("the format isn't MacOSAppBundle")
        }
        return MacOSAppBundle(profile: profile, options: options, configurationDirectory: "/Package")
    }

    @Test func `MacOSIcon replaces Icon, and auto leaves the icon to macOS`() throws {
        let format = try macOS(
            "",
            "Icon: A.png",
            "Icon: A.png, MacOSIcon: auto",
            "Icon: A.png, MacOSIcon: A.icns",
            "Icon: A.png, MacOSIcon: { Background: B.png, Image: I.png, Text: Paint }"
        )
        #expect(format.namedFiles.map(\.key) == [
            "DocumentTypes[1].Icon",
            "DocumentTypes[3].MacOSIcon",
            "DocumentTypes[4].MacOSIcon.Background",
            "DocumentTypes[4].MacOSIcon.Image",
        ])
        #expect(format.namedFiles.map(\.path) == ["A.png", "A.icns", "B.png", "I.png"])
    }

    @Test func `Only the tools that make the icons are needed`() throws {
        func tools(_ icon: String, lines: String = "") throws -> [Tool] {
            try macOS(icon, lines: lines).requiredTools.filter { [.actool, .sips, .iconutil].contains($0) }
        }
        #expect(try tools("") == [])
        #expect(try tools("Icon: A.png, MacOSIcon: auto") == [])
        #expect(try tools("MacOSIcon: A.icns") == [])
        #expect(try tools("MacOSIcon: { Text: Paint }") == [])
        #expect(try tools("Icon: A.png") == [.sips, .iconutil])
        #expect(try tools("MacOSIcon: { Image: I.png }") == [.actool, .sips])
        let appIcon = "  MacOSAppBundle: { AppIcon: App.icon }"
        #expect(try tools("", lines: appIcon) == [.actool])
        #expect(try tools("MacOSIcon: { Image: I.png }", lines: appIcon) == [.actool, .sips])
        #expect(try tools("Icon: A.png", lines: appIcon) == [.actool, .sips, .iconutil])
    }

    /// The elements of `key` in the `Info.plist` of `format`.
    private func infoPlist(_ key: String, of format: MacOSAppBundle) throws -> [[String: Any]] {
        let plist = try MacOSAppBundle.infoPlist(
            profile: format.profile,
            options: format.options,
            version: AppVersion("1.2.3"),
            executableName: "Example",
            minimumSystemVersion: "14.0",
            iconKeys: [:]
        )
        return try #require(plist[key] as? [[String: Any]])
    }

    @Test func `Info.plist refers to a whole icon in the document's type and in its declaration`() throws {
        let format = try macOS("Icon: A.png", "MacOSIcon: A.icns", "MacOSIcon: auto", "")
        let names = ["Document-ext0.icns", "Document-ext1.icns", nil, nil]
        #expect(try infoPlist("CFBundleDocumentTypes", of: format)
            .map { $0["CFBundleTypeIconFile"] as? String } == names)
        let declarations = try infoPlist("UTExportedTypeDeclarations", of: format)
        #expect(declarations.map { $0["UTTypeIconFile"] as? String } == names)
        #expect(declarations.allSatisfy { $0["UTTypeIcons"] == nil })
        let system = try macOS("Icon: A.png", declaration: "System")
        #expect(try infoPlist("CFBundleDocumentTypes", of: system)
            .map { $0["CFBundleTypeIconFile"] as? String } == ["Document-ext0.icns"])
    }

    @Test func `Info.plist has the layers in the type's declaration, only those given`() throws {
        let format = try macOS(
            "MacOSIcon: { Background: B.png, Image: I.png, Text: Paint }",
            "MacOSIcon: { Text: Paint }"
        )
        let declarations = try infoPlist("UTExportedTypeDeclarations", of: format)
        #expect(declarations.map { $0["UTTypeIcons"] as? [String: String] } == [
            [
                "UTTypeIconBackgroundName": "Document-ext0-Background",
                "UTTypeIconBadgeName": "Document-ext0-Image",
                "UTTypeIconText": "Paint",
            ],
            ["UTTypeIconText": "Paint"],
        ])
        #expect(declarations.allSatisfy { $0["UTTypeIconFile"] == nil })
        #expect(try infoPlist("CFBundleDocumentTypes", of: format).allSatisfy { $0["CFBundleTypeIconFile"] == nil })
    }

    // MARK: Windows

    /// The format of a folder for Windows, with a type for each of `icons`.
    private func windows(_ icons: String..., lines: String = "") throws -> WindowsExeFolder {
        let profile = try profile(icons, format: .windowsExeFolder, lines: lines)
        guard case let .windowsExeFolder(options) = profile.format else {
            throw BundlerError("the format isn't WindowsExeFolder")
        }
        return WindowsExeFolder(profile: profile, options: options, configurationDirectory: "/Package")
    }

    @Test func `WindowsIcon replaces Icon, which needs ImageMagick`() throws {
        let format = try windows("", "Icon: A.png", "Icon: A.png, WindowsIcon: A.ico", "MacOSIcon: A.icns")
        #expect(format.namedFiles.map(\.key) == ["DocumentTypes[1].Icon", "DocumentTypes[2].WindowsIcon"])
        #expect(format.namedFiles.map(\.path) == ["A.png", "A.ico"])
        #expect(format.requiredTools == [.objdump, .rc, .magick])
        #expect(try windows("Icon: A.png, WindowsIcon: A.ico").requiredTools == [.objdump, .rc])
    }

    @Test func `The icons have the numbers in the executable that AppIdentity gives`() throws {
        let format = try windows("Icon: A.png", "", "WindowsIcon: C.ico")
        #expect(DocumentType.iconIDs(of: format.profile.documentTypes) == [101, nil, 103])
        let version = try AppVersion("1.2.3")
        let script = try WindowsExeFolder.resourceScript(
            profile: format.profile,
            options: format.options,
            version: version,
            originalFilename: "Example.exe",
            icon: "C:/Temp/Icon.ico",
            documentIcons: [(101, "C:/Temp/Document-101.ico"), (103, "C:/Package/C.ico")],
            manifest: "C:/Temp/Application.manifest"
        )
        #expect(script.contains("""
        1 ICON "C:/Temp/Icon.ico"
        101 ICON "C:/Temp/Document-101.ico"
        103 ICON "C:/Package/C.ico"
        1 24 "C:/Temp/Application.manifest"
        
        """))
        func iconIDs(_ profile: Profile) -> [Substring] {
            Mailbox.source(for: profile, version: version, module: "SDBundlerMailbox")
                .split(separator: "\n")
                .filter { $0.contains(" iconID: ") && !$0.contains("static let") }
                .map { $0.drop { $0 == " " } }
        }
        #expect(iconIDs(format.profile) == ["iconID: 101", "iconID: nil", "iconID: 103"])
        #expect(try iconIDs(macOS("Icon: A.png", "MacOSIcon: A.icns").profile)
            == ["iconID: 101", "iconID: nil"])
    }

    // MARK: Linux

    /// The format of a folder for Linux, with a type for each of `icons`.
    private func linux(
        _ icons: String...,
        declaration: String = "Exported",
        lines: String = "",
        directory: String = "/Package"
    ) throws(BundlerError) -> LinuxElfFolder {
        let profile = try profile(icons, declaration: declaration, format: .linuxElfFolder, lines: lines)
        guard case let .linuxElfFolder(options) = profile.format else {
            throw BundlerError("the format isn't LinuxElfFolder")
        }
        return LinuxElfFolder(profile: profile, options: options, configurationDirectory: directory)
    }

    @Test func `FreeDesktopIcon replaces Icon, and the name is the MIME type's`() throws {
        let format = try linux(
            "",
            "Icon: A.png",
            "Icon: A.png, FreeDesktopIcon: A.svg",
            "Icon: A.png, FreeDesktopIcon: { PNGIcons: { 32: 32.png, 16: 16.png } }"
        )
        // The first is the application's.
        let icons = format.icons.dropFirst()
        #expect(icons.map(\.name) == ["application-x-type1", "application-x-type2", "application-x-type3"])
        #expect(icons.allSatisfy { $0.context == .mimeTypes })
        #expect(icons.map(\.madeSizes) == [HicolorIcon.standardSizes, [], []])
        #expect(format.namedFiles.map(\.key) == [
            "DocumentTypes[1].Icon",
            "DocumentTypes[2].FreeDesktopIcon",
            "DocumentTypes[3].FreeDesktopIcon.PNGIcons.16",
            "DocumentTypes[3].FreeDesktopIcon.PNGIcons.32",
        ])
        #expect(format.namedFiles.map(\.path) == ["A.png", "A.svg", "16.png", "32.png"])
        #expect(format.requiredTools == [.ldd, .magick])
        #expect(try linux("Icon: A.png, FreeDesktopIcon: A.svg").requiredTools == [.ldd])
    }

    @Test func `A type that the system knows keeps the theme's icon, unless it has a FreeDesktopIcon`() throws {
        #expect(try linux("Icon: A.png", declaration: "System").icons.count == 1)
        #expect(try linux("Icon: A.png", declaration: "Imported").icons.count == 2)
        #expect(try linux("FreeDesktopIcon: A.svg", declaration: "System").icons.map(\.name)
            == ["org.example.app", "application-x-type0"])
    }

    @Test func `The declaration of a type with an icon names it, so that it wins over the theme's`() throws {
        let types = try linux("", "Icon: A.png").profile.documentTypes
        #expect(DocumentType.sharedMIMEInfo(for: types) == """
        <?xml version="1.0" encoding="UTF-8"?>
        <mime-info xmlns="http://www.freedesktop.org/standards/shared-mime-info">
          <mime-type type="application/x-type0">
            <comment>Type 0</comment>
            <glob pattern="*.ext0"/>
            <glob pattern="*.other0"/>
          </mime-type>
          <mime-type type="application/x-type1">
            <comment>Type 1</comment>
            <generic-icon name="application-x-type1"/>
            <glob pattern="*.ext1"/>
            <glob pattern="*.other1"/>
          </mime-type>
        </mime-info>
        
        """)
    }

    @Test func `Each of FreeDesktopIcon's PNGs must have its size before building`() throws {
        let directory = try FileSystem.temporaryDirectory()
        defer { try? FileSystem.remove(directory) }
        let file = directory.appendingPathComponent("A.png")
        try FileSystem.write(Data("<svg/>".utf8), to: file)
        let format = try linux("FreeDesktopIcon: { PNGIcons: { 48: A.png } }", directory: directory)
        let error = #expect(throws: BundlerError.self) {
            try format.checkBeforeBuilding(toolbox: Toolbox(finding: []), version: AppVersion("1.0.0"))
        }
        #expect(error?.message
            == "App.DocumentTypes[0].FreeDesktopIcon.PNGIcons.48 names \(file), which isn't a PNG")
    }
}
