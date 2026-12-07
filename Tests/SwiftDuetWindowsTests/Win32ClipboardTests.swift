@testable import SwiftDuet
import Foundation
import Testing
import WindowsLayerBindings
import WinSDK

extension WindowsTests {
    /// The clipboard on Windows, which is the user's: each test keeps what it had, and puts it back afterwards.
    ///
    /// What another application would put in the clipboard, such as a bitmap or Explorer's files, is written by
    /// ``ClipboardThread``, as is what the tests read in the system's formats.
    @MainActor
    @Suite(.serialized, .enabled(if: Session.hasScreen, "the clipboard needs a session with a screen, unlike SSH's"))
    struct Win32ClipboardTests {
        /// A PNG image of 3 by 2 pixels: transparent but for a red one at (1, 0) whose alpha is 128, and an opaque blue
        /// one at (2, 1).
        private static let png = Data(
            base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAMAAAACCAYAAACddGYaAAAAFklEQVR4nGNgYGBg+M/A0ACikcD//wAhAgN+"
                + "ySK6AgAAAABJRU5ErkJggg=="
        )!

        @Test func textIsReadAsWritten() async {
            await withClipboard { clipboard in
                clipboard.setText("Olá, 🌍")
                #expect(await clipboard.text() == "Olá, 🌍")
                #expect(await clipboard.pngImage() == nil)
                #expect(await clipboard.fileURLs() == nil)
                #expect(ClipboardThread.shared.data(UINT(CF_UNICODETEXT)) == Self.utf16("Olá, 🌍"))
            }
        }

        @Test func aTextWrittenByAnotherApplicationEndsAtItsFirstZero() async {
            await withClipboard { clipboard in
                ClipboardThread.shared.set([(UINT(CF_UNICODETEXT), Self.utf16("first") + Self.utf16("second"))])
                #expect(await clipboard.text() == "first")
            }
        }

        @Test func anImageIsWrittenInPNGAndAsABitmapWithAlpha() async throws {
            try await withClipboard { clipboard in
                clipboard.setPNGImage(Self.png)
                #expect(await clipboard.pngImage() == Self.png)
                #expect(await clipboard.text() == nil)
                #expect(ClipboardThread.shared.data(ClipboardThread.pngFormat) == Array(Self.png))
                let bitmap = try #require(Bitmap(ClipboardThread.shared.data(UINT(CF_DIBV5))))
                #expect(bitmap.width == 3 && bitmap.height == 2)
                #expect(bitmap.pixel(1, 0) == [0, 0, 255, 128])
                #expect(bitmap.pixel(2, 1) == [255, 0, 0, 255])
                #expect(bitmap.pixel(0, 0)[3] == 0)
            }
        }

        /// Paint and the screenshots write bitmaps of 32 bits whose alpha channel is all zero.
        @Test func aBitmapWithoutAlphaIsReadAsAnOpaquePNG() async throws {
            try await withClipboard { clipboard in
                let pixels: [UInt8] = [255, 0, 0, 0, 0, 255, 0, 0]
                ClipboardThread.shared.set([(UINT(CF_DIB), Self.dib(width: 2, height: 1, bitCount: 32, pixels))])
                let png = try #require(await clipboard.pngImage())
                #expect(png.starts(with: Clipboard.pngSignature))
                #expect(Self.size(ofPNG: png) == (2, 1))
                let bitmap = try await bitmap(of: png, in: clipboard)
                #expect(bitmap.pixel(0, 0) == [255, 0, 0, 255])
                #expect(bitmap.pixel(1, 0) == [0, 255, 0, 255])
            }
        }

        @Test func aBitmapWithAlphaKeepsIt() async throws {
            try await withClipboard { clipboard in
                let pixels: [UInt8] = [0, 0, 128, 128, 0, 0, 0, 0]
                ClipboardThread.shared.set([(UINT(CF_DIBV5), Self.dibV5(width: 2, height: 1, pixels))])
                let png = try #require(await clipboard.pngImage())
                let bitmap = try await bitmap(of: png, in: clipboard)
                #expect(bitmap.pixel(0, 0) == [0, 0, 128, 128])
                #expect(bitmap.pixel(1, 0) == [0, 0, 0, 0])
            }
        }

