// Image decoding and conversion with the Windows Imaging Component, for the clipboard and the icons.

#ifndef WINDOWSLAYER_IMAGE_H
#define WINDOWSLAYER_IMAGE_H

#include "Internal.h"
#include <wincodec.h>

/// An image opened from memory by ``WLImageOpen``. Must be closed with ``WLImageClose``.
typedef struct {
    IWICStream *stream;
    IWICBitmapDecoder *decoder;
    /// First frame of the image.
    IWICBitmapFrameDecode *frame;
} WLImage;

/// Creates a Windows Imaging Component factory (caller must release).
HRESULT WLImagingFactoryCreate(IWICImagingFactory **factory);

/// Opens the first frame of the encoded image in `bytes`, which aren't copied, so they must outlive `image`. `image`
/// must be zero-initialised, and closed even if opening fails.
///
/// - Parameters:
///   - vendor: Preferred vendor of the decoder, or `NULL` for any.
///   - container: Required container format, or `NULL` for any; an image of another format isn't opened.
HRESULT WLImageOpen(
    IWICImagingFactory *factory,
    const void *bytes,
    size_t length,
    const GUID *vendor,
    const GUID *container,
    WLImage *image
);

/// Releases what `image` holds.
void WLImageClose(WLImage *image);

/// Creates a converter of `source`'s pixels to `format` (caller must release it, even on failure if not `NULL`).
HRESULT WLImageConvert(
    IWICImagingFactory *factory,
    IWICBitmapSource *source,
    const GUID *format,
    IWICFormatConverter **converter
);

#endif
