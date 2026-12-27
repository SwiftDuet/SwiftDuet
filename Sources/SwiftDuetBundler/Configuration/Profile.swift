import Foundation

// MARK: - Platform

/// Target platform supported by SwiftDuet and generated distributables.
public enum Platform: String, Sendable {
    /// macOS.
    case macOS
    /// Windows.
    case windows = "Windows"
    /// Linux.
    case linux = "Linux"

    /// Host platform on which `sd-cli bundle` is executing (currently the only target platform supported until Swift
    /// cross-compilation lands).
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

/// Build configuration passed to `swift build`.
public enum BuildConfiguration: String, CaseIterable, Sendable {
    /// Optimised release build (default).
    case release
    /// Unoptimised debug build with assertions enabled.
    case debug
}

// MARK: - Architecture

/// CPU architecture supported for macOS executables.
public enum Architecture: String, CaseIterable, Sendable {
    /// Apple silicon.
    case arm64
    /// Intel.
    case x86_64
}

// MARK: - FormatKey

/// Configuration key identifying each distributable format.
public enum FormatKey: String, CaseIterable, Sendable {
    /// macOS `.app` bundle.
    case macOSAppBundle = "MacOSAppBundle"
    /// Windows distribution folder.
    case windowsExeFolder = "WindowsExeFolder"
    /// Linux distribution folder.
    case linuxElfFolder = "LinuxElfFolder"

    /// Target platform for this format.
    public var platform: Platform {
        switch self {
        case .macOSAppBundle: .macOS
        case .windowsExeFolder: .windows
        case .linuxElfFolder: .linux
        }
    }
}

// MARK: - Profile

/// Resolved, macro-expanded, and validated bundler profile describing what to build and how to package it.
public struct Profile: Equatable, Sendable {
    /// Profile name.
    public var name: String
    /// Reverse-DNS application identifier (such as `org.example.app`).
    public var appID: String
    /// User-visible application name.
    public var displayName: String
    /// Macro-expanded version string validated by ``AppVersion``.
    public var version: String
    /// Optional build number.
    public var buildNumber: Int?
    /// Executable product name, or `nil` to select the package's single executable product.
    public var product: String?
    /// Swift build configuration.
    public var configuration: BuildConfiguration
    /// Enabled SwiftPM package traits.
    public var traits: TraitSelection
    /// Additional flags passed to `swift build`.
    public var swiftBuildFlags: [String]
    /// Cross-platform compiler and linker build options.
    public var build = BuildOptions()
    /// macOS-specific compiler and linker options (`MacOSBuilding`).
    public var macOSBuilding = MacOSBuildingOptions()
    /// Linux-specific compiler and linker options (`LinuxBuilding`).
    public var linuxBuilding = LinuxBuildingOptions()
    /// Windows-specific compiler and linker options (`WindowsBuilding`).
    public var windowsBuilding = WindowsBuildingOptions()
    /// Source PNG icon path (relative to the configuration file), or `nil`.
    public var icon: String?
    /// Optional copyright notice.
    public var copyright: String?
    /// Custom URL schemes handled by the application (such as `myapp`).
    public var urlSchemes: [String] = []
    /// Types of the documents that the application opens.
    public var documentTypes: [DocumentType] = []
    /// Which licence files go in the distributable: SwiftDuet's, and the files and directories to copy.
    public var licences: LicencesOptions
    /// Format-specific packaging configuration.
    public var format: Format

    /// Distributable format and its options.
    public enum Format: Equatable, Sendable {
        /// macOS `.app` bundle.
        case macOSAppBundle(MacOSAppBundleOptions)
        /// Windows distribution folder.
        case windowsExeFolder(WindowsExeFolderOptions)
        /// Linux distribution folder.
        case linuxElfFolder(LinuxElfFolderOptions)

        /// Corresponding ``FormatKey``.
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

/// SwiftPM traits enabled by a profile (`Traits` and `DefaultTraits`).
///
/// ```yaml
/// Traits: [HotReloadable]     # default traits plus HotReloadable
/// DefaultTraits: false        # disable default traits
/// Traits: all                 # enable all traits
/// ```
public enum TraitSelection: Equatable, Sendable {
    /// Enables every package trait (`Traits: all`).
    case all
    /// Enables the specified traits, optionally alongside default traits.
    case some([String], includesDefaults: Bool)

    /// Default traits only (used when no trait configuration is given).
    public static let defaults = TraitSelection.some([], includesDefaults: true)

    /// Flags passed to `swift build` and `swift package show-dependencies`.
    ///
    /// Because SwiftPM's `--traits` overrides default traits unless `"defaults"` is explicitly listed, `"defaults"` is
    /// prepended whenever default traits remain enabled.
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

