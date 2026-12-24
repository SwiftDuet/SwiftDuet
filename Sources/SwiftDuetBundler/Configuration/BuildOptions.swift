    /// chain of `||` and `&&` comparisons in ``Profile/buildWarnings``
    /// (https://github.com/swiftlang/swift/issues/92192).import Foundation
import PathWorks

// MARK: - OptimizationLevel

/// Compiler optimisation mode passed to Swift, C and C++ compilations (`Optimization`).
public enum OptimizationLevel: String, CaseIterable, Sendable {
    /// Disable optimisation (`-Onone`, `-O0`).
    case none
    /// Optimise for runtime speed (`-O`, `-O2`).
    case speed
    /// Optimise for smaller binaries (`-Osize`, `-Os`).
    case size
    /// Optimise aggressively and disable Swift runtime safety checks (`-Ounchecked`, `-O3`).
    case unchecked

    /// Compiler flags emitted for Swift, C and C++ targets.
    var arguments: [String] {
        switch self {
        case .none:
            ["-Xswiftc", "-Onone", "-Xcc", "-O0", "-Xcxx", "-O0"]
        case .speed:
            ["-Xswiftc", "-O", "-Xcc", "-O2", "-Xcxx", "-O2"]
        case .size:
            ["-Xswiftc", "-Osize", "-Xcc", "-Os", "-Xcxx", "-Os"]
        case .unchecked:
            ["-Xswiftc", "-Ounchecked", "-Xcc", "-O3", "-Xcxx", "-O3"]
        }
    }
}

// MARK: - LTOMode

/// Link-time optimisation mode (`LTO`).
public enum LTOMode: String, CaseIterable, Sendable {
    /// No link-time optimisation (default).
    case none
    /// Thin LTO (`--experimental-lto-mode=thin`), balancing link time and binary size.
    case thin
    /// Full monolithic LTO (`--experimental-lto-mode=full`), slowest to link and smallest output.
    case full

    /// `swift build` arguments for this LTO mode.
    var arguments: [String] {
        switch self {
        case .none: []
        case .thin: ["--experimental-lto-mode=thin"]
        case .full: ["--experimental-lto-mode=full"]
        }
    }
}

// MARK: - DebugSymbolsMode

/// How debug symbols are emitted and handled for the packaged binaries (`DebugSymbols`).
public enum DebugSymbolsMode: String, CaseIterable, Sendable {
    /// Keep debug information in the built binaries (or `.pdb` on Windows).
    case embedded
    /// Emit debug symbols separately beside the distributable (`.dSYM` on macOS, `.debug` on Linux, `.pdb` on Windows)
    /// and strip the shipped binaries on macOS and Linux.
    case separate
    /// Omit debug information and strip non-essential symbols from shipped binaries on macOS and Linux.
    case none
}

// MARK: - Sanitizer

/// Runtime sanitiser enabled via `swift build --sanitize` (`Sanitizers`).
public enum Sanitizer: String, CaseIterable, Sendable {
    /// AddressSanitizer (memory safety errors).
    case address
    /// ThreadSanitizer (data races; incompatible with ``address`` and unsupported on Windows).
    case thread
    /// UndefinedBehaviorSanitizer.
    case undefined
}

// MARK: - PassThroughFlags

/// Structured compiler and linker pass-through flags (`SwiftFlags`, `CFlags`, `CxxFlags`, `LinkerFlags`).
///
/// Each element is automatically wrapped with `-Xswiftc`, `-Xcc`, `-Xcxx` or `-Xlinker` when invoking `swift build`, so
/// profiles don't repeat those wrappers and platform-specific `*Building` blocks compose cleanly on top of `Base`.
public struct PassThroughFlags: Equatable, Sendable {
    /// Flags forwarded to `swiftc` via `-Xswiftc`.
    public var swiftFlags: [String]
    /// Flags forwarded to the C compiler via `-Xcc`.
    public var cFlags: [String]
    /// Flags forwarded to the C++ compiler via `-Xcxx`.
    public var cxxFlags: [String]
    /// Flags forwarded to the linker via `-Xlinker`.
    public var linkerFlags: [String]

    /// Creates pass-through compiler and linker flag lists.
    ///
    /// - Parameters:
    ///   - swiftFlags: Flags forwarded via `-Xswiftc`.
    ///   - cFlags: Flags forwarded via `-Xcc`.
    ///   - cxxFlags: Flags forwarded via `-Xcxx`.
    ///   - linkerFlags: Flags forwarded via `-Xlinker`.
    public init(
        swiftFlags: [String] = [],
        cFlags: [String] = [],
        cxxFlags: [String] = [],
        linkerFlags: [String] = []
    ) {
        self.swiftFlags = swiftFlags
        self.cFlags = cFlags
        self.cxxFlags = cxxFlags
        self.linkerFlags = linkerFlags
    }

