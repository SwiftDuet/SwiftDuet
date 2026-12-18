import CGTK

// MARK: - GTKResizeEdges

/// Invisible strips along the four edges of a window without a frame, by which the user resizes it.
///
/// GTK only resizes by the edges of the frame it draws, and the webview takes the mouse over the whole window, so the
/// strips are children of the window's `GtkOverlay`, in front of everything else. They show the resize cursors and hand
/// a press over to the compositor, which resizes the window. Used exclusively on ``GTKThread``.
final class GTKResizeEdges: @unchecked Sendable {
    /// Thickness of the strips in points, as on Windows.
    static let width = 5.0

    /// `GtkOverlay` whose edges the strips cover.
    private let overlay: UnsafeMutablePointer<GtkWidget>
    /// GDK surface of the window to resize.
    private let surface: OpaquePointer
    /// The strips, from the bottom of the stack up.
    private(set) var strips: [UnsafeMutablePointer<GtkWidget>] = []
    /// Event controllers of the strips, which own them.
    private var controllers: [OpaquePointer] = []
    /// GObject signal connection manager.
    private lazy var signals = SignalReceiver(self)

    /// Adds the strips on top of the children of `overlay`.
    init(overlay: UnsafeMutablePointer<GtkWidget>, surface: OpaquePointer) {
        self.overlay = overlay
        self.surface = surface
        addStrip(GTK_ALIGN_FILL, GTK_ALIGN_START)
        addStrip(GTK_ALIGN_FILL, GTK_ALIGN_END)
        addStrip(GTK_ALIGN_START, GTK_ALIGN_FILL)
        addStrip(GTK_ALIGN_END, GTK_ALIGN_FILL)
    }