    /// Parses validated `Traits` and `DefaultTraits` values.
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

/// Options for the `MacOSAppBundle` format.
public struct MacOSAppBundleOptions: Equatable, Sendable {
    /// Path to an Icon Composer file (relative to the configuration file), or `nil`.
    public var appIcon: String?
    /// Path to an `.icns` file (relative to the configuration file), or `nil`.
    public var icns: String?
    /// Executable name inside `Contents/MacOS`, or `nil` to use the product name.
    public var executableName: String?
    /// Target CPU architectures for universal or single-architecture builds.
    public var architectures: [Architecture]
    /// Minimum macOS deployment target override, or `nil` to use the package manifest's value.
    public var minimumSystemVersion: String?
    /// App Store category UTI (such as `public.app-category.utilities`), or `nil`.
    public var category: String?
    /// Whether the application is an agent, without a Dock icon from the moment it starts (`LSUIElement`), or `nil` to
    /// leave the key out.
    ///
    /// SwiftDuet shows the icon when the application runs unless `Desktop.shared.showsDockIcon` is `false` too.
    public var applicationIsAgent: Bool?
    /// Whether the application can't be open more than once at the same time (`LSMultipleInstancesProhibited`), or
    /// `nil` to leave the key out.
    public var applicationProhibitsMultipleInstances: Bool?
    /// Language of the application by default (`CFBundleDevelopmentRegion`), or `nil` for `en`.
    public var defaultLocalization: String?
    /// Languages that the application supports without `.lproj` directories (`CFBundleLocalizations`), or `nil` to
    /// leave the key out.
    public var localizations: [String]?
    /// Whether macOS may terminate the application while it's idle (`NSSupportsAutomaticTermination`), or `nil` to
    /// leave the key out.
    public var supportsAutomaticTermination: Bool?
    /// Whether macOS may kill the application, without asking it, when the user logs out or shuts down
    /// (`NSSupportsSuddenTermination`), or `nil` to leave the key out.
    public var supportsSuddenTermination: Bool?
    /// Exceptions to App Transport Security (`NSAppTransportSecurity`), or `nil` to leave the key out.
    public var appTransportSecurity: AppTransportSecurity?
    /// Custom `Info.plist` entries merged over bundler-generated defaults.
    public var infoPlist: ConfigMapping
    /// How the application reaches its users, which decides what the profile needs (`Internal` by default).
    public var distribution: MacOSDistribution = .internal
    /// What the application needs from the system, which gives the entitlements and the usage descriptions.
    public var capabilities = MacOSCapabilities()
    /// The application's own privacy manifest, merged with SwiftDuet's, or `nil` for SwiftDuet's alone.
    public var privacyManifest: PrivacyManifestSource?
    /// Code-signing configuration, or `nil` to skip signing.
    public var signature: Signature?
    /// Notarisation configuration, or `nil` to skip notarisation.
    public var notarization: Notarization?
    /// Installer package that holds the bundle, or `nil`.
    public var installerPackage: InstallerPackage?
    /// Disk image that holds the bundle, or `nil`.
    public var diskImage: DiskImage?
    /// Zip archive settings, or `nil` to leave the `.app` bundle (or its disk image or package) unarchived in the
    /// output directory.
    public var zipArchive: ZipArchive?

    /// Exceptions to App Transport Security, which blocks the connections that don't use HTTPS.
    ///
    /// An exception that is `nil` is left out of `Info.plist`.
    public struct AppTransportSecurity: Equatable, Sendable {
        /// Whether every connection is free of the restrictions (`NSAllowsArbitraryLoads`).
        public var allowsArbitraryLoads: Bool?
        /// Whether the pages in webviews are free of the restrictions (`NSAllowsArbitraryLoadsInWebContent`).
        public var allowsArbitraryLoadsInWebContent: Bool?
        /// Whether the media that AV Foundation loads is free of the restrictions (`NSAllowsArbitraryLoadsForMedia`).
        public var allowsArbitraryLoadsForMedia: Bool?
        /// Whether resources of the local network can load (`NSAllowsLocalNetworking`).
        public var allowsLocalNetworking: Bool?
        /// Settings of each domain, under Apple's own keys (`NSExceptionDomains`), or `nil`.
        public var exceptionDomains: ConfigMapping?
    }

    /// Zip archive created with `ditto` from the finished `.app` bundle, or from its disk image or installer package,
    /// at the archive's root.
    public struct ZipArchive: Equatable, Sendable {
        /// Archive file name inside the output directory (such as `MyApp.zip`).
        public var fileName: String
        /// zlib compression level within ``levels`` (defaults to highest).
        public var level: Int

        /// Valid zlib compression levels accepted by `ditto` (`0` = none, `9` = maximum).
        public static let levels = 0 ... 9
    }

    /// Code-signing settings for `codesign`.
    public struct Signature: Equatable, Sendable {
        /// Signing identity (`-` for ad-hoc signing, or a certificate name or SHA-1 hash).
        public var identity: String
        /// Entitlements plist path (relative to the configuration file), or `nil`.
        public var entitlements: String?
        /// Whether to enable the hardened runtime (required for notarisation).
        public var hardenedRuntime: Bool
        /// Whether to embed a secure timestamp from Apple's timestamp server.
        public var timestamp: Bool
        /// Provisioning profile path (relative to the configuration file), embedded as
        /// `Contents/embedded.provisionprofile`, or `nil`.
        public var provisioningProfile: String?

        /// Creates signing settings.
        public init(
            identity: String,
            entitlements: String? = nil,
            hardenedRuntime: Bool,
            timestamp: Bool,
            provisioningProfile: String? = nil
        ) {
            self.identity = identity
            self.entitlements = entitlements
            self.hardenedRuntime = hardenedRuntime
            self.timestamp = timestamp
            self.provisioningProfile = provisioningProfile
        }

        /// Whether this configures an unsigned ad-hoc signature (`-`).
        public var isAdHoc: Bool {
            identity == "-"
        }
    }

    /// Notarisation and stapling settings for `notarytool` and `stapler`.
    ///
    /// Credentials are stored out-of-band (via a `notarytool store-credentials` keychain profile or an App Store
    /// Connect `.p8` key file) rather than inside `Distribute.yaml`.
    public struct Notarization: Equatable, Sendable {
        /// Authentication credentials passed to `notarytool`.
        public var credentials: Credentials
        /// Maximum time to wait for notarisation (such as `30m`), or `nil` for `notarytool`'s default.
        public var timeout: String?
        /// Whether to staple the notarisation ticket to the bundle so Gatekeeper validates offline.
        public var staples: Bool

