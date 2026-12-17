import AppKit
import UniformTypeIdentifiers

// MARK: - NativeFileDialog

/// macOS ``FileDialog`` backed by `NSOpenPanel` or `NSSavePanel`, presented either as a sheet or standalone.
///
/// The panel never uses `runModal()` because dialogs run inside a main-actor task, and `runModal()`'s nested run loop
/// would prevent other main-actor tasks (including bridge messages) from executing until dismissed.
@MainActor
final class NativeFileDialog: NSObject, PlatformFileDialog {
    /// Underlying AppKit panel (`NSOpenPanel` or `NSSavePanel`).
    let panel: NSSavePanel
    /// Display names for custom save-panel file types whose `UTType` lacks a system description.
    private var typeNames: [UTType: String] = [:]
    /// Completion callback invoked when the panel closes; `nil` before presentation and after dismissal.
    private var completion: (@MainActor ([URL]) -> Void)?

    /// Creates a panel configured for `request` without presenting it yet.
    init(_ request: FileDialogRequest) {
        panel = request.kind == .saveFile ? NSSavePanel() : NSOpenPanel()
        super.init()

        let settings = request.appKit
        if let message = settings.message {
            panel.message = message
        }
        if let prompt = settings.prompt {
            panel.prompt = prompt
        }
        if let identifier = settings.identifier {
            panel.identifier = NSUserInterfaceItemIdentifier(identifier)
        }
        if let directory = settings.directoryURL {
            if directory.isFileURL {
                panel.directoryURL = directory
            }
            else {
                programmingError("a file dialog needs a file URL for its directory, but received \(directory)")
            }
        }
        panel.canCreateDirectories = settings.canCreateDirectories
        panel.showsHiddenFiles = settings.showsHiddenFiles
        panel.treatsFilePackagesAsDirectories = settings.treatsFilePackagesAsDirectories
        // Graceful termination prompts windows and the delegate regardless of any open dialog.
        panel.preventsApplicationTerminationWhenModal = false

        if let panel = panel as? NSOpenPanel {
            configure(panel, with: settings, allowsMultipleSelection: request.kind.allowsMultipleSelection)
        }
        else {
            configure(panel, with: settings)
        }
    }

    /// Configures open-panel options for selecting files or directories.
    private func configure(
        _ panel: NSOpenPanel,
        with settings: AppKitFileDialogConfiguration,
        allowsMultipleSelection: Bool
    ) {
        if settings.canChooseFiles {
            panel.allowedContentTypes = settings.allowedContentTypes.flatMap(Self.contentTypes)
        }
        // As of macOS 27, assigning allowedContentTypes resets selectable item flags, so set these afterwards.
        panel.canChooseFiles = settings.canChooseFiles
        panel.canChooseDirectories = settings.canChooseDirectories
        panel.allowsMultipleSelection = allowsMultipleSelection
        panel.resolvesAliases = settings.resolvesAliases
    }

    /// Configures save-panel options and allowed file types.
    private func configure(_ panel: NSSavePanel, with settings: AppKitFileDialogConfiguration) {
        if !settings.nameFieldStringValue.isEmpty {
            panel.nameFieldStringValue = settings.nameFieldStringValue
        }
        if let label = settings.nameFieldLabel {
            panel.nameFieldLabel = label
        }
        // Tag metadata would need to be written to the saved file by the caller, whereas only the destination URL
        // leaves here.
        panel.showsTagField = false
        panel.allowsOtherFileTypes = settings.allowsOtherFileTypes
        panel.allowedContentTypes = settings.allowedContentTypes.flatMap(Self.contentTypes)
        for type in settings.allowedContentTypes {
            let contentTypes = Self.contentTypes(of: type)
            if let contentType = contentTypes.first, contentTypes.count == 1 {
                typeNames[contentType] = type.name
            }
        }
        if #available(macOS 15, *) {
            panel.delegate = self
            panel.showsContentTypes = settings.showsContentTypes
        }
    }

    /// Maps `type`'s extensions to unique `UTType` values (system-provided or dynamic).
    private static func contentTypes(of type: FileType) -> [UTType] {
        var contentTypes: [UTType] = []
        for contentType in type.extensions.compactMap({ UTType(filenameExtension: $0) })
            where !contentTypes.contains(contentType) {
            contentTypes.append(contentType)
        }
        return contentTypes
    }

    // MARK: Showing

    /// Presents the panel as a sheet on `window` (if visible), or as a standalone window.
    func run(on window: NativeWindow?, completion: @escaping @MainActor ([URL]) -> Void) {
        self.completion = completion
        let ended: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard let self else {
                return
            }
            end(with: response == .OK ? chosenURLs : [])
        }
        if let window = window?.window, window.isVisible {
            panel.beginSheetModal(for: window, completionHandler: ended)
        }
        else {
            panel.begin(completionHandler: ended)
        }
    }

    /// Cancels the active panel programmatically and completes with an empty selection.
    func cancel() {
        guard completion != nil else {
            return
        }
        end(with: [])
        panel.cancel(nil)
        panel.orderOut(nil)
    }

    /// Selected URLs reported by the panel.
    private var chosenURLs: [URL] {
        if let panel = panel as? NSOpenPanel {
            return panel.urls
        }
        return panel.url.map { [$0] } ?? []
    }

    /// Invokes the completion callback on first call and clears it afterwards.
    private func end(with urls: [URL]) {
        let completion = completion
        self.completion = nil
        completion?(urls)
    }
}

// MARK: - NSOpenSavePanelDelegate

extension NativeFileDialog: NSOpenSavePanelDelegate {
    /// Provides custom display names from ``FileType`` for save-panel types, falling back to system names when `nil`.
    @available(macOS 15, *)
    func panel(_ sender: Any, displayNameFor type: UTType) -> String? {
        typeNames[type]
    }
}
