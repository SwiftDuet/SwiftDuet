#if os(Linux)
    import CGTK
    import Foundation
    import SwiftDuet

    // Because the lab lives inside the SwiftDuet package, it imports SwiftDuet's internal `CGTK` module directly.
    // External apps should declare their own system library target as documented on `GTKOverlay`.

    extension GTKOverlay {
        /// Creates a `GtkCalendar` overlay widget.
        ///
        /// - Parameters:
        ///   - measured: Invoked on the main actor with the calendar's natural size in points once constructed.
        ///   - chosen: Invoked on the main actor whenever the selected date changes (and initially with today's date).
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

        /// Creates a `GtkVideo` overlay player backed by GStreamer with built-in playback controls.
        static func video() -> GTKOverlay {
            GTKOverlay { host in
                guard let video = gtk_video_new() else {
                    return
                }
                gtk_video_set_autoplay(OpaquePointer(video), 1)
                gtk_box_append(UnsafeMutablePointer(host), video)
            }
        }

        /// Loads and plays `file` in the player created by ``video()``.
        ///
        /// - Parameters:
        ///   - file: Media file URL to play.
        ///   - failed: Invoked on the main actor if GTK reports a playback error.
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
                // Each file receives a distinct GMediaStream instance, so reconnect the error signal per file.
                gtk_video_set_filename(OpaquePointer(video), path)
                if let stream = gtk_video_get_media_stream(OpaquePointer(video)) {
                    failure.connect(UnsafeMutableRawPointer(stream), "notify::error")
                }
            }
        }

        /// Pauses playback on the player created by ``video()``.
        func pauseVideo() {
            perform { host in
                if let video = gtk_widget_get_first_child(UnsafeMutablePointer(host)),
                   let stream = gtk_video_get_media_stream(OpaquePointer(video)) {
                    gtk_media_stream_pause(stream)
                }
            }
        }
    }

    /// Reads the selected date from a `GtkCalendar` and delivers it to `chosen` on the main actor.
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

    /// Bridges a closure to a GObject signal callback invoked on GTK's thread with the emitting object pointer.
    private final class SignalHandler: Sendable {
        /// Whether the signal passes an extra parameter before `user_data` (as `notify::*` signals do).
        let hasParameter: Bool
        /// Callback invoked with the emitting `GObject` instance.
        let body: @Sendable (UnsafeMutableRawPointer) -> Void

        /// Wraps a signal callback closure; signals with an extra parameter have that parameter ignored.
        init(hasParameter: Bool, _ body: @escaping @Sendable (UnsafeMutableRawPointer) -> Void) {
            self.hasParameter = hasParameter
            self.body = body
        }

        /// Connects the handler to `signal` on `instance`, keeping the handler alive until the connection is torn down.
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

    /// GObject C trampoline for signals without extra parameters.
    private func handleSignal(_ instance: gpointer?, _ data: gpointer?) {
        guard let instance, let data else {
            return
        }
        Unmanaged<SignalHandler>.fromOpaque(data).takeUnretainedValue().body(instance)
    }

    /// GObject C trampoline for signals with one extra parameter (such as `notify::*`).
    private func handleSignalWithParameter(_ instance: gpointer?, _ parameter: gpointer?, _ data: gpointer?) {
        handleSignal(instance, data)
    }

    /// GClosure notify callback that releases the retained ``SignalHandler``.
    private func releaseHandler(_ data: gpointer?, _ closure: UnsafeMutablePointer<GClosure>?) {
        if let data {
            Unmanaged<SignalHandler>.fromOpaque(data).release()
        }
    }
#endif