        /// Credentials for Apple's notary service.
        public enum Credentials: Equatable, Sendable {
            /// Keychain profile created via `xcrun notarytool store-credentials`, plus an optional keychain file path
            /// (relative to the configuration file).
            case keychainProfile(String, keychain: String?)
            /// App Store Connect API `.p8` key path (relative to the configuration file), key ID, and optional issuer
            /// ID (present for team keys, omitted for individual keys).
            case apiKey(path: String, id: String, issuer: String?)

            /// Builds `notarytool` credential flags, resolving relative paths via `resolve`.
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

/// Controls how Windows and Linux distributables ship the Swift runtime libraries and whether files are packed into a
/// single self-extracting executable.
///
/// Unused on macOS, where the Swift runtime ships with the OS.
public enum Packaging: String, CaseIterable, Sendable {
    /// Omit Swift runtime libraries and rely on the host system providing compatible versions.
    case system
    /// Copy Swift runtime libraries beside the executable (including transitive dependencies).
    case copy
    /// Statically link the Swift runtime into the executable and build dynamic libraries via
    /// `swift build --static-swift-stdlib`.
    case `static`
    /// Pack the ``copy`` folder into a self-extracting executable with `wrappe`.
    case wrappe

    /// Whether Swift toolchain libraries are copied into the bundle (on Windows, Visual C++ runtime DLLs are controlled
    /// separately).
    public var copiesSwiftLibraries: Bool {
        self != .system
    }

    /// Valid Zstandard compression levels supported by `wrappe` (`0` = fastest, `22` = smallest).
    public static let wrappeCompressionLevels = 0 ... 22
}

// MARK: - WindowsExeFolderOptions

/// Options for the `WindowsExeFolder` format.
public struct WindowsExeFolderOptions: Equatable, Sendable {
    /// Path to an `.ico` file (relative to the configuration file), or `nil` to generate one from `Icon`.
    public var ico: String?
    /// Base executable file name inside the folder (without `.exe`), or `nil` to use the product name.
    public var executableName: String?
    /// Swift runtime packaging strategy.
    public var packaging: Packaging
    /// Zstandard compression level for `wrappe` in ``Packaging/wrappeCompressionLevels`` (defaults to highest).
    public var wrappeCompressionLevel: Int
    /// Whether to copy imported Visual C++ runtime DLLs beside the executable (ignored for ``Packaging/system``).
    public var addsVisualCPlusPlusRuntime: Bool
    /// Whether to build as a console application rather than suppressing the console window.
    public var console: Bool
    /// DPI awareness level embedded in the application manifest.
    public var dpiAwareness: DPIAwareness
    /// Company name embedded in Win32 version info, or `nil`.
    public var companyName: String?
    /// File description embedded in Win32 version info, or `nil` to default to the profile's `Name`.
    public var fileDescription: String?
    /// Authenticode signature given with `signtool`, or `nil` to leave the binaries unsigned.
    public var signature: Signature?
    /// Zip archive settings, or `nil` to leave the distribution folder unarchived in the output directory.
    public var zipArchive: ZipArchive?
    /// Architectures to build for, each once, or empty when the profile names none, which builds for the toolchain's.
    public var architectures: [WindowsArchitecture] = []
    /// The MSIX package that holds the folders, or `nil` to make no package.
    public var msix: WindowsMSIXOptions?

    /// Authenticode signing settings for `signtool sign`, which signs with SHA-256.
    public struct Signature: Equatable, Sendable {
        /// Where the certificate and its private key are.
        public var certificate: Certificate
        /// RFC 3161 timestamp server (`/tr`), or `nil` to sign without a timestamp, so that the signature stops being
        /// valid when the certificate expires.
        public var timestampServer: String?

        /// The certificate that signs, and how `signtool` reaches it.
        public enum Certificate: Equatable, Sendable {
            /// A certificate in a store, chosen by its SHA-1 thumbprint (`/sha1`), in the machine's store (`/sm`)
            /// instead of the user's when `machineStore` is `true`.
            case thumbprint(String, machineStore: Bool)
            /// A certificate in a store, chosen by its subject's name or part of it (`/n`), in the machine's store
            /// (`/sm`) instead of the user's when `machineStore` is `true`.
            case subject(String, machineStore: Bool)
            /// A PFX file (`/f`, relative to the configuration file), with its password (`/p`), or `nil` for a file
            /// without one.
            case file(String, password: String?)
            /// Microsoft's Artifact Signing, formerly Trusted Signing: the account's metadata JSON file (`/dmdf`) and
            /// the `Azure.CodeSigning.Dlib.dll` that signs with it (`/dlib`), both relative to the configuration
            /// file.
            case artifactSigning(metadata: String, dlib: String)
        }

        /// The timestamp server for a certificate when the profile names none: DigiCert's, which Microsoft's
        /// examples use.
        public static let defaultTimestampServer = "http://timestamp.digicert.com"

        /// The timestamp server of Artifact Signing, whose certificates last three days.
        public static let artifactSigningTimestampServer = "http://timestamp.acs.microsoft.com"

        /// Creates signing settings.
        ///
        /// - Parameters:
        ///   - certificate: The certificate that signs.
        ///   - timestampServer: RFC 3161 timestamp server, or `nil` for no timestamp.
        public init(certificate: Certificate, timestampServer: String?) {
            self.certificate = certificate
            self.timestampServer = timestampServer
        }
    }

    /// Zip archive created via PowerShell 7's `Compress-Archive`.
    public struct ZipArchive: Equatable, Sendable {
        /// Archive file name inside the output directory (such as `MyApp.zip`).
        public var fileName: String
        /// `Compress-Archive` compression level (defaults to ``CompressionLevel/optimal``).
        public var level: CompressionLevel
        /// Optional subdirectory name inside the archive wrapping the folder contents, or `nil` for archive root.
        public var rootDirectory: String?

