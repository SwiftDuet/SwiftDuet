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

    /// Base icon file name (without extension) written to `Resources` when built from `Icns` or `Icon`.
    static let iconName = "AppIcon"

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
        return tools
    }

    /// Warning emitted when notarisation is configured with a non-Developer ID signing identity (other than a SHA-1
    /// hash, whose certificate type cannot be inferred from the name).
    var warnings: [String] {
        guard options.notarization != nil, let identity = options.signature?.identity,
              !identity.hasPrefix("Developer ID Application"), !Self.isCertificateHash(identity) else {
            return []
        }
        return ["""
        \(profile.name).MacOSAppBundle.Notarization needs a Developer ID Application certificate, and the signing \
        identity is "\(identity)", which Apple's notary service will likely refuse
        """]
    }

    /// Returns whether `identity` looks like a 40-hex-digit SHA-1 certificate hash rather than a named identity.
    static func isCertificateHash(_ identity: String) -> Bool {
        identity.count == 40 && identity.allSatisfy(\.isHexDigit)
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
        switch options.notarization?.credentials {
        case let .keychainProfile(_, keychain?):
            files.append(("\(FormatKey.macOSAppBundle.rawValue).Notarization.Keychain", keychain))
        case let .apiKey(path, _, _):
            files.append(("\(FormatKey.macOSAppBundle.rawValue).Notarization.APIKey", path))
        default:
            break
        }
        return files
    }

    /// Verifies that the signing identity is present in the keychain and that Apple's notary service accepts configured
    /// credentials.
    ///
    /// - Parameters:
    ///   - toolbox: Resolved CLI tools (including `security`, plus `notarytool` when notarising).
    ///   - version: Application version (unused by this format's pre-build check).
    /// - Throws: ``BundlerError`` if the signing identity is missing or notary credentials are rejected.
    func checkBeforeBuilding(toolbox: Toolbox, version _: AppVersion) throws(BundlerError) {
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
        guard identities.contains("\"\(signature.identity)\"") || identities.contains(signature.identity + " ") else {
            throw BundlerError("""
            the signing identity "\(signature.identity)" isn't in the keychain; \
            security find-identity -v -p codesigning lists those that are
            """)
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

        try context.copyResourceBundles(to: resources)

        let minimumSystemVersion = try Self.minimumSystemVersion(
            profile: options.minimumSystemVersion,
            package: context.package.minimumMacOSVersion,
            swiftDuet: context.swiftDuetMinimumMacOSVersion
        )
        let iconKeys = try makeIcon(in: resources, minimumSystemVersion: minimumSystemVersion, context: context)

        if profile.includesLicences {
            try context.copyLicences(for: .macOS, to: resources.appendingPathComponent("Licenses"))
        }

        let plist = try Self.infoPlist(
            profile: profile,
            options: options,
            version: context.version,
            executableName: executableName,
            minimumSystemVersion: minimumSystemVersion,
            iconKeys: iconKeys
        )
        try FileSystem.write(Self.encode(plist), to: contents.appendingPathComponent("Info.plist"))
        try FileSystem.write(Data("APPL????".utf8), to: contents.appendingPathComponent("PkgInfo"))

        if let signature = options.signature {
            try sign(destination, with: signature, toolbox: context.toolbox)
            context
                .report(.progress("Signed \(destination.lastPathComponent ?? destination) with \(signature.identity)"))
        }
        if let notarization = options.notarization {
            try notarize(destination, with: notarization, context: context)
        }
    }

    // MARK: Info.plist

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
    private static func encode(_ plist: [String: Any]) throws(BundlerError) -> Data {
        do {
            return try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        }
        catch {
            throw BundlerError("the Info.plist can't be written: \(error.localizedDescription)")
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
    /// `codesign`.
    private func sign(
        _ bundle: String,
        with signature: MacOSAppBundleOptions.Signature,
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
        if let entitlements = signature.entitlements {
            arguments += ["--entitlements", resolve(entitlements)]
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

    /// Submits the signed bundle for notarisation (`ditto` + `notarytool`), awaits the result, and staples the ticket
    /// via `stapler` unless `Staple` is `false`.
    ///
    /// - Throws: ``BundlerError`` if submission fails, the service rejects the bundle (including log issues), or the
    /// wait deadline expires.
    private func notarize(
        _ bundle: String,
        with notarization: MacOSAppBundleOptions.Notarization,
        context: AssemblyContext
    ) throws(BundlerError) {
        let notarytool = context.toolbox.path(of: .notarytool)
        let credentials = notarization.credentials.arguments(resolve: resolve)
        let name = bundle.lastPathComponent ?? bundle
        let archive = context.temporaryDirectory.appendingPathComponent(name.separateExtension.base + ".zip")
        try Subprocess.run(context.toolbox.path(of: .ditto), ["-c", "-k", "--keepParent", bundle, archive])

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
