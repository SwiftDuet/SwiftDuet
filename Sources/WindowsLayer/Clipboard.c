// Clipboard access via the hub window on the windows thread.
//
// Images are converted using the Windows Imaging Component: clipboard DIBs (`CF_DIBV5`/`CF_DIB`) are decoded to PNG,
// and PNG images are converted to `BITMAPV5HEADER` DIBs so applications that do not support PNG (such as Paint) can
// still paste them.

#include "Internal.h"
#include <shellapi.h>
#include <shlobj.h>
#include <stdlib.h>
#include <string.h>
#include <wchar.h>
#include <wincodec.h>

/// Retry count and delay when another application holds the clipboard lock.
#define OPEN_ATTEMPTS 10
#define OPEN_PAUSE_MILLISECONDS 5

/// Heap-allocated byte buffer (caller must `free(bytes)`).
typedef struct {
    void *bytes;
    size_t length;
} Bytes;

/// Returns the registered `"PNG"` clipboard format identifier.
static UINT pngFormat(void) {
    return RegisterClipboardFormatW(L"PNG");
}

/// Opens the clipboard owned by the hub window, retrying briefly if another process holds it.
static HRESULT openClipboard(void) {
    HRESULT result = E_FAIL;
    for (int attempt = 0; attempt < OPEN_ATTEMPTS; attempt++) {
        if (OpenClipboard(WLHub())) {
            return S_OK;
        }
        result = WLLastResult();
        Sleep(OPEN_PAUSE_MILLISECONDS);
    }
    return result;
}

/// Creates a Windows Imaging Component factory.
static HRESULT makeFactory(IWICImagingFactory **factory) {
    return CoCreateInstance(
        &CLSID_WICImagingFactory,
        NULL,
        CLSCTX_INPROC_SERVER,
        &IID_IWICImagingFactory,
        (void **)factory
    );
}

// PNG

/// Encodes `source` as a 32-bit BGRA PNG into `png`.
static HRESULT encodePNG(IWICImagingFactory *factory, IWICBitmapSource *source, Bytes *png) {
    IWICFormatConverter *converter = NULL;
    IStream *stream = NULL;
    IWICBitmapEncoder *encoder = NULL;
    IWICBitmapFrameEncode *frame = NULL;
    IPropertyBag2 *options = NULL;
    HRESULT result = IWICImagingFactory_CreateFormatConverter(factory, &converter);
    if (FAILED(result)) {
        goto finish;
    }
    result = IWICFormatConverter_Initialize(
        converter,
        source,
        &GUID_WICPixelFormat32bppBGRA,
        WICBitmapDitherTypeNone,
        NULL,
        0.0,
        WICBitmapPaletteTypeCustom
    );
    if (FAILED(result)) {
        goto finish;
    }
    UINT width = 0;
    UINT height = 0;
    result = IWICFormatConverter_GetSize(converter, &width, &height);
    if (FAILED(result)) {
        goto finish;
    }
    // `CreateStreamOnHGlobal(..., TRUE, ...)` owns and frees the underlying HGLOBAL when the stream is released.
    result = CreateStreamOnHGlobal(NULL, TRUE, &stream);
    if (FAILED(result)) {
        goto finish;
    }
    result = IWICImagingFactory_CreateEncoder(factory, &GUID_ContainerFormatPng, NULL, &encoder);
    if (FAILED(result)) {
        goto finish;
    }
    result = IWICBitmapEncoder_Initialize(encoder, stream, WICBitmapEncoderNoCache);
    if (FAILED(result)) {
        goto finish;
    }
    result = IWICBitmapEncoder_CreateNewFrame(encoder, &frame, &options);
    if (FAILED(result)) {
        goto finish;
    }
    result = IWICBitmapFrameEncode_Initialize(frame, options);
    if (FAILED(result)) {
        goto finish;
    }
    result = IWICBitmapFrameEncode_SetSize(frame, width, height);
    if (FAILED(result)) {
        goto finish;
    }
    WICPixelFormatGUID format = GUID_WICPixelFormat32bppBGRA;
    result = IWICBitmapFrameEncode_SetPixelFormat(frame, &format);
    if (FAILED(result)) {
        goto finish;
    }
    result = IWICBitmapFrameEncode_WriteSource(frame, (IWICBitmapSource *)converter, NULL);
    if (FAILED(result)) {
        goto finish;
    }
    result = IWICBitmapFrameEncode_Commit(frame);
    if (FAILED(result)) {
        goto finish;
    }
    result = IWICBitmapEncoder_Commit(encoder);
    if (FAILED(result)) {
        goto finish;
    }
    STATSTG status;
    result = IStream_Stat(stream, &status, STATFLAG_NONAME);
    if (FAILED(result)) {
        goto finish;
    }
    HGLOBAL memory = NULL;
    result = GetHGlobalFromStream(stream, &memory);
    if (FAILED(result)) {
        goto finish;
    }
    const void *encoded = GlobalLock(memory);
    if (!encoded) {
        result = WLLastResult();
        goto finish;
    }
    png->length = (size_t)status.cbSize.QuadPart;
    png->bytes = WLAllocate(png->length);
    memcpy(png->bytes, encoded, png->length);
    GlobalUnlock(memory);
finish:
    if (options) {
        IPropertyBag2_Release(options);
    }
    if (frame) {
        IWICBitmapFrameEncode_Release(frame);
    }
    if (encoder) {
        IWICBitmapEncoder_Release(encoder);
    }
    if (stream) {
        IStream_Release(stream);
    }
    if (converter) {
        IWICFormatConverter_Release(converter);
    }
    return result;
}

