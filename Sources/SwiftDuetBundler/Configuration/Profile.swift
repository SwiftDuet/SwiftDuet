// MARK: - Platform

/// A platform that SwiftDuet runs on, and that a distributable is for.
public enum Platform: String, Sendable {
    /// macOS.
    case macOS
    /// Windows.
    case windows = "Windows"
    /// Linux.
    case linux = "Linux"

    /// The platform sdbundler runs on, the only one it can make distributables for until Swift cross-compiles.
    public static var host: Platform {
        #if os(Windows)
            .windows
        #elseif os(Linux)
            .linux
        #else
            .macOS
        #endif
    }
}

// MARK: - BuildConfiguration

/// The configuration `swift build` builds the product with.
public enum BuildConfiguration: String, CaseIterable, Sendable {
    /// With optimisations, the default.
    case release
    /// Without optimisations, with assertions.
    case debug
}

// MARK: - Architecture

/// A processor architecture that a macOS executable can be built for.
public enum Architecture: String, CaseIterable, Sendable {
    /// Apple silicon.
    case arm64
    /// Intel.
    case x86_64
}

// MARK: - FormatKey

/// The key of each format in a profile.
public enum FormatKey: String, CaseIterable, Sendable {
    /// An application bundle for macOS.
    case macOSAppBundle = "MacOSAppBundle"
    /// A folder with the executable for Windows.
    case windowsExeFolder = "WindowsExeFolder"
    /// A folder with the executable for Linux.
    case linuxElfFolder = "LinuxElfFolder"

    /// The platform the format is for.
    public var platform: Platform {
        switch self {
        case .macOSAppBundle: .macOS
        case .windowsExeFolder: .windows
        case .linuxElfFolder: .linux
        }
    }
}

// MARK: - Profile

/// A profile after inheritance, the replacement of its macros and validation: what to build, and the distributable to
/// make of it.
public struct Profile: Equatable, Sendable {
    /// The profile's name.
    public var name: String
    /// The application's identifier, in reverse DNS, such as `org.example.app`.
    public var appID: String
    /// The application's name, as people see it.
    public var displayName: String
    /// The version, with its macros replaced, which ``AppVersion`` checks.
    public var version: String
    /// The build number, or `nil`.
    public var buildNumber: Int?
    /// The executable product, or `nil` to take the package's only one.
    public var product: String?
    /// The configuration to build with.
    public var configuration: BuildConfiguration
    /// The package's traits to enable.
    public var traits: TraitSelection
    /// Other arguments for `swift build`.
    public var swiftBuildFlags: [String]
    /// The PNG to make the formats' icons from, relative to the configuration file, or `nil`.
    public var icon: String?
    /// The copyright notice, or `nil`.
    public var copyright: String?
    /// The schemes of the URLs that the application opens, such as `myapp`.
    public var urlSchemes: [String] = []
    /// Whether SwiftDuet's licences go with the application.
    public var includesLicences: Bool
    /// The distributable to make.
    public var format: Format

    /// The distributable a profile makes, with its own options.
    public enum Format: Equatable, Sendable {
        /// An application bundle for macOS.
        case macOSAppBundle(MacOSAppBundleOptions)
        /// A folder with the executable for Windows.
        case windowsExeFolder(WindowsExeFolderOptions)
        /// A folder with the executable for Linux.
        case linuxElfFolder(LinuxElfFolderOptions)

        /// The format's key in the profile.
        public var key: FormatKey {
            switch self {
            case .macOSAppBundle: .macOSAppBundle
            case .windowsExeFolder: .windowsExeFolder
            case .linuxElfFolder: .linuxElfFolder
            }
        }
    }
}

// MARK: - TraitSelection

/// The traits of the package that a profile enables, from `Traits` and `DefaultTraits`.
///
/// ```yaml
/// Traits: [HotReloadable]     # the default traits and HotReloadable
/// DefaultTraits: false        # without the default traits
/// Traits: all                 # every trait
/// ```
public enum TraitSelection: Equatable, Sendable {
    /// Every trait of the package, `Traits: all`.
    case all
    /// The given traits, with the package's default ones or without them.
    case some([String], includesDefaults: Bool)

    /// The default traits alone, as when the profile says nothing about traits.
    public static let defaults = TraitSelection.some([], includesDefaults: true)

    /// The options of `swift build` and `swift package show-dependencies` that enable the traits.
    ///
    /// SwiftPM's `--traits` replaces the default traits unless its list has `defaults`, so the default traits are named
    /// there when the profile keeps them.
    public var arguments: [String] {
        switch self {
        case .all:
            ["--enable-all-traits"]
        case let .some(traits, includesDefaults: true):
            traits.isEmpty ? [] : ["--traits", (["defaults"] + traits).joined(separator: ",")]
        case let .some(traits, includesDefaults: false):
            traits.isEmpty ? ["--disable-default-traits"] : ["--traits", traits.joined(separator: ",")]
        }
    }

