import Foundation
import SwiftDuet
#if os(macOS)
    import AppKit
    import AVKit
#endif

/// Demonstration window for positioning native overlay views over an HTML page according to DOM layout.
///
/// The overlay displays a native calendar (`NSDatePicker` on macOS, month calendar control on Windows, `GtkCalendar` on
/// Linux) that cannot be rendered as a standard web element. The window reports the calendar's preferred size to the
/// page, which reserves and centres a matching placeholder element and notifies the window whenever the element moves
/// or resizes so the native view tracks it. Selecting a date updates the page, and a checkbox lets the user toggle
/// attaching and detaching the calendar overlay.
///
/// A native video player (`AVPlayerView` on macOS, Media Foundation on Windows, `GtkVideo` on Linux) occupies a second
/// placeholder alongside the calendar and plays user-selected video files.
@Exposed("Web/OverlayWindow.js")
final class OverlayWindow: Window {
    /// Whether this platform supports native overlay views.
    @Tell var isSupported = false
    /// Calendar width reported to the page for its placeholder element.
    @Tell var calendarWidth = 0.0
    /// Calendar height reported to the page for its placeholder element.
    @Tell var calendarHeight = 0.0
    /// Formatted string for the date currently selected in the calendar.
    @Tell var chosenDate = ""
    /// Human-readable description of the native calendar control shown on the page.
    @Tell var calendarName = ""
    /// Error description if loading or playing the chosen video failed, or empty otherwise.
    @Tell var videoProblem = ""
    /// Human-readable description of the native video player shown on the page.
    @Tell var videoNote = ""

    #if os(macOS)
        /// Native calendar overlay view.
        private let calendar = NSDatePicker()
        /// Target helper bridging AppKit target-action callbacks to closures.
        private let target = ActionTarget()
        /// Native video player overlay view.
        private let video = AVPlayerView()
    #elseif os(Windows)
        /// Native calendar overlay that reports its size and date selection changes.
        private lazy var calendar = Win32Overlay.calendar { [weak self] size in
            self?.calendarWidth = size.width
            self?.calendarHeight = size.height
        } chosen: { [weak self] date in
            self?.showChosenDate(date)
        }

        /// Native video player overlay view.
        private lazy var video = Win32Overlay.video { [weak self] in
            self?.videoProblem = "Windows can't play this file."
        }
    #elseif os(Linux)
        /// Native calendar overlay that reports its size and date selection changes.
        private lazy var calendar = GTKOverlay.calendar { [weak self] size in
            self?.calendarWidth = size.width
            self?.calendarHeight = size.height
        } chosen: { [weak self] date in
            self?.showChosenDate(date)
        }

        /// Native video player overlay view.
        private let video = GTKOverlay.video()
    #endif

    /// HTML page hosting the overlay placeholders and toggle control.
    override var page: any Page {
        LocalPage(index: Bundle.module.url(forResource: "overlay", withExtension: "html")!)
    }

    /// Creates the window and, on macOS, sizes the calendar immediately (on Windows, its size is determined once
    /// added).
    init() {
        super.init(
            title: "SwiftDuet Lab: Native overlays",
            // Leave room for the calendar and video player side by side.
            size: Size(width: 820, height: 520),
            configuration: .normal.minimumSize(Size(width: 640, height: 440))
        )
        #if os(macOS)
            calendar.datePickerStyle = .clockAndCalendar
            calendar.datePickerElements = .yearMonthDay
            calendar.dateValue = Date()
            calendar.target = target
            calendar.action = #selector(ActionTarget.run(_:))
            calendar.sizeToFit()
            target.action = { [weak self] in
                self?.showChosenDate()
            }
            isSupported = true
            calendarWidth = calendar.frame.width
            calendarHeight = calendar.frame.height
            calendarName = "an NSDatePicker of AppKit"
            videoNote = "An AVPlayerView of AVKit plays it beside the calendar, with its own controls."
            showChosenDate()
        #elseif os(Windows)
            isSupported = true
            calendarName = "a month calendar, a control of Windows"
            videoNote = "Media Foundation plays it beside the calendar. Click the video to pause it."
        #elseif os(Linux)
            isSupported = true
            calendarName = "a GtkCalendar, a widget of GTK's"
            videoNote = "A GtkVideo plays it beside the calendar, through GStreamer, with its own controls."
        #endif
    }

