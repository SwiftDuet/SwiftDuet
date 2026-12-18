import Foundation
import SwiftDuet
import Testing

struct ColorTests {
    @Test func argbAndChannels8() {
        let color = Color(argb: 0x8012_3456)
        #expect(color.argb == 0x8012_3456)

        let channels = color.channels8
        #expect(channels.alpha == 0x80)
        #expect(channels.red == 0x12)
        #expect(channels.green == 0x34)
        #expect(channels.blue == 0x56)

        let fromBytes = Color(alpha: 0x80, red: 0x12, green: 0x34, blue: 0x56)
        #expect(fromBytes == color)

        let opaque = Color(red: 0xAB, green: 0xCD, blue: 0xEF)
        #expect(opaque.argb == 0xFFAB_CDEF)
    }

    @Test func doubleChannelsAndClamping() {
        let color = Color(alpha: 0.5, red: 1.0, green: 0.0, blue: 0.5)
        let bytes = color.channels8
        #expect(bytes.alpha == 128)
        #expect(bytes.red == 255)
        #expect(bytes.green == 0)
        #expect(bytes.blue == 128)

        let doubles = Color(alpha: 255, red: 0, green: 255, blue: 128).channelsDouble
        #expect(doubles.alpha == 1.0)
        #expect(doubles.red == 0.0)
        #expect(doubles.green == 1.0)
        #expect(abs(doubles.blue - (128.0 / 255.0)) < 1e-12)

        // Every 8-bit value round-trips cleanly through channelsDouble.
        for value in UInt8.min ... UInt8.max {
            let roundTripped = Color(alpha: value, red: value, green: value, blue: value)
            let d = roundTripped.channelsDouble
            #expect(Color(alpha: d.alpha, red: d.red, green: d.green, blue: d.blue) == roundTripped)
        }

        // Out-of-range and non-normal values clamp cleanly.
        let clamped = Color(alpha: 2.5, red: -0.5, green: .nan, blue: .infinity)
        #expect(clamped.channels8 == (alpha: 255, red: 0, green: 0, blue: 0))
    }

    @Test func hexFormattingAndParsing() {
        #expect(Color(red: 0, green: 0, blue: 0).hex == "#000000FF")
        #expect(Color(red: 255, green: 255, blue: 255).hex == "#FFFFFFFF")
        #expect(Color(alpha: 0x80, red: 0x05, green: 0xCA, blue: 0xBF).hex == "#05CABF80")
        #expect(Color(alpha: 0, red: 0x05, green: 0xCA, blue: 0xBF).hex == "#05CABF00")

        #expect(Color(red: 0, green: 0, blue: 0).hexWithoutAlpha == "#000000")
        #expect(Color(red: 255, green: 255, blue: 255).hexWithoutAlpha == "#FFFFFF")
        #expect(Color(alpha: 0, red: 0x05, green: 0xCA, blue: 0xBF).hexWithoutAlpha == "#05CABF")

        #expect(Color(hex: "#5CCABF") == Color(red: 0x5C, green: 0xCA, blue: 0xBF))
        #expect(Color(hex: "5ccabf") == Color(red: 0x5C, green: 0xCA, blue: 0xBF))
        #expect(Color(hex: "#5CCABF80") == Color(alpha: 0x80, red: 0x5C, green: 0xCA, blue: 0xBF))
        #expect(Color(hex: "5ccabf00") == Color(alpha: 0x00, red: 0x5C, green: 0xCA, blue: 0xBF))
        #expect(Color(alpha: 64, hex: "#0Af") == Color(alpha: 64, red: 0x00, green: 0xAA, blue: 0xFF))
        #expect(Color(hex: "f08") == Color(red: 0xFF, green: 0x00, blue: 0x88))
        #expect(Color(hex: "#0Af8") == Color(alpha: 0x88, red: 0x00, green: 0xAA, blue: 0xFF))
        #expect(Color(alpha: 64, hex: "#5CCABF80") == Color(alpha: 64, red: 0x5C, green: 0xCA, blue: 0xBF))

        // Round-trip through hex preserves all four channels.
        let translucent = Color(alpha: 0x3A, red: 0x12, green: 0x34, blue: 0x56)
        #expect(Color(hex: translucent.hex) == translucent)

        // Invalid hex strings return nil.
        for invalid in [
            "",
            "#",
            "#12",
            "#12345",
            "#1234567",
            "#123456789",
            "#GGGGGG",
            "+12345",
            "-12345",
            " #FFFFFF",
            "#FFFFFF ",
            "ＦＦＦ",
        ] {
            #expect(Color(hex: invalid) == nil)
        }
    }

