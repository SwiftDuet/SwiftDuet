import Foundation

// MARK: - ModalDialogMessage

/// What a modal dialog says: a title and a message.
///
/// The title is short and in bold, such as a question; the message explains it. A dialog whose title is empty shows
/// ``StandardTexts/dialogTitle``, of ``Desktop/standardTexts``, instead. The message may be empty.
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
    ///     ``StandardTexts/dialogTitle``.
    ///   - message: The text under the title; may be empty.
    public init(_ title: String, _ message: String) {
        self.title = title
        self.message = message
    }
}

// MARK: - ModalDialogField

/// A text field of a modal dialog, in which the user types something besides choosing a button.
///
/// The dialog shows its fields in their order, each under its title, and the actions receive their texts in the same
/// order.
///
/// ```swift
/// ModalDialogField("Name", initialValue: album.name)
/// ModalDialogField("Password", hideCharacters: true)
/// ```
public struct ModalDialogField: Sendable, Hashable {
    /// The title over the field, such as “Name”; if it's empty, the field has none.
    public let title: String
    /// The text in the field when the dialog opens.
    public let initialValue: String
    /// Whether the field shows a dot for each character instead of the character, as for a password.
    public let hideCharacters: Bool

    /// Creates a text field.
    ///
    /// - Parameters:
    ///   - title: The title over the field, such as “Name”; if it's empty, the field has none.
    ///   - initialValue: The text in the field when the dialog opens; empty by default.
    ///   - hideCharacters: Whether the field shows a dot for each character instead of the character, as for a
    /// password; `false` by default.
    public init(_ title: String, initialValue: String = "", hideCharacters: Bool = false) {
        self.title = title
        self.initialValue = initialValue
        self.hideCharacters = hideCharacters
    }
}

// MARK: - ModalDialogAction

/// A button of a modal dialog, and what it does when the user chooses it.
///
/// The action receives the texts of the dialog's fields, in the order of ``ModalDialog/inputs``, or an empty array if
/// the dialog has none.
///
/// ```swift
/// ModalDialogAction("Rename") { values in
///     await album.rename(to: values[0])
/// }
/// ```
///
/// One action of a dialog may be its cancel action, marked with ``cancel(_:)``, which the Escape key chooses, and which
/// also runs when the dialog ends without the user choosing a button.
public struct ModalDialogAction: Sendable {
    /// The button's title.
    public let title: String
    /// What the button does, with the texts of the dialog's fields.
    public let action: @MainActor ([String]) async -> Void
    /// Whether it's the dialog's cancel action, which the Escape key chooses; `false` by default.
    public private(set) var isCancel = false