// Bitmaps

/// Parsed metadata from an in-memory DIB header.
typedef struct {
    LONG width;
    /// Non-negative row count.
    LONG height;
    /// Whether rows are stored bottom-to-top (`biHeight > 0`).
    bool isBottomUp;
    /// Byte offset from the start of the DIB to the pixel data.
    size_t pixelsOffset;
    /// Whether pixels are 32-bit BGRA (`BI_RGB` or standard `BI_BITFIELDS` masks).
    bool isBGRA;
    /// Whether the header specifies a zero alpha mask (`BI_BITFIELDS` with `masks[3] == 0`).
    bool hasNoAlpha;
} BitmapLayout;

/// Parses a DIB header (`BITMAPINFOHEADER` or later) to locate its pixel buffer and colour format.
static HRESULT readLayout(const BYTE *dib, size_t size, BitmapLayout *layout) {
    const BITMAPINFOHEADER *header = (const BITMAPINFOHEADER *)dib;
    if (size < sizeof(BITMAPINFOHEADER) || header->biSize < sizeof(BITMAPINFOHEADER) || header->biSize > size) {
        return WINCODEC_ERR_BADIMAGE;
    }
    layout->width = header->biWidth;
    layout->height = header->biHeight < 0 ? -header->biHeight : header->biHeight;
    layout->isBottomUp = header->biHeight > 0;
    if (layout->width <= 0 || layout->height <= 0) {
        return WINCODEC_ERR_BADIMAGE;
    }
    // `BITMAPINFOHEADER` places colour masks immediately after the header; later versions embed them inside `biSize`.
    bool hasMasksAfter = header->biCompression == BI_BITFIELDS && header->biSize == sizeof(BITMAPINFOHEADER);
    const DWORD *masks = (const DWORD *)(dib + sizeof(BITMAPINFOHEADER));
    if (header->biCompression == BI_BITFIELDS && size < sizeof(BITMAPINFOHEADER) + 3 * sizeof(DWORD)) {
        return WINCODEC_ERR_BADIMAGE;
    }
    // `BITMAPV3INFOHEADER` and later include a fourth `DWORD` mask for the alpha channel.
    bool hasAlphaMask = header->biSize >= sizeof(BITMAPINFOHEADER) + 4 * sizeof(DWORD);
    size_t colours = header->biClrUsed;
    if (colours == 0 && header->biBitCount <= 8) {
        colours = (size_t)1 << header->biBitCount;
    }
    layout->pixelsOffset = header->biSize + (hasMasksAfter ? 3 * sizeof(DWORD) : 0) + colours * sizeof(RGBQUAD);
    layout->isBGRA = header->biBitCount == 32
        && (header->biCompression == BI_RGB
            || (header->biCompression == BI_BITFIELDS && masks[0] == 0x00FF0000 && masks[1] == 0x0000FF00
                && masks[2] == 0x000000FF));
    layout->hasNoAlpha = header->biCompression == BI_BITFIELDS && hasAlphaMask && masks[3] == 0;
    return S_OK;
}

