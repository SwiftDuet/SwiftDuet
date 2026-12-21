@testable import SwiftDuet
import AppKit
import Testing

/// The system's appearance on macOS.
@MainActor
struct AppKitAppearanceTests {
    @Test func theAppearanceIsTheApplicationsEffectiveOne() {
        let isDark = NSApplication.shared.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        #expect(Desktop.shared.appearance == (isDark ? .dark : .light))
    }
}