    /// Creates a button that does `action` when the user chooses it.
    ///
    /// - Parameters:
    ///   - title: The button's title, such as “Delete”.
    ///   - action: What the button does, which receives the texts of the dialog's fields, in their order; by default,
    /// nothing.
    public init(_ title: String, _ action: @escaping @MainActor ([String]) async -> Void = { _ in }) {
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
    /// The text fields, in their order, whose texts the actions receive in the same order; it may be empty.
    public let inputs: [ModalDialogField]
    /// What runs when the dialog ends, before the action that ends it, whichever that is.
    public let beforeAnyAction: @MainActor () async -> Void
    /// The buttons, in their order: the last is the primary one.
    public let actions: [ModalDialogAction]

    /// Creates a dialog.
    ///
    /// ```swift
    /// ModalDialog(
    ///     message: ModalDialogMessage("Rename the album", "The new name is shown in every device."),
    ///     inputs: [ModalDialogField("Name", initialValue: album.name)],
    ///     actions: [
    ///         ModalDialogAction("Cancel").cancel(),
    ///         ModalDialogAction("Rename") { values in await album.rename(to: values[0]) },
    ///     ]
    /// )
    /// ```
    ///
    /// A dialog without actions is a programming error; in release builds, it isn't shown.
    ///
    /// - Parameters:
    ///   - message: The title and the message.
    ///   - inputs: The text fields, in their order, whose texts the actions receive in the same order; none by default.
    ///   - beforeAnyAction: What runs when the dialog ends, before the action that ends it, whichever that is; by
    /// default, nothing. It doesn't run if no action does.
    ///   - actions: The buttons, in their order: the last is the primary one, which the Return key chooses.
    public init(
        message: ModalDialogMessage,
        inputs: [ModalDialogField] = [],
        beforeAnyAction: @escaping @MainActor () async -> Void = {
        },
        actions: [ModalDialogAction]
    ) {
        self.message = message
        self.inputs = inputs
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
    ///   - title: The title, in bold; empty by default, which shows ``StandardTexts/dialogTitle``.
    ///   - message: The text under the title.
    ///   - okButtonTitle: The button's title; by default, ``StandardTexts/okButton``, “OK” unless the application
    /// translates it.
    /// - Returns: The dialog.
    @MainActor
    public static func acknowledgement(
        title: String = "",
        message: String,
        okButtonTitle: String? = nil
    ) -> ModalDialog {
        .init(
            message: ModalDialogMessage(title, message),
            actions: [ModalDialogAction(okButtonTitle ?? StandardTexts.inUse.okButton)]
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
    ///   - title: The title, in bold; empty by default, which shows ``StandardTexts/dialogTitle``.
    ///   - message: The text under the title.
    ///   - beforeAnyAction: What runs before either action; by default, nothing.
    ///   - secondaryTitle: The secondary button's title; by default, ``StandardTexts/cancelButton``, “Cancel” unless
    /// the application translates it.
    ///   - secondaryAction: What the secondary button does; by default, nothing.
    ///   - primaryTitle: The primary button's title; by default, ``StandardTexts/okButton``, “OK” unless the
    /// application translates it.
    ///   - primaryAction: What the primary button does; by default, nothing.
    /// - Returns: The dialog.
    @MainActor
    public static func binaryOption(
        title: String = "",
        message: String,
        beforeAnyAction: @escaping @MainActor () async -> Void = {
        },
        secondaryTitle: String? = nil,
        secondaryAction: @escaping @MainActor ([String]) async -> Void = { _ in },
        primaryTitle: String? = nil,
        primaryAction: @escaping @MainActor ([String]) async -> Void = { _ in }
    ) -> ModalDialog {
        let texts = StandardTexts.inUse
        return .init(
            message: ModalDialogMessage(title, message),
            beforeAnyAction: beforeAnyAction,
            actions: [
                ModalDialogAction(secondaryTitle ?? texts.cancelButton, secondaryAction).cancel(),
                ModalDialogAction(primaryTitle ?? texts.okButton, primaryAction),
            ]
        )
    }
}

// MARK: - Presenting

/// What a platform shows of a ``ModalDialog``: its texts and fields, without the actions.
struct ModalDialogRequest: Sendable, Hashable {
    /// The title, in bold.
    let title: String
    /// The text under the title.
    let message: String
    /// The text fields, in their order.
    let fields: [ModalDialogField]
    /// The buttons' titles, in the actions' order: the last is the primary one.
    let buttons: [String]
    /// The index of the button that the Escape key chooses, or `nil` if it chooses none.
    let cancelIndex: Int?
}

/// How a modal dialog ended: the button the user chose, if any, and the texts of its fields.
struct ModalDialogAnswer: Sendable, Hashable {
    /// The index of the chosen button, or `nil` if the dialog was dismissed or not shown.
    let button: Int?
    /// The texts of the fields when the dialog ended, in their order, or `nil` if it wasn't shown, in which case the
    /// fields keep their initial values.
    let texts: [String]?

    /// The answer of a dialog that wasn't shown.
    static let dismissed = ModalDialogAnswer(button: nil, texts: nil)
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

    /// Shows the dialog over `window` through `presenter`, with ``StandardTexts/dialogTitle`` if its own title is
    /// empty, waits for the user, and runs the actions of the answer. `owner` names the window in the warnings.
    @MainActor
    func present(through presenter: DialogPresenter, on window: NativeWindow, owner: String) async {
        guard !actions.isEmpty else {
            programmingError("\(owner) can't present a modal dialog without actions")
            return
        }
        let cancelIndex = cancelIndex
        let request = ModalDialogRequest(
            title: message.title.isEmpty ? StandardTexts.inUse.dialogTitle : message.title,
            message: message.message,
            fields: inputs,
            buttons: actions.map(\.title),
            cancelIndex: cancelIndex
        )
        let answer = await presenter.present(request, on: window, owner: owner)
        await respond(to: answer, cancelIndex: cancelIndex)
    }

    /// Runs ``beforeAnyAction`` and the action of `answer`: the chosen one, or else the cancel action, if
    /// `cancelIndex` names one. The action receives the answer's texts, or the fields' initial values if it has none.
    func respond(to answer: ModalDialogAnswer, cancelIndex: Int?) async {
        guard let index = answer.button ?? cancelIndex, actions.indices.contains(index) else {
            return
        }
        let values = answer.texts ?? inputs.map(\.initialValue)
        await beforeAnyAction()
        await actions[index].action(values)
    }
}