/// Converts a 32-bit BGRA DIB to PNG. An all-zero alpha channel is treated as opaque.
static HRESULT pngFromBGRA(IWICImagingFactory *factory, const BYTE *dib, size_t size, BitmapLayout layout, Bytes *png) {
    size_t stride = (size_t)layout.width * 4;
    size_t rows = (size_t)layout.height;
    if (layout.pixelsOffset > size || (size - layout.pixelsOffset) / stride < rows || stride * rows > MAXUINT) {
        return WINCODEC_ERR_BADIMAGE;
    }
    BYTE *pixels = WLAllocate(stride * rows);
    const BYTE *source = dib + layout.pixelsOffset;
    for (size_t row = 0; row < rows; row++) {
        size_t sourceRow = layout.isBottomUp ? rows - 1 - row : row;
        memcpy(pixels + row * stride, source + sourceRow * stride, stride);
    }
    bool isOpaque = layout.hasNoAlpha;
    if (!isOpaque) {
        isOpaque = true;
        for (size_t index = 3; index < stride * rows; index += 4) {
            if (pixels[index] != 0) {
                isOpaque = false;
                break;
            }
        }
    }
    if (isOpaque) {
        for (size_t index = 3; index < stride * rows; index += 4) {
            pixels[index] = 0xFF;
        }
    }
    IWICBitmap *bitmap = NULL;
    HRESULT result = IWICImagingFactory_CreateBitmapFromMemory(
        factory,
        (UINT)layout.width,
        (UINT)layout.height,
        &GUID_WICPixelFormat32bppBGRA,
        (UINT)stride,
        (UINT)(stride * rows),
        pixels,
        &bitmap
    );
    if (SUCCEEDED(result)) {
        result = encodePNG(factory, (IWICBitmapSource *)bitmap, png);
        IWICBitmap_Release(bitmap);
    }
    free(pixels);
    return result;
}

/// Converts a non-BGRA DIB to PNG by prepending a `BITMAPFILEHEADER` and decoding via WIC's BMP decoder.
static HRESULT pngFromOtherBitmap(
    IWICImagingFactory *factory,
    const BYTE *dib,
    size_t size,
    BitmapLayout layout,
    Bytes *png
) {
    size_t fileSize = sizeof(BITMAPFILEHEADER) + size;
    if (fileSize > MAXDWORD || layout.pixelsOffset > size) {
        return WINCODEC_ERR_BADIMAGE;
    }
    BYTE *file = WLAllocate(fileSize);
    BITMAPFILEHEADER header = {
        .bfType = 0x4D42,
        .bfSize = (DWORD)fileSize,
        .bfOffBits = (DWORD)(sizeof(BITMAPFILEHEADER) + layout.pixelsOffset),
    };
    memcpy(file, &header, sizeof(header));
    memcpy(file + sizeof(header), dib, size);
    IWICStream *stream = NULL;
    IWICBitmapDecoder *decoder = NULL;
    IWICBitmapFrameDecode *frame = NULL;
    HRESULT result = IWICImagingFactory_CreateStream(factory, &stream);
    if (FAILED(result)) {
        goto finish;
    }
    result = IWICStream_InitializeFromMemory(stream, file, (DWORD)fileSize);
    if (FAILED(result)) {
        goto finish;
    }
    result = IWICImagingFactory_CreateDecoderFromStream(
        factory,
        (IStream *)stream,
        &GUID_VendorMicrosoft,
        WICDecodeMetadataCacheOnDemand,
        &decoder
    );
    if (FAILED(result)) {
        goto finish;
    }
    result = IWICBitmapDecoder_GetFrame(decoder, 0, &frame);
    if (FAILED(result)) {
        goto finish;
    }
    result = encodePNG(factory, (IWICBitmapSource *)frame, png);
finish:
    if (frame) {
        IWICBitmapFrameDecode_Release(frame);
    }
    if (decoder) {
        IWICBitmapDecoder_Release(decoder);
    }
    if (stream) {
        IWICStream_Release(stream);
    }
    free(file);
    return result;
}

