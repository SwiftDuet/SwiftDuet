// Windows Registry access under `HKEY_CURRENT_USER`, and reading of `HKEY_CLASSES_ROOT`.

#include "Internal.h"

/// Returns `true` if `type` corresponds to a supported ``WLRegistryType``.
static bool isKnownType(DWORD type) {
    switch (type) {
    case REG_SZ:
    case REG_EXPAND_SZ:
    case REG_BINARY:
    case REG_DWORD:
    case REG_MULTI_SZ:
    case REG_QWORD:
        return true;
    default:
        return false;
    }
}

WLResult WLReadRegistryValues(const uint16_t *path, WLRegistryValueHandler handler, void *context) {
    HKEY key;
    LSTATUS status = RegOpenKeyExW(HKEY_CURRENT_USER, path, 0, KEY_QUERY_VALUE, &key);
    if (status != ERROR_SUCCESS) {
        return HRESULT_FROM_WIN32(status);
    }
    // Query value count, longest value name length (excluding null terminator), and largest value data size.
    DWORD count = 0;
    DWORD nameCapacity = 0;
    DWORD dataCapacity = 0;
    status = RegQueryInfoKeyW(key, NULL, NULL, NULL, NULL, NULL, NULL, &count, &nameCapacity, &dataCapacity, NULL, NULL);
    if (status != ERROR_SUCCESS) {
        RegCloseKey(key);
        return HRESULT_FROM_WIN32(status);
    }
    nameCapacity += 1;
    wchar_t *name = WLAllocate(nameCapacity * sizeof(wchar_t));
    BYTE *data = WLAllocate(dataCapacity > 0 ? dataCapacity : 1);
    for (DWORD index = 0; index < count; index++) {
        DWORD nameLength = nameCapacity;
        DWORD type = REG_NONE;
        DWORD length = dataCapacity;
        status = RegEnumValueW(key, index, name, &nameLength, NULL, &type, data, &length);
        if (status == ERROR_NO_MORE_ITEMS) {
            // Another process deleted values during enumeration.
            break;
        }
        if (status != ERROR_SUCCESS) {
            // Another process grew the value name or data beyond the queried buffer size.
            WLReport(
                WLProblemWarning,
                L"The registry value %ls of %ls can't be read: 0x%08X",
                name,
                path,
                (unsigned)status
            );
            continue;
        }
        if (isKnownType(type)) {
            handler(context, name, (WLRegistryType)type, data, length);
        }
    }
    free(name);
    free(data);
    RegCloseKey(key);
    return S_OK;
}

WLResult WLWriteRegistryValue(
    const uint16_t *path,
    const uint16_t *name,
    WLRegistryType type,
    const void *bytes,
    size_t length
) {
    if (length > MAXDWORD) {
        return E_INVALIDARG;
    }
    HKEY key;
    LSTATUS status = RegCreateKeyExW(HKEY_CURRENT_USER, path, 0, NULL, 0, KEY_SET_VALUE, NULL, &key, NULL);
    if (status != ERROR_SUCCESS) {
        return HRESULT_FROM_WIN32(status);
    }
    // Pass a valid non-null dummy pointer when `bytes` is `NULL` for empty payloads.
    static const BYTE nothing = 0;
    status = RegSetValueExW(key, name, 0, (DWORD)type, bytes ? bytes : &nothing, (DWORD)length);
    RegCloseKey(key);
    return HRESULT_FROM_WIN32(status);
}

WLResult WLDeleteRegistryValue(const uint16_t *path, const uint16_t *name) {
    LSTATUS status = RegDeleteKeyValueW(HKEY_CURRENT_USER, path, name);
    return status == ERROR_FILE_NOT_FOUND ? S_OK : HRESULT_FROM_WIN32(status);
}

bool WLHasClassText(const uint16_t *path, const uint16_t *name) {
    // Room for one character is enough to tell an empty string from any other.
    wchar_t text[2] = {0};
    DWORD length = sizeof(text);
    DWORD flags = RRF_RT_REG_SZ | RRF_RT_REG_EXPAND_SZ | RRF_NOEXPAND;
    LSTATUS status = RegGetValueW(HKEY_CLASSES_ROOT, path, name, flags, NULL, text, &length);
    return status == ERROR_MORE_DATA || (status == ERROR_SUCCESS && text[0] != 0);
}
