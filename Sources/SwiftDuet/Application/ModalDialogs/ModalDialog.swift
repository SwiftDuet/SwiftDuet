import Foundation

// MARK: - ModalDialogMessage

/// What a modal dialog says: a title and a message.
///
/// The title is short and in bold, such as a question; the message explains it. A dialog whose title is empty shows
/// ``Desktop/defaultDialogTitle`` instead. The message may be empty.
///
/// ```swift
/// ModalDialogMessage("Delete “Holidays”?", "Its 214 photos are deleted with it.")
/// ```
public struct ModalDialogMessage: Sendable, Hashable {
    /// The title, in bold.
    public let title: String
    /// The text under the title.
    public let message: String

    /// Creates the text of a dialog.
    ///
    /// - Parameters:
    ///   - title: The title, in bold, such as a question; if it's empty, the dialog shows
    ///     ``Desktop/defaultDialogTitle``.
    ///   - message: The text under the title; may be empty.
    public init(_ title: String, _ message: String) {
        self.title = title
        self.message = message
    }
}

// MARK: - ModalDialogInput

/// What the user enters in a modal dialog, besides choosing a button.
///
/// Each action of the dialog receives what the user entered, as the type that this input says. Every input but
/// ``none`` is a field under the message, which has the keyboard when the dialog opens, and starts with the value
/// given, or empty if it's `nil`:
///
/// ```swift
/// ModalDialogInput.text("Holidays")   // a field with “Holidays”
/// ModalDialogInput.integer()          // an empty field
/// ```
///
/// Numbers are written without grouping separators, and a `Double` with the user's decimal separator, such as “1234,5”
/// in Portugal; a full stop is read as one too.
public enum ModalDialogInput: Sendable, Hashable {
    /// Nothing: the actions receive `nil`.
    case none
    /// A line of text, which starts with the given text, or empty: the actions receive a `String`, empty if the field
    /// is.
    case text(String? = nil)
    /// A whole number, which starts with the given one, or empty: the actions receive an `Int`, or `nil` if the field
    /// is empty or doesn't hold a whole number.
    case integer(Int? = nil)
    /// A number, which starts with the given one, or empty: the actions receive a `Double`, or `nil` if the field is
    /// empty or doesn't hold a number.
    case double(Double? = nil)
}

// MARK: - ModalDialogAction

/// A button of a modal dialog, and what it does when the user chooses it.
///
/// The action receives what the user entered, as the dialog's ``ModalDialogInput`` says: `nil` for
/// ``ModalDialogInput/none``, a `String` for ``ModalDialogInput/text(_:)``, and an `Int` or a `Double`, or `nil`, for
/// ``ModalDialogInput/integer(_:)`` and ``ModalDialogInput/double(_:)``.
///
/// ```swift
/// ModalDialogAction("Rename") { name in
///     await album.rename(to: name as? String ?? "")
/// }
/// ```
///
/// One action of a dialog may be its cancel action, marked with ``cancel(_:)``, which the Escape key chooses, and which
/// also runs when the dialog ends without the user choosing a button.
public struct ModalDialogAction: Sendable {
    /// The button's title.
    public let title: String
    /// What the button does, with what the user entered.
    public let action: @MainActor (Any?) async -> Void
    /// Whether it's the dialog's cancel action, which the Escape key chooses; `false` by default.
    public private(set) var isCancel = false

    /// Creates a button that does `action` when the user chooses it.
    ///
    /// - Parameters:
    ///   - title: The button's title, such as “Delete”.
    ///   - action: What the button does, which receives what the user entered; by default, nothing.
    public init(_ title: String, _ action: @escaping @MainActor (Any?) async -> Void = { _ in }) {
        self.title = title
        self.action = action
    }

    /// Makes the action the dialog's cancel action, or an ordinary one.
    ///
    /// The cancel action is chosen by the Escape key, and runs when the dialog ends without the user choosing a button:
    /// when the window closes, when the task that presented it is cancelled, or when the window was already showing a
    /// dialog. A dialog without one ignores the Escape key, and runs no action in those cases. A dialog with more than
    /// one is a programming error; in release builds, it has none.
    ///
    /// ```swift
    /// ModalDialogAction("Keep").cancel()
    /// ```
    ///
    /// - Parameter isCancel: Whether it's the cancel action; `true` by default.
    /// - Returns: A copy of the action, with the change.
    public func cancel(_ isCancel: Bool = true) -> ModalDialogAction {
        var copy = self
        copy.isCancel = isCancel
        return copy
    }
}

