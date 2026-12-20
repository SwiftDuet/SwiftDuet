#if DEBUG
    import Foundation
    import SwiftDuet

    // MARK: - TestPage + Members

    public extension TestPage {
        /// A namespace providing the latest value received by the page for each of the window's `@Tell` properties.
        ///
        /// ```swift
        /// #expect(try page.state.credit == 200)
        /// ```
        ///
        /// Reading a property throws ``TestPageError`` if the page has never received it (for example, if encoding
        /// failed) or if the property's type does not conform to `Decodable`.
        @MainActor
        struct State {
            /// The owning test page.
            let __testPage: TestPage

            /// Decodes the most recent value received for the `@Tell` property with JavaScript name `name`.
            ///
            /// Used by plugin-generated extensions; not intended for direct use.
            ///
            /// - Parameter name: The property's JavaScript name.
            public func __value<Value>(_ name: String) throws -> Value {
                try __testPage.value(name)
            }
        }

        /// A namespace providing the full history of values received by the page for each `@Tell` property, in order.
        ///
        /// ```swift
        /// #expect(try page.history.credit == [0, 100, 200])
        /// ```
        ///
        /// The first element is the initial value sent after `hello`. Calling ``TestPage/reload(sourceLocation:)``
        /// appends the value sent during the reload.
        @MainActor
        struct History {
            /// The owning test page.
            let __testPage: TestPage

            /// Decodes every value received for the `@Tell` property with JavaScript name `name`, in order.
            ///
            /// Used by plugin-generated extensions; not intended for direct use.
            ///
            /// - Parameter name: The property's JavaScript name.
            public func __values<Value>(_ name: String) throws -> [Value] {
                try __testPage.values(name)
            }
        }

        /// A namespace for invoking the window's `@Invocable` methods through the bridge, as `be.invoke` does in
        /// JavaScript.
        ///
        /// ```swift
        /// try page.invoke.insert(coin: 100)
        /// let change = try page.invoke.returnChange()
        /// ```
        ///
        /// Because `@Invocable` methods are synchronous, both the reply and any `@Tell` state updates made during the
        /// call have already arrived by the time the invocation returns. If the Swift method throws, the invocation
        /// throws a ``BeError`` containing the error type and message sent to the page.
        @MainActor
        struct Invocations {
            /// The owning test page.
            let __testPage: TestPage

            /// Invokes the `@Invocable` method with JavaScript name `name` and `arguments`.
            ///
            /// Used by plugin-generated extensions; not intended for direct use.
            ///
            /// - Parameters:
            ///   - name: The method's JavaScript name.
            ///   - arguments: The encoded invocation arguments.
            public func __invoke(_ name: String, _ arguments: [__TestPageArgument]) throws {
                _ = try __testPage.invoke(name, arguments)
            }

            /// Invokes the `@Invocable` method with JavaScript name `name` and `arguments`, decoding its return value.
            ///
            /// Used by plugin-generated extensions; not intended for direct use.
            ///
            /// - Parameters:
            ///   - name: The method's JavaScript name.
            ///   - arguments: The encoded invocation arguments.
            ///   - type: The expected return type.
            public func __invoke<Result>(
                _ name: String,
                _ arguments: [__TestPageArgument],
                as type: Result.Type
            ) throws -> Result {
                try __testPage.invoke(name, arguments, as: type)
            }
        }

        /// A namespace for registering handlers that answer the window's `@Ask` questions, as `be.answer` does in
        /// JavaScript.
        ///
        /// ```swift
        /// page.answer.wantsReceipt { true }
        /// page.answer.confirmDiscard { action in action == "close" }
        /// page.answer.wantsReceipt(nil)    // remove handler
        /// ```
        ///
        /// Each handler receives the question's decoded arguments and returns an `Encodable` answer. Throwing a
        /// ``BeError`` fails the question on the window side with `AskError.failed(type:message:)`. If a question has
        /// neither a handler nor a held ``TestQuestion`` from ``TestPage/question``, the window receives
        /// `AskError.noAnswer`, matching `be.js`.
        @MainActor
        struct Answers {
            /// The owning test page.
            let __testPage: TestPage

            /// Registers `handler` to answer the `@Ask` question with JavaScript name `name`.
            ///
            /// Used by plugin-generated extensions; not intended for direct use.
            ///
            /// - Parameters:
            ///   - name: The question's JavaScript name.
            ///   - read: Decodes the question's arguments from the `ask` message.
            ///   - handler: Computes the answer from the decoded arguments.
            public func __answer<Arguments>(
                _ name: String,
                reading read: @escaping (__TestPageAskArguments) throws -> Arguments,
                with handler: @escaping @MainActor (Arguments) async throws -> some Any
            ) {
                __testPage.setHandler(name, read: read, handler: handler)
            }

            /// Removes the handler for the `@Ask` question with JavaScript name `name`.
            ///
            /// Used by plugin-generated extensions; not intended for direct use.
            ///
            /// - Parameter name: The question's JavaScript name.
            public func __removeAnswer(_ name: String) {
                __testPage.removeHandler(name)
            }
        }

        /// A namespace for holding the window's `@Ask` questions as ``TestQuestion`` handles so the test can control
        /// when and how they resolve.
        ///
        /// ```swift
        /// let question = page.question.wantsReceipt()
        /// try page.invoke.buy(.cola)
        /// try await question.asked()
        /// question.expire()
        /// ```
        ///
        /// Each call reserves the next occurrence of that question and returns a ``TestQuestion``.
        @MainActor
        struct Questions {
            /// The owning test page.
            let __testPage: TestPage

            /// Reserves the next `@Ask` question with JavaScript name `name` and returns its ``TestQuestion`` handle.
            ///
            /// Used by plugin-generated extensions; not intended for direct use.
            ///
            /// - Parameters:
            ///   - name: The question's JavaScript name.
            ///   - read: Decodes the question's arguments from the `ask` message.
            public func __question<Arguments, Answer>(
                _ name: String,
                reading read: @escaping (__TestPageAskArguments) throws -> Arguments
            ) -> TestQuestion<Arguments, Answer> {
                __testPage.hold(name, read: read)
            }
        }
    }

    // MARK: - TestTime

    /// The time of the waits of a test page.
    enum TestTime {
        /// The current time, in seconds, which only goes forward.
        static var now: TimeInterval {
            ProcessInfo.processInfo.systemUptime
        }

        /// Returns `seconds` in words, such as `1 second` or `0.5 seconds`.
        static func describe(_ seconds: TimeInterval) -> String {
            let isWhole = seconds == seconds.rounded() && abs(seconds) < 1e15
            return (isWhole ? String(Int(seconds)) : String(seconds)) + (seconds == 1 ? " second" : " seconds")
        }

        /// Returns `duration` in seconds.
        @available(macOS 13, *)
        static func seconds(_ duration: Duration) -> TimeInterval {
            let (seconds, attoseconds) = duration.components
            return TimeInterval(seconds) + TimeInterval(attoseconds) / 1e18
        }
    }
#endif
