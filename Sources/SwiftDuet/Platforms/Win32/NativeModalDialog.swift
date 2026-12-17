import WindowsLayer

// MARK: - NativeModalDialog

/// Native Windows implementation of ``ModalDialog`` built from standard Win32 controls in a modeless dialog over the
/// owner window.
///
/// Neither `TaskDialogIndirect` nor `MessageBoxW` supports text input fields, so WindowsLayer constructs a custom
/// dialog handled on the windows thread while disabling only the owner window. Results return asynchronously so the
/// main actor stays unblocked (matching macOS sheets). Action buttons are aligned at the trailing edge in display order
/// with the primary button last, consistent across platforms.
@MainActor
final class NativeModalDialog: PlatformModalDialog {
    /// Underlying `WLModalDialog` pointer.
    private let layerDialog: OpaquePointer
    /// Fallback field values returned if the windows thread exits before dismissal can read live inputs.
    private let initialValues: [String]
    /// Completion callback for `run(on:completion:)`, cleared once invoked.
    private var completion: (@MainActor (ModalDialogAnswer) -> Void)?

    /// Creates a hidden `WLModalDialog` from `request`.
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

    /// Win32 `HWND` of the dialog while shown, or `nil`. Controls can be looked up with `GetDlgItem` using
    /// `WLModalDialogButtonID`, `WLModalDialogFieldID`, or `WLModalDialogFieldTitleID` plus the item's index.
    var handle: UnsafeMutableRawPointer? {
        WLModalDialogWindow(layerDialog)
    }

    // MARK: Display

    /// Displays the dialog over `window` (restoring `window` first if minimised).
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

    /// Programmatically dismisses the dialog without selecting a button, blocking briefly on the windows thread to
    /// capture the current field values (or preventing display if not yet shown).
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

    /// Invokes `completion` once with `answer` and clears it.
    private func end(with answer: ModalDialogAnswer) {
        let completion = completion
        self.completion = nil
        completion?(answer)
    }
}

/// Temporary box populated synchronously by ``NativeModalDialog/cancel()`` during `WLModalDialogDismiss`.
private final class TextsBox {
    /// Captured field values, or `nil` if the windows thread had already exited.
    var texts: [String]?
}

/// C callback storing dismissed dialog field texts into the ``TextsBox`` passed from ``NativeModalDialog/cancel()``.
private func receiveModalDialogTexts(
    _ context: UnsafeMutableRawPointer,
    _ texts: UnsafePointer<UnsafePointer<UInt16>>,
    _ count: Int
) {
    Unmanaged<TextsBox>.fromOpaque(context).takeUnretainedValue().texts = String.array(utf16: texts, count: count)
}

/// C callback completing `WLModalDialogShow` with the chosen button index (negative if dismissed) and field texts.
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
