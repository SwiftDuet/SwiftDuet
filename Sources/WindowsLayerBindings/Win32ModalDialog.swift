import WindowsLayer

// MARK: - Win32ModalDialog

/// A dialog of the layer's own that asks the user something over a window, with text fields and buttons, modal only for
/// that window.
///
/// It's open on the windows' thread, which goes on handling the other windows meanwhile, and so does the main actor.
/// The owner receives none of the user's clicks and keys while it's shown. The buttons are in a row at the trailing end,
/// in their order, the primary one, the last, at the end, as on the other platforms.
@MainActor
public final class Win32ModalDialog {
    /// A text field of a dialog.
    public struct Field: Sendable, Equatable {
        /// The title over it; empty for none.
        public var title: String
        /// The text it starts with.
        public var initialValue: String
        /// Whether it shows a dot for each character, as for a password.
        public var hidesCharacters: Bool

        /// Creates a field.
        ///
        /// - Parameters:
        ///   - title: The title over it; empty for none.
        ///   - initialValue: The text it starts with.
        ///   - hidesCharacters: Whether it shows a dot for each character.
        public init(title: String, initialValue: String, hidesCharacters: Bool) {
            self.title = title
            self.initialValue = initialValue
            self.hidesCharacters = hidesCharacters
        }
    }

    /// What a dialog is like.
    public struct Options: Sendable, Equatable {
        /// The title, in bold.
        public var title = ""
        /// The text under the title; may be empty.
        public var message = ""
        /// The fields, in their order.
        public var fields: [Field] = []
        /// The buttons' titles: the last is the primary one, which the Return key chooses. One at least.
        public var buttons: [String] = []
        /// The index of the button that the Escape key and the close button choose, or `nil` for none, in which case
        /// the close button is disabled.
        public var cancelIndex: Int?

        /// Creates the options of a dialog without texts or buttons.
        public init() {
        }
    }

    /// How a dialog ended.
    public struct Answer: Sendable, Equatable {
        /// The index of the chosen button, or `nil` if the dialog was dismissed.
        public let button: Int?
        /// The texts of the fields, in their order.
        public let texts: [String]
    }

    /// The identifier of a button's control, with which `GetDlgItem` finds it in the dialog's window.
    ///
    /// - Parameter index: The button's index.
    /// - Returns: The identifier.
    public nonisolated static func buttonIdentifier(_ index: Int) -> Int32 {
        WLModalDialogButtonID + Int32(index)
    }

    /// The identifier of a field's control, with which `GetDlgItem` finds it in the dialog's window.
    ///
    /// - Parameter index: The field's index.
    /// - Returns: The identifier.
    public nonisolated static func fieldIdentifier(_ index: Int) -> Int32 {
        WLModalDialogFieldID + Int32(index)
    }

    /// The identifier of a field's title, with which `GetDlgItem` finds it in the dialog's window.
    ///
    /// - Parameter index: The field's index.
    /// - Returns: The identifier.
    public nonisolated static func fieldTitleIdentifier(_ index: Int) -> Int32 {
        WLModalDialogFieldTitleID + Int32(index)
    }

    /// The layer's dialog.
    private let pointer: OpaquePointer

    /// Creates a dialog, without showing it.
    ///
    /// - Parameter options: What the dialog is like.
    public init(_ options: Options) {
        let texts = Texts()
        let fields = options.fields.map { field in
            WLModalDialogField(
                title: texts.add(field.title),
                initialValue: texts.add(field.initialValue),
                hidesCharacters: field.hidesCharacters
            )
        }
        let buttons = options.buttons.map { texts.add($0) }
        pointer = withExtendedLifetime(texts) {
            fields.withUnsafeBufferPointer { fields in
                buttons.withUnsafeBufferPointer { buttons in
                    var native = WLModalDialogOptions(
                        title: texts.add(options.title),
                        message: texts.add(options.message),
                        fields: fields.baseAddress,
                        fieldCount: fields.count,
                        buttons: buttons.baseAddress!,
                        buttonCount: buttons.count,
                        cancelIndex: Int32(options.cancelIndex ?? -1)
                    )
                    return WLModalDialogCreate(&native)
                }
            }
        }
    }

    isolated deinit {
        WLModalDialogRelease(pointer)
    }

    /// Shows the dialog over a window, after restoring it if it's minimised, and returns at once.
    ///
    /// - Parameters:
    ///   - owner: The window over which it's shown.
    ///   - completion: The function that receives how the dialog ended. It's called once, unless the windows' thread
    /// has ended.
    public func show(over owner: Win32Window, completion: @escaping @MainActor @Sendable (Answer) -> Void) {
        let completion = Completion(completion)
        guard let window = owner.pointer else {
            completion.finish(with: Answer(button: nil, texts: []))
            return
        }
        WLModalDialogShow(pointer, window, finishModalDialog, Unmanaged.passRetained(completion).toOpaque())
    }

    /// Dismisses the dialog, without choosing a button, and waits for the windows' thread to close it. If it isn't
    /// shown yet, it won't be.
    ///
    /// - Returns: The texts of the fields when it was dismissed, or their initial values if it wasn't shown; `nil` if
    /// the windows' thread has ended.
    public func dismiss() -> [String]? {
        let box = TextsBox()
        withExtendedLifetime(box) {
            WLModalDialogDismiss(pointer, receiveModalDialogTexts, Unmanaged.passUnretained(box).toOpaque())
        }
        return box.texts
    }

    /// The dialog's window, an `HWND`, while it's shown, or `nil`.
    public var handle: UnsafeMutableRawPointer? {
        WLModalDialogWindow(pointer)
    }
}

/// Where ``Win32ModalDialog/dismiss()`` receives the texts of the fields, which the layer passes while it waits.
private final class TextsBox {
    /// The texts, or `nil` if the layer didn't pass them.
    var texts: [String]?
}

/// The texts of a dialog of the layer's, as an array.
private func modalDialogTexts(_ texts: UnsafePointer<UnsafePointer<UInt16>>, count: Int) -> [String] {
    (0 ..< count).map { String(utf16: texts[$0]) }
}

/// Receives the texts of a dialog that is dismissed, in the ``TextsBox`` of ``Win32ModalDialog/dismiss()``.
private func receiveModalDialogTexts(
    _ context: UnsafeMutableRawPointer,
    _ texts: UnsafePointer<UnsafePointer<UInt16>>,
    _ count: Int
) {
    Unmanaged<TextsBox>.fromOpaque(context).takeUnretainedValue().texts = modalDialogTexts(texts, count: count)
}

/// Receives how a dialog of the layer's ended.
private func finishModalDialog(
    _ context: UnsafeMutableRawPointer,
    _ button: Int32,
    _ texts: UnsafePointer<UnsafePointer<UInt16>>,
    _ count: Int
) {
    let completion = Unmanaged<Completion<Win32ModalDialog.Answer>>.fromOpaque(context).takeRetainedValue()
    let answer = Win32ModalDialog.Answer(
        button: button >= 0 ? Int(button) : nil,
        texts: modalDialogTexts(texts, count: count)
    )
    completion.finish(with: answer)
}
