import Foundation
import PathWorks

// MARK: - MacOSAppBundle

/// Makes the `MacOSAppBundle` format: an application bundle, `<Name>.app`.
///
/// ```text
/// <Name>.app/Contents/
///     Info.plist, PkgInfo
///     MacOS/<executable>
///     Frameworks/<the dynamic libraries and frameworks of the build that it links>
///     Resources/<package>_<target>.bundle…, AppIcon.icns, Assets.car, Licenses/
/// ```
///
/// `Bundle.module` finds the resource bundles in `Contents/Resources`, which is `Bundle.main.resourceURL`. The
/// executable finds the libraries in `Contents/Frameworks` through a run-path search path it's linked with.
struct MacOSAppBundle: DistributableFormat {
    /// The profile.
    let profile: Profile
    /// The format's options.
    let options: MacOSAppBundleOptions
    /// The directory of the configuration file, which the profile's paths are relative to.
    let configurationDirectory: String

    /// The name of the icon in the bundle, without its extension, when it's made from `Icns` or `Icon`.
    static let iconName = "AppIcon"

    /// The tools the profile needs.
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

    /// A warning when the signing identity is named, and its name isn't a Developer ID Application certificate's, the
    /// only one that Apple's notary service accepts outside the App Store.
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

    /// Whether an identity is a certificate's SHA-1 hash, 40 hexadecimal digits, which doesn't tell its kind.
    static func isCertificateHash(_ identity: String) -> Bool {
        identity.count == 40 && identity.allSatisfy(\.isHexDigit)
    }

    /// The arguments for `swift build` that the format adds: an `--arch` for each architecture, and the run-path search
    /// path of `Contents/Frameworks`, where the libraries go.
    var buildArguments: [String] {
        options.architectures.flatMap { ["--arch", $0.rawValue] }
            + ["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"]
    }

    /// The zip archive of `ZipArchive`, made with `ditto`, or `nil`.
    var archive: Archive? {
        options.zipArchive.map(Archive.ditto)
    }

    /// The bundle's location in an output directory.
    func destination(in output: String) -> String {
        output.appendingPathComponent(profile.displayName + ".app")
    }

    /// The files the profile names, which must exist before anything is built.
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

    /// Checks that the signing identity is in the keychain, and that the notary service accepts the credentials.
    ///
    /// - Parameters:
    ///   - toolbox: The tools, with `security`, and `notarytool` with `Notarization`.
    ///   - version: The version, which this format doesn't check.
    /// - Throws: ``BundlerError`` if the identity isn't there, or the notary service refuses the credentials.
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

    /// Makes the bundle.
    ///
    /// - Parameters:
    ///   - context: The build and the package.
    ///   - destination: The bundle's location, where nothing is.
    /// - Throws: ``BundlerError`` if a file can't be copied or written, or a tool fails.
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

    /// The oldest macOS the application runs on, its `LSMinimumSystemVersion`: the profile's `MinimumSystemVersion`,
    /// else the macOS platform of the package's manifest, else that of the SwiftDuet it depends on.
    ///
    /// - Parameters:
    ///   - profile: The profile's `MinimumSystemVersion`, or `nil`.
    ///   - package: The macOS platform that the package's manifest declares, or `nil`.
    ///   - swiftDuet: Reads the macOS platform of SwiftDuet's manifest, or `nil` if the package doesn't depend on
    /// SwiftDuet or its manifest declares none; called only when the other two are `nil`.
    /// - Returns: The version, such as `13.0`.
    /// - Throws: ``BundlerError`` if none of them gives one, or SwiftDuet's manifest can't be read.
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

    /// The `Info.plist` of the bundle: the keys sd-cli bundle writes, those of the icon, and the profile's `InfoPlist`
    /// over them.
    ///
    /// - Parameters:
    ///   - profile: The profile.
    ///   - options: The format's options.
    ///   - version: The version, with its macros replaced.
    ///   - executableName: The executable's name in `Contents/MacOS`.
    ///   - minimumSystemVersion: The oldest macOS the application runs on.
    ///   - iconKeys: The keys that name the icon, such as `CFBundleIconFile`.
    /// - Returns: The property list.
    /// - Throws: ``BundlerError`` if `InfoPlist` has a value that a property list can't hold.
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

    /// A value of `InfoPlist` as a property list's.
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

    /// A property list as XML.
    private static func encode(_ plist: [String: Any]) throws(BundlerError) -> Data {
        do {
            return try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        }
        catch {
            throw BundlerError("the Info.plist can't be written: \(error.localizedDescription)")
        }
    }

    // MARK: Icon

    /// Puts the icon in `Resources`, from `AppIcon`, `Icns` or `Icon`, and returns the keys of `Info.plist` that name
    /// it; with none of them, the application has the system's generic icon.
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

    /// Makes an `.icns` file from a PNG with `sips` and `iconutil`, through an icon set of every size macOS uses.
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

    /// Copies the dynamic libraries and frameworks of the build that a binary links, and those they link in turn, to
    /// `Contents/Frameworks`.
    ///
    /// They're those the binary names through `@rpath`, from its load commands, that are among the build's products.
    /// Others, such as Swift's own libraries, come with the system.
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

    /// The libraries that the output of `otool -l` loads through `@rpath`: `libX.dylib` for a dynamic library, and
    /// `X.framework` for a framework, each once, in order.
    ///
    /// - Parameter output: The output of `otool -l` for a binary.
    /// - Returns: The libraries' names.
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

    /// Signs the libraries in `Contents/Frameworks`, then the bundle, with `codesign`, and checks the signature.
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

    /// What `notarytool submit` and `notarytool wait` write with `--output-format json`.
    private struct Submission: Decodable {
        /// The submission's ID.
        let id: String
        /// `Accepted`, `Invalid`, `Rejected` or `In Progress`; `submit` without `--wait` gives none.
        let status: String?
    }

    /// What `notarytool log` writes: the issues the notary service found, if any.
    private struct NotaryLog: Decodable {
        /// An issue.
        struct Issue: Decodable {
            /// `error` or `warning`.
            let severity: String?
            /// The file in the archive.
            let path: String?
            /// What's wrong.
            let message: String?
            /// The architecture of the binary, if it's one.
            let architecture: String?
        }

        /// The issues.
        let issues: [Issue]?
    }

    /// Zips the signed bundle with `ditto`, sends it to Apple's notary service with `notarytool`, waits for its answer,
    /// and staples the ticket to the bundle with `stapler`, unless `Staple` is `false`.
    ///
    /// - Throws: ``BundlerError`` if the bundle can't be sent, the service rejects it, with the issues of its log, or
    /// doesn't answer within `Timeout`.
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

    /// The submission that `notarytool` describes in JSON, or `nil` if its output isn't one.
    private static func submission(in output: String) -> Submission? {
        try? JSONDecoder().decode(Submission.self, from: Data(output.utf8))
    }

    /// The issues of a notary log, one per line after a colon, for the error; or the log itself if it can't be read.
    ///
    /// - Parameter log: What `notarytool log` writes, in JSON.
    /// - Returns: The text that follows the error's first sentence.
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
