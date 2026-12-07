import CGTK
import Foundation

// MARK: - SystemLauncher

/// Opens URLs in the applications that the user chose for them, such as the browser or the mail client, through GTK's
/// `GtkUriLauncher`, which uses the desktop's portal where there is one. It's used on GTK's thread.
enum SystemLauncher {
    /// Opens a URL, over a window if there's one, logging why it couldn't be opened.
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

/// The `GAsyncReadyCallback` of ``SystemLauncher/open(_:over:)``.
private func handleLaunch(_ source: UnsafeMutablePointer<GObject>?, _ result: OpaquePointer?, _ data: gpointer?) {
    CallbackBox<OpaquePointer?>.call(data, with: result)
}
