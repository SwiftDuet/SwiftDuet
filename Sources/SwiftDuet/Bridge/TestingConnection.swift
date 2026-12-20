#if DEBUG
    import Foundation

    // MARK: - TestingConnection

    /// Connects an unattached ``Window`` to a simulated web page for `SwiftDuetTesting`'s `TestPage`.
    ///
    /// Attaches a real ``Bridge`` to the window and forwards JSON messages in both directions so tests exercise the
    /// same protocol as a real webview. Compiled only in debug builds (the default for `swift test`) so no test support
    /// code reaches release builds.
    @MainActor
    package final class TestingConnection {
        /// The bridge between the window and the test page.
        private let bridge: Bridge
        /// The window being tested.
        private weak var window: Window?

        /// Connects `window` to a simulated test page, replacing any existing bridge.
        ///
        /// - Parameters:
        ///   - window: An unattached window.
        ///   - send: Callback invoked in order for each JSON message sent from the window to the page.
        package init(window: Window, send: @escaping (String) -> Void) {
            self.window = window
            bridge = Bridge(window: window, send: send)
            window.bridge = bridge
        }

        /// Whether `window` is still using this connection's bridge.
        ///
        /// Becomes `false` after calling ``disconnect()`` or creating another ``TestingConnection`` for the same
        /// window.
        package var isConnected: Bool {
            window?.bridge === bridge
        }

        /// Delivers a JSON message from the simulated page to the window (for example, `{"t":"hello"}`).
        ///
        /// - Parameter message: The JSON message payload, formatted as `be.js` sends it.
        package func receive(_ message: String) {
            bridge.receive(message)
        }

        /// Notifies the bridge that a navigation (such as a reload) has started, cancelling in-flight `@Ask` questions.
        package func navigationStarted() {
            bridge.navigationStarted()
        }

        /// Notifies the bridge that a navigation failed, causing the window to re-send its `@Tell` state.
        package func navigationFailed() {
            bridge.navigationFailed()
        }

        /// Disconnects the bridge from the window, simulating window closure and cancelling pending `@Ask` questions.
        package func disconnect() {
            if isConnected {
                window?.bridge = nil
            }
        }

        /// Immediately expires the pending `@Ask` question `id` with ``AskError/timeout``.
        ///
        /// - Parameter id: The question's identifier from its `ask` message.
        /// - Returns: The expiry outcome (expired, no time limit, or not pending).
        package func expire(_ id: Int) -> QuestionExpiry {
            bridge.expire(id)
        }

        /// Returns whether the `@Ask` question `id` is still awaiting an answer.
        ///
        /// - Parameter id: The question's identifier from its `ask` message.
        package func isPending(_ id: Int) -> Bool {
            bridge.isPending(id)
        }
    }

    // MARK: - TestingJSON

    /// Exposes SwiftDuet's bridge JSON coding and error-formatting rules to `SwiftDuetTesting`.
    ///
    /// Compiled only in debug builds.
    package enum TestingJSON {
        /// Returns a `JSONEncoder` configured with the bridge's rules (ISO 8601 dates with milliseconds).
        package static func makeEncoder() -> JSONEncoder {
            JSON.makeEncoder()
        }

        /// Returns a `JSONDecoder` configured with the bridge's rules (ISO 8601 dates with or without fractional
        /// seconds).
        package static func makeDecoder() -> JSONDecoder {
            JSON.makeDecoder()
        }

        /// Encodes `text` as a quoted JSON string literal.
        ///
        /// - Parameter text: The string to encode.
        package static func string(_ text: String) -> String {
            JSON.string(text, with: makeEncoder())
        }

        /// Formats a JSON encoding or decoding error using the bridge's style (for example,
        /// `'items[3].id': expected Int`).
        ///
        /// - Parameter error: The coding error to describe.
        package static func describe(_ error: any Error) -> String {
            ErrorText.describe(error)
        }

        /// Returns the `type` and `message` strings sent to JavaScript when an `@Invocable` method throws `error`.
        ///
        /// - Parameter error: The thrown Swift error.
        package static func describe(thrown error: any Error) -> (type: String, message: String) {
            ErrorText.describe(thrown: error)
        }
    }
#endif
