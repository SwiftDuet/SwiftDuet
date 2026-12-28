import Foundation

/// Exposes a window's state, methods, and questions to its web page.
///
/// Apply this macro to a ``Window`` subclass that publishes state via ``Tell(_:emit:)``, handles page calls via
/// ``Invocable(_:arguments:)``, or queries the page via ``Ask(_:arguments:timeout:)``. It generates the registration
/// table SwiftDuet uses to sync initial state on page startup and route incoming JavaScript calls.
///
/// ```swift
/// @Exposed final class Clicker: Window {
///     @Tell var count = 0
///
///     @Invocable func click(direction: Direction) {
///         count += direction == .up ? 1 : -1
///     }
/// }
/// ```
///
/// Exposed subclasses inherit their superclass's exposed state, methods, and questions while adding their own.
/// Duplicate JavaScript names across a hierarchy are a programming error reported when the subclass is first attached.
///
/// ### Generating frontend bindings
///
/// When `path` is provided, `sd-cli generate` emits typed TypeScript or JavaScript bindings at that path (relative to
/// the declaring Swift file, or relative to the generator's output root if starting with `/`). The macro validates
/// `path` without affecting runtime behaviour.
///
/// ```swift
/// @Exposed("../Web/Clicker.ts") final class Clicker: Window { … }
/// ```
///
/// ```ts
/// import { Clicker } from "./Clicker.js"
///
/// Clicker.listen("count", count => display.textContent = String(count))
/// await Clicker.click("up")
/// ```
///
/// - Parameter path: Output path for `sd-cli generate`, or `nil` to skip code generation. The extension is replaced to
/// match the target language.
@attached(member, names: named(__swiftDuetRegister), named(__SwiftDuetArguments))
public macro Exposed(_ path: String? = nil) = #externalMacro(module: "SwiftDuetMacros", type: "ExposedMacro")

/// Publishes a property's value to the web page.
///
/// Every assignment immediately pushes the new value to JavaScript as `be.state.<name>` and notifies listeners
/// registered with `be.listen("<name>", callback)`. Pages read this state directly and request changes by invoking
/// ``Invocable(_:arguments:)`` methods.
///
/// ```swift
/// @Tell var count = 0                         // "count", sent only on change
/// @Tell("total") var sum = 0.0                // "total"
/// @Tell(emit: .always) var tick = 0           // sent on every assignment
/// ```
///
/// Must be applied to a stored `var` property inside an ``Exposed(_:)`` class whose type conforms to `Encodable` (and
/// `Equatable` when using ``TellEmission/onChange``).
///
/// JavaScript numbers hold every integer only up to ±(2^53 − 1). Publish larger ones, such as 64-bit identifiers, as a
/// `String`: sending one as an integer is a programming error in debug builds, and may change it in release builds.
///
/// Updates are not coalesced. To avoid exposing intermediate values to JavaScript, group related fields into a struct,
/// mutate a local copy, and assign it in one step.
///
/// - Parameters:
///   - name: JavaScript property name. Must be a valid JavaScript identifier and unique within the class. Defaults to
/// the Swift property name.
///   - emit: Controls when updates are emitted. Defaults to ``TellEmission/onChange``.
@attached(accessor, names: named(init), named(get), named(set))
@attached(peer, names: prefixed(_))
public macro Tell(_ name: String? = nil, emit: TellEmission = .onChange) = #externalMacro(
    module: "SwiftDuetMacros",
    type: "TellMacro"
)

/// Exposes a Swift method to the web page.
///
/// JavaScript calls the method with `be.invoke(name, arguments)`, receiving a `Promise`. Each argument key corresponds
/// to the parameter's external label (or internal name if `_`).
///
/// ```swift
/// @Invocable func click(direction: Direction) { … }    // be.invoke("click", { direction: "up" })
/// @Invocable("tap") func click(times: Int) { … }       // be.invoke("tap", { times: 3 })
/// ```
///
/// Must be declared directly inside an ``Exposed(_:)`` class. Parameters must conform to `Decodable` (optional
/// parameters accept `null` or omitted keys), and any return value must conform to `Encodable`. Thrown errors reject
/// the `Promise` with a `BeError` containing the error type and message.
///
/// JavaScript numbers hold every integer only up to ±(2^53 − 1). Take and return larger ones, such as 64-bit
/// identifiers, as a `String`: passing one as an integer is a programming error in debug builds, and may change it in
/// release builds.
///
/// Methods must be synchronous; for asynchronous work, mutate state and spawn a `Task`. Generic, static, `inout`,
/// variadic, and default-valued parameters are not supported.
///
/// Generated frontend wrappers accept either positional parameters or a single object when `arguments: .object`:
///
/// ```swift
/// @Invocable func move(x: Int, y: Int) { … }                         // Window.move(10, 20)
/// @Invocable(arguments: .object) func move(x: Int, y: Int) { … }     // Window.move({ x: 10, y: 20 })
/// ```
///
/// - Parameters:
///   - name: JavaScript method name. Must be a valid identifier and unique within the class (use distinct names for
/// overloads). Defaults to the Swift method name.
///   - arguments: Argument style used by generated frontend wrappers. Defaults to ``JavaScriptArguments/positional``;
/// wire messages always pass an object.
@attached(peer)
public macro Invocable(
    _ name: String? = nil,
    arguments: JavaScriptArguments = .positional
) = #externalMacro(module: "SwiftDuetMacros", type: "InvocableMacro")