    /// Reads a profile's checked `Traits` and `DefaultTraits`.
    init(traits: ConfigValue?, defaultTraits: Bool?, path: String) throws(BundlerError) {
        if traits?.text == "all" {
            guard defaultTraits != false else {
                throw BundlerError(
                    "\(path) has Traits: all, which enables the default traits, and DefaultTraits: false"
                )
            }
            self = .all
        }
        else {
            self = .some(traits?.texts ?? [], includesDefaults: defaultTraits ?? true)
        }
    }
}

// MARK: - MacOSAppBundleOptions

/// The options of the `MacOSAppBundle` format.
public struct MacOSAppBundleOptions: Equatable, Sendable {
    /// The Icon Composer file, relative to the configuration file, or `nil`.
    public var appIcon: String?
    /// The `.icns` file, relative to the configuration file, or `nil`.
    public var icns: String?
    /// The name of the executable in the bundle, or `nil` for the product's.
    public var executableName: String?
    /// The architectures of the executable.
    public var architectures: [Architecture]
    /// The oldest macOS the application runs on, or `nil` for the package's.
    public var minimumSystemVersion: String?
    /// The App Store's category, such as `public.app-category.utilities`, or `nil`.
    public var category: String?
    /// Keys to add to the `Info.plist`, over the ones sdbundler writes.
    public var infoPlist: ConfigMapping
    /// How to sign the bundle, or `nil` to leave it unsigned.
    public var signature: Signature?
    /// How to notarise the signed bundle, or `nil` to leave it unnotarised.
    public var notarization: Notarization?
    /// The zip archive the bundle is packed into, which the output directory holds instead of it, or `nil` to leave
    /// the bundle there.
    public var zipArchive: ZipArchive?

    /// A zip archive into which `ditto` packs the finished bundle, signed, notarised and stapled if the profile asks,
    /// with the bundle at its root.
    public struct ZipArchive: Equatable, Sendable {
        /// The archive's name in the output directory, such as `MyApp.zip`.
        public var fileName: String
        /// The level of zlib's compression, in ``levels``: the highest by default.
        public var level: Int

        /// The levels of zlib's compression that `ditto` takes, from none to the smallest.
        public static let levels = 0 ... 9
    }

    /// How to sign an application bundle with `codesign`.
    public struct Signature: Equatable, Sendable {
        /// The identity: `-` for an ad-hoc signature, or a certificate's name or hash.
        public var identity: String
        /// The entitlements file, relative to the configuration file, or `nil`.
        public var entitlements: String?
        /// Whether to sign with the hardened runtime, which notarisation requires.
        public var hardenedRuntime: Bool
        /// Whether to ask Apple's server for a secure timestamp.
        public var timestamp: Bool

        /// Whether the signature is ad-hoc, with no certificate.
        public var isAdHoc: Bool {
            identity == "-"
        }
    }

    /// How to notarise an application bundle with `notarytool`, and staple the ticket to it with `stapler`.
    ///
    /// The credentials never go in the configuration file: they're a profile that `notarytool store-credentials` keeps
    /// in the keychain, or the file of an App Store Connect API key.
    public struct Notarization: Equatable, Sendable {
        /// The credentials with which `notarytool` signs in to Apple's notary service.
        public var credentials: Credentials
        /// How long to wait for the service, such as `30m`, in `notarytool`'s form, or `nil` to wait as long as it
        /// takes.
        public var timeout: String?
        /// Whether to staple the ticket to the bundle, so that Gatekeeper accepts it without asking Apple's server.
        public var staples: Bool

        /// The credentials of Apple's notary service.
        public enum Credentials: Equatable, Sendable {
            /// A profile of the keychain, made with `xcrun notarytool store-credentials`, and the keychain file that
            /// holds it, relative to the configuration file, or `nil` for the default keychain.
            case keychainProfile(String, keychain: String?)
            /// An App Store Connect API key: its `.p8` file, relative to the configuration file, its ID, and the
            /// issuer's ID, which a team's key has and an individual key doesn't.
            case apiKey(path: String, id: String, issuer: String?)

            /// The options of `notarytool` that give the credentials, with the paths resolved by `resolve`.
            func arguments(resolve: (String) -> String) -> [String] {
                switch self {
                case let .keychainProfile(profile, keychain):
                    ["--keychain-profile", profile] + (keychain.map { ["--keychain", resolve($0)] } ?? [])
                case let .apiKey(path, id, issuer):
                    ["--key", resolve(path), "--key-id", id] + (issuer.map { ["--issuer", $0] } ?? [])
                }
            }
        }
    }
}

