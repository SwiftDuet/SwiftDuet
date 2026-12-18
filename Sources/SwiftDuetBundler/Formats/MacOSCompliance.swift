import Foundation
import PathWorks

// MARK: - MacOSCompliance

/// The checks of Apple's rules that `sd-cli bundle` runs on an assembled `.app` bundle before signing it, unless
/// `--apple-compliance-check false` turns them off.
///
/// - The required-reason APIs that the executable and its libraries call, found in their imported symbols (`nm -u`) and
/// Objective-C selectors (`otool`), must be declared in the privacy manifest.
/// - Each entitlement for which the system asks the user's permission needs its usage description in `Info.plist`;
/// without it, macOS ends the application when it asks.
/// - The property lists written into the bundle must be valid (`plutil -lint`).
///
/// Each check is a function of the tools' output, so it can be tested without a build.
enum MacOSCompliance {
    /// Something a check found.
    struct Finding: Equatable {
        /// Whether it stops `sd-cli bundle`.
        let isError: Bool
        /// What was found, and what to do.
        let message: String
    }

    // MARK: Required-reason APIs

    /// Imported symbols of Apple's required-reason APIs, with the categories that declare them.
    ///
    /// `getattrlist` and its relatives are in two categories, of which either one declares them.
    static let requiredReasonSymbols: [String: [String]] = {
        var symbols: [String: [String]] = [:]
        func add(_ category: String, _ names: [String]) {
            for name in names {
                symbols[name, default: []].append("NSPrivacyAccessedAPICategory" + category)
            }
        }
        let attributes = ["_getattrlist", "_fgetattrlist", "_getattrlistat"]
        add("FileTimestamp", attributes + [
            "_getattrlistbulk",
            "_stat",
            "_stat$INODE64",
            "_fstat",
            "_fstat$INODE64",
            "_lstat",
            "_lstat$INODE64",
            "_fstatat",
            "_fstatat$INODE64",
            "_NSFileCreationDate",
            "_NSFileModificationDate",
            "_NSURLContentModificationDateKey",
            "_NSURLCreationDateKey",
        ])
        add("SystemBootTime", ["_mach_absolute_time"])
        add("DiskSpace", attributes + [
            "_statfs",
            "_statfs$INODE64",
            "_fstatfs",
            "_fstatfs$INODE64",
            "_statvfs",
            "_fstatvfs",
            "_NSURLVolumeAvailableCapacityKey",
            "_NSURLVolumeAvailableCapacityForImportantUsageKey",
            "_NSURLVolumeAvailableCapacityForOpportunisticUsageKey",
            "_NSURLVolumeTotalCapacityKey",
            "_NSFileSystemFreeSize",
            "_NSFileSystemSize",
        ])
        add("UserDefaults", ["_OBJC_CLASS_$_NSUserDefaults"])
        return symbols
    }()

    /// Objective-C selectors of Apple's required-reason APIs, with their category.
    static let requiredReasonSelectors: [String: String] = [
        "systemUptime": "NSPrivacyAccessedAPICategorySystemBootTime",
        "activeInputModes": "NSPrivacyAccessedAPICategoryActiveKeyboards",
        "fileModificationDate": "NSPrivacyAccessedAPICategoryFileTimestamp",
    ]

    /// Returns the symbols that `nm -u -j` lists as imported, across every architecture.
    ///
    /// - Parameter output: The output of `nm -u -j` on one binary.
    /// - Returns: The symbols.
    static func importedSymbols(inNMOutput output: String) -> Set<String> {
        Set(output.split(separator: "\n").map { $0.trimmingWhitespace() }.filter { line in
            !line.isEmpty && !line.hasSuffix(":")
        })
    }

