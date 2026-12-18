import Foundation
import PathWorks

// MARK: - MacOSAppBundle

/// Implements the `MacOSAppBundle` format: a standard `<Name>.app` bundle.
///
/// ```text
/// <Name>.app/Contents/
///     Info.plist, PkgInfo
///     MacOS/<executable>
///     Frameworks/<dynamic libraries and frameworks from the build linked by the executable>
///     Resources/<package>_<target>.bundle…, AppIcon.icns, Assets.car, Licenses/
/// ```
///
/// `Bundle.module` finds resource bundles in `Contents/Resources` (`Bundle.main.resourceURL`), while `@rpath` resolves
/// bundled libraries in `Contents/Frameworks`.
struct MacOSAppBundle: DistributableFormat {
    /// Bundler profile.
    let profile: Profile
    /// Format options.
    let options: MacOSAppBundleOptions
    /// Directory containing the configuration file, used to resolve relative profile paths.
    let configurationDirectory: String
    /// Whether to check the bundle against Apple's rules before signing it (`--apple-compliance-check`).
    var checksAppleCompliance = true

    /// Base icon file name (without extension) written to `Resources` when built from `Icns` or `Icon`.
    static let iconName = "AppIcon"

    /// Dot-separated path of the format's key, for diagnostics.
    private var path: String {
        "\(profile.name).\(FormatKey.macOSAppBundle.rawValue)"
    }

    /// External CLI tools required for this configuration.
    var requiredTools: [Tool] {
        var tools: [Tool] = [.otool]
        if options.appIcon != nil {
            tools.append(.actool)
        }
        else if options.icns == nil, profile.icon != nil {
            tools += [.sips, .iconutil]
        }
        if let signature = options.signature {
            tools.append(.codesign)
            if !signature.isAdHoc {
                tools.append(.security)
            }
        }
        if let notarization = options.notarization {
            tools += [.ditto, .notarytool]
            if notarization.staples {
                tools.append(.stapler)
            }
        }
        if checksAppleCompliance {
            tools += [.nm, .plutil]
        }
        if options.diskImage != nil {
            tools += [.ditto, .diskutil]
        }
        if let package = options.installerPackage {
            tools.append(.productbuild)
            if package.identity != nil {
                tools.append(.security)
            }
        }
        return tools
    }

    /// Warnings about what the profile's `Distribution` advises against, and about the extensions of the container's
    /// file name.
    var warnings: [String] {
        var warnings = options.distributionWarnings(path: path)
        if let diskImage = options.diskImage, !diskImage.fileName.lowercased().hasSuffix(".dmg") {
            warnings.append("\(path).DiskImage.FileName is \(diskImage.fileName), which doesn't end in .dmg")
        }
        if let package = options.installerPackage, !package.fileName.lowercased().hasSuffix(".pkg") {
            warnings.append("\(path).InstallerPackage.FileName is \(package.fileName), which doesn't end in .pkg")
        }
        return warnings
    }

    /// `swift build` arguments adding `--arch` flags and `@executable_path/../Frameworks` as an rpath.
    var buildArguments: [String] {
        options.architectures.flatMap { ["--arch", $0.rawValue] }
            + ["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"]
    }

    /// Optional zip archive wrapper (`ditto`), or `nil` if unarchived.
    var archive: Archive? {
        options.zipArchive.map(Archive.ditto)
    }

    /// Bundle output path inside `output`.
    func destination(in output: String) -> String {
        output.appendingPathComponent(profile.displayName + ".app")
    }

    /// Profile-referenced files that must exist before building.
    var namedFiles: [(key: String, path: String)] {
        var files: [(String, String)] = []
        if let appIcon = options.appIcon {
            files.append(("\(FormatKey.macOSAppBundle.rawValue).AppIcon", appIcon))
        }
        else if let icns = options.icns {
            files.append(("\(FormatKey.macOSAppBundle.rawValue).Icns", icns))
        }
        else if let icon = profile.icon {
            files.append(("Icon", icon))
        }
        if let entitlements = options.signature?.entitlements {
            files.append(("\(FormatKey.macOSAppBundle.rawValue).Signature.Entitlements", entitlements))
        }
        if let provisioningProfile = options.signature?.provisioningProfile {
            files.append(("\(FormatKey.macOSAppBundle.rawValue).Signature.ProvisioningProfile", provisioningProfile))
        }
        if case let .file(manifest)? = options.privacyManifest {
            files.append(("\(FormatKey.macOSAppBundle.rawValue).PrivacyManifest", manifest))
        }
        for item in options.diskImage?.copy ?? [] {
            files.append(("\(FormatKey.macOSAppBundle.rawValue).DiskImage.Copy", item))
        }
        switch options.notarization?.credentials {
        case let .keychainProfile(_, keychain?):
            files.append(("\(FormatKey.macOSAppBundle.rawValue).Notarization.Keychain", keychain))
        case let .apiKey(path, _, _):
            files.append(("\(FormatKey.macOSAppBundle.rawValue).Notarization.APIKey", path))
        default:
            break
        }
        return files + licenceFiles
    }

