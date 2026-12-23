import Foundation
import WindowsLayer

// MARK: - DocumentTypeRegistration

/// Registers the application's ``Desktop/documentTypes`` in `HKEY_CURRENT_USER\Software\Classes`, so that Windows
/// offers the application to open those documents, with the document's path passed as its argument.
///
/// Each type has a ProgID, with its name, its icon and the command that opens it, which each of its extensions lists in
/// `OpenWithProgids`. An extension that no application has opens with this one; any other keeps what opens it, which
/// only the user changes.
enum DocumentTypeRegistration {
    /// Registers each type to open with the running executable, writing only what differs from what's registered. Logs
    /// a warning if registration fails.
    ///
    /// - Parameters:
    ///   - types: The document types to register.
    ///   - applicationID: The application's valid identifier, from which the ProgIDs come.
    static func register(_ types: [DocumentType], applicationID: String) {
        guard !types.isEmpty, let executable = Bundle.main.executableURL?.windowsPath else {
            return
        }
        var hasChanged = false
        for type in types {
            do {
                if try register(type, applicationID: applicationID, executable: executable) {
                    hasChanged = true
                    SDLogger.swiftDuet.info("The documents of type \(type.name) can open with \(executable)")
                }
            }
            catch {
                // Part of the type may have been written.
                hasChanged = true
                SDLogger.swiftDuet.warning("The document type \(type.name) can't be registered: \(error)")
            }
        }
        if hasChanged {
            WLNotifyFileAssociationsChanged()
        }
    }

    /// Registers `type`, and returns whether anything was written.
    private static func register(
        _ type: DocumentType,
        applicationID: String,
        executable: String
    ) throws(WindowsError) -> Bool {
        guard let first = type.extensions.first else {
            return false
        }
        let progID = ProgID.make(applicationID: applicationID, fileExtension: first)
        let key = classKey(progID)
        var hasChanged = try update(key, to: type.name)
        let command = URLSchemeRegistration.command(executable: executable)
        if try update(classKey(progID + #"\shell\open\command"#), to: command) {
            hasChanged = true
        }
        // A negative number is a resource's, and a positive one the position among the executable's icons.
        if let icon = type.iconID,
           try update(classKey(progID + #"\DefaultIcon"#), to: "\(executable),-\(icon)") {
            hasChanged = true
        }
        for fileExtension in type.extensions {
            let name = "." + fileExtension
            if try update(classKey(name + #"\OpenWithProgids"#), named: progID, to: "") {
                hasChanged = true
            }
            if !hasClassValue(name, named: "") {
                try classKey(name).setValue(.string(progID), named: "")
                hasChanged = true
            }
            if let mimeType = type.mimeType, !hasClassValue(name, named: "Content Type") {
                try classKey(name).setValue(.string(mimeType), named: "Content Type")
                hasChanged = true
            }
        }
        return hasChanged
    }

    /// The user's own key of the class at `path`.
    private static func classKey(_ path: String) -> UserRegistryKey {
        UserRegistryKey(path: #"Software\Classes\"# + path)
    }

    /// Writes `text` in the value `name` of `key` unless it's already there, and returns whether it was written.
    private static func update(
        _ key: UserRegistryKey,
        named name: String = "",
        to text: String
    ) throws(WindowsError) -> Bool {
        guard try key.values()[name] != .string(text) else {
            return false
        }
        try key.setValue(.string(text), named: name)
        return true
    }

    /// Whether the class at `path` has text in its value `name`, for the user or for the whole machine.
    private static func hasClassValue(_ path: String, named name: String) -> Bool {
        path.withUTF16Text { path in
            name.withUTF16Text { name in
                WLHasClassText(path, name)
            }
        }
    }
}
