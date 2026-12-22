// Helpers for the Windows Runtime's classes, called through their C interfaces.

#ifndef WINDOWSLAYER_RUNTIME_H
#define WINDOWSLAYER_RUNTIME_H

#include "Internal.h"
#include <roapi.h>
#include <winstring.h>

/// Releases the COM object in `object`, unless it's `NULL`.
#define WL_RELEASE(object)                     \
    do {                                       \
        if (object) {                          \
            (object)->lpVtbl->Release(object); \
        }                                      \
    } while (0)

/// Makes a Windows Runtime string with a copy of `text`, to be freed with `WindowsDeleteString`, which takes `NULL`.
HRESULT WLMakeString(const wchar_t *text, HSTRING *string);

/// Gets the object with the static methods of the Windows Runtime class `name`.
HRESULT WLGetFactory(const wchar_t *name, REFIID identifier, void **factory);

/// Makes an object of the Windows Runtime class `name`, with its default initialiser.
HRESULT WLMakeObject(const wchar_t *name, REFIID identifier, void **object);

#endif
