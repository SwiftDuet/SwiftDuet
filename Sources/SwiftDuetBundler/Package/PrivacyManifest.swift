import Foundation
import PathWorks

// MARK: - PrivacyManifest

/// An application's privacy manifest, `PrivacyInfo.xcprivacy`: whether it tracks, the data it collects, and the reasons
/// for which it uses Apple's required-reason APIs.
///
/// `sd-cli bundle` makes one from the profile's `MacOSAppBundle.PrivacyManifest`, a dictionary or a file, merged with
/// the declarations of the SwiftDuet modules that the application links, from SwiftDuet's `PrivacyManifests` directory,
/// and writes it to `Contents/Resources/PrivacyInfo.xcprivacy`:
///
/// ```yaml
/// PrivacyManifest:
///   Tracking: false
///   AccessedAPITypes:
///     FileTimestamp: [C617.1]
/// ```
public struct PrivacyManifest: Equatable, Sendable {
    /// Whether the application uses data for tracking (`NSPrivacyTracking`).
    public var tracking: Bool
    /// The internet domains the application connects to for tracking (`NSPrivacyTrackingDomains`).
    public var trackingDomains: [String]
    /// The kinds of data the application collects (`NSPrivacyCollectedDataTypes`).
    public var collectedDataTypes: [CollectedDataType]
    /// The reasons for each category of required-reason API, keyed by the category's full name, such as
    /// `NSPrivacyAccessedAPICategoryUserDefaults` (`NSPrivacyAccessedAPITypes`).
    public var accessedAPITypes: [String: [String]]

    /// A kind of data that the application collects, and why.
    public struct CollectedDataType: Equatable, Sendable {
        /// The kind of data, such as `NSPrivacyCollectedDataTypeEmailAddress`.
        public var type: String
        /// Whether the data is linked to the user's identity.
        public var linked: Bool
        /// Whether the data is used for tracking.
        public var tracking: Bool
        /// The purposes for which it's collected, such as `NSPrivacyCollectedDataTypePurposeAppFunctionality`.
        public var purposes: [String]

        /// Creates a kind of collected data.
        public init(type: String, linked: Bool, tracking: Bool, purposes: [String]) {
            self.type = type
            self.linked = linked
            self.tracking = tracking
            self.purposes = purposes
        }
    }

    /// Creates a manifest, by default an empty one, which declares nothing.
    public init(
        tracking: Bool = false,
        trackingDomains: [String] = [],
        collectedDataTypes: [CollectedDataType] = [],
        accessedAPITypes: [String: [String]] = [:]
    ) {
        self.tracking = tracking
        self.trackingDomains = trackingDomains
        self.collectedDataTypes = collectedDataTypes
        self.accessedAPITypes = accessedAPITypes
    }

    /// Whether the manifest declares nothing, so that writing it would add nothing.
    public var isEmpty: Bool {
        !tracking && trackingDomains.isEmpty && collectedDataTypes.isEmpty && accessedAPITypes.isEmpty
    }

    // MARK: Categories

    /// The categories of Apple's required-reason APIs, by the short names that profiles use, with their full names.
    public static let categories: KeyValuePairs<String, String> = [
        "FileTimestamp": "NSPrivacyAccessedAPICategoryFileTimestamp",
        "SystemBootTime": "NSPrivacyAccessedAPICategorySystemBootTime",
        "DiskSpace": "NSPrivacyAccessedAPICategoryDiskSpace",
        "ActiveKeyboards": "NSPrivacyAccessedAPICategoryActiveKeyboards",
        "UserDefaults": "NSPrivacyAccessedAPICategoryUserDefaults",
    ]

    /// Returns the full name of a category given by its short or its full name, or `nil` if it isn't one.
    ///
    /// - Parameter name: `UserDefaults` or `NSPrivacyAccessedAPICategoryUserDefaults`, for example.
    /// - Returns: The full name, such as `NSPrivacyAccessedAPICategoryUserDefaults`.
    public static func category(named name: String) -> String? {
        categories.first { $0.key == name || $0.value == name }?.value
    }

