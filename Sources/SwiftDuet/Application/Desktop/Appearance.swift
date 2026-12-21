// MARK: - Appearance

/// The system's appearance: whether the desktop is light or dark.
///
/// Read the current one from ``Desktop/appearance``. When the user changes it while the application runs, SwiftDuet
/// tells the delegate, with ``DesktopDelegate/didChangeAppearance(to:)``, and then each attached window, with
/// ``Window/didChangeAppearance(to:)``. Pages don't need either: CSS's `prefers-color-scheme` follows the system on
/// its own.
///
/// Other appearances may come in later versions of SwiftDuet, so a `switch` over one has an `@unknown default`:
///
/// ```swift
/// switch Desktop.shared.appearance {
/// case .light:
///     statusItem.icon = .png(sunIcon)
/// case .dark:
///     statusItem.icon = .png(moonIcon)
/// @unknown default:
///     statusItem.icon = .png(sunIcon)
/// }
/// ```
///
/// Each platform says it in its own way:
///
/// - On macOS: the application's effective appearance, Aqua or Dark Aqua; the high-contrast variants are light or dark
/// as well.
/// - On Windows: the colour mode of the applications, in Settings, Personalisation, Colours, which can differ from the
/// colour of the taskbar.
/// - On Linux: the colour scheme that the desktop gives through the XDG desktop portal; light when there is no portal,
/// or when the desktop has no preference.
@nonexhaustive
public enum Appearance: Sendable, Hashable {
    /// Dark text on light backgrounds.
    case light
    /// Light text on dark backgrounds.
    case dark
}