    @Test func hsbPrimaryAndSecondaryColors() {
        let cases: [(hue: Double, expected: Color)] = [
            (0.0, Color(red: 255, green: 0, blue: 0)),
            (1.0 / 6.0, Color(red: 255, green: 255, blue: 0)),
            (2.0 / 6.0, Color(red: 0, green: 255, blue: 0)),
            (3.0 / 6.0, Color(red: 0, green: 255, blue: 255)),
            (4.0 / 6.0, Color(red: 0, green: 0, blue: 255)),
            (5.0 / 6.0, Color(red: 255, green: 0, blue: 255)),
        ]

        for (hue, expected) in cases {
            let color = Color(hue: hue, saturation: 1.0, brightness: 1.0)
            #expect(color == expected)

            let hsb = color.channelsHSB
            #expect(hsb.alpha == 1.0)
            #expect(abs(hsb.hue - hue) < 1e-12)
            #expect(abs(hsb.saturation - 1.0) < 1e-12)
            #expect(abs(hsb.brightness - 1.0) < 1e-12)
        }
    }

    @Test func hsbWrappingClampingAndAchromatic() {
        // Hue wraps around 0.0 ..< 1.0.
        #expect(Color(hue: 1.0, saturation: 1.0, brightness: 1.0) == Color(red: 255, green: 0, blue: 0))
        #expect(Color(hue: 1.5, saturation: 1.0, brightness: 1.0) == Color(red: 0, green: 255, blue: 255))
        #expect(Color(hue: -1.0 / 6.0, saturation: 1.0, brightness: 1.0) == Color(red: 255, green: 0, blue: 255))
        #expect(Color(hue: .nan, saturation: 1.0, brightness: 1.0) == Color(red: 255, green: 0, blue: 0))
        #expect(Color(hue: .infinity, saturation: 1.0, brightness: 1.0) == Color(red: 255, green: 0, blue: 0))

        // Saturation and brightness clamp to 0.0 ... 1.0.
        #expect(Color(hue: 0.25, saturation: -0.5, brightness: 1.5) == Color(red: 255, green: 255, blue: 255))
        #expect(Color(hue: 0.25, saturation: 2.0, brightness: -1.0) == Color(red: 0, green: 0, blue: 0))

        // Achromatic colours produce hue 0.0.
        let black = Color(red: 0, green: 0, blue: 0).channelsHSB
        #expect(black == (alpha: 1.0, hue: 0.0, saturation: 0.0, brightness: 0.0))

        let white = Color(red: 255, green: 255, blue: 255).channelsHSB
        #expect(white == (alpha: 1.0, hue: 0.0, saturation: 0.0, brightness: 1.0))

        let grey = Color(alpha: 128, red: 128, green: 128, blue: 128).channelsHSB
        #expect(abs(grey.alpha - (128.0 / 255.0)) < 1e-12)
        #expect(grey.hue == 0.0)
        #expect(grey.saturation == 0.0)
        #expect(abs(grey.brightness - (128.0 / 255.0)) < 1e-12)

        // Arbitrary colour round-trips through HSB.
        let teal = Color(alpha: 200, red: 92, green: 202, blue: 191)
        let hsb = teal.channelsHSB
        #expect(Color(alpha: hsb.alpha, hue: hsb.hue, saturation: hsb.saturation, brightness: hsb.brightness) == teal)
    }

