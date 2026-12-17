import Foundation

// MARK: - ModalDialogMessage

/// Text payload of a modal dialog consisting of a bold title and explanatory message.
///
/// An empty title automatically falls back to ``StandardTexts/dialogTitle`` (via ``Desktop/standardTexts``). The
/// message body may also be empty.
///
/// ```swift
/// ModalDialogMessage("Delete “Holidays”?", "Its 214 photos are deleted with it.")
/// ```
public struct ModalDialogMessage: Sendable, Hashable {
    /// Primary bold heading text.
    public let title: String
    /// Supporting explanatory text beneath the title.
    public let message: String

    /// Creates a dialog message payload.
    ///
    /// - Parameters:
    ///   - title: Bold heading (empty defaults to ``StandardTexts/dialogTitle``).
    ///   - message: Supporting body text (may be empty).
    public init(_ title: String, _ message: String) {
        self.title = title
        self.message = message
    }
}

// MARK: - ModalDialogField

/// Text input field displayed inside a modal dialog.
///
/// Fields render in declaration order, each beneath its title if non-empty, and actions receive their current values in
/// the same order.
///
/// ```swift
/// ModalDialogField("Name", initialValue: album.name)
/// ModalDialogField("Password", hideCharacters: true)
/// ```
public struct ModalDialogField: Sendable, Hashable {
    /// Label displayed above the field (e.g. "Name"), or empty for no label.
    public let title: String
    /// Initial text pre-populated when the dialog opens.
    public let initialValue: String
    /// Whether characters are masked (for passwords).
    public let hideCharacters: Bool

    /// Creates a modal dialog text field.
    ///
    /// - Parameters:
    ///   - title: Label shown above the field (empty hides the label).
    ///   - initialValue: Pre-populated text (empty by default).
    ///   - hideCharacters: Whether to mask characters as secure input (`false` by default).
    public init(_ title: String, initialValue: String = "", hideCharacters: Bool = false) {
        self.title = title
        self.initialValue = initialValue
        self.hideCharacters = hideCharacters
    }
}

// MARK: - ModalDialogAction

/// Action button inside a modal dialog.
///
/// Its handler receives the field values matching the order of ``ModalDialog/inputs`` (or `[]` if there are no fields).
///
/// ```swift
/// ModalDialogAction("Rename") { values in
///     await album.rename(to: values[0])
/// }
/// ```
///
/// Mark at most one button with ``cancel(_:)`` to bind it to Escape and programmatic/automatic dismissal.
public struct ModalDialogAction: Sendable {
    /// Button label.
    public let title: String
    /// Handler invoked when triggered, receiving current input field values in order.
    public let action: @MainActor ([String]) async -> Void
    /// Whether this action serves as the Escape/dismissal cancel action (default `false`).
    public private(set) var isCancel = false

    /// Creates an action button with an optional async handler.
    ///
    /// - Parameters:
    ///   - title: Button label (e.g. "Delete").
    ///   - action: Async closure invoked with input field values in order (defaults to no-op).
    public init(_ title: String, _ action: @escaping @MainActor ([String]) async -> Void = { _ in }) {
        self.title = title
        self.action = action
    }

    /// Marks or unmarks this button as the dialog's cancel action.
    ///
    /// Triggered by Escape and by dismissal without clicking a button (closing the window, cancelling the task, or
    /// being superseded by an active dialog). Without a cancel action, Escape is ignored and dismissal runs nothing.
    /// Marking multiple cancel actions logs a programming error (and disables cancel fallback in release builds).
    ///
    /// ```swift
    /// ModalDialogAction("Keep").cancel()
    /// ```
    ///
    /// - Parameter isCancel: Whether this is the cancel action (default `true`).
    /// - Returns: Updated copy of the action.
    public func cancel(_ isCancel: Bool = true) -> ModalDialogAction {
        var copy = self
        copy.isCancel = isCancel
        return copy
    }
}

// MARK: - ModalDialog

/// Window-modal prompt displaying a message, optional text inputs, and action buttons.
///
/// Presented via ``Window/present(_:)-(ModalDialog)``, blocking input to the parent window until the user clicks a
/// button and triggers its action.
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
/// The final action in the array is treated as the primary default action (bound to Return and placed in each
/// platform's primary button position, such as trailing on macOS).
public struct ModalDialog: Sendable {
    /// Dialog heading and supporting message.
    public let message: ModalDialogMessage
    /// Optional text inputs rendered in order and passed to button actions.
    public let inputs: [ModalDialogField]
    /// Hook executed immediately before the selected action (skipped if no action runs).
    public let beforeAnyAction: @MainActor () async -> Void
    /// Action buttons in order (final button is the primary action).
    public let actions: [ModalDialogAction]

