import Foundation
import PathWorks

// MARK: - Tool

/// External CLI executable required by `sd-cli bundle`, resolved from the host system rather than bundled.
public enum Tool: String, CaseIterable, Sendable {
    /// Swift toolchain driver used to build products and inspect package graphs.
    case swift
    /// `git` CLI used to resolve `#GitTag` and `#GitCommit` macros.
    case git
    /// macOS image tool used to resize PNG icons.
    case sips
    /// macOS utility converting `.iconset` directories into `.icns` files.
    case iconutil
    /// Xcode asset catalogue compiler (`xcrun actool`) used to compile Icon Composer bundles and the images of the
    /// documents' icons.
    case actool
    /// macOS code-signing CLI.
    case codesign
    /// macOS keychain tool used to list signing identities.
    case security
    /// macOS archiving utility used to zip bundles for notarisation and `ZipArchive`.
    case ditto
    /// Apple notarisation client (`xcrun notarytool`).
    case notarytool
    /// Apple ticket stapling tool (`xcrun stapler`).
    case stapler
    /// Xcode Command Line Tools inspector used to list Mach-O load commands and linked libraries, and the Objective-C
    /// selectors that the compliance check looks for.
    case otool
    /// Xcode Command Line Tools symbol lister, whose imported symbols the compliance check looks for.
    case nm
    /// macOS debug symbol extractor (`dsymutil`) used when `DebugSymbols: separate`.
    case dsymutil
    /// Symbol stripper (`strip`) used on macOS and Linux when `DebugSymbols` is `separate` or `none`.
    case strip
    /// GNU binutils `objcopy` used on Linux to split debug symbols when `DebugSymbols: separate`.
    case objcopy
    /// LLVM `lld` linker (`ld.lld`) selected by `LinuxBuilding.Linker: lld`.
    case lld = "ld.lld"
    /// `mold` linker selected by `LinuxBuilding.Linker: mold`.
    case mold
    /// GNU `gold` linker (`ld.gold`) selected by `LinuxBuilding.Linker: gold`.
    case gold = "ld.gold"
    /// macOS property list tool, which checks the property lists written into a bundle.
    case plutil
    /// macOS disk utility, whose `image` command makes `DiskImage`.
    case diskutil
    /// macOS installer package builder, which makes `InstallerPackage`.
    case productbuild
    /// GNU/libc tool listing shared library dependencies and resolved paths for ELF binaries.
    case ldd
    /// ImageMagick 7 CLI used to resize PNG icons on Windows and Linux.
    case magick
    /// Swift toolchain `llvm-objdump` (located beside `swift`) listing DLL imports of Windows binaries.
    case objdump = "llvm-objdump"
    /// Windows SDK resource compiler compiling icons, version metadata, and manifests.
    case rc
    /// Windows SDK code-signing tool, which gives Windows binaries their Authenticode signatures.
    case signtool
    /// Windows SDK tool that makes MSIX packages and bundles of them.
    case makeappx
    /// Windows SDK tool that indexes the images of an MSIX package by their size.
    case makepri
    /// `wrappe` packer turning distribution folders into self-extracting executables on Windows and Linux.
    case wrappe
    /// GNU coreutils SHA-256 utility used on Linux to hash folder contents for `wrappe` version tags.
    case sha256sum
    /// PowerShell 7 CLI whose `Compress-Archive` zips Windows folders (`ZipArchive`). Windows PowerShell 5.1 writes `\`
    /// path separators that other platforms fail to parse as folders.
    case pwsh
    /// GNU `tar` used for `TapeArchive` on Linux.
    case tar
    /// XZ compressor used for `TapeArchive` with `Compressor: xz`.
    case xz
    /// GNU `gzip` used for `TapeArchive` with `Compressor: gz`.
    case gzip
    /// Flatpak's CLI, which finds the installed runtimes and makes the single file of `Flatpak`.
    case flatpak
    /// The builder that installs into a repository what the manifest of `Flatpak` says.
    case flatpakBuilder = "flatpak-builder"
    /// AppStream's CLI, with which `flatpak-builder` reads the `MetaInfo` of `Flatpak`.
    case appstreamcli

    /// Executable file name searched on `PATH`.
    var programName: String {
        #if os(Windows)
            rawValue + ".exe"
        #else
            rawValue
        #endif
    }

