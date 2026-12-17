// Native file open and save dialogs.
//
// `IFileDialog::Show` enters a blocking modal message loop until the user closes the dialog. Running it on the windows
// thread keeps Swift's main actor unblocked. If multiple dialogs are shown concurrently over different windows, nested
// modal loops mean earlier dialogs return after the most recently opened one closes.

#include "Internal.h"
#include <shobjidl.h>
#include <stdlib.h>

struct WLFileDialog {
    /// Reference count: 1 for the caller plus 1 while a show operation is pending or active.
    volatile LONG references;
    IFileDialog *dialog;
    bool allowsMultipleSelection;
    /// Whether `IFileDialog::Show` is currently active.
    bool isShowing;
    /// Set if cancellation was requested before or during display.
    volatile LONG isCancelled;
};

/// Result returned when a dialog is cancelled by the user or programmatically.
#define CANCELLED HRESULT_FROM_WIN32(ERROR_CANCELLED)

// Creation

/// Calls a string setter on `dialog` when `text` is non-`NULL`.
static void set(
    IFileDialog *dialog,
    const wchar_t *text,
    HRESULT(STDMETHODCALLTYPE *function)(IFileDialog *dialog, LPCWSTR text),
    const wchar_t *name
) {
    if (text) {
        WLCheck(function(dialog, text), name);
    }
}

/// Maps ``WLFileDialogOptions`` flags to Win32 `FILEOPENDIALOGOPTIONS`.
static FILEOPENDIALOGOPTIONS nativeOptions(const WLFileDialogOptions *options) {
    // Restrict selection to filesystem paths and avoid mutating the process working directory.
    FILEOPENDIALOGOPTIONS native = FOS_FORCEFILESYSTEM | FOS_NOCHANGEDIR | FOS_PATHMUSTEXIST;
    native |= options->isSaving ? FOS_OVERWRITEPROMPT : FOS_FILEMUSTEXIST;
    native |= options->isSaving && options->isStrictAboutFileTypes ? FOS_STRICTFILETYPES : 0;
    native |= options->choosesDirectories ? FOS_PICKFOLDERS : 0;
    native |= options->allowsMultipleSelection ? FOS_ALLOWMULTISELECT : 0;
    native |= options->showsHidden ? FOS_FORCESHOWHIDDEN : 0;
    native |= options->followsLinks ? 0 : FOS_NODEREFERENCELINKS;
    native |= options->addsToRecent ? 0 : FOS_DONTADDTORECENT;
    return native;
}

/// Sets the initial directory for `dialog` if `folder` resolves to a valid shell item.
static void startIn(IFileDialog *dialog, const wchar_t *folder) {
    IShellItem *item = NULL;
    HRESULT result = SHCreateItemFromParsingName(folder, NULL, &IID_IShellItem, (void **)&item);
    if (FAILED(result)) {
        // Fall back to the system default if the folder does not exist.
        WLReport(WLProblemDebug, L"A file dialog can't start in %ls: 0x%08X", folder, (unsigned)result);
        return;
    }
    WLCheck(IFileDialog_SetFolder(dialog, item), L"IFileDialog.SetFolder");
    IShellItem_Release(item);
}

/// Decodes a 16-byte big-endian GUID.
static GUID identifierOf(const uint8_t *bytes) {
    GUID identifier = {
        .Data1 = (ULONG)bytes[0] << 24 | (ULONG)bytes[1] << 16 | (ULONG)bytes[2] << 8 | bytes[3],
        .Data2 = (USHORT)(bytes[4] << 8 | bytes[5]),
        .Data3 = (USHORT)(bytes[6] << 8 | bytes[7]),
    };
    memcpy(identifier.Data4, bytes + 8, sizeof(identifier.Data4));
    return identifier;
}

