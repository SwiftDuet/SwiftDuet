import Foundation
import SwiftDuet
#if os(macOS)
    import AppKit
    import AVKit
#endif

/// The window in which to try native views above the page, placed by the page's layout.
///
/// The view is the system's calendar, an `NSDatePicker` on macOS, a month calendar on Windows and a `GtkCalendar` on
/// Linux, which the page couldn't draw itself. The window tells the page the calendar's size; the page leaves an empty
/// element of that size, which it centres, and tells the window where it is whenever the window is resized, so that the
/// calendar covers the element and follows it. A date chosen in the calendar is shown in the page. The page's checkbox
/// removes the calendar and adds it again.
///
/// A video player, an `AVPlayerView` on macOS, one made with Media Foundation on Windows and a `GtkVideo` on Linux, has
/// another element beside the calendar's, and plays the file that the user chooses.
@Exposed("Web/OverlayWindow.js")
final class OverlayWindow: Window {
    /// Whether this platform shows views of its own above the page.
    @Tell var isSupported = false
    /// The calendar's width, which the page gives the empty element.
    @Tell var calendarWidth = 0.0
    /// The calendar's height, which the page gives the empty element.
    @Tell var calendarHeight = 0.0
    /// The date chosen in the calendar, as the page shows it.
    @Tell var chosenDate = ""
    /// What the calendar is, as the page names it.
    @Tell var calendarName = ""
    /// What is wrong with the video chosen, if anything.
    @Tell var videoProblem = ""
    /// What plays the video, as the page says.
    @Tell var videoNote = ""

    #if os(macOS)
        /// The calendar above the page.
        private let calendar = NSDatePicker()
        /// The target of the calendar's action.
        private let target = ActionTarget()
        /// The video player above the page.
        private let video = AVPlayerView()
    #elseif os(Windows)
        /// The calendar above the page, which tells the window its size and the date chosen.
        private lazy var calendar = Win32Overlay.calendar { [weak self] size in
            self?.calendarWidth = size.width
            self?.calendarHeight = size.height
        } chosen: { [weak self] date in
            self?.showChosenDate(date)
        }

        /// The video player above the page.
        private lazy var video = Win32Overlay.video { [weak self] in
            self?.videoProblem = "Windows can't play this file."
        }
    #elseif os(Linux)
        /// The calendar above the page, which tells the window its size and the date chosen.
        private lazy var calendar = GTKOverlay.calendar { [weak self] size in
            self?.calendarWidth = size.width
            self?.calendarHeight = size.height
        } chosen: { [weak self] date in
            self?.showChosenDate(date)
        }

        /// The video player above the page.
        private let video = GTKOverlay.video()
    #endif

    /// The page with the empty element and the checkbox.
    override var page: any Page {
        LocalPage(index: Bundle.module.url(forResource: "overlay", withExtension: "html")!)
    }

    /// Creates the window, and, on macOS, its calendar, at its own size. On Windows, the calendar is created when it's
    /// first added, and its size is known then.
    init() {
        super.init(
            title: "SwiftDuet Lab: Native overlays",
            // Room for the calendar and the video side by side.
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

    /// Adds the calendar and the video player above the page each time the window is attached, since the overlays go
    /// when it closes, hidden until the page says where they go.
    override func didAttach() {
        #if os(macOS) || os(Windows) || os(Linux)
            calendar.isHidden = true
            addOverlay(calendar)
            video.isHidden = true
            addOverlay(video)
        #endif
    }

    /// Pauses the video, which would go on playing without the window, since the overlay keeps what is in it.
    override func didClose() {
        #if os(macOS) || os(Windows) || os(Linux)
            video.pauseVideo()
        #endif
    }

    /// Gives the calendar the frame of the page's empty element, measured from the top-left corner of the content area,
    /// and shows it.
    @Invocable func place(x: Double, y: Double, width: Double, height: Double) {
        #if os(macOS)
            calendar.frame = NSRect(x: x, y: y, width: width, height: height)
            calendar.isHidden = false
        #elseif os(Windows) || os(Linux)
            calendar.setFrame(x: x, y: y, width: width, height: height)
            calendar.isHidden = false
        #endif
    }

    /// Gives the video player the frame of the page's element for it, and shows it.
    @Invocable func placeVideo(x: Double, y: Double, width: Double, height: Double) {
        #if os(macOS)
            video.frame = NSRect(x: x, y: y, width: width, height: height)
            video.isHidden = false
        #elseif os(Windows) || os(Linux)
            video.setFrame(x: x, y: y, width: width, height: height)
            video.isHidden = false
        #endif
    }

    /// Lets the user choose a file, and plays it in the video player.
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
            // The player holds what it does when it fails, which mustn't hold the window.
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

    /// Adds the calendar above the page again, or removes it.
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
        /// Shows the calendar's date in the page.
        private func showChosenDate() {
            chosenDate = calendar.dateValue.formatted(date: .long, time: .omitted)
        }
    #elseif os(Windows) || os(Linux)
        /// Shows a date of the calendar's in the page.
        private func showChosenDate(_ components: DateComponents) {
            let date = Calendar(identifier: .gregorian).date(from: components)
            chosenDate = date?.formatted(date: .long, time: .omitted) ?? ""
        }
    #endif
}

#if os(macOS)
    /// The target of a control of AppKit, which runs a closure: a window isn't an object of Objective-C, and macOS 12
    /// has no actions made of closures.
    @MainActor
    private final class ActionTarget: NSObject {
        /// What the control does.
        var action: () -> Void = {
        }

        /// Runs ``action``.
        @objc func run(_ sender: Any?) {
            action()
        }
    }
#endif
