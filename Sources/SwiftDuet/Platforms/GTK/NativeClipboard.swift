import CGTK
import Foundation

// MARK: - NativeClipboard

/// Linux clipboard backend backed by the default GDK display's `GdkClipboard` on the GTK thread.
///
/// GDK reads clipboard data asynchronously on the GTK thread and resumes the result on the main actor. Offered MIME
/// types determine the resolved content: file lists (`text/uri-list` and file-manager formats), PNG-encoded images, or
/// plain text strings.
@MainActor
final class NativeClipboard {
    /// Creates the clipboard wrapper.
    init() {
    }

    /// Reads file URLs if the clipboard holds any, or otherwise reads content matching `kind` if available.
    func read(_ kind: ClipboardContent.Kind) async -> ClipboardContent? {
        await withCheckedContinuation { continuation in
            GTKThread.post {
                readClipboard(kind) { content in
                    continuation.resume(returning: content)
                }
            }
        }
    }

    /// Replaces the clipboard contents with `content`, or clears the clipboard when `nil`.
    func write(_ content: ClipboardContent?) {
        GTKThread.post {
            writeClipboard(content)
        }
    }
}

/// GLib's `G_TYPE_STRING` constant (defined as a C macro and unavailable directly in Swift).
private let stringType = GType(16 << 2)

/// Returns the default display's `GdkClipboard`, or `nil` if no display is available. Must be called on the GTK thread.
private func defaultClipboard() -> OpaquePointer? {
    gdk_display_get_default().flatMap { gdk_display_get_clipboard($0) }
}

// MARK: Reading

/// Reads file URLs if offered, or otherwise content matching `kind`, and invokes `completion` on the GTK thread.
private func readClipboard(_ kind: ClipboardContent.Kind, completion: @escaping @Sendable (ClipboardContent?) -> Void) {
    guard let clipboard = defaultClipboard() else {
        return completion(nil)
    }
    // Include both deserialisable GTypes for offered formats (e.g. file lists from text/uri-list) and native types
    // placed on the clipboard by this process.
    let formats = gdk_content_formats_ref(gdk_clipboard_get_formats(clipboard))
    let types = gdk_content_formats_union_deserialize_gtypes(formats)
    defer { gdk_content_formats_unref(types) }
    let offers = { (type: GType) in gdk_content_formats_contain_gtype(types, type) != 0 }
    if offers(gdk_file_list_get_type()) {
        let box = CallbackBox<OpaquePointer?> { result in
            completion(finishReadingFiles(of: clipboard, result: result))
        }
        gdk_clipboard_read_value_async(
            clipboard,
            gdk_file_list_get_type(),
            G_PRIORITY_DEFAULT,
            nil,
            handleRead,
            box.retainedData()
        )
        return
    }
    switch kind {
    case .text where offers(stringType):
        let box = CallbackBox<OpaquePointer?> { result in
            completion(finishReadingText(of: clipboard, result: result))
        }
        gdk_clipboard_read_text_async(clipboard, nil, handleRead, box.retainedData())
    case .pngImage where offers(gdk_texture_get_type()):
        let box = CallbackBox<OpaquePointer?> { result in
            completion(finishReadingImage(of: clipboard, result: result))
        }
        gdk_clipboard_read_texture_async(clipboard, nil, handleRead, box.retainedData())
    default:
        completion(nil)
    }
}

/// Completes an async clipboard file-list read, logging a warning on failure.
private func finishReadingFiles(of clipboard: OpaquePointer, result: OpaquePointer?) -> ClipboardContent? {
    var error: UnsafeMutablePointer<GError>?
    guard let value = gdk_clipboard_read_value_finish(clipboard, result, &error),
          let boxed = g_value_get_boxed(value) else {
        reportFailure(error)
        return nil
    }
    // Only the GSList container needs freeing; its GFile elements belong to the GValue.
    let files = gdk_file_list_get_files(OpaquePointer(boxed))
    defer { g_slist_free(files) }
    var urls: [URL] = []
    var node = files
    while let current = node {
        if let file = current.pointee.data, let url = url(of: OpaquePointer(file)) {
            urls.append(url)
        }
        node = current.pointee.next
    }
    return urls.isEmpty ? nil : .files(urls)
}

