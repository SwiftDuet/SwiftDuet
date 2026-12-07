@testable import SwiftDuetBundler
import Testing

/// The package's traits a profile enables, and the options that give them to SwiftPM.
struct TraitTests {
    /// The traits of a profile `Mac` with the given lines, or the error.
    private func traits(_ lines: String) -> Result<TraitSelection, BundlerError> {
        let yaml = "Mac:\n  AppID: a\n  Name: b\n  Version: 1.0.0\n  MacOSAppBundle: {}\n" + lines
        do {
            var warnings: [String] = []
            let profile = try ProfileDocument(ConfigMapping.parsing(yaml: yaml, file: "Distribute.yaml"))
                .profile(named: "Mac", warnings: &warnings)
            return .success(profile.traits)
        }
        catch {
            return .failure(error)
        }
    }

    @Test(arguments: [
        ("", TraitSelection.defaults),
        ("  Traits: [HotReloadable]\n", .some(["HotReloadable"], includesDefaults: true)),
        ("  Traits: [A, B]\n  DefaultTraits: false\n", .some(["A", "B"], includesDefaults: false)),
        ("  DefaultTraits: false\n", .some([], includesDefaults: false)),
        ("  Traits: all\n", .all),
        ("  Traits: all\n  DefaultTraits: true\n", .all),
    ])
    func `Traits and DefaultTraits choose the traits`(lines: String, expected: TraitSelection) {
        #expect(traits(lines) == .success(expected))
    }

    @Test func `Every trait without the default ones is an error`() {
        #expect(traits("  Traits: all\n  DefaultTraits: false\n")
            ==
            .failure(
                BundlerError("Mac has Traits: all, which enables the default traits, and DefaultTraits: false")
            ))
    }

    @Test func `A word other than all is an error`() {
        #expect(traits("  Traits: every\n") == .failure(BundlerError("Mac.Traits must be a list of strings, or all")))
    }

    @Test(arguments: [
        (TraitSelection.defaults, [String]()),
        (.some(["A", "B"], includesDefaults: true), ["--traits", "defaults,A,B"]),
        (.some(["A"], includesDefaults: false), ["--traits", "A"]),
        (.some([], includesDefaults: false), ["--disable-default-traits"]),
        (.all, ["--enable-all-traits"]),
    ])
    func `The options keep the default traits unless the profile turns them off`(
        selection: TraitSelection,
        arguments: [String]
    ) {
        #expect(selection.arguments == arguments)
    }
}