// MARK: - Packaging

/// How a distributable for Windows or Linux carries Swift's own libraries, which those systems don't have, and whether
/// it's packed into one executable.
///
/// macOS has Swift's libraries, so an application bundle never carries them, and has no packaging to choose.
public enum Packaging: String, CaseIterable, Sendable {
    /// Swift's libraries aren't copied: the system that runs the application must have them, in a version that it can
    /// use.
    case system
    /// Swift's libraries are copied beside the executable: those it loads, and those they load in turn.
    case copy
    /// Swift's runtime is linked into the executable and into each dynamic library of the build, with
    /// `swift build --static-swift-stdlib`.
    case `static`
    /// The folder of ``copy`` is packed into one executable with wrappe, which unpacks it the first time it runs.
    case wrappe

    /// Whether the libraries of Swift that the binaries load are copied: those of the toolchain that the executable and
    /// the build's libraries load. On Windows, the Visual C++ runtime's are copied only when the profile asks for them.
    public var copiesSwiftLibraries: Bool {
        self != .system
    }

    /// The levels of Zstandard's compression that wrappe takes, from the fastest to the smallest.
    public static let wrappeCompressionLevels = 0 ... 22
}

// MARK: - WindowsExeFolderOptions

/// The options of the `WindowsExeFolder` format.
public struct WindowsExeFolderOptions: Equatable, Sendable {
    /// The `.ico` file, relative to the configuration file, or `nil` to make one from the profile's `Icon`.
    public var ico: String?
    /// The name of the executable in the folder, without `.exe`, or `nil` for the product's.
    public var executableName: String?
    /// How the folder carries Swift's libraries, and whether it's packed into one executable.
    public var packaging: Packaging
    /// The level of Zstandard's compression with which wrappe packs the folder, in
    /// ``Packaging/wrappeCompressionLevels``: the highest by default.
    public var wrappeCompressionLevel: Int
    /// Whether the Visual C++ runtime's DLLs that the binaries import are copied beside them, which
    /// ``Packaging/system`` never does.
    public var addsVisualCPlusPlusRuntime: Bool
    /// Whether the executable opens a console window, as a console program does.
    public var console: Bool
    /// The executable's awareness of the screens' scales, which its manifest declares.
    public var dpiAwareness: DPIAwareness
    /// The company's name in the executable's version information, or `nil`.
    public var companyName: String?
    /// The description in the executable's version information, or `nil` for the profile's `Name`.
    public var fileDescription: String?
    /// The zip archive the folder is packed into, which the output directory holds instead of it, or `nil` to leave
    /// the folder there.
    public var zipArchive: ZipArchive?

    /// A zip archive into which PowerShell 7's `Compress-Archive` packs the folder.
    public struct ZipArchive: Equatable, Sendable {
        /// The archive's name in the output directory, such as `MyApp.zip`.
        public var fileName: String
        /// The level of compression, one of `Compress-Archive`'s: ``CompressionLevel/optimal``, the smallest, by
        /// default.
        public var level: CompressionLevel
        /// The directory that holds the folder's files in the archive, or `nil` to put them at its root.
        public var rootDirectory: String?

        /// The levels of compression that `Compress-Archive` takes, by their names.
        public enum CompressionLevel: String, CaseIterable, Sendable {
            /// The smallest archive.
            case optimal = "Optimal"
            /// The quickest compression.
            case fastest = "Fastest"
            /// The files stored as they are.
            case noCompression = "NoCompression"
        }
    }

    /// How an executable for Windows handles the screens' scales, as its manifest declares it.
    public enum DPIAwareness: String, CaseIterable, Sendable {
        /// It draws at 96 dots per inch, and the system stretches it on other screens.
        case unaware = "Unaware"
        /// It draws at the scale of the main screen when it starts, and the system stretches it on others.
        case system = "System"
        /// It draws at the scale of each screen, and is told when a window moves to another.
        case perMonitor = "PerMonitor"
        /// As ``perMonitor``, with the system scaling the frames, menus and dialogs too.
        case perMonitorV2 = "PerMonitorV2"
    }
}

// MARK: - LinuxElfFolderOptions

