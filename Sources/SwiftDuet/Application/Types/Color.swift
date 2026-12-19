/// A colour stored as four 8-bit channels in ARGB order.
///
/// `Color` packs its alpha, red, green and blue channels into a single 32-bit unsigned integer (`0xAARRGGBB`), and
/// converts between 8-bit RGB, normalised floating-point RGB, normalised HSB and hexadecimal CSS notation.
///
/// ```swift
/// let coral = Color(red: 255, green: 127, blue: 80)
/// let translucent = Color(alpha: 128, hex: "#FF7F50")
/// let sky = Color(hue: 0.55, saturation: 0.6, brightness: 0.9)
/// let accent: Color = "#5CCABF"
/// ```
public struct Color: Sendable, Hashable, Codable, CustomStringConvertible {
    /// Fully transparent (`#00000000`).
    public static let clear = Color(argb: 0x0000_0000)

    /// Black (`#000000FF`).
    public static let black = Color(argb: 0xFF00_0000)
    /// Silver (`#C0C0C0FF`).
    public static let silver = Color(argb: 0xFFC0_C0C0)
    /// Medium grey (`#808080FF`).
    public static let gray = Color(argb: 0xFF80_8080)
    /// White (`#FFFFFFFF`).
    public static let white = Color(argb: 0xFFFF_FFFF)
    /// Maroon (`#800000FF`).
    public static let maroon = Color(argb: 0xFF80_0000)
    /// Red (`#FF0000FF`).
    public static let red = Color(argb: 0xFFFF_0000)
    /// Purple (`#800080FF`).
    public static let purple = Color(argb: 0xFF80_0080)
    /// Fuchsia (`#FF00FFFF`).
    public static let fuchsia = Color(argb: 0xFFFF_00FF)
    /// Green (`#008000FF`).
    public static let green = Color(argb: 0xFF00_8000)
    /// Lime (`#00FF00FF`).
    public static let lime = Color(argb: 0xFF00_FF00)
    /// Olive (`#808000FF`).
    public static let olive = Color(argb: 0xFF80_8000)
    /// Yellow (`#FFFF00FF`).
    public static let yellow = Color(argb: 0xFFFF_FF00)
    /// Navy (`#000080FF`).
    public static let navy = Color(argb: 0xFF00_0080)
    /// Blue (`#0000FFFF`).
    public static let blue = Color(argb: 0xFF00_00FF)
    /// Teal (`#008080FF`).
    public static let teal = Color(argb: 0xFF00_8080)
    /// Aqua (`#00FFFFFF`).
    public static let aqua = Color(argb: 0xFF00_FFFF)

    /// The packed 32-bit ARGB representation (`0xAARRGGBB`).
    ///
    /// Bits 24 to 31 hold alpha, bits 16 to 23 hold red, bits 8 to 15 hold green, and bits 0 to 7 hold blue.
    public let argb: UInt32

    /// The colour in eight-digit hexadecimal CSS notation (`#RRGGBBAA`), including the alpha channel.
    ///
    /// Digits are always upper-case and prefixed with `#`, such as `"#FF8000FF"` for opaque orange or `"#FF800080"`
    /// for translucent orange. Use ``hexWithoutAlpha`` when you want six-digit `#RRGGBB` notation without alpha.
    public var hex: String {
        let c = channels8
        return "#" + c.red.hexPair + c.green.hexPair + c.blue.hexPair + c.alpha.hexPair
    }

    /// The colour in six-digit hexadecimal CSS notation (`#RRGGBB`), omitting the alpha channel.
    ///
    /// Digits are always upper-case and prefixed with `#`, such as `"#FF8000"`.
    public var hexWithoutAlpha: String {
        let c = channels8
        return "#" + c.red.hexPair + c.green.hexPair + c.blue.hexPair
    }

    /// The alpha, red, green and blue channels as 8-bit unsigned integers in `0 ... 255`.
    public var channels8: (alpha: UInt8, red: UInt8, green: UInt8, blue: UInt8) {
        (
            alpha: UInt8((argb >> 24) & 0xFF),
            red: UInt8((argb >> 16) & 0xFF),
            green: UInt8((argb >> 8) & 0xFF),
            blue: UInt8(argb & 0xFF)
        )
    }

    /// The alpha, red, green and blue channels normalised to `0.0 ... 1.0`.
    public var channelsDouble: (alpha: Double, red: Double, green: Double, blue: Double) {
        let c = channels8
        return (alpha: c.alpha.dbl, red: c.red.dbl, green: c.green.dbl, blue: c.blue.dbl)
    }