        /// A bitmap of 24 bits, whose rows are padded to 4 bytes, is converted by WIC's decoder of BMP files.
        @Test func aBitmapOfAnotherKindIsReadAsPNG() async throws {
            try await withClipboard { clipboard in
                // The bottom row first: black and white, then red and green.
                let pixels: [UInt8] = [0, 0, 0, 255, 255, 255, 0, 0, 0, 0, 255, 0, 255, 0, 0, 0]
                ClipboardThread.shared.set([(UINT(CF_DIB), Self.dib(width: 2, height: 2, bitCount: 24, pixels))])
                let png = try #require(await clipboard.pngImage())
                #expect(Self.size(ofPNG: png) == (2, 2))
                let bitmap = try await bitmap(of: png, in: clipboard)
                #expect(bitmap.pixel(0, 0) == [0, 0, 255, 255])
                #expect(bitmap.pixel(1, 0) == [0, 255, 0, 255])
                #expect(bitmap.pixel(0, 1) == [0, 0, 0, 255])
                #expect(bitmap.pixel(1, 1) == [255, 255, 255, 255])
            }
        }

        @Test func filesAreReadAsWrittenAsACopy() async {
            await withClipboard { clipboard in
                let folder = FileManager.default.temporaryDirectory
                let urls = [folder.appending(path: "a.txt"), folder.appending(path: "b c.txt")]
                clipboard.setFileURLs(urls)
                let read = await clipboard.fileURLs()
                #expect(read?.map(\.windowsPath) == urls.map(\.windowsPath))
                #expect(await clipboard.text() == nil)
                #expect(await clipboard.pngImage() == nil)
                let effect = ClipboardThread.shared.data(ClipboardThread.dropEffectFormat)
                #expect(effect == [UInt8(DROPEFFECT_COPY), 0, 0, 0])
            }
        }

        /// Explorer puts the files' names as text beside them, and an application may add an image.
        @Test func filesHideTheTextAndTheImageThatComeWithThem() async {
            await withClipboard { clipboard in
                let path = #"C:\Users\Example\a.txt"#
                ClipboardThread.shared.set([
                    (UINT(CF_HDROP), Self.dropFiles([path])),
                    (UINT(CF_UNICODETEXT), Self.utf16("a.txt")),
                    (ClipboardThread.pngFormat, Array(Self.png)),
                ])
                #expect(await clipboard.fileURLs()?.map(\.windowsPath) == [path])
                #expect(await clipboard.text() == nil)
                #expect(await clipboard.pngImage() == nil)
            }
        }