/// The options of the `LinuxElfFolder` format.
public struct LinuxElfFolderOptions: Equatable, Sendable {
    /// The name of the executable in the folder, or `nil` for the product's.
    public var executableName: String?
    /// How the folder carries Swift's libraries, and whether it's packed into one executable.
    public var packaging: Packaging
    /// The level of Zstandard's compression with which wrappe packs the folder, in
    /// ``Packaging/wrappeCompressionLevels``: the highest by default.
    public var wrappeCompressionLevel: Int
    /// The categories of the desktop's menu, such as `Utility`, for the `.desktop` file's `Categories`.
    public var categories: [String]
    /// Keys to add to the `[Desktop Entry]` group of the `.desktop` file, over the ones sdbundler writes: each a
    /// scalar, or a list of them.
    public var desktopEntry: ConfigMapping
    /// The tar archive the folder is packed into, which the output directory holds instead of it, or `nil` to leave
    /// the folder there.
    public var tapeArchive: TapeArchive?

    /// A tar archive into which `tar` packs the folder, which `xz` or `gzip` then compresses if the profile asks.
    public struct TapeArchive: Equatable, Sendable {
        /// The archive's name in the output directory, such as `MyApp.tar.xz`.
        public var fileName: String
        /// The directory that holds the folder's files in the archive, or `nil` to put them at its root.
        public var rootDirectory: String?
        /// How the tar is compressed, or `nil` to leave it uncompressed.
        public var compression: Compression?

        /// How a tar archive is compressed: the compressor, and its level.
        public struct Compression: Equatable, Sendable {
            /// The compressor.
            public var compressor: Compressor
            /// The level of compression, in the compressor's ``Compressor/levels``: the highest by default.
            public var level: Int
        }

        /// A compressor of tar archives.
        public enum Compressor: String, CaseIterable, Sendable {
            /// `xz`, whose archives are the smallest.
            case xz = "Xz"
            /// `gzip`, which every system can read.
            case gz = "Gz"

            /// The levels the compressor takes, from the quickest to the smallest.
            public var levels: ClosedRange<Int> {
                switch self {
                case .xz: 0 ... 9
                case .gz: 1 ... 9
                }
            }
        }
    }
}

// MARK: - Reading profiles

public extension ProfileDocument {
    /// The names of the profiles that make a distributable, in the file's order; those that can't be resolved are left
    /// out.
    ///
    /// - Parameter platform: The platform of the distributables, or `nil` for every platform.
    /// - Returns: The names.
    func concreteProfileNames(for platform: Platform? = nil) -> [String] {
        names.filter { name in
            guard let values = try? resolve(name) else {
                return false
            }
            return FormatKey.allCases.contains { key in
                values[key.rawValue] != nil && (platform.map { key.platform == $0 } ?? true)
            }
        }
    }

    /// Resolves and checks the profile to make.
    ///
    /// The macros of git, `#GitTag` and `#GitCommit`, are replaced in every string of the profile after inheritance,
    /// so the values are checked as they'll be used, such as an archive's `FileName` with the tag in it.
    ///
    /// - Parameters:
    ///   - name: The profile's name, or `nil` if none was chosen.
    ///   - warnings: Where the warnings about unknown keys go.
    ///   - git: The repository that the macros read, only if a string has one.
    /// - Returns: The profile.
    /// - Throws: ``BundlerError`` if no profile was chosen, it doesn't exist or makes nothing, a macro can't be
    /// replaced, or its values are wrong.
    func profile(
        named name: String?,
        warnings: inout [String],
        git: any GitRepository = NoGitRepository()
    ) throws(BundlerError) -> Profile {
        guard let name, declaration(named: name) != nil else {
            throw BundlerError("profile not selected or not found" + listOfProfiles)
        }
        var values = try resolve(name)
        try Schema.check(values, fields: Schema.profile, path: name, warnings: &warnings)
        var macros = GitMacros(repository: git)
        values = try macros.replacing(in: values)

        let formats = FormatKey.allCases.filter { values[$0.rawValue] != nil }
        guard formats.count <= 1 else {
            let keys = formats.map(\.rawValue).joined(separator: " and ")
            throw BundlerError("the profile \(name) has more than one format, \(keys): a profile makes one")
        }
        guard let formatKey = formats.first else {
            throw BundlerError(
                "profile not selected or not found: \(name) is virtual, it has no format" + listOfProfiles
            )
        }

        func required(_ key: String) throws(BundlerError) -> String {
            guard let text = values[key]?.text, !text.isEmpty else {
                throw BundlerError("the profile \(name) needs \(key), in itself or in a parent")
            }
            return text
        }

        let format: Profile.Format
        let formatValues = values[formatKey.rawValue]?.mapping ?? ConfigMapping()
        switch formatKey {
        case .macOSAppBundle:
            format = try .macOSAppBundle(MacOSAppBundleOptions(formatValues, path: "\(name).\(formatKey.rawValue)"))
        case .windowsExeFolder:
            format = try .windowsExeFolder(
                WindowsExeFolderOptions(formatValues, path: "\(name).\(formatKey.rawValue)")
            )
        case .linuxElfFolder:
            format = try .linuxElfFolder(LinuxElfFolderOptions(formatValues, path: "\(name).\(formatKey.rawValue)"))
        }

        return try Profile(
            name: name,
            appID: required("AppID"),
            displayName: required("Name"),
            version: required("Version"),
            buildNumber: values["BuildNumber"]?.text.flatMap { Int($0) },
            product: values["Product"]?.text,
            configuration: values["Configuration"]?.text.flatMap(BuildConfiguration.init) ?? .release,
            traits: TraitSelection(traits: values["Traits"], defaultTraits: values["DefaultTraits"]?.bool, path: name),
            swiftBuildFlags: values["SwiftBuildFlags"]?.texts ?? [],
            icon: values["Icon"]?.text,
            copyright: values["Copyright"]?.text,
            urlSchemes: urlSchemes(values["URLSchemes"]?.texts ?? [], profile: name),
            includesLicences: values["Licenses"]?.bool ?? true,
            format: format
        )
    }

