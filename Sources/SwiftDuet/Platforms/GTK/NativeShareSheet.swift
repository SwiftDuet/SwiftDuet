import Foundation

// MARK: - NativeShareSheet

/// Linux ``ShareSheet``, which is never shown: neither GTK nor the desktop portals have a share sheet.
@MainActor
final class NativeShareSheet: PlatformShareSheet {
    /// Linux has no share sheet.
    nonisolated static let isAvailable = false

    /// Creates a share sheet that can't be shown.
    init(_: ShareSheet, owner _: Window) {
    }

    /// Ends at once as ``ShareOutcome/unavailable``.
    func run(on _: NativeWindow, completion: @escaping @MainActor (ShareOutcome) -> Void) {
        completion(.unavailable)
    }

    /// Does nothing, as there's never a sheet to dismiss.
    func cancel() {
    }
}