/// Applies `options` to `dialog`.
static void configure(IFileDialog *dialog, const WLFileDialogOptions *options) {
    const IFileDialogVtbl *functions = dialog->lpVtbl;
    WLCheck(IFileDialog_SetOptions(dialog, nativeOptions(options)), L"IFileDialog.SetOptions");
    set(dialog, options->title, functions->SetTitle, L"IFileDialog.SetTitle");
    set(dialog, options->buttonLabel, functions->SetOkButtonLabel, L"IFileDialog.SetOkButtonLabel");
    if (options->identifier) {
        GUID identifier = identifierOf(options->identifier);
        WLCheck(IFileDialog_SetClientGuid(dialog, &identifier), L"IFileDialog.SetClientGuid");
    }
    if (options->folder) {
        startIn(dialog, options->folder);
    }
    if (options->choosesDirectories) {
        return;
    }
    if (options->fileTypeCount > 0) {
        COMDLG_FILTERSPEC *types = WLAllocate(options->fileTypeCount * sizeof(COMDLG_FILTERSPEC));
        for (size_t index = 0; index < options->fileTypeCount; index += 1) {
            types[index].pszName = options->fileTypes[index].name;
            types[index].pszSpec = options->fileTypes[index].pattern;
        }
        WLCheck(
            IFileDialog_SetFileTypes(dialog, (UINT)options->fileTypeCount, types),
            L"IFileDialog.SetFileTypes"
        );
        free(types);
    }
    set(dialog, options->fileName, functions->SetFileName, L"IFileDialog.SetFileName");
    set(dialog, options->fileNameLabel, functions->SetFileNameLabel, L"IFileDialog.SetFileNameLabel");
    // Automatically appended when saving without an extension, and updated when the user switches file-type filters.
    set(dialog, options->defaultExtension, functions->SetDefaultExtension, L"IFileDialog.SetDefaultExtension");
}

/// Synchronous creation request executed on the windows thread.
typedef struct {
    const WLFileDialogOptions *options;
    WLFileDialog *dialog;
    HRESULT result;
} Creation;

/// Instantiates and configures the `IFileDialog` COM object on the windows thread.
static void create(void *payload) {
    Creation *creation = payload;
    IFileDialog *native = NULL;
    creation->result = CoCreateInstance(
        creation->options->isSaving ? &CLSID_FileSaveDialog : &CLSID_FileOpenDialog,
        NULL,
        CLSCTX_INPROC_SERVER,
        &IID_IFileDialog,
        (void **)&native
    );
    if (FAILED(creation->result)) {
        return;
    }
    configure(native, creation->options);
    WLFileDialog *dialog = WLNew(WLFileDialog);
    dialog->references = 1;
    dialog->dialog = native;
    dialog->allowsMultipleSelection = creation->options->allowsMultipleSelection;
    creation->dialog = dialog;
}

WLResult WLFileDialogCreate(const WLFileDialogOptions *options, WLFileDialog **dialog) {
    Creation creation = {.options = options, .result = E_ABORT};
    HRESULT result = WLStart();
    if (SUCCEEDED(result)) {
        WLRun(create, &creation);
        result = creation.result;
    }
    *dialog = creation.dialog;
    return result;
}

/// Decrements `dialog`'s reference count and frees it when it reaches zero.
static void release(void *payload) {
    WLFileDialog *dialog = payload;
    if (InterlockedDecrement(&dialog->references) == 0) {
        IFileDialog_Release(dialog->dialog);
        free(dialog);
    }
}

void WLFileDialogRelease(WLFileDialog *dialog) {
    WLPost(release, dialog);
}

// Result extraction

/// Appends the filesystem path of `item` to `paths`.
static void addPath(IShellItem *item, wchar_t **paths, size_t *count) {
    wchar_t *path = NULL;
    if (SUCCEEDED(IShellItem_GetDisplayName(item, SIGDN_FILESYSPATH, &path)) && path) {
        paths[*count] = path;
        *count += 1;
    }
}

