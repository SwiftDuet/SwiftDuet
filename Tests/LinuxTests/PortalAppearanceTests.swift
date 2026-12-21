@testable import SwiftDuet
import CGTK
import Testing

/// The appearance that the XDG desktop portal's colour scheme gives.
struct PortalAppearanceTests {
    @Test func onlyOneIsDark() {
        #expect(Appearance(portalColorScheme: 1) == .dark)
        // No preference, light, and a value that a later portal may add.
        #expect(Appearance(portalColorScheme: 0) == .light)
        #expect(Appearance(portalColorScheme: 2) == .light)
        #expect(Appearance(portalColorScheme: 3) == .light)
    }

    @Test func theSchemeIsReadThroughItsVariants() {
        // `ReadOne` wraps it in one variant, and the older `Read` in two.
        #expect(colourScheme(of: DBusValue.uint32(1)) == 1)
        #expect(colourScheme(of: DBusValue.variant(DBusValue.uint32(1))) == 1)
        #expect(colourScheme(of: DBusValue.variant(DBusValue.variant(DBusValue.uint32(2)))) == 2)
    }

    @Test func aValueOfAnotherTypeIsNoScheme() {
        #expect(colourScheme(of: DBusValue.variant(DBusValue.string("dark"))) == nil)
    }

    /// The colour scheme in the floating `value`, which it consumes.
    private func colourScheme(of value: OpaquePointer) -> UInt32? {
        let value = g_variant_ref_sink(value)!
        defer { g_variant_unref(value) }
        return PortalAppearance.colourScheme(in: value)
    }
}