    @Test func codableAndDescription() throws {
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()

        let accent = Color(alpha: 0x80, red: 0x5C, green: 0xCA, blue: 0xBF)
        #expect(accent.description == "#5CCABF80")
        #expect("\(accent)" == "#5CCABF80")

        let data = try encoder.encode(accent)
        #expect(String(decoding: data, as: UTF8.self) == "\"#5CCABF80\"")
        #expect(try decoder.decode(Color.self, from: data) == accent)

        // Accepts shorter CSS hex forms when decoding.
        #expect(try decoder.decode(Color.self, from: Data("\"#0AF\"".utf8)) == Color(
            red: 0x00,
            green: 0xAA,
            blue: 0xFF
        ))
        #expect(
            try decoder.decode(Color.self, from: Data("\"#0AF8\"".utf8)) ==
                Color(alpha: 0x88, red: 0x00, green: 0xAA, blue: 0xFF)
        )
        #expect(
            try decoder.decode(Color.self, from: Data("\"5ccabf\"".utf8)) ==
                Color(red: 0x5C, green: 0xCA, blue: 0xBF)
        )

        #expect(throws: DecodingError.self) {
            _ = try decoder.decode(Color.self, from: Data("\"not-a-color\"".utf8))
        }
    }

    @Test func stringLiterals() {
        let accent: Color = "#5CCABF"
        #expect(accent == Color(red: 0x5C, green: 0xCA, blue: 0xBF))
        let background: Color? = "123456"
        #expect(background == Color(argb: 0xFF12_3456))
        let translucent: Color = "#0AF8"
        #expect(translucent == Color(argb: 0x8800_AAFF))
    }

    @Test func anInvalidStringLiteralIsBlack() {
        let errors = ProgrammingErrorRecorder()
        let color: Color = ProgrammingErrors.$recorder.withValue(errors) {
            "#12345G"
        }
        #expect(color == .black)
        #expect(errors.messages == ["\"#12345G\" isn't a hexadecimal colour, so the colour is black"])
    }

    @Test func modifyAlpha() {
        let red = Color.red
        #expect(red.modifyAlpha(0) == Color(alpha: 0, red: 255, green: 0, blue: 0))
        #expect(red.modifyAlpha(128) == Color(alpha: 128, red: 255, green: 0, blue: 0))
        #expect(red.modifyAlpha(0.5) == Color(alpha: 128, red: 255, green: 0, blue: 0))
        #expect(red.modifyAlpha(-1.0) == Color(alpha: 0, red: 255, green: 0, blue: 0))
        #expect(red.modifyAlpha(2.0) == Color(alpha: 255, red: 255, green: 0, blue: 0))
        #expect(red.modifyAlpha(.nan) == Color(alpha: 0, red: 255, green: 0, blue: 0))
    }

    @Test func modifyHSB() {
        let translucentRed = Color.red.modifyAlpha(128)

        // Hue changes preserve alpha, saturation and brightness, and wrap around 0.0 ..< 1.0.
        #expect(translucentRed.modifyHue(1.0 / 3.0) == Color(alpha: 128, red: 0, green: 255, blue: 0))
        #expect(translucentRed.modifyHue(4.0 / 3.0) == Color(alpha: 128, red: 0, green: 255, blue: 0))
        #expect(translucentRed.modifyHue(-1.0 / 3.0) == Color(alpha: 128, red: 0, green: 0, blue: 255))

        // Saturation changes preserve alpha, hue and brightness, and clamp to 0.0 ... 1.0.
        #expect(translucentRed.modifySaturation(0.0) == Color(alpha: 128, red: 255, green: 255, blue: 255))
        #expect(translucentRed.modifySaturation(0.5) == Color(alpha: 128, red: 255, green: 128, blue: 128))
        #expect(translucentRed.modifySaturation(2.0) == translucentRed)
        #expect(translucentRed.modifySaturation(-0.5) == Color(alpha: 128, red: 255, green: 255, blue: 255))

        // Brightness changes preserve alpha, hue and saturation, and clamp to 0.0 ... 1.0.
        #expect(translucentRed.modifyBrightness(0.0) == Color(alpha: 128, red: 0, green: 0, blue: 0))
        #expect(translucentRed.modifyBrightness(0.5) == Color(alpha: 128, red: 128, green: 0, blue: 0))
        #expect(translucentRed.modifyBrightness(2.0) == translucentRed)
        #expect(translucentRed.modifyBrightness(-0.5) == Color(alpha: 128, red: 0, green: 0, blue: 0))
    }

    @Test func clearAndPalette() {
        #expect(Color.clear == Color(argb: 0x0000_0000))
        #expect(Color.clear.hex == "#00000000")

        let palette: [(Color, String)] = [
            (.black, "#000000FF"),
            (.silver, "#C0C0C0FF"),
            (.gray, "#808080FF"),
            (.white, "#FFFFFFFF"),
            (.maroon, "#800000FF"),
            (.red, "#FF0000FF"),
            (.purple, "#800080FF"),
            (.fuchsia, "#FF00FFFF"),
            (.green, "#008000FF"),
            (.lime, "#00FF00FF"),
            (.olive, "#808000FF"),
            (.yellow, "#FFFF00FF"),
            (.navy, "#000080FF"),
            (.blue, "#0000FFFF"),
            (.teal, "#008080FF"),
            (.aqua, "#00FFFFFF"),
        ]
        #expect(palette.count == 16)
        for (color, expectedHex) in palette {
            #expect(color.hex == expectedHex)
        }
    }
}
