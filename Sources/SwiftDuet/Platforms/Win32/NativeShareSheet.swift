import Foundation
import WindowsLayer

// MARK: - NativeShareSheet

/// Native Windows implementation of ``ShareSheet``: the system's share window, over the owner window.
///
/// The share window isn't modal and belongs to another process, which tells when the user chooses an application or
/// dismisses it.
@MainActor
final class NativeShareSheet: PlatformShareSheet {
    /// Whether the system has a share window, read once: it starts the windows thread and waits for its answer.
    nonisolated static let isAvailable = WLShareIsSupported()

    /// Items and title.
    let sheet: ShareSheet
    /// Title shown when the sheet has none and shares no files.
    private let windowTitle: String
    /// Owning window class name for log messages.
    private let ownerName: String
    /// Underlying `WLShareSheet` pointer while the share window is open.
    private var layerSheet: OpaquePointer?
    /// Completion callback for `run(on:completion:)`, cleared once invoked.
    private var completion: (@MainActor (ShareOutcome) -> Void)?

    /// Creates a share sheet for `owner` without showing it yet.
    init(_ sheet: ShareSheet, owner: Window) {
        self.sheet = sheet
        windowTitle = owner.title
        ownerName = String(describing: type(of: owner))
    }

    isolated deinit {
        releaseLayerSheet()
    }

    /// Builds temporary `WLShareContent` from the items and passes it to `body`.
    ///
    /// Windows takes one text and one link (``ShareSheet/textAndLink``).
    func withLayerContent<Result>(_ body: (UnsafePointer<WLShareContent>) -> Result) -> Result {
        let memory = LayerMemory()
        let (text, link) = sheet.textAndLink
        let files = sheet.files.map { memory.text($0.windowsPath) }
        return withExtendedLifetime(memory) {
            files.withUnsafeBufferPointer { files in
                var content = WLShareContent(
                    title: memory.text(sheet.resolvedTitle(windowTitle: windowTitle)),
                    text: memory.text(text),
                    link: memory.text(link?.absoluteString),
                    files: files.baseAddress,
                    fileCount: files.count
                )
                return body(&content)
            }
        }
    }

    // MARK: Showing

    /// Shows the share window over `window`, restoring it if it's minimised.
    func run(on window: NativeWindow, completion: @escaping @MainActor (ShareOutcome) -> Void) {
        self.completion = completion
        guard let layerWindow = window.layerWindow else {
            end(with: .cancelled)
            return
        }
        let layerSheet = withLayerContent { WLShareSheetCreate($0) }
        self.layerSheet = layerSheet
        let answer = Completion<WindowsError?> { [weak self] error in
            guard let self else {
                return
            }
            releaseLayerSheet()
            if let error, !error.isCancelled {
                SDLogger.swiftDuet.warning("\(ownerName): the share window could not be shown: \(error)")
                end(with: .failed)
            }
            else {
                end(with: error == nil ? .shared : .cancelled)
            }
        }
        WLShareSheetShow(layerSheet, layerWindow, finishShareSheet, answer.context)
    }

    /// Stops waiting for the user's choice; Windows has no function to dismiss the share window.
    func cancel() {
        guard completion != nil else {
            return
        }
        if let layerSheet {
            WLShareSheetCancel(layerSheet)
        }
        end(with: .cancelled)
    }

    /// Invokes `completion` once with `outcome` and clears it.
    private func end(with outcome: ShareOutcome) {
        completion.take()?(outcome)
    }

    /// Releases `layerSheet` (destruction completes once the share window's events are no longer observed).
    private func releaseLayerSheet() {
        if let layerSheet {
            self.layerSheet = nil
            WLShareSheetRelease(layerSheet)
        }
    }
}

/// C callback completing `WLShareSheetShow` with the user's choice, cancellation, or error.
private func finishShareSheet(_ context: UnsafeMutableRawPointer, _ result: WLResult) {
    Completion<WindowsError?>.finish(context, with: result >= 0 ? nil : WindowsError(result: result))
}
