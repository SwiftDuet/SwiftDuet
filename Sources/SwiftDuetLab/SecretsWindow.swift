import Foundation
import SwiftDuet

/// Demonstration window for ``Desktop/secrets``, storing, reading, listing, and removing entries under the lab's
/// identifier (`org.swiftduet.SwiftDuetLab`).
///
/// Stored secrets reside in the platform credential store (Keychain Access on macOS, Credential Manager on Windows,
/// Seahorse on Linux). Every operation and its return value or thrown error is appended to ``events``.
@Exposed("Web/SecretsWindow.js")
final class SecretsWindow: Window {
    /// Logged events in chronological order.
    @Tell var events: [String] = []
    /// Currently stored secret keys as of the most recent listing.
    @Tell var keys: [String] = []

    /// Secret store for this application.
    private var secrets: Secrets {
        Desktop.shared.secrets
    }

    /// HTML page hosting the secret controls and event log.
    override var page: any Page {
        LocalPage(index: Bundle.module.url(forResource: "secrets", withExtension: "html")!)
    }

    /// Creates the window positioned beside `window`.
    init(beside window: Window) {
        super.init(
            title: "SwiftDuet Lab: Secrets",
            size: Size(width: 560, height: 560),
            position: .beside(window, .belowLeft, spacing: 16)
        )
    }

    /// Lists stored keys once the page finishes loading, then shows the window.
    override func didLoad() {
        super.didLoad()
        listKeys()
    }

    /// Appends a timestamped event, retaining only the most recent 200 entries.
    private func log(_ event: String) {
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

    /// Stores a string secret under `key`.
    @Invocable func save(key: String, value: String) {
        run("set(\"…\", for: \"\(key)\")") { secrets in
            try await secrets.set(value, for: key)
            return "kept \(value.utf8.count) bytes"
        }
    }

    /// Reads the string secret stored for `key`.
    @Invocable func read(key: String) {
        run("string(for: \"\(key)\")") { secrets in
            guard let value = try await secrets.string(for: key) else {
                return "nil"
            }
            return "\"\(value)\""
        }
    }

    /// Removes the secret stored for `key`.
    @Invocable func remove(key: String) {
        run("remove(\"\(key)\")") { secrets in
            try await secrets.remove(key)
            return "done"
        }
    }

    /// Lists all stored secret keys.
    @Invocable func listKeys() {
        run("keys()") { secrets in
            let keys = try await secrets.keys()
            return keys.isEmpty ? "[]" : keys.joined(separator: ", ")
        }
    }

    /// Removes every secret stored for this application.
    @Invocable func removeAll() {
        run("removeAll()") { secrets in
            try await secrets.removeAll()
            return "done"
        }
    }

    /// Executes `body` asynchronously, logs its result or thrown error under `call`, and refreshes ``keys``.
    ///
    /// - Parameters:
    ///   - call: Formatted call signature shown in the event log.
    ///   - body: Async operation returning a summary string for the log.
    private func run(_ call: String, _ body: @escaping (Secrets) async throws -> String) {
        Task {
            do {
                try await log("\(call) → \(body(secrets))")
            }
            catch {
                log("\(call) threw \(error)")
            }
            keys = await (try? secrets.keys()) ?? keys
        }
    }
}
