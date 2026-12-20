// MARK: - MacOSCapabilities

/// What a macOS application needs from the system, as the profile's `MacOSAppBundle.Capabilities` says it: the App
/// Sandbox, the network, files, devices and personal information.
///
/// `sd-cli bundle` turns it into the entitlements that the bundle is signed with and the usage descriptions of its
/// `Info.plist`, the text that the system shows when it asks the user for access:
///
/// ```yaml
/// Capabilities:
///   Sandbox: true
///   NetworkClient: true
///   UserSelectedFiles: ReadWrite
///   Camera: To scan the code on your ticket.     # the entitlement, and NSCameraUsageDescription
/// ```
public struct MacOSCapabilities: Equatable, Sendable {
    /// Whether the application runs in the App Sandbox, or `nil` when the profile doesn't say, which is `false` except
    /// with `Distribution: AppStore`.
    public var sandbox: Bool?
    /// The capabilities that are `true` or `false`, other than the sandbox, that the profile turns on.
    public var switches: Set<Switch>
    /// The access to folders that the profile gives.
    public var folders: [Folder: FileAccess]
    /// The protected resources the application uses, with the text that explains why to the user.
    public var usageDescriptions: [ProtectedResource: String]

    /// Creates capabilities, by default none.
    public init(
        sandbox: Bool? = nil,
        switches: Set<Switch> = [],
        folders: [Folder: FileAccess] = [:],
        usageDescriptions: [ProtectedResource: String] = [:]
    ) {
        self.sandbox = sandbox
        self.switches = switches
        self.folders = folders
        self.usageDescriptions = usageDescriptions
    }

    /// Whether the profile gives no capability, the sandbox included.
    public var isEmpty: Bool {
        sandbox == nil && switches.isEmpty && folders.isEmpty && usageDescriptions.isEmpty
    }

    // MARK: Switches

    /// A capability that is on or off, which the App Sandbox restricts.
    public enum Switch: String, CaseIterable, Sendable {
        /// Connections to servers: `com.apple.security.network.client`.
        case networkClient = "NetworkClient"
        /// Listening for connections, as `LoopbackRedirect` does: `com.apple.security.network.server`.
        case networkServer = "NetworkServer"
        /// Printing: `com.apple.security.print`.
        case printing = "Printing"
        /// USB devices: `com.apple.security.device.usb`.
        case usb = "USB"

        /// The entitlement it gives.
        var entitlement: String {
            switch self {
            case .networkClient: "com.apple.security.network.client"
            case .networkServer: "com.apple.security.network.server"
            case .printing: "com.apple.security.print"
            case .usb: "com.apple.security.device.usb"
            }
        }
    }

    // MARK: Folders

    /// A place of the user's files that the App Sandbox keeps the application out of.
    public enum Folder: String, CaseIterable, Sendable {
        /// What the user chooses in an open or save panel, such as `Desktop.shared`'s file dialogs.
        case userSelectedFiles = "UserSelectedFiles"
        /// The Downloads folder.
        case downloads = "Downloads"
        /// The Pictures folder.
        case pictures = "Pictures"
        /// The Music folder.
        case music = "Music"
        /// The Movies folder.
        case movies = "Movies"

        /// The prefix of its entitlements, to which `read-only` or `read-write` is added.
        var entitlementPrefix: String {
            switch self {
            case .userSelectedFiles: "com.apple.security.files.user-selected."
            case .downloads: "com.apple.security.files.downloads."
            case .pictures: "com.apple.security.assets.pictures."
            case .music: "com.apple.security.assets.music."
            case .movies: "com.apple.security.assets.movies."
            }
        }
    }

    /// How much of a folder the application may use.
    public enum FileAccess: String, CaseIterable, Sendable {
        /// Reading only.
        case readOnly = "ReadOnly"
        /// Reading and writing.
        case readWrite = "ReadWrite"

        /// The suffix of the entitlement.
        var entitlementSuffix: String {
            switch self {
            case .readOnly: "read-only"
            case .readWrite: "read-write"
            }
        }
    }

    // MARK: Protected resources

    /// A resource for which the system asks the user's permission, showing the application's usage description.
    public enum ProtectedResource: String, CaseIterable, Sendable {
        /// The cameras, which a page reaches with `getUserMedia`.
        case camera = "Camera"
        /// The microphones, which a page reaches with `getUserMedia`.
        case microphone = "Microphone"
        /// Location Services.
        case location = "Location"
        /// The Contacts database.
        case contacts = "Contacts"
        /// The calendars.
        case calendars = "Calendars"
        /// The Photos library.
        case photos = "Photos"
        /// Apple Events sent to other applications.
        case appleEvents = "AppleEvents"
        /// Bluetooth devices.
        case bluetooth = "Bluetooth"

        /// The entitlements it needs, in the App Sandbox or with the hardened runtime.
        ///
        /// - Parameter sandboxed: Whether the application runs in the App Sandbox.
        /// - Returns: Entitlement keys, each set to `true`.
        func entitlements(sandboxed: Bool) -> [String] {
            switch self {
            case .camera:
                ["com.apple.security.device.camera"]
            case .microphone:
                // The hardened runtime's and the sandbox's names for the same access.
                ["com.apple.security.device.audio-input"]
                    + (sandboxed ? ["com.apple.security.device.microphone"] : [])
            case .location:
                ["com.apple.security.personal-information.location"]
            case .contacts:
                ["com.apple.security.personal-information.addressbook"]
            case .calendars:
                ["com.apple.security.personal-information.calendars"]
            case .photos:
                ["com.apple.security.personal-information.photos-library"]
            case .appleEvents:
                ["com.apple.security.automation.apple-events"]
            case .bluetooth:
                // Only the sandbox restricts Bluetooth.
                sandboxed ? ["com.apple.security.device.bluetooth"] : []
            }
        }

