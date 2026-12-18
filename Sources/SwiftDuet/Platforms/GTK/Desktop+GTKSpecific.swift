import CGTK
import Foundation

// MARK: - Desktop + Linux

public extension Desktop {
    /// Settings of the application's process that exist only on Linux.
    ///
    /// Guard its uses with `#if os(Linux)`.
    enum Linux {
        /// Stops the kernel from giving the application transparent huge pages, so that it takes less memory.
        ///
        /// Where the system's policy for transparent huge pages is `always`, the kernel may back memory of which the
        /// application uses only a few kilobytes with a whole huge page, usually of 2 MB. An application with a
        /// webview has many such areas, and can take tens of megabytes more than it uses. The policy is in
        /// `/sys/kernel/mm/transparent_hugepage/enabled`; where it's `never`, this method changes nothing.
        ///
        /// Call it at the application's entry point, before the first use of ``Desktop/shared``, which initialises
        /// GTK: huge pages that the application already has aren't given back.
        ///
        /// ```swift
        /// static func main() {
        ///     #if os(Linux)
        ///     Desktop.Linux.disableTransparentHugePages()
        ///     #endif
        ///     Desktop.shared.delegate = AppDelegate()
        ///     Desktop.shared.run()
        /// }
        /// ```
        ///
        /// It applies to the whole process, until it ends, and to the processes that it starts afterwards, WebKit's
        /// included. Huge pages make access to large amounts of memory faster, so measure an application whose pages
        /// or Swift code work on a lot of data before calling it.
        ///
        /// If the kernel refuses, SwiftDuet logs a warning and the application carries on with the system's policy.
        public static func disableTransparentHugePages() {
            guard CGTKDisableTransparentHugePages() != 0 else {
                return
            }
            let reason = String(cString: strerror(errno))
            SDLogger.swiftDuet.warning("Transparent huge pages could not be disabled: \(reason)")
        }
    }
}