    /// The alpha, hue, saturation and brightness channels normalised to `0.0 ... 1.0`.
    ///
    /// For achromatic colours (where red, green and blue are equal), `hue` is `0.0`. For black, both `hue` and
    /// `saturation` are `0.0`.
    public var channelsHSB: (alpha: Double, hue: Double, saturation: Double, brightness: Double) {
        let c = channelsDouble
        let maximum = max(c.red, c.green, c.blue)
        let minimum = min(c.red, c.green, c.blue)
        let delta = maximum - minimum

        let brightness = maximum
        let saturation = maximum == 0.0 ? 0.0 : delta / maximum

        let hue: Double
        if delta == 0.0 {
            hue = 0.0
        }
        else if maximum == c.red {
            var raw = (c.green - c.blue) / delta
            if raw < 0.0 {
                raw += 6.0
            }
            hue = raw / 6.0
        }
        else if maximum == c.green {
            hue = ((c.blue - c.red) / delta + 2.0) / 6.0
        }
        else {
            hue = ((c.red - c.green) / delta + 4.0) / 6.0
        }

        return (alpha: c.alpha, hue: hue, saturation: saturation, brightness: brightness)
    }

    /// The colour formatted as its eight-digit hexadecimal CSS string (``hex``).
    public var description: String {
        hex
    }

    /// Creates a colour from a packed 32-bit ARGB value (`0xAARRGGBB`).
    ///
    /// ```swift
    /// let opaqueRed = Color(argb: 0xFFFF_0000)
    /// ```
    ///
    /// - Parameter argb: The packed ARGB value, with alpha in the most significant byte and blue in the least
    ///   significant byte.
    public init(argb: UInt32) {
        self.argb = argb
    }

    /// Creates a colour from 8-bit alpha, red, green and blue channels.
    ///
    /// - Parameters:
    ///   - alpha: The opacity channel, in `0 ... 255`. Defaults to `255` (fully opaque).
    ///   - red: The red channel, in `0 ... 255`.
    ///   - green: The green channel, in `0 ... 255`.
    ///   - blue: The blue channel, in `0 ... 255`.
    public init(alpha: UInt8 = 255, red: UInt8, green: UInt8, blue: UInt8) {
        argb = alpha.uint32 << 24 | red.uint32 << 16 | green.uint32 << 8 | blue.uint32
    }

    /// Creates a colour from normalised alpha, red, green and blue channels.
    ///
    /// Values below `0.0` (or non-normal floating-point values) clamp to `0`, and values above `1.0` clamp to `255`.
    ///
    /// - Parameters:
    ///   - alpha: The opacity channel, in `0.0 ... 1.0`. Defaults to `1.0` (fully opaque).
    ///   - red: The red channel, in `0.0 ... 1.0`.
    ///   - green: The green channel, in `0.0 ... 1.0`.
    ///   - blue: The blue channel, in `0.0 ... 1.0`.
    @_disfavoredOverload
    public init(alpha: Double = 1.0, red: Double, green: Double, blue: Double) {
        self.init(alpha: alpha.uint8, red: red.uint8, green: green.uint8, blue: blue.uint8)
    }

    /// Creates a colour from normalised alpha, hue, saturation and brightness channels.
    ///
    /// `hue` wraps around `0.0 ..< 1.0` (so `1.0` is equivalent to `0.0`, and `-0.25` is equivalent to `0.75`);
    /// non-finite hues are treated as `0.0`. `alpha`, `saturation` and `brightness` are clamped to `0.0 ... 1.0`.
    ///
    /// ```swift
    /// let green = Color(hue: 1.0 / 3.0, saturation: 1.0, brightness: 1.0)
    /// ```
    ///
    /// - Parameters:
    ///   - alpha: The opacity channel, in `0.0 ... 1.0`. Defaults to `1.0` (fully opaque).
    ///   - hue: The hue angle around the colour wheel, normalised to `0.0 ... 1.0`.
    ///   - saturation: The colour purity, in `0.0 ... 1.0`.
    ///   - brightness: The colour value (luminance), in `0.0 ... 1.0`.
    public init(alpha: Double = 1.0, hue: Double, saturation: Double, brightness: Double) {
        let s = saturation.clampedUnit
        let v = brightness.clampedUnit

        let h: Double
        if hue.isFinite {
            var wrapped = hue.truncatingRemainder(dividingBy: 1.0)
            if wrapped < 0.0 {
                wrapped += 1.0
            }
            h = wrapped >= 1.0 ? 0.0 : wrapped
        }
        else {
            h = 0.0
        }

        let scaled = h * 6.0
        let sector = Int(scaled) % 6
        let fraction = scaled - Double(Int(scaled))
        let p = v * (1.0 - s)
        let q = v * (1.0 - s * fraction)
        let t = v * (1.0 - s * (1.0 - fraction))

        let (red, green, blue): (Double, Double, Double) = switch sector {
        case 0: (v, t, p)
        case 1: (q, v, p)
        case 2: (p, v, t)
        case 3: (p, q, v)
        case 4: (t, p, v)
        default: (v, p, q)
        }

        self.init(alpha: alpha, red: red, green: green, blue: blue)
    }

