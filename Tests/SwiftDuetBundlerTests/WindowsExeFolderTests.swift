@testable import SwiftDuetBundler
import Foundation
import PathWorks
import Testing

/// The `WindowsExeFolder` format: its options, the executable's resources and subsystem, the DLLs it copies and the
/// version that wrappe unpacks into.
struct WindowsExeFolderTests {
    /// A profile `Windows` with the given lines, indented by four spaces, in its `WindowsExeFolder`.
    private func profile(
        folder lines: String,
        profileLines: String = "  Icon: Icon.png",
        environment: [String: String] = [:]
    ) throws(BundlerError) -> (Profile, WindowsExeFolderOptions) {
        var warnings: [String] = []
        let profile = try ProfileDocument(ConfigMapping.parsing(yaml: """
        Windows:
          AppID: org.example.app
          Name: Example
          Version: "1.2.3"
        \(profileLines)
          WindowsExeFolder:\(lines.isEmpty ? " {}" : "\n" + lines)
        """, file: "Distribute.yaml")).profile(named: "Windows", warnings: &warnings, environment: environment)
        guard case let .windowsExeFolder(options) = profile.format else {
            throw BundlerError("the format isn't WindowsExeFolder")
        }
        return (profile, options)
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

    /// A product called `App`.
    private let product = PackageGraph.Product(name: "App", isExecutable: true, targets: ["App"])

    // MARK: Options

    @Test func `The defaults: Packaging copy, no console, PerMonitorV2, the folder in the output directory`()
    throws {
        let (profile, options) = try profile(folder: "")
        #expect(options == WindowsExeFolderOptions(
            ico: nil,
            executableName: nil,
            packaging: .copy,
            wrappeCompressionLevel: 22,
            addsVisualCPlusPlusRuntime: false,
            console: false,
            dpiAwareness: .perMonitorV2,
            companyName: nil,
            fileDescription: nil
        ))
        let format = WindowsExeFolder(profile: profile, options: options, configurationDirectory: "/Package")
        #expect(format.requiredTools == [.objdump, .rc, .magick])
        #expect(format.buildArguments.isEmpty)
        #expect(format.destination(in: "/Out") == "/Out")
        #expect(format.outputMarker(for: product) == "App.exe")
        #expect(format.namedFiles.map(\.key) == ["Icon"])
    }

    @Test func `Ico wins over Icon, and wrappe needs wrappe`() throws {
        let (profile, options) = try profile(folder: """
            Ico: App.ico
            Packaging: wrappe
            ExecutableName: Example.exe
            AddVisualC++Runtime: true
        """)
        #expect(options.addsVisualCPlusPlusRuntime)
        #expect(options.executableName == "Example")
        #expect(options.wrappeCompressionLevel == 22)
        let format = WindowsExeFolder(profile: profile, options: options, configurationDirectory: "/Package")
        #expect(format.requiredTools == [.objdump, .rc, .wrappe])
        #expect(format.buildArguments.isEmpty)
        #expect(format.isPacked)
        #expect(format.namedFiles.map(\.key) == ["WindowsExeFolder.Ico"])
        #expect(format.namedFiles.map(\.path) == ["App.ico"])
        #expect(format.outputMarker(for: product) == "Example.exe")
    }

    @Test func `Packaging static links Swift's runtime statically in a release build`() throws {
        let (profile, options) = try profile(folder: "    Packaging: static")
        let format = WindowsExeFolder(profile: profile, options: options, configurationDirectory: "/Package")
        #expect(format.buildArguments == ["--static-swift-stdlib"])
        #expect(format.requiredTools == [.objdump, .rc, .magick])
        #expect(!format.isPacked)
        #expect(format.warnings.isEmpty)
    }

    @Test func `Packaging static in a debug build is packed with wrappe instead, with a warning`() throws {
        let (profile, options) = try profile(
            folder: "    Packaging: static",
            profileLines: "  Configuration: debug"
        )
        let format = WindowsExeFolder(profile: profile, options: options, configurationDirectory: "/Package")
        #expect(format.buildArguments.isEmpty)
        #expect(format.requiredTools == [.objdump, .rc, .wrappe])
        #expect(format.isPacked)
        #expect(format.warnings.count == 1)
        #expect(format.warnings.first?.contains("its folder is packed with wrappe instead") == true)
    }

    @Test func `Without an icon, no tool makes one`() throws {
        let (profile, options) = try profile(folder: "", profileLines: "")
        let format = WindowsExeFolder(profile: profile, options: options, configurationDirectory: "/Package")
        #expect(format.requiredTools == [.objdump, .rc])
        #expect(format.namedFiles.isEmpty)
    }

    @Test func `ExecutableName must be a file's name`() {
        #expect(error { () throws(BundlerError) in
            try profile(folder: "    ExecutableName: bin/app")
        } == #"Windows.WindowsExeFolder.ExecutableName must be a file's name, without / \ : * ? " < > |"#)
        #expect(error { () throws(BundlerError) in
            try profile(folder: "    ExecutableName: .exe")
        } != nil)
        #expect(error { () throws(BundlerError) in
            try profile(folder: "    WrappeCompressionLevel: 23")
        } == "Windows.WindowsExeFolder.WrappeCompressionLevel must be from 0 to 22")
        #expect(error { () throws(BundlerError) in
            try profile(folder: "    DPIAwareness: Never")
        } == "Windows.WindowsExeFolder.DPIAwareness must be one of Unaware, System, PerMonitor, PerMonitorV2")
    }

    // MARK: Signature

    @Test func `A thumbprint loses the spaces and the mark that Windows copies, and has DigiCert's timestamp`()
    throws {
        let (profile, options) = try profile(folder: """
            Signature:
              Thumbprint: "\u{200E}1a2b 3c4d 5e6f 7a8b 9c0d 1e2f 3a4b 5c6d 7e8f 9a0b"
        """)
        let thumbprint = "1a2b3c4d5e6f7a8b9c0d1e2f3a4b5c6d7e8f9a0b"
        #expect(options.signature == WindowsExeFolderOptions.Signature(
            certificate: .thumbprint(thumbprint, machineStore: false),
            timestampServer: "http://timestamp.digicert.com"
        ))
        let format = WindowsExeFolder(profile: profile, options: options, configurationDirectory: "/Package")
        #expect(format.requiredTools == [.objdump, .rc, .magick, .signtool])
        #expect(format.namedFiles.map(\.key) == ["Icon"])
        #expect(try format.signingArguments(#require(options.signature)) == [
            "sign",
            "/fd",
            "SHA256",
            "/sha1",
            thumbprint,
            "/tr",
            "http://timestamp.digicert.com",
            "/td",
            "SHA256",
        ])
    }

    @Test func `A subject in the machine's store, with a timestamp server of the profile's`() throws {
        let (profile, options) = try profile(folder: """
            Signature:
              Subject: Example Ltd
              MachineStore: true
              TimestampServer: https://timestamp.example.com/rfc3161
        """)
        let format = WindowsExeFolder(profile: profile, options: options, configurationDirectory: "/Package")
        #expect(try format.signingArguments(#require(options.signature)) == [
            "sign",
            "/fd",
            "SHA256",
            "/n",
            "Example Ltd",
            "/sm",
            "/tr",
            "https://timestamp.example.com/rfc3161",
            "/td",
            "SHA256",
        ])
    }

    @Test func `A PFX has its password, such as one from the environment, and must exist before building`() throws {
        let lines = """
            Signature:
              File: Signing/Example.pfx
              Password: ($EXAMPLE_PFX_PASSWORD)
              Timestamp: false
        """
        let (profile, options) = try profile(folder: lines, environment: ["EXAMPLE_PFX_PASSWORD": "s3cret"])
        #expect(options.signature?.certificate == .file("Signing/Example.pfx", password: "s3cret"))
        let format = WindowsExeFolder(profile: profile, options: options, configurationDirectory: "/Package")
        #expect(format.namedFiles.map(\.key) == ["Icon", "WindowsExeFolder.Signature.File"])
        #expect(error { () throws(BundlerError) in
            try self.profile(folder: lines)
        } == "($EXAMPLE_PFX_PASSWORD) needs the environment variable EXAMPLE_PFX_PASSWORD, which isn't set")
        #expect(error { () throws(BundlerError) in
            try self.profile(folder: lines, environment: ["EXAMPLE_PFX_PASSWORD": ""])
        } == "Windows.WindowsExeFolder.Signature.Password is empty: give it the PFX's password, or remove it")
        let file = WindowsExeFolder.windowsPath(format.resolve("Signing/Example.pfx"))
        #expect(!file.contains("/"))
        #expect(try format.signingArguments(#require(options.signature)) == [
            "sign",
            "/fd",
            "SHA256",
            "/f",
            file,
            "/p",
            "s3cret",
        ])
    }

    @Test func `Artifact Signing has Microsoft's timestamp, which it can't do without`() throws {
        let (profile, options) = try profile(folder: """
            Signature:
              ArtifactSigning:
                Metadata: metadata.json
                Dlib: Tools/Azure.CodeSigning.Dlib.dll
        """)
        let format = WindowsExeFolder(profile: profile, options: options, configurationDirectory: "/Package")
        #expect(format.namedFiles.map(\.key) == [
            "Icon",
            "WindowsExeFolder.Signature.ArtifactSigning.Metadata",
            "WindowsExeFolder.Signature.ArtifactSigning.Dlib",
        ])
        #expect(try format.signingArguments(#require(options.signature)) == [
            "sign",
            "/fd",
            "SHA256",
            "/dlib",
            WindowsExeFolder.windowsPath(format.resolve("Tools/Azure.CodeSigning.Dlib.dll")),
            "/dmdf",
            WindowsExeFolder.windowsPath(format.resolve("metadata.json")),
            "/tr",
            "http://timestamp.acs.microsoft.com",
            "/td",
            "SHA256",
        ])
        #expect(error { () throws(BundlerError) in
            try self.profile(folder: """
                Signature:
                  ArtifactSigning: { Metadata: metadata.json, Dlib: Azure.CodeSigning.Dlib.dll }
                  Timestamp: false
            """)
        } == """
        Windows.WindowsExeFolder.Signature needs a timestamp with ArtifactSigning, whose certificates last three \
        days: remove Timestamp: false
        """)
    }

    @Test func `A signature needs one certificate, and keys that go with it`() {
        func signatureError(_ lines: String) -> String? {
            error { () throws(BundlerError) in
                try profile(folder: "    Signature:\n" + lines)
            }
        }
        #expect(signatureError("      Timestamp: true") == """
        Windows.WindowsExeFolder.Signature needs one certificate: Thumbprint or Subject, for one in a store; File, \
        for a PFX; or ArtifactSigning
        """)
        #expect(signatureError("      Subject: Example\n      File: Example.pfx") == """
        Windows.WindowsExeFolder.Signature needs one certificate: Thumbprint or Subject, for one in a store; File, \
        for a PFX; or ArtifactSigning, not Subject and File
        """)
        #expect(signatureError("      File: Example.pfx\n      MachineStore: true")
            == "Windows.WindowsExeFolder.Signature.MachineStore goes only with Thumbprint or Subject, a certificate "
            + "in a store")
        #expect(signatureError("      Subject: Example\n      Password: s3cret")
            == "Windows.WindowsExeFolder.Signature.Password goes only with File, a PFX")
        #expect(signatureError("      Thumbprint: 1a2b3c")?.hasPrefix(
            "Windows.WindowsExeFolder.Signature.Thumbprint must be the certificate's SHA-1 thumbprint"
        ) == true)
        #expect(signatureError("      Subject: Example\n      TimestampServer: timestamp.example.com")
            == "Windows.WindowsExeFolder.Signature.TimestampServer must be the http:// or https:// URL of an RFC "
            + "3161 server")
        #expect(signatureError("""
              Subject: Example
              Timestamp: false
              TimestampServer: http://timestamp.example.com
        """) == "Windows.WindowsExeFolder.Signature.TimestampServer can't go with Timestamp: false")
        #expect(signatureError("      ArtifactSigning:\n        Metadata: metadata.json") == """
        Windows.WindowsExeFolder.Signature.ArtifactSigning needs Metadata, the account's JSON file, and Dlib, the \
        path of Azure.CodeSigning.Dlib.dll
        """)
    }

    @Test func `A binary is signed when its certificate table has a size`() throws {
        // A PE32+ header whose optional header starts at 0x98, with 16 data directories from 0x98 + 112.
        var bytes = [UInt8](repeating: 0, count: 0x200)
        bytes[0x3C] = 0x80
        bytes[0x80 ..< 0x84] = [0x50, 0x45, 0, 0]
        bytes[0x98] = 0x0B
        bytes[0x99] = 0x02
        bytes[0x98 + 108] = 16
        #expect(try PortableExecutable.hasSignature(bytes) == false)
        bytes[0x98 + 112 + 4 * 8 + 4] = 0x40
        #expect(try PortableExecutable.hasSignature(bytes) == true)
        bytes[0x98 + 108] = 4
        #expect(try PortableExecutable.hasSignature(bytes) == false)

        // A PE32 header, whose data directories start at 96.
        var pe32 = [UInt8](repeating: 0, count: 0x200)
        pe32[0x3C] = 0x80
        pe32[0x80 ..< 0x84] = [0x50, 0x45, 0, 0]
        pe32[0x98] = 0x0B
        pe32[0x99] = 0x01
        pe32[0x98 + 92] = 16
        pe32[0x98 + 96 + 4 * 8 + 4] = 0x40
        #expect(try PortableExecutable.hasSignature(pe32) == true)

        bytes[0x80] = 0
        #expect(throws: BundlerError.self) {
            try PortableExecutable.hasSignature(bytes)
        }
    }

    @Test func `A failure's message hides the password`() {
        #expect(Subprocess.hide(["s3cret", ""], in: "signtool sign /p s3cret failed: s3cret is wrong")
            == "signtool sign /p ******** failed: ******** is wrong")
    }

    // MARK: Version information

    @Test func `The version information's numbers are X.Y.Z and the build number, each of 16 bits`() throws {
        let version = try AppVersion("1.2.3-beta")
        #expect(try WindowsExeFolder.fileVersion(version, buildNumber: nil) == [1, 2, 3, 0])
        #expect(try WindowsExeFolder.fileVersion(version, buildNumber: 42) == [1, 2, 3, 42])
        #expect(error { () throws(BundlerError) in
            try WindowsExeFolder.fileVersion(version, buildNumber: 65536)
        }?.contains("must be numbers of 65535 or less on Windows") == true)
        #expect(error { () throws(BundlerError) in
            try WindowsExeFolder.fileVersion(AppVersion("2026.70000.1"), buildNumber: nil)
        } != nil)
    }

    @Test func `The resource script has the icon, the manifest and the version information`() throws {
        let (profile, options) = try profile(
            folder: """
                CompanyName: Example "Ltd"
                FileDescription: An example\\app
            """,
            profileLines: """
              Icon: Icon.png
              BuildNumber: 7
              Copyright: © 2026 Example
            """
        )
        let script = try WindowsExeFolder.resourceScript(
            profile: profile,
            options: options,
            version: AppVersion("1.2.3-beta"),
            originalFilename: "Example.exe",
            icon: "C:/Temp/Icon.ico",
            manifest: "C:/Temp/Application.manifest"
        )
        #expect(script == #"""
        // The resources of Example.exe, which sd-cli bundle wrote.
        #pragma code_page(65001)
        LANGUAGE 0x09, 0x01
        1 ICON "C:/Temp/Icon.ico"
        1 24 "C:/Temp/Application.manifest"
        1 VERSIONINFO
        FILEVERSION 1,2,3,7
        PRODUCTVERSION 1,2,3,7
        FILEFLAGSMASK 0x3F
        FILEFLAGS 0x0
        FILEOS 0x40004
        FILETYPE 0x1
        FILESUBTYPE 0x0
        BEGIN
            BLOCK "StringFileInfo"
            BEGIN
                BLOCK "040904B0"
                BEGIN
                    VALUE "CompanyName", "Example ""Ltd"""
                    VALUE "FileDescription", "An example\\app"
                    VALUE "FileVersion", "1.2.3.7"
                    VALUE "InternalName", "Example"
                    VALUE "LegalCopyright", "© 2026 Example"
                    VALUE "OriginalFilename", "Example.exe"
                    VALUE "ProductName", "Example"
                    VALUE "ProductVersion", "1.2.3-beta"
                END
            END
            BLOCK "VarFileInfo"
            BEGIN
                VALUE "Translation", 0x409, 1200
            END
        END
        
        """#)
    }

    @Test func `Without an icon or a company, the script leaves them out, and FileDescription is the Name`() throws {
        let (profile, options) = try profile(folder: "", profileLines: "")
        let script = try WindowsExeFolder.resourceScript(
            profile: profile,
            options: options,
            version: AppVersion("1.2.3"),
            originalFilename: "App.exe",
            icon: nil,
            manifest: "C:/Temp/Application.manifest"
        )
        #expect(!script.contains("ICON"))
        #expect(!script.contains("CompanyName"))
        #expect(!script.contains("LegalCopyright"))
        #expect(script.contains(#"VALUE "FileDescription", "Example""#))
    }

    @Test func `The manifest declares the awareness of the screens' scales`() {
        let v2 = WindowsExeFolder.manifest(dpiAwareness: .perMonitorV2)
        #expect(v2.contains(">true/pm</dpiAware>"))
        #expect(v2.contains(">PerMonitorV2, PerMonitor</dpiAwareness>"))
        #expect(v2.contains(#"level="asInvoker""#))
        #expect(v2.contains("Microsoft.Windows.Common-Controls"))
        #expect(WindowsExeFolder.manifest(dpiAwareness: .unaware).contains(">false</dpiAware>"))
        #expect(WindowsExeFolder.manifest(dpiAwareness: .system).contains(">system</dpiAwareness>"))
        #expect(WindowsExeFolder.manifest(dpiAwareness: .perMonitor).contains(">PerMonitor</dpiAwareness>"))
    }

    // MARK: Compiled resources

    @Test func `A compiled resource file gives its resources, without the empty one that starts it`() throws {
        var bytes: [UInt8] = []
        func append32(_ value: UInt32) {
            bytes += (0 ..< 4).map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) }
        }
        func append16(_ value: UInt16) {
            bytes += [UInt8(value & 0xFF), UInt8(value >> 8)]
        }
        func header(dataSize: UInt32, type: [UInt16], name: [UInt16], language: UInt16) {
            let size = 8 + (type.count + name.count) * 2
            let padded = (size + 3) & ~3
            append32(dataSize)
            append32(UInt32(padded + 16))
            type.forEach(append16)
            name.forEach(append16)
            bytes += [UInt8](repeating: 0, count: padded - size)
            append32(0)
            append16(0x30)
            append16(language)
            append32(0)
            append32(0)
        }
        header(dataSize: 0, type: [0xFFFF, 0], name: [0xFFFF, 0], language: 0)
        header(dataSize: 3, type: [0xFFFF, 24], name: [0xFFFF, 1], language: 0x409)
        bytes += [1, 2, 3, 0]
        header(dataSize: 2, type: Array("MY".utf16) + [0], name: Array("ABC".utf16) + [0], language: 0x816)
        bytes += [9, 8]

        let entries = try ResourceFile.entries(in: bytes)
        #expect(entries == [
            ResourceFile.Entry(type: .number(24), name: .number(1), language: 0x409, data: [1, 2, 3]),
            ResourceFile.Entry(type: .text("MY"), name: .text("ABC"), language: 0x816, data: [9, 8]),
        ])
        #expect(throws: BundlerError.self) {
            try ResourceFile.entries(in: Array(bytes.dropLast()))
        }
    }

    @Test func `The graphical subsystem is written in the optional header`() throws {
        var bytes = [UInt8](repeating: 0, count: 0x200)
        bytes[0x3C] = 0x80
        bytes[0x80 ..< 0x84] = [0x50, 0x45, 0, 0]
        bytes[0x98] = 0x0B
        bytes[0x99] = 0x02
        bytes[0x98 + 68] = 3
        let changed = try PortableExecutable.settingGraphicalSubsystem(of: bytes)
        #expect(changed[0x98 + 68] == 2)
        #expect(changed[0x98 + 69] == 0)
        #expect(changed.count == bytes.count)

        bytes[0x80] = 0
        #expect(throws: BundlerError.self) {
            try PortableExecutable.settingGraphicalSubsystem(of: bytes)
        }
    }

    // MARK: DLLs

    /// What `llvm-objdump -p` writes for an executable, cut down.
    private let objdumpOutput = """
    App.exe:\tfile format coff-x86-64
    
    The Import Tables:
      lookup 0001d0e8 time 00000000 fwd 00000000 name 0001d6c2 addr 0001c0b8
    
        DLL Name: Model.dll
        vma:  Hint/Ord Member-Name Bound-To
        1d4e8      0  $s5Model4MakeV
    
      lookup 0001d100 time 00000000 fwd 00000000 name 0001d6d0 addr 0001c0d0
    
        DLL Name: swiftCore.dll
        vma:  Hint/Ord Member-Name Bound-To
    
        DLL Name: KERNEL32.dll
        DLL Name: api-ms-win-crt-runtime-l1-1-0.dll
        DLL Name: SWIFTCORE.dll
        DLL Name: Gone.dll
    """

    @Test func `The DLLs that objdump lists, each once`() {
        #expect(WindowsExeFolder.importedDLLs(inObjdumpOutput: objdumpOutput) == [
            "Model.dll",
            "swiftCore.dll",
            "KERNEL32.dll",
            "api-ms-win-crt-runtime-l1-1-0.dll",
            "Gone.dll",
        ])
    }

    @Test func `The build's, Swift's and, if asked, the Visual C++ runtime's DLLs are copied with their imports`()
    throws {
        let imports: [String: [String]] = [
            "/Out/App.exe": ["Model.dll", "swiftCore.dll", "KERNEL32.dll", "Gone.dll"],
            "/Build/Model.dll": ["swiftCore.dll", "Foundation.dll"],
            "/Swift/swiftCore.dll": ["vcruntime140.dll", "api-ms-win-crt-runtime-l1-1-0.dll"],
            "/Swift/Foundation.dll": ["swiftCore.dll", "MSVCP140.dll"],
            "/Swift/msvcp140.dll": ["vcruntime140.dll", "vcruntime140_1.dll"],
        ]
        let places: [String: WindowsExeFolder.LocatedDLL] = [
            "Model.dll": .init(name: "Model.dll", path: "/Build/Model.dll", origin: .build),
            "swiftCore.dll": .init(name: "swiftCore.dll", path: "/Swift/swiftCore.dll", origin: .swift),
            "Foundation.dll": .init(name: "Foundation.dll", path: "/Swift/Foundation.dll", origin: .swift),
            "vcruntime140.dll": .init(
                name: "vcruntime140.dll",
                path: "/Windows/System32/vcruntime140.dll",
                origin: .visualCPlusPlusRuntime
            ),
            "MSVCP140.dll": .init(name: "MSVCP140.dll", path: "/Swift/msvcp140.dll", origin: .visualCPlusPlusRuntime),
            "vcruntime140_1.dll": .init(name: "vcruntime140_1.dll", path: "", origin: .visualCPlusPlusRuntime),
            "KERNEL32.dll": .init(name: "KERNEL32.dll", path: "/Windows/System32/KERNEL32.dll", origin: .system),
            "api-ms-win-crt-runtime-l1-1-0.dll": .init(
                name: "api-ms-win-crt-runtime-l1-1-0.dll",
                path: "",
                origin: .system
            ),
        ]
        func select(_ packaging: Packaging, runtime: Bool = false) throws
        -> (copied: [String], missing: [String], runtime: [String]) {
            let selection = try WindowsExeFolder.selectDLLs(
                importedBy: "/Out/App.exe",
                copiesSwiftLibraries: packaging.copiesSwiftLibraries,
                copiesVisualCPlusPlusRuntime: runtime,
                imports: { path throws(BundlerError) in imports[path] ?? [] },
                locate: { places[$0] }
            )
            return (selection.copied.map(\.name), selection.missing, selection.visualCPlusPlusRuntime)
        }
        #expect(try select(.copy).copied == ["Model.dll", "swiftCore.dll", "Foundation.dll"])
        #expect(try select(.copy).missing == ["Gone.dll"])
        #expect(try select(.copy).runtime == ["vcruntime140.dll", "MSVCP140.dll"])
        #expect(try select(.static).copied == ["Model.dll", "swiftCore.dll", "Foundation.dll"])
        #expect(try select(.wrappe).copied == ["Model.dll", "swiftCore.dll", "Foundation.dll"])
        #expect(try select(.system).copied == ["Model.dll"])
        #expect(try select(.system).runtime == [])
        let withRuntime = try select(.copy, runtime: true)
        #expect(withRuntime.copied == [
            "Model.dll",
            "swiftCore.dll",
            "Foundation.dll",
            "vcruntime140.dll",
            "MSVCP140.dll",
        ])
        #expect(withRuntime.missing == ["Gone.dll", "vcruntime140_1.dll"])
        #expect(withRuntime.runtime == [])
        #expect(try select(.static, runtime: true).copied.contains("MSVCP140.dll"))
        #expect(try select(.wrappe, runtime: true).copied.contains("vcruntime140.dll"))
        #expect(try select(.system, runtime: true).copied == ["Model.dll"])
    }

    @Test func `A DLL is found in the build, then the toolchain's directories, then the system's`() throws {
        let root = try FileSystem.temporaryDirectory()
        defer { try? FileSystem.remove(root) }
        for path in [
            "Build/Model.dll",
            "Swift/swiftCore.dll",
            "Runtime/swiftCore.dll",
            "System32/kernel32.dll",
            "Runtime/Foundation.dll",
            "Swift/vcruntime140.dll",
            "Build/msvcp140_1.dll",
        ] {
            try FileSystem.createDirectory(root.appendingPathComponent(path).removingLastPathComponent)
            try FileSystem.write(Data(), to: root.appendingPathComponent(path))
        }
        func locate(_ name: String) -> WindowsExeFolder.LocatedDLL? {
            WindowsExeFolder.locate(
                name,
                binDirectory: root.appendingPathComponent("Build"),
                runtimeDirectories: [root.appendingPathComponent("Swift"), root.appendingPathComponent("Runtime")],
                systemDirectory: root.appendingPathComponent("System32")
            )
        }
        #expect(locate("Model.dll")?.origin == .build)
        #expect(locate("swiftCore.dll")?.path == root.appendingPathComponents(["Swift", "swiftCore.dll"]))
        #expect(locate("Foundation.dll")?.origin == .swift)
        #expect(locate("kernel32.dll")?.origin == .system)
        #expect(locate("API-MS-Win-Core-Path-L1-1-0.dll")?.origin == .system)
        #expect(locate("Gone.dll") == nil)
        #expect(locate("vcruntime140.dll") == .init(
            name: "vcruntime140.dll",
            path: root.appendingPathComponents(["Swift", "vcruntime140.dll"]),
            origin: .visualCPlusPlusRuntime
        ))
        #expect(locate("msvcp140_1.dll")?.origin == .visualCPlusPlusRuntime)
        #expect(locate("concrt140.dll") == .init(name: "concrt140.dll", path: "", origin: .visualCPlusPlusRuntime))
    }

    @Test func `The Visual C++ runtime's DLLs are known by their names`() {
        for name in [
            "vcruntime140.dll",
            "VCRUNTIME140_1.dll",
            "msvcp140.dll",
            "msvcp140_2.dll",
            "msvcp140_atomic_wait.dll",
            "concrt140.dll",
            "vccorlib140.dll",
            "vcomp140.dll",
            "mfc140u.dll",
            "mfcm140.dll",
            "ucrtbase.dll",
        ] {
            #expect(WindowsExeFolder.isVisualCPlusPlusRuntime(name), "\(name)")
        }
        for name in [
            "swiftCore.dll",
            "msvcpModel.dll",
            "mfcTools.dll",
            "vcruntime.dll",
            "vcruntime140.lib",
            "Model.dll",
        ] {
            #expect(!WindowsExeFolder.isVisualCPlusPlusRuntime(name), "\(name)")
        }
    }

    // MARK: wrappe

    @Test func `The unpacked version has the version, the build number and the folder's digest`() throws {
        let digest = "0abc01ff" + String(repeating: "7", count: 56)
        #expect(try Wrappe.unpackVersion(
            version: AppVersion("1.2.3"),
            buildNumber: 9,
            digest: digest
        ) == "1.2.3-9-0abc01ff")
        #expect(try Wrappe.unpackVersion(
            version: AppVersion("1.2.3-beta/2:x"),
            buildNumber: nil,
            digest: digest
        ) == "1.2.3-beta-2-x-0abc01ff")
    }

    #if os(Windows)
        @Test func `SHA-256 gives FIPS 180-4's digests, in one part or in several`() throws {
            func hex(_ bytes: [UInt8]) -> String {
                bytes.map { ($0 < 16 ? "0" : "") + String($0, radix: 16) }.joined()
            }
            let empty = try SHA256()
            #expect(try hex(empty.finalize()) == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
            var abc = try SHA256()
            try abc.update(Array("abc".utf8))
            #expect(try hex(abc.finalize()) == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
            let text = Array("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq".utf8)
            var parts = try SHA256()
            try parts.update(Array(text[..<5]))
            try parts.update(Array(text[5...]))
            #expect(try hex(parts.finalize()) == "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1")
        }
    #endif

    // Elsewhere than on Windows, the digest is sha256sum's, which Linux has.
    #if !os(macOS)
        @Test func `A folder's digest changes with a file's bytes and with its name`() throws {
            let toolbox = try Toolbox(finding: Platform.host == .windows ? [] : [.sha256sum])
            func digest(_ folder: String) throws -> String {
                let temporary = try FileSystem.temporaryDirectory()
                defer { try? FileSystem.remove(temporary) }
                return try FolderDigest.sha256(of: folder, toolbox: toolbox, temporaryDirectory: temporary)
            }
            let root = try FileSystem.temporaryDirectory()
            defer { try? FileSystem.remove(root) }
            try FileSystem.createDirectory(root.appendingPathComponent("Web"))
            try FileSystem.write(Data("a".utf8), to: root.appendingPathComponent("App.exe"))
            try FileSystem.write(Data("<p>".utf8), to: root.appendingPathComponents(["Web", "index.html"]))
            let first = try digest(root)
            #expect(try digest(root) == first)
            try FileSystem.write(Data("<b>".utf8), to: root.appendingPathComponents(["Web", "index.html"]))
            let second = try digest(root)
            #expect(second != first)
            try FileSystem.copy(
                root.appendingPathComponents(["Web", "index.html"]),
                to: root.appendingPathComponents(["Web", "main.html"])
            )
            try FileSystem.remove(root.appendingPathComponents(["Web", "index.html"]))
            #expect(try digest(root) != second)
        }
    #endif
}