    /// Verifies that the signing identities are present in the keychain, that Apple's notary service accepts configured
    /// credentials, and that the provisioning profile can sign the application, and reads the privacy manifest's file
    /// and the entitlements' file, so that a mistake in them stops the bundler before it builds.
    ///
    /// - Parameters:
    ///   - toolbox: Resolved CLI tools (including `security`, plus `notarytool` when notarising).
    ///   - version: Application version (unused by this format's pre-build check).
    /// - Throws: ``BundlerError`` if an identity is missing, notary credentials are rejected, the provisioning profile
    /// doesn't match, or a file can't be read.
    func checkBeforeBuilding(toolbox: Toolbox, version _: AppVersion) throws(BundlerError) {
        _ = try ownPrivacyManifest()
        let requested = try requestedEntitlements()
        if let diskImage = options.diskImage {
            _ = try diskImageCopies(diskImage)
            let image = try Subprocess.complete(toolbox.path(of: .diskutil), ["image", "create", "from", "--help"])
            guard image.succeeded else {
                // An older macOS's diskutil hasn't got the command; a sandbox, such as the command plugin's, can keep
                // it from running too, so what diskutil says goes with the message.
                let said = (image.errors.isEmpty ? image.output : image.errors).trimmingWhitespace()
                let saying = said.isEmpty ? "" : "; diskutil says: " + said
                throw BundlerError("""
                \(path).DiskImage needs diskutil image create from, which doesn't run here: this macOS's diskutil \
                hasn't got the image command, or a sandbox keeps it from the disks\(saying)
                """)
            }
        }
        if let identity = options.installerPackage?.identity {
            let installers = try Subprocess.run(toolbox.path(of: .security), ["find-identity", "-v"])
            guard ProvisioningProfile.certificateHash(of: identity, in: installers) != nil else {
                throw BundlerError("""
                the installer identity "\(identity)" of InstallerPackage isn't in the keychain; \
                security find-identity -v lists those that are
                """)
            }
        }
        guard let signature = options.signature, !signature.isAdHoc else {
            return
        }
        if let notarization = options.notarization {
            let outcome = try Subprocess.complete(
                toolbox.path(of: .notarytool),
                ["history"] + notarization.credentials.arguments(resolve: resolve) + ["--output-format", "json"]
            )
            guard outcome.succeeded else {
                throw BundlerError("""
                Apple's notary service doesn't accept the credentials of Notarization; notarytool says:
                \(outcome.errors.isEmpty ? outcome.output.trimmingWhitespace() : outcome.errors)
                """)
            }
        }
        let identities = try Subprocess.run(
            toolbox.path(of: .security),
            ["find-identity", "-v", "-p", "codesigning"]
        )
        guard ProvisioningProfile.certificateHash(of: signature.identity, in: identities) != nil else {
            throw BundlerError("""
            the signing identity "\(signature.identity)" isn't in the keychain; \
            security find-identity -v -p codesigning lists those that are
            """)
        }
        if let provisioningProfile = try self.provisioningProfile(security: toolbox.path(of: .security)) {
            try provisioningProfile.check(
                appID: profile.appID,
                distribution: options.distribution,
                certificateHash: ProvisioningProfile.certificateHash(of: signature.identity, in: identities),
                requested: requested,
                path: "\(path).Signature.ProvisioningProfile"
            )
        }
    }

    /// Refuses SwiftDuet's `ApplePrivateAPIs` trait with `Distribution: AppStore`, and checks that
    /// `MinimumSystemVersion` is not older than `Package.swift`'s macOS deployment target.
    ///
    /// - Parameters:
    ///   - package: The package graph, with the traits of its dependencies.
    ///   - product: The product to build (unused).
    /// - Throws: ``BundlerError`` if the trait is on for an App Store build or `MinimumSystemVersion` is older than
    ///   `Package.swift`'s macOS platform.
    func checkPackage(_ package: PackageGraph, product _: PackageGraph.Product) throws(BundlerError) {
        try Self.checkMinimumSystemVersion(
            profile: options.minimumSystemVersion,
            compiled: package.minimumMacOSVersion,
            source: "Package.swift's macOS platform",
            path: path
        )
        guard options.distribution == .appStore, package.swiftDuet?.traits.contains("ApplePrivateAPIs") == true else {
            return
        }
        throw BundlerError("""
        \(path).Distribution: AppStore can't have SwiftDuet's ApplePrivateAPIs trait, whose code the App Store \
        doesn't allow: remove it from Traits, or from the dependency's traits in Package.swift
        """)
    }

