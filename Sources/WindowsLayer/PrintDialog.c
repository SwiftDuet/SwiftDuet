// Native `PrintDlgExW` print dialog.
//
// As with file dialogs, `PrintDlgExW` blocks in a modal message loop until closed and therefore runs on the windows
// thread.

#include "Internal.h"
#include <commdlg.h>
#include <stdlib.h>
#include <wchar.h>

struct WLPrintDialog {
    /// Reference count: 1 for the caller plus 1 while a show operation is pending or active.
    volatile LONG references;
    /// Initial orientation passed to the dialog.
    WLPrintOrientation orientation;
    /// Owner `HWND` while `PrintDlgExW` is active, or `NULL`.
    HWND owner;
    /// Set if cancellation was requested before or during display.
    volatile LONG isCancelled;
};

/// Result returned when a dialog is cancelled by the user or programmatically.
#define CANCELLED HRESULT_FROM_WIN32(ERROR_CANCELLED)

/// Upper bound on page numbers accepted in the dialog's page-range field.
#define MAXIMUM_PAGE 9999

/// Maximum number of page-range intervals accepted by the dialog.
#define MAXIMUM_RANGES 32

WLPrintDialog *WLPrintDialogCreate(WLPrintOrientation orientation) {
    WLPrintDialog *dialog = WLNew(WLPrintDialog);
    dialog->references = 1;
    dialog->orientation = orientation;
    return dialog;
}

/// Decrements `dialog`'s reference count and frees it when it reaches zero.
static void release(void *payload) {
    WLPrintDialog *dialog = payload;
    if (InterlockedDecrement(&dialog->references) == 0) {
        free(dialog);
    }
}

void WLPrintDialogRelease(WLPrintDialog *dialog) {
    WLPost(release, dialog);
}

// Extracting settings

/// Populates `mode` and `names` with the default printer's `DEVMODEW` and `DEVNAMES` (with `orientation` applied), or
/// leaves them `NULL` if no printer is configured.
static void defaults(HWND owner, WLPrintOrientation orientation, HGLOBAL *mode, HGLOBAL *names) {
    PRINTDLGEXW options = {
        .lStructSize = sizeof(options),
        .hwndOwner = owner,
        .Flags = PD_RETURNDEFAULT,
        .nStartPage = START_PAGE_GENERAL,
    };
    if (FAILED(PrintDlgExW(&options)) || !options.hDevMode) {
        // Leave `NULL` so `PrintDlgExW` handles reporting the missing-printer state.
        return;
    }
    *mode = options.hDevMode;
    *names = options.hDevNames;
    DEVMODEW *devMode = GlobalLock(*mode);
    if (devMode && orientation != WLPrintOrientationDefault) {
        devMode->dmFields |= DM_ORIENTATION;
        devMode->dmOrientation = orientation == WLPrintOrientationLandscape ? DMORIENT_LANDSCAPE : DMORIENT_PORTRAIT;
    }
    GlobalUnlock(*mode);
}

/// Queries the printer's physical paper dimensions (stored in portrait orientation in inches) into `settings`, leaving
/// them zero if a printer device context cannot be created.
static void measurePaper(const wchar_t *printer, const DEVMODEW *devMode, WLPrintSettings *settings) {
    HDC context = CreateDCW(NULL, printer, NULL, devMode);
    if (!context) {
        WLReport(WLProblemDebug, L"The size of the paper of %ls is unknown: 0x%08X", printer, (unsigned)WLLastResult());
        return;
    }
    int dotsX = GetDeviceCaps(context, LOGPIXELSX);
    int dotsY = GetDeviceCaps(context, LOGPIXELSY);
    if (dotsX > 0 && dotsY > 0) {
        double width = GetDeviceCaps(context, PHYSICALWIDTH) / (double)dotsX;
        double height = GetDeviceCaps(context, PHYSICALHEIGHT) / (double)dotsY;
        settings->paperWidth = width < height ? width : height;
        settings->paperHeight = width < height ? height : width;
    }
    DeleteDC(context);
}

/// Formats `ranges` as a heap-allocated string such as `"1-3,5"` (caller must `free`).
static wchar_t *pageRanges(const PRINTPAGERANGE *ranges, DWORD count) {
    // Upper bound per range: two 4-digit numbers, a hyphen, and a comma.
    size_t capacity = count * 11 + 1;
    wchar_t *text = WLAllocate(capacity * sizeof(wchar_t));
    size_t length = 0;
    for (DWORD index = 0; index < count; index += 1) {
        DWORD from = ranges[index].nFromPage;
        DWORD to = ranges[index].nToPage;
        const wchar_t *separator = index == 0 ? L"" : L",";
        int written = from == to ? swprintf(text + length, capacity - length, L"%ls%lu", separator, from)
                                 : swprintf(text + length, capacity - length, L"%ls%lu-%lu", separator, from, to);
        if (written > 0) {
            length += (size_t)written;
        }
    }
    return text;
}