        /// Supported `Compress-Archive` compression levels.
        public enum CompressionLevel: String, CaseIterable, Sendable {
            /// Maximum compression ratio.
            case optimal = "Optimal"
            /// Fastest compression speed.
            case fastest = "Fastest"
            /// Stored uncompressed.
            case noCompression = "NoCompression"
        }
    }

    /// DPI awareness mode declared in the Windows application manifest.
    public enum DPIAwareness: String, CaseIterable, Sendable {
        /// Renders at 96 DPI and lets Windows bitmap-scale across displays.
        case unaware = "Unaware"
        /// Uses the primary display's DPI at launch and bitmap-scales across other displays.
        case system = "System"
        /// Renders natively on each display and receives DPI-change notifications.
        case perMonitor = "PerMonitor"
        /// Like ``perMonitor``, plus automatic OS scaling of non-client areas, menus, and dialogs.
        case perMonitorV2 = "PerMonitorV2"
    }
}

// MARK: - LinuxElfFolderOptions

/// Options for the `LinuxElfFolder` format.
public struct LinuxElfFolderOptions: Equatable, Sendable {
    /// Executable file name inside the folder, or `nil` to use the product name.
    public var executableName: String?
    /// Swift runtime packaging strategy.
    public var packaging: Packaging
    /// Zstandard compression level for `wrappe` in ``Packaging/wrappeCompressionLevels`` (defaults to highest).
    public var wrappeCompressionLevel: Int
    /// freedesktop menu categories (such as `Utility`) written to the `.desktop` file's `Categories` key.
    public var categories: [String]
    /// Custom keys merged into the `[Desktop Entry]` group of the `.desktop` file (scalars or scalar lists).
    public var desktopEntry: ConfigMapping
    /// Path to an SVG icon (relative to the configuration file) installed as hicolor's scalable icon, or `nil`.
    public var svgIcon: String?
    /// PNG icons drawn for particular sizes, by size in pixels, each installed as is in hicolor's directory of its size
    /// instead of an image made from the profile's `Icon` (paths relative to the configuration file).
    public var pngIcons: [Int: String] = [:]
    /// Whether ``svgIcon`` and ``pngIcons`` come from the deprecated keys `SVGIcon` and `PNGIcons` of `LinuxElfFolder`
    /// itself, instead of `FreeDesktopIcon`.
    var usesDeprecatedIconKeys = false
    /// Tarball settings, or `nil` to leave the distribution folder unarchived in the output directory.
    public var tapeArchive: TapeArchive?
    /// The Flatpak that holds the folder, or `nil` to make none.
    public var flatpak: LinuxFlatpakOptions?

    /// The sizes in pixels that hicolor, freedesktop.org's fallback icon theme, has directories for, of the icons of
    /// applications and of types of documents: the sizes `PNGIcons` may have.
    public static let hicolorIconSizes = [16, 22, 24, 32, 36, 48, 64, 72, 96, 128, 192, 256, 512]

    /// Tar archive created with GNU tar and optionally compressed with `xz` or `gzip`.
    public struct TapeArchive: Equatable, Sendable {
        /// Archive file name inside the output directory (such as `MyApp.tar.xz`).
        public var fileName: String
        /// Optional subdirectory name inside the archive wrapping the folder contents, or `nil` for archive root.
        public var rootDirectory: String?
        /// Compression settings, or `nil` for an uncompressed `.tar`.
        public var compression: Compression?

        /// Compression algorithm and level for a tar archive.
        public struct Compression: Equatable, Sendable {
            /// Compression tool.
            public var compressor: Compressor
            /// Compression level within ``Compressor/levels`` (defaults to highest).
            public var level: Int
        }

        /// Supported tar stream compressors.
        public enum Compressor: String, CaseIterable, Sendable {
            /// `xz` (highest compression ratio).
            case xz
            /// `gzip` (widest compatibility).
            case gz

            /// Supported compression levels from fastest to smallest.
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
    /// Returns names of concrete (non-virtual, resolvable) profiles defining a distributable format, in file order.
    ///
    /// - Parameter platform: Optional platform filter (`nil` returns profiles for all platforms).
    /// - Returns: Matching concrete profile names.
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