    /// Re-attaches the calendar and video overlays (initially hidden until positioned by the page), because overlays
    /// are removed when a window closes.
    override func didAttach() {
        #if os(macOS) || os(Windows) || os(Linux)
            calendar.isHidden = true
            addOverlay(calendar)
            video.isHidden = true
            addOverlay(video)
        #endif
    }

    /// Pauses playback when the window closes so audio does not continue playing via the retained overlay view.
    override func didClose() {
        #if os(macOS) || os(Windows) || os(Linux)
            video.pauseVideo()
        #endif
    }

    /// Positions and reveals the calendar overlay at the placeholder coordinates (relative to the content area's
    /// top-left).
    @Invocable func place(x: Double, y: Double, width: Double, height: Double) {
        #if os(macOS)
            calendar.frame = NSRect(x: x, y: y, width: width, height: height)
            calendar.isHidden = false
        #elseif os(Windows) || os(Linux)
            calendar.setFrame(x: x, y: y, width: width, height: height)
            calendar.isHidden = false
        #endif
    }

    /// Positions and reveals the video player overlay at its placeholder frame.
    @Invocable func placeVideo(x: Double, y: Double, width: Double, height: Double) {
        #if os(macOS)
            video.frame = NSRect(x: x, y: y, width: width, height: height)
            video.isHidden = false
        #elseif os(Windows) || os(Linux)
            video.setFrame(x: x, y: y, width: width, height: height)
            video.isHidden = false
        #endif
    }

    /// Prompts the user to select a video file and starts playing it in the overlay player.
    @Invocable func chooseVideo() {
        #if os(macOS)
            Task {
                if let file = await present(.openFile.title("Choose a video")) {
                    videoProblem = ""
                    if await !video.playVideo(file) {
                        videoProblem = "AVFoundation can't play this file."
                    }
                }
            }
        #elseif os(Windows)
            Task {
                if let file = await present(.openFile.title("Choose a video")) {
                    videoProblem = ""
                    video.playVideo(file)
                }
            }
        #elseif os(Linux)
            // Avoid retaining the window from the error handler held by the GTK player.
            Task { [weak self] in
                guard let file = await self?.present(.openFile.title("Choose a video")) else {
                    return
                }
                self?.videoProblem = ""
                self?.video.playVideo(file) { [weak self] in
                    self?.videoProblem = "GTK can't play this file."
                }
            }
        #endif
    }

    /// Attaches or removes the calendar overlay.
    @Invocable func setCalendarShown(_ isShown: Bool) {
        #if os(macOS) || os(Windows) || os(Linux)
            if isShown {
                addOverlay(calendar)
            }
            else {
                removeOverlays { $0 === calendar }
            }
        #endif
    }

    #if os(macOS)
        /// Updates `chosenDate` from the calendar's current date.
        private func showChosenDate() {
            chosenDate = calendar.dateValue.formatted(date: .long, time: .omitted)
        }
    #elseif os(Windows) || os(Linux)
        /// Updates `chosenDate` from the given calendar components.
        private func showChosenDate(_ components: DateComponents) {
            let date = Calendar(identifier: .gregorian).date(from: components)
            chosenDate = date?.formatted(date: .long, time: .omitted) ?? ""
        }
    #endif
}

#if os(macOS)
    /// Target-action trampoline bridging an AppKit control callback to a Swift closure, needed because `Window` is not
    /// an `@objc` class and closure-based control actions require macOS 13+.
    @MainActor
    private final class ActionTarget: NSObject {
        /// Closure invoked when the control fires.
        var action: () -> Void = {
        }

        /// Runs ``action``.
        @objc func run(_ sender: Any?) {
            action()
        }
    }
#endif
