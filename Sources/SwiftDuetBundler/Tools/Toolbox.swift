import Foundation
import PathWorks

// MARK: - Tool

/// A program that sd-cli bundle needs, which it finds on the system and never carries.
public enum Tool: String, CaseIterable, Sendable {
    /// The Swift toolchain's driver, which builds the product and describes the package.
    case swift
    /// git, for the profile's macros, `#GitTag` and `#GitCommit`.
    case git
    /// macOS's image tool, which resizes the icon's PNG.
    case sips
    /// macOS's tool that makes an `.icns` file from an icon set.
    case iconutil
    /// Xcode's asset catalogue compiler, through `xcrun`, which compiles Icon Composer files.
    case actool
    /// macOS's signing tool.
    case codesign
    /// macOS's keychain tool, which lists the signing identities.
    case security
    /// macOS's archiving tool, which zips the bundle for the notary service and for `ZipArchive`.
    case ditto
    /// The client of Apple's notary service, through `xcrun`.
    case notarytool
    /// The tool that staples the notary service's ticket to the bundle, through `xcrun`.
    case stapler
    /// The tool of Xcode's Command Line Tools that shows a Mach-O binary's load commands, and the libraries it links.
    case otool
    /// The C library's tool that lists the shared libraries an ELF binary loads, and where it finds them.
    case ldd
    /// ImageMagick 7's tool, which resizes the icon's PNG on Windows and Linux.
    case magick
    /// The Swift toolchain's `llvm-objdump`, beside `swift`, which lists the DLLs a Windows binary imports.
    case objdump = "llvm-objdump"
    /// The Windows SDK's resource compiler, which compiles an executable's icon, version information and manifest.
    case rc
    /// wrappe, which packs a folder into one executable for Windows or Linux.
    case wrappe
    /// GNU coreutils' tool that computes SHA-256 digests, for the directory that wrappe unpacks into on Linux.
    case sha256sum
    /// PowerShell 7, whose `Compress-Archive` zips the folder for `ZipArchive` on Windows. Windows PowerShell 5.1's
    /// writes the paths in the archive with `\`, which other systems' tools don't take for folders.
    case pwsh
    /// GNU tar, which packs the folder for `TapeArchive` on Linux.
    case tar
    /// XZ Utils' compressor, for `TapeArchive` with `Compressor: xz`.
    case xz
    /// GNU gzip, for `TapeArchive` with `Compressor: gz`.
    case gzip

    /// The program's name on the `PATH`.
    var programName: String {
        #if os(Windows)
            rawValue + ".exe"
        #else
            rawValue
        #endif
    }

    /// How to get the tool, for the message when it's missing.
    var hint: String {
        switch self {
        case .swift: "install Swift from swift.org, and put it on the PATH"
        case .git: "a string of the profile uses #GitTag or #GitCommit; install git, and put it on the PATH"
        case .sips, .iconutil: "it comes with macOS, in /usr/bin"
        case .actool:
            "AppIcon needs Xcode, not only the Command Line Tools: install Xcode and choose it with xcode-select"
        case .codesign, .security, .ditto: "it comes with macOS, in /usr/bin"
        case .notarytool, .stapler:
            "Notarization needs it, from Xcode or its Command Line Tools: install them with xcode-select --install"
        case .otool: "it comes with Xcode's Command Line Tools: install them with xcode-select --install"
        case .ldd: "it comes with the GNU C Library: install your distribution's package of it, such as libc-bin"
        case .magick:
            #if os(Windows)
                "Icon needs ImageMagick 7: install it with winget install ImageMagick.ImageMagick, or give Ico"
            #else
                "Icon needs ImageMagick 7: install your distribution's package of it, such as imagemagick"
            #endif
        case .objdump: "it comes with the Swift toolchain, beside swift.exe; reinstall the toolchain"
        case .rc: "it comes with the Windows SDK, which Swift needs: install it with Visual Studio's installer"
        case .wrappe: "Packaging: wrappe needs wrappe: install Rust, and then wrappe with cargo install wrappe"
        case .sha256sum: "it comes with GNU coreutils: install your distribution's package of it, such as coreutils"
        case .pwsh: "ZipArchive needs PowerShell 7: install it with winget install Microsoft.PowerShell"
        case .tar: "TapeArchive needs GNU tar: install your distribution's package of it, such as tar"
        case .xz: "Compressor: xz needs xz: install your distribution's package of it, such as xz-utils"
        case .gzip: "Compressor: gz needs gzip: install your distribution's package of it, such as gzip"
        }
    }
}