    /// Returns the short name of a category given by its full name, or the name itself if it isn't one.
    public static func shortName(ofCategory category: String) -> String {
        categories.first { $0.value == category }?.key ?? category
    }

    // MARK: Merging

    /// Returns this manifest with `other`'s declarations added: tracking if either tracks, and the union of their
    /// domains, collected data and reasons.
    ///
    /// A kind of data that both collect is linked or used for tracking if either says so, for the purposes of both.
    ///
    /// - Parameter other: The manifest to add.
    /// - Returns: The merged manifest.
    public func merging(_ other: PrivacyManifest) -> PrivacyManifest {
        var merged = self
        merged.tracking = tracking || other.tracking
        merged.trackingDomains = Self.union(trackingDomains, other.trackingDomains)
        for data in other.collectedDataTypes {
            if let index = merged.collectedDataTypes.firstIndex(where: { $0.type == data.type }) {
                merged.collectedDataTypes[index].linked = merged.collectedDataTypes[index].linked || data.linked
                merged.collectedDataTypes[index].tracking = merged.collectedDataTypes[index].tracking || data.tracking
                merged.collectedDataTypes[index].purposes = Self.union(
                    merged.collectedDataTypes[index].purposes,
                    data.purposes
                )
            }
            else {
                merged.collectedDataTypes.append(data)
            }
        }
        for (category, reasons) in other.accessedAPITypes {
            merged.accessedAPITypes[category] = Self.union(merged.accessedAPITypes[category] ?? [], reasons)
        }
        return merged
    }

    /// The elements of `first`, then those of `second` that `first` hasn't got, in order.
    private static func union(_ first: [String], _ second: [String]) -> [String] {
        first + second.filter { !first.contains($0) }
    }

    // MARK: Property list

    /// The manifest as the property list of a `PrivacyInfo.xcprivacy` file.
    ///
    /// The categories are sorted by name, so the same declarations always give the same file.
    public var propertyList: [String: Any] {
        [
            "NSPrivacyTracking": tracking,
            "NSPrivacyTrackingDomains": trackingDomains,
            "NSPrivacyCollectedDataTypes": collectedDataTypes.map { data in
                [
                    "NSPrivacyCollectedDataType": data.type,
                    "NSPrivacyCollectedDataTypeLinked": data.linked,
                    "NSPrivacyCollectedDataTypeTracking": data.tracking,
                    "NSPrivacyCollectedDataTypePurposes": data.purposes,
                ] as [String: Any]
            },
            "NSPrivacyAccessedAPITypes": accessedAPITypes.keys.sorted().map { category in
                [
                    "NSPrivacyAccessedAPIType": category,
                    "NSPrivacyAccessedAPITypeReasons": accessedAPITypes[category] ?? [],
                ] as [String: Any]
            },
        ]
    }

    /// Serialises the manifest as an XML property list.
    ///
    /// - Throws: ``BundlerError`` if the property list can't be written.
    func data() throws(BundlerError) -> Data {
        do {
            return try PropertyListSerialization.data(fromPropertyList: propertyList, format: .xml, options: 0)
        }
        catch {
            throw BundlerError("the privacy manifest can't be written: \(error.localizedDescription)")
        }
    }