// MARK: - ModalDialog

/// A dialog that asks the user something over a window, and does what the button the user chooses says.
///
/// A window presents one with ``Window/present(_:)-(ModalDialog)``: the window receives none of the user's clicks and
/// keys until the user chooses a button, which ends the dialog and runs that button's action.
///
/// ```swift
/// @Invocable func deleteAlbum() {
///     Task {
///         await present(.binaryOption(
///             title: "Delete “\(album.name)”?",
///             message: "Its photos are deleted with it.",
///             primaryTitle: "Delete",
///             primaryAction: { _ in await library.delete(album) }
///         ))
///     }
/// }
/// ```
///
/// The order of the actions has a meaning: the last is the primary one, which the Return key chooses, and which the
/// platform puts where its primary button goes, such as the trailing end on macOS. Each platform lays out the other
/// buttons in its own way.
public struct ModalDialog: Sendable {
    /// The title and the message.
    public let message: ModalDialogMessage
    /// What the user enters besides choosing a button.
    public let input: ModalDialogInput
    /// What runs when the dialog ends, before the action that ends it, whichever that is.
    public let beforeAnyAction: @MainActor () async -> Void
    /// The buttons, in their order: the last is the primary one.
    public let actions: [ModalDialogAction]

    /// Creates a dialog.
    ///
    /// ```swift
    /// ModalDialog(
    ///     message: ModalDialogMessage("Rename the album", "The new name is shown in every device."),
    ///     input: .text(album.name),
    ///     actions: [
    ///         ModalDialogAction("Cancel").cancel(),
    ///         ModalDialogAction("Rename") { name in await album.rename(to: name as? String ?? "") },
    ///     ]
    /// )
    /// ```
    ///
    /// A dialog without actions is a programming error; in release builds, it isn't shown.
    ///
    /// - Parameters:
    ///   - message: The title and the message.
    ///   - input: What the user enters besides choosing a button, which the actions receive.
    ///   - beforeAnyAction: What runs when the dialog ends, before the action that ends it, whichever that is; by
    /// default, nothing. It doesn't run if no action does.
    ///   - actions: The buttons, in their order: the last is the primary one, which the Return key chooses.
    public init(
        message: ModalDialogMessage,
        input: ModalDialogInput,
        beforeAnyAction: @escaping @MainActor () async -> Void = {
        },
        actions: [ModalDialogAction]
    ) {
        self.message = message
        self.input = input
        self.beforeAnyAction = beforeAnyAction
        self.actions = actions
    }

    /// A dialog that tells the user something, with one button that only closes it.
    ///
    /// ```swift
    /// await present(.acknowledgement(title: "The album was shared", message: "Everyone in it can see it now."))
    /// ```
    ///
    /// - Parameters:
    ///   - title: The title, in bold; empty by default, which shows ``Desktop/defaultDialogTitle``.
    ///   - message: The text under the title.
    ///   - okButtonTitle: The button's title; “OK” by default.
    /// - Returns: The dialog.
    public static func acknowledgement(
        title: String = "",
        message: String,
        okButtonTitle: String = "OK"
    ) -> ModalDialog {
        .init(
            message: ModalDialogMessage(title, message),
            input: .none,
            actions: [ModalDialogAction(okButtonTitle)]
        )
    }

    /// A dialog with two buttons: a primary one, and a secondary one that is the cancel action.
    ///
    /// ```swift
    /// await present(.binaryOption(
    ///     message: "Leave without saving?",
    ///     primaryTitle: "Leave",
    ///     primaryAction: { _ in close() }
    /// ))
    /// ```
    ///
    /// The primary button is chosen by the Return key, and the secondary by the Escape key; the secondary action also
    /// runs when the dialog ends without the user choosing a button.
    ///
    /// - Parameters:
    ///   - title: The title, in bold; empty by default, which shows ``Desktop/defaultDialogTitle``.
    ///   - message: The text under the title.
    ///   - beforeAnyAction: What runs before either action; by default, nothing.
    ///   - secondaryTitle: The secondary button's title; “Cancel” by default.
    ///   - secondaryAction: What the secondary button does; by default, nothing.
    ///   - primaryTitle: The primary button's title; “OK” by default.
    ///   - primaryAction: What the primary button does; by default, nothing.
    /// - Returns: The dialog.
    public static func binaryOption(
        title: String = "",
        message: String,
        beforeAnyAction: @escaping @MainActor () async -> Void = {
        },
        secondaryTitle: String = "Cancel",
        secondaryAction: @escaping @MainActor (Any?) async -> Void = { _ in },
        primaryTitle: String = "OK",
        primaryAction: @escaping @MainActor (Any?) async -> Void = { _ in }
    ) -> ModalDialog {
        .init(
            message: ModalDialogMessage(title, message),
            input: .none,
            beforeAnyAction: beforeAnyAction,
            actions: [
                ModalDialogAction(secondaryTitle, secondaryAction).cancel(),
                ModalDialogAction(primaryTitle, primaryAction),
            ]
        )
    }
}