    /// Schema fields for the four pass-through flag keys.
    static let schema: [SchemaField] = [
        SchemaField("SwiftFlags", .stringList),
        SchemaField("CFlags", .stringList),
        SchemaField("CxxFlags", .stringList),
        SchemaField("LinkerFlags", .stringList),
    ]

    /// Parses and validates pass-through flags from `values`.
    ///
    /// Rejects empty entries and accidental wrapper flags such as `-Xswiftc` inside `SwiftFlags`.
    ///
    /// - Parameters:
    ///   - values: Schema-validated configuration mapping.
    ///   - path: Dot-separated path prefix for diagnostics (such as `Mac` or `Mac.MacOSBuilding`).
    /// - Throws: ``BundlerError`` if any flag is empty or repeats its SwiftPM wrapper.
    init(_ values: ConfigMapping, path: String) throws(BundlerError) {
        swiftFlags = try Self.validated(
            values["SwiftFlags"]?.texts ?? [],
            wrapper: "-Xswiftc",
            key: "\(path).SwiftFlags"
        )
        cFlags = try Self.validated(
            values["CFlags"]?.texts ?? [],
            wrapper: "-Xcc",
            key: "\(path).CFlags"
        )
        cxxFlags = try Self.validated(
            values["CxxFlags"]?.texts ?? [],
            wrapper: "-Xcxx",
            key: "\(path).CxxFlags"
        )
        linkerFlags = try Self.validated(
            values["LinkerFlags"]?.texts ?? [],
            wrapper: "-Xlinker",
            key: "\(path).LinkerFlags"
        )
    }

    /// `swift build` arguments wrapping each flag with its corresponding `-X…` prefix.
    var arguments: [String] {
        swiftFlags.flatMap { ["-Xswiftc", $0] }
            + cFlags.flatMap { ["-Xcc", $0] }
            + cxxFlags.flatMap { ["-Xcxx", $0] }
            + linkerFlags.flatMap { ["-Xlinker", $0] }
    }

    /// Warnings about common flag mistakes (combined arguments, conflicting flags, or flags known to break SwiftPM
    /// targets on a given platform).
    ///
    /// - Parameters:
    ///   - path: Dot-separated path prefix for diagnostics.
    ///   - platform: Target platform of the concrete profile.
    ///   - optimization: Explicit `Optimization` setting on the profile, if any.
    /// - Returns: Warning messages.
    func warnings(path: String, platform: Platform, optimization: OptimizationLevel?) -> [String] {
        var warnings: [String] = []
        let groups: [(String, [String])] = [
            ("SwiftFlags", swiftFlags),
            ("CFlags", cFlags),
            ("CxxFlags", cxxFlags),
            ("LinkerFlags", linkerFlags),
        ]
        for (name, list) in groups {
            for flag in list where Self.looksCombined(flag) {
                warnings.append("""
                \(path).\(name) has "\(flag)", which looks like more than one flag in one string: write each flag and \
                argument as its own list element
                """)
            }
        }
        if let optimization {
            let optimisationFlags: Set = ["-O", "-Onone", "-Osize", "-Ounchecked"]
            if let conflicting = swiftFlags.first(where: optimisationFlags.contains) {
                warnings.append("""
                \(path).SwiftFlags has \(conflicting) while Optimization is \(optimization.rawValue): remove it from \
                SwiftFlags to avoid overriding Optimization
                """)
            }
        }
        switch platform {
        case .macOS:
            if swiftFlags.contains("-target") {
                warnings.append("""
                \(path).SwiftFlags has -target, which conflicts with MacOSAppBundle.Architectures: set the macOS \
                deployment target in Package.swift instead
                """)
            }
        case .linux:
            if swiftFlags.contains("-no-toolchain-stdlib-rpath") {
                warnings.append("""
                \(path).SwiftFlags has -no-toolchain-stdlib-rpath, which SwiftPM also passes to macro plugins and \
                stops them from loading Swift's libraries
                """)
            }
        case .windows:
            for flag in linkerFlags {
                let upper = flag.uppercased()
                if upper.hasPrefix("/SUBSYSTEM") || upper.hasPrefix("-SUBSYSTEM")
                    || upper.hasPrefix("/ENTRY") || upper.hasPrefix("-ENTRY") {
                    warnings.append("""
                    \(path).LinkerFlags has \(flag), which SwiftPM also passes to build DLLs and can break linking: \
                    sd-cli bundle sets the Windows subsystem on the executable after the build (use \
                    WindowsExeFolder.Console instead)
                    """)
                }
            }
        }
        return warnings
    }