    /// Creates a colour from a three-, four-, six- or eight-digit hexadecimal CSS string.
    ///
    /// Accepts `#RGB`, `RGB`, `#RGBA`, `RGBA`, `#RRGGBB`, `RRGGBB`, `#RRGGBBAA` and `RRGGBBAA` in either upper or
    /// lower case. Three- and four-digit strings expand each nibble to a full byte (for example, `"#0AF8"` is
    /// equivalent to `"#00AAFF88"`). When `alpha` is provided, it overrides any alpha channel in `hex`; otherwise,
    /// strings without an alpha channel default to `255` (fully opaque). Returns `nil` for any other format.
    ///
    /// ```swift
    /// let accent = Color(hex: "#5CCABF")
    /// let translucent = Color(hex: "#5CCABF80")
    /// let halfWhite = Color(alpha: 128, hex: "FFF")
    /// ```
    ///
    /// - Parameters:
    ///   - alpha: An optional opacity channel in `0 ... 255` that overrides the alpha in `hex`. When `nil`, uses the
    ///     alpha encoded in `hex`, or `255` if `hex` has no alpha channel.
    ///   - hex: A three-, four-, six- or eight-digit hexadecimal CSS colour string, with or without a leading `#`.
    public init?(alpha: UInt8? = nil, hex: String) {
        let digits = hex.hasPrefix("#") ? hex.dropFirst() : hex[...]
        guard digits.allSatisfy({ $0.isASCII && $0.isHexDigit }) else {
            return nil
        }

        switch digits.count {
        case 3:
            guard let value = UInt16(digits, radix: 16) else {
                return nil
            }
            let red = UInt8((value >> 8) & 0xF) * 17
            let green = UInt8((value >> 4) & 0xF) * 17
            let blue = UInt8(value & 0xF) * 17
            self.init(alpha: alpha ?? 255, red: red, green: green, blue: blue)
        case 4:
            guard let value = UInt16(digits, radix: 16) else {
                return nil
            }
            let red = UInt8((value >> 12) & 0xF) * 17
            let green = UInt8((value >> 8) & 0xF) * 17
            let blue = UInt8((value >> 4) & 0xF) * 17
            let hexAlpha = UInt8(value & 0xF) * 17
            self.init(alpha: alpha ?? hexAlpha, red: red, green: green, blue: blue)
        case 6:
            guard let value = UInt32(digits, radix: 16) else {
                return nil
            }
            let red = UInt8((value >> 16) & 0xFF)
            let green = UInt8((value >> 8) & 0xFF)
            let blue = UInt8(value & 0xFF)
            self.init(alpha: alpha ?? 255, red: red, green: green, blue: blue)
        case 8:
            guard let value = UInt32(digits, radix: 16) else {
                return nil
            }
            let red = UInt8((value >> 24) & 0xFF)
            let green = UInt8((value >> 16) & 0xFF)
            let blue = UInt8((value >> 8) & 0xFF)
            let hexAlpha = UInt8(value & 0xFF)
            self.init(alpha: alpha ?? hexAlpha, red: red, green: green, blue: blue)
        default:
            return nil
        }
    }

