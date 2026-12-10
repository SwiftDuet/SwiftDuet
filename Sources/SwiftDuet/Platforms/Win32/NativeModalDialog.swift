import WindowsLayer

// MARK: - NativeModalDialog

/// A ``ModalDialog`` on Windows: a dialog of the layer's own, made of the system's controls, over the window, which
/// receives none of the user's clicks and keys while it's shown.
///
/// Neither `TaskDialogIndirect` nor `MessageBox` has text fields. The dialog is open on the windows' thread, which goes
/// on handling the other windows meanwhile, and answers asynchronously, so the main actor goes on too, as it does with
/// a sheet on macOS. The buttons are in a row at the trailing end, in their order, the primary one, the last, at the
/// end, as on the other platforms.
@MainActor
final class NativeModalDialog: PlatformModalDialog {
    /// The layer's dialog.
    private let layerDialog: OpaquePointer
    /// The initial values of the fields, the texts of a dialog that the windows' thread can no longer answer.
    private let initialValues: [String]
    /// What to call when the dialog ends; `nil` before it's shown and after it ended.
    private var completion: (@MainActor (ModalDialogAnswer) -> Void)?

    /// Creates the dialog of `request`, without showing it.
    init(_ request: ModalDialogRequest) {
        let memory = LayerMemory()
        let fields = request.fields.map { field in
            WLModalDialogField(
                title: memory.text(field.title),
                initialValue: memory.text(field.initialValue),
                hidesCharacters: field.hideCharacters
            )
        }
        let buttons = request.buttons.map { memory.text($0) }
        layerDialog = withExtendedLifetime(memory) {
            fields.withUnsafeBufferPointer { fields in
                buttons.withUnsafeBufferPointer { buttons in
                    var options = WLModalDialogOptions(
                        title: memory.text(request.title),
                        message: memory.text(request.message),
                        fields: fields.baseAddress,
                        fieldCount: fields.count,
                        buttons: buttons.baseAddress!,
                        buttonCount: buttons.count,
                        cancelIndex: Int32(request.cancelIndex ?? -1)
                    )
                    return WLModalDialogCreate(&options)
                }
            }
        }
        initialValues = request.fields.map(\.initialValue)
    }

    isolated deinit {
        WLModalDialogRelease(layerDialog)
    }

    /// The dialog's window, an `HWND`, while it's shown, or `nil`. `GetDlgItem` finds its controls by the identifiers
    /// `WLModalDialogButtonID`, `WLModalDialogFieldID` and `WLModalDialogFieldTitleID` plus their index.
    var handle: UnsafeMutableRawPointer? {
        WLModalDialogWindow(layerDialog)
    }

    // MARK: Showing

    /// Shows the dialog over `window`, after restoring the window if it's minimised.
    func run(on window: NativeWindow, completion: @escaping @MainActor (ModalDialogAnswer) -> Void) {
        self.completion = completion
        let answer = Completion<ModalDialogAnswer> { [weak self] answer in
            self?.end(with: answer)
        }
        guard let owner = window.layerWindow else {
            answer.finish(with: ModalDialogAnswer(button: nil, texts: []))
            return
        }
        WLModalDialogShow(layerDialog, owner, finishModalDialog, answer.context)
    }

    /// Dismisses the dialog, without choosing a button, with the texts of its fields, and waits for the windows' thread
    /// to close it. If it isn't shown yet, it won't be.
    func cancel() {
        guard completion != nil else {
            return
        }
        let box = TextsBox()
        withExtendedLifetime(box) {
            WLModalDialogDismiss(layerDialog, receiveModalDialogTexts, Unmanaged.passUnretained(box).toOpaque())
        }
        end(with: ModalDialogAnswer(button: nil, texts: box.texts ?? initialValues))
    }

    /// Passes on the answer, the first time it's called.
    private func end(with answer: ModalDialogAnswer) {
        let completion = completion
        self.completion = nil
        completion?(answer)
    }
}

/// Where ``NativeModalDialog/cancel()`` receives the texts of the fields, which the layer passes while it waits.
private final class TextsBox {
    /// The texts, or `nil` if the layer didn't pass them because the windows' thread has ended.
    var texts: [String]?
}

/// Receives the texts of a dialog that is dismissed, in the ``TextsBox`` of ``NativeModalDialog/cancel()``.
private func receiveModalDialogTexts(
    _ context: UnsafeMutableRawPointer,
    _ texts: UnsafePointer<UnsafePointer<UInt16>>,
    _ count: Int
) {
    Unmanaged<TextsBox>.fromOpaque(context).takeUnretainedValue().texts = String.array(utf16: texts, count: count)
}

/// Receives how a dialog ended: the index of the chosen button, or a negative one if it was dismissed, and the texts of
/// the fields.
private func finishModalDialog(
    _ context: UnsafeMutableRawPointer,
    _ button: Int32,
    _ texts: UnsafePointer<UnsafePointer<UInt16>>,
    _ count: Int
) {
    let answer = ModalDialogAnswer(
        button: button >= 0 ? Int(button) : nil,
        texts: String.array(utf16: texts, count: count)
    )
    Completion<ModalDialogAnswer>.finish(context, with: answer)
}
