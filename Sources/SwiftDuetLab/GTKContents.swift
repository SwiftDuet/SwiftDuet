#if os(Linux)
    import CGTK
    import Foundation
    import SwiftDuet

    // The lab is in SwiftDuet's package, so it uses SwiftDuet's own module of GTK, `CGTK`. An application declares a
    // system library target of its own instead, as `GTKOverlay`'s documentation says, and uses it in the same way.

    extension GTKOverlay {
        /// A `GtkCalendar`, one of GTK's widgets.
        ///
        /// - Parameters:
        ///   - measured: Receives the size that the calendar needs, in points, once it exists.
        ///   - chosen: Receives the date chosen, at first today's.
        static func calendar(
            measured: @escaping @MainActor @Sendable (Size) -> Void,
            chosen: @escaping @MainActor @Sendable (DateComponents) -> Void
        ) -> GTKOverlay {
            let handler = SignalHandler(hasParameter: false) { calendar in
                passDate(of: calendar, to: chosen)
            }
            return GTKOverlay { host in
                guard let calendar = gtk_calendar_new() else {
                    return
                }
                gtk_box_append(UnsafeMutablePointer(host), calendar)
                handler.connect(calendar, "day-selected")
                var width: Int32 = 0
                var height: Int32 = 0
                gtk_widget_measure(calendar, GTK_ORIENTATION_HORIZONTAL, -1, nil, &width, nil, nil)
                gtk_widget_measure(calendar, GTK_ORIENTATION_VERTICAL, width, nil, &height, nil, nil)
                let size = Size(width: Double(width), height: Double(height))
                Task { @MainActor in
                    measured(size)
                }
                passDate(of: calendar, to: chosen)
            }
        }

        /// A `GtkVideo`, which plays a file through GStreamer, with its own controls.
        static func video() -> GTKOverlay {
            GTKOverlay { host in
                guard let video = gtk_video_new() else {
                    return
                }
                gtk_video_set_autoplay(OpaquePointer(video), 1)
                gtk_box_append(UnsafeMutablePointer(host), video)
            }
        }

        /// Plays a file in the player of ``video()``.
        ///
        /// - Parameters:
        ///   - file: The file to play.
        ///   - failed: Called when GTK can't play it.
        func playVideo(_ file: URL, failed: @escaping @MainActor @Sendable () -> Void) {
            let path = file.path
            let failure = SignalHandler(hasParameter: true) { stream in
                if gtk_media_stream_get_error(stream.assumingMemoryBound(to: GtkMediaStream.self)) != nil {
                    Task { @MainActor in
                        failed()
                    }
                }
            }
            perform { host in
                guard let video = gtk_widget_get_first_child(UnsafeMutablePointer(host)) else {
                    return
                }
                // Each file has a stream of its own.
                gtk_video_set_filename(OpaquePointer(video), path)
                if let stream = gtk_video_get_media_stream(OpaquePointer(video)) {
                    failure.connect(UnsafeMutableRawPointer(stream), "notify::error")
                }
            }
        }

        /// Pauses the player of ``video()``.
        func pauseVideo() {
            perform { host in
                if let video = gtk_widget_get_first_child(UnsafeMutablePointer(host)),
                   let stream = gtk_video_get_media_stream(OpaquePointer(video)) {
                    gtk_media_stream_pause(stream)
                }
            }
        }
    }

    /// Passes a calendar's date on to the main actor.
    private func passDate(
        of calendar: UnsafeMutableRawPointer,
        to chosen: @escaping @MainActor @Sendable (DateComponents) -> Void
    ) {
        guard let date = gtk_calendar_get_date(OpaquePointer(calendar)) else {
            return
        }
        defer { g_date_time_unref(date) }
        var year: Int32 = 0
        var month: Int32 = 0
        var day: Int32 = 0
        g_date_time_get_ymd(date, &year, &month, &day)
        let components = DateComponents(year: Int(year), month: Int(month), day: Int(day))
        Task { @MainActor in
            chosen(components)
        }
    }

    /// A closure that handles a GObject's signal, on GTK's thread, given the object that emitted it.
    private final class SignalHandler: Sendable {
        /// Whether the signal has a parameter before the handler's data, as `notify` has the property.
        let hasParameter: Bool
        /// What to do, with the object that emitted the signal.
        let body: @Sendable (UnsafeMutableRawPointer) -> Void

        /// Wraps a closure for a signal with no parameter, or with one, which it ignores.
        init(hasParameter: Bool, _ body: @escaping @Sendable (UnsafeMutableRawPointer) -> Void) {
            self.hasParameter = hasParameter
            self.body = body
        }

        /// Connects the closure to a signal of `instance`, which holds the handler until it's disconnected.
        func connect(_ instance: UnsafeMutableRawPointer, _ signal: String) {
            let callback = hasParameter
                ? unsafeBitCast(
                    handleSignalWithParameter as @convention(c) (gpointer?, gpointer?, gpointer?) -> Void,
                    to: GCallback.self
                )
                : unsafeBitCast(handleSignal as @convention(c) (gpointer?, gpointer?) -> Void, to: GCallback.self)
            g_signal_connect_data(
                instance,
                signal,
                callback,
                Unmanaged.passRetained(self).toOpaque(),
                releaseHandler,
                GConnectFlags(rawValue: 0)
            )
        }
    }

    /// Calls a ``SignalHandler`` with the object that emitted its signal, which has no parameter.
    private func handleSignal(_ instance: gpointer?, _ data: gpointer?) {
        guard let instance, let data else {
            return
        }
        Unmanaged<SignalHandler>.fromOpaque(data).takeUnretainedValue().body(instance)
    }

    /// Calls a ``SignalHandler`` with the object that emitted its signal, which has a parameter, such as `notify`'s.
    private func handleSignalWithParameter(_ instance: gpointer?, _ parameter: gpointer?, _ data: gpointer?) {
        handleSignal(instance, data)
    }

    /// Releases the ``SignalHandler`` that a connection held.
    private func releaseHandler(_ data: gpointer?, _ closure: UnsafeMutablePointer<GClosure>?) {
        if let data {
            Unmanaged<SignalHandler>.fromOpaque(data).release()
        }
    }
#endif
