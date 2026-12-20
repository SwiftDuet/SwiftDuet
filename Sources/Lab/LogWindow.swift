import Foundation
import SwiftDuet

/// Base class of the demonstration windows whose page shows a log of what happened, in ``events``.
@Exposed
class LogWindow: Window {
    /// Logged events in chronological order.
    @Tell var events: [String] = []

    /// Appends a timestamped event, retaining only the most recent 200 entries.
    func log(_ event: String) {
        let time = Date.now.formatted(date: .omitted, time: .standard)
        events.append("\(time)  \(event)")
        if events.count > 200 {
            events.removeFirst(events.count - 200)
        }
    }

    /// Clears the event log.
    @Invocable func clearEvents() {
        events = []
    }
}
