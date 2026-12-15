import CGTK

// MARK: - GTKOverlay

/// A native view above the page on Linux: a widget of GTK's, the host, which the application fills.
///
/// SwiftDuet makes the host, a vertical `GtkBox` whose children share its height, places it above the page and keeps it
/// there, and the application puts in it what it wants: a widget of GTK's, such as a `GtkCalendar` or a `GtkVideo`, or
/// one that a library draws in. A `GtkVideo` plays through GTK's backend of GStreamer, which older distributions
/// package apart, such as Debian 12 in `libgtk-4-media-gstreamer`, and plays the formats of the GStreamer plugins that
/// are installed.
///
/// SwiftDuet's own module of GTK is internal, so the application calls GTK through a system library target of its
/// own, which it names otherwise, such as `AppGTK`, and turns the host, an `OpaquePointer`, into a pointer of that
/// module's types:
///
/// ```swift
/// // Package.swift
/// .systemLibrary(name: "AppGTK", path: "Sources/AppGTK", pkgConfig: "gtk4"),
/// ```
///
/// ```c
/// // Sources/AppGTK/module.modulemap
/// module AppGTK [system] {
///     header "AppGTK.h"   // #include <gtk/gtk.h>
///     export *
/// }
/// ```
///
/// ```swift
/// #if os(Linux)
/// import AppGTK
/// #endif
///
/// @Exposed final class AgendaWindow: Window {
///     #if os(Linux)
///     private let calendar = GTKOverlay { host in
///         gtk_box_append(UnsafeMutablePointer(host), gtk_calendar_new())
///     }
///     #endif
///
///     override func didAttach() {
///         #if os(Linux)
///         addOverlay(calendar)
///         #endif
///     }
///
///     @Invocable func placeCalendar(x: Double, y: Double, width: Double, height: Double) {
///         #if os(Linux)
///         calendar.setFrame(x: x, y: y, width: width, height: height)
///         #endif
///     }
/// }
/// ```
///
/// ## GTK's thread
///
/// GTK is used from a single thread, and SwiftDuet's is a thread of its own, not the main one. So the application
/// fills a host instead of giving SwiftDuet a widget of its own: create the widgets that go in the host in `fill`, and
/// change them in a closure given to ``perform(_:)``, which both run there. Connect the widgets' signals in `fill`
/// too: their handlers run on GTK's thread.
///
/// Those closures and handlers run on GTK's thread, while the main actor may be waiting for it, so they mustn't wait
/// for the main actor: start a `Task` to tell the window something.
///
/// ## The life of the host
///
/// The host is created when the overlay is first added to a window, with ``Window/addOverlay(_:)``, and released, with
/// the widgets in it, some time after the overlay is released. Meanwhile it goes on existing, even if the overlay is
/// removed or its window closes, so an overlay added again, to the same window or another, has what it had. What
/// plays goes on playing too: pause it in ``Window/didClose()``.
///
/// The host draws nothing itself: where its widgets draw nothing, the page shows through.
@MainActor
public final class GTKOverlay {
    /// The host and its state, on GTK's thread.
    nonisolated let host: GTKOverlayHost
    /// The native window that shows the overlay, or `nil`.
    private weak var native: NativeWindow?

    /// Whether the overlay isn't seen, although a window has it; `false` by default.
    ///
    /// The clicks in its place then reach the page. If the overlay had the keyboard, the page has it.
    public var isHidden = false {
        didSet {
            if isHidden != oldValue {
                let host = host
                let isHidden = isHidden
                GTKThread.post {
                    host.setHidden(isHidden)
                }
            }
        }
    }

    /// Creates an overlay, which has no host until it's first added to a window.
    ///
    /// - Parameter fill: A closure that puts what the overlay shows in its host, a vertical `GtkBox`. It's called once,
    ///   on GTK's thread, with the host, before the host is seen, when the overlay is first added to a window. It
    ///   mustn't wait for the main actor.
    public init(fill: @escaping @Sendable (OpaquePointer) -> Void) {
        host = GTKOverlayHost(fill: fill)
    }

    isolated deinit {
        let host = host
        GTKThread.post {
            host.destroy()
        }
    }