/// Converts an in-memory DIB (`CF_DIB` or `CF_DIBV5`) to PNG.
static HRESULT pngFromBitmap(const BYTE *dib, size_t size, Bytes *png) {
    BitmapLayout layout;
    HRESULT result = readLayout(dib, size, &layout);
    if (FAILED(result)) {
        return result;
    }
    IWICImagingFactory *factory = NULL;
    result = makeFactory(&factory);
    if (FAILED(result)) {
        return result;
    }
    result = layout.isBGRA ? pngFromBGRA(factory, dib, size, layout, png)
                           : pngFromOtherBitmap(factory, dib, size, layout, png);
    IWICImagingFactory_Release(factory);
    return result;
}

/// Decodes a PNG image into a bottom-up 32-bit non-premultiplied `BITMAPV5HEADER` DIB for maximum app compatibility.
static HRESULT bitmapFromPNG(const BYTE *png, size_t length, Bytes *dib) {
    if (length > MAXDWORD) {
        return E_INVALIDARG;
    }
    IWICImagingFactory *factory = NULL;
    IWICStream *stream = NULL;
    IWICBitmapDecoder *decoder = NULL;
    IWICBitmapFrameDecode *frame = NULL;
    IWICFormatConverter *converter = NULL;
    BYTE *pixels = NULL;
    HRESULT result = makeFactory(&factory);
    if (FAILED(result)) {
        goto finish;
    }
    result = IWICImagingFactory_CreateStream(factory, &stream);
    if (FAILED(result)) {
        goto finish;
    }
    // `InitializeFromMemory` borrows `png` without copying; `png` remains valid for the duration of this call.
    result = IWICStream_InitializeFromMemory(stream, (BYTE *)png, (DWORD)length);
    if (FAILED(result)) {
        goto finish;
    }
    result = IWICImagingFactory_CreateDecoderFromStream(
        factory,
        (IStream *)stream,
        NULL,
        WICDecodeMetadataCacheOnDemand,
        &decoder
    );
    if (FAILED(result)) {
        goto finish;
    }
    GUID format;
    result = IWICBitmapDecoder_GetContainerFormat(decoder, &format);
    if (FAILED(result)) {
        goto finish;
    }
    if (!IsEqualGUID(&format, &GUID_ContainerFormatPng)) {
        result = WINCODEC_ERR_UNKNOWNIMAGEFORMAT;
        goto finish;
    }
    result = IWICBitmapDecoder_GetFrame(decoder, 0, &frame);
    if (FAILED(result)) {
        goto finish;
    }
    result = IWICImagingFactory_CreateFormatConverter(factory, &converter);
    if (FAILED(result)) {
        goto finish;
    }
    result = IWICFormatConverter_Initialize(
        converter,
        (IWICBitmapSource *)frame,
        &GUID_WICPixelFormat32bppBGRA,
        WICBitmapDitherTypeNone,
        NULL,
        0.0,
        WICBitmapPaletteTypeCustom
    );
    if (FAILED(result)) {
        goto finish;
    }
    UINT width = 0;
    UINT height = 0;
    result = IWICFormatConverter_GetSize(converter, &width, &height);
    if (FAILED(result)) {
        goto finish;
    }
    size_t stride = (size_t)width * 4;
    if (width == 0 || height == 0 || width > MAXLONG || height > MAXLONG || stride * height > MAXUINT) {
        result = WINCODEC_ERR_BADIMAGE;
        goto finish;
    }
    size_t pixelsSize = stride * height;
    pixels = WLAllocate(pixelsSize);
    result = IWICFormatConverter_CopyPixels(converter, NULL, (UINT)stride, (UINT)pixelsSize, pixels);
    if (FAILED(result)) {
        goto finish;
    }
    dib->length = sizeof(BITMAPV5HEADER) + pixelsSize;
    dib->bytes = WLAllocate(dib->length);
    BITMAPV5HEADER header = {
        .bV5Size = sizeof(BITMAPV5HEADER),
        .bV5Width = (LONG)width,
        .bV5Height = (LONG)height,
        .bV5Planes = 1,
        .bV5BitCount = 32,
        .bV5Compression = BI_BITFIELDS,
        .bV5SizeImage = (DWORD)pixelsSize,
        .bV5RedMask = 0x00FF0000,
        .bV5GreenMask = 0x0000FF00,
        .bV5BlueMask = 0x000000FF,
        .bV5AlphaMask = 0xFF000000,
        .bV5CSType = LCS_sRGB,
        .bV5Intent = LCS_GM_IMAGES,
    };
    memcpy(dib->bytes, &header, sizeof(header));
    BYTE *rows = (BYTE *)dib->bytes + sizeof(header);
    for (size_t row = 0; row < height; row++) {
        memcpy(rows + (height - 1 - row) * stride, pixels + row * stride, stride);
    }
finish:
    free(pixels);
    if (converter) {
        IWICFormatConverter_Release(converter);
    }
    if (frame) {
        IWICBitmapFrameDecode_Release(frame);
    }
    if (decoder) {
        IWICBitmapDecoder_Release(decoder);
    }
    if (stream) {
        IWICStream_Release(stream);
    }
    if (factory) {
        IWICImagingFactory_Release(factory);
    }
    return result;
}