    /// Reads a manifest from the property list of a `PrivacyInfo.xcprivacy` file.
    ///
    /// - Parameters:
    ///   - data: The file's contents.
    ///   - name: The file's path or name, for the messages.
    /// - Throws: ``BundlerError`` if the data isn't a property list, or a key has a value of the wrong type.
    init(propertyListData data: Data, name: String) throws(BundlerError) {
        let plist: [String: Any]
        do {
            guard let dictionary = try PropertyListSerialization.propertyList(from: data, format: nil)
                as? [String: Any] else {
                throw BundlerError("\(name) isn't a dictionary")
            }
            plist = dictionary
        }
        catch let error as BundlerError {
            throw error
        }
        catch {
            throw BundlerError("\(name) isn't a property list: \(error.localizedDescription)")
        }

        func value<T>(_ key: String, as _: T.Type, default fallback: T) throws(BundlerError) -> T {
            guard let raw = plist[key] else {
                return fallback
            }
            guard let typed = raw as? T else {
                throw BundlerError("\(name) has \(key) of the wrong type")
            }
            return typed
        }

        tracking = try value("NSPrivacyTracking", as: Bool.self, default: false)
        trackingDomains = try value("NSPrivacyTrackingDomains", as: [String].self, default: [])
        let collected = try value("NSPrivacyCollectedDataTypes", as: [[String: Any]].self, default: [])
        collectedDataTypes = []
        /// The value of `key` in `entry` of the array `array`, or `fallback` without one.
        func field<T>(
            _ key: String,
            of entry: [String: Any],
            in array: String,
            as _: T.Type,
            default fallback: T
        ) throws(BundlerError) -> T {
            guard let raw = entry[key] else {
                return fallback
            }
            guard let typed = raw as? T else {
                throw BundlerError("\(name) has \(key), in an element of \(array), of the wrong type")
            }
            return typed
        }

        for entry in collected {
            let array = "NSPrivacyCollectedDataTypes"
            guard let type = entry["NSPrivacyCollectedDataType"] as? String else {
                throw BundlerError("\(name) has an element of NSPrivacyCollectedDataTypes without its type")
            }
            try collectedDataTypes.append(CollectedDataType(
                type: type,
                linked: field("NSPrivacyCollectedDataTypeLinked", of: entry, in: array, as: Bool.self, default: false),
                tracking: field(
                    "NSPrivacyCollectedDataTypeTracking",
                    of: entry,
                    in: array,
                    as: Bool.self,
                    default: false
                ),
                purposes: field(
                    "NSPrivacyCollectedDataTypePurposes",
                    of: entry,
                    in: array,
                    as: [String].self,
                    default: []
                )
            ))
        }
        let accessed = try value("NSPrivacyAccessedAPITypes", as: [[String: Any]].self, default: [])
        accessedAPITypes = [:]
        for entry in accessed {
            guard let category = entry["NSPrivacyAccessedAPIType"] as? String else {
                throw BundlerError("\(name) has an element of NSPrivacyAccessedAPITypes without its category")
            }
            let reasons = try field(
                "NSPrivacyAccessedAPITypeReasons",
                of: entry,
                in: "NSPrivacyAccessedAPITypes",
                as: [String].self,
                default: []
            )
            accessedAPITypes[category] = Self.union(accessedAPITypes[category] ?? [], reasons)
        }
    }

    /// Reads a manifest from a `PrivacyInfo.xcprivacy` file.
    ///
    /// - Parameter path: Absolute path of the file.
    /// - Throws: ``BundlerError`` if the file can't be read or isn't a privacy manifest.
    init(contentsOf path: String) throws(BundlerError) {
        guard let data = FileManager.default.contents(atPath: path) else {
            throw BundlerError("\(path) can't be read")
        }
        try self.init(propertyListData: data, name: path)
    }
}

// MARK: - Reading the profile