    /// Checks the profile's `URLSchemes`: each is a scheme that RFC 3986 allows, an ASCII letter followed by ASCII
    /// letters, digits, `+`, `-` and `.`, and none is one that the system's browser opens.
    ///
    /// - Parameters:
    ///   - schemes: The schemes.
    ///   - profile: The profile's name, for the messages.
    /// - Returns: The schemes, without repetitions.
    /// - Throws: ``BundlerError`` for the first scheme that isn't valid.
    private func urlSchemes(_ schemes: [String], profile: String) throws(BundlerError) -> [String] {
        var checked: [String] = []
        for scheme in schemes {
            guard let first = scheme.first, first.isASCII, first.isLetter,
                  scheme.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "+-.".contains($0)) }) else {
                throw BundlerError(
                    "\(profile).URLSchemes has \"\(scheme)\", which isn't a URL scheme: an ASCII letter followed by "
                        + "ASCII letters, digits, +, - and ."
                )
            }
            guard !["http", "https", "file", "mailto"].contains(scheme.lowercased()) else {
                throw BundlerError("\(profile).URLSchemes has \(scheme), which is the browser's, not the application's")
            }
            if !checked.contains(where: { $0.lowercased() == scheme.lowercased() }) {
                checked.append(scheme)
            }
        }
        return checked
    }

    /// The sentence that lists the profiles that make a distributable for the host, after an error.
    private var listOfProfiles: String {
        let names = concreteProfileNames(for: .host)
        guard !names.isEmpty else {
            return "; the file has no profile that makes a distributable for \(Platform.host.rawValue)"
        }
        return "; choose one with -p: \(names.joined(separator: ", "))"
    }
}

extension MacOSAppBundleOptions {
    /// Reads the options from a profile's checked `MacOSAppBundle` dictionary.
    init(_ values: ConfigMapping, path: String) throws(BundlerError) {
        appIcon = values["AppIcon"]?.text
        icns = values["Icns"]?.text
        executableName = values["ExecutableName"]?.text
        architectures = values["Architectures"]?.texts?.compactMap(Architecture.init) ?? Architecture.allCases
        guard !architectures.isEmpty else {
            throw BundlerError("\(path).Architectures needs at least one architecture")
        }
        minimumSystemVersion = values["MinimumSystemVersion"]?.text
        category = values["Category"]?.text
        infoPlist = values["InfoPlist"]?.mapping ?? ConfigMapping()
        if let signature = values["Signature"]?.mapping {
            guard let identity = signature["Identity"]?.text, !identity.isEmpty else {
                throw BundlerError("\(path).Signature needs Identity: - for an ad-hoc signature, or a certificate")
            }
            let isAdHoc = identity == "-"
            let timestamp = signature["Timestamp"]?.bool ?? !isAdHoc
            guard !(isAdHoc && timestamp) else {
                throw BundlerError("\(path).Signature can't have a timestamp with an ad-hoc signature")
            }
            self.signature = Signature(
                identity: identity,
                entitlements: signature["Entitlements"]?.text,
                hardenedRuntime: signature["HardenedRuntime"]?.bool ?? !isAdHoc,
                timestamp: timestamp
            )
        }
        else {
            signature = nil
        }
        if let notarization = values["Notarization"]?.mapping {
            self.notarization = try Notarization(notarization, signature: signature, path: "\(path).Notarization")
        }
        else {
            notarization = nil
        }
        if let zipArchive = values["ZipArchive"]?.mapping {
            self.zipArchive = try ZipArchive(zipArchive, path: "\(path).ZipArchive")
        }
        else {
            zipArchive = nil
        }
    }
}