    /// Returns the selectors in the `__objc_methname` section that `otool -arch all -v -s __TEXT __objc_methname`
    /// prints, across every architecture.
    ///
    /// - Parameter output: The output of `otool` on one binary, whose lines are an address and a selector.
    /// - Returns: The selectors.
    static func selectors(inOtoolOutput output: String) -> Set<String> {
        var selectors: Set<String> = []
        for line in output.split(separator: "\n") {
            let words = line.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
            guard words.count == 2, words[0].allSatisfy(\.isHexDigit) else {
                continue
            }
            selectors.insert(words[1].trimmingWhitespace())
        }
        return selectors
    }

    /// Returns the required-reason APIs among `symbols` and `selectors` that `manifest` doesn't declare, by category.
    ///
    /// - Parameters:
    ///   - symbols: Imported symbols of the bundle's binaries.
    ///   - selectors: Objective-C selectors of the bundle's binaries.
    ///   - manifest: The privacy manifest the bundle has.
    /// - Returns: For each undeclared category, the APIs that use it, sorted.
    static func undeclaredRequiredReasonAPIs(
        symbols: Set<String>,
        selectors: Set<String>,
        manifest: PrivacyManifest
    ) -> [(category: String, apis: [String])] {
        let declared = Set(manifest.accessedAPITypes.filter { !$0.value.isEmpty }.keys)
        var undeclared: [String: Set<String>] = [:]
        for symbol in symbols {
            guard let categories = requiredReasonSymbols[symbol], declared.isDisjoint(with: categories) else {
                continue
            }
            for category in categories {
                undeclared[category, default: []].insert(Self.displayName(ofSymbol: symbol))
            }
        }
        for selector in selectors {
            guard let category = requiredReasonSelectors[selector], !declared.contains(category) else {
                continue
            }
            undeclared[category, default: []].insert(selector)
        }
        return undeclared.keys.sorted().map { ($0, undeclared[$0, default: []].sorted()) }
    }

    /// The name of an API as people know it: `stat` for `_stat$INODE64`, `NSUserDefaults` for its class's symbol.
    private static func displayName(ofSymbol symbol: String) -> String {
        var name = symbol
        if name.hasPrefix("_OBJC_CLASS_$_") {
            name.removeFirst("_OBJC_CLASS_$_".count)
        }
        else if name.hasPrefix("_") {
            name.removeFirst()
        }
        if let suffix = name.range(of: "$INODE64") {
            name.removeSubrange(suffix)
        }
        return name
    }

    /// Findings for the undeclared required-reason APIs: warnings, because Apple requires the reasons of apps for iOS,
    /// iPadOS, tvOS, visionOS and watchOS, and not yet of those for macOS.
    ///
    /// - Parameter undeclared: What ``undeclaredRequiredReasonAPIs(symbols:selectors:manifest:)`` returns.
    /// - Returns: One finding for each category.
    static func requiredReasonFindings(_ undeclared: [(category: String, apis: [String])]) -> [Finding] {
        undeclared.map { category, apis in
            let name = PrivacyManifest.shortName(ofCategory: category)
            return Finding(isError: false, message: """
            the bundle calls \(apis.joined(separator: ", ")), of the required-reason APIs of \(name), which its \
            privacy manifest doesn't declare: add the reason to PrivacyManifest.AccessedAPITypes.\(name), such as \
            \(name): [\(exampleReason[name] ?? "…")], choosing it from Apple's list
            """)
        }
    }

    /// A common reason for each category, as an example in the messages.
    private static let exampleReason = [
        "FileTimestamp": "C617.1",
        "SystemBootTime": "35F9.1",
        "DiskSpace": "E174.1",
        "ActiveKeyboards": "54BD.1",
        "UserDefaults": "CA92.1",
    ]

    // MARK: Usage descriptions