    /// Validates a single flag list, rejecting blank entries and repeated SwiftPM wrappers.
    private static func validated(
        _ flags: [String],
        wrapper: String,
        key: String
    ) throws(BundlerError) -> [String] {
        for flag in flags {
            if flag.trimmingWhitespace().isEmpty {
                throw BundlerError("\(key) has an empty flag")
            }
            if flag == wrapper {
                throw BundlerError("\(key) shouldn't contain \(wrapper): sd-cli bundle adds \(wrapper) for each flag")
            }
        }
        return flags
    }

    /// Returns whether `flag` starts with `-` or `/` and appears to pack two separate flags into one string.
    private static func looksCombined(_ flag: String) -> Bool {
        guard flag.hasPrefix("-") || flag.hasPrefix("/") else {
            return false
        }
        return flag.contains(" -") || flag.contains(" /")
    }
}

// MARK: - BuildOptions

/// Cross-platform compiler and linker options configured at the top level of a `Distribute.yaml` profile.
public struct BuildOptions: Equatable, Sendable {
    /// Explicit compiler optimisation level, or `nil` for SwiftPM's default (`speed` in release, `none` in debug).
    public var optimization: OptimizationLevel?
    /// Whether the linker strips dead code (`nil` defaults to `true` in release and `false` in debug).
    public var deadStrip: Bool?
    /// Whether to enable Swift cross-module optimisation (`-cross-module-optimization`).
    public var crossModuleOptimization: Bool
    /// Link-time optimisation mode (`none` by default).
    public var lto: LTOMode
    /// Conditional compilation identifiers passed via `-D` to Swift, C and C++ compilers.
    public var defines: [String]
    /// Debug symbol handling mode, or `nil` to keep SwiftPM's default behaviour without post-build symbol processing.
    public var debugSymbols: DebugSymbolsMode?
    /// Whether to scrub local package source paths from compiled binaries (`nil` defaults to `true` in release and
    /// `false` in debug).
    public var scrubBuildPaths: Bool?
    /// Runtime sanitisers enabled via `--sanitize`.
    public var sanitizers: [Sanitizer]
    /// Shared compiler and linker pass-through flags.
    public var flags: PassThroughFlags

    /// Creates cross-platform build options.
    public init(
        optimization: OptimizationLevel? = nil,
        deadStrip: Bool? = nil,
        crossModuleOptimization: Bool = false,
        lto: LTOMode = .none,
        defines: [String] = [],
        debugSymbols: DebugSymbolsMode? = nil,
        scrubBuildPaths: Bool? = nil,
        sanitizers: [Sanitizer] = [],
        flags: PassThroughFlags = PassThroughFlags()
    ) {
        self.optimization = optimization
        self.deadStrip = deadStrip
        self.crossModuleOptimization = crossModuleOptimization
        self.lto = lto
        self.defines = defines
        self.debugSymbols = debugSymbols
        self.scrubBuildPaths = scrubBuildPaths
        self.sanitizers = sanitizers
        self.flags = flags
    }

    /// Schema fields for the top-level cross-platform build keys.
    static let schema: [SchemaField] = [
        SchemaField("Optimization", .choice(OptimizationLevel.allCases.map(\.rawValue))),
        SchemaField("DeadStrip", .bool),
        SchemaField("CrossModuleOptimization", .bool),
        SchemaField("LTO", .choice(LTOMode.allCases.map(\.rawValue))),
        SchemaField("Defines", .stringList),
        SchemaField("DebugSymbols", .choice(DebugSymbolsMode.allCases.map(\.rawValue))),
        SchemaField("ScrubBuildPaths", .bool),
        SchemaField("Sanitizers", .choiceList(Sanitizer.allCases.map(\.rawValue))),
    ] + PassThroughFlags.schema