    /// Resolves, expands macros, and validates the profile named `name`.
    ///
    /// `#GitTag`, `#GitCommit` and `($VAR)` placeholders are expanded across all string values after inheritance so
    /// downstream checks validate final resolved values (such as archive names containing a tag).
    ///
    /// - Parameters:
    ///   - name: Selected profile name, or `nil` if omitted.
    ///   - warnings: Array populated with warnings for unknown keys.
    ///   - git: Git repository metadata source (queried only when its macros are present).
    ///   - environment: Environment variables that `($VAR)` reads (defaults to the current process's).
    /// - Returns: Resolved and validated ``Profile``.
    /// - Throws: ``BundlerError`` if `name` is missing/unknown/virtual, macro expansion fails, or validation fails.
    func profile(
        named name: String?,
        warnings: inout [String],
        git: any GitRepository = NoGitRepository(),
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) throws(BundlerError) -> Profile {
        guard let name, declaration(named: name) != nil else {
            throw BundlerError("profile not selected or not found" + listOfProfiles)
        }
        var values = try resolve(name)
        try Schema.check(values, fields: Schema.profile, path: name, warnings: &warnings)
        var macros = ProfileMacros(repository: git, environment: environment)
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

        let profile = try Profile(
            name: name,
            appID: required("AppID"),
            displayName: required("Name"),
            version: required("Version"),
            buildNumber: values["BuildNumber"]?.text.flatMap { Int($0) },
            product: values["Product"]?.text,
            configuration: values["Configuration"]?.text.flatMap(BuildConfiguration.init) ?? .release,
            traits: TraitSelection(traits: values["Traits"], defaultTraits: values["DefaultTraits"]?.bool, path: name),
            swiftBuildFlags: values["SwiftBuildFlags"]?.texts ?? [],
            build: BuildOptions(values, path: name),
            macOSBuilding: MacOSBuildingOptions(
                values["MacOSBuilding"]?.mapping ?? ConfigMapping(),
                path: "\(name).MacOSBuilding"
            ),
            linuxBuilding: LinuxBuildingOptions(
                values["LinuxBuilding"]?.mapping ?? ConfigMapping(),
                path: "\(name).LinuxBuilding"
            ),
            windowsBuilding: WindowsBuildingOptions(
                values["WindowsBuilding"]?.mapping ?? ConfigMapping(),
                path: "\(name).WindowsBuilding"
            ),
            icon: values["Icon"]?.text,
            copyright: values["Copyright"]?.text,
            urlSchemes: urlSchemes(values["URLSchemes"]?.texts ?? [], profile: name),
            documentTypes: DocumentType.types(
                in: values["DocumentTypes"],
                platform: formatKey.platform,
                path: "\(name).DocumentTypes"
            ),
            licences: LicencesOptions(values["Licenses"], path: "\(name).Licenses"),
            format: format
        )
        try profile.checkBuildOptions()
        return profile
    }

    /// Validates `URLSchemes` entries against RFC 3986 scheme syntax and rejects browser-owned schemes (`http`,
    /// `https`, `file`, `mailto`).
    ///
    /// - Parameters:
    ///   - schemes: Configured scheme strings.
    ///   - profile: Profile name used in error messages.
    /// - Returns: Deduplicated valid scheme names.
    /// - Throws: ``BundlerError`` on the first invalid or reserved scheme.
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

    /// Error message suffix listing available concrete profiles for the current host platform.
    private var listOfProfiles: String {
        let names = concreteProfileNames(for: .host)
        guard !names.isEmpty else {
            return "; no profile makes a distributable for \(Platform.host.rawValue)"
        }
        return "; choose one with -p: \(names.joined(separator: ", "))"
    }
}

extension MacOSAppBundleOptions {
    /// Parses validated `MacOSAppBundle` mapping entries.
    init(_ values: ConfigMapping, path: String) throws(BundlerError) {
        appIcon = values["AppIcon"]?.text
        icns = values["Icns"]?.text
        executableName = values["ExecutableName"]?.text
        architectures = values["Architectures"]?.texts?.compactMap(Architecture.init) ?? Architecture.allCases
        guard !architectures.isEmpty else {
            throw BundlerError("\(path).Architectures needs at least one architecture")
        }
        minimumSystemVersion = values["MinimumSystemVersion"]?.text
        if let minimumSystemVersion, !MacOSAppBundle.isValidVersion(minimumSystemVersion) {
            throw BundlerError("""
            \(path).MinimumSystemVersion is "\(minimumSystemVersion)", which isn't a macOS version, such as 13.0 or \
            14.2
            """)
        }
        category = values["Category"]?.text
        applicationIsAgent = values["ApplicationIsAgent"]?.bool
        applicationProhibitsMultipleInstances = values["ApplicationProhibitsMultipleInstances"]?.bool
        defaultLocalization = values["DefaultLocalization"]?.text
        localizations = values["Localizations"]?.texts
        supportsAutomaticTermination = values["SupportsAutomaticTermination"]?.bool
        supportsSuddenTermination = values["SupportsSuddenTermination"]?.bool
        if let security = values["AppTransportSecuritySettings"]?.mapping {
            appTransportSecurity = AppTransportSecurity(
                allowsArbitraryLoads: security["AllowArbitraryLoads"]?.bool,
                allowsArbitraryLoadsInWebContent: security["AllowArbitraryLoadsInWebContent"]?.bool,
                allowsArbitraryLoadsForMedia: security["AllowsArbitraryLoadsForMedia"]?.bool,
                allowsLocalNetworking: security["AllowsLocalNetworking"]?.bool,
                exceptionDomains: security["ExceptionDomains"]?.mapping
            )
        }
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
                timestamp: timestamp,
                provisioningProfile: signature["ProvisioningProfile"]?.text
            )
        }
        else {
            signature = nil
        }
        distribution = values["Distribution"]?.text.flatMap(MacOSDistribution.init) ?? .internal
        if let capabilities = values["Capabilities"]?.mapping {
            self.capabilities = try MacOSCapabilities(capabilities, path: "\(path).Capabilities")
        }
        if let privacyManifest = values["PrivacyManifest"] {
            if let file = privacyManifest.text {
                guard !file.isEmpty else {
                    throw BundlerError("\(path).PrivacyManifest must be a file, or a dictionary of declarations")
                }
                self.privacyManifest = .file(file)
            }
            else if let mapping = privacyManifest.mapping {
                self.privacyManifest = try .declared(PrivacyManifest(mapping, path: "\(path).PrivacyManifest"))
            }
        }
        if let notarization = values["Notarization"]?.mapping {
            self.notarization = try Notarization(notarization, signature: signature, path: "\(path).Notarization")
        }
        else {
            notarization = nil
        }
        if let installerPackage = values["InstallerPackage"]?.mapping {
            self.installerPackage = try InstallerPackage(installerPackage, path: "\(path).InstallerPackage")
        }
        if let diskImage = values["DiskImage"]?.mapping {
            self.diskImage = try DiskImage(diskImage, path: "\(path).DiskImage")
        }
        if let zipArchive = values["ZipArchive"]?.mapping {
            self.zipArchive = try ZipArchive(zipArchive, path: "\(path).ZipArchive")
        }
        else {
            zipArchive = nil
        }
        try checkDistribution(path: path)
    }
}

extension MacOSAppBundleOptions.ZipArchive {
    /// Parses a validated `MacOSAppBundle.ZipArchive` mapping.
    ///
    /// - Parameters:
    ///   - values: ZipArchive mapping entries.
    ///   - path: Dot-separated configuration path for diagnostics (such as `Mac.MacOSAppBundle.ZipArchive`).
    /// - Throws: ``BundlerError`` if `FileName` is missing/invalid or `Level` is out of ``levels``.
    init(_ values: ConfigMapping, path: String) throws(BundlerError) {
        fileName = try ArchiveKeys.fileName(of: values, path: path, platform: .macOS, example: "MyApp.zip")
        level = try ArchiveKeys.level(of: values, in: Self.levels, path: path)
    }
}

extension MacOSAppBundleOptions.Notarization {
    /// Parses a validated `Notarization` mapping and verifies the bundle signature meets Apple notary requirements
    /// (Developer ID identity, hardened runtime, and secure timestamp).
    ///
    /// - Parameters:
    ///   - values: Notarization mapping entries.
    ///   - signature: Configured bundle signature, or `nil`.
    ///   - path: Dot-separated configuration path for diagnostics (such as `Mac.MacOSAppBundle.Notarization`).
    /// - Throws: ``BundlerError`` if credentials are missing/ambiguous, timeout syntax is invalid, or signature cannot
    /// be notarised.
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
    /// Parses validated `WindowsExeFolder` mapping entries.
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
        if let named = values["Architectures"]?.texts?.compactMap(WindowsArchitecture.init) {
            guard !named.isEmpty else {
                throw BundlerError("\(path).Architectures needs at least one architecture")
            }
            architectures = WindowsArchitecture.allCases.filter(named.contains)
        }
        packaging = values["Packaging"]?.text.flatMap(Packaging.init) ?? .copy
        wrappeCompressionLevel = try Packaging.wrappeCompressionLevel(values, path: path)
        addsVisualCPlusPlusRuntime = values["AddVisualC++Runtime"]?.bool ?? false
        console = values["Console"]?.bool ?? false
        dpiAwareness = values["DPIAwareness"]?.text.flatMap(DPIAwareness.init) ?? .perMonitorV2
        companyName = values["CompanyName"]?.text
        fileDescription = values["FileDescription"]?.text
        if let signature = values["Signature"]?.mapping {
            self.signature = try Signature(signature, path: "\(path).Signature")
        }
        else {
            signature = nil
        }
        if let zipArchive = values["ZipArchive"]?.mapping {
            self.zipArchive = try ZipArchive(zipArchive, path: "\(path).ZipArchive")
        }
        else {
            zipArchive = nil
        }
        if let msix = values["MSIX"]?.mapping {
            let options = try WindowsMSIXOptions(msix, companyName: companyName, path: "\(path).MSIX")
            self.msix = options
            try check(options, path: path)
        }
    }