        @Test func writingReplacesWhatTheClipboardHad() async {
            await withClipboard { clipboard in
                clipboard.setFileURLs([URL(fileURLWithPath: #"C:\a.txt"#)])
                clipboard.setPNGImage(Self.png)
                #expect(await clipboard.fileURLs() == nil)
                clipboard.setText("text")
                #expect(await clipboard.pngImage() == nil)
                #expect(await clipboard.text() == "text")
            }
        }

        @Test func clearingEmptiesTheClipboard() async {
            await withClipboard { clipboard in
                clipboard.setText("text")
                clipboard.clear()
                #expect(await clipboard.text() == nil)
                #expect(ClipboardThread.shared.formatCount() == 0)
            }
        }

        @Test func anImageThatCantBeDecodedLeavesTheClipboardAsItWas() async {
            await withClipboard { clipboard in
                let problems = ProblemRecorder()
                defer { problems.stop() }
                clipboard.setText("kept")
                clipboard.setPNGImage(Data(Clipboard.pngSignature + [1, 2, 3]))
                #expect(await clipboard.text() == "kept")
                #expect(problems.messages.contains { $0.hasPrefix("The clipboard can't be written") })
            }
        }

        /// The layer tries again for a moment, and then gives up.
        @Test func aClipboardThatAnotherApplicationHoldsCantBeUsed() async {
            await withClipboard { clipboard in
                clipboard.setText("kept")
                _ = await clipboard.text()
                let problems = ProblemRecorder()
                defer { problems.stop() }
                #expect(ClipboardThread.shared.hold())
                clipboard.setText("lost")
                let read = await clipboard.text()
                ClipboardThread.shared.release()
                #expect(read == nil)
                #expect(problems.messages.contains { $0.hasPrefix("The clipboard can't be written") })
                #expect(await clipboard.text() == "kept")
            }
        }

        // MARK: Support

        /// Runs `body` with the clipboard, and then puts back what the user's had.
        private func withClipboard(_ body: (Clipboard) async throws -> Void) async rethrows {
            let saved = ClipboardThread.shared.save()
            let clipboard = Clipboard(native: NativeClipboard(), isAvailable: { true })
            do {
                try await body(clipboard)
            }
            catch {
                await restore(saved, after: clipboard)
                throw error
            }
            await restore(saved, after: clipboard)
        }

        /// Puts back what the user's clipboard had, once the writes left to the windows' thread are done: a read waits
        /// for them.
        private func restore(_ saved: [(UINT, [UInt8])], after clipboard: Clipboard) async {
            _ = await clipboard.fileURLs()
            ClipboardThread.shared.set(saved)
        }

        /// The bitmap that the layer makes of a PNG image, which it decodes.
        private func bitmap(of png: Data, in clipboard: Clipboard) async throws -> Bitmap {
            clipboard.setPNGImage(png)
            _ = await clipboard.fileURLs()
            return try #require(Bitmap(ClipboardThread.shared.data(UINT(CF_DIBV5))))
        }

        /// A text's bytes in `CF_UNICODETEXT`, with its zero.
        private static func utf16(_ text: String) -> [UInt8] {
            (Array(text.utf16) + [0]).flatMap { [UInt8(truncatingIfNeeded: $0), UInt8($0 >> 8)] }
        }

        /// The width and height of a PNG image, from its header.
        private static func size(ofPNG png: Data) -> (Int, Int) {
            let bytes = Array(png)
            let number = { (offset: Int) in bytes[offset ..< offset + 4].reduce(0) { $0 << 8 | Int($1) } }
            return (number(16), number(20))
        }

        /// A bitmap in memory, with a `BITMAPINFOHEADER`, whose rows are given from the bottom one.
        private static func dib(width: Int32, height: Int32, bitCount: UInt16, _ pixels: [UInt8]) -> [UInt8] {
            var header = BITMAPINFOHEADER()
            header.biSize = DWORD(MemoryLayout<BITMAPINFOHEADER>.size)
            header.biWidth = width
            header.biHeight = height
            header.biPlanes = 1
            header.biBitCount = bitCount
            header.biCompression = DWORD(BI_RGB)
            return withUnsafeBytes(of: header) { Array($0) } + pixels
        }

        /// A bitmap in memory, with a `BITMAPV5HEADER` that has an alpha channel, whose rows are given from the bottom
        /// one.
        private static func dibV5(width: Int32, height: Int32, _ pixels: [UInt8]) -> [UInt8] {
            var header = BITMAPV5HEADER()
            header.bV5Size = DWORD(MemoryLayout<BITMAPV5HEADER>.size)
            header.bV5Width = width
            header.bV5Height = height
            header.bV5Planes = 1
            header.bV5BitCount = 32
            header.bV5Compression = DWORD(BI_BITFIELDS)
            header.bV5RedMask = 0x00FF_0000
            header.bV5GreenMask = 0x0000_FF00
            header.bV5BlueMask = 0x0000_00FF
            header.bV5AlphaMask = 0xFF00_0000
            return withUnsafeBytes(of: header) { Array($0) } + pixels
        }

        /// Files in `CF_HDROP`, as Explorer copies them: a `DROPFILES` that says that the paths are in UTF-16, followed
        /// by them, each with its zero, and a zero after the last.
        private static func dropFiles(_ paths: [String]) -> [UInt8] {
            // pFiles, pt.x, pt.y, fNC and fWide.
            let header: [UInt32] = [20, 0, 0, 0, 1]
            // The types are written out: without them, Swift takes the paths' units for values of another type, of 8
            // bytes.
            let units: [UInt16] = paths.flatMap { path -> [UInt16] in Array(path.utf16) + [0] } + [0]
            return header.withUnsafeBytes { Array($0) } + units.withUnsafeBytes { Array($0) }
        }
    }
}

// MARK: - Bitmap

/// A bitmap of 32 bits with a `BITMAPV5HEADER`, as the layer writes it, whose first row is the bottom one.
private struct Bitmap {
    let width: Int
    let height: Int
    /// The pixels, in blue, green, red and alpha.
    private let pixels: [UInt8]

    /// Reads a bitmap, or returns `nil` if it isn't one of 32 bits with a `BITMAPV5HEADER`.
    init?(_ bytes: [UInt8]?) {
        guard let bytes, bytes.count >= MemoryLayout<BITMAPV5HEADER>.size else {
            return nil
        }
        let header = bytes.withUnsafeBytes { $0.loadUnaligned(as: BITMAPV5HEADER.self) }
        guard header.bV5Size == MemoryLayout<BITMAPV5HEADER>.size, header.bV5BitCount == 32, header.bV5Height > 0 else {
            return nil
        }
        width = Int(header.bV5Width)
        height = Int(header.bV5Height)
        pixels = Array(bytes.dropFirst(Int(header.bV5Size)))
        guard pixels.count >= width * height * 4 else {
            return nil
        }
    }

    /// The pixel at a column and a row, counted from the top, in blue, green, red and alpha.
    func pixel(_ x: Int, _ y: Int) -> [UInt8] {
        let start = ((height - 1 - y) * width + x) * 4
        return Array(pixels[start ..< start + 4])
    }
}

// MARK: - ClipboardThread

/// A thread of the tests' own, with a message-only window that owns what they put in the clipboard, as another
/// application would.
///
/// When another thread empties the clipboard, Windows sends its owner `WM_DESTROYCLIPBOARD` and waits for it, so the
/// owner must be on a thread that handles its messages, which the main thread of the tests doesn't.
private final class ClipboardThread: Sendable {
    /// The thread, which is started the first time.
    static let shared = ClipboardThread()

    /// The format of PNG images, which applications register.
    static let pngFormat = "PNG".withCString(encodedAs: UTF16.self) { RegisterClipboardFormatW($0) }

    /// The format that says whether Explorer copies or moves the files.
    static let dropEffectFormat = "Preferred DropEffect".withCString(encodedAs: UTF16.self) {
        RegisterClipboardFormatW($0)
    }

    /// The message that asks the thread to run a job.
    private static let runMessage = UINT(WM_APP)

    /// The thread's identifier.
    private let threadID: DWORD

    /// The window, by its handle's bits.
    private let owner: Int

    /// Starts the thread, and waits until it has its window and its queue of messages.
    private init() {
        let started = Started()
        let thread = Thread {
            let window = "STATIC".withCString(encodedAs: UTF16.self) { name in
                // HWND_MESSAGE, a window that is never shown and only receives messages.
                CreateWindowExW(0, name, nil, 0, 0, 0, 0, 0, HWND(bitPattern: -3), nil, GetModuleHandleW(nil), nil)
            }
            var message = MSG()
            // Makes the thread's queue, so that it takes the jobs posted from now on.
            PeekMessageW(&message, nil, 0, 0, UINT(PM_NOREMOVE))
            started.threadID = GetCurrentThreadId()
            started.owner = Int(bitPattern: window)
            started.semaphore.signal()
            while GetMessageW(&message, nil, 0, 0) {
                if message.hwnd == nil, message.message == Self.runMessage,
                   let job = UnsafeRawPointer(bitPattern: Int(message.lParam)) {
                    Unmanaged<Job>.fromOpaque(job).takeRetainedValue().run()
                }
                else {
                    TranslateMessage(&message)
                    DispatchMessageW(&message)
                }
            }
        }
        thread.start()
        started.semaphore.wait()
        threadID = started.threadID
        owner = started.owner
    }

    /// Runs `body` on the thread, and waits for it.
    func sync<T>(_ body: @escaping (HWND?) -> T) -> T {
        let owner = HWND(bitPattern: owner)
        let job = Job()
        var result: T?
        job.body = { result = body(owner) }
        let pointer = Unmanaged.passRetained(job).toOpaque()
        precondition(PostThreadMessageW(threadID, Self.runMessage, 0, LPARAM(Int(bitPattern: pointer))))
        job.done.wait()
        return result!
    }

    // MARK: Clipboard

    /// Every format of the clipboard with its bytes, but those of the system's other handles, which the system makes
    /// again from the others, such as `CF_BITMAP`.
    func save() -> [(UINT, [UInt8])] {
        sync { owner in
            guard Self.open(owner) else {
                return []
            }
            defer { CloseClipboard() }
            var formats: [(UINT, [UInt8])] = []
            var format = EnumClipboardFormats(0)
            while format != 0 {
                if Self.isMemory(format), let bytes = Self.copy(format) {
                    formats.append((format, bytes))
                }
                format = EnumClipboardFormats(format)
            }
            return formats
        }
    }

    /// Replaces what the clipboard has with formats and their bytes.
    func set(_ formats: [(UINT, [UInt8])]) {
        sync { owner in
            guard Self.open(owner) else {
                Issue.record("The tests can't open the clipboard")
                return
            }
            defer { CloseClipboard() }
            EmptyClipboard()
            for (format, bytes) in formats {
                guard let memory = GlobalAlloc(UINT(GMEM_MOVEABLE), SIZE_T(max(bytes.count, 1))) else {
                    continue
                }
                if let target = GlobalLock(memory) {
                    bytes.withUnsafeBytes { target.copyMemory(from: $0.baseAddress!, byteCount: bytes.count) }
                    GlobalUnlock(memory)
                }
                if SetClipboardData(format, memory) == nil {
                    GlobalFree(memory)
                }
            }
        }
    }

    /// The bytes of a format of the clipboard, or `nil` if it doesn't have it.
    func data(_ format: UINT) -> [UInt8]? {
        sync { owner in
            guard Self.open(owner) else {
                return nil
            }
            defer { CloseClipboard() }
            return IsClipboardFormatAvailable(format) ? Self.copy(format) : nil
        }
    }

    /// How many formats the clipboard has.
    func formatCount() -> Int {
        sync { _ in Int(CountClipboardFormats()) }
    }

    /// Opens the clipboard and keeps it open, as another application might, until ``release()``.
    func hold() -> Bool {
        sync { owner in Self.open(owner) }
    }

    /// Closes the clipboard that ``hold()`` opened.
    func release() {
        sync { _ in _ = CloseClipboard() }
    }

    /// Opens the clipboard for the window, trying again for a moment while another application holds it.
    private static func open(_ owner: HWND?) -> Bool {
        for _ in 0 ..< 50 {
            if OpenClipboard(owner) {
                return true
            }
            Sleep(10)
        }
        return false
    }

    /// Whether a format's handle is memory, as `GlobalAlloc` makes it, rather than another handle of the system's.
    private static func isMemory(_ format: UINT) -> Bool {
        let handles = [CF_BITMAP, CF_METAFILEPICT, CF_PALETTE, CF_ENHMETAFILE, CF_OWNERDISPLAY, CF_DSPBITMAP]
            + [CF_DSPMETAFILEPICT, CF_DSPENHMETAFILE]
        // The private formats' handles and the system's objects are the owner's own.
        let isPrivate = (UINT(CF_PRIVATEFIRST) ... UINT(CF_GDIOBJLAST)).contains(format)
        return !handles.map(UINT.init).contains(format) && !isPrivate
    }

    /// The bytes of a format of the open clipboard.
    private static func copy(_ format: UINT) -> [UInt8]? {
        guard let handle = GetClipboardData(format), let memory = GlobalLock(handle) else {
            return nil
        }
        defer { GlobalUnlock(handle) }
        return Array(UnsafeRawBufferPointer(start: memory, count: Int(GlobalSize(handle))))
    }
}

/// What the thread gives its creator when it has started.
private final class Started: @unchecked Sendable {
    let semaphore = DispatchSemaphore(value: 0)
    var threadID: DWORD = 0
    var owner = 0
}

/// Something to run on ``ClipboardThread``, whose caller waits for it.
private final class Job: @unchecked Sendable {
    var body: () -> Void = {
    }

    let done = DispatchSemaphore(value: 0)

    /// Runs the job, and lets its caller go on.
    func run() {
        body()
        done.signal()
    }
}