    /// Parses validated top-level build options from `values`.
    init(_ values: ConfigMapping, path: String) throws(BundlerError) {
        optimization = values["Optimization"]?.text.flatMap(OptimizationLevel.init)
        deadStrip = values["DeadStrip"]?.bool
        crossModuleOptimization = values["CrossModuleOptimization"]?.bool ?? false
        lto = values["LTO"]?.text.flatMap(LTOMode.init) ?? .none
        defines = try Self.validatedDefines(values["Defines"]?.texts ?? [], path: "\(path).Defines")
        debugSymbols = values["DebugSymbols"]?.text.flatMap(DebugSymbolsMode.init)
        scrubBuildPaths = values["ScrubBuildPaths"]?.bool
        let rawSanitizers = values["Sanitizers"]?.texts?.compactMap(Sanitizer.init) ?? []
        var uniqueSanitizers: [Sanitizer] = []
        for sanitizer in rawSanitizers where !uniqueSanitizers.contains(sanitizer) {
            uniqueSanitizers.append(sanitizer)
        }
        if uniqueSanitizers.contains(.address), uniqueSanitizers.contains(.thread) {
            throw BundlerError("""
            \(path).Sanitizers has both address and thread, which can't be enabled together: choose one of them
            """)
        }
        sanitizers = uniqueSanitizers
        flags = try PassThroughFlags(values, path: path)
    }

    /// Effective dead-stripping choice for `configuration` (`true` in release, `false` in debug when omitted).
    public func effectiveDeadStrip(for configuration: BuildConfiguration) -> Bool {
        deadStrip ?? (configuration == .release)
    }

    /// Whether `configuration` compiles with optimisation (`true` in release, `false` in debug when omitted).
    ///
    /// A `switch`, because Swift 6.4's optimiser stops with a failed assertion on Windows when the same decision is a
    /// chain of `||` and `&&` comparisons in ``Profile/buildWarnings``
    /// (https://github.com/swiftlang/swift/issues/92192).
    func isOptimised(for configuration: BuildConfiguration) -> Bool {
        switch optimization {
        case .some(.none): false
        case .some: true
        case nil: configuration == .release
        }
    }

    /// Effective path-scrubbing choice for `configuration` (`true` in release, `false` in debug when omitted).
    public func effectiveScrubBuildPaths(for configuration: BuildConfiguration) -> Bool {
        scrubBuildPaths ?? (configuration == .release)
    }

    /// Validates `Defines` entries as ASCII C/Swift identifiers, rejecting `-D` prefixes and `NAME=VALUE` assignments.
    private static func validatedDefines(_ entries: [String], path: String) throws(BundlerError) -> [String] {
        var result: [String] = []
        for entry in entries {
            if entry.hasPrefix("-D") {
                throw BundlerError("""
                \(path) has "\(entry)": write the name without -D, such as \(String(entry.dropFirst(2)))
                """)
            }
            if entry.contains("=") {
                throw BundlerError("""
                \(path) has "\(entry)", with a value: Swift's -D takes only a name, not NAME=VALUE (use CFlags for \
                C preprocessor values)
                """)
            }
            guard let first = entry.first, first.isASCII, first.isLetter || first == "_",
                  entry.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") }) else {
                throw BundlerError("""
                \(path) has "\(entry)", which isn't a valid compilation condition name: use ASCII letters, digits and \
                _, starting with a letter or _
                """)
            }
            if !result.contains(entry) {
                result.append(entry)
            }
        }
        return result
    }
}

// MARK: - MacOSBuildingOptions

/// macOS-specific compiler and linker options (`MacOSBuilding`).
public struct MacOSBuildingOptions: Equatable, Sendable {
    /// macOS-specific pass-through flags appended after the profile's top-level pass-through flags.
    public var flags: PassThroughFlags

    /// Creates macOS building options.
    public init(flags: PassThroughFlags = PassThroughFlags()) {
        self.flags = flags
    }

    /// Schema fields for `MacOSBuilding`.
    static let schema: [SchemaField] = PassThroughFlags.schema

    /// Parses validated `MacOSBuilding` entries.
    init(_ values: ConfigMapping, path: String) throws(BundlerError) {
        flags = try PassThroughFlags(values, path: path)
    }
}

// MARK: - LinuxBuildingOptions

/// Linux-specific compiler and linker options (`LinuxBuilding`).
public struct LinuxBuildingOptions: Equatable, Sendable {
    /// Linker driver used on Linux (`LinuxBuilding.Linker`).
    public enum Linker: String, CaseIterable, Sendable {
        /// The toolchain's default linker.
        case `default`
        /// LLVM's `lld` (`-use-ld=lld` / `-fuse-ld=lld`).
        case lld
        /// `mold` (`-use-ld=mold` / `-fuse-ld=mold`).
        case mold
        /// GNU `gold` (`-use-ld=gold` / `-fuse-ld=gold`).
        case gold

