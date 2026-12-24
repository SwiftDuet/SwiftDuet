// MARK: - XML

/// Writes text in the XML files of a distributable.
enum XML {
    /// Escapes `text` for an XML element or attribute, leaving out the control characters that XML can't have.
    static func escape(_ text: String) -> String {
        var escaped = ""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "&": escaped += "&amp;"
            case "<": escaped += "&lt;"
            case ">": escaped += "&gt;"
            case "\"": escaped += "&quot;"
            case "\u{0}" ..< "\u{9}", "\u{B}" ..< "\u{D}", "\u{E}" ..< "\u{20}", "\u{FFFE}", "\u{FFFF}": break
            default: escaped.unicodeScalars.append(scalar)
            }
        }
        return escaped
    }
}
