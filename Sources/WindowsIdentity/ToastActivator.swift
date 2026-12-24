// MARK: - ToastActivator

/// How Windows gives an application the clicks on its notifications.
///
/// SwiftDuet writes it in the registry at run time, and `sd-cli bundle` in the manifest of an MSIX package, whose
/// application can't write it: both must give the same.
public enum ToastActivator {
    /// The argument with which Windows starts the application for a click, when it isn't running.
    public static let launchOption = "-ToastActivated"

    /// The identifier, without braces, of the COM class that receives the clicks of the application's notifications.
    /// It's always the same for an `applicationID`, because Windows keeps it between runs.
    public static func classID(applicationID: String) -> String {
        // The bits that RFC 9562 sets in a UUID of version 8, whose content is the application's own.
        let high = Digest.fnv1a(applicationID, seed: 1) & 0xFFFF_FFFF_FFFF_0FFF | 0x8000
        let low = Digest.fnv1a(applicationID, seed: 2) & 0x3FFF_FFFF_FFFF_FFFF | 0x8000_0000_0000_0000
        let digits = Array(Digest.hex(high) + Digest.hex(low))
        let parts = [0 ..< 8, 8 ..< 12, 12 ..< 16, 16 ..< 20, 20 ..< 32].map { String(digits[$0]) }
        return parts.joined(separator: "-")
    }
}