extension PrivacyManifest {
    /// Reads the already validated dictionary of a profile's `MacOSAppBundle.PrivacyManifest`.
    ///
    /// - Parameters:
    ///   - values: The dictionary.
    ///   - path: Dot-separated path of the key for diagnostics (such as `Mac.MacOSAppBundle.PrivacyManifest`).
    /// - Throws: ``BundlerError`` if a category of `AccessedAPITypes` isn't one of Apple's, a category has no reasons,
    /// or an element of `CollectedDataTypes` has no `Type`.
    init(_ values: ConfigMapping, path: String) throws(BundlerError) {
        self.init()
        tracking = values["Tracking"]?.bool ?? false
        trackingDomains = values["TrackingDomains"]?.texts ?? []
        if case let .sequence(elements)? = values["CollectedDataTypes"] {
            for (index, element) in elements.enumerated() {
                let elementPath = "\(path).CollectedDataTypes[\(index)]"
                guard let mapping = element.mapping, let type = mapping["Type"]?.text, !type.isEmpty else {
                    throw BundlerError("""
                    \(elementPath) needs Type, the kind of data, such as NSPrivacyCollectedDataTypeEmailAddress
                    """)
                }
                collectedDataTypes.append(CollectedDataType(
                    type: type,
                    linked: mapping["Linked"]?.bool ?? false,
                    tracking: mapping["Tracking"]?.bool ?? false,
                    purposes: mapping["Purposes"]?.texts ?? []
                ))
            }
        }
        for entry in values["AccessedAPITypes"]?.mapping?.entries ?? [] {
            let entryPath = "\(path).AccessedAPITypes.\(entry.key)"
            guard let category = Self.category(named: entry.key) else {
                let names = Self.categories.map(\.key).joined(separator: ", ")
                throw BundlerError("\(entryPath) isn't a category of Apple's required-reason APIs: one of \(names)")
            }
            guard let reasons = entry.value.texts ?? entry.value.text.map({ [$0] }), !reasons.isEmpty,
                  reasons.allSatisfy({ !$0.trimmingWhitespace().isEmpty }) else {
                throw BundlerError("\(entryPath) needs a list of reasons, such as [CA92.1], none of them empty")
            }
            accessedAPITypes[category] = Self.union(accessedAPITypes[category] ?? [], reasons)
        }
    }
}

// MARK: - SwiftDuet's declarations

extension PrivacyManifest {
    /// The SwiftDuet modules that each of its products links, whose declarations go into the application's manifest
    /// when it depends on that product.
    static let swiftDuetModules: [String: [String]] = [
        "SwiftDuet": ["SwiftDuet"],
        "Cassette": ["Cassette", "SwiftDuet"],
        "CassettePacking": ["CassettePacking", "Cassette", "SwiftDuet"],
        "LoopbackRedirect": ["LoopbackRedirect"],
    ]

    /// Returns the SwiftDuet modules, in a stable order, that the given products of SwiftDuet link.
    ///
    /// - Parameter products: Names of the SwiftDuet products the application depends on.
    /// - Returns: Module names, each once.
    static func swiftDuetModules(linkedBy products: some Sequence<String>) -> [String] {
        Set(products.flatMap { swiftDuetModules[$0] ?? [] }).sorted()
    }

    /// The directory, in SwiftDuet's checkout, of its modules' privacy manifests.
    static let swiftDuetDirectory = "PrivacyManifests"
}

extension AssemblyContext {
    /// The SwiftDuet products that the product being bundled depends on.
    var swiftDuetProducts: [String] {
        guard let swiftDuet = package.swiftDuet else {
            return []
        }
        return package.productDependencies(of: product)
            .filter { reference in reference.package.map(swiftDuet.matches) ?? true }
            .map(\.name)
            .filter { PrivacyManifest.swiftDuetModules[$0] != nil }
            .sorted()
    }

    /// Returns the application's privacy manifest: the profile's, if it gives one, merged with those of the SwiftDuet
    /// modules that the product links.
    ///
    /// - Parameter own: The profile's manifest, or `nil`.
    /// - Returns: The merged manifest, and the names of the SwiftDuet modules whose declarations it has.
    /// - Throws: ``BundlerError`` if one of SwiftDuet's manifests can't be read.
    func privacyManifest(own: PrivacyManifest?) throws(BundlerError) -> (manifest: PrivacyManifest, modules: [String]) {
        var manifest = own ?? PrivacyManifest()
        var modules: [String] = []
        if let swiftDuet = package.swiftDuet {
            let directory = swiftDuet.path.appendingPathComponent(PrivacyManifest.swiftDuetDirectory)
            for module in PrivacyManifest.swiftDuetModules(linkedBy: swiftDuetProducts) {
                let file = directory.appendingPathComponent(module + ".xcprivacy")
                guard FileSystem.exists(file) else {
                    continue
                }
                manifest = try manifest.merging(PrivacyManifest(contentsOf: file))
                modules.append(module)
            }
        }
        return (manifest, modules)
    }
}
