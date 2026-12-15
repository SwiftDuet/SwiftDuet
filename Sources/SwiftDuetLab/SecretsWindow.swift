import Foundation
import SwiftDuet

/// The window in which to try ``Desktop/secrets``, under the lab's identifier, `org.swiftduet.SwiftDuetLab`: keeping,
/// reading and removing a secret, listing the keys and removing them all.
///
/// The secrets are kept where the system keeps them, and can be seen there too: in Keychain Access on macOS, in the
/// Credential Manager on Windows, and in Seahorse on Linux. Everything that happens is added to ``events``, which the
/// page shows, with what each call returned or threw.
@Exposed("Web/SecretsWindow.js")
final class SecretsWindow: Window {
    /// What happened, the latest last.
    @Tell var events: [String] = []
    /// The keys of the lab's secrets, as last listed.
    @Tell var keys: [String] = []

    /// The lab's secrets.
    private var secrets: Secrets {
        Desktop.shared.secrets
    }

    /// The page with the controls and the events.
    override var page: any Page {
        LocalPage(index: Bundle.module.url(forResource: "secrets", withExtension: "html")!)
    }

    /// Creates the window, beside another.
    init(beside window: Window) {
        super.init(
            title: "SwiftDuet Lab: Secrets",
            size: Size(width: 560, height: 560),
            position: .beside(window, .belowLeft, spacing: 16)
        )
    }

    /// Lists the keys once the page has loaded, and shows the window.
    override func didLoad() {
        super.didLoad()
        listKeys()
    }

    /// Adds an event, with the time, keeping the last 200.
    private func log(_ event: String) {
        let time = Date.now.formatted(date: .omitted, time: .standard)
        events.append("\(time)  \(event)")
        if events.count > 200 {
            events.removeFirst(events.count - 200)
        }
    }

    /// Empties the events.
    @Invocable func clearEvents() {
        events = []
    }

    /// Keeps a secret as text.
    @Invocable func save(key: String, value: String) {
        run("set(\"…\", for: \"\(key)\")") { secrets in
            try await secrets.set(value, for: key)
            return "kept \(value.utf8.count) bytes"
        }
    }

    /// Reads a secret as text.
    @Invocable func read(key: String) {
        run("string(for: \"\(key)\")") { secrets in
            guard let value = try await secrets.string(for: key) else {
                return "nil"
            }
            return "\"\(value)\""
        }
    }

    /// Removes a secret.
    @Invocable func remove(key: String) {
        run("remove(\"\(key)\")") { secrets in
            try await secrets.remove(key)
            return "done"
        }
    }

    /// Lists the keys.
    @Invocable func listKeys() {
        run("keys()") { secrets in
            let keys = try await secrets.keys()
            return keys.isEmpty ? "[]" : keys.joined(separator: ", ")
        }
    }

    /// Removes every secret of the lab.
    @Invocable func removeAll() {
        run("removeAll()") { secrets in
            try await secrets.removeAll()
            return "done"
        }
    }

    /// Makes a call in a task, logs what it returned or threw, and lists the keys again.
    ///
    /// - Parameters:
    ///   - call: The call, as the events show it.
    ///   - body: The call, which returns what the events show.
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