    /// Throws if the format's other keys don't allow the package that `msix` describes.
    ///
    /// - Parameters:
    ///   - msix: The package's options.
    ///   - path: Dot-separated configuration path of the format for diagnostics (such as `Windows.WindowsExeFolder`).
    private func check(_ msix: WindowsMSIXOptions, path: String) throws(BundlerError) {
        guard msix.isBundle || architectures.count <= 1 else {
            throw BundlerError("""
            \(path).MSIX.FileName is \(msix.fileName), but an .msix holds a single architecture: name an .msixbundle \
            for those of Architectures
            """)
        }
        guard packaging != .wrappe else {
            throw BundlerError("""
            \(path) has MSIX and Packaging: wrappe, whose executable unpacks itself elsewhere and so would run outside \
            the package: use Packaging: copy or static
            """)
        }
        guard zipArchive == nil else {
            throw BundlerError("\(path) has MSIX and ZipArchive, but a package is compressed already: use only one")
        }
        guard msix.distribution == .store || signature != nil else {
            throw BundlerError("""
            \(path).MSIX needs Signature, because outside the Store Windows only installs a signed package. The Store \
            signs those with Distribution: Store
            """)
        }
    }
}

extension WindowsExeFolderOptions.Signature {
    /// Parses a validated `WindowsExeFolder.Signature` mapping.
    ///
    /// - Parameters:
    ///   - values: Signature mapping entries.
    ///   - path: Dot-separated configuration path for diagnostics (such as `Windows.WindowsExeFolder.Signature`).
    /// - Throws: ``BundlerError`` if the mapping doesn't name exactly one certificate, if a key goes with another kind
    ///   of certificate than the one named, or if the thumbprint or the timestamp server is malformed.
    init(_ values: ConfigMapping, path: String) throws(BundlerError) {
        let named = ["Thumbprint", "Subject", "File", "ArtifactSigning"].filter { values[$0] != nil }
        guard named.count == 1, let kind = named.first else {
            let given = named.isEmpty ? "" : ", not " + named.joined(separator: " and ")
            throw BundlerError("""
            \(path) needs one certificate: Thumbprint or Subject, for one in a store; File, for a PFX; or \
            ArtifactSigning\(given)
            """)
        }
        let isInStore = kind == "Thumbprint" || kind == "Subject"
        let machineStore = values["MachineStore"]?.bool
        guard machineStore == nil || isInStore else {
            throw BundlerError("\(path).MachineStore goes only with Thumbprint or Subject, a certificate in a store")
        }
        let password = values["Password"]?.text
        guard password == nil || kind == "File" else {
            throw BundlerError("\(path).Password goes only with File, a PFX")
        }
        switch kind {
        case "Thumbprint":
            // The certificate's dialog shows the thumbprint with spaces, and copies it with a left-to-right mark.
            let thumbprint = (values["Thumbprint"]?.text ?? "").filter { !$0.isWhitespace && $0 != "\u{200E}" }
            guard thumbprint.count == 40, thumbprint.allSatisfy(\.isHexDigit) else {
                throw BundlerError("""
                \(path).Thumbprint must be the certificate's SHA-1 thumbprint, 40 hexadecimal digits, as \
                Get-ChildItem Cert:\\CurrentUser\\My lists it
                """)
            }
            certificate = .thumbprint(thumbprint, machineStore: machineStore ?? false)
        case "Subject":
            guard let subject = values["Subject"]?.text, !subject.isEmpty else {
                throw BundlerError("\(path).Subject must be the name of the certificate's subject, or part of it")
            }
            certificate = .subject(subject, machineStore: machineStore ?? false)
        case "File":
            guard let file = values["File"]?.text, !file.isEmpty else {
                throw BundlerError("\(path).File must be the path of a PFX file")
            }
            guard password?.isEmpty != true else {
                throw BundlerError("\(path).Password is empty: give it the PFX's password, or remove it")
            }
            certificate = .file(file, password: password)
        default:
            let artifactSigning = values["ArtifactSigning"]?.mapping ?? ConfigMapping()
            guard let metadata = artifactSigning["Metadata"]?.text, !metadata.isEmpty,
                  let dlib = artifactSigning["Dlib"]?.text, !dlib.isEmpty else {
                throw BundlerError("""
                \(path).ArtifactSigning needs Metadata, the account's JSON file, and Dlib, the path of \
                Azure.CodeSigning.Dlib.dll
                """)
            }
            certificate = .artifactSigning(metadata: metadata, dlib: dlib)
        }

        let isArtifactSigning = kind == "ArtifactSigning"
        let server = values["TimestampServer"]?.text
        guard values["Timestamp"]?.bool ?? true else {
            guard !isArtifactSigning else {
                throw BundlerError("""
                \(path) needs a timestamp with ArtifactSigning, whose certificates last three days: remove \
                Timestamp: false
                """)
            }
            guard server == nil else {
                throw BundlerError("\(path).TimestampServer can't go with Timestamp: false")
            }
            timestampServer = nil
            return
        }
        if let server {
            let lowercased = server.lowercased()
            let scheme = ["http://", "https://"].first { lowercased.hasPrefix($0) }
            guard let scheme, server.count > scheme.count else {
                throw BundlerError("\(path).TimestampServer must be the http:// or https:// URL of an RFC 3161 server")
            }
        }
        timestampServer = server
            ?? (isArtifactSigning ? Self.artifactSigningTimestampServer : Self.defaultTimestampServer)
    }
}

extension WindowsExeFolderOptions.ZipArchive {
    /// Parses a validated `WindowsExeFolder.ZipArchive` mapping.
    ///
    /// - Parameters:
    ///   - values: ZipArchive mapping entries.
    ///   - path: Dot-separated configuration path for diagnostics (such as `Windows.WindowsExeFolder.ZipArchive`).
    /// - Throws: ``BundlerError`` if `FileName` is missing/invalid or `RootDirectory` is invalid.
    init(_ values: ConfigMapping, path: String) throws(BundlerError) {
        fileName = try ArchiveKeys.fileName(of: values, path: path, platform: .windows, example: "MyApp.zip")
        level = values["Level"]?.text.flatMap(CompressionLevel.init) ?? .optimal
        rootDirectory = try ArchiveKeys.name("RootDirectory", of: values, path: path, platform: .windows)
    }
}

extension LinuxElfFolderOptions {
    /// Parses validated `LinuxElfFolder` mapping entries, including validating `[Desktop Entry]` keys and value types
    /// up front.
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
        if let value = values["FreeDesktopIcon"] {
            let icon = try DocumentIcons.FreeDesktop(value, path: "\(path).FreeDesktopIcon")
            svgIcon = icon.svg
            pngIcons = icon.pngs
        }
        else {
            svgIcon = values["SVGIcon"]?.text
            pngIcons = try Self.pngIcons(values["PNGIcons"], path: "\(path).PNGIcons")
            usesDeprecatedIconKeys = svgIcon != nil || !pngIcons.isEmpty
        }
        if let tapeArchive = values["TapeArchive"]?.mapping {
            self.tapeArchive = try TapeArchive(tapeArchive, path: "\(path).TapeArchive")
        }
        else {
            tapeArchive = nil
        }
        if let flatpak = values["Flatpak"]?.mapping {
            self.flatpak = try LinuxFlatpakOptions(flatpak, path: "\(path).Flatpak")
            try checkFlatpak(path: path)
        }
    }

