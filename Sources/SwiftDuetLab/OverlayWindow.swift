import Foundation
import SwiftDuet
#if os(macOS)
    import AppKit
#endif

/// The window in which to try a view of AppKit above the page, placed by the page's layout.
///
/// The view is a calendar, an `NSDatePicker`, which the page couldn't draw itself. The window tells the page the
/// calendar's size; the page leaves an empty element of that size, which it centres, and tells the window where it is
/// whenever the window is resized, so that the calendar covers the element and follows it. A date chosen in the
/// calendar is shown in the page. The page's checkbox removes the calendar and adds it again. Only macOS shows views of
/// its own above the page; elsewhere, the page says so.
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

    #if os(macOS)
        /// The calendar above the page.
        private let calendar = NSDatePicker()
        /// The target of the calendar's action.
        private let target = ActionTarget()
    #endif

    /// The page with the empty element and the checkbox.
    override var page: any Page {
        LocalPage(index: Bundle.module.url(forResource: "overlay", withExtension: "html")!)
    }

    /// Creates the window, and, on macOS, its calendar, at its own size.
    init() {
        super.init(
            title: "SwiftDuet Lab: Native overlays",
            size: Size(width: 460, height: 440),
            configuration: .normal.minimumSize(Size(width: 380, height: 400))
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
            showChosenDate()
        #endif
    }

    /// Adds the calendar above the page each time the window is attached, since the overlays go when it closes, hidden
    /// until the page says where it goes.
    override func didAttach() {
        #if os(macOS)
            calendar.isHidden = true
            addOverlay(calendar)
        #endif
    }

    /// Gives the calendar the frame of the page's empty element, measured from the top-left corner of the content area,
    /// and shows it.
    @Invocable func place(x: Double, y: Double, width: Double, height: Double) {
        #if os(macOS)
            calendar.frame = NSRect(x: x, y: y, width: width, height: height)
            calendar.isHidden = false
        #endif
    }

    /// Adds the calendar above the page again, or removes it.
    @Invocable func setCalendarShown(_ isShown: Bool) {
        #if os(macOS)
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