    /// Decodes a colour from a hexadecimal CSS string in a single-value container.
    ///
    /// Accepts any format supported by ``init(alpha:hex:)``. Throws `DecodingError.dataCorruptedError` if the string
    /// is not a valid hexadecimal colour.
    ///
    /// - Parameter decoder: The decoder to read data from.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        guard let color = Color(hex: raw) else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Invalid hexadecimal colour string: \(raw)"
            )
        }
        self = color
    }

    /// Encodes the colour as its eight-digit hexadecimal CSS string (``hex``) in a single-value container.
    ///
    /// - Parameter encoder: The encoder to write data to.
    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(hex)
    }

    /// Returns a copy of this colour with its alpha channel replaced by the given 8-bit value.
    ///
    /// ```swift
    /// let translucentRed = Color.red.modifyAlpha(128)
    /// ```
    ///
    /// - Parameter alpha: The new opacity channel, in `0 ... 255`.
    /// - Returns: A colour with the same red, green and blue channels and the new alpha channel.
    public func modifyAlpha(_ alpha: UInt8) -> Color {
        Color(argb: (argb & 0x00FF_FFFF) | (alpha.uint32 << 24))
    }

    /// Returns a copy of this colour with its alpha channel replaced by the given normalised value.
    ///
    /// Values below `0.0` (or non-normal floating-point values) clamp to `0`, and values above `1.0` clamp to `255`.
    ///
    /// ```swift
    /// let halfBlue = Color.blue.modifyAlpha(0.5)
    /// ```
    ///
    /// - Parameter alpha: The new opacity channel, in `0.0 ... 1.0`.
    /// - Returns: A colour with the same red, green and blue channels and the new alpha channel.
    @_disfavoredOverload
    public func modifyAlpha(_ alpha: Double) -> Color {
        modifyAlpha(alpha.uint8)
    }

    /// Returns a copy of this colour with its hue replaced by the given normalised value.
    ///
    /// `hue` wraps around `0.0 ..< 1.0`, matching ``init(alpha:hue:saturation:brightness:)``.
    ///
    /// ```swift
    /// let green = Color.red.modifyHue(1.0 / 3.0)
    /// ```
    ///
    /// - Parameter hue: The new hue angle around the colour wheel, normalised to `0.0 ... 1.0`.
    /// - Returns: A colour with the same alpha, saturation and brightness and the new hue.
    public func modifyHue(_ hue: Double) -> Color {
        let c = channelsHSB
        return Color(alpha: c.alpha, hue: hue, saturation: c.saturation, brightness: c.brightness)
    }

    /// Returns a copy of this colour with its saturation replaced by the given normalised value.
    ///
    /// Values below `0.0` (or non-normal floating-point values) clamp to `0.0`, and values above `1.0` clamp to `1.0`.
    ///
    /// ```swift
    /// let muted = Color.red.modifySaturation(0.5)
    /// ```
    ///
    /// - Parameter saturation: The new colour purity, in `0.0 ... 1.0`.
    /// - Returns: A colour with the same alpha, hue and brightness and the new saturation.
    public func modifySaturation(_ saturation: Double) -> Color {
        let c = channelsHSB
        return Color(alpha: c.alpha, hue: c.hue, saturation: saturation, brightness: c.brightness)
    }

    /// Returns a copy of this colour with its brightness replaced by the given normalised value.
    ///
    /// Values below `0.0` (or non-normal floating-point values) clamp to `0.0`, and values above `1.0` clamp to `1.0`.
    ///
    /// ```swift
    /// let darker = Color.red.modifyBrightness(0.5)
    /// ```
    ///
    /// - Parameter brightness: The new colour value (luminance), in `0.0 ... 1.0`.
    /// - Returns: A colour with the same alpha, hue and saturation and the new brightness.
    public func modifyBrightness(_ brightness: Double) -> Color {
        let c = channelsHSB
        return Color(alpha: c.alpha, hue: c.hue, saturation: c.saturation, brightness: brightness)
    }
}

// MARK: - ExpressibleByStringLiteral

extension Color: ExpressibleByStringLiteral {
    /// Creates a colour from a hexadecimal CSS string literal.
    ///
    /// Accepts any format supported by ``init(alpha:hex:)``, so a literal can stand wherever a `Color` or a `Color?` is
    /// expected:
    ///
    /// ```swift
    /// let accent: Color = "#5CCABF"
    /// let background: Color? = "#123456"
    /// configuration: .normal.backgroundColor("#1E1E1E")
    /// ```
    ///
    /// A literal that isn't a hexadecimal colour is a programming error, after which the colour is ``black``. Use
    /// ``init(alpha:hex:)`` for strings that aren't literals, which returns `nil` instead.
    ///
    /// - Parameter value: A three-, four-, six- or eight-digit hexadecimal CSS colour string, with or without a leading
    ///   `#`.
    public init(stringLiteral value: String) {
        guard let color = Color(hex: value) else {
            programmingError("\"\(value)\" isn't a hexadecimal colour, so the colour is black")
            self = .black
            return
        }
        self = color
    }
}

private extension UInt8 {
    /// Widens the byte to `UInt32` for bit-shifting into a packed ARGB value.
    var uint32: UInt32 {
        UInt32(self)
    }

    /// Normalises the byte to `0.0 ... 1.0`, preserving exact `0.0` and `1.0` endpoints.
    var dbl: Double {
        guard self > 0 else {
            return 0
        }

        guard self < 255 else {
            return 1.0
        }

        return Double(self) / 255.0
    }

    /// Formats the byte as two upper-case hexadecimal digits.
    var hexPair: String {
        let digits = String(self, radix: 16, uppercase: true)
        return digits.count == 1 ? "0" + digits : digits
    }
}

private extension Double {
    /// Clamps a normalised channel value to `0.0 ... 1.0`, mapping non-normal values to `0.0`.
    var clampedUnit: Double {
        guard isNormal, self >= 0.0 else {
            return 0.0
        }

        return min(self, 1.0)
    }

    /// Quantises a normalised channel value in `0.0 ... 1.0` to an 8-bit unsigned integer.
    var uint8: UInt8 {
        guard isNormal, self >= 0.0 else {
            return 0
        }

        guard self <= 1.0 else {
            return 255
        }

        return UInt8((self * 255).rounded())
    }
}