    // MARK: Entitlements and privacy

    /// The profile's own privacy manifest, read from its file or its declarations, or `nil`.
    ///
    /// - Throws: ``BundlerError`` if the file can't be read or isn't a privacy manifest.
    func ownPrivacyManifest() throws(BundlerError) -> PrivacyManifest? {
        switch options.privacyManifest {
        case let .file(file)?: try PrivacyManifest(contentsOf: resolve(file))
        case let .declared(manifest)?: manifest
        case nil: nil
        }
    }

    /// The entitlements the profile asks for, before the provisioning profile's identifiers: those of `Capabilities`,
    /// with those of `Signature.Entitlements` over them, key by key.
    ///
    /// - Throws: ``BundlerError`` if the entitlements' file can't be read or isn't a dictionary.
    func requestedEntitlements() throws(BundlerError) -> [String: Any] {
        var entitlements = options.capabilities.entitlements(for: options.distribution)
        if let file = options.signature?.entitlements {
            let path = resolve(file)
            guard let data = FileManager.default.contents(atPath: path),
                  let own = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any] else {
                throw BundlerError(
                    "\(self.path).Signature.Entitlements, \(path), isn't a property list of entitlements"
                )
            }
            entitlements.merge(own) { _, file in file }
        }
        return entitlements
    }

    /// The decoded provisioning profile of `Signature.ProvisioningProfile`, or `nil`.
    ///
    /// - Parameter security: Path of the `security` tool.
    /// - Throws: ``BundlerError`` if it can't be decoded.
    private func provisioningProfile(security: String) throws(BundlerError) -> ProvisioningProfile? {
        try options.signature?.provisioningProfile.map { file throws(BundlerError) in
            try ProvisioningProfile.decode(resolve(file), security: security)
        }
    }

    /// Assembles the `.app` bundle at `destination`.
    ///
    /// - Parameters:
    ///   - context: Build outputs and package metadata.
    ///   - destination: Empty output path for the bundle.
    /// - Throws: ``BundlerError`` if copying, signing, notarising, or tool invocation fails.
    func assemble(_ context: AssemblyContext, at destination: String) throws(BundlerError) {
        let contents = destination.appendingPathComponent("Contents")
        let macOS = contents.appendingPathComponent("MacOS")
        let resources = contents.appendingPathComponent("Resources")
        try FileSystem.createDirectory(macOS)
        try FileSystem.createDirectory(resources)

        let executableName = options.executableName ?? context.product.name
        let executable = macOS.appendingPathComponent(executableName)
        try FileSystem.copy(context.binDirectory.appendingPathComponent(context.product.name), to: executable)
        try copyLibraries(of: executable, to: contents.appendingPathComponent("Frameworks"), context: context)
        let bundleBinaries = try [executable] + (Self.binaries(in: contents.appendingPathComponent("Frameworks")))
        try processDebugSymbols(of: bundleBinaries, context: context)

        try context.copyResourceBundles(to: resources)

        if options.minimumSystemVersion != nil, context.package.minimumMacOSVersion == nil {
            try Self.checkMinimumSystemVersion(
                profile: options.minimumSystemVersion,
                compiled: context.swiftDuetMinimumMacOSVersion(),
                source: "SwiftDuet's macOS platform",
                path: path
            )
        }
        let minimumSystemVersion = try Self.minimumSystemVersion(
            profile: options.minimumSystemVersion,
            package: context.package.minimumMacOSVersion,
            swiftDuet: context.swiftDuetMinimumMacOSVersion
        )
        let iconKeys = try makeIcon(in: resources, minimumSystemVersion: minimumSystemVersion, context: context)

        try copyLicences(for: .macOS, to: resources.appendingPathComponent("Licenses"), context: context)

        var plists: [String] = []
        let (manifest, modules) = try context.privacyManifest(own: ownPrivacyManifest())
        // A manifest that the profile gives is written even if it declares nothing, which says so.
        if !manifest.isEmpty || options.privacyManifest != nil {
            let file = resources.appendingPathComponent("PrivacyInfo.xcprivacy")
            try FileSystem.write(manifest.data(), to: file)
            plists.append(file)
            let sources = (options.privacyManifest == nil ? [] : ["the profile's"])
                + modules.map { "\($0)'s" }
            context
                .report(.progress("Wrote the privacy manifest, with \(sources.joined(separator: ", ")) declarations"))
        }

        let plist = try Self.infoPlist(
            profile: profile,
            options: options,
            version: context.version,
            executableName: executableName,
            minimumSystemVersion: minimumSystemVersion,
            iconKeys: iconKeys
        )
        let infoPlist = contents.appendingPathComponent("Info.plist")
        try FileSystem.write(Self.encode(plist), to: infoPlist)
        plists.append(infoPlist)
        try FileSystem.write(Data("APPL????".utf8), to: contents.appendingPathComponent("PkgInfo"))

        var entitlements = try requestedEntitlements()
        if let signature = options.signature, let file = signature.provisioningProfile {
            let provisioningProfile = try ProvisioningProfile.decode(
                resolve(file),
                security: context.toolbox.path(of: .security)
            )
            entitlements.merge(provisioningProfile.identifierEntitlements(appID: profile.appID)) { own, _ in own }
            try FileSystem.copy(resolve(file), to: contents.appendingPathComponent("embedded.provisionprofile"))
            context.report(.progress("Embedded the provisioning profile \"\(provisioningProfile.name)\""))
        }
        var entitlementsFile: String?
        if !entitlements.isEmpty {
            let file = context.temporaryDirectory.appendingPathComponent("App.entitlements")
            try FileSystem.write(Self.encode(entitlements, what: "the entitlements"), to: file)
            plists.append(file)
            entitlementsFile = file
        }

        if checksAppleCompliance {
            try MacOSCompliance.check(
                destination,
                binaries: bundleBinaries,
                manifest: manifest,
                entitlements: entitlements,
                infoPlist: plist,
                plists: plists,
                distribution: options.distribution,
                context: context
            )
        }

        if let signature = options.signature {
            try sign(destination, with: signature, entitlements: entitlementsFile, toolbox: context.toolbox)
            context
                .report(.progress("Signed \(destination.lastPathComponent ?? destination) with \(signature.identity)"))
        }
        if let notarization = options.notarization {
            try notarize(destination, with: notarization, context: context)
        }
    }

    /// The binaries of the libraries in `Contents/Frameworks`: each `.dylib`, and the executable of each framework.
    ///
    /// - Parameter frameworks: The bundle's `Contents/Frameworks`, which may not exist.
    /// - Returns: Absolute paths.
    private static func binaries(in frameworks: String) throws(BundlerError) -> [String] {
        guard FileSystem.exists(frameworks) else {
            return []
        }
        return try FileSystem.contents(of: frameworks).map { name in
            let library = frameworks.appendingPathComponent(name)
            return name.hasSuffix(".framework")
                ? library.appendingPathComponent(String(name.dropLast(".framework".count)))
                : library
        }
    }

    /// Extracts `.dSYM` bundles into `context.outputDirectory` and/or strips non-global symbols from `binaries`
    /// according to `profile.build.debugSymbols`, before signing.
    private func processDebugSymbols(of binaries: [String], context: AssemblyContext) throws(BundlerError) {
        guard let mode = profile.build.debugSymbols else {
            return
        }
        switch mode {
        case .embedded:
            return
        case .separate:
            try FileSystem.createDirectory(context.outputDirectory)
            let dsymutil = context.toolbox.path(of: .dsymutil)
            let strip = context.toolbox.path(of: .strip)
            var extracted: [String] = []
            for binary in binaries {
                let name = binary.lastPathComponent ?? binary
                let dsymName = name + ".dSYM"
                let dsym = context.outputDirectory.appendingPathComponent(dsymName)
                if FileSystem.exists(dsym) {
                    try FileSystem.remove(dsym)
                }
                try Subprocess.run(dsymutil, [binary, "-o", dsym])
                try Subprocess.run(strip, ["-x", binary])
                extracted.append(dsymName)
            }
            if !extracted.isEmpty {
                context
                    .report(
                        .progress(
                            "Extracted debug symbols (\(extracted.joined(separator: ", "))) and stripped binaries"
                        )
                    )
            }
        case .none:
            let strip = context.toolbox.path(of: .strip)
            for binary in binaries {
                try Subprocess.run(strip, ["-x", binary])
            }
            if !binaries.isEmpty {
                context.report(.progress("Stripped debug symbols from the bundle's binaries"))
            }
        }
    }

    // MARK: Info.plist

    /// Returns whether `version` is a dot-separated numeric macOS version string (such as `13.0` or `14.2.1`).
    static func isValidVersion(_ version: String) -> Bool {
        let parts = version.split(separator: ".", omittingEmptySubsequences: false)
        return !parts.isEmpty && parts.allSatisfy { part in
            !part.isEmpty && part.allSatisfy { $0.isASCII && $0.isNumber }
        }
    }

    /// Compares two numeric dot-separated version strings component by component, treating missing trailing components
    /// as `0` (so `14` equals `14.0`).
    static func compareVersions(_ lhs: String, _ rhs: String) -> ComparisonResult {
        let left = lhs.split(separator: ".").compactMap { Int($0) }
        let right = rhs.split(separator: ".").compactMap { Int($0) }
        let count = max(left.count, right.count)
        for index in 0 ..< count {
            let a = index < left.count ? left[index] : 0
            let b = index < right.count ? right[index] : 0
            if a < b {
                return .orderedAscending
            }
            if a > b {
                return .orderedDescending
            }
        }
        return .orderedSame
    }

    /// Rejects a `MinimumSystemVersion` that is older than the macOS deployment target Swift compiles the binary for.
    ///
    /// - Parameters:
    ///   - profile: Explicit `MinimumSystemVersion` from `MacOSAppBundle`, or `nil`.
    ///   - compiled: Minimum macOS version from `Package.swift` (or SwiftDuet's manifest), or `nil`.
    ///   - source: Human-readable label of `compiled` (such as `Package.swift's macOS platform`).
    ///   - path: Dot-separated path of `MacOSAppBundle` for diagnostics.
    /// - Throws: ``BundlerError`` if `profile` is older than `compiled`.
    static func checkMinimumSystemVersion(
        profile: String?,
        compiled: String?,
        source: String,
        path: String
    ) throws(BundlerError) {
        guard let profile, let compiled, compareVersions(profile, compiled) == .orderedAscending else {
            return
        }
        throw BundlerError("""
        \(path).MinimumSystemVersion is \(profile), which is older than \(source) (\(compiled)): Swift compiles the \
        executable for macOS \(compiled), so it won't launch on \(profile). Lower the macOS platform in Package.swift, \
        or raise MinimumSystemVersion
        """)
    }

    /// Resolves `LSMinimumSystemVersion` from `MinimumSystemVersion`, the package manifest's macOS platform, or
    /// SwiftDuet's manifest (in priority order).
    ///
    /// - Parameters:
    ///   - profile: Explicit `MinimumSystemVersion` from the profile, or `nil`.
    ///   - package: macOS version from the root package manifest, or `nil`.
    ///   - swiftDuet: Closure querying SwiftDuet's manifest lazily only if both earlier sources are `nil`.
    /// - Returns: Minimum macOS version string (such as `13.0`).
    /// - Throws: ``BundlerError`` if no source declares a version or reading SwiftDuet's manifest fails.
    static func minimumSystemVersion(
        profile: String?,
        package: String?,
        swiftDuet: () throws(BundlerError) -> String?
    ) throws(BundlerError) -> String {
        if let version = profile ?? package {
            return version
        }
        if let version = try swiftDuet() {
            return version
        }
        throw BundlerError(
            "Package.swift declares no macOS platform, and the package doesn't depend on a SwiftDuet whose manifest "
                + "does: declare one in its platforms, or give the profile MinimumSystemVersion"
        )
    }

    /// Builds the `Info.plist` dictionary by merging generated defaults, icon keys, and profile `InfoPlist` overrides.
    ///
    /// - Parameters:
    ///   - profile: Active bundler profile.
    ///   - options: Format options.
    ///   - version: Expanded application version.
    ///   - executableName: Executable file name inside `Contents/MacOS`.
    ///   - minimumSystemVersion: Resolved `LSMinimumSystemVersion`.
    ///   - iconKeys: Icon entries such as `CFBundleIconFile`.
    /// - Returns: Serialisable property list dictionary.
    /// - Throws: ``BundlerError`` if `InfoPlist` contains values unsupported in a property list.
    static func infoPlist(
        profile: Profile,
        options: MacOSAppBundleOptions,
        version: AppVersion,
        executableName: String,
        minimumSystemVersion: String,
        iconKeys: [String: Any]
    ) throws(BundlerError) -> [String: Any] {
        var plist: [String: Any] = [
            "CFBundleDevelopmentRegion": "en",
            "CFBundleDisplayName": profile.displayName,
            "CFBundleExecutable": executableName,
            "CFBundleIdentifier": profile.appID,
            "CFBundleInfoDictionaryVersion": "6.0",
            "CFBundleName": profile.displayName,
            "CFBundlePackageType": "APPL",
            "CFBundleShortVersionString": version.numeric,
            "CFBundleVersion": profile.buildNumber.map(String.init) ?? version.text,
            "LSMinimumSystemVersion": minimumSystemVersion,
            "NSHighResolutionCapable": true,
            "NSPrincipalClass": "NSApplication",
        ]
        if let copyright = profile.copyright {
            plist["NSHumanReadableCopyright"] = copyright
        }
        if let category = options.category {
            plist["LSApplicationCategoryType"] = category
        }
        if !profile.urlSchemes.isEmpty {
            plist["CFBundleURLTypes"] = [
                ["CFBundleURLName": profile.appID, "CFBundleURLSchemes": profile.urlSchemes],
            ]
        }
        plist.merge(iconKeys) { _, icon in icon }
        plist.merge(options.capabilities.infoPlistKeys) { _, description in description }
        for entry in options.infoPlist.entries {
            plist[entry.key] = try propertyListValue(
                entry.value,
                path: "\(profile.name).MacOSAppBundle.InfoPlist.\(entry.key)"
            )
        }
        return plist
    }

    /// Converts a configuration `ConfigValue` into a Cocoa property list value.
    private static func propertyListValue(_ value: ConfigValue, path: String) throws(BundlerError) -> Any {
        switch value {
        case let .scalar(scalar):
            switch scalar.kind {
            case .string:
                return scalar.text
            case .bool:
                return value.bool ?? false
            case .int:
                guard let number = Int(scalar.text) else {
                    throw BundlerError("\(path) is an integer that a property list can't hold")
                }
                return number
            case .float:
                guard let number = Double(scalar.text) else {
                    throw BundlerError("\(path) is a number that a property list can't hold")
                }
                return number
            case .null:
                throw BundlerError("\(path) has no value, which a property list can't hold")
            }
        case let .sequence(elements):
            var array: [Any] = []
            for (index, element) in elements.enumerated() {
                try array.append(propertyListValue(element, path: "\(path)[\(index)]"))
            }
            return array
        case let .mapping(mapping):
            var dictionary: [String: Any] = [:]
            for entry in mapping.entries {
                dictionary[entry.key] = try propertyListValue(entry.value, path: "\(path).\(entry.key)")
            }
            return dictionary
        }
    }

    /// Serialises a property list dictionary as XML data.
    ///
    /// - Parameters:
    ///   - plist: The dictionary.
    ///   - what: What it is, for the message if it can't be written.
    private static func encode(_ plist: [String: Any], what: String = "the Info.plist") throws(BundlerError) -> Data {
        do {
            return try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        }
        catch {
            throw BundlerError("\(what) can't be written: \(error.localizedDescription)")
        }
    }

    // MARK: Icon

    /// Populates the app icon in `Resources` from `AppIcon`, `Icns`, or `Icon`, returning `Info.plist` keys referencing
    /// it (or empty if no icon is configured).
    private func makeIcon(
        in resources: String,
        minimumSystemVersion: String,
        context: AssemblyContext
    ) throws(BundlerError) -> [String: Any] {
        if let appIcon = options.appIcon {
            let source = resolve(appIcon)
            let name = source.lastPathComponent?.separateExtension.base ?? ""
            let partial = context.temporaryDirectory.appendingPathComponent("AppIcon-partial.plist")
            try Subprocess.run(context.toolbox.path(of: .actool), [
                source,
                "--compile",
                resources,
                "--platform",
                "macosx",
                "--target-device",
                "mac",
                "--minimum-deployment-target",
                minimumSystemVersion,
                "--app-icon",
                name,
                "--output-partial-info-plist",
                partial,
                "--output-format",
                "human-readable-text",
                "--errors",
                "--warnings",
            ])
            context.report(.progress("Compiled the icon \(source.lastPathComponent ?? source)"))
            guard let data = FileManager.default.contents(atPath: partial),
                  let keys = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
                throw BundlerError("actool didn't write the icon's keys for the Info.plist")
            }
            return keys
        }
        if let icns = options.icns {
            try FileSystem.copy(resolve(icns), to: resources.appendingPathComponent(Self.iconName + ".icns"))
            return ["CFBundleIconFile": Self.iconName]
        }
        if let icon = profile.icon {
            try makeIcns(
                from: resolve(icon),
                to: resources.appendingPathComponent(Self.iconName + ".icns"),
                context: context
            )
            context.report(.progress("Made \(Self.iconName).icns from \(icon)"))
            return ["CFBundleIconFile": Self.iconName]
        }
        return [:]
    }

    /// Generates an `.icns` file from a PNG using `sips` and `iconutil` across all standard macOS icon sizes.
    private func makeIcns(from png: String, to icns: String, context: AssemblyContext) throws(BundlerError) {
        let iconSet = context.temporaryDirectory.appendingPathComponent(Self.iconName + ".iconset")
        try FileSystem.createDirectory(iconSet)
        for size in [16, 32, 128, 256, 512] {
            for scale in [1, 2] {
                let name = "icon_\(size)x\(size)" + (scale == 2 ? "@2x" : "") + ".png"
                let pixels = String(size * scale)
                try Subprocess.run(context.toolbox.path(of: .sips), [
                    "-s",
                    "format",
                    "png",
                    "-z",
                    pixels,
                    pixels,
                    png,
                    "--out",
                    iconSet.appendingPathComponent(name),
                ])
            }
        }
        try Subprocess.run(context.toolbox.path(of: .iconutil), ["-c", "icns", iconSet, "-o", icns])
    }

    // MARK: Libraries

    /// Recursively copies build-produced dynamic libraries and frameworks referenced via `@rpath` into
    /// `Contents/Frameworks` (non-build libraries such as Swift system libraries are expected on the host system).
    private func copyLibraries(
        of binary: String,
        to frameworks: String,
        context: AssemblyContext
    ) throws(BundlerError) {
        var pending = [binary]
        var copied: Set<String> = []
        while let binary = pending.popLast() {
            let loadCommands = try Subprocess.run(context.toolbox.path(of: .otool), ["-l", binary])
            for library in Self.rpathLibraries(inLoadCommands: loadCommands) where !copied.contains(library) {
                guard let source = [
                    context.binDirectory.appendingPathComponent(library),
                    context.binDirectory.appendingPathComponents(["PackageFrameworks", library]),
                ].first(where: FileSystem.exists) else {
                    context.report(.warning("""
                    \(binary
                        .lastPathComponent ??
                        binary) links @rpath/\(library), which isn't among the build's products, and \
                    must come with the system
                    """))
                    copied.insert(library)
                    continue
                }
                try FileSystem.createDirectory(frameworks)
                let destination = frameworks.appendingPathComponent(library)
                try FileSystem.copy(source, to: destination)
                copied.insert(library)
                context.report(.progress("Copied the library \(library)"))
                pending.append(
                    library.hasSuffix(".framework")
                        ? destination.appendingPathComponent(String(library.dropLast(".framework".count)))
                        : destination
                )
            }
        }
    }

    /// Extracts `@rpath`-referenced dynamic libraries (`libX.dylib`) and frameworks (`X.framework`) from `otool -l`
    /// output, deduplicated in encounter order.
    ///
    /// - Parameter output: Raw output from `otool -l`.
    /// - Returns: Referenced library and framework names.
    static func rpathLibraries(inLoadCommands output: String) -> [String] {
        let loadingCommands: Set = ["LC_LOAD_DYLIB", "LC_LOAD_WEAK_DYLIB", "LC_REEXPORT_DYLIB", "LC_LAZY_LOAD_DYLIB"]
        var libraries: [String] = []
        var isLoading = false
        for line in output.split(separator: "\n").map({ $0.trimmingWhitespace() }) {
            if line.hasPrefix("cmd ") {
                isLoading = loadingCommands.contains(String(line.dropFirst(4)))
                continue
            }
            guard isLoading, line.hasPrefix("name @rpath/") else {
                continue
            }
            var path = line.dropFirst("name @rpath/".count)
            if let offset = path.range(of: " (offset") {
                path = path[..<offset.lowerBound]
            }
            let library = if let framework = path.range(of: ".framework") {
                String(path[..<framework.upperBound])
            }
            else {
                String(path.split(separator: "/").first ?? path)
            }
            if !libraries.contains(library) {
                libraries.append(library)
            }
        }
        return libraries
    }

    // MARK: Signature

    /// Signs bundled libraries in `Contents/Frameworks` and then signs and strictly verifies the app bundle via
    /// `codesign`, with the entitlements of `entitlements`, a property list file, if there are any.
    private func sign(
        _ bundle: String,
        with signature: MacOSAppBundleOptions.Signature,
        entitlements: String?,
        toolbox: Toolbox
    ) throws(BundlerError) {
        var arguments = ["--force", "--sign", signature.identity]
        if signature.hardenedRuntime {
            arguments += ["--options", "runtime"]
        }
        arguments.append(signature.timestamp ? "--timestamp" : "--timestamp=none")
        let codesign = toolbox.path(of: .codesign)
        // Code inside a bundle is signed before the bundle, which seals it; entitlements are the executable's only.
        let frameworks = bundle.appendingPathComponents(["Contents", "Frameworks"])
        if FileSystem.exists(frameworks) {
            for library in try FileSystem.contents(of: frameworks) {
                try Subprocess.run(codesign, arguments + [frameworks.appendingPathComponent(library)])
            }
        }
        if let entitlements {
            arguments += ["--entitlements", entitlements]
        }
        try Subprocess.run(codesign, arguments + [bundle])
        try Subprocess.run(codesign, ["--verify", "--strict", bundle])
    }

    // MARK: Notarisation

    /// JSON output emitted by `notarytool submit` and `notarytool wait` under `--output-format json`.
    private struct Submission: Decodable {
        /// Submission UUID.
        let id: String
        /// Status string (`Accepted`, `Invalid`, `Rejected`, or `In Progress`, or `nil` if omitted).
        let status: String?
    }

    /// JSON log returned by `notarytool log` listing issues reported by Apple's notary service.
    private struct NotaryLog: Decodable {
        /// Individual issue reported in the notary log.
        struct Issue: Decodable {
            /// `error` or `warning`.
            let severity: String?
            /// Path within the submitted archive.
            let path: String?
            /// Issue description.
            let message: String?
            /// Architecture slice associated with the issue, if any.
            let architecture: String?
        }

        /// Reported issues.
        let issues: [Issue]?
    }

    /// Submits the signed bundle or disk image for notarisation (`notarytool`, after zipping a bundle with `ditto`),
    /// awaits the result, and staples the ticket via `stapler` unless `Staple` is `false`.
    ///
    /// - Throws: ``BundlerError`` if submission fails, the service rejects the bundle (including log issues), or the
    /// wait deadline expires.
    func notarize(
        _ bundle: String,
        with notarization: MacOSAppBundleOptions.Notarization,
        context: AssemblyContext
    ) throws(BundlerError) {
        let notarytool = context.toolbox.path(of: .notarytool)
        let credentials = notarization.credentials.arguments(resolve: resolve)
        let name = bundle.lastPathComponent ?? bundle
        let archive: String
        if FileSystem.isDirectory(bundle) {
            archive = context.temporaryDirectory.appendingPathComponent(name.separateExtension.base + ".zip")
            try Subprocess.run(context.toolbox.path(of: .ditto), ["-c", "-k", "--keepParent", bundle, archive])
        }
        else {
            // The notary service takes a disk image as it is.
            archive = bundle
        }

        context.report(.progress("Sending \(name) to Apple's notary service"))
        let submitted = try Subprocess.run(
            notarytool,
            ["submit", archive] + credentials + ["--output-format", "json"]
        )
        guard let id = Self.submission(in: submitted)?.id else {
            throw BundlerError("notarytool submit didn't give the submission's ID:\n\(submitted.trimmingWhitespace())")
        }
        context.report(.progress("Waiting for the notary service's answer about the submission \(id)"))
        let waited = try Subprocess.complete(
            notarytool,
            ["wait", id] + credentials + ["--output-format", "json"]
                + (notarization.timeout.map { ["--timeout", $0] } ?? [])
        )
        switch Self.submission(in: waited.output)?.status {
        case "Accepted":
            context.report(.progress("Notarised \(name): the submission \(id) was accepted"))
        case "In Progress":
            throw BundlerError("""
            the notary service hadn't answered about the submission \(id) when the Timeout of Notarization ran out; \
            xcrun notarytool wait \(id) waits for it, and xcrun stapler staple staples the ticket once it's accepted
            """)
        case let status?:
            let log = try? Subprocess.run(notarytool, ["log", id] + credentials)
            throw BundlerError("""
            the notary service didn't accept \(name): the submission \(id) is \(status)\
            \(log.map(Self.issues(inLog:)) ?? "; xcrun notarytool log \(id) shows why")
            """)
        case nil:
            throw waited.succeeded
                ? BundlerError("notarytool wait didn't give the submission's status:\n\(waited.output)")
                : waited.failure
        }

        guard notarization.staples else {
            return
        }
        try Subprocess.run(context.toolbox.path(of: .stapler), ["staple", bundle])
        context.report(.progress("Stapled the notary service's ticket to \(name)"))
    }

    /// Decodes a `notarytool` JSON response, returning `nil` if malformed.
    private static func submission(in output: String) -> Submission? {
        try? JSONDecoder().decode(Submission.self, from: Data(output.utf8))
    }

    /// Formats `notarytool log` JSON issues as bulleted error lines, or returns raw output if unparseable.
    ///
    /// - Parameter log: JSON log string from `notarytool log`.
    /// - Returns: Formatted suffix appended to the notarisation error message.
    static func issues(inLog log: String) -> String {
        guard let notaryLog = try? JSONDecoder().decode(NotaryLog.self, from: Data(log.utf8)) else {
            return ":\n" + log.trimmingWhitespace()
        }
        let lines = (notaryLog.issues ?? []).map { issue in
            var line = "- "
            if let path = issue.path {
                line += path
                if let architecture = issue.architecture {
                    line += " (\(architecture))"
                }
                line += ": "
            }
            if let severity = issue.severity, severity != "error" {
                line += "\(severity): "
            }
            return line + (issue.message ?? "no message")
        }
        return lines.isEmpty ? ", with no issues in its log" : ":\n" + lines.joined(separator: "\n")
    }
}