    /// Returns findings for the entitlements in `entitlements` whose access the system asks the user for, and whose
    /// usage description `infoPlist` hasn't got.
    ///
    /// - Parameters:
    ///   - entitlements: The entitlements the bundle is signed with.
    ///   - infoPlist: The bundle's `Info.plist`.
    ///   - distribution: The profile's channel: an error unless it's `Internal`.
    /// - Returns: One finding for each missing description.
    static func usageDescriptionFindings(
        entitlements: [String: Any],
        infoPlist: [String: Any],
        distribution: MacOSDistribution
    ) -> [Finding] {
        entitlements.keys.sorted().compactMap { entitlement in
            guard entitlements[entitlement] as? Bool == true,
                  let resource = MacOSCapabilities.resourceOfEntitlement[entitlement] else {
                return nil
            }
            // Any of the resource's keys will do, such as NSCalendarsFullAccessUsageDescription alone on macOS 14.
            let keys = resource.usageDescriptionKeys
            let described = keys.contains { key in
                (infoPlist[key] as? String).map { !$0.trimmingWhitespace().isEmpty } ?? false
            }
            guard !described else {
                return nil
            }
            return Finding(isError: distribution != .internal, message: """
            the bundle has the entitlement \(entitlement) without \(keys.joined(separator: " or ")) in its \
            Info.plist, so macOS ends the application when it asks for access: give its text in \
            Capabilities.\(resource.rawValue), or in InfoPlist.\(keys[0])
            """)
        }
    }

    // MARK: Running

    /// Runs every check on `bundle`, reports the warnings, and throws the errors.
    ///
    /// - Parameters:
    ///   - bundle: The assembled, unsigned `.app` bundle.
    ///   - binaries: Its executable and libraries.
    ///   - manifest: The privacy manifest written into it.
    ///   - entitlements: The entitlements it will be signed with.
    ///   - infoPlist: Its `Info.plist`.
    ///   - plists: The property list files written into it or for it.
    ///   - distribution: The profile's channel: with `Internal`, every finding is a warning.
    ///   - context: The assembly's tools and report callback.
    /// - Throws: ``BundlerError`` listing the errors, if there are any.
    static func check(
        _ bundle: String,
        binaries: [String],
        manifest: PrivacyManifest,
        entitlements: [String: Any],
        infoPlist: [String: Any],
        plists: [String],
        distribution: MacOSDistribution,
        context: AssemblyContext
    ) throws(BundlerError) {
        var symbols: Set<String> = []
        var selectors: Set<String> = []
        for binary in binaries {
            try symbols.formUnion(importedSymbols(inNMOutput: Subprocess.run(
                context.toolbox.path(of: .nm),
                ["-u", "-j", binary]
            )))
            let methods = try Subprocess.complete(
                context.toolbox.path(of: .otool),
                // Every architecture's slice, as nm lists them; otool reads only the host's without -arch all.
                ["-arch", "all", "-v", "-s", "__TEXT", "__objc_methname", binary]
            )
            if methods.succeeded {
                selectors.formUnion(Self.selectors(inOtoolOutput: methods.output))
            }
        }
        var findings = requiredReasonFindings(
            undeclaredRequiredReasonAPIs(symbols: symbols, selectors: selectors, manifest: manifest)
        )
        findings += usageDescriptionFindings(
            entitlements: entitlements,
            infoPlist: infoPlist,
            distribution: distribution
        )
        if !plists.isEmpty {
            let lint = try Subprocess.complete(context.toolbox.path(of: .plutil), ["-lint"] + plists)
            if !lint.succeeded {
                findings.append(Finding(isError: distribution != .internal, message: """
                plutil finds property lists of the bundle that aren't valid:
                \((lint.output + lint.errors).trimmingWhitespace())
                """))
            }
        }

        for finding in findings where !finding.isError {
            context.report(.warning(finding.message))
        }
        let errors = findings.filter(\.isError).map(\.message)
        guard errors.isEmpty else {
            throw BundlerError("""
            the bundle doesn't follow Apple's rules for Distribution: \(distribution.rawValue):
            \(errors.map { "- " + $0 }.joined(separator: "\n"))
            --apple-compliance-check false skips these checks
            """)
        }
        let name = bundle.lastPathComponent ?? bundle
        context.report(.progress(
            "Checked \(name) against Apple's rules: \(findings.isEmpty ? "nothing to report" : "see the warnings")"
        ))
    }
}
