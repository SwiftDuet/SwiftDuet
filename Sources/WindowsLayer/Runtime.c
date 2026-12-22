#include "Runtime.h"
#include <wchar.h>

#pragma comment(lib, "runtimeobject")

HRESULT WLMakeString(const wchar_t *text, HSTRING *string) {
    return WindowsCreateString(text, (UINT32)wcslen(text), string);
}

HRESULT WLGetFactory(const wchar_t *name, REFIID identifier, void **factory) {
    HSTRING string = NULL;
    HRESULT result = WLMakeString(name, &string);
    if (SUCCEEDED(result)) {
        result = RoGetActivationFactory(string, identifier, factory);
    }
    WindowsDeleteString(string);
    return result;
}

HRESULT WLMakeObject(const wchar_t *name, REFIID identifier, void **object) {
    HSTRING string = NULL;
    IInspectable *instance = NULL;
    HRESULT result = WLMakeString(name, &string);
    if (SUCCEEDED(result)) {
        result = RoActivateInstance(string, &instance);
    }
    if (SUCCEEDED(result)) {
        result = instance->lpVtbl->QueryInterface(instance, identifier, object);
    }
    WL_RELEASE(instance);
    WindowsDeleteString(string);
    return result;
}