        /// External CLI tool required on `PATH` to use this linker, or `nil` for the toolchain default.
        var requiredTool: Tool? {
            switch self {
            case .default: nil
            case .lld: .lld
            case .mold: .mold
            case .gold: .gold
            }
        }

        /// Compiler flags selecting this linker for Swift, C and C++ invocations.
        var arguments: [String] {
            switch self {
            case .default: []
            case .lld, .mold, .gold:
                ["-Xswiftc", "-use-ld=\(rawValue)", "-Xcc", "-fuse-ld=\(rawValue)", "-Xcxx", "-fuse-ld=\(rawValue)"]
            }
        }
    }

    /// Linker driver (`default` unless specified).
    public var linker: Linker
    /// Whether to pass `--as-needed` so unused shared libraries aren't recorded as dependencies (`nil` defaults to
    /// `true` in release and `false` in debug).
    public var asNeeded: Bool?
    /// Whether to pass ELF hardening linker flags (`-z relro -z now -z noexecstack`; `nil` defaults to `true` in
    /// release and `false` in debug).
    public var hardening: Bool?
    /// Linux-specific pass-through flags appended after the profile's top-level pass-through flags.
    public var flags: PassThroughFlags

    /// Creates Linux building options.
    public init(
        linker: Linker = .default,
        asNeeded: Bool? = nil,
        hardening: Bool? = nil,
        flags: PassThroughFlags = PassThroughFlags()
    ) {
        self.linker = linker
        self.asNeeded = asNeeded
        self.hardening = hardening
        self.flags = flags
    }

    /// Schema fields for `LinuxBuilding`.
    static let schema: [SchemaField] = [
        SchemaField("Linker", .choice(Linker.allCases.map(\.rawValue))),
        SchemaField("AsNeeded", .bool),
        SchemaField("Hardening", .bool),
    ] + PassThroughFlags.schema

    /// Parses validated `LinuxBuilding` entries.
    init(_ values: ConfigMapping, path: String) throws(BundlerError) {
        linker = values["Linker"]?.text.flatMap(Linker.init) ?? .default
        asNeeded = values["AsNeeded"]?.bool
        hardening = values["Hardening"]?.bool
        flags = try PassThroughFlags(values, path: path)
    }

    /// Effective `--as-needed` choice for `configuration` (`true` in release, `false` in debug when omitted).
    public func effectiveAsNeeded(for configuration: BuildConfiguration) -> Bool {
        asNeeded ?? (configuration == .release)
    }

    /// Effective ELF hardening choice for `configuration` (`true` in release, `false` in debug when omitted).
    public func effectiveHardening(for configuration: BuildConfiguration) -> Bool {
        hardening ?? (configuration == .release)
    }
}

// MARK: - WindowsBuildingOptions

/// Windows-specific compiler and linker options (`WindowsBuilding`).
public struct WindowsBuildingOptions: Equatable, Sendable {
    /// Minimum permitted stack reserve size in bytes (64 KiB, Windows's allocation granularity).
    public static let minimumStackSize = 65536

    /// Whether to enable identical COMDAT folding (`/OPT:ICF`; off by default because it can merge distinct functions
    /// with identical code).
    public var icf: Bool
    /// Whether to pass PE security hardening flags (`/DYNAMICBASE`, `/NXCOMPAT`, `/HIGHENTROPYVA`; `nil` defaults to
    /// `true` in release and `false` in debug).
    public var hardening: Bool?
    /// Reserved stack size in bytes (`/STACK:<bytes>`), or `nil` for Windows's default (1 MiB).
    public var stackSize: Int?
    /// Windows-specific pass-through flags appended after the profile's top-level pass-through flags.
    public var flags: PassThroughFlags

    /// Creates Windows building options.
    public init(
        icf: Bool = false,
        hardening: Bool? = nil,
        stackSize: Int? = nil,
        flags: PassThroughFlags = PassThroughFlags()
    ) {
        self.icf = icf
        self.hardening = hardening
        self.stackSize = stackSize
        self.flags = flags
    }

    /// Schema fields for `WindowsBuilding`.
    static let schema: [SchemaField] = [
        SchemaField("ICF", .bool),
        SchemaField("Hardening", .bool),
        SchemaField("StackSize", .integer),
    ] + PassThroughFlags.schema