    /// Runs a closure with the host, on GTK's thread, after what was asked of GTK before: the way to change what is in
    /// the host from the window's code.
    ///
    /// ```swift
    /// video.perform { host in
    ///     let player = gtk_widget_get_first_child(UnsafeMutablePointer(host))
    ///     gtk_video_set_filename(OpaquePointer(player), path)
    /// }
    /// ```
    ///
    /// The host exists from when the overlay is first added to a window: before then, the closure isn't called.
    ///
    /// - Parameter work: What to do with the host, a vertical `GtkBox`. It mustn't wait for the main actor.
    public func perform(_ work: @escaping @Sendable (OpaquePointer) -> Void) {
        let host = host
        GTKThread.post {
            if let widget = host.widget {
                work(OpaquePointer(widget))
            }
        }
    }

    /// Moves and resizes the overlay to a rectangle of the content area, such as the one that the page's
    /// `getBoundingClientRect()` returns for the element that leaves room for it.
    ///
    /// The rectangle is empty until it's set, so the overlay isn't seen. The overlay keeps it if it's removed and added
    /// again. GTK never makes a widget smaller than what it needs, so the overlay is as large as its widgets need, if
    /// the rectangle is smaller.
    ///
    /// - Parameters:
    ///   - x: The left edge, in points from the left edge of the content area.
    ///   - y: The top edge, in points from the top edge of the content area.
    ///   - width: The width, in points.
    ///   - height: The height, in points.
    public func setFrame(x: Double, y: Double, width: Double, height: Double) {
        let host = host
        let frame = Rect(origin: Point(x: x, y: y), size: Size(width: width, height: height))
        GTKThread.post {
            host.setFrame(frame)
        }
    }

    /// Shows the overlay in a native window, above its page and its other overlays, after taking it away from the one
    /// that had it.
    func add(to native: NativeWindow) {
        if self.native !== native {
            self.native?.forgetOverlay(self)
        }
        self.native = native
        let host = host
        let window = native.window
        GTKThread.post {
            window.addOverlay(host)
        }
    }

    /// Takes the overlay away from the native window that has it.
    func remove() {
        native = nil
        let host = host
        GTKThread.post {
            host.window?.removeOverlay(host)
        }
    }
}

// MARK: - GTKOverlayHost

/// An overlay's host and its state, on GTK's thread, where it's used only.
final class GTKOverlayHost: @unchecked Sendable {
    /// Fills the host, until it's done.
    private var fill: (@Sendable (OpaquePointer) -> Void)?
    /// The host, a vertical `GtkBox` to which the object keeps a reference, or `nil` before the overlay is first added
    /// to a window and after it's released.
    private(set) var widget: UnsafeMutablePointer<GtkWidget>?
    /// The host's rectangle, from the top-left corner of the content area.
    private(set) var frame = Rect(origin: Point(x: 0, y: 0), size: Size(width: 0, height: 0))
    /// Whether the overlay isn't seen.
    private(set) var isHidden = false
    /// The window that shows the host, or `nil`.
    weak var window: GTKWindow?

    /// Creates the state of an overlay without a host.
    init(fill: @escaping @Sendable (OpaquePointer) -> Void) {
        self.fill = fill
    }

    /// The host, which is made and filled the first time it's asked for, or `nil` if the overlay was released.
    func makeWidget() -> UnsafeMutablePointer<GtkWidget>? {
        if let widget {
            return widget
        }
        guard let fill, let box = gtk_box_new(GTK_ORIENTATION_VERTICAL, 0) else {
            return nil
        }
        g_object_ref_sink(box)
        gtk_box_set_homogeneous(gObject(box), 1)
        widget = box
        self.fill = nil
        updateVisibility()
        fill(OpaquePointer(box))
        return box
    }

    /// Whether the host is seen: it isn't hidden, and its rectangle isn't empty.
    var isVisible: Bool {
        !isHidden && frame.size.width > 0 && frame.size.height > 0
    }

    /// Gives the host another rectangle.
    func setFrame(_ frame: Rect) {
        self.frame = frame
        window?.overlayDidChange(self)
    }

    /// Hides or shows the host.
    func setHidden(_ isHidden: Bool) {
        self.isHidden = isHidden
        window?.overlayDidChange(self)
    }

    /// Makes GTK's visibility of the host what ``isVisible`` says.
    func updateVisibility() {
        if let widget {
            gtk_widget_set_visible(widget, isVisible ? 1 : 0)
        }
    }

    /// Takes the host away from its window and releases it, with the widgets in it, when the overlay is released.
    func destroy() {
        window?.removeOverlay(self)
        fill = nil
        if let widget {
            self.widget = nil
            g_object_unref(widget)
        }
    }
}