// MARK: - Presenting

/// What a platform shows of a ``ModalDialog``: its texts, without the actions.
struct ModalDialogRequest: Sendable, Hashable {
    /// The title, in bold.
    let title: String
    /// The text under the title.
    let message: String
    /// What the user enters besides choosing a button.
    let input: ModalDialogInput
    /// The text in the field when the dialog opens: the input's value, formatted, or empty.
    let initialText: String
    /// The buttons' titles, in the actions' order: the last is the primary one.
    let buttons: [String]
    /// The index of the button that the Escape key chooses, or `nil` if it chooses none.
    let cancelIndex: Int?
}

/// How a modal dialog ended: the button the user chose, if any, and what the user entered.
struct ModalDialogAnswer: Sendable, Hashable {
    /// The index of the chosen button, or `nil` if the dialog was dismissed or not shown.
    let button: Int?
    /// The text in the dialog's field when it ended; empty if it has none.
    let text: String

    /// The answer of a dialog that ended without the user choosing a button.
    static let dismissed = ModalDialogAnswer(button: nil, text: "")
}

extension ModalDialog {
    /// The index of the cancel action, or `nil` if there's none. More than one is a programming error, which leaves
    /// none.
    var cancelIndex: Int? {
        let indices = actions.indices.filter { actions[$0].isCancel }
        guard indices.count <= 1 else {
            programmingError("a modal dialog has \(indices.count) cancel actions, but may have one at most")
            return nil
        }
        return indices.first
    }

    /// Shows the dialog over `window` through `presenter`, with ``Desktop/defaultDialogTitle`` if its own title is
    /// empty, waits for the user, and runs the actions of the answer. `owner` names the window in the warnings.
    @MainActor
    func present(through presenter: DialogPresenter, on window: NativeWindow, owner: String) async {
        guard !actions.isEmpty else {
            programmingError("\(owner) can't present a modal dialog without actions")
            return
        }
        let cancelIndex = cancelIndex
        let request = ModalDialogRequest(
            title: message.title.isEmpty ? Desktop.shared.defaultDialogTitle : message.title,
            message: message.message,
            input: input,
            initialText: input.initialText,
            buttons: actions.map(\.title),
            cancelIndex: cancelIndex
        )
        let answer = await presenter.present(request, on: window, owner: owner)
        await respond(to: answer, cancelIndex: cancelIndex)
    }

    /// Runs ``beforeAnyAction`` and the action of `answer`: the chosen one, or else the cancel action, if
    /// `cancelIndex` names one.
    func respond(to answer: ModalDialogAnswer, cancelIndex: Int?) async {
        guard let index = answer.button ?? cancelIndex, actions.indices.contains(index) else {
            return
        }
        let value = input.value(of: answer.text)
        await beforeAnyAction()
        await actions[index].action(value)
    }
}

extension ModalDialogInput {
    /// The text in the field when the dialog opens: the value given, with the user's decimal separator, or empty.
    var initialText: String {
        switch self {
        case .none, .text(nil), .integer(nil), .double(nil):
            ""
        case let .text(text?):
            text
        case let .integer(number?):
            String(number)
        case let .double(number?):
            // Swift writes the shortest digits that are read back as the same number.
            String(number).replacingOccurrences(of: ".", with: Self.decimalSeparator)
        }
    }

    /// What the actions receive when the field holds `text`: `nil` without a field; the text; or the number it holds,
    /// with the user's decimal separator or a full stop, or `nil` if it holds none.
    func value(of text: String) -> Any? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        switch self {
        case .none:
            return nil
        case .text:
            return text
        case .integer:
            return Int(trimmed)
        case .double:
            let number = Double(trimmed) ?? Double(trimmed.replacingOccurrences(of: Self.decimalSeparator, with: "."))
            return number.flatMap { $0.isFinite ? $0 : nil }
        }
    }

    /// The user's decimal separator, such as the comma in Portugal.
    private static var decimalSeparator: String {
        Locale.current.decimalSeparator ?? "."
    }
}