// Reading

/// Synchronous clipboard read request executed on the windows thread.
typedef struct {
    /// Requested clipboard format kind (used unless files are present).
    WLClipboardKind wanted;
    /// Actual kind read from the clipboard.
    WLClipboardKind kind;
    /// Heap-allocated result buffer (freed by the caller).
    Bytes content;
    /// `S_OK` on success, `S_FALSE` if no matching data is available, or an error `HRESULT`.
    HRESULT result;
} Reading;

/// Copies raw bytes from `format` on the currently open clipboard.
static HRESULT copyFormat(UINT format, Bytes *content) {
    HANDLE handle = GetClipboardData(format);
    if (!handle) {
        return WLLastResult();
    }
    const void *memory = GlobalLock(handle);
    if (!memory) {
        return WLLastResult();
    }
    content->length = GlobalSize(handle);
    content->bytes = WLAllocate(content->length > 0 ? content->length : 1);
    memcpy(content->bytes, memory, content->length);
    GlobalUnlock(handle);
    return S_OK;
}

/// Reads null-terminated UTF-16 text from the open clipboard.
static HRESULT readText(Bytes *content) {
    Bytes copy = {0};
    HRESULT result = copyFormat(CF_UNICODETEXT, &copy);
    if (FAILED(result)) {
        return result;
    }
    size_t length = wcsnlen(copy.bytes, copy.length / sizeof(wchar_t));
    wchar_t *text = WLAllocate((length + 1) * sizeof(wchar_t));
    memcpy(text, copy.bytes, length * sizeof(wchar_t));
    free(copy.bytes);
    content->bytes = text;
    content->length = (length + 1) * sizeof(wchar_t);
    return S_OK;
}

/// Reads an image from the open clipboard as PNG (directly or converted from a DIB), or returns `S_FALSE`.
static HRESULT readImage(Bytes *content) {
    UINT png = pngFormat();
    if (png && IsClipboardFormatAvailable(png)) {
        return copyFormat(png, content);
    }
    // Windows synthesises `CF_DIBV5` and `CF_DIB` from each other automatically.
    UINT bitmapFormat = IsClipboardFormatAvailable(CF_DIBV5) ? CF_DIBV5 : CF_DIB;
    if (!IsClipboardFormatAvailable(bitmapFormat)) {
        return S_FALSE;
    }
    Bytes bitmap = {0};
    HRESULT result = copyFormat(bitmapFormat, &bitmap);
    if (SUCCEEDED(result)) {
        result = pngFromBitmap(bitmap.bytes, bitmap.length, content);
    }
    free(bitmap.bytes);
    return result;
}

