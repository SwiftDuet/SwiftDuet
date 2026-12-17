import Foundation
import Synchronization
import WindowsLayer

// MARK: - ApplicationInstances

/// The instances of an application in the user's session, which find each other by the application's name, so that a
/// later instance can give the first one what it was launched to open, and end.
enum ApplicationInstances {
    /// What receives the messages of later instances.
    private static let receiver = Mutex<(@MainActor @Sendable (String) -> Void)?>(nil)

    /// Makes this process the first instance of the application, unless another process of the user's session already
    /// is, and then passes the messages that later instances send it to `receive`.
    ///
    /// The first instance holds a mutex of the session's, named after `name`, until it exits, and receives the messages
    /// through a window of the windows' thread, which starts if it hasn't. A process claims once at most.
    ///
    /// - Parameters:
    ///   - name: The application's name, such as its identifier in reverse DNS.
    ///   - receive: What receives each message of a later instance, on the main actor, in order.
    /// - Returns: Whether this process is the first instance.
    /// - Throws: ``WindowsError`` if the claim failed; then this process isn't the first instance, and no other knows
    /// about it.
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

    /// Sends a message to the first instance of the application, lets it take the foreground, and waits until it has
    /// received the message.
    ///
    /// - Parameters:
    ///   - message: The message.
    ///   - name: The application's name, as the first instance claimed it.
    ///   - timeout: How long to wait for the first instance, which may still be starting, and then for its answer.
    /// - Throws: ``WindowsError`` if the message didn't arrive.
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
        return UInt32(clamping: whole + fraction)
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

/// Receives a message of a later instance, on the windows' thread.
private func receiveInstanceMessage(_ message: UnsafePointer<UInt16>) {
    ApplicationInstances.deliver(String(utf16: message))
}