extension MacOSAppBundleOptions.ZipArchive {
    /// Reads a checked `ZipArchive` dictionary of `MacOSAppBundle`.
    ///
    /// - Parameters:
    ///   - values: The dictionary.
    ///   - path: The dictionary's path, such as `Mac.MacOSAppBundle.ZipArchive`, for the messages.
    /// - Throws: ``BundlerError`` if `FileName` is missing or isn't a file's name, or `Level` is outside ``levels``.
    init(_ values: ConfigMapping, path: String) throws(BundlerError) {
        fileName = try ArchiveKeys.fileName(of: values, path: path, platform: .macOS, example: "MyApp.zip")
        level = try ArchiveKeys.level(of: values, in: Self.levels, path: path)
    }
}

extension MacOSAppBundleOptions.Notarization {
    /// Reads a checked `Notarization` dictionary, and checks that the bundle's signature is one that Apple's notary
    /// service accepts: with a certificate, the hardened runtime and a secure timestamp.
    ///
    /// - Parameters:
    ///   - values: The dictionary.
    ///   - signature: The bundle's signature, or `nil`.
    ///   - path: The dictionary's path, such as `Mac.MacOSAppBundle.Notarization`, for the messages.
    /// - Throws: ``BundlerError`` if the credentials are missing, mixed or incomplete, the timeout isn't one that
    /// `notarytool` takes, or the signature can't be notarised.
    init(
        _ values: ConfigMapping,
        signature: MacOSAppBundleOptions.Signature?,
        path: String
    ) throws(BundlerError) {
        let profile = values["KeychainProfile"]?.text
        let keychain = values["Keychain"]?.text
        let key = values["APIKey"]?.text
        let keyID = values["APIKeyID"]?.text
        let issuer = values["APIIssuer"]?.text
        switch (profile, key) {
        case let (profile?, nil):
            guard keyID == nil, issuer == nil else {
                throw BundlerError("\(path) has KeychainProfile, which can't go with APIKeyID or APIIssuer")
            }
            credentials = .keychainProfile(profile, keychain: keychain)
        case let (nil, key?):
            guard let keyID else {
                throw BundlerError("\(path).APIKey needs APIKeyID, the key's ID in App Store Connect")
            }
            guard keychain == nil else {
                throw BundlerError("\(path).Keychain goes only with KeychainProfile, not with APIKey")
            }
            credentials = .apiKey(path: key, id: keyID, issuer: issuer)
        case (_?, _?):
            throw BundlerError("\(path) has KeychainProfile and APIKey: give one of them")
        case (nil, nil):
            throw BundlerError("""
            \(path) needs credentials: KeychainProfile, made with xcrun notarytool store-credentials, or APIKey \
            and APIKeyID, an App Store Connect API key
            """)
        }

        timeout = values["Timeout"]?.text
        if let timeout {
            let digits = timeout.last.map { "smh".contains($0) } == true ? timeout.dropLast() : Substring(timeout)
            guard !digits.isEmpty, digits.allSatisfy(\.isASCII), digits.allSatisfy(\.isNumber) else {
                throw BundlerError("""
                \(path).Timeout must be a number of seconds, optionally followed by s, m or h, such as 30m
                """)
            }
        }
        staples = values["Staple"]?.bool ?? true

        guard let signature, !signature.isAdHoc else {
            throw BundlerError("""
            \(path) needs Signature with a Developer ID Application certificate: Apple doesn't notarise what isn't \
            signed with one
            """)
        }
        guard signature.hardenedRuntime else {
            throw BundlerError("\(path) needs the hardened runtime: remove HardenedRuntime: false from Signature")
        }
        guard signature.timestamp else {
            throw BundlerError("\(path) needs a secure timestamp: remove Timestamp: false from Signature")
        }
    }
}

extension WindowsExeFolderOptions {
    /// Reads the options from a profile's checked `WindowsExeFolder` dictionary.
    init(_ values: ConfigMapping, path: String) throws(BundlerError) {
        ico = values["Ico"]?.text
        executableName = values["ExecutableName"]?.text
        if var name = executableName {
            if name.lowercased().hasSuffix(".exe") {
                name.removeLast(4)
                executableName = name
            }
            guard !name.isEmpty, !name.contains(where: #"<>:"/\|?*"#.contains) else {
                throw BundlerError("\(path).ExecutableName must be a file's name, without / \\ : * ? \" < > |")
            }
        }
        packaging = values["Packaging"]?.text.flatMap(Packaging.init) ?? .copy
        wrappeCompressionLevel = try Packaging.wrappeCompressionLevel(values, path: path)
        addsVisualCPlusPlusRuntime = values["AddVisualC++Runtime"]?.bool ?? false
        console = values["Console"]?.bool ?? false
        dpiAwareness = values["DPIAwareness"]?.text.flatMap(DPIAwareness.init) ?? .perMonitorV2
        companyName = values["CompanyName"]?.text
        fileDescription = values["FileDescription"]?.text
        if let zipArchive = values["ZipArchive"]?.mapping {
            self.zipArchive = try ZipArchive(zipArchive, path: "\(path).ZipArchive")
        }
        else {
            zipArchive = nil
        }
    }
}

