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

/// A profile after inheritance and validation: what to build, and the distributable to make of it.
public struct Profile: Equatable, Sendable {
    /// The profile's name.
    public var name: String
    /// The application's identifier, in reverse DNS, such as `org.example.app`.
    public var appID: String
    /// The application's name, as people see it.
    public var displayName: String
    /// The version as the file declares it, before its macros are replaced.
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
    /// - Parameters:
    ///   - name: The profile's name, or `nil` if none was chosen.
    ///   - warnings: Where the warnings about unknown keys go.
    /// - Returns: The profile.
    /// - Throws: ``BundlerError`` if no profile was chosen, it doesn't exist or makes nothing, or its values are wrong.
    func profile(named name: String?, warnings: inout [String]) throws(BundlerError) -> Profile {
        guard let name, declaration(named: name) != nil else {
            throw BundlerError("profile not selected or not found" + listOfProfiles)
        }
        let values = try resolve(name)
        try Schema.check(values, fields: Schema.profile, path: name, warnings: &warnings)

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