        /// The `Info.plist` keys that hold its usage description.
        var usageDescriptionKeys: [String] {
            switch self {
            case .camera: ["NSCameraUsageDescription"]
            case .microphone: ["NSMicrophoneUsageDescription"]
            case .location: ["NSLocationUsageDescription", "NSLocationWhenInUseUsageDescription"]
            case .contacts: ["NSContactsUsageDescription"]
            case .calendars: ["NSCalendarsUsageDescription", "NSCalendarsFullAccessUsageDescription"]
            case .photos: ["NSPhotoLibraryUsageDescription"]
            case .appleEvents: ["NSAppleEventsUsageDescription"]
            case .bluetooth: ["NSBluetoothAlwaysUsageDescription"]
            }
        }
    }

    /// Each entitlement whose access the system asks the user for, with its resource, whose `Info.plist` keys hold the
    /// usage description that the system then shows; without one, macOS ends the application when it asks.
    static let resourceOfEntitlement: [String: ProtectedResource] = {
        var resources: [String: ProtectedResource] = [:]
        for resource in ProtectedResource.allCases {
            for entitlement in resource.entitlements(sandboxed: true) {
                resources[entitlement] = resource
            }
        }
        return resources
    }()

    // MARK: Output

    /// Whether the application runs in the App Sandbox with these capabilities and `distribution`.
    ///
    /// - Parameter distribution: The profile's channel.
    /// - Returns: `true` when the profile asks for the sandbox, or the channel is the App Store.
    func isSandboxed(for distribution: MacOSDistribution) -> Bool {
        sandbox ?? (distribution == .appStore)
    }

    /// The entitlements these capabilities give, each `true`.
    ///
    /// - Parameter distribution: The profile's channel.
    /// - Returns: Entitlement keys and values.
    func entitlements(for distribution: MacOSDistribution) -> [String: Any] {
        let sandboxed = isSandboxed(for: distribution)
        var entitlements: [String: Any] = [:]
        if sandboxed {
            entitlements["com.apple.security.app-sandbox"] = true
            for capability in switches {
                entitlements[capability.entitlement] = true
            }
            for (folder, access) in folders {
                entitlements[folder.entitlementPrefix + access.entitlementSuffix] = true
            }
        }
        for resource in usageDescriptions.keys {
            for entitlement in resource.entitlements(sandboxed: sandboxed) {
                entitlements[entitlement] = true
            }
        }
        return entitlements
    }

    /// The usage descriptions for `Info.plist`.
    var infoPlistKeys: [String: Any] {
        var keys: [String: Any] = [:]
        for (resource, text) in usageDescriptions {
            for key in resource.usageDescriptionKeys {
                keys[key] = text
            }
        }
        return keys
    }

    /// Warnings about capabilities that have no effect, or need more than this key gives.
    ///
    /// - Parameters:
    ///   - distribution: The profile's channel.
    ///   - path: Dot-separated path of `Capabilities` for diagnostics.
    /// - Returns: Warning messages.
    func warnings(for distribution: MacOSDistribution, path: String) -> [String] {
        var warnings: [String] = []
        let sandboxed = isSandboxed(for: distribution)
        if !sandboxed {
            let names = Switch.allCases.filter(switches.contains).map(\.rawValue)
                + Folder.allCases.filter { folders[$0] != nil }.map(\.rawValue)
            if !names.isEmpty {
                warnings.append("""
                \(path) has \(names.joined(separator: ", ")), which only the App Sandbox restricts: without \
                Sandbox: true they have no effect
                """)
            }
        }
        if sandboxed, usageDescriptions[.appleEvents] != nil {
            warnings.append("""
            \(path).AppleEvents in the App Sandbox also needs the applications it sends events to, in \
            com.apple.security.scripting-targets or com.apple.security.temporary-exception.apple-events, in the \
            file of Signature.Entitlements
            """)
        }
        return warnings
    }
}

// MARK: - Reading the profile

extension MacOSCapabilities {
    /// Reads the already validated dictionary of a profile's `MacOSAppBundle.Capabilities`.
    ///
    /// - Parameters:
    ///   - values: The dictionary.
    ///   - path: Dot-separated path of the key for diagnostics (such as `Mac.MacOSAppBundle.Capabilities`).
    /// - Throws: ``BundlerError`` if a usage description is empty.
    init(_ values: ConfigMapping, path: String) throws(BundlerError) {
        self.init()
        sandbox = values["Sandbox"]?.bool
        for capability in Switch.allCases where values[capability.rawValue]?.bool == true {
            switches.insert(capability)
        }
        for folder in Folder.allCases {
            if let access = values[folder.rawValue]?.text.flatMap(FileAccess.init) {
                folders[folder] = access
            }
        }
        for resource in ProtectedResource.allCases {
            guard let text = values[resource.rawValue]?.text else {
                continue
            }
            guard !text.trimmingWhitespace().isEmpty else {
                throw BundlerError("""
                \(path).\(resource.rawValue) needs the text that tells the user why the application uses it, which \
                the system shows when it asks for access
                """)
            }
            usageDescriptions[resource] = text
        }
    }

    /// The schema of `Capabilities`.
    static let schema: [SchemaField] =
        [SchemaField("Sandbox", .bool)]
            + Switch.allCases.map { SchemaField($0.rawValue, .bool) }
            + Folder.allCases.map { SchemaField($0.rawValue, .choice(FileAccess.allCases.map(\.rawValue))) }
            + ProtectedResource.allCases.map { SchemaField($0.rawValue, .string) }
}
