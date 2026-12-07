import AppKit
import UniformTypeIdentifiers

// MARK: - NativeFileDialog

/// A ``FileDialog`` on macOS: an `NSOpenPanel` or an `NSSavePanel`, shown as a sheet of a window or on its own.
///
/// The panel is never run with `runModal()`. A dialog is shown by a main-actor task, and the nested run loop of
/// `runModal()` wouldn't run any other until the user answered: the bridge would stop.
@MainActor
final class NativeFileDialog: NSObject, PlatformFileDialog {
    /// AppKit's panel: an `NSOpenPanel`, or an `NSSavePanel` that isn't one.
    let panel: NSSavePanel
    /// The names of the types in the list of a panel that saves a file, for those that don't use the system's.
    private var typeNames: [UTType: String] = [:]
    /// What to call when the dialog ends; `nil` before it's shown and after it ended.
    private var completion: (@MainActor ([URL]) -> Void)?

    /// Creates the panel of `request`, with its macOS settings, without showing it.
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
        // Termination asks the windows and the delegate, whether or not a dialog is shown.
        panel.preventsApplicationTerminationWhenModal = false

        if let panel = panel as? NSOpenPanel {
            configure(panel, with: settings, allowsMultipleSelection: request.kind.allowsMultipleSelection)
        }
        else {
            configure(panel, with: settings)
        }
    }

    /// Applies the settings of a dialog that opens files or directories.
    private func configure(
        _ panel: NSOpenPanel,
        with settings: AppKitFileDialogConfiguration,
        allowsMultipleSelection: Bool
    ) {
        if settings.canChooseFiles {
            panel.allowedContentTypes = settings.allowedContentTypes.flatMap(Self.contentTypes)
        }
        // Since macOS 27, setting the types changes what can be chosen, so these come afterwards.
        panel.canChooseFiles = settings.canChooseFiles
        panel.canChooseDirectories = settings.canChooseDirectories
        panel.allowsMultipleSelection = allowsMultipleSelection
        panel.resolvesAliases = settings.resolvesAliases
    }

    /// Applies the settings of a dialog that saves a file.
    private func configure(_ panel: NSSavePanel, with settings: AppKitFileDialogConfiguration) {
        if !settings.nameFieldStringValue.isEmpty {
            panel.nameFieldStringValue = settings.nameFieldStringValue
        }
        if let label = settings.nameFieldLabel {
            panel.nameFieldLabel = label
        }
        // Whoever shows the tags must write them to the saved file, but only its URL leaves here.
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

    /// The system's types for the extensions of `type`, without repetitions. An extension that no application declares
    /// gets a type of its own.
    private static func contentTypes(of type: FileType) -> [UTType] {
        var contentTypes: [UTType] = []
        for contentType in type.extensions.compactMap({ UTType(filenameExtension: $0) })
            where !contentTypes.contains(contentType) {
            contentTypes.append(contentType)
        }
        return contentTypes
    }

    // MARK: Showing

    /// Shows the panel as a sheet of `window`, if it's on the screen, or on its own.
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

    /// Dismisses the panel, as if the user had cancelled it.
    func cancel() {
        guard completion != nil else {
            return
        }
        end(with: [])
        panel.cancel(nil)
        panel.orderOut(nil)
    }

    /// The URLs the user chose.
    private var chosenURLs: [URL] {
        if let panel = panel as? NSOpenPanel {
            return panel.urls
        }
        return panel.url.map { [$0] } ?? []
    }

    /// Passes on the answer, the first time it's called.
    private func end(with urls: [URL]) {
        let completion = completion
        self.completion = nil
        completion?(urls)
    }
}

// MARK: - NSOpenSavePanelDelegate

extension NativeFileDialog: NSOpenSavePanelDelegate {
    /// Names a type in the list of types after its ``FileType``; `nil` uses the system's description.
    @available(macOS 15, *)
    func panel(_ sender: Any, displayNameFor type: UTType) -> String? {
        typeNames[type]
    }
}