/// Extracts the selected paths (`CoTaskMemFree` each entry, then `free` the array).
static wchar_t **chosenPaths(WLFileDialog *dialog, size_t *count) {
    *count = 0;
    if (!dialog->allowsMultipleSelection) {
        IShellItem *item = NULL;
        if (!WLCheck(IFileDialog_GetResult(dialog->dialog, &item), L"IFileDialog.GetResult")) {
            return NULL;
        }
        wchar_t **paths = WLAllocate(sizeof(wchar_t *));
        addPath(item, paths, count);
        IShellItem_Release(item);
        return paths;
    }
    IFileOpenDialog *open = NULL;
    HRESULT result = IFileDialog_QueryInterface(dialog->dialog, &IID_IFileOpenDialog, (void **)&open);
    if (!WLCheck(result, L"IFileDialog.QueryInterface")) {
        return NULL;
    }
    IShellItemArray *items = NULL;
    result = IFileOpenDialog_GetResults(open, &items);
    IFileOpenDialog_Release(open);
    if (!WLCheck(result, L"IFileOpenDialog.GetResults")) {
        return NULL;
    }
    DWORD total = 0;
    IShellItemArray_GetCount(items, &total);
    wchar_t **paths = WLAllocate((total + 1) * sizeof(wchar_t *));
    for (DWORD index = 0; index < total; index += 1) {
        IShellItem *item = NULL;
        if (SUCCEEDED(IShellItemArray_GetItemAt(items, index, &item))) {
            addPath(item, paths, count);
            IShellItem_Release(item);
        }
    }
    IShellItemArray_Release(items);
    return paths;
}

// Display

/// Parameters passed to the windows thread to show a file dialog.
typedef struct {
    WLFileDialog *dialog;
    WLWindow *owner;
    WLFileDialogCompletion completion;
    void *context;
} Showing;

/// Invokes the caller's completion callback with a non-`NULL` paths array.
static void finish(const Showing *showing, HRESULT result, wchar_t **paths, size_t count) {
    static const uint16_t *const none[1];
    showing->completion(
        showing->context,
        result,
        paths ? (const uint16_t *const *)paths : none,
        count
    );
}

/// Displays the dialog modally and invokes the completion callback when it closes.
static void show(void *payload) {
    Showing showing = *(Showing *)payload;
    free(payload);
    WLFileDialog *dialog = showing.dialog;
    if (dialog->isCancelled) {
        finish(&showing, CANCELLED, NULL, 0);
        release(dialog);
        return;
    }
    if (showing.owner) {
        WLWindowDialogStarted(showing.owner);
    }
    dialog->isShowing = true;
    HRESULT result = IFileDialog_Show(dialog->dialog, showing.owner ? showing.owner->handle : NULL);
    dialog->isShowing = false;
    if (showing.owner) {
        WLWindowDialogEnded(showing.owner);
    }
    size_t count = 0;
    wchar_t **paths = SUCCEEDED(result) ? chosenPaths(dialog, &count) : NULL;
    finish(&showing, result, paths, count);
    for (size_t index = 0; index < count; index += 1) {
        CoTaskMemFree(paths[index]);
    }
    free(paths);
    release(dialog);
}

void WLFileDialogShow(WLFileDialog *dialog, WLWindow *owner, WLFileDialogCompletion completion, void *context) {
    Showing *showing = WLNew(Showing);
    *showing = (Showing){.dialog = dialog, .owner = owner, .completion = completion, .context = context};
    InterlockedIncrement(&dialog->references);
    WLPost(show, showing);
}

/// Returns the `HWND` of a currently shown file dialog, or `NULL` if unavailable.
static HWND windowOf(WLFileDialog *dialog) {
    IOleWindow *window = NULL;
    HWND handle = NULL;
    if (SUCCEEDED(IFileDialog_QueryInterface(dialog->dialog, &IID_IOleWindow, (void **)&window))) {
        WLCheck(IOleWindow_GetWindow(window, &handle), L"IOleWindow.GetWindow");
        IOleWindow_Release(window);
    }
    return handle;
}

/// Programmatically closes an active file dialog.
static void cancel(void *payload) {
    WLFileDialog *dialog = payload;
    if (dialog->isShowing) {
        // `IFileDialog::Close` can be ignored outside dialog event callbacks, so also post `IDCANCEL` to its `HWND`
        // (harmless if the dialog already closed).
        HWND window = windowOf(dialog);
        HRESULT result = IFileDialog_Close(dialog->dialog, CANCELLED);
        if (FAILED(result)) {
            WLReport(WLProblemDebug, L"IFileDialog.Close failed: 0x%08X", (unsigned)result);
        }
        if (window) {
            PostMessageW(window, WM_COMMAND, IDCANCEL, 0);
        }
    }
    release(dialog);
}

void WLFileDialogCancel(WLFileDialog *dialog) {
    // Mark cancelled immediately in case `show` has not started yet.
    InterlockedExchange(&dialog->isCancelled, TRUE);
    InterlockedIncrement(&dialog->references);
    WLPost(cancel, dialog);
}