/// Reads `CF_HDROP` file paths from the open clipboard (double-null-terminated UTF-16), or returns `S_FALSE` if empty.
static HRESULT readFiles(Bytes *content) {
    HDROP drop = GetClipboardData(CF_HDROP);
    if (!drop) {
        return WLLastResult();
    }
    UINT count = DragQueryFileW(drop, 0xFFFFFFFF, NULL, 0);
    if (count == 0) {
        return S_FALSE;
    }
    // Reserve space for each null-terminated path plus a final trailing null terminator.
    size_t total = 1;
    for (UINT index = 0; index < count; index++) {
        total += DragQueryFileW(drop, index, NULL, 0) + 1;
    }
    wchar_t *paths = WLAllocate(total * sizeof(wchar_t));
    size_t offset = 0;
    for (UINT index = 0; index < count; index++) {
        UINT length = DragQueryFileW(drop, index, paths + offset, (UINT)(total - offset));
        offset += length + 1;
    }
    content->bytes = paths;
    content->length = total * sizeof(wchar_t);
    return S_OK;
}

/// Performs the clipboard read on the windows thread.
static void readClipboard(void *payload) {
    Reading *reading = payload;
    HRESULT result = openClipboard();
    if (FAILED(result)) {
        reading->result = result;
        return;
    }
    if (IsClipboardFormatAvailable(CF_HDROP)) {
        reading->kind = WLClipboardFiles;
        result = readFiles(&reading->content);
    }
    else {
        reading->kind = reading->wanted;
        switch (reading->wanted) {
        case WLClipboardText:
            result = IsClipboardFormatAvailable(CF_UNICODETEXT) ? readText(&reading->content) : S_FALSE;
            break;
        case WLClipboardImage:
            result = readImage(&reading->content);
            break;
        case WLClipboardFiles:
            result = S_FALSE;
            break;
        }
    }
    CloseClipboard();
    reading->result = result;
}

WLResult WLClipboardRead(WLClipboardKind kind, WLClipboardHandler handler, void *context) {
    HRESULT result = WLStart();
    if (FAILED(result)) {
        return result;
    }
    // Remains `E_ABORT` if the windows thread stops before running `readClipboard`.
    Reading reading = {.wanted = kind, .result = E_ABORT};
    WLRun(readClipboard, &reading);
    if (reading.result == S_OK) {
        handler(context, reading.kind, reading.content.bytes, reading.content.length);
    }
    free(reading.content.bytes);
    return reading.result;
}

// Writing

/// Maximum number of clipboard formats written for a single operation.
#define MAXIMUM_FORMATS 2

/// Asynchronous clipboard write or clear request executed on the windows thread.
typedef struct {
    /// Content kind (ignored when `clears` is `true`).
    WLClipboardKind kind;
    bool clears;
    /// Copied payload bytes (freed by `writeClipboard`).
    Bytes content;
} Writing;

/// A prepared clipboard format and its serialised payload.
typedef struct {
    UINT format;
    Bytes bytes;
} Representation;

