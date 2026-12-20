#if DEBUG
    import Foundation

    // MARK: - TestPageError

    /// An error thrown when a ``TestPage`` operation cannot be completed.
    ///
    /// Thrown, for example, when reading a `@Tell` property that the page has never received, decoding a non-`Codable`
    /// value, or timing out in ``TestPage/wait(timeout:until:)-(TimeInterval,_)``:
    ///
    /// ```swift
    /// try await page.wait(timeout: 1) { try $0.credit == 200 }
    /// // TestPageError: the condition wasn't met within 1 second
    /// ```
    public struct TestPageError: Error, Hashable, Sendable, CustomStringConvertible, LocalizedError {
        /// A human-readable description of what went wrong.
        public let description: String

        /// Creates a test-page error with a description.
        ///
        /// - Parameter description: A brief explanation of the failure, without a trailing full stop.
        public init(_ description: String) {
            self.description = description
        }

        /// The error description for `LocalizedError`.
        public var errorDescription: String? {
            description
        }
    }

    // MARK: - BeError

    /// An error returned across the bridge, mirroring `be.BeError` in JavaScript.
    ///
    /// When an `@Invocable` method throws, ``TestPage/invoke`` throws a `BeError` carrying the same `type` and
    /// `message` that the real page would receive:
    ///
    /// ```swift
    /// #expect(throws: BeError(type: "PurchaseError", message: "notEnoughMoney")) {
    ///     try page.invoke.buy(.cola)
    /// }
    /// ```
    ///
    /// You can also throw a `BeError` from a ``TestPage/answer`` handler to fail an `@Ask` question with a specific
    /// error; the window receives it as `AskError.failed(type:message:)`.
    public struct BeError: Error, Hashable, Sendable, CustomStringConvertible, LocalizedError {
        /// The error's type name (for example, the Swift error type name, or `"ProtocolError"` for a protocol failure).
        public let type: String
        /// The error message.
        public let message: String

        /// Creates a bridge error with a type name and message.
        ///
        /// - Parameters:
        ///   - type: The error type name (for example, `"PurchaseError"`).
        ///   - message: The error message.
        public init(type: String, message: String) {
            self.type = type
            self.message = message
        }

        /// The formatted error (`"<type>: <message>"`, for example `"PurchaseError: notEnoughMoney"`).
        public var description: String {
            "\(type): \(message)"
        }

        /// The error message for `LocalizedError`.
        public var errorDescription: String? {
            message
        }
    }
#endif