// MARK: - Toolbox

/// The tools found on the system.
public struct Toolbox: Sendable {
    /// The tools found, by tool.
    private var locations: [Tool: String] = [:]

    /// Finds tools, all at once so that the error names every missing one.
    ///
    /// - Parameter tools: The tools the profile needs.
    /// - Throws: ``BundlerError`` listing the missing tools, and how to get each.
    public init(finding tools: some Sequence<Tool>) throws(BundlerError) {
        var missing: [Tool] = []
        for tool in Set(tools).sorted(by: { $0.rawValue < $1.rawValue }) {
            if let location = Self.locate(tool) {
                locations[tool] = location
            }
            else {
                missing.append(tool)
            }
        }
        guard missing.isEmpty else {
            let lines = missing.map { "- \($0.rawValue): \($0.hint)" }
            throw BundlerError("the profile needs tools that aren't on this system:\n" + lines.joined(separator: "\n"))
        }
    }

    /// The location of a tool found by ``init(finding:)``.
    ///
    /// - Parameter tool: The tool, which must have been found.
    /// - Returns: The absolute path of its executable.
    public func path(of tool: Tool) -> String {
        guard let path = locations[tool] else {
            preconditionFailure("\(tool.rawValue) wasn't asked for when the tools were found")
        }
        return path
    }

    /// Where a tool is, or `nil`.
    private static func locate(_ tool: Tool) -> String? {
        if tool == .objdump {
            // The toolchain's, which can read what its linker makes, and not another LLVM's on the PATH.
            return onPath(Tool.swift.programName).map { swift in
                swift.removingLastPathComponent.appendingPathComponent(tool.programName)
            }
            .flatMap { FileManager.default.isExecutableFile(atPath: $0) ? $0 : nil }
        }
        if tool == .rc {
            return onPath(tool.programName) ?? WindowsSDK.resourceCompiler()
        }
        if [.actool, .notarytool, .stapler].contains(tool) {
            guard let xcrun = onPath("xcrun"),
                  let path = try? Subprocess.run(xcrun, ["--find", tool.rawValue]).trimmingWhitespace(),
                  !path.isEmpty else {
                return nil
            }
            return Paths.absolute(path)
        }
        return onPath(tool.programName)
    }

    /// An environment variable's value, or `nil`: on Windows, whose names ignore case, whatever case it has, as the
    /// `Path` that PowerShell and Explorer give processes.
    ///
    /// - Parameters:
    ///   - name: The variable's name.
    ///   - environment: The environment; by default, sd-cli bundle's.
    /// - Returns: The value.
    static func environmentVariable(
        _ name: String,
        in environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> String? {
        #if os(Windows)
            environment.first { $0.key.caseInsensitiveCompare(name) == .orderedSame }?.value
        #else
            environment[name]
        #endif
    }

    /// The absolute path of the first executable called `name` in the `PATH`'s directories, or `nil`.
    static func onPath(_ name: String) -> String? {
        #if os(Windows)
            let separator: Character = ";"
        #else
            let separator: Character = ":"
        #endif
        let path = environmentVariable("PATH") ?? ""
        for directory in path.split(separator: separator) {
            let candidate = Paths.absolute(String(directory)).appendingPathComponent(name)
            if FileManager.default.isExecutableFile(atPath: candidate) {
                return candidate
            }
        }
        return nil
    }
}
