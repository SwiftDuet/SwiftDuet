// The dialogs in which the user chooses files or directories.
//
// The system shows one with a call that returns when the user closes it, and handles messages meanwhile. The windows'
// thread makes that call, so no other waits. If several dialogs are shown at once, over different windows, the answers
// of the first ones wait for the last one to close.

#include "Internal.h"
#include <shobjidl.h>
#include <stdlib.h>

struct WLFileDialog {
    /// The number of references: the layer's user's, and that of the call that shows it.
    volatile LONG references;
    IFileDialog *dialog;
    bool allowsMultipleSelection;
    /// Whether the call that shows it hasn't returned.
    bool isShowing;
    /// Whether it was dismissed, so that it's not shown if it hasn't been.
    volatile LONG isCancelled;
};

/// The result of a dialog that was dismissed.
#define CANCELLED HRESULT_FROM_WIN32(ERROR_CANCELLED)

// Creation

/// Passes a text, if there's one, to one of the dialog's functions.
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

/// The system's options for a dialog's.
static FILEOPENDIALOGOPTIONS nativeOptions(const WLFileDialogOptions *options) {
    // Only files and directories have paths, and the process's current directory is the application's.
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

/// Makes a dialog start in a directory.
static void startIn(IFileDialog *dialog, const wchar_t *folder) {
    IShellItem *item = NULL;
    HRESULT result = SHCreateItemFromParsingName(folder, NULL, &IID_IShellItem, (void **)&item);
    if (FAILED(result)) {
        // A directory that no longer exists is left to the system.
        WLReport(WLProblemDebug, L"A file dialog can't start in %ls: 0x%08X", folder, (unsigned)result);
        return;
    }
    WLCheck(IFileDialog_SetFolder(dialog, item), L"IFileDialog.SetFolder");
    IShellItem_Release(item);
}

/// The identifier that 16 bytes are, the first being the most significant.
static GUID identifierOf(const uint8_t *bytes) {
    GUID identifier = {
        .Data1 = (ULONG)bytes[0] << 24 | (ULONG)bytes[1] << 16 | (ULONG)bytes[2] << 8 | bytes[3],
        .Data2 = (USHORT)(bytes[4] << 8 | bytes[5]),
        .Data3 = (USHORT)(bytes[6] << 8 | bytes[7]),
    };
    memcpy(identifier.Data4, bytes + 8, sizeof(identifier.Data4));
    return identifier;
}

/// Applies the options to a dialog.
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
    // The dialog adds it to a name without one, and changes it with the type that the user chooses.
    set(dialog, options->defaultExtension, functions->SetDefaultExtension, L"IFileDialog.SetDefaultExtension");
}

/// What ``WLFileDialogCreate`` passes to the thread.
typedef struct {
    const WLFileDialogOptions *options;
    WLFileDialog *dialog;
    HRESULT result;
} Creation;

/// Creates a dialog.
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

/// Removes a reference from a dialog.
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

// Answers

/// Adds the path of a file or directory to those chosen.
static void addPath(IShellItem *item, wchar_t **paths, size_t *count) {
    wchar_t *path = NULL;
    if (SUCCEEDED(IShellItem_GetDisplayName(item, SIGDN_FILESYSPATH, &path)) && path) {
        paths[*count] = path;
        *count += 1;
    }
}

/// The paths that the user chose, which must be freed with those of each one.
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

// Showing

/// What ``WLFileDialogShow`` passes to the thread.
typedef struct {
    WLFileDialog *dialog;
    WLWindow *owner;
    WLFileDialogCompletion completion;
    void *context;
} Showing;

/// Passes the answer of a dialog on.
static void finish(const Showing *showing, HRESULT result, wchar_t **paths, size_t count) {
    static const uint16_t *const none[1];
    showing->completion(
        showing->context,
        result,
        paths ? (const uint16_t *const *)paths : none,
        count
    );
}

/// Shows a dialog, and returns when it ends.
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

/// The window of a dialog that is being shown, or `NULL` if it can't be found.
static HWND windowOf(WLFileDialog *dialog) {
    IOleWindow *window = NULL;
    HWND handle = NULL;
    if (SUCCEEDED(IFileDialog_QueryInterface(dialog->dialog, &IID_IOleWindow, (void **)&window))) {
        WLCheck(IOleWindow_GetWindow(window, &handle), L"IOleWindow.GetWindow");
        IOleWindow_Release(window);
    }
    return handle;
}

/// Dismisses a dialog.
static void cancel(void *payload) {
    WLFileDialog *dialog = payload;
    if (dialog->isShowing) {
        // Outside the dialog's own events, `Close` may leave it open, so its Cancel button is pressed too. That does
        // nothing to a dialog that has closed.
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
    // The call that shows it may be about to start.
    InterlockedExchange(&dialog->isCancelled, TRUE);
    InterlockedIncrement(&dialog->references);
    WLPost(cancel, dialog);
}
