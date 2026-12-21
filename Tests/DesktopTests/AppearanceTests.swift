@testable import SwiftDuet
import Foundation
import Testing

/// What the delegate and the windows were told, in order.
@MainActor
private final class AppearanceRecord {
    /// Each change told, as `"<who> <appearance>"`.
    var events: [String] = []
}

/// A delegate that records the changes of appearance it is told.
@MainActor
private final class RecordingDelegate: DesktopDelegate {
    /// Where the changes go.
    let record: AppearanceRecord

    init(_ record: AppearanceRecord) {
        self.record = record
    }

    func didChangeAppearance(to appearance: Appearance) {
        record.events.append("delegate \(appearance)")
    }
}

/// A window that records the changes of appearance it is told.
@MainActor
private final class RecordingWindow: Window {
    /// Where the changes go.
    let record: AppearanceRecord
    /// The name of the window in ``AppearanceRecord/events``.
    let name: String

    override var page: any Page {
        LiteralPage(html: "<!doctype html><p>appearance</p>")
    }

    init(_ name: String, _ record: AppearanceRecord) {
        self.name = name
        self.record = record
        super.init()
    }

    override func didChangeAppearance(to appearance: Appearance) {
        record.events.append("\(name) \(appearance)")
    }
}

extension ScreenTests {
    /// How a change of the system's appearance reaches the delegate and the windows.
    @MainActor
    @Suite(.serialized)
    struct AppearanceTests {
        @Test func aChangeTellsTheDelegateAndThenEachWindowInOrder() {
            let record = AppearanceRecord()
            let (first, second) = (RecordingWindow("first", record), RecordingWindow("second", record))
            withDesktop(delegate: RecordingDelegate(record), windows: [first, second]) {
                Desktop.shared.platformAppearanceDidChange(to: .light)
                record.events.removeAll()

                Desktop.shared.platformAppearanceDidChange(to: .dark)
                #expect(record.events == ["delegate dark", "first dark", "second dark"])

                record.events.removeAll()
                Desktop.shared.platformAppearanceDidChange(to: .light)
                #expect(record.events == ["delegate light", "first light", "second light"])
            }
        }

        @Test func theSameAppearanceTellsNoOne() {
            let record = AppearanceRecord()
            let window = RecordingWindow("window", record)
            withDesktop(delegate: RecordingDelegate(record), windows: [window]) {
                Desktop.shared.platformAppearanceDidChange(to: .dark)
                record.events.removeAll()

                // As on Windows, when only the accent colour changes.
                Desktop.shared.platformAppearanceDidChange(to: .dark)
                #expect(record.events.isEmpty)
            }
        }

        @Test func aClosedWindowIsntTold() {
            let record = AppearanceRecord()
            let (kept, closed) = (RecordingWindow("kept", record), RecordingWindow("closed", record))
            withDesktop(delegate: RecordingDelegate(record), windows: [kept, closed]) {
                Desktop.shared.platformAppearanceDidChange(to: .light)
                closed.close()
                record.events.removeAll()

                Desktop.shared.platformAppearanceDidChange(to: .dark)
                #expect(record.events == ["delegate dark", "kept dark"])
            }
        }

        /// Runs `body` with `delegate` and `windows` attached, then closes the windows, records the system's real
        /// appearance again and puts back the delegate.
        private func withDesktop(delegate: any DesktopDelegate, windows: [Window], _ body: () -> Void) {
            let (previousDelegate, terminates) = (
                Desktop.shared.delegate,
                Desktop.shared.terminatesAfterLastWindowClosed
            )
            Desktop.shared.terminatesAfterLastWindowClosed = false
            Desktop.shared.delegate = delegate
            for window in windows {
                Desktop.shared.attach(window)
            }
            defer {
                for window in windows {
                    window.close()
                }
                // Told to the test's delegate, if it differs, rather than to the one put back.
                Desktop.shared.platformAppearanceDidChange(to: Desktop.shared.appearance)
                Desktop.shared.delegate = previousDelegate
                Desktop.shared.terminatesAfterLastWindowClosed = terminates
            }
            body()
        }
    }
}