    /// Creates a modal dialog.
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
    /// Passing an empty `actions` array logs a programming error and suppresses display in release builds.
    ///
    /// - Parameters:
    ///   - message: Title and message body.
    ///   - inputs: Input fields passed to handlers in declaration order (empty by default).
    ///   - beforeAnyAction: Hook executed before whichever action fires (no-op by default).
    ///   - actions: Action buttons in order (last is primary, triggered by Return).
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

    /// Creates a single-button informational/acknowledgement alert.
    ///
    /// ```swift
    /// await present(.acknowledgement(title: "The album was shared", message: "Everyone in it can see it now."))
    /// ```
    ///
    /// - Parameters:
    ///   - title: Bold heading (defaults to ``StandardTexts/dialogTitle`` when empty).
    ///   - message: Supporting message text.
    ///   - okButtonTitle: Button label (defaults to ``StandardTexts/okButton``).
    /// - Returns: Configured modal dialog.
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

    /// Creates a two-button confirmation dialog with a primary action and a secondary cancel action.
    ///
    /// ```swift
    /// await present(.binaryOption(
    ///     message: "Leave without saving?",
    ///     primaryTitle: "Leave",
    ///     primaryAction: { _ in close() }
    /// ))
    /// ```
    ///
    /// Return activates the primary button; Escape and programmatic/automatic dismissal trigger the secondary cancel
    /// action.
    ///
    /// - Parameters:
    ///   - title: Bold heading (defaults to ``StandardTexts/dialogTitle`` when empty).
    ///   - message: Supporting message text.
    ///   - beforeAnyAction: Hook executed before whichever button action fires (defaults to no-op).
    ///   - secondaryTitle: Secondary/cancel button label (defaults to ``StandardTexts/cancelButton``).
    ///   - secondaryAction: Cancel action handler (defaults to no-op).
    ///   - primaryTitle: Primary button label (defaults to ``StandardTexts/okButton``).
    ///   - primaryAction: Primary action handler (defaults to no-op).
    /// - Returns: Configured modal dialog.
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

/// Platform-neutral presentation payload stripped of action closures.
struct ModalDialogRequest: Sendable, Hashable {
    /// Bold heading text.
    let title: String
    /// Supporting message text.
    let message: String
    /// Input fields in declaration order.
    let fields: [ModalDialogField]
    /// Button labels in action order (final button is primary).
    let buttons: [String]
    /// Index of the cancel button bound to Escape, or `nil` if none.
    let cancelIndex: Int?
}

/// User response captured when a modal dialog closes.
struct ModalDialogAnswer: Sendable, Hashable {
    /// Index of the clicked button, or `nil` if dismissed without clicking a button.
    let button: Int?
    /// Input field values captured at dismissal, or `nil` if never presented (fall back to initial values).
    let texts: [String]?

    /// Response representing a dialog that was suppressed or never presented.
    static let dismissed = ModalDialogAnswer(button: nil, texts: nil)
}

extension ModalDialog {
    /// Index of the designated cancel action, or `nil` if none (logs a programming error if multiple cancel actions are
    /// configured).
    var cancelIndex: Int? {
        let indices = actions.indices.filter { actions[$0].isCancel }
        guard indices.count <= 1 else {
            programmingError("a modal dialog has \(indices.count) cancel actions, but may have one at most")
            return nil
        }
        return indices.first
    }

    /// Presents this dialog over `window` via `presenter` (falling back to ``StandardTexts/dialogTitle`` for empty
    /// titles) and runs the resulting action.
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

    /// Runs ``beforeAnyAction`` and the action matching `answer` (or `cancelIndex` if dismissed), passing captured
    /// field texts or initial values.
    func respond(to answer: ModalDialogAnswer, cancelIndex: Int?) async {
        guard let index = answer.button ?? cancelIndex, actions.indices.contains(index) else {
            return
        }
        let values = answer.texts ?? inputs.map(\.initialValue)
        await beforeAnyAction()
        await actions[index].action(values)
    }
}