    /// Parses validated `WindowsBuilding` entries.
    init(_ values: ConfigMapping, path: String) throws(BundlerError) {
        icf = values["ICF"]?.bool ?? false
        hardening = values["Hardening"]?.bool
        stackSize = values["StackSize"]?.text.flatMap(Int.init)
        if let stackSize, stackSize < Self.minimumStackSize {
            throw BundlerError("""
            \(path).StackSize is \(stackSize) bytes, which is less than \(Self.minimumStackSize) (64 KiB): give a \
            stack size in bytes, such as 8388608 for 8 MiB
            """)
        }
        flags = try PassThroughFlags(values, path: path)
    }

    /// Effective PE hardening choice for `configuration` (`true` in release, `false` in debug when omitted).
    public func effectiveHardening(for configuration: BuildConfiguration) -> Bool {
        hardening ?? (configuration == .release)
    }
}

// MARK: - Profile build validation, warnings and arguments

extension Profile {
    /// Checks cross-field build constraints that cannot be violated without breaking the build or platform rules.
    ///
    /// - Throws: ``BundlerError`` if an incompatible combination of build and platform options is configured.
    func checkBuildOptions() throws(BundlerError) {
        switch format {
        case let .macOSAppBundle(macOS):
            if !build.sanitizers.isEmpty, macOS.distribution != .internal {
                throw BundlerError("""
                \(name).Sanitizers can't be used with MacOSAppBundle.Distribution: \(macOS.distribution.rawValue): \
                Apple doesn't accept sanitizer runtimes in distributed applications
                """)
            }
        case .windowsExeFolder:
            if build.sanitizers.contains(.thread) {
                throw BundlerError("\(name).Sanitizers has thread, which isn't supported on Windows")
            }
            if windowsBuilding.icf, !build.effectiveDeadStrip(for: configuration) {
                throw BundlerError("""
                \(name).WindowsBuilding.ICF requires dead-code stripping (/OPT:REF): remove DeadStrip: false or \
                WindowsBuilding.ICF: true
                """)
            }
        case .linuxElfFolder:
            break
        }
    }

    /// Warnings about risky, contradictory, or platform-limited build options in this profile.
    var buildWarnings: [String] {
        var warnings: [String] = []
        let platform = format.key.platform

        if let optimization = build.optimization {
            if optimization == .unchecked {
                warnings.append("""
                \(name).Optimization: unchecked disables Swift's runtime safety checks (bounds, overflow and \
                preconditions), which can turn bugs into memory corruption
                """)
            }
            if configuration == .debug, optimization != .none {
                warnings.append("""
                \(name) has Configuration: debug with Optimization: \(optimization.rawValue): debug builds aren't \
                usually optimised
                """)
            }
            if configuration == .release, optimization == .none {
                warnings.append("""
                \(name) has Configuration: release with Optimization: none: the distributed binary won't be optimised
                """)
            }
        }
        if build.crossModuleOptimization, !build.isOptimised(for: configuration) {
            warnings.append("""
            \(name).CrossModuleOptimization has no effect without optimisation: use Configuration: release or an \
            optimising Optimization level
            """)
        }
        if build.lto != .none, configuration == .debug {
            warnings.append("""
            \(name).LTO: \(build.lto.rawValue) with Configuration: debug slows down linking without the usual release \
            benefits
            """)
        }
        if !build.sanitizers.isEmpty, configuration == .release {
            warnings.append("""
            \(name).Sanitizers is enabled on a release build: sanitisers add runtime overhead and shouldn't be shipped \
            to end users
            """)
        }
        if build.debugSymbols == .embedded, platform == .windows {
            warnings.append("""
            \(name).DebugSymbols: embedded on Windows writes debug symbols to a .pdb file rather than inside the .exe; \
            use DebugSymbols: separate to collect the .pdb beside the distributable
            """)
        }
        if platform == .windows, let stackSize = windowsBuilding.stackSize, stackSize % 4096 != 0 {
            warnings.append("""
            \(name).WindowsBuilding.StackSize (\(stackSize)) isn't a multiple of Windows's 4096-byte page size, and \
            will be rounded up
            """)
        }

        warnings += build.flags.warnings(path: name, platform: platform, optimization: build.optimization)
        switch platform {
        case .macOS:
            warnings += macOSBuilding.flags.warnings(
                path: "\(name).MacOSBuilding",
                platform: .macOS,
                optimization: build.optimization
            )
        case .linux:
            warnings += linuxBuilding.flags.warnings(
                path: "\(name).LinuxBuilding",
                platform: .linux,
                optimization: build.optimization
            )
        case .windows:
            warnings += windowsBuilding.flags.warnings(
                path: "\(name).WindowsBuilding",
                platform: .windows,
                optimization: build.optimization
            )
        }
        return warnings
    }