extension WindowsExeFolderOptions.ZipArchive {
    /// Reads a checked `ZipArchive` dictionary of `WindowsExeFolder`.
    ///
    /// - Parameters:
    ///   - values: The dictionary.
    ///   - path: The dictionary's path, such as `Windows.WindowsExeFolder.ZipArchive`, for the messages.
    /// - Throws: ``BundlerError`` if `FileName` is missing, or it or `RootDirectory` isn't a file's name.
    init(_ values: ConfigMapping, path: String) throws(BundlerError) {
        fileName = try ArchiveKeys.fileName(of: values, path: path, platform: .windows, example: "MyApp.zip")
        level = values["Level"]?.text.flatMap(CompressionLevel.init) ?? .optimal
        rootDirectory = try ArchiveKeys.name("RootDirectory", of: values, path: path, platform: .windows)
    }
}

extension LinuxElfFolderOptions {
    /// Reads the options from a profile's checked `LinuxElfFolder` dictionary.
    ///
    /// `DesktopEntry` is checked here, before anything is built: its keys must be names that a `.desktop` file allows,
    /// with a locale in brackets if they have one, and its values scalars or lists of them.
    init(_ values: ConfigMapping, path: String) throws(BundlerError) {
        executableName = values["ExecutableName"]?.text
        if let executableName, executableName.isEmpty || executableName.contains("/") {
            throw BundlerError("\(path).ExecutableName must be a file's name, without /")
        }
        packaging = values["Packaging"]?.text.flatMap(Packaging.init) ?? .copy
        wrappeCompressionLevel = try Packaging.wrappeCompressionLevel(values, path: path)
        categories = values["Categories"]?.texts ?? []
        desktopEntry = values["DesktopEntry"]?.mapping ?? ConfigMapping()
        for entry in desktopEntry.entries {
            let entryPath = "\(path).DesktopEntry.\(entry.key)"
            guard DesktopEntry.isValidKey(entry.key) else {
                throw BundlerError("""
                \(entryPath) isn't a key a .desktop file can have: use letters, digits and -, with a locale in \
                brackets if it has one, such as Comment[pt]
                """)
            }
            switch entry.value {
            case let .scalar(scalar) where scalar.kind != .null:
                continue
            case let .sequence(elements) where elements.allSatisfy { $0.text != nil }:
                continue
            default:
                throw BundlerError("\(entryPath) must be a string, a number, a Boolean or a list of them")
            }
        }
        if let tapeArchive = values["TapeArchive"]?.mapping {
            self.tapeArchive = try TapeArchive(tapeArchive, path: "\(path).TapeArchive")
        }
        else {
            tapeArchive = nil
        }
    }
}

extension LinuxElfFolderOptions.TapeArchive {
    /// Reads a checked `TapeArchive` dictionary of `LinuxElfFolder`.
    ///
    /// - Parameters:
    ///   - values: The dictionary.
    ///   - path: The dictionary's path, such as `Linux.LinuxElfFolder.TapeArchive`, for the messages.
    /// - Throws: ``BundlerError`` if `FileName` is missing, it or `RootDirectory` isn't a file's name, or `Compress`
    /// has no `Compressor`, or a `Level` outside the compressor's.
    init(_ values: ConfigMapping, path: String) throws(BundlerError) {
        fileName = try ArchiveKeys.fileName(of: values, path: path, platform: .linux, example: "MyApp.tar.xz")
        rootDirectory = try ArchiveKeys.name("RootDirectory", of: values, path: path, platform: .linux)
        if let compress = values["Compress"]?.mapping {
            let compressPath = "\(path).Compress"
            guard let compressor = compress["Compressor"]?.text.flatMap(Compressor.init) else {
                let names = Compressor.allCases.map(\.rawValue).joined(separator: " or ")
                throw BundlerError("\(compressPath) needs Compressor: \(names)")
            }
            compression = try Compression(
                compressor: compressor,
                level: ArchiveKeys.level(
                    of: compress,
                    in: compressor.levels,
                    path: compressPath,
                    condition: " with Compressor: \(compressor.rawValue)"
                )
            )
        }
        else {
            compression = nil
        }
    }
}

// MARK: - ArchiveKeys

