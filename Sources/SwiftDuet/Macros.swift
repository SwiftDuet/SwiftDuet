import Foundation

/// Exposes a window's state, methods and questions to its page.
///
/// Apply this macro to a subclass of ``Window`` that publishes state with ``Tell(_:emit:)``, receives actions with
/// ``Invocable(_:arguments:)`` or asks questions with ``Ask(_:arguments:timeout:)``. It generates the table that
/// SwiftDuet uses to send all state when the page starts, and to route each invocation from JavaScript to the right
/// method.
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
/// A subclass of an exposed window can be exposed too. It keeps the state, methods and questions of its superclass, and
/// adds its own. A JavaScript name used by both is a programming error, reported when the class is first attached.
///
/// ### Generating the frontend's code
///
/// Given a path, `sd-cli generate` writes a TypeScript or JavaScript file there with the window's state, methods and
/// questions, typed. The path is relative to the Swift file that declares the class, or, when it starts with `/`, to
/// the generator's emit root. The macro itself only checks the path; it doesn't change what the class does.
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
/// - Parameter path: The path of the file that `sd-cli generate` writes, or `nil` to generate none. The generator
/// replaces its extension with that of the language it emits.
@attached(member, names: named(__swiftDuetRegister), named(__SwiftDuetArguments))
public macro Exposed(_ path: String? = nil) = #externalMacro(module: "SwiftDuetMacros", type: "ExposedMacro")

/// Publishes a property's value to the page.
///
/// Each assignment to the property sends the new value to JavaScript right away, where it's available as
/// `be.state.name` and through `be.listen("name", callback)`. JavaScript can only read the value; to change it,
/// the page invokes a method marked with ``Invocable(_:arguments:)``.
///
/// ```swift
/// @Tell var count = 0                         // "count", sent only if it changes
/// @Tell("total") var sum = 0.0                // "total"
/// @Tell(emit: .always) var tick = 0           // sent on every assignment
/// ```
///
/// The property must be a `var` in the body of a class marked with ``Exposed(_:)``, and its type must be
/// `Encodable`. With ``TellEmission/onChange``, the type must also be `Equatable`.
///
/// Changes aren't batched. To keep JavaScript from seeing intermediate states, gather related values into a single
/// structure, change a copy, and assign it once.
///
/// - Parameters:
///   - name: The property's name in JavaScript. It must be a valid JavaScript identifier, and unique among the class's
/// `@Tell` properties. The default is the property's name.
///   - emit: When to send the value. The default is ``TellEmission/onChange``.
@attached(accessor, names: named(init), named(get), named(set))
@attached(peer, names: prefixed(_))
public macro Tell(_ name: String? = nil, emit: TellEmission = .onChange) = #externalMacro(
    module: "SwiftDuetMacros",
    type: "TellMacro"
)

/// Lets the page invoke a method.
///
/// JavaScript invokes the method with `be.invoke(name, arguments)`, which returns a `Promise`. Each argument is named
/// after the parameter's label, or after its internal name when the label is `_`.
///
/// ```swift
/// @Invocable func click(direction: Direction) { … }    // be.invoke("click", { direction: "up" })
/// @Invocable("tap") func click(times: Int) { … }       // be.invoke("tap", { times: 3 })
/// ```
///
/// The method must be in the body of a class marked with ``Exposed(_:)``. Its parameters must be `Decodable`, and
/// optional parameters accept `null` or a missing argument. A returned value must be `Encodable`, and resolves the
/// `Promise`. An error thrown by the method rejects the `Promise` with a `BeError` that carries the error's type and
/// message.
///
/// The method must be synchronous. For asynchronous work, change the state and start a `Task`. Generic and static
/// methods, and parameters that are `inout`, variadic, or have default values, aren't supported.
///
/// The code that `sd-cli generate` writes for the page calls the method with one JavaScript parameter per Swift
/// parameter, or, with `arguments: .object`, with a single object:
///
/// ```swift
/// @Invocable func move(x: Int, y: Int) { … }                         // Window.move(10, 20)
/// @Invocable(arguments: .object) func move(x: Int, y: Int) { … }     // Window.move({ x: 10, y: 20 })
/// ```
///
/// - Parameters:
///   - name: The method's name in JavaScript. It must be a valid JavaScript identifier, and unique among the class's
/// `@Invocable` methods, so overloads need their own names. The default is the method's name.
///   - arguments: How the generated code passes the arguments. The default is
///     ``JavaScriptArguments/positional``. It doesn't change the messages, which always carry an object.
@attached(peer)
public macro Invocable(
    _ name: String? = nil,
    arguments: JavaScriptArguments = .positional
) = #externalMacro(module: "SwiftDuetMacros", type: "InvocableMacro")

