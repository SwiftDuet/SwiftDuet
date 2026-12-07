// The clipboard, which the hub opens on the windows' thread.
//
// Images are converted by the Windows Imaging Component: a bitmap of the clipboard's to PNG, and a PNG image to a
// bitmap, which the applications that don't read PNG, such as Paint, paste.

#include "Internal.h"
#include <shellapi.h>
#include <shlobj.h>
#include <stdlib.h>
#include <string.h>
#include <wchar.h>
#include <wincodec.h>

/// How many times the clipboard is tried, while another application holds it, and how long to wait between tries.
#define OPEN_ATTEMPTS 10
#define OPEN_PAUSE_MILLISECONDS 5

/// Bytes in memory, which must be freed.
typedef struct {
    void *bytes;
    size_t length;
} Bytes;

/// The format of PNG images, which applications register.
static UINT pngFormat(void) {
    return RegisterClipboardFormatW(L"PNG");
}

/// Opens the clipboard for the hub, which owns what it writes, trying again for a moment while another application
/// holds it.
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

/// Creates the Windows Imaging Component's factory.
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

/// Encodes an image in PNG, with an alpha channel.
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
    // The stream's memory grows as the encoder writes, and is freed with it.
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

/// What the header of a bitmap in memory says, which is needed to find its pixels.
typedef struct {
    LONG width;
    /// The number of rows, which is never negative.
    LONG height;
    /// Whether the first row is the bottom one.
    bool isBottomUp;
    /// Where the pixels start.
    size_t pixelsOffset;
    /// Whether its pixels are of 32 bits, blue, green, red and alpha, in that order.
    bool isBGRA;
    /// Whether the header says that it has no alpha channel.
    bool hasNoAlpha;
} BitmapLayout;

/// Reads the header of a bitmap in memory: a `BITMAPINFOHEADER`, or a later one, followed by its colours and pixels.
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
    // The masks of the colours follow a `BITMAPINFOHEADER`, and are part of the later headers.
    bool hasMasksAfter = header->biCompression == BI_BITFIELDS && header->biSize == sizeof(BITMAPINFOHEADER);
    const DWORD *masks = (const DWORD *)(dib + sizeof(BITMAPINFOHEADER));
    if (header->biCompression == BI_BITFIELDS && size < sizeof(BITMAPINFOHEADER) + 3 * sizeof(DWORD)) {
        return WINCODEC_ERR_BADIMAGE;
    }
    // A header with room for the alpha channel's mask, from `BITMAPV3INFOHEADER` on, has it after the three others.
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

/// Converts a bitmap of 32 bits, blue, green, red and alpha, to PNG. An alpha channel that is all zero is taken as
/// opaque.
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

/// Converts a bitmap of another kind to PNG, with WIC's decoder of BMP files, from a file made of it.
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

/// Converts a bitmap in memory to PNG.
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

/// Converts a PNG image to a bitmap with a `BITMAPV5HEADER`, of 32 bits with an alpha channel that isn't
/// premultiplied, whose first row is the bottom one, as most applications expect.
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
    // The stream doesn't copy the bytes, and lives only as long as this function.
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

/// A read of the clipboard, which the windows' thread does.
typedef struct {
    /// The kind asked for.
    WLClipboardKind wanted;
    /// The kind read.
    WLClipboardKind kind;
    /// What was read, which the caller frees.
    Bytes content;
    /// `S_OK` if something was read, `S_FALSE` if there was nothing to read, or why the read failed.
    HRESULT result;
} Reading;

/// Copies the bytes of a format of the open clipboard.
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

/// Reads the text of the open clipboard, which ends at its first zero.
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

/// Reads the image of the open clipboard in PNG, as it is or converted from a bitmap, or returns `S_FALSE`.
static HRESULT readImage(Bytes *content) {
    UINT png = pngFormat();
    if (png && IsClipboardFormatAvailable(png)) {
        return copyFormat(png, content);
    }
    // The system makes either kind of bitmap from the other.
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

/// Reads the paths of the files of the open clipboard, or returns `S_FALSE` if it has none.
static HRESULT readFiles(Bytes *content) {
    HDROP drop = GetClipboardData(CF_HDROP);
    if (!drop) {
        return WLLastResult();
    }
    UINT count = DragQueryFileW(drop, 0xFFFFFFFF, NULL, 0);
    if (count == 0) {
        return S_FALSE;
    }
    // Each path with its zero, and a zero after the last.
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

/// Reads the clipboard, on the windows' thread.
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
    // If the thread ended meanwhile, the read isn't done.
    Reading reading = {.wanted = kind, .result = E_ABORT};
    WLRun(readClipboard, &reading);
    if (reading.result == S_OK) {
        handler(context, reading.kind, reading.content.bytes, reading.content.length);
    }
    free(reading.content.bytes);
    return reading.result;
}

// Writing

/// The most formats that one content is put in the clipboard as.
#define MAXIMUM_FORMATS 2

/// A write of the clipboard, which the windows' thread does.
typedef struct {
    /// The kind of content, unless it empties the clipboard.
    WLClipboardKind kind;
    bool clears;
    /// The content's bytes, which the write frees.
    Bytes content;
} Writing;

/// A format of the clipboard and its bytes, made from the content to write.
typedef struct {
    UINT format;
    Bytes bytes;
} Representation;

/// Makes the formats that a content is put in the clipboard as.
///
/// - Returns: The result; the formats' bytes must be freed.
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
        // The format that applications read first is the first one.
        representations[(*count)++] = (Representation){.format = pngFormat(), .bytes = png};
        representations[(*count)++] = (Representation){.format = CF_DIBV5, .bytes = bitmap};
        return S_OK;
    }
    case WLClipboardFiles: {
        // The paths follow a `DROPFILES`, which says where they start and that they're in UTF-16.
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

/// Puts a format in the open clipboard, which then owns its memory.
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

/// Writes the clipboard, on the windows' thread. The content is made before the clipboard is opened, so that content
/// that can't be made leaves it as it was.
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

/// Leaves a write to the windows' thread, which takes it.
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
