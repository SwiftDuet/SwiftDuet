// Filesystem path helpers.

#include "Internal.h"

size_t WLFinalPath(const uint16_t *path, uint16_t *buffer, size_t capacity) {
    // Requesting zero access (`dwDesiredAccess == 0`) opens metadata without locking contents; backup semantics are
    // required to open directory handles.
    HANDLE file = CreateFileW(
        path,
        0,
        FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
        NULL,
        OPEN_EXISTING,
        FILE_FLAG_BACKUP_SEMANTICS,
        NULL
    );
    if (file == INVALID_HANDLE_VALUE) {
        return 0;
    }
    DWORD length = GetFinalPathNameByHandleW(
        file,
        buffer,
        capacity > MAXDWORD ? MAXDWORD : (DWORD)capacity,
        FILE_NAME_NORMALIZED | VOLUME_NAME_DOS
    );
    CloseHandle(file);
    return length;
}