/// Declares a question that the window asks its page, and writes the method that asks it.
///
/// Use a question for an answer that only the page knows when it's asked, such as the user's choice in a confirmation
/// dialog that the page shows. When the page can instead report a change as it happens, with an
/// ``Invocable(_:arguments:)`` method, prefer that: the state stays in Swift and nothing waits.
///
/// Declare the method without a body; the macro writes it. The parameters are the question's arguments, and the return
/// type is the type of the answer:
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
/// The page answers with a handler registered under the question's name. Each argument is named after the parameter's
/// label, or after its internal name when the label is `_`:
///
/// ```js
/// be.answer("confirm", async ({ title, options }) => await showDialog(title, options))
/// ```
///
/// If the page hasn't started yet, for example right after ``Desktop/attach(_:)``, the question waits for it, within
/// the time limit. Asking from a window that isn't attached, or whose page couldn't be loaded, is a programming error.
/// When there's no usable answer, the method throws an ``AskError``:
/// ``AskError/noAnswer`` when the page has no handler for the question, ``AskError/failed(type:message:)`` when the
/// handler fails, ``AskError/timeout`` when the time limit expires, and ``AskError/cancelled`` when the page changes,
/// the window closes, or the task is cancelled.
///
/// The method must be in the body of a class marked with ``Exposed(_:)``, be `async throws(AskError)`, and return a
/// `Decodable` answer. Its parameters must be `Encodable`. Generic and static methods, and parameters that are
/// `inout`, variadic, or have default values, aren't supported.
///
/// - Parameters:
///   - name: The question's name in JavaScript. It must be a valid JavaScript identifier, and unique among the class's
/// `@Ask` methods. The default is the method's name.
///   - arguments: How the code that `sd-cli generate` writes passes the arguments to the page's handler. The default is
/// ``JavaScriptArguments/positional``. It doesn't change the messages, which always carry an object.
///   - timeout: The longest time to wait for the answer, in seconds, or `nil` to wait without limit, for example for a
/// dialog that waits for the user. The default is 10 seconds. On macOS 13 and later, it can also be a `Duration`.
@attached(body)
public macro Ask(
    _ name: String? = nil,
    arguments: JavaScriptArguments = .positional,
    timeout: TimeInterval? = 10
) = #externalMacro(module: "SwiftDuetMacros", type: "AskMacro")

/// Declares a question that the window asks its page, with a time limit given as a `Duration`, and writes the method
/// that asks it.
///
/// It's ``Ask(_:arguments:timeout:)-(_,_,TimeInterval?)``, whose time limit is in seconds, or `nil` for none, and which
/// macOS 12 has too:
///
/// ```swift
/// @Ask(timeout: .seconds(30)) func pickColour() async throws(AskError) -> String
/// ```
///
/// - Parameters:
///   - name: The question's name in JavaScript. It must be a valid JavaScript identifier, and unique among the class's
/// `@Ask` methods. The default is the method's name.
///   - arguments: How the code that `sd-cli generate` writes passes the arguments to the page's handler. The default is
/// ``JavaScriptArguments/positional``.
///   - timeout: The longest time to wait for the answer.
@available(macOS 13, *)
@attached(body)
public macro Ask(
    _ name: String? = nil,
    arguments: JavaScriptArguments = .positional,
    timeout: Duration
) = #externalMacro(module: "SwiftDuetMacros", type: "AskMacro")

/// How the code that `sd-cli generate` writes passes the arguments of an ``Invocable(_:arguments:)`` method, or of an
/// ``Ask(_:arguments:timeout:)`` question.
///
/// The messages between Swift and the page always carry the arguments as an object. This option only changes the shape
/// of the generated functions.
public enum JavaScriptArguments: Sendable {
    /// One JavaScript parameter per Swift parameter, in the same order, such as `move(10, 20)`.
    case positional

    /// A single object whose keys are the arguments' names, such as `move({ x: 10, y: 20 })`.
    case object
}

/// When a ``Tell(_:emit:)`` property sends its value to the page.
public enum TellEmission: Sendable {
    /// Sends the value only if it differs from the previous one.
    ///
    /// The property's type must be `Equatable`.
    case onChange

    /// Sends every assignment, even if the value is the same.
    ///
    /// Use this option for values that act as events, such as a notice shown each time it's set.
    case always
}
