import PathWorks

// MARK: - WindowsArchitecture

/// Processor architecture that a `WindowsExeFolder` is built for (`Architectures`).
///
/// Windows has no universal executables, so each architecture is a build of its own.
public enum WindowsArchitecture: String, CaseIterable, Sendable {
    /// 64-bit Intel and AMD processors, which Windows on ARM also runs by emulation.
    case x86_64
    /// 64-bit ARM processors.
    case arm64

    /// The architecture of the toolchain that runs the bundler, which builds for it without cross-compiling.
    static var host: WindowsArchitecture {
        #if arch(arm64)
            .arm64
        #else
            .x86_64
        #endif
    }

    /// Whether building for this architecture is cross-compiling.
    var isCrossCompiled: Bool {
        self != Self.host
    }

    /// The name by which Windows' own tools know the architecture: in the folders of its SDK and of Visual Studio, and
    /// in a package's manifest.
    var windowsName: String {
        switch self {
        case .x86_64: "x64"
        case .arm64: "arm64"
        }
    }

    /// Target triple given to `swift build`.
    var triple: String {
        switch self {
        case .x86_64: "x86_64-unknown-windows-msvc"
        case .arm64: "aarch64-unknown-windows-msvc"
        }
    }

    /// `Machine` field of the COFF header of the binaries for this architecture (`IMAGE_FILE_MACHINE_AMD64` and
    /// `IMAGE_FILE_MACHINE_ARM64`).
    var machine: UInt16 {
        switch self {
        case .x86_64: 0x8664
        case .arm64: 0xAA64
        }
    }

    /// Name that Swift's installer gives the architecture, as in `rtl.shared.amd64.msm`.
    var installerName: String {
        switch self {
        case .x86_64: "amd64"
        case .arm64: "arm64"
        }
    }

    /// `swift build` arguments that build for this architecture.
    ///
    /// SwiftPM's default build system can't cross-compile on Windows as of Swift 6.4: it ignores `--triple`, and with
    /// `--arch` it builds the macros and the tools of the plugins for the target too, and can't run them. The older
    /// one, `native`, which SwiftPM deprecates, builds them for the host. It ignores `--static-swift-stdlib` on
    /// Windows, so the compiler is told instead. It also keeps its plan of the build when only the flags change, and so
    /// would leave the products of another profile's flags as they are, unless that cache is disabled.
    ///
    /// - Parameter linksStatically: Whether Swift's runtime is linked statically.
    /// - Returns: Arguments to append to `swift build`.
    func buildArguments(linksStatically: Bool) -> [String] {
        guard isCrossCompiled else {
            return linksStatically ? ["--static-swift-stdlib"] : []
        }
        return ["--build-system", "native", "--disable-build-manifest-caching", "--triple", triple]
            + (linksStatically ? ["-Xswiftc", "-static-stdlib"] : [])
    }

    /// `name` with the architecture before its extension, such as `Example-x86_64.zip`.
    ///
    /// - Parameter name: File name, such as `Example.zip`.
    /// - Returns: The file name for this architecture.
    func naming(_ name: String) -> String {
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else {
            return "\(name)-\(rawValue)"
        }
        return "\(name[..<dot])-\(rawValue)\(name[dot...])"
    }
}