/// Extracts ``WLPrintSettings`` from a completed `PRINTDLGEXW` (must be freed with ``freeSettings``).
static WLPrintSettings chosenSettings(const PRINTDLGEXW *options) {
    WLPrintSettings settings = {.copies = 1, .collates = true, .scaleFactor = 1};
    DEVNAMES *names = options->hDevNames ? GlobalLock(options->hDevNames) : NULL;
    DEVMODEW *devMode = options->hDevMode ? GlobalLock(options->hDevMode) : NULL;
    if (names) {
        const wchar_t *printer = (const wchar_t *)names + names->wDeviceOffset;
        settings.printerName = WLCopy(printer);
        measurePaper(printer, devMode, &settings);
    }
    if (devMode) {
        if (devMode->dmFields & DM_COPIES) {
            settings.copies = devMode->dmCopies;
        }
        if (devMode->dmFields & DM_COLLATE) {
            settings.collates = devMode->dmCollate == DMCOLLATE_TRUE;
        }
        if (devMode->dmFields & DM_ORIENTATION) {
            settings.orientation = devMode->dmOrientation == DMORIENT_LANDSCAPE ? WLPrintOrientationLandscape
                                                                                : WLPrintOrientationPortrait;
        }
        if (devMode->dmFields & DM_DUPLEX) {
            settings.duplex = devMode->dmDuplex == DMDUP_VERTICAL     ? WLPrintDuplexLongEdge
                              : devMode->dmDuplex == DMDUP_HORIZONTAL ? WLPrintDuplexShortEdge
                                                                      : WLPrintDuplexOneSided;
        }
        if (devMode->dmFields & DM_COLOR) {
            settings.color = devMode->dmColor == DMCOLOR_MONOCHROME ? WLPrintColorGrayscale : WLPrintColorColor;
        }
    }
    if ((options->Flags & PD_PAGENUMS) && options->nPageRanges > 0) {
        settings.pageRanges = pageRanges(options->lpPageRanges, options->nPageRanges);
    }
    if (names) {
        GlobalUnlock(options->hDevNames);
    }
    if (devMode) {
        GlobalUnlock(options->hDevMode);
    }
    return settings;
}

/// Frees heap-allocated strings inside `settings`.
static void freeSettings(WLPrintSettings *settings) {
    free((void *)settings->printerName);
    free((void *)settings->pageRanges);
}

// Display

/// Parameters passed to the windows thread to show a print dialog.
typedef struct {
    WLPrintDialog *dialog;
    WLWindow *owner;
    WLPrintDialogCompletion completion;
    void *context;
} Showing;

/// Displays the print dialog modally and invokes the completion callback.
static void show(void *payload) {
    Showing showing = *(Showing *)payload;
    free(payload);
    WLPrintDialog *dialog = showing.dialog;
    if (dialog->isCancelled) {
        showing.completion(showing.context, CANCELLED, NULL);
        release(dialog);
        return;
    }
    HWND owner = showing.owner->handle;
    PRINTPAGERANGE ranges[MAXIMUM_RANGES] = {0};
    PRINTDLGEXW options = {
        .lStructSize = sizeof(options),
        .hwndOwner = owner,
        // Read copies and collation from `DEVMODEW` like all other printer settings.
        .Flags = PD_NOSELECTION | PD_NOCURRENTPAGE | PD_USEDEVMODECOPIESANDCOLLATE,
        .nMaxPageRanges = MAXIMUM_RANGES,
        .lpPageRanges = ranges,
        .nMinPage = 1,
        .nMaxPage = MAXIMUM_PAGE,
        .nCopies = 1,
        .nStartPage = START_PAGE_GENERAL,
    };
    defaults(owner, dialog->orientation, &options.hDevMode, &options.hDevNames);
    WLWindowDialogStarted(showing.owner);
    dialog->owner = owner;
    HRESULT result = PrintDlgExW(&options);
    dialog->owner = NULL;
    // `showing.owner` may be destroyed inside `WLWindowDialogEnded` if destruction was deferred.
    WLWindowDialogEnded(showing.owner);
    if (SUCCEEDED(result) && options.dwResultAction == PD_RESULT_PRINT) {
        WLPrintSettings settings = chosenSettings(&options);
        showing.completion(showing.context, S_OK, &settings);
        freeSettings(&settings);
    }
    else {
        showing.completion(showing.context, FAILED(result) ? result : CANCELLED, NULL);
    }
    if (options.hDevMode) {
        GlobalFree(options.hDevMode);
    }
    if (options.hDevNames) {
        GlobalFree(options.hDevNames);
    }
    release(dialog);
}

void WLPrintDialogShow(WLPrintDialog *dialog, WLWindow *owner, WLPrintDialogCompletion completion, void *context) {
    Showing *showing = WLNew(Showing);
    *showing = (Showing){.dialog = dialog, .owner = owner, .completion = completion, .context = context};
    InterlockedIncrement(&dialog->references);
    WLPost(show, showing);
}

/// Programmatically cancels an active print dialog.
static void cancel(void *payload) {
    WLPrintDialog *dialog = payload;
    if (dialog->owner) {
        // Locate the modal dialog popup owned by `dialog->owner` and send it Cancel.
        HWND window = GetWindow(dialog->owner, GW_ENABLEDPOPUP);
        if (window && window != dialog->owner) {
            PostMessageW(window, WM_COMMAND, IDCANCEL, 0);
        }
    }
    release(dialog);
}

void WLPrintDialogCancel(WLPrintDialog *dialog) {
    // Mark cancelled immediately in case `show` has not started yet.
    InterlockedExchange(&dialog->isCancelled, TRUE);
    InterlockedIncrement(&dialog->references);
    WLPost(cancel, dialog);
}
