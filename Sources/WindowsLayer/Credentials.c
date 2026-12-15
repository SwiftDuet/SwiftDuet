// The user's generic credentials in the Credential Manager, which keep SwiftDuet's secrets.

#include "Internal.h"

#include <string.h>
#include <wincred.h>

_Static_assert(WL_CREDENTIAL_MAX_SIZE == CRED_MAX_CREDENTIAL_BLOB_SIZE, "The Credential Manager's limit changed");

WLResult WLReadCredential(const uint16_t *target, void *bytes, size_t *length) {
    PCREDENTIALW credential = NULL;
    if (!CredReadW(target, CRED_TYPE_GENERIC, 0, &credential)) {
        return WLLastResult();
    }
    DWORD size = credential->CredentialBlobSize;
    if (size > WL_CREDENTIAL_MAX_SIZE) {
        CredFree(credential);
        return HRESULT_FROM_WIN32(ERROR_INSUFFICIENT_BUFFER);
    }
    if (size > 0) {
        memcpy(bytes, credential->CredentialBlob, size);
    }
    *length = size;
    CredFree(credential);
    return S_OK;
}

WLResult WLWriteCredential(const uint16_t *target, const void *bytes, size_t length) {
    if (length > WL_CREDENTIAL_MAX_SIZE) {
        return E_INVALIDARG;
    }
    CREDENTIALW credential = {0};
    credential.Type = CRED_TYPE_GENERIC;
    // The functions take the name and the secret as they are, and don't keep them.
    credential.TargetName = (LPWSTR)target;
    credential.CredentialBlobSize = (DWORD)length;
    credential.CredentialBlob = length > 0 ? (LPBYTE)bytes : NULL;
    credential.Persist = CRED_PERSIST_LOCAL_MACHINE;
    return CredWriteW(&credential, 0) ? S_OK : WLLastResult();
}

WLResult WLDeleteCredential(const uint16_t *target) {
    if (CredDeleteW(target, CRED_TYPE_GENERIC, 0)) {
        return S_OK;
    }
    HRESULT result = WLLastResult();
    return result == HRESULT_FROM_WIN32(ERROR_NOT_FOUND) ? S_OK : result;
}

WLResult WLListCredentials(const uint16_t *filter, WLCredentialNameHandler handler, void *context) {
    DWORD count = 0;
    PCREDENTIALW *credentials = NULL;
    if (!CredEnumerateW(filter, 0, &count, &credentials)) {
        HRESULT result = WLLastResult();
        return result == HRESULT_FROM_WIN32(ERROR_NOT_FOUND) ? S_OK : result;
    }
    for (DWORD index = 0; index < count; index++) {
        PCREDENTIALW credential = credentials[index];
        if (credential->Type == CRED_TYPE_GENERIC && credential->TargetName) {
            handler(context, credential->TargetName);
        }
    }
    CredFree(credentials);
    return S_OK;
}
