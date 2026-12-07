import CGTK
import Foundation

// MARK: - NativeClipboard

/// The clipboard on Linux: GDK's clipboard of the default display, used only on GTK's thread.
///
/// GDK reads the clipboard asynchronously, on GTK's thread, which goes on meanwhile, and the answer comes back to the
/// main actor. What GDK can make of what the clipboard offers decides what is read: a list of files, from
/// `text/uri-list` and the file managers' formats; a texture, from the images' formats; or a string, from text. A
/// texture is read back in PNG, and given in the formats that GTK offers for textures.
@MainActor
final class NativeClipboard {
    /// Creates the clipboard, which does nothing until it's used.
    init() {
    }

    /// Reads the clipboard's files if it has any, or else its content of a kind, if it has it.
    func read(_ kind: ClipboardContent.Kind) async -> ClipboardContent? {
        await withCheckedContinuation { continuation in
            GTKThread.post {
                readClipboard(kind) { content in
                    continuation.resume(returning: content)
                }
            }
        }
    }

    /// Replaces what the clipboard has with some content, or empties it.
    func write(_ content: ClipboardContent?) {
        GTKThread.post {
            writeClipboard(content)
        }
    }
}

/// The type of GLib's strings, `G_TYPE_STRING`, which C defines with a macro.
private let stringType = GType(16 << 2)

/// The clipboard of the default display, or `nil` if there's no display. On GTK's thread.
private func defaultClipboard() -> OpaquePointer? {
    gdk_display_get_default().flatMap { gdk_display_get_clipboard($0) }
}

// MARK: Reading

/// Reads the clipboard's files if it has any, or else its content of a kind, if it has it, and passes it to
/// `completion`, on GTK's thread, now or once GDK has read it.
private func readClipboard(_ kind: ClipboardContent.Kind, completion: @escaping @Sendable (ClipboardContent?) -> Void) {
    guard let clipboard = defaultClipboard() else {
        return completion(nil)
    }
    // The types that GDK can make of the formats that the clipboard offers, such as a list of files from
    // `text/uri-list`, as well as those of what the application put there itself.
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

/// The files that GDK read, or `nil`, with a warning, if it couldn't.
private func finishReadingFiles(of clipboard: OpaquePointer, result: OpaquePointer?) -> ClipboardContent? {
    var error: UnsafeMutablePointer<GError>?
    guard let value = gdk_clipboard_read_value_finish(clipboard, result, &error),
          let boxed = g_value_get_boxed(value) else {
        reportFailure(error)
        return nil
    }
    // The list is new, but its files are the value's.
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

/// The text that GDK read, or `nil`, with a warning, if it couldn't.
private func finishReadingText(of clipboard: OpaquePointer, result: OpaquePointer?) -> ClipboardContent? {
    var error: UnsafeMutablePointer<GError>?
    guard let text = gdk_clipboard_read_text_finish(clipboard, result, &error) else {
        reportFailure(error)
        return nil
    }
    defer { g_free(text) }
    return .text(String(cString: text))
}

/// The image that GDK read, in PNG, or `nil`, with a warning, if it couldn't.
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

/// The URL of a `GFile`, which it doesn't release: a file URL, or another for a file that isn't on the disk.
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

/// Logs why the clipboard couldn't be read, such as when another application stopped offering what it had.
private func reportFailure(_ error: UnsafeMutablePointer<GError>?) {
    SDLogger.swiftDuet.warning("The clipboard can't be read: \(takeMessage(of: error) ?? "unknown error")")
}

/// The `GAsyncReadyCallback` of the clipboard's reads.
private func handleRead(_ source: UnsafeMutablePointer<GObject>?, _ result: OpaquePointer?, _ data: gpointer?) {
    CallbackBox<OpaquePointer?>.call(data, with: result)
}

// MARK: Writing

/// Replaces what the clipboard has with some content, or empties it, on GTK's thread. An image that can't be decoded
/// leaves the clipboard as it was, with a warning.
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
        // The list of GDK's takes its own references to the files.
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