/// Builds the clipboard format payloads for `writing` (`representations[i].bytes.bytes` must be freed by the caller).
static HRESULT makeRepresentations(const Writing *writing, Representation *representations, size_t *count) {
    *count = 0;
    switch (writing->kind) {
    case WLClipboardText: {
        Bytes text = {.bytes = WLAllocate(writing->content.length), .length = writing->content.length};
        memcpy(text.bytes, writing->content.bytes, text.length);
        representations[(*count)++] = (Representation){.format = CF_UNICODETEXT, .bytes = text};
        return S_OK;
    }
    case WLClipboardImage: {
        Bytes bitmap = {0};
        HRESULT result = bitmapFromPNG(writing->content.bytes, writing->content.length, &bitmap);
        if (FAILED(result)) {
            return result;
        }
        Bytes png = {.bytes = WLAllocate(writing->content.length), .length = writing->content.length};
        memcpy(png.bytes, writing->content.bytes, png.length);
        // Register PNG first so apps that check formats in order prefer it over the fallback DIB.
        representations[(*count)++] = (Representation){.format = pngFormat(), .bytes = png};
        representations[(*count)++] = (Representation){.format = CF_DIBV5, .bytes = bitmap};
        return S_OK;
    }
    case WLClipboardFiles: {
        // `CF_HDROP` stores a `DROPFILES` header followed by double-null-terminated UTF-16 paths.
        Bytes drop = {.length = sizeof(DROPFILES) + writing->content.length};
        drop.bytes = WLAllocate(drop.length);
        DROPFILES header = {.pFiles = sizeof(DROPFILES), .fWide = TRUE};
        memcpy(drop.bytes, &header, sizeof(header));
        memcpy((BYTE *)drop.bytes + sizeof(header), writing->content.bytes, writing->content.length);
        Bytes effect = {.bytes = WLAllocate(sizeof(DWORD)), .length = sizeof(DWORD)};
        *(DWORD *)effect.bytes = DROPEFFECT_COPY;
        representations[(*count)++] = (Representation){.format = CF_HDROP, .bytes = drop};
        representations[(*count)++] = (Representation){
            .format = RegisterClipboardFormatW(L"Preferred DropEffect"),
            .bytes = effect,
        };
        return S_OK;
    }
    }
    return E_INVALIDARG;
}

/// Allocates global memory and places `representation` onto the open clipboard (Windows takes ownership of the HGLOBAL).
static HRESULT putFormat(const Representation *representation) {
    if (representation->format == 0) {
        return WLLastResult();
    }
    HGLOBAL memory = GlobalAlloc(GMEM_MOVEABLE, representation->bytes.length > 0 ? representation->bytes.length : 1);
    if (!memory) {
        return WLLastResult();
    }
    void *bytes = GlobalLock(memory);
    if (!bytes) {
        HRESULT result = WLLastResult();
        GlobalFree(memory);
        return result;
    }
    memcpy(bytes, representation->bytes.bytes, representation->bytes.length);
    GlobalUnlock(memory);
    if (!SetClipboardData(representation->format, memory)) {
        HRESULT result = WLLastResult();
        GlobalFree(memory);
        return result;
    }
    return S_OK;
}

/// Performs a clipboard write or clear on the windows thread. Formats are built before opening the clipboard so
/// conversion failures leave the previous clipboard contents intact.
static void writeClipboard(void *payload) {
    Writing *writing = payload;
    Representation representations[MAXIMUM_FORMATS];
    size_t count = 0;
    HRESULT result = writing->clears ? S_OK : makeRepresentations(writing, representations, &count);
    if (SUCCEEDED(result)) {
        result = openClipboard();
        if (SUCCEEDED(result)) {
            if (!EmptyClipboard()) {
                result = WLLastResult();
            }
            for (size_t index = 0; index < count && SUCCEEDED(result); index++) {
                result = putFormat(&representations[index]);
            }
            CloseClipboard();
        }
    }
    if (FAILED(result)) {
        WLReport(
            WLProblemWarning,
            writing->clears ? L"The clipboard can't be emptied: 0x%08X" : L"The clipboard can't be written: 0x%08X",
            (unsigned)result
        );
    }
    for (size_t index = 0; index < count; index++) {
        free(representations[index].bytes.bytes);
    }
    free(writing->content.bytes);
    free(writing);
}

/// Posts `writing` to the windows thread (taking ownership of `writing` and its buffer).
static void post(Writing *writing) {
    HRESULT result = WLStart();
    if (FAILED(result)) {
        WLReport(WLProblemWarning, L"The clipboard can't be written: 0x%08X", (unsigned)result);
        free(writing->content.bytes);
        free(writing);
        return;
    }
    WLPost(writeClipboard, writing);
}

void WLClipboardWrite(WLClipboardKind kind, const void *bytes, size_t length) {
    Writing *writing = WLNew(Writing);
    writing->kind = kind;
    writing->content.length = length;
    writing->content.bytes = WLAllocate(length > 0 ? length : 1);
    memcpy(writing->content.bytes, bytes, length);
    post(writing);
}

void WLClipboardClear(void) {
    Writing *writing = WLNew(Writing);
    writing->clears = true;
    post(writing);
}
