// MARK: - LinuxFlatpakOptions

/// Options of the Flatpak that holds a Linux folder (`LinuxElfFolder.Flatpak`).
///
/// ```yaml
/// Flatpak:
///   FileName: Example.flatpak
///   Permissions: [Network]
/// ```
public struct LinuxFlatpakOptions: Equatable, Sendable {
    /// File name of the single-file bundle inside the output directory, or `nil` to write only the manifest and the
    /// files that it installs.
    public var fileName: String?
    /// Version of GNOME's runtime, `org.gnome.Platform`, which has GTK and WebKitGTK.
    public var runtimeVersion: String
    /// The Flatpak's branch, by which an installation tells apart versions such as `stable` and `beta`.
    public var branch: String
    /// What the application may reach outside its sandbox, besides what every application with a window needs.
    public var permissions: [Permission]
    /// Arguments of `flatpak build-finish`, as they are, after those of ``permissions``.
    public var finishArguments: [String]
    /// Path to the AppStream metainfo file (relative to the configuration file), which describes the application to
    /// stores, or `nil` for none.
    public var metaInfo: String?

    /// The version of GNOME's runtime that a profile gets when it names none.
    ///
    /// GNOME supports each version for about a year: raise it when a new one comes out.
    public static let defaultRuntimeVersion = "51"

    /// Something outside the sandbox that a part of SwiftDuet, or of a page, needs.
    ///
    /// Notifications, secrets, file dialogs, printing and opening links have none, because they go through the
    /// desktop's portals, which every sandbox reaches.
    public enum Permission: String, CaseIterable, Sendable {
        /// The network, for pages of other sites, requests from Swift, and `LoopbackRedirect`.
        case network = "Network"
        /// The desktop's panel, for `StatusItem`, which no portal covers.
        case statusItems = "StatusItems"
        /// The sound server, for the audio and video of pages.
        case audio = "Audio"

        /// The argument of `flatpak build-finish` that gives it.
        var finishArgument: String {
            switch self {
            case .network: "--share=network"
            case .statusItems: "--talk-name=org.kde.StatusNotifierWatcher"
            case .audio: "--socket=pulseaudio"
            }
        }
    }

    /// The arguments of `flatpak build-finish` that every application with a window needs: Wayland, or X11 where
    /// there's no Wayland, with the shared memory that X11 uses, and the graphics card.
    static let windowArguments = ["--share=ipc", "--socket=wayland", "--socket=fallback-x11", "--device=dri"]

    /// All the arguments of `flatpak build-finish`, in order, each once.
    var allFinishArguments: [String] {
        var arguments: [String] = []
        for argument in Self.windowArguments + permissions.map(\.finishArgument) + finishArguments
            where !arguments.contains(argument) {
            arguments.append(argument)
        }
        return arguments
    }
}

// MARK: - Reading the profile

extension LinuxFlatpakOptions {
    /// The schema of `Flatpak`.
    static let schema: [SchemaField] = [
        SchemaField("FileName", .string),
        SchemaField("RuntimeVersion", .string),
        SchemaField("Branch", .string),
        SchemaField("Permissions", .choiceList(Permission.allCases.map(\.rawValue))),
        SchemaField("FinishArguments", .stringList),
        SchemaField("MetaInfo", .string),
    ]

    /// Parses a validated `LinuxElfFolder.Flatpak` mapping.
    ///
    /// - Parameters:
    ///   - values: Flatpak mapping entries.
    ///   - path: Dot-separated configuration path for diagnostics (such as `Linux.LinuxElfFolder.Flatpak`).
    /// - Throws: ``BundlerError`` if a value can't go in the manifest.
    init(_ values: ConfigMapping, path: String) throws(BundlerError) {
        fileName = try ArchiveKeys.name("FileName", of: values, path: path, platform: .linux)
        if let fileName, !fileName.lowercased().hasSuffix(".flatpak") {
            throw BundlerError("\(path).FileName is \(fileName), which must end in .flatpak")
        }
        runtimeVersion = values["RuntimeVersion"]?.text ?? Self.defaultRuntimeVersion
        branch = values["Branch"]?.text ?? "stable"
        for (key, name) in [("RuntimeVersion", runtimeVersion), ("Branch", branch)] where !Self.isBranch(name) {
            throw BundlerError("""
            \(path).\(key) is "\(name)", which isn't the name of a Flatpak branch: use ASCII letters, digits, ., - \
            and _, without a . at the start
            """)
        }
        permissions = values["Permissions"]?.texts?.compactMap(Permission.init) ?? []
        finishArguments = values["FinishArguments"]?.texts ?? []
        for argument in finishArguments where !argument.hasPrefix("--") || argument.contains(where: \.isNewline) {
            throw BundlerError("""
            \(path).FinishArguments has "\(argument)", which isn't an option of flatpak build-finish, such as \
            --filesystem=xdg-download
            """)
        }
        metaInfo = values["MetaInfo"]?.text
    }

    /// Whether `name` can name a branch, as Flatpak checks it.
    private static func isBranch(_ name: String) -> Bool {
        !name.isEmpty && !name.hasPrefix(".")
            && name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "._-".contains($0)) }
    }

    /// Throws unless `appID` can name a Flatpak.
    ///
    /// Flatpak asks for more than a name on D-Bus, which is what `Desktop.applicationID` needs: three parts at least,
    /// and `-` only in the last one.
    ///
    /// - Parameters:
    ///   - appID: The profile's `AppID`.
    ///   - key: Path of the key, for the message.
    /// - Throws: ``BundlerError`` if it can't.
    static func checkAppID(_ appID: String, key: String) throws(BundlerError) {
        let parts = appID.split(separator: ".", omittingEmptySubsequences: false)
        let isValid = parts.count >= 3 && appID.utf8.count <= 255 && parts.indices.allSatisfy { index in
            let isLast = index == parts.count - 1
            return parts[index].first.map { !$0.isNumber } == true && parts[index].allSatisfy {
                $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || ($0 == "-" && isLast))
            }
        }
        guard isValid else {
            throw BundlerError("""
            \(key) is \(appID), which can't identify a Flatpak: use at least three parts with dots between them, such \
            as org.example.App, of ASCII letters, digits and _, none starting with a digit, and with - only in the \
            last. Desktop.shared.applicationID must be the same
            """)
        }
    }
}