    /// Throws if the format's other keys don't allow a Flatpak.
    ///
    /// - Parameter path: Dot-separated configuration path of the format for diagnostics (such as
    ///   `Linux.LinuxElfFolder`).
    private func checkFlatpak(path: String) throws(BundlerError) {
        switch packaging {
        case .copy, .static:
            break
        case .system:
            throw BundlerError("""
            \(path) has Flatpak and Packaging: system, but GNOME's runtime doesn't have Swift's libraries: use \
            Packaging: copy or static
            """)
        case .wrappe:
            throw BundlerError("""
            \(path) has Flatpak and Packaging: wrappe, whose executable unpacks itself into the user's home, which \
            the sandbox doesn't keep: use Packaging: copy or static
            """)
        }
        guard tapeArchive == nil else {
            throw BundlerError("\(path) has Flatpak and TapeArchive, but a Flatpak is compressed already: use only one")
        }
    }
}

extension LinuxElfFolderOptions {
    /// Reads a dictionary of PNGs drawn for particular sizes, `PNGIcons`.
    ///
    /// - Parameters:
    ///   - value: The dictionary, or `nil` without the key.
    ///   - path: Dot-separated path of the key for diagnostics (such as
    /// `Linux.LinuxElfFolder.FreeDesktopIcon.PNGIcons`).
    /// - Returns: The files' paths, by size in pixels.
    /// - Throws: ``BundlerError`` if hicolor doesn't have a size, or a size has no file.
    static func pngIcons(_ value: ConfigValue?, path: String) throws(BundlerError) -> [Int: String] {
        var icons: [Int: String] = [:]
        for entry in value?.mapping?.entries ?? [] {
            let entryPath = "\(path).\(entry.key)"
            guard let size = Int(entry.key), hicolorIconSizes.contains(size) else {
                let sizes = hicolorIconSizes.map(String.init).joined(separator: ", ")
                throw BundlerError("\(entryPath) must be a size in pixels that hicolor has: \(sizes)")
            }
            guard let file = entry.value.text, !file.isEmpty else {
                throw BundlerError("\(entryPath) must be the path of a PNG of \(size) by \(size) pixels")
            }
            icons[size] = file
        }
        return icons
    }
}

extension LinuxElfFolderOptions.TapeArchive {
    /// Parses a validated `LinuxElfFolder.TapeArchive` mapping.
    ///
    /// - Parameters:
    ///   - values: TapeArchive mapping entries.
    ///   - path: Dot-separated configuration path for diagnostics (such as `Linux.LinuxElfFolder.TapeArchive`).
    /// - Throws: ``BundlerError`` if `FileName` is missing/invalid, `RootDirectory` is invalid, or `Compress` is
    /// missing
    ///   `Compressor` or specifies an out-of-range `Level`.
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

/// Shared configuration key parsers used across archive formats (`FileName`, `RootDirectory`, `Level`).
enum ArchiveKeys {
    /// Parses a single-component file or directory name (such as `RootDirectory`), rejecting `.`, `..`, `/`, and
    /// Windows-forbidden characters when `platform == .windows`.
    ///
    /// - Parameters:
    ///   - key: Mapping key name (such as `"RootDirectory"`).
    ///   - values: Archive configuration mapping.
    ///   - path: Dot-separated path prefix for diagnostics.
    ///   - platform: Platform whose file name restrictions apply.
    /// - Returns: Validated name, or `nil` if omitted.
    /// - Throws: ``BundlerError`` if the name is invalid.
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

