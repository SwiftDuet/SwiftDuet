import Foundation

// MARK: - Toast

/// What Windows needs for a toast notification, shared across platforms so that unit tests run everywhere.
enum Toast {
    /// The group that all SwiftDuet's toasts are in, which removing one by its tag asks for.
    static let group = "SwiftDuet"

    /// The argument with which Windows starts the application for a click. ``LaunchArguments`` leaves out options, and
    /// so also the `-Embedding` that COM adds.
    static let launchOption = "-ToastActivated"

    /// The tag of the notification with `id`, by which Windows replaces and removes it. It's a digest, since early
    /// versions of Windows 10 refuse a tag with more than 16 characters.
    static func tag(for id: String) -> String {
        hex(digest(of: id, seed: 0), digits: 16)
    }

    /// The identifier, in braces, of the COM class that receives the clicks of the application's notifications. It's
    /// always the same for an `applicationID`, because Windows keeps it in the registry between runs.
    static func activatorID(applicationID: String) -> String {
        // The bits that RFC 9562 sets in a UUID of version 8, whose content is the application's own.
        let high = digest(of: applicationID, seed: 1) & 0xFFFF_FFFF_FFFF_0FFF | 0x8000
        let low = digest(of: applicationID, seed: 2) & 0x3FFF_FFFF_FFFF_FFFF | 0x8000_0000_0000_0000
        let digits = Array(hex(high, digits: 16) + hex(low, digits: 16))
        let parts = [0 ..< 8, 8 ..< 12, 12 ..< 16, 16 ..< 20, 20 ..< 32].map { String(digits[$0]) }
        return "{\(parts.joined(separator: "-"))}"
    }

    /// The 64-bit FNV-1a digest of `seed` followed by the UTF-8 bytes of `text`.
    private static func digest(of text: String, seed: UInt8) -> UInt64 {
        ([seed] + Array(text.utf8)).reduce(0xCBF2_9CE4_8422_2325) { ($0 ^ UInt64($1)) &* 0x100_0000_01B3 }
    }

    /// `number` in hexadecimal, with zeros up to `digits`.
    private static func hex(_ number: UInt64, digits: Int) -> String {
        let text = String(number, radix: 16, uppercase: true)
        return String(repeating: "0", count: digits - text.count) + text
    }

    // MARK: XML

    /// The XML of the toast that shows `notification`.
    static func xml(for notification: UserNotification) -> String {
        var xml = "<toast launch=\"\(escape(argument(for: notification, action: nil)))\""
        if notification.win32.staysOnScreen {
            xml += " scenario=\"reminder\""
        }
        xml += "><visual><binding template=\"ToastGeneric\"><text>\(escape(notification.title))</text>"
        if !notification.body.isEmpty {
            xml += "<text>\(escape(notification.body))</text>"
        }
        if let image = notification.win32.image {
            xml += "<image src=\"\(escape(image.absoluteString))\"/>"
        }
        xml += "</binding></visual>"
        if !notification.actions.isEmpty {
            let actions = notification.actions.map { action in
                "<action content=\"\(escape(action.title))\" "
                    + "arguments=\"\(escape(argument(for: notification, action: action.id)))\"/>"
            }
            xml += "<actions>\(actions.joined())</actions>"
        }
        if !notification.win32.playsSound {
            xml += "<audio silent=\"true\"/>"
        }
        return xml + "</toast>"
    }

    /// Escapes `text` for an XML attribute or element, leaving out the characters that XML 1.0 can't have.
    private static func escape(_ text: String) -> String {
        var escaped = ""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "&": escaped += "&amp;"
            case "<": escaped += "&lt;"
            case ">": escaped += "&gt;"
            case "\"": escaped += "&quot;"
            // As references, because an attribute's value would have spaces in their place.
            case "\n", "\r", "\t": escaped += "&#\(scalar.value);"
            case "\u{0}" ..< "\u{20}", "\u{FFFE}", "\u{FFFF}": break
            default: escaped.unicodeScalars.append(scalar)
            }
        }
        return escaped
    }

    // MARK: Arguments

    /// The JSON that a click brings back.
    private struct Argument: Codable {
        /// The notification's identifier.
        let id: String
        /// The button's identifier, or `nil` for the notification itself.
        let action: String?
        /// The notification's own data.
        let userInfo: [String: String]
    }

    /// The argument that a click on `notification`, or on its button `action`, gives to the application.
    private static func argument(for notification: UserNotification, action: String?) -> String {
        let argument = Argument(id: notification.id, action: action, userInfo: notification.userInfo)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let data = (try? encoder.encode(argument)) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }

    /// The response in the `argument` of a click, or `nil` if SwiftDuet didn't write it.
    static func response(from argument: String) -> UserNotificationResponse? {
        guard let argument = try? JSONDecoder().decode(Argument.self, from: Data(argument.utf8)) else {
            return nil
        }
        return UserNotificationResponse(
            notificationID: argument.id,
            action: argument.action.map { .button($0) } ?? .open,
            userInfo: argument.userInfo
        )
    }
}