/// Reads the keys that the archives of every format share: `FileName`, `RootDirectory` and `Level`.
enum ArchiveKeys {
    /// Reads a name of an archive's dictionary, such as its `RootDirectory`, which must be a file's name: not empty,
    /// not `.` or `..`, and without `/`, nor, on Windows, the other characters that a file's name can't have there.
    ///
    /// - Parameters:
    ///   - key: The key, such as `RootDirectory`.
    ///   - values: The archive's dictionary.
    ///   - path: The dictionary's path, such as `Linux.LinuxElfFolder.TapeArchive`, for the messages.
    ///   - platform: The platform whose file names it must be.
    /// - Returns: The name, or `nil` if the key isn't there.
    /// - Throws: ``BundlerError`` if the name isn't a file's.
    static func name(
        _ key: String,
        of values: ConfigMapping,
        path: String,
        platform: Platform
    ) throws(BundlerError) -> String? {
        guard let name = values[key]?.text else {
            return nil
        }
        let forbidden = platform == .windows ? #"<>:"/\|?*"# : "/"
        guard !name.isEmpty, name != ".", name != "..", !name.contains(where: forbidden.contains) else {
            let characters = platform == .windows ? #"/ \ : * ? " < > |"# : "/"
            throw BundlerError("\(path).\(key) must be a file's name, without \(characters)")
        }
        return name
    }

    /// Reads an archive's `FileName`, which it needs, as ``name(_:of:path:platform:)`` reads it.
    ///
    /// - Parameters:
    ///   - values: The archive's dictionary.
    ///   - path: The dictionary's path, for the messages.
    ///   - platform: The platform whose file names it must be.
    ///   - example: A name to show in the message when it's missing, such as `MyApp.zip`.
    /// - Returns: The name.
    /// - Throws: ``BundlerError`` if the name is missing or isn't a file's.
    static func fileName(
        of values: ConfigMapping,
        path: String,
        platform: Platform,
        example: String
    ) throws(BundlerError) -> String {
        guard let name = try name("FileName", of: values, path: path, platform: platform) else {
            throw BundlerError("\(path) needs FileName, the archive's name, such as \(example)")
        }
        return name
    }

    /// Reads the `Level` of a dictionary, or gives the highest of the levels when it isn't there.
    ///
    /// - Parameters:
    ///   - values: The dictionary.
    ///   - levels: The levels it can take.
    ///   - path: The dictionary's path, for the message.
    ///   - condition: What the levels depend on, for the message, such as ` with Compressor: Gz`.
    /// - Returns: The level.
    /// - Throws: ``BundlerError`` if the level is outside `levels`.
    static func level(
        of values: ConfigMapping,
        in levels: ClosedRange<Int>,
        path: String,
        condition: String = ""
    ) throws(BundlerError) -> Int {
        guard let level = values["Level"]?.text.flatMap({ Int($0) }) else {
            return levels.upperBound
        }
        guard levels.contains(level) else {
            throw BundlerError("\(path).Level must be from \(levels.lowerBound) to \(levels.upperBound)\(condition)")
        }
        return level
    }
}

extension Packaging {
    /// Reads `WrappeCompressionLevel` from a profile's checked `WindowsExeFolder` or `LinuxElfFolder` dictionary, or
    /// gives the highest level when it isn't there.
    ///
    /// - Parameters:
    ///   - values: The format's dictionary.
    ///   - path: The dictionary's path, such as `Windows.WindowsExeFolder`, for the message.
    /// - Returns: The level.
    /// - Throws: ``BundlerError`` if the level is outside ``wrappeCompressionLevels``.
    static func wrappeCompressionLevel(_ values: ConfigMapping, path: String) throws(BundlerError) -> Int {
        guard let level = values["WrappeCompressionLevel"]?.text.flatMap({ Int($0) }) else {
            return wrappeCompressionLevels.upperBound
        }
        guard wrappeCompressionLevels.contains(level) else {
            throw BundlerError("""
            \(path).WrappeCompressionLevel must be from \(wrappeCompressionLevels.lowerBound) to \
            \(wrappeCompressionLevels.upperBound)
            """)
        }
        return level
    }
}

extension ConfigValue {
    /// The dictionary, or `nil` if the value isn't one.
    var mapping: ConfigMapping? {
        switch self {
        case let .mapping(mapping):
            mapping
        default:
            nil
        }
    }

    /// The texts of a list of scalars, or `nil` if the value isn't one.
    var texts: [String]? {
        switch self {
        case let .sequence(elements):
            elements.compactMap(\.text)
        default:
            nil
        }
    }

    /// The Boolean, or `nil` if the value isn't one.
    var bool: Bool? {
        guard case let .scalar(scalar) = self, scalar.kind == .bool else {
            return nil
        }
        switch scalar.text.lowercased() {
        case "true", "yes", "on": return true
        case "false", "no", "off": return false
        default: return nil
        }
    }
}