/// Completes an async clipboard text read, logging a warning on failure.
private func finishReadingText(of clipboard: OpaquePointer, result: OpaquePointer?) -> ClipboardContent? {
    var error: UnsafeMutablePointer<GError>?
    guard let text = gdk_clipboard_read_text_finish(clipboard, result, &error) else {
        reportFailure(error)
        return nil
    }
    defer { g_free(text) }
    return .text(String(cString: text))
}

/// Completes an async clipboard image read and encodes the texture as PNG, logging a warning on failure.
private func finishReadingImage(of clipboard: OpaquePointer, result: OpaquePointer?) -> ClipboardContent? {
    var error: UnsafeMutablePointer<GError>?
    guard let texture = gdk_clipboard_read_texture_finish(clipboard, result, &error) else {
        reportFailure(error)
        return nil
    }
    defer { g_object_unref(UnsafeMutableRawPointer(texture)) }
    guard let bytes = gdk_texture_save_to_png_bytes(texture) else {
        return nil
    }
    defer { g_bytes_unref(bytes) }
    var length: gsize = 0
    guard let data = g_bytes_get_data(bytes, &length) else {
        return nil
    }
    return .pngImage(Data(bytes: data, count: Int(length)))
}

/// Returns a URL for `file` without consuming its reference (either a file URL or its non-local URI).
private func url(of file: OpaquePointer) -> URL? {
    if let path = g_file_get_path(file) {
        defer { g_free(path) }
        return URL(fileURLWithPath: String(cString: path))
    }
    guard let uri = g_file_get_uri(file) else {
        return nil
    }
    defer { g_free(uri) }
    return URL(string: String(cString: uri))
}

/// Logs a clipboard read failure, such as when the source application withdraws the data mid-transfer.
private func reportFailure(_ error: UnsafeMutablePointer<GError>?) {
    SDLogger.swiftDuet.warning("The clipboard can't be read: \(takeMessage(of: error) ?? "unknown error")")
}

/// `GAsyncReadyCallback` for clipboard read operations.
private func handleRead(_ source: UnsafeMutablePointer<GObject>?, _ result: OpaquePointer?, _ data: gpointer?) {
    CallbackBox<OpaquePointer?>.call(data, with: result)
}

// MARK: Writing

/// Writes `content` to the clipboard (or clears it when `nil`) on the GTK thread. Unreadable PNG data logs a warning
/// and leaves the clipboard unchanged.
private func writeClipboard(_ content: ClipboardContent?) {
    guard let clipboard = defaultClipboard() else {
        SDLogger.swiftDuet.warning("The clipboard can't be written: there's no display")
        return
    }
    switch content {
    case let .text(text):
        gdk_clipboard_set_text(clipboard, text)
    case let .pngImage(png):
        guard let texture = GTKWindow.texture(fromPNG: png) else {
            SDLogger.swiftDuet.warning("The image wasn't put in the clipboard: it can't be decoded")
            return
        }
        gdk_clipboard_set_texture(clipboard, texture)
        g_object_unref(UnsafeMutableRawPointer(texture))
    case let .files(urls):
        var files: UnsafeMutablePointer<GSList>?
        for url in urls.reversed() {
            let file = g_file_new_for_path(url.path(percentEncoded: false))
            files = g_slist_prepend(files, UnsafeMutableRawPointer(file))
        }
        // `gdk_file_list_new_from_list` takes its own references to the GFile elements.
        let list = gdk_file_list_new_from_list(files)
        g_slist_free_full(files, g_object_unref)
        var value = GValue()
        g_value_init(&value, gdk_file_list_get_type())
        g_value_take_boxed(&value, UnsafeRawPointer(list))
        gdk_clipboard_set_value(clipboard, &value)
        g_value_unset(&value)
    case nil:
        gdk_clipboard_set_content(clipboard, nil)
    }
}
