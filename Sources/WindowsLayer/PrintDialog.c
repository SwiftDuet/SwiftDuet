// The system's print dialog, in which the user chooses the printer and how to print.
//
// As with the file dialogs, the system shows it with a call that returns when the user closes it, and handles messages
// meanwhile, and the windows' thread makes that call.

#include "Internal.h"
#include <commdlg.h>
#include <stdlib.h>
#include <wchar.h>

struct WLPrintDialog {
    /// The number of references: the layer's user's, and that of the call that shows it.
    volatile LONG references;
    /// The orientation that the dialog starts with.
    WLPrintOrientation orientation;
    /// The window that it's shown over, while the call that shows it hasn't returned.
    HWND owner;
    /// Whether it was dismissed, so that it's not shown if it hasn't been.
    volatile LONG isCancelled;
};

/// The result of a dialog that was dismissed.
#define CANCELLED HRESULT_FROM_WIN32(ERROR_CANCELLED)

/// The most pages that the user can write in the dialog's ranges.
#define MAXIMUM_PAGE 9999

/// The most ranges of pages that the user can write.
#define MAXIMUM_RANGES 32

WLPrintDialog *WLPrintDialogCreate(WLPrintOrientation orientation) {
    WLPrintDialog *dialog = WLNew(WLPrintDialog);
    dialog->references = 1;
    dialog->orientation = orientation;
    return dialog;
}

/// Removes a reference from a dialog.
static void release(void *payload) {
    WLPrintDialog *dialog = payload;
    if (InterlockedDecrement(&dialog->references) == 0) {
        free(dialog);
    }
}

void WLPrintDialogRelease(WLPrintDialog *dialog) {
    WLPost(release, dialog);
}

// Answers

/// Gets the default printer's settings, in the given orientation, or leaves them `NULL` if there's no printer.
static void defaults(HWND owner, WLPrintOrientation orientation, HGLOBAL *mode, HGLOBAL *names) {
    PRINTDLGEXW options = {
        .lStructSize = sizeof(options),
        .hwndOwner = owner,
        .Flags = PD_RETURNDEFAULT,
        .nStartPage = START_PAGE_GENERAL,
    };
    if (FAILED(PrintDlgExW(&options)) || !options.hDevMode) {
        // Without a printer, the dialog says so.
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

/// Writes the size of the printer's paper in portrait, in inches, in `settings`, from a device context that the
/// printer's settings make. Leaves it zero if there's no such context.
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

/// The ranges of pages that the user wrote, as `1-3,5`, which must be freed.
static wchar_t *pageRanges(const PRINTPAGERANGE *ranges, DWORD count) {
    // Each range has at most two numbers of 4 digits, a dash and a comma.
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

/// What the user chose in a dialog that prints, which must be freed with ``freeSettings``.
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

/// Frees the texts of settings.
static void freeSettings(WLPrintSettings *settings) {
    free((void *)settings->printerName);
    free((void *)settings->pageRanges);
}

// Showing

/// What ``WLPrintDialogShow`` passes to the thread.
typedef struct {
    WLPrintDialog *dialog;
    WLWindow *owner;
    WLPrintDialogCompletion completion;
    void *context;
} Showing;

/// Shows a dialog, and returns when it ends.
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
        // The copies and their order are read from the printer's settings, like everything else.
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
    // The window may no longer exist afterwards.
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

/// Dismisses a dialog.
static void cancel(void *payload) {
    WLPrintDialog *dialog = payload;
    if (dialog->owner) {
        // The dialog is the enabled window that its owner owns; pressing its Cancel button closes it.
        HWND window = GetWindow(dialog->owner, GW_ENABLEDPOPUP);
        if (window && window != dialog->owner) {
            PostMessageW(window, WM_COMMAND, IDCANCEL, 0);
        }
    }
    release(dialog);
}

void WLPrintDialogCancel(WLPrintDialog *dialog) {
    // The call that shows it may be about to start.
    InterlockedExchange(&dialog->isCancelled, TRUE);
    InterlockedIncrement(&dialog->references);
    WLPost(cancel, dialog);
}