    /// External CLI tools required by this profile's build options (such as `strip`, `dsymutil`, `objcopy`, or an
    /// alternative Linux linker).
    var requiredBuildTools: [Tool] {
        var tools: [Tool] = []
        switch format.key.platform {
        case .macOS:
            tools += debugSymbolsTools(extractingWith: .dsymutil)
        case .linux:
            if let linkerTool = linuxBuilding.linker.requiredTool {
                tools.append(linkerTool)
            }
            tools += debugSymbolsTools(extractingWith: .objcopy)
        case .windows:
            break
        }
        return tools
    }

    /// The tools that `DebugSymbols` needs: `strip` to remove the symbols, after `extractor` if they're kept apart.
    private func debugSymbolsTools(extractingWith extractor: Tool) -> [Tool] {
        switch build.debugSymbols {
        case .separate?: [extractor, .strip]
        case .none?: [.strip]
        case .embedded?, nil: []
        }
    }

    /// `swift build` arguments generated from the profile's cross-platform build options and the active platform's
    /// `*Building` block.
    ///
    /// - Parameters:
    ///   - packageDirectory: Absolute path to the root package directory containing `Package.swift`.
    ///   - sourceDirectories: Relative top-level source directories (such as `["Sources"]`) remapped when
    ///     `ScrubBuildPaths` is enabled so `.bundlerBuild` intermediate module caches aren't rewritten.
    /// - Returns: Arguments to append to `swift build`.
    func buildArguments(packageDirectory: String, sourceDirectories: [String]) -> [String] {
        let platform = format.key.platform
        var arguments: [String] = []

        if let optimization = build.optimization {
            arguments += optimization.arguments
        }
        let deadStrip = build.effectiveDeadStrip(for: configuration)
        arguments.append(deadStrip ? "--enable-dead-strip" : "--disable-dead-strip")

        if build.crossModuleOptimization {
            arguments += ["-Xswiftc", "-cross-module-optimization"]
        }
        arguments += build.lto.arguments

        for define in build.defines {
            arguments += ["-Xswiftc", "-D\(define)", "-Xcc", "-D\(define)", "-Xcxx", "-D\(define)"]
        }

        if let debugSymbols = build.debugSymbols {
            switch debugSymbols {
            case .none:
                arguments += ["-debug-info-format", "none"]
            case .embedded, .separate:
                let infoFormat = platform == .windows ? "codeview" : "dwarf"
                arguments += ["-debug-info-format", infoFormat]
                if configuration == .release {
                    arguments += ["-Xswiftc", "-g", "-Xcc", "-g", "-Xcxx", "-g"]
                    if platform == .windows {
                        arguments += ["-Xlinker", "/DEBUG"]
                    }
                }
            }
        }

        if build.effectiveScrubBuildPaths(for: configuration) {
            arguments += Self.scrubBuildPathArguments(
                packageDirectory: packageDirectory,
                sourceDirectories: sourceDirectories,
                platform: platform
            )
        }

        for sanitizer in build.sanitizers {
            arguments += ["--sanitize", sanitizer.rawValue]
        }

        switch platform {
        case .macOS:
            arguments += build.flags.arguments + macOSBuilding.flags.arguments
        case .linux:
            arguments += linuxBuilding.linker.arguments
            if linuxBuilding.effectiveAsNeeded(for: configuration) {
                arguments += ["-Xlinker", "--as-needed"]
            }
            if linuxBuilding.effectiveHardening(for: configuration) {
                arguments += [
                    "-Xlinker",
                    "-z",
                    "-Xlinker",
                    "relro",
                    "-Xlinker",
                    "-z",
                    "-Xlinker",
                    "now",
                    "-Xlinker",
                    "-z",
                    "-Xlinker",
                    "noexecstack",
                ]
            }
            arguments += build.flags.arguments + linuxBuilding.flags.arguments
        case .windows:
            if deadStrip {
                arguments += ["-Xlinker", "/OPT:REF", "-Xlinker", windowsBuilding.icf ? "/OPT:ICF" : "/OPT:NOICF"]
            }
            if windowsBuilding.effectiveHardening(for: configuration) {
                arguments += ["-Xlinker", "/DYNAMICBASE", "-Xlinker", "/NXCOMPAT", "-Xlinker", "/HIGHENTROPYVA"]
            }
            if let stackSize = windowsBuilding.stackSize {
                arguments += ["-Xlinker", "/STACK:\(stackSize)"]
            }
            arguments += build.flags.arguments + windowsBuilding.flags.arguments
        }

        return arguments
    }