    /// Adds a strip that `GtkOverlay` places by its alignment: it fills one axis and keeps to an end of the other.
    private func addStrip(_ horizontal: GtkAlign, _ vertical: GtkAlign) {
        guard let strip = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 0), let motion = gtk_event_controller_motion_new(),
              let click = gtk_gesture_click_new() else {
            preconditionFailure("SwiftDuet: could not prepare a window's edges")
        }
        gtk_widget_set_halign(strip, horizontal)
        gtk_widget_set_valign(strip, vertical)
        gtk_widget_set_size_request(strip, Int32(Self.width), Int32(Self.width))
        let moved = handleEdgeMotion as @convention(c) (gpointer?, Double, Double, gpointer?) -> Void
        signals.connect(UnsafeMutableRawPointer(motion), "enter", moved)
        signals.connect(UnsafeMutableRawPointer(motion), "motion", moved)
        signals.connect(
            UnsafeMutableRawPointer(click),
            "pressed",
            handleEdgePress as @convention(c) (gpointer?, Int32, Double, Double, gpointer?) -> Void
        )
        gtk_widget_add_controller(strip, motion)
        gtk_widget_add_controller(strip, click)
        gtk_overlay_add_overlay(gOpaque(overlay), strip)
        strips.append(strip)
        controllers += [motion, click]
    }

    /// Shows or hides the strips; a maximised or full-screen window has no edges to resize it by.
    func setVisible(_ isVisible: Bool) {
        for strip in strips {
            gtk_widget_set_visible(strip, isVisible ? 1 : 0)
        }
    }

    /// Disconnects the strips' signals before the window destroys them.
    func disconnect() {
        for controller in controllers {
            signals.disconnect(from: UnsafeMutableRawPointer(controller))
        }
        controllers = []
    }

    // MARK: Geometry

    /// Returns the edge or corner at a point of a window of the given size, or `nil` if the point is further than
    /// ``width`` from every edge. Corners extend twice the width along each axis.
    static func edge(at point: Point, in size: Size) -> GdkSurfaceEdge? {
        let left = point.x
        let right = size.width - point.x
        let top = point.y
        let bottom = size.height - point.y
        guard min(left, right, top, bottom) < width else {
            return nil
        }
        // In a window smaller than two corners, the nearest edge of each axis counts.
        let isWest = left <= right
        let isNorth = top <= bottom
        let corner = width * 2
        if min(left, right) < corner, min(top, bottom) < corner {
            return switch (isNorth, isWest) {
            case (true, true): GDK_SURFACE_EDGE_NORTH_WEST
            case (true, false): GDK_SURFACE_EDGE_NORTH_EAST
            case (false, true): GDK_SURFACE_EDGE_SOUTH_WEST
            case (false, false): GDK_SURFACE_EDGE_SOUTH_EAST
            }
        }
        if min(left, right) < width {
            return isWest ? GDK_SURFACE_EDGE_WEST : GDK_SURFACE_EDGE_EAST
        }
        return isNorth ? GDK_SURFACE_EDGE_NORTH : GDK_SURFACE_EDGE_SOUTH
    }

    /// Returns the CSS name of the cursor that resizes by `edge`.
    static func cursorName(for edge: GdkSurfaceEdge) -> String {
        switch edge {
        case GDK_SURFACE_EDGE_NORTH_WEST: "nw-resize"
        case GDK_SURFACE_EDGE_NORTH: "n-resize"
        case GDK_SURFACE_EDGE_NORTH_EAST: "ne-resize"
        case GDK_SURFACE_EDGE_WEST: "w-resize"
        case GDK_SURFACE_EDGE_EAST: "e-resize"
        case GDK_SURFACE_EDGE_SOUTH_WEST: "sw-resize"
        case GDK_SURFACE_EDGE_SOUTH: "s-resize"
        default: "se-resize"
        }
    }

    /// Returns the window's edge or corner at a point of a strip.
    private func edge(at x: Double, _ y: Double, of strip: UnsafeMutablePointer<GtkWidget>) -> GdkSurfaceEdge? {
        var point = graphene_point_t(x: Float(x), y: Float(y))
        var place = graphene_point_t(x: 0, y: 0)
        guard gtk_widget_compute_point(strip, overlay, &point, &place) != 0 else {
            return nil
        }
        return Self.edge(
            at: Point(x: Double(place.x), y: Double(place.y)),
            in: Size(width: Double(gtk_widget_get_width(overlay)), height: Double(gtk_widget_get_height(overlay)))
        )
    }

    // MARK: Signals

    /// Shows the cursor of the edge or corner under the pointer.
    fileprivate func pointerMoved(_ controller: OpaquePointer, _ x: Double, _ y: Double) {
        guard let strip = gtk_event_controller_get_widget(controller), let edge = edge(at: x, y, of: strip) else {
            return
        }
        gtk_widget_set_cursor_from_name(strip, Self.cursorName(for: edge))
    }

    /// Starts the compositor's resize from a press of the primary button, or of a finger.
    fileprivate func pressed(_ gesture: OpaquePointer, _ x: Double, _ y: Double) {
        guard let strip = gtk_event_controller_get_widget(gesture), let edge = edge(at: x, y, of: strip),
              let event = gtk_event_controller_get_current_event(gesture) else {
            return
        }
        var surfaceX = 0.0
        var surfaceY = 0.0
        gdk_event_get_position(event, &surfaceX, &surfaceY)
        gtk_gesture_set_state(gesture, GTK_EVENT_SEQUENCE_CLAIMED)
        gdk_toplevel_begin_resize(
            surface,
            edge,
            gdk_event_get_device(event),
            1,
            surfaceX,
            surfaceY,
            gdk_event_get_time(event)
        )
        // The compositor keeps the release, so the gesture would wait for it.
        gtk_event_controller_reset(gesture)
    }
}

// MARK: - Signal handlers

/// `GtkEventControllerMotion::enter` and `motion` handler of the strips.
private func handleEdgeMotion(_ controller: gpointer?, _ x: Double, _ y: Double, _ data: gpointer?) {
    if let controller {
        SignalReceiver.object(from: data, as: GTKResizeEdges.self)?.pointerMoved(OpaquePointer(controller), x, y)
    }
}

/// `GtkGestureClick::pressed` handler of the strips.
private func handleEdgePress(_ gesture: gpointer?, _ clicks: Int32, _ x: Double, _ y: Double, _ data: gpointer?) {
    if let gesture {
        SignalReceiver.object(from: data, as: GTKResizeEdges.self)?.pressed(OpaquePointer(gesture), x, y)
    }
}
