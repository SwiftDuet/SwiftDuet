@testable import SwiftDuetBundler
import Foundation
import PathWorks
import Testing

/// `WindowsExeFolder.Architectures`: a folder or an archive for each architecture, and what cross-compiling needs.
struct WindowsArchitectureTests {
    /// The architecture that this PC cross-compiles for.
    private let other: WindowsArchitecture = WindowsArchitecture.host == .x86_64 ? .arm64 : .x86_64

    /// The format of a profile with the given lines, indented by four spaces, in its `WindowsExeFolder`.
    private func format(_ lines: String, profileLines: String = "") throws(BundlerError) -> WindowsExeFolder {
        var warnings: [String] = []
        let profile = try ProfileDocument(ConfigMapping.parsing(yaml: """
        Windows:
          AppID: org.example.app
          Name: Example
          Version: "1.2.3"
        \(profileLines)
          WindowsExeFolder:\(lines.isEmpty ? " {}" : "\n" + lines)
        """, file: "Distribute.yaml")).profile(named: "Windows", warnings: &warnings)
        guard case let .windowsExeFolder(options) = profile.format else {
            throw BundlerError("the format isn't WindowsExeFolder")
        }
        return WindowsExeFolder(profile: profile, options: options, configurationDirectory: "/Package")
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

    /// The start of a PE32+ binary for `machine`.
    private func binary(machine: UInt16) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: 0x80 + 24 + 240)
        bytes[0x3C] = 0x80
        bytes.replaceSubrange(0x80 ..< 0x84, with: Array("PE\0\0".utf8))
        bytes[0x84] = UInt8(machine & 0xFF)
        bytes[0x85] = UInt8(machine >> 8)
        bytes[0x98] = 0x0B
        bytes[0x99] = 0x02
        return bytes
    }

    // MARK: Options

    @Test func `Without Architectures there is one folder, in the output directory, built as before`() throws {
        let format = try format("")
        #expect(format.options.architectures.isEmpty)
        #expect(format.parts.count == 1)
        let part = try #require(format.parts.first as? WindowsExeFolder)
        #expect(part.architecture == nil)
        #expect(part.buildArguments.isEmpty)
        #expect(part.directory(in: "/Out") == "/Out")
    }

    @Test func `Architectures are taken once each, and at least one`() throws {
        #expect(try format("    Architectures: [arm64, x86_64, arm64]").options.architectures == [.x86_64, .arm64])
        #expect(error { () throws(BundlerError) in try format("    Architectures: []") }
            == "Windows.WindowsExeFolder.Architectures needs at least one architecture")
        #expect(error { () throws(BundlerError) in try format("    Architectures: [x86]") } != nil)
    }

    @Test func `One architecture goes in the output directory`() throws {
        let part = try #require(format("""
            Architectures: [\(other.rawValue)]
            ZipArchive:
              FileName: Example.zip
        """).parts.first as? WindowsExeFolder)
        #expect(part.architecture == other)
        #expect(part.directory(in: "/Out") == "/Out")
        #expect(part.archive?.fileName == "Example.zip")
    }

    @Test func `Several architectures have a directory or an archive each`() throws {
        let folders = try format("    Architectures: [x86_64, arm64]").parts
        #expect(folders.map { $0.directory(in: "/Out") } == ["/Out/x86_64", "/Out/arm64"])
        #expect(folders.map { $0.destination(in: $0.directory(in: "/Out")) } == ["/Out/x86_64", "/Out/arm64"])

        let archives = try format("""
            Architectures: [x86_64, arm64]
            ZipArchive:
              FileName: Example 1.2.zip
        """).parts
        #expect(archives.map { $0.archive?.fileName } == ["Example 1.2-x86_64.zip", "Example 1.2-arm64.zip"])
        // The debug symbols have the same name for both.
        #expect(archives.map { $0.directory(in: "/Out") } == ["/Out/x86_64", "/Out/arm64"])
    }

    @Test func `The architecture goes before the extension`() {
        #expect(WindowsArchitecture.x86_64.naming("Example.zip") == "Example-x86_64.zip")
        #expect(WindowsArchitecture.arm64.naming("Example") == "Example-arm64")
        #expect(WindowsArchitecture.arm64.naming(".zip") == ".zip-arm64")
    }

    // MARK: Building

    @Test func `The PC's architecture is built as without Architectures`() {
        #expect(WindowsArchitecture.host.buildArguments(linksStatically: false).isEmpty)
        #expect(WindowsArchitecture.host.buildArguments(linksStatically: true) == ["--static-swift-stdlib"])
    }

    @Test func `The other architecture is cross-compiled with the native build system`() throws {
        let arguments = ["--build-system", "native", "--disable-build-manifest-caching", "--triple", other.triple]
        #expect(other.buildArguments(linksStatically: false) == arguments)
        #expect(other.buildArguments(linksStatically: true) == arguments + ["-Xswiftc", "-static-stdlib"])
        let part = try format("    Architectures: [\(other.rawValue)]\n    Packaging: static").parts.first
        #expect(part?.buildArguments == arguments + ["-Xswiftc", "-static-stdlib"])
        #expect(WindowsArchitecture.x86_64.triple == "x86_64-unknown-windows-msvc")
        #expect(WindowsArchitecture.arm64.triple == "aarch64-unknown-windows-msvc")
    }

    @Test func `wrappe doesn't pack for the other architecture`() throws {
        let toolbox = try Toolbox(finding: [Tool.swift])
        let version = try AppVersion("1.2.3")
        let packed = try format("    Architectures: [\(other.rawValue)]\n    Packaging: wrappe")
        #expect(error { () throws(BundlerError) in
            try packed.checkBeforeBuilding(toolbox: toolbox, version: version)
        } == "Windows.WindowsExeFolder.Architectures has \(other.rawValue), which wrappe can't pack for on this PC: "
            + "its runner is \(WindowsArchitecture.host.rawValue). Use Packaging: copy")
        let host = try format("    Architectures: [\(WindowsArchitecture.host.rawValue)]\n    Packaging: wrappe")
        #expect(error { () throws(BundlerError) in
            try host.checkBeforeBuilding(toolbox: toolbox, version: version)
        } == nil)
    }

    // MARK: Binaries

    @Test func `A binary's machine tells its architecture`() throws {
        #expect(try PortableExecutable.machine(of: binary(machine: 0x8664)) == WindowsArchitecture.x86_64.machine)
        #expect(try PortableExecutable.machine(of: binary(machine: 0xAA64)) == WindowsArchitecture.arm64.machine)

        let directory = try FileSystem.temporaryDirectory()
        defer { try? FileSystem.remove(directory) }
        let path = directory.appendingPathComponent("App.exe")
        try FileSystem.write(Data(binary(machine: 0xAA64)), to: path)
        #expect(error { () throws(BundlerError) in try PortableExecutable.check(path, isFor: .arm64) } == nil)
        #expect(error { () throws(BundlerError) in try PortableExecutable.check(path, isFor: .x86_64) }
            == "App.exe is for arm64, instead of x86_64")
        try FileSystem.write(Data(binary(machine: 0x14C)), to: path)
        #expect(error { () throws(BundlerError) in try PortableExecutable.check(path, isFor: .x86_64) }
            == "App.exe is for the machine 0x14C, instead of x86_64")
    }

    @Test func `The other architecture's Visual C++ runtime never comes from the system's directory`() throws {
        let root = try FileSystem.temporaryDirectory()
        defer { try? FileSystem.remove(root) }
        let system = ["System32/vcruntime140.dll", "System32/msvcp140.dll", "System32/user32.dll"]
        for name in system + ["CRT/vcruntime140.dll"] {
            let path = root.appendingPathComponent(name)
            try FileSystem.createDirectory(path.removingLastPathComponent)
            try FileSystem.write(Data(), to: path)
        }
        let runtime = root.appendingPathComponent("CRT")
        func locate(_ name: String) -> WindowsExeFolder.LocatedDLL? {
            WindowsExeFolder.locate(
                name,
                binDirectory: root.appendingPathComponent("bin"),
                runtimeDirectories: [],
                visualCPlusPlusDirectory: runtime,
                systemDirectory: root.appendingPathComponent("System32")
            )
        }
        #expect(locate("vcruntime140.dll")?.path == runtime.appendingPathComponent("vcruntime140.dll"))
        #expect(locate("msvcp140.dll")?.path.isEmpty == true)
        #expect(locate("user32.dll")?.origin == .system)
    }

    @Test func `Visual Studio's runtime is of the version it says is the default`() throws {
        let root = try FileSystem.temporaryDirectory()
        defer { try? FileSystem.remove(root) }
        #expect(VisualStudio.runtimeDirectory(for: .x86_64, in: root) == nil)
        for version in ["14.40.1", "14.44.2"] {
            for name in ["Microsoft.VC143.CRT", "Microsoft.VC143.OpenMP"] {
                try FileSystem.createDirectory(root.appendingPathComponents(["Redist", "MSVC", version, "x64", name]))
            }
        }
        let build = root.appendingPathComponents(["Auxiliary", "Build"])
        try FileSystem.createDirectory(build)
        try FileSystem.write(
            Data("14.40.1\r\n".utf8),
            to: build.appendingPathComponent("Microsoft.VCRedistVersion.default.txt")
        )
        #expect(VisualStudio.runtimeDirectory(for: .x86_64, in: root)
            == root.appendingPathComponents(["Redist", "MSVC", "14.40.1", "x64", "Microsoft.VC143.CRT"]))
        #expect(VisualStudio.runtimeDirectory(for: .arm64, in: root) == nil)
    }

    // MARK: Swift's merge modules

    @Test func `The merge module is beside the toolchain`() {
        #expect(SwiftToolchain.runtimeModule(
            for: .x86_64,
            swift: "/Swift/Toolchains/6.4.2+Asserts/usr/bin/swift.exe"
        ) == "/Swift/Redistributables/6.4.2/rtl.shared.amd64.msm")
        #expect(SwiftToolchain.runtimeModule(for: .arm64, swift: "/Swift/Toolchains/7.0.0/usr/bin/swift.exe")
            == "/Swift/Redistributables/7.0.0/rtl.shared.arm64.msm")
    }

    @Test func `A file's long name follows its short one`() {
        #expect(MergeModule.longName("t9eunu0r.dll|swiftCore.dll") == "swiftCore.dll")
        #expect(MergeModule.longName("dispatch.dll") == "dispatch.dll")
    }

    #if os(Windows)
        /// The merge module of the other architecture, if Swift's installer installed it.
        private static let module: String? = (try? Toolbox(finding: [Tool.swift])).flatMap { toolbox in
            let path = SwiftToolchain.runtimeModule(
                for: WindowsArchitecture.host == .x86_64 ? .arm64 : .x86_64,
                swift: toolbox.path(of: .swift)
            )
            return FileSystem.exists(path) ? path : nil
        }

        @Test(.enabled(if: module != nil, "Swift's installer hasn't got the other architecture's runtime"))
        func `The other architecture's DLLs come out of the merge module`() throws {
            let root = try FileSystem.temporaryDirectory()
            defer { try? FileSystem.remove(root) }
            let directory = root.appendingPathComponent("Swift")
            try MergeModule.extract(#require(Self.module), to: directory, temporaryDirectory: root)
            for name in ["swiftCore.dll", "Foundation.dll", "swift_Concurrency.dll"] {
                try PortableExecutable.check(directory.appendingPathComponent(name), isFor: other)
            }
            #expect(try FileSystem.contents(of: root) == ["Swift"])
        }

        @Test func `A file that isn't a merge module is an error`() throws {
            let root = try FileSystem.temporaryDirectory()
            defer { try? FileSystem.remove(root) }
            let path = root.appendingPathComponent("Not.msm")
            try FileSystem.write(Data("no".utf8), to: path)
            let message = error { () throws(BundlerError) in
                try MergeModule.extract(path, to: root.appendingPathComponent("Out"), temporaryDirectory: root)
            }
            #expect(message?.hasPrefix("\(path) can't be read as a merge module: error ") == true)
        }
    #endif
}