    /// Generates prefix-map arguments scrubbing local package paths without rewriting `.bundlerBuild` module caches
    /// (which `dsymutil` needs at their real paths on macOS).
    static func scrubBuildPathArguments(
        packageDirectory: String,
        sourceDirectories: [String],
        platform: Platform
    ) -> [String] {
        let resolved = FileSystem.resolvingSymlinks(packageDirectory)
        var bases = resolved == packageDirectory ? [packageDirectory] : [resolved, packageDirectory]
        if platform == .windows {
            let backslashed = bases.map { $0.replacingOccurrences(of: "/", with: "\\") }
            for candidate in backslashed where !bases.contains(candidate) {
                bases.append(candidate)
            }
        }
        let directories = sourceDirectories.isEmpty ? ["Sources"] : sourceDirectories
        var arguments: [String] = []
        for base in bases {
            let separator = base.contains("\\") ? "\\" : "/"
            for directory in directories {
                let absolute = base.hasSuffix(separator) ? base + directory : base + separator + directory
                arguments += [
                    "-Xswiftc",
                    "-file-prefix-map",
                    "-Xswiftc",
                    "\(absolute)=\(directory)",
                    "-Xcc",
                    "-ffile-prefix-map=\(absolute)=\(directory)",
                    "-Xcxx",
                    "-ffile-prefix-map=\(absolute)=\(directory)",
                ]
            }
            arguments += [
                "-Xcc",
                "-fmacro-prefix-map=\(base)=.",
                "-Xcxx",
                "-fmacro-prefix-map=\(base)=.",
            ]
        }
        if platform == .windows {
            arguments += ["-Xlinker", "/PDBALTPATH:%_PDB%"]
        }
        return arguments
    }
}

// MARK: - Cassette constructor safety check

/// Checks embedded cassette C sources when dead-stripping or LTO is active so older generated files without
/// `__attribute__((constructor, used))` don't silently lose their cassette registrations.
enum CassetteBuildCheck {
    /// Returns warnings for any `*.cassette.c` files in `product`'s target closure that declare
    /// `__attribute__((constructor))` without `used`.
    ///
    /// - Parameters:
    ///   - package: Resolved package graph.
    ///   - product: Executable product being bundled.
    ///   - packageDirectory: Root package directory.
    ///   - profile: Active bundler profile.
    /// - Returns: Warning messages for outdated cassette C files, or empty if safe or unused.
    static func warnings(
        package: PackageGraph,
        product: PackageGraph.Product,
        packageDirectory: String,
        profile: Profile
    ) -> [String] {
        let deadStrip = profile.build.effectiveDeadStrip(for: profile.configuration)
        let lto = profile.build.lto != .none
        let icf = profile.format.key.platform == .windows && profile.windowsBuilding.icf
        guard package.usesCassette(product), deadStrip || lto || icf else {
            return []
        }

        var outdated: [String] = []
        for targetName in package.targetClosure(of: product).sorted() {
            guard let targetPath = package.targets[targetName]?.path else {
                continue
            }
            let directory = Paths.absolute(targetPath, from: packageDirectory)
            guard FileSystem.isDirectory(directory), let files = try? FileSystem.files(below: directory) else {
                continue
            }
            for relative in files where relative.hasSuffix(".cassette.c") {
                let file = directory.appendingPathComponent(relative)
                guard let content = try? String(contentsOf: Paths.url(file), encoding: .utf8),
                      needsUsedAttribute(in: content) else {
                    continue
                }
                outdated.append(targetPath.appendingPathComponent(relative))
            }
        }
        guard !outdated.isEmpty else {
            return []
        }
        let reason = lto ? "LTO and dead-code stripping" : "dead-code stripping"
        return ["""
        the cassette C file\(outdated.count == 1 ? "" : "s") \(outdated.joined(separator: ", ")) \
        \(outdated.count == 1 ? "uses" : "use") __attribute__((constructor)) without used, which \(reason) can \
        discard: regenerate \(outdated.count == 1 ? "it" : "them") with sd-cli cassette so the constructor is marked \
        __attribute__((constructor, used))
        """]
    }

    /// Returns whether C source text registers a SwiftDuet cassette with `__attribute__((constructor))` but lacks the
    /// `used` attribute.
    static func needsUsedAttribute(in source: String) -> Bool {
        source.contains("swiftduet_cassette_register_v1")
            && source.contains("__attribute__((constructor))")
            && !source.contains("__attribute__((constructor, used))")
    }
}