/// Declares a question that a window asks its web page and synthesises its body.
///
/// Use `@Ask` when only the page knows a value at request time (such as a user response in an in-page confirmation
/// dialog). When the page can instead push updates via ``Invocable(_:arguments:)``, prefer that so state stays in Swift
/// without waiting.
///
/// Declare the signature without a body; the parameters become question arguments and the return type becomes the
/// expected response:
///
/// ```swift
/// @Ask func canClose() async throws(AskError) -> Bool
/// @Ask(timeout: 30) func pickColour() async throws(AskError) -> String
/// @Ask(timeout: nil) func confirm(title: String, options: [String]) async throws(AskError) -> Choice
///
/// override func shouldClose() async -> Bool {
///     (try? await canClose()) ?? true
/// }
/// ```
///
/// On the page, register a handler under the question name. Argument keys match parameter labels (or internal names if
/// `_`):
///
/// ```js
/// be.answer("confirm", async ({ title, options }) => await showDialog(title, options))
/// ```
///
/// Questions issued before the page finishes starting up (for example, right after ``Desktop/attach(_:)``) wait up to
/// `timeout` for startup. Calling an `@Ask` method on an unattached window or one whose page failed to load is a
/// programming error. Failures throw ``AskError``: ``AskError/noAnswer`` if no handler is registered,
/// ``AskError/failed(type:message:)`` if the handler fails, ``AskError/timeout`` if the deadline expires, and
/// ``AskError/cancelled`` if the page navigates, the window closes, or the task is cancelled.
///
/// Must be declared inside an ``Exposed(_:)`` class as `async throws(AskError)` returning a `Decodable` type, with
/// `Encodable` parameters. Generic, static, `inout`, variadic, and default-valued parameters are not supported. As with
/// ``Invocable(_:arguments:)``, use a `String` for integers beyond ±(2^53 − 1), which JavaScript may change.
///
/// - Parameters:
///   - name: JavaScript question name. Must be a valid identifier and unique within the class. Defaults to the Swift
/// method name.
///   - arguments: Argument style used by generated frontend handler wrappers. Defaults to
///     ``JavaScriptArguments/positional``; wire messages always pass an object.
///   - timeout: Maximum wait duration in seconds, or `nil` for no timeout (useful for user-driven dialogs). Defaults to
/// 10 seconds. On macOS 13 and later, you may also pass a `Duration`.
@attached(body)
public macro Ask(
    _ name: String? = nil,
    arguments: JavaScriptArguments = .positional,
    timeout: TimeInterval? = 10
) = #externalMacro(module: "SwiftDuetMacros", type: "AskMacro")

/// Declares a question that a window asks its web page, using a `Duration` timeout, and synthesises its body.
///
/// Equivalent to ``Ask(_:arguments:timeout:)-(_,_,TimeInterval?)``, which takes seconds (or `nil` for no timeout) and
/// is also available on macOS 12:
///
/// ```swift
/// @Ask(timeout: .seconds(30)) func pickColour() async throws(AskError) -> String
/// ```
///
/// - Parameters:
///   - name: JavaScript question name. Must be a valid identifier and unique within the class. Defaults to the Swift
/// method name.
///   - arguments: Argument style used by generated frontend handler wrappers. Defaults to
///     ``JavaScriptArguments/positional``.
///   - timeout: Maximum wait duration.
@available(macOS 13, *)
@attached(body)
public macro Ask(
    _ name: String? = nil,
    arguments: JavaScriptArguments = .positional,
    timeout: Duration
) = #externalMacro(module: "SwiftDuetMacros", type: "AskMacro")

/// Argument passing style used by `sd-cli generate` for generated ``Invocable(_:arguments:)`` and
/// ``Ask(_:arguments:timeout:)`` wrappers.
///
/// Wire messages always transmit arguments as a JSON object; this option only controls the generated function
/// signature.
public enum JavaScriptArguments: Sendable {
    /// One JavaScript parameter per Swift parameter in order, such as `move(10, 20)`.
    case positional

    /// A single object parameter keyed by argument name, such as `move({ x: 10, y: 20 })`.
    case object
}

/// Controls when a ``Tell(_:emit:)`` property emits updates to the web page.
public enum TellEmission: Sendable {
    /// Emits an update only when the new value differs from the previous one.
    ///
    /// Requires the property type to conform to `Equatable`.
    case onChange

    /// Emits an update on every assignment, even when the value is unchanged.
    ///
    /// Useful for event-like properties where each assignment represents a distinct occurrence.
    case always
}
