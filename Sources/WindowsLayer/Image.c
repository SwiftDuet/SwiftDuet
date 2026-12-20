// Image decoding and conversion with the Windows Imaging Component, for the clipboard and the icons.

#include "Image.h"
#include <string.h>

HRESULT WLImagingFactoryCreate(IWICImagingFactory **factory) {
    return CoCreateInstance(
        &CLSID_WICImagingFactory,
        NULL,
        CLSCTX_INPROC_SERVER,
        &IID_IWICImagingFactory,
        (void **)factory
    );
}

HRESULT WLImageOpen(
    IWICImagingFactory *factory,
    const void *bytes,
    size_t length,
    const GUID *vendor,
    const GUID *container,
    WLImage *image
) {
    if (length > MAXDWORD) {
        return E_INVALIDARG;
    }
    HRESULT result = IWICImagingFactory_CreateStream(factory, &image->stream);
    if (FAILED(result)) {
        return result;
    }
    // `InitializeFromMemory` borrows `bytes` without copying or changing them.
    result = IWICStream_InitializeFromMemory(image->stream, (BYTE *)bytes, (DWORD)length);
    if (FAILED(result)) {
        return result;
    }
    result = IWICImagingFactory_CreateDecoderFromStream(
        factory,
        (IStream *)image->stream,
        vendor,
        WICDecodeMetadataCacheOnDemand,
        &image->decoder
    );
    if (FAILED(result)) {
        return result;
    }
    if (container) {
        // The decoder is the one of the image's own format, whatever the caller expects.
        GUID format;
        result = IWICBitmapDecoder_GetContainerFormat(image->decoder, &format);
        if (FAILED(result)) {
            return result;
        }
        if (!IsEqualGUID(&format, container)) {
            return WINCODEC_ERR_UNKNOWNIMAGEFORMAT;
        }
    }
    return IWICBitmapDecoder_GetFrame(image->decoder, 0, &image->frame);
}

void WLImageClose(WLImage *image) {
    if (image->frame) {
        IWICBitmapFrameDecode_Release(image->frame);
    }
    if (image->decoder) {
        IWICBitmapDecoder_Release(image->decoder);
    }
    if (image->stream) {
        IWICStream_Release(image->stream);
    }
    *image = (WLImage){0};
}

HRESULT WLImageConvert(
    IWICImagingFactory *factory,
    IWICBitmapSource *source,
    const GUID *format,
    IWICFormatConverter **converter
) {
    HRESULT result = IWICImagingFactory_CreateFormatConverter(factory, converter);
    if (FAILED(result)) {
        return result;
    }
    return IWICFormatConverter_Initialize(
        *converter,
        source,
        format,
        WICBitmapDitherTypeNone,
        NULL,
        0.0,
        WICBitmapPaletteTypeCustom
    );
}
