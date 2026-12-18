// MARK: - MacOSDistribution

/// How a macOS application reaches its users, which decides what `sd-cli bundle` requires of the profile and checks of
/// the bundle (`MacOSAppBundle.Distribution`).
public enum MacOSDistribution: String, CaseIterable, Sendable {
    /// Only on the developer's own Mac, the default: nothing is required, and the checks give only warnings.
    case `internal` = "Internal"
    /// Outside the App Store, signed with a Developer ID Application certificate and notarised.
    case developerID = "DeveloperID"
    /// On the Mac App Store, in the App Sandbox, with a provisioning profile, in an installer package.
    case appStore = "AppStore"
}

// MARK: - Signing identities

/// What the name of a signing identity says about its certificate.
enum SigningIdentity {
    /// Whether `identity` is a certificate's SHA-1 hash, whose kind its name doesn't tell.
    static func isHash(_ identity: String) -> Bool {
        identity.count == 40 && identity.allSatisfy(\.isHexDigit)
    }

    /// Whether `identity` signs applications for distribution outside the App Store.
    static func isDeveloperIDApplication(_ identity: String) -> Bool {
        identity.hasPrefix("Developer ID Application")
    }

    /// Whether `identity` signs applications for the App Store.
    static func isAppStoreApplication(_ identity: String) -> Bool {
        identity.hasPrefix("Apple Distribution") || identity.hasPrefix("3rd Party Mac Developer Application")
    }

    /// Whether `identity` signs installer packages for the App Store.
    static func isAppStoreInstaller(_ identity: String) -> Bool {
        identity.hasPrefix("3rd Party Mac Developer Installer") || identity.hasPrefix("Mac Installer Distribution")
    }
}

// MARK: - Options

public extension MacOSAppBundleOptions {
    /// An installer package made with `productbuild`, which installs the bundle in `/Applications`, and which App Store
    /// Connect takes (`InstallerPackage`).
    struct InstallerPackage: Equatable, Sendable {
        /// The package's file name in the output directory, or in the archive (such as `MyApp.pkg`).
        public var fileName: String
        /// The installer certificate that signs the package, or `nil` for an unsigned package.
        public var identity: String?
    }

    /// A disk image made with `diskutil image`, which holds the bundle and, by default, a link to `/Applications`
    /// (`DiskImage`).
    struct DiskImage: Equatable, Sendable {
        /// The image's file name in the output directory, or in the archive (such as `MyApp.dmg`).
        public var fileName: String
        /// The name of the volume that the image mounts as, or `nil` for the profile's `Name`.
        public var volumeName: String?
        /// Whether the image has a link to `/Applications`, onto which the user drags the bundle.
        public var applicationsLink: Bool
        /// Files and directories, relative to the configuration file, copied to the image's root: a file under its own
        /// name, and a directory's contents, subdirectories included, without the directory's name.
        public var copy: [String] = []
    }

    /// Where the application's privacy manifest comes from (`PrivacyManifest`).
    enum PrivacyManifestSource: Equatable, Sendable {
        /// A `PrivacyInfo.xcprivacy` file, relative to the configuration file.
        case file(String)
        /// Declarations in the profile.
        case declared(PrivacyManifest)
    }
}

// MARK: - Reading the profile

extension MacOSAppBundleOptions.InstallerPackage {
    /// Reads the already validated dictionary of `InstallerPackage`.
    ///
    /// - Parameters:
    ///   - values: The dictionary.
    ///   - path: Dot-separated path of the key for diagnostics.
    /// - Throws: ``BundlerError`` if `FileName` is missing or isn't a file's name, or `Identity` is empty.
    init(_ values: ConfigMapping, path: String) throws(BundlerError) {
        guard let name = try ArchiveKeys.name("FileName", of: values, path: path, platform: .macOS) else {
            throw BundlerError("\(path) needs FileName, the package's name, such as MyApp.pkg")
        }
        fileName = name
        identity = values["Identity"]?.text
        if identity?.isEmpty == true {
            throw BundlerError("\(path).Identity can't be empty: give an installer certificate, or leave it out")
        }
    }
}

extension MacOSAppBundleOptions.DiskImage {
    /// Reads the already validated dictionary of `DiskImage`.
    ///
    /// - Parameters:
    ///   - values: The dictionary.
    ///   - path: Dot-separated path of the key for diagnostics.
    /// - Throws: ``BundlerError`` if `FileName` is missing or isn't a file's name, `VolumeName` is invalid, or an
    /// element of `Copy` is empty.
    init(_ values: ConfigMapping, path: String) throws(BundlerError) {
        guard let name = try ArchiveKeys.name("FileName", of: values, path: path, platform: .macOS) else {
            throw BundlerError("\(path) needs FileName, the image's name, such as MyApp.dmg")
        }
        fileName = name
        volumeName = try ArchiveKeys.name("VolumeName", of: values, path: path, platform: .macOS)
        applicationsLink = values["ApplicationsLink"]?.bool ?? true
        copy = values["Copy"]?.texts ?? []
        guard !copy.contains(where: \.isEmpty) else {
            throw BundlerError("\(path).Copy has an empty path")
        }
    }
}

