import Foundation
import Synchronization
import WindowsLayer

// MARK: - ApplicationInstances

/// Coordinates single-instance discovery within a Windows user session so later instances can forward launch URLs to
/// the running first instance and exit.
enum ApplicationInstances {
    /// Callback invoked on the main actor when a later instance sends a launch message.
    private static let receiver = Mutex<(@MainActor @Sendable (String) -> Void)?>(nil)

    /// Attempts to claim the first-instance role for `name` within the current user session, routing subsequent
    /// instances' messages to `receive`.
    ///
    /// The first instance holds a session-scoped mutex named after `name` until exit and receives messages through a
    /// hidden message-only window on the windows thread (started automatically if needed). Can be called at most once
    /// per process.
    ///
    /// - Parameters:
    ///   - name: Application identifier (such as a reverse-DNS string).
    ///   - receive: Callback invoked on the main actor in arrival order for each forwarded message.
    /// - Returns: `true` if this process claimed the first-instance role.
    /// - Throws: ``WindowsError`` if claiming failed (this process is not registered as the first instance).
    static func claim(
        name: String,
        receive: @escaping @MainActor @Sendable (String) -> Void
    ) throws(WindowsError) -> Bool {
        receiver.withLock { $0 = receive }
        var isFirst = false
        let result = name.withUTF16Text { name in
            WLClaimInstance(name, receiveInstanceMessage, &isFirst)
        }
        try WindowsError.check(result)
        return isFirst
    }

    /// Sends `message` to the running first instance of `name`, grants it foreground permission, and waits until the
    /// message is processed.
    ///
    /// - Parameters:
    ///   - message: Message payload to forward.
    ///   - name: Application identifier claimed by the first instance.
    ///   - timeout: Maximum wait duration for the first instance's window to appear and process the message.
    /// - Throws: ``WindowsError`` if sending failed or timed out.
    static func send(
        _ message: String,
        toFirstInstanceNamed name: String,
        timeout: Duration = .seconds(10)
    ) throws(WindowsError) {
        let milliseconds = Self.milliseconds(of: timeout)
        let result = name.withUTF16Text { name in
            message.withUTF16Text { message in
                WLSendToFirstInstance(name, message, milliseconds)
            }
        }
        try WindowsError.check(result)
    }

    /// `timeout` in whole milliseconds, rounded up, so that a positive one never becomes 0, from 0 to `UInt32.max`.
    static func milliseconds(of timeout: Duration) -> UInt32 {
        guard timeout > .zero else {
            return 0
        }
        let (seconds, attoseconds) = timeout.components
        let (whole, overflow) = seconds.multipliedReportingOverflow(by: 1000)
        guard !overflow else {
            return .max
        }
        let fraction = (attoseconds + 999_999_999_999_999) / 1_000_000_000_000_000
        return .init(clamping: whole + fraction)
    }

    /// Passes a message of a later instance on to the main actor.
    fileprivate static func deliver(_ message: String) {
        guard let receive = receiver.withLock({ $0 }) else {
            return
        }
        onMainActor {
            receive(message)
        }
    }
}

/// C callback invoked on the windows thread when a subsequent instance sends a message.
private func receiveInstanceMessage(_ message: UnsafePointer<UInt16>) {
    ApplicationInstances.deliver(String(utf16: message))
}