    /// Parses the required `FileName` field using ``name(_:of:path:platform:)``.
    ///
    /// - Parameters:
    ///   - what: What the name is of, for the message when it's missing.
    ///   - values: Archive configuration mapping.
    ///   - path: Dot-separated path prefix for diagnostics.
    ///   - platform: Target platform whose file name rules apply.
    ///   - example: Example archive name shown when missing (such as `MyApp.zip`).
    /// - Returns: Validated file name.
    /// - Throws: ``BundlerError`` if missing or invalid.
    static func fileName(
        ofThe what: String = "archive",
        of values: ConfigMapping,
        path: String,
        platform: Platform,
        example: String
    ) throws(BundlerError) -> String {
        guard let name = try name("FileName", of: values, path: path, platform: platform) else {
            throw BundlerError("\(path) needs FileName, the \(what)'s name, such as \(example)")
        }
        return name
    }

    /// Parses `Level`, or another key of a compression level, defaulting to `levels.upperBound` when omitted.
    ///
    /// - Parameters:
    ///   - key: Mapping key name.
    ///   - values: Configuration mapping.
    ///   - levels: Permitted compression level range.
    ///   - path: Dot-separated path prefix for diagnostics.
    ///   - condition: Optional qualifier appended to range error messages (such as `" with Compressor: gz"`).
    /// - Returns: Validated compression level.
    /// - Throws: ``BundlerError`` if the level lies outside `levels`.
    static func level(
        _ key: String = "Level",
        of values: ConfigMapping,
        in levels: ClosedRange<Int>,
        path: String,
        condition: String = ""
    ) throws(BundlerError) -> Int {
        guard let level = values[key]?.text.flatMap({ Int($0) }) else {
            return levels.upperBound
        }
        guard levels.contains(level) else {
            throw BundlerError("\(path).\(key) must be from \(levels.lowerBound) to \(levels.upperBound)\(condition)")
        }
        return level
    }
}

extension Packaging {
    /// Parses `WrappeCompressionLevel`, defaulting to the maximum level when omitted.
    ///
    /// - Parameters:
    ///   - values: Format configuration mapping.
    ///   - path: Dot-separated path prefix for diagnostics (such as `Windows.WindowsExeFolder`).
    /// - Returns: Validated compression level.
    /// - Throws: ``BundlerError`` if out of ``wrappeCompressionLevels``.
    static func wrappeCompressionLevel(_ values: ConfigMapping, path: String) throws(BundlerError) -> Int {
        try ArchiveKeys.level("WrappeCompressionLevel", of: values, in: wrappeCompressionLevels, path: path)
    }
}

extension ConfigValue {
    /// Underlying mapping if this value is `.mapping`, or `nil`.
    var mapping: ConfigMapping? {
        switch self {
        case let .mapping(mapping):
            mapping
        default:
            nil
        }
    }

    /// Scalar text values if this value is a `.sequence`, or `nil`.
    var texts: [String]? {
        switch self {
        case let .sequence(elements):
            elements.compactMap(\.text)
        default:
            nil
        }
    }

    /// Boolean value if this value is a `.bool` scalar, or `nil`.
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