    /// Installation guidance included in missing-tool error messages.
    var hint: String {
        switch self {
        case .swift: "install Swift from swift.org, and put it on the PATH"
        case .git: "a string of the profile uses #GitTag or #GitCommit; install git, and put it on the PATH"
        case .sips, .iconutil, .codesign, .security, .ditto, .plutil, .productbuild:
            "it comes with macOS, in /usr/bin"
        case .actool:
            "AppIcon, and the Background and Image of a MacOSIcon, need Xcode, not only the Command Line Tools: "
                + "install Xcode and choose it with xcode-select"
        case .notarytool, .stapler:
            "Notarization needs it, from Xcode or its Command Line Tools: install them with xcode-select --install"
        case .otool, .nm, .dsymutil:
            "it comes with Xcode's Command Line Tools: install them with xcode-select --install"
        case .strip:
            #if os(Linux)
                "DebugSymbols needs strip: install GNU binutils, such as your distribution's binutils package"
            #else
                "it comes with Xcode's Command Line Tools: install them with xcode-select --install"
            #endif
        case .objcopy:
            "DebugSymbols: separate needs objcopy: install GNU binutils, such as your distribution's binutils package"
        case .lld:
            "LinuxBuilding.Linker: lld needs LLVM's lld: install your distribution's lld package"
        case .mold:
            "LinuxBuilding.Linker: mold needs mold: install your distribution's mold package"
        case .gold:
            "LinuxBuilding.Linker: gold needs GNU gold: install your distribution's binutils package"
        case .diskutil: "it comes with macOS, in /usr/sbin"
        case .ldd: "it comes with the GNU C Library: install your distribution's package of it, such as libc-bin"
        case .magick:
            #if os(Windows)
                "Icon needs ImageMagick 7: install it with winget install ImageMagick.ImageMagick, or give Ico, or "
                    + "WindowsIcon for a type of document"
            #else
                "Icon needs ImageMagick 7: install your distribution's package of it, such as imagemagick"
            #endif
        case .objdump: "it comes with the Swift toolchain, beside swift.exe; reinstall the toolchain"
        case .rc: "it comes with the Windows SDK, which Swift needs: install it with Visual Studio's installer"
        case .signtool:
            "Signature needs it, from the Windows SDK, which Swift needs: install it with Visual Studio's installer"
        case .makeappx, .makepri:
            "MSIX needs it, from the Windows SDK, which Swift needs: install it with Visual Studio's installer"
        case .wrappe: "Packaging: wrappe needs wrappe: install Rust, and then wrappe with cargo install wrappe"
        case .sha256sum: "it comes with GNU coreutils: install your distribution's package of it, such as coreutils"
        case .pwsh: "ZipArchive needs PowerShell 7: install it with winget install Microsoft.PowerShell"
        case .tar: "TapeArchive needs GNU tar: install your distribution's package of it, such as tar"
        case .xz: "Compressor: xz needs xz: install your distribution's package of it, such as xz-utils"
        case .gzip: "Compressor: gz needs gzip: install your distribution's package of it, such as gzip"
        case .flatpak: "Flatpak.FileName needs Flatpak: install your distribution's package of it, such as flatpak"
        case .flatpakBuilder:
            "Flatpak.FileName needs flatpak-builder: install your distribution's package of it, such as "
                + "flatpak-builder, or leave FileName out to get only the manifest"
        case .appstreamcli:
            "Flatpak.MetaInfo needs AppStream: install your distribution's packages of it, such as appstream and "
                + "appstream-compose"
        }
    }
}

// MARK: - Toolbox

/// Discovered executable paths for required external CLI tools.
public struct Toolbox: Sendable {
    /// Resolved executable paths keyed by tool.
    private var locations: [Tool: String] = [:]

    /// Locates all requested tools up front so every missing dependency can be reported together.
    ///
    /// - Parameter tools: Required CLI tools.
    /// - Throws: ``BundlerError`` listing all missing tools and installation instructions.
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

    /// Returns the resolved executable path for a tool located by ``init(finding:)``.
    ///
    /// - Parameter tool: Requested tool (must have been included in `tools`).
    /// - Returns: Absolute path to the executable.
    public func path(of tool: Tool) -> String {
        guard let path = locations[tool] else {
            preconditionFailure("\(tool.rawValue) wasn't asked for when the tools were found")
        }
        return path
    }

    /// Resolves the path of `tool`, or returns `nil` if unavailable.
    private static func locate(_ tool: Tool) -> String? {
        if tool == .objdump {
            // The toolchain's, which can read what its linker makes, and not another LLVM's on the PATH.
            return onPath(Tool.swift.programName).map { swift in
                swift.removingLastPathComponent.appendingPathComponent(tool.programName)
            }
            .flatMap { FileManager.default.isExecutableFile(atPath: $0) ? $0 : nil }
        }
        if [.rc, .signtool, .makeappx, .makepri].contains(tool) {
            return onPath(tool.programName) ?? WindowsSDK.tool(named: tool.programName)
        }
        if [.actool, .notarytool, .stapler].contains(tool) {
            guard let xcrun = onPath("xcrun"),
                  let path = try? Subprocess.run(xcrun, ["--find", tool.rawValue]).trimmingWhitespace(),
                  !path.isEmpty else {
                return nil
            }
            return Paths.absolute(path)
        }
        if tool == .diskutil {
            // /usr/sbin isn't on every PATH, such as a command plugin's.
            return onPath(tool.programName)
                ?? (FileManager.default.isExecutableFile(atPath: "/usr/sbin/diskutil") ? "/usr/sbin/diskutil" : nil)
        }
        return onPath(tool.programName)
    }

    /// Reads an environment variable, matching names case-insensitively on Windows (where e.g. `Path` may replace
    /// `PATH`).
    ///
    /// - Parameters:
    ///   - name: Environment variable name.
    ///   - environment: Environment dictionary (defaults to the current process environment).
    /// - Returns: Variable value, or `nil` if unset.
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

    /// Whether the file at `path` can be run, by itself or as an app execution alias of Windows's.
    static func isExecutable(_ path: String) -> Bool {
        FileManager.default.isExecutableFile(atPath: path) || ExecutionAlias.exists(at: path)
    }

    /// Returns the absolute path of the first executable named `name` on `PATH`, or `nil`.
    static func onPath(_ name: String) -> String? {
        #if os(Windows)
            let separator: Character = ";"
        #else
            let separator: Character = ":"
        #endif
        let path = environmentVariable("PATH") ?? ""
        for directory in path.split(separator: separator) {
            let candidate = Paths.absolute(String(directory)).appendingPathComponent(name)
            if isExecutable(candidate) {
                return candidate
            }
        }
        return nil
    }
}
