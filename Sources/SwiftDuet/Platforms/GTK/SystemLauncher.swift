import CGTK
import Foundation

// MARK: - SystemLauncher

/// Opens URLs in the user's preferred external application via `GtkUriLauncher` (supporting desktop portals when
/// available). Must be called on the GTK thread.
enum SystemLauncher {
    /// Opens `url`, optionally anchored to `window`, logging a warning if launching fails.
    static func open(_ url: URL, over window: GTKWindow?) {
        guard let launcher = gtk_uri_launcher_new(url.absoluteString) else {
            SDLogger.swiftDuet.warning("\(url) could not be opened")
            return
        }
        let box = CallbackBox<OpaquePointer?> { result in
            var error: UnsafeMutablePointer<GError>?
            if gtk_uri_launcher_launch_finish(launcher, result, &error) == 0,
               let message = takeMessage(of: error) {
                SDLogger.swiftDuet.warning("\(url) could not be opened: \(message)")
            }
            g_object_unref(UnsafeMutableRawPointer(launcher))
        }
        gtk_uri_launcher_launch(launcher, window?.window, nil, handleLaunch, box.retainedData())
    }
}

/// `GAsyncReadyCallback` for ``SystemLauncher/open(_:over:)``.
private func handleLaunch(_ source: UnsafeMutablePointer<GObject>?, _ result: OpaquePointer?, _ data: gpointer?) {
    CallbackBox<OpaquePointer?>.call(data, with: result)
}