extension MacOSAppBundleOptions {
    /// Checks the rules that `Distribution` sets on the rest of the options, which are configuration errors.
    ///
    /// - Parameter path: Dot-separated path of `MacOSAppBundle` for diagnostics.
    /// - Throws: ``BundlerError`` at the first rule broken.
    func checkDistribution(path: String) throws(BundlerError) {
        let distributionPath = "\(path).Distribution: \(distribution.rawValue)"
        if diskImage != nil, installerPackage != nil {
            throw BundlerError("\(path) has DiskImage and InstallerPackage: a bundle goes in one of them")
        }
        if !capabilities.isEmpty, signature == nil {
            throw BundlerError("""
            \(path).Capabilities needs Signature, since entitlements are part of it: Identity: - signs ad hoc
            """)
        }
        if let profile = signature?.provisioningProfile, signature?.isAdHoc == true {
            throw BundlerError("""
            \(path).Signature.ProvisioningProfile, \(profile), needs a certificate in Identity, which the profile \
            names: an ad-hoc signature can't have one
            """)
        }

        switch distribution {
        case .internal:
            break
        case .developerID:
            guard let signature, !signature.isAdHoc else {
                throw BundlerError("\(distributionPath) needs Signature with a Developer ID Application certificate")
            }
            guard SigningIdentity.isDeveloperIDApplication(signature.identity)
                || SigningIdentity.isHash(signature.identity) else {
                throw BundlerError("""
                \(distributionPath) needs a Developer ID Application certificate, and the signing identity is \
                "\(signature.identity)"
                """)
            }
            if installerPackage != nil {
                throw BundlerError("""
                \(path).InstallerPackage is for Distribution: AppStore; outside the App Store, give DiskImage or \
                ZipArchive
                """)
            }
        case .appStore:
            guard let signature, !signature.isAdHoc else {
                throw BundlerError("""
                \(distributionPath) needs Signature with an Apple Distribution certificate, or a 3rd Party Mac \
                Developer Application one
                """)
            }
            guard SigningIdentity.isAppStoreApplication(signature.identity)
                || SigningIdentity.isHash(signature.identity) else {
                throw BundlerError("""
                \(distributionPath) needs an Apple Distribution certificate, or a 3rd Party Mac Developer \
                Application one, and the signing identity is "\(signature.identity)"
                """)
            }
            guard signature.provisioningProfile != nil else {
                throw BundlerError("""
                \(distributionPath) needs Signature.ProvisioningProfile, a Mac App Store profile for the AppID, from \
                the Certificates, Identifiers & Profiles page of Apple's developer site
                """)
            }
            guard category != nil else {
                throw BundlerError("""
                \(distributionPath) needs Category, the App Store's category, such as \
                public.app-category.productivity
                """)
            }
            if capabilities.sandbox == false {
                throw BundlerError("""
                \(distributionPath) runs in the App Sandbox: remove Sandbox: false from Capabilities
                """)
            }
            if notarization != nil {
                throw BundlerError("""
                \(path).Notarization is for Distribution: DeveloperID: the App Store checks what it's sent itself
                """)
            }
            if diskImage != nil {
                throw BundlerError("""
                \(path).DiskImage is for Distribution: DeveloperID or Internal: the App Store takes an \
                InstallerPackage
                """)
            }
            if let identity = installerPackage?.identity, !SigningIdentity.isAppStoreInstaller(identity),
               !SigningIdentity.isHash(identity) {
                throw BundlerError("""
                \(path).InstallerPackage.Identity needs a 3rd Party Mac Developer Installer certificate, or a Mac \
                Installer Distribution one, and it's "\(identity)"
                """)
            }
            if installerPackage != nil, installerPackage?.identity == nil {
                throw BundlerError("""
                \(path).InstallerPackage needs Identity with Distribution: AppStore, a 3rd Party Mac Developer \
                Installer certificate, or a Mac Installer Distribution one
                """)
            }
        }
    }

    /// Warnings about what `Distribution` advises against without forbidding it.
    ///
    /// - Parameter path: Dot-separated path of `MacOSAppBundle` for diagnostics.
    /// - Returns: Warning messages.
    func distributionWarnings(path: String) -> [String] {
        var warnings = capabilities.warnings(for: distribution, path: "\(path).Capabilities")
        switch distribution {
        case .internal:
            if notarization != nil {
                warnings.append("""
                \(path).Notarization is for an application that others will run: say so with \
                Distribution: DeveloperID, which also checks the rest of the profile for it
                """)
            }
            if installerPackage != nil {
                warnings.append("""
                \(path).InstallerPackage is for the App Store: say so with Distribution: AppStore, which also \
                checks the rest of the profile for it
                """)
            }
            if notarization != nil, let identity = signature?.identity,
               !SigningIdentity.isDeveloperIDApplication(identity), !SigningIdentity.isHash(identity) {
                warnings.append("""
                \(path).Notarization needs a Developer ID Application certificate, and the signing identity is \
                "\(identity)", which Apple's notary service will likely refuse
                """)
            }
        case .developerID:
            if notarization == nil {
                warnings.append("""
                \(path).Distribution: DeveloperID without Notarization: Gatekeeper won't open the application on \
                other Macs without asking the user to allow it in System Settings
                """)
            }
        case .appStore:
            if installerPackage == nil {
                warnings.append("""
                \(path).Distribution: AppStore without InstallerPackage makes a bundle, and App Store Connect takes an \
                installer package: add InstallerPackage
                """)
            }
        }
        return warnings
    }
}
