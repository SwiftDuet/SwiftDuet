import CGTK

// MARK: - GTKOverlay

/// A native GTK view layered above the web page on Linux, consisting of a host widget that the application populates.
///
/// SwiftDuet creates the host—a vertical `GtkBox` whose children share its height equally—positions it above the page,
/// and keeps its bounds synchronised. Your application adds whatever GTK widgets it needs, such as a `GtkCalendar`, a
/// `GtkVideo`, or a custom drawing widget. `GtkVideo` relies on GTK's GStreamer media backend (packaged separately on
/// older distributions such as `libgtk-4-media-gstreamer` on Debian 12) and supports formats covered by the installed
/// GStreamer plugins.
///
/// Because SwiftDuet's internal GTK module is not exposed publicly, the application must define its own system library
/// target (for example, `AppGTK`) and cast the host `OpaquePointer` to that module's widget pointer types:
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
/// ## Threading
///
/// GTK must be used from a single thread, and SwiftDuet runs it on a dedicated GTK thread rather than the main thread.
/// Create child widgets and connect their signals inside the `fill` closure, and mutate them later via ``perform(_:)``;
/// both run on the GTK thread.
///
/// Because the main actor may synchronously wait on the GTK thread, closures passed to `fill` or ``perform(_:)`` and
/// GTK signal handlers must never block waiting on the main actor. Start an asynchronous `Task` instead whenever you
/// need to communicate back to the window.
///
/// ## Host Lifecycle
///
/// The host widget is created lazily when the overlay is first added to a window via ``Window/addOverlay(_:)``, and is
/// destroyed along with its child widgets after the overlay is deallocated. Meanwhile, removing the overlay or closing
/// its window preserves the host and its contents, so re-adding the overlay (to the same or another window) restores
/// its state. Any active playback continues across removal as well; pause it in ``Window/didClose()`` if needed.
///
/// The host renders no background of its own, allowing the web page to show through wherever child widgets do not
/// paint.
@MainActor
public final class GTKOverlay {
    /// The host widget and its state, managed exclusively on the GTK thread.
    nonisolated let host: GTKOverlayHost
    /// The native window currently hosting this overlay, if any.
    private weak var native: NativeWindow?

    /// Whether the overlay is hidden while still attached to a window; defaults to `false`.
    ///
    /// When hidden, pointer events pass through to the page below, and keyboard focus returns to the page if the
    /// overlay previously held it.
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

    /// Creates an overlay whose host widget is created lazily when the overlay is first added to a window.
    ///
    /// - Parameter fill: A closure that populates the vertical `GtkBox` host. Called once on the GTK thread before the
    /// host becomes visible when the overlay is first added to a window. Must not block waiting on the main actor.
    public init(fill: @escaping @Sendable (OpaquePointer) -> Void) {
        host = GTKOverlayHost(fill: fill)
    }

    isolated deinit {
        let host = host
        GTKThread.post {
            host.destroy()
        }
    }

    /// Executes a closure with the host widget on the GTK thread after all previously queued GTK work completes.
    ///
    /// ```swift
    /// video.perform { host in
    ///     let player = gtk_widget_get_first_child(UnsafeMutablePointer(host))
    ///     gtk_video_set_filename(OpaquePointer(player), path)
    /// }
    /// ```
    ///
    /// The host exists only after the overlay has been added to a window; calls before then are ignored.
    ///
    /// - Parameter work: The closure to run with the vertical `GtkBox` host. Must not block waiting on the main actor.
    public func perform(_ work: @escaping @Sendable (OpaquePointer) -> Void) {
        let host = host
        GTKThread.post {
            if let widget = host.widget {
                work(OpaquePointer(widget))
            }
        }
    }

    /// Positions and sizes the overlay within the window's content area (for example, matching
    /// `getBoundingClientRect()` for a placeholder DOM element).
    ///
    /// Until a non-empty frame is set, the overlay remains hidden. The frame is preserved across removal and
    /// re-addition. Because GTK never shrinks a widget below its minimum natural size, the overlay expands if its child
    /// widgets require more space than the given dimensions.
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

    /// Attaches the overlay to `native` above the web page and existing overlays, detaching it from any previous
    /// window.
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

    /// Detaches the overlay from its current native window.
    func remove() {
        native = nil
        let host = host
        GTKThread.post {
            host.window?.removeOverlay(host)
        }
    }
}

// MARK: - GTKOverlayHost

/// Holds a ``GTKOverlay`` host widget and its layout/visibility state on the GTK thread.
final class GTKOverlayHost: @unchecked Sendable {
    /// Population callback invoked once when the host widget is created, then cleared.
    private var fill: (@Sendable (OpaquePointer) -> Void)?
    /// The vertical `GtkBox` host widget retained by this object, or `nil` before creation or after destruction.
    private(set) var widget: UnsafeMutablePointer<GtkWidget>?
    /// The overlay frame relative to the top-left corner of the content area.
    private(set) var frame = Rect(origin: Point(x: 0, y: 0), size: Size(width: 0, height: 0))
    /// Whether the overlay has been explicitly hidden.
    private(set) var isHidden = false
    /// The GTK window currently displaying the host widget, if any.
    weak var window: GTKWindow?

    /// Creates host state prior to widget creation.
    init(fill: @escaping @Sendable (OpaquePointer) -> Void) {
        self.fill = fill
    }

    /// Creates and populates the host widget on first call, returning `nil` if the overlay has already been destroyed.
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

    /// Whether the host should be visible (not explicitly hidden and with a non-empty frame).
    var isVisible: Bool {
        !isHidden && frame.size.width > 0 && frame.size.height > 0
    }

    /// Updates the host frame and notifies the containing window.
    func setFrame(_ frame: Rect) {
        self.frame = frame
        window?.overlayDidChange(self)
    }

    /// Updates the hidden state and notifies the containing window.
    func setHidden(_ isHidden: Bool) {
        self.isHidden = isHidden
        window?.overlayDidChange(self)
    }

    /// Synchronises the GTK widget's visibility with ``isVisible``.
    func updateVisibility() {
        if let widget {
            gtk_widget_set_visible(widget, isVisible ? 1 : 0)
        }
    }

    /// Removes the host from its window and releases the widget and its children upon overlay deallocation.
    func destroy() {
        window?.removeOverlay(self)
        fill = nil
        if let widget {
            self.widget = nil
            g_object_unref(widget)
        }
    }
}
