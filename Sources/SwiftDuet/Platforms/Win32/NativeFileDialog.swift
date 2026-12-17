import Foundation
import WindowsLayer

// MARK: - NativeFileDialog

/// Native Windows implementation of ``FileDialog``, displayed over a window or standalone.
///
/// The dialog runs modally on the windows thread so the main actor remains responsive. If multiple dialogs are
/// displayed concurrently over different windows, earlier ones finish only after the most recently opened one closes.
@MainActor
final class NativeFileDialog: PlatformFileDialog {
    /// Underlying `WLFileDialog` pointer, or `nil` if creation failed.
    private let layerDialog: OpaquePointer?
    /// Completion callback for `run(on:completion:)`, cleared once invoked.
    private var completion: (@MainActor ([URL]) -> Void)?

    /// Creates a hidden `WLFileDialog` configured from `request`'s Windows settings.
    init(_ request: FileDialogRequest) {
        var dialog: OpaquePointer?
        let result = Self.withLayerOptions(of: request) { WLFileDialogCreate($0, &dialog) }
        if result < 0 || dialog == nil {
            SDLogger.swiftDuet.warning("A file dialog could not be created: \(WindowsError(result: result))")
        }
        layerDialog = dialog
    }

    isolated deinit {
        if let layerDialog {
            WLFileDialogRelease(layerDialog)
        }
    }

    // MARK: Settings

    /// Builds temporary `WLFileDialogOptions` from `request` and passes them to `body`.
    static func withLayerOptions<Result>(
        of request: FileDialogRequest,
        _ body: (UnsafePointer<WLFileDialogOptions>) -> Result
    ) -> Result {
        let settings = request.win32
        let isSaving = request.kind == .saveFile
        var folder: String?
        if let url = settings.folder {
            if url.isFileURL {
                folder = url.windowsPath
            }
            else {
                programmingError("a file dialog needs a file URL for its directory, but received \(url)")
            }
        }
        let memory = LayerMemory()
        let types = fileTypes(of: request)
            .map { WLFileType(name: memory.text($0.name), pattern: memory.text($0.pattern)) }
        let identifier = settings.clientGUID.map { withUnsafeBytes(of: $0.uuid) { Data($0) } }
        return withExtendedLifetime(memory) {
            types.withUnsafeBufferPointer { types in
                var options = WLFileDialogOptions(
                    isSaving: isSaving,
                    choosesDirectories: request.kind.choosesDirectories,
                    allowsMultipleSelection: request.kind.allowsMultipleSelection,
                    showsHidden: settings.forcesShowHidden,
                    followsLinks: settings.dereferencesLinks,
                    addsToRecent: settings.addsToRecent,
                    isStrictAboutFileTypes: settings.isStrictAboutFileTypes,
                    title: memory.text(settings.title),
                    buttonLabel: memory.text(settings.okButtonLabel),
                    folder: memory.text(folder),
                    fileName: isSaving && !settings.fileName.isEmpty ? memory.text(settings.fileName) : nil,
                    fileNameLabel: isSaving ? memory.text(settings.fileNameLabel) : nil,
                    // The first type that the dialog lists: one without extensions isn't listed.
                    defaultExtension: isSaving
                        ? memory.text(settings.fileTypes.first { !$0.extensions.isEmpty }?.extensions.first)
                        : nil,
                    identifier: identifier.flatMap { memory.bytes($0) },
                    fileTypes: types.baseAddress,
                    fileTypeCount: types.count
                )
                return body(&options)
            }
        }
    }

    /// Builds file-type filter entries (`name` and semicolon-separated glob patterns such as `*.png;*.jpg`).
    ///
    /// When opening files with multiple file types, a combined filter covering all types is prepended.
    private static func fileTypes(of request: FileDialogRequest) -> [(name: String, pattern: String)] {
        let types = request.win32.fileTypes.filter { !$0.extensions.isEmpty }
        guard !request.kind.choosesDirectories else {
            return []
        }
        /// Formats a filter entry from a display name and extension list.
        func type(_ name: String, _ extensions: [String]) -> (name: String, pattern: String) {
            (name, extensions.map { "*." + $0 }.joined(separator: ";"))
        }
        var listed = types.map { type($0.name, $0.extensions) }
        if request.kind != .saveFile, types.count > 1 {
            let names = types.map(\.name).joined(separator: ", ")
            listed.insert(type(names, types.flatMap(\.extensions)), at: 0)
        }
        return listed
    }

    // MARK: Display

    /// Displays the dialog over `window` (if currently shown on screen) or standalone.
    func run(on window: NativeWindow?, completion: @escaping @MainActor ([URL]) -> Void) {
        self.completion = completion
        guard let layerDialog else {
            end(with: [])
            return
        }
        let owner = window.flatMap { $0.isShown ? $0.layerWindow : nil }
        let answer = Completion<Result<[URL], WindowsError>> { [self] result in
            switch result {
            case let .success(urls):
                end(with: urls)
            case let .failure(error):
                SDLogger.swiftDuet.warning("A file dialog could not be shown: \(error)")
                end(with: [])
            }
        }
        WLFileDialogShow(layerDialog, owner, finishFileDialog, answer.context)
    }

    /// Programmatically cancels the dialog (or prevents it from appearing if not yet shown).
    func cancel() {
        guard completion != nil else {
            return
        }
        end(with: [])
        if let layerDialog {
            WLFileDialogCancel(layerDialog)
        }
    }

    /// Invokes `completion` once with `urls` and clears it.
    private func end(with urls: [URL]) {
        let completion = completion
        self.completion = nil
        completion?(urls)
    }
}

/// C callback delivering selected file URLs (or cancellation / failure) from `WLFileDialogShow`.
private func finishFileDialog(
    _ context: UnsafeMutableRawPointer,
    _ result: WLResult,
    _ paths: UnsafePointer<UnsafePointer<UInt16>>,
    _ count: Int
) {
    let error = WindowsError(result: result)
    guard result >= 0 || error.isCancelled else {
        Completion<Result<[URL], WindowsError>>.finish(context, with: .failure(error))
        return
    }
    let urls = String.array(utf16: paths, count: count).map { URL(fileURLWithPath: $0) }
    Completion<Result<[URL], WindowsError>>.finish(context, with: .success(urls))
}
