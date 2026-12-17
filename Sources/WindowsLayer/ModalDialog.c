// Custom modal dialogs with text fields and action buttons, modal only to their owner window.
//
// Neither `TaskDialogIndirect` nor `MessageBoxW` supports text input fields, so this dialog builds standard Win32 child
// controls inside a modeless dialog created from an empty in-memory template. Running modelessly lets the windows
// thread keep pumping all windows' messages while `IsDialogMessageW` handles Tab navigation, Return, and Escape. The
// owner window is disabled while the dialog is open, blocking only that window rather than the whole application.

#include "Internal.h"
#include <stdlib.h>

struct WLModalDialog {
    /// Reference count: 1 for the caller plus 1 while shown.
    volatile LONG references;
    wchar_t *title;
    wchar_t *message;
    size_t fieldCount;
    wchar_t **fieldTitles;
    wchar_t **initialValues;
    bool *hidesCharacters;
    size_t buttonCount;
    /// Button labels with `&` escaped as `&&` so Win32 renders literal ampersands instead of mnemonics.
    wchar_t **buttons;
    /// Index of the button triggered by Escape/close, or `-1`.
    int cancelIndex;
    /// Set if dismissed or released before being shown.
    volatile LONG isCancelled;

    // Active display state

    /// Dialog window handle while shown, or `NULL` before display and after closing.
    HWND handle;
    WLWindow *owner;
    WLModalDialogCompletion completion;
    void *context;
    HFONT font;
    HFONT boldFont;
    HWND heading;
    HWND messageLabel;
    HWND *fieldLabels;
    HWND *fields;
    HWND *buttonWindows;
    /// Y coordinate (in client pixels) where the grey button footer strip begins.
    int footerTop;
    /// Next dialog in the thread's `shownDialogs` list.
    struct WLModalDialog *next;
};

/// Head of the linked list of currently shown modal dialogs.
static WLModalDialog *shownDialogs;

// Creation

/// Returns a heap-allocated copy of `text` with every `&` doubled to escape Win32 mnemonic parsing.
static wchar_t *copyLiterally(const wchar_t *text) {
    size_t length = 0;
    for (const wchar_t *character = text; *character; character += 1) {
        length += *character == L'&' ? 2 : 1;
    }
    wchar_t *copy = WLAllocate((length + 1) * sizeof(wchar_t));
    wchar_t *end = copy;
    for (const wchar_t *character = text; *character; character += 1) {
        *end++ = *character;
        if (*character == L'&') {
            *end++ = L'&';
        }
    }
    return copy;
}

WLModalDialog *WLModalDialogCreate(const WLModalDialogOptions *options) {
    WLModalDialog *dialog = WLNew(WLModalDialog);
    dialog->references = 1;
    dialog->title = WLCopy(options->title);
    dialog->message = WLCopy(options->message);
    dialog->fieldCount = options->fieldCount;
    dialog->fieldTitles = WLAllocate((options->fieldCount + 1) * sizeof(wchar_t *));
    dialog->initialValues = WLAllocate((options->fieldCount + 1) * sizeof(wchar_t *));
    dialog->hidesCharacters = WLAllocate((options->fieldCount + 1) * sizeof(bool));
    for (size_t index = 0; index < options->fieldCount; index += 1) {
        dialog->fieldTitles[index] = WLCopy(options->fields[index].title);
        dialog->initialValues[index] = WLCopy(options->fields[index].initialValue);
        dialog->hidesCharacters[index] = options->fields[index].hidesCharacters;
    }
    dialog->buttonCount = options->buttonCount;
    dialog->buttons = WLAllocate((options->buttonCount + 1) * sizeof(wchar_t *));
    for (size_t index = 0; index < options->buttonCount; index += 1) {
        dialog->buttons[index] = copyLiterally(options->buttons[index]);
    }
    bool isCancelIndex = options->cancelIndex >= 0 && (size_t)options->cancelIndex < options->buttonCount;
    dialog->cancelIndex = isCancelIndex ? options->cancelIndex : -1;
    return dialog;
}

/// Frees `dialog` and all of its stored strings and arrays.
static void freeDialog(WLModalDialog *dialog) {
    for (size_t index = 0; index < dialog->fieldCount; index += 1) {
        free(dialog->fieldTitles[index]);
        free(dialog->initialValues[index]);
    }
    for (size_t index = 0; index < dialog->buttonCount; index += 1) {
        free(dialog->buttons[index]);
    }
    free(dialog->fieldTitles);
    free(dialog->initialValues);
    free(dialog->hidesCharacters);
    free(dialog->buttons);
    free(dialog->title);
    free(dialog->message);
    free(dialog);
}

/// Decrements `dialog`'s reference count and frees it when it reaches zero.
static void release(WLModalDialog *dialog) {
    if (InterlockedDecrement(&dialog->references) == 0) {
        freeDialog(dialog);
    }
}

// Field texts

/// Returns an array of the current field values (or initial values if not shown); free with ``freeTexts``.
static wchar_t **currentTexts(const WLModalDialog *dialog) {
    wchar_t **texts = WLAllocate((dialog->fieldCount + 1) * sizeof(wchar_t *));
    for (size_t index = 0; index < dialog->fieldCount; index += 1) {
        HWND field = dialog->fields ? dialog->fields[index] : NULL;
        if (!field) {
            texts[index] = WLCopy(dialog->initialValues[index]);
            continue;
        }
        int length = GetWindowTextLengthW(field);
        texts[index] = WLAllocate(((size_t)length + 1) * sizeof(wchar_t));
        GetWindowTextW(field, texts[index], length + 1);
    }
    return texts;
}

/// Frees an array returned by ``currentTexts``.
static void freeTexts(wchar_t **texts, size_t count) {
    for (size_t index = 0; index < count; index += 1) {
        free(texts[index]);
    }
    free(texts);
}

// Layout

/// Converts `points` to physical pixels at `dpi`.
static int scaled(int points, UINT dpi) {
    return MulDiv(points, (int)dpi, USER_DEFAULT_SCREEN_DPI);
}

/// Creates the regular and bold message fonts for `dpi`.
static void makeFonts(WLModalDialog *dialog, UINT dpi) {
    NONCLIENTMETRICSW metrics = {.cbSize = sizeof(NONCLIENTMETRICSW)};
    if (!SystemParametersInfoForDpi(SPI_GETNONCLIENTMETRICS, sizeof(metrics), &metrics, 0, dpi)) {
        WLCheck(WLLastResult(), L"SystemParametersInfoForDpi");
        return;
    }
    if (dialog->font) {
        DeleteObject(dialog->font);
    }
    if (dialog->boldFont) {
        DeleteObject(dialog->boldFont);
    }
    dialog->font = CreateFontIndirectW(&metrics.lfMessageFont);
    metrics.lfMessageFont.lfWeight = FW_BOLD;
    dialog->boldFont = CreateFontIndirectW(&metrics.lfMessageFont);
}

/// Measures the wrapped height of `text` within `width` pixels using `font`.
static int heightOf(HDC context, HFONT font, const wchar_t *text, int width) {
    SelectObject(context, font);
    RECT rectangle = {0, 0, width, 0};
    DrawTextW(context, text, -1, &rectangle, DT_CALCRECT | DT_WORDBREAK | DT_NOPREFIX | DT_EDITCONTROL);
    return rectangle.bottom;
}

/// Measures the single-line width of `text` using `font`.
static int widthOf(HDC context, HFONT font, const wchar_t *text) {
    SelectObject(context, font);
    RECT rectangle = {0};
    DrawTextW(context, text, -1, &rectangle, DT_CALCRECT | DT_SINGLELINE);
    return rectangle.right;
}

/// Assigns `font` and positions `control` at `(x, y, width, height)`.
static void place(HWND control, HFONT font, int x, int y, int width, int height) {
    SendMessageW(control, WM_SETFONT, (WPARAM)font, FALSE);
    SetWindowPos(control, NULL, x, y, width, height, SWP_NOZORDER | SWP_NOACTIVATE);
}

/// Arranges all dialog controls for the current DPI and returns the required client size.
static SIZE layOut(WLModalDialog *dialog) {
    UINT dpi = GetDpiForWindow(dialog->handle);
    int margin = scaled(20, dpi);
    int top = scaled(18, dpi);
    int buttonHeight = scaled(23, dpi);
    int buttonMinimum = scaled(80, dpi);
    int buttonPadding = scaled(24, dpi);
    int buttonSpacing = scaled(8, dpi);
    int footerPadding = scaled(11, dpi);
    HDC context = GetDC(dialog->handle);
    HGDIOBJ previous = SelectObject(context, dialog->font);
    TEXTMETRICW metrics = {0};
    GetTextMetricsW(context, &metrics);

    // Expand dialog width if the button row exceeds the default width.
    int *buttonWidths = WLAllocate((dialog->buttonCount + 1) * sizeof(int));
    int row = 0;
    for (size_t index = 0; index < dialog->buttonCount; index += 1) {
        int width = widthOf(context, dialog->font, dialog->buttons[index]) + buttonPadding;
        buttonWidths[index] = width > buttonMinimum ? width : buttonMinimum;
        row += buttonWidths[index] + (index > 0 ? buttonSpacing : 0);
    }
    int width = scaled(340, dpi);
    if (row > width) {
        width = row;
    }

    int y = top;
    int height = heightOf(context, dialog->boldFont, dialog->title, width);
    place(dialog->heading, dialog->boldFont, margin, y, width, height);
    y += height;
    if (dialog->message[0]) {
        y += scaled(8, dpi);
        height = heightOf(context, dialog->font, dialog->message, width);
        place(dialog->messageLabel, dialog->font, margin, y, width, height);
        y += height;
    }
    else {
        place(dialog->messageLabel, dialog->font, margin, y, width, 0);
    }
    // Single-line edit height matching standard system dialog fields.
    int fieldHeight = metrics.tmHeight + scaled(5, dpi);
    for (size_t index = 0; index < dialog->fieldCount; index += 1) {
        y += scaled(index == 0 ? 14 : 10, dpi);
        if (dialog->fieldTitles[index][0]) {
            height = heightOf(context, dialog->font, dialog->fieldTitles[index], width);
            place(dialog->fieldLabels[index], dialog->font, margin, y, width, height);
            y += height + scaled(4, dpi);
        }
        else {
            place(dialog->fieldLabels[index], dialog->font, margin, y, width, 0);
        }
        place(dialog->fields[index], dialog->font, margin, y, width, fieldHeight);
        y += fieldHeight;
    }
    y += top;
    dialog->footerTop = y;

    // Lay out buttons right-to-left in display order, placing the primary button at the trailing edge.
    int x = margin + width;
    int buttonTop = y + footerPadding;
    for (size_t index = dialog->buttonCount; index > 0; index -= 1) {
        x -= buttonWidths[index - 1];
        place(dialog->buttonWindows[index - 1], dialog->font, x, buttonTop, buttonWidths[index - 1], buttonHeight);
        x -= buttonSpacing;
    }
    free(buttonWidths);
    SelectObject(context, previous);
    ReleaseDC(dialog->handle, context);
    return (SIZE){.cx = width + 2 * margin, .cy = buttonTop + buttonHeight + footerPadding};
}

/// Computes the window frame rectangle for `client` centred over `dialog->owner` and clamped to its monitor's work area.
static RECT frameFor(const WLModalDialog *dialog, SIZE client) {
    UINT dpi = GetDpiForWindow(dialog->handle);
    RECT frame = {0, 0, client.cx, client.cy};
    DWORD style = (DWORD)GetWindowLongPtrW(dialog->handle, GWL_STYLE);
    DWORD extendedStyle = (DWORD)GetWindowLongPtrW(dialog->handle, GWL_EXSTYLE);
    AdjustWindowRectExForDpi(&frame, style, FALSE, extendedStyle, dpi);
    int width = frame.right - frame.left;
    int height = frame.bottom - frame.top;
    RECT owner = {0};
    GetWindowRect(dialog->owner->handle, &owner);
    MONITORINFO screen = {.cbSize = sizeof(MONITORINFO)};
    GetMonitorInfoW(MonitorFromWindow(dialog->owner->handle, MONITOR_DEFAULTTONEAREST), &screen);
    int x = owner.left + (owner.right - owner.left - width) / 2;
    int y = owner.top + (owner.bottom - owner.top - height) / 2;
    // Clamp to the monitor's work area when the dialog fits.
    RECT area = screen.rcWork;
    x = x + width > area.right ? area.right - width : x;
    y = y + height > area.bottom ? area.bottom - height : y;
    x = x < area.left ? area.left : x;
    y = y < area.top ? area.top : y;
    return (RECT){x, y, x + width, y + height};
}

/// Creates a visible child control inside `dialog`.
static HWND makeControl(HWND dialog, const wchar_t *className, const wchar_t *text, DWORD style, DWORD extended, int id) {
    HWND control = CreateWindowExW(
        extended,
        className,
        text,
        WS_CHILD | WS_VISIBLE | style,
        0,
        0,
        0,
        0,
        dialog,
        (HMENU)(INT_PTR)id,
        GetModuleHandleW(NULL),
        NULL
    );
    if (!control) {
        WLCheck(WLLastResult(), L"CreateWindowEx");
    }
    return control;
}

/// Creates all child controls in Tab-order.
static void makeControls(WLModalDialog *dialog) {
    HWND handle = dialog->handle;
    DWORD label = SS_LEFT | SS_NOPREFIX | SS_EDITCONTROL;
    dialog->heading = makeControl(handle, L"STATIC", dialog->title, label, 0, -1);
    dialog->messageLabel = makeControl(handle, L"STATIC", dialog->message, label, 0, -1);
    dialog->fieldLabels = WLAllocate((dialog->fieldCount + 1) * sizeof(HWND));
    dialog->fields = WLAllocate((dialog->fieldCount + 1) * sizeof(HWND));
    for (size_t index = 0; index < dialog->fieldCount; index += 1) {
        dialog->fieldLabels[index] = makeControl(
            handle,
            L"STATIC",
            dialog->fieldTitles[index],
            label,
            0,
            WLModalDialogFieldTitleID + (int)index
        );
        DWORD style = WS_TABSTOP | ES_AUTOHSCROLL | (dialog->hidesCharacters[index] ? ES_PASSWORD : 0);
        dialog->fields[index] = makeControl(
            handle,
            L"EDIT",
            dialog->initialValues[index],
            style | (index == 0 ? WS_GROUP : 0),
            WS_EX_CLIENTEDGE,
            WLModalDialogFieldID + (int)index
        );
    }
    // Create buttons in display order (left to right, primary button last).
    dialog->buttonWindows = WLAllocate((dialog->buttonCount + 1) * sizeof(HWND));
    for (size_t index = 0; index < dialog->buttonCount; index += 1) {
        bool isPrimary = index == dialog->buttonCount - 1;
        dialog->buttonWindows[index] = makeControl(
            handle,
            L"BUTTON",
            dialog->buttons[index],
            WS_TABSTOP | (isPrimary ? BS_DEFPUSHBUTTON : BS_PUSHBUTTON) | (index == 0 ? WS_GROUP : 0),
            0,
            WLModalDialogButtonID + (int)index
        );
    }
}

// Closing

/// Removes `dialog` from `shownDialogs`.
static void forget(WLModalDialog *dialog) {
    for (WLModalDialog **link = &shownDialogs; *link; link = &(*link)->next) {
        if (*link == dialog) {
            *link = dialog->next;
            break;
        }
    }
}

/// Closes a shown dialog, re-enables its owner, and invokes the completion with `button` (or `-1`) and the field texts.
static void end(WLModalDialog *dialog, int button) {
    if (!dialog->handle) {
        return;
    }
    wchar_t **texts = currentTexts(dialog);
    HWND handle = dialog->handle;
    WLWindow *owner = dialog->owner;
    dialog->handle = NULL;
    forget(dialog);
    // Re-enable the owner before destroying the dialog so focus returns to the owner cleanly.
    EnableWindow(owner->handle, TRUE);
    DestroyWindow(handle);
    free(dialog->fieldLabels);
    free(dialog->fields);
    free(dialog->buttonWindows);
    dialog->fieldLabels = NULL;
    dialog->fields = NULL;
    dialog->buttonWindows = NULL;
    DeleteObject(dialog->font);
    DeleteObject(dialog->boldFont);
    dialog->font = NULL;
    dialog->boldFont = NULL;
    dialog->owner = NULL;
    // `owner` may be destroyed inside `WLWindowDialogEnded` if destruction was deferred.
    WLWindowDialogEnded(owner);
    dialog->completion(dialog->context, button, (const uint16_t *const *)texts, dialog->fieldCount);
    freeTexts(texts, dialog->fieldCount);
    release(dialog);
}

// Dialog procedure

/// Win32 dialog procedure for modal dialogs.
static INT_PTR CALLBACK dialogProcedure(HWND handle, UINT message, WPARAM wParam, LPARAM lParam) {
    if (message == WM_INITDIALOG) {
        WLModalDialog *dialog = (WLModalDialog *)lParam;
        SetWindowLongPtrW(handle, DWLP_USER, (LONG_PTR)dialog);
        dialog->handle = handle;
        // Move over the owner first so `GetDpiForWindow` reflects the owner's monitor DPI.
        RECT owner = {0};
        GetWindowRect(dialog->owner->handle, &owner);
        int centreX = owner.left + (owner.right - owner.left) / 2;
        int centreY = owner.top + (owner.bottom - owner.top) / 2;
        SetWindowPos(handle, NULL, centreX, centreY, 1, 1, SWP_NOZORDER | SWP_NOACTIVATE);
        makeFonts(dialog, GetDpiForWindow(handle));
        makeControls(dialog);
        SIZE client = layOut(dialog);
        RECT frame = frameFor(dialog, client);
        SetWindowPos(
            handle,
            NULL,
            frame.left,
            frame.top,
            frame.right - frame.left,
            frame.bottom - frame.top,
            SWP_NOZORDER | SWP_NOACTIVATE
        );
        SendMessageW(handle, DM_SETDEFID, WLModalDialogButtonID + dialog->buttonCount - 1, 0);
        if (dialog->cancelIndex < 0) {
            EnableMenuItem(GetSystemMenu(handle, FALSE), SC_CLOSE, MF_BYCOMMAND | MF_GRAYED);
        }
        // Return `FALSE` here because focus is explicitly set with `WM_NEXTDLGCTL` once shown.
        return FALSE;
    }
    WLModalDialog *dialog = (WLModalDialog *)GetWindowLongPtrW(handle, DWLP_USER);
    if (!dialog || dialog->handle != handle) {
        return FALSE;
    }
    switch (message) {
    case WM_COMMAND: {
        int identifier = LOWORD(wParam);
        if (HIWORD(wParam) != BN_CLICKED) {
            return FALSE;
        }
        int button = -1;
        if (identifier == IDCANCEL) {
            // Sent by Escape, the title-bar close button, or Alt+F4.
            button = dialog->cancelIndex;
        }
        else if (identifier == IDOK) {
            button = (int)dialog->buttonCount - 1;
        }
        else if (identifier >= WLModalDialogButtonID
                 && identifier < WLModalDialogButtonID + (int)dialog->buttonCount) {
            button = identifier - WLModalDialogButtonID;
        }
        if (button >= 0) {
            end(dialog, button);
        }
        return TRUE;
    }
    case WM_ERASEBKGND: {
        // Paint the body with the window background colour and the button footer with the standard dialog bar colour.
        HDC context = (HDC)wParam;
        RECT client = {0};
        GetClientRect(handle, &client);
        RECT content = client;
        content.bottom = dialog->footerTop;
        RECT footer = client;
        footer.top = dialog->footerTop;
        FillRect(context, &content, GetSysColorBrush(COLOR_WINDOW));
        FillRect(context, &footer, GetSysColorBrush(COLOR_BTNFACE));
        SetWindowLongPtrW(handle, DWLP_MSGRESULT, TRUE);
        return TRUE;
    }
    case WM_CTLCOLORDLG:
        return (INT_PTR)GetSysColorBrush(COLOR_WINDOW);
    case WM_CTLCOLORSTATIC: {
        HDC context = (HDC)wParam;
        SetTextColor(context, GetSysColor(COLOR_WINDOWTEXT));
        SetBkColor(context, GetSysColor(COLOR_WINDOW));
        return (INT_PTR)GetSysColorBrush(COLOR_WINDOW);
    }
    case WM_CTLCOLORBTN:
        return (INT_PTR)GetSysColorBrush(COLOR_BTNFACE);
    case WM_DPICHANGED: {
        // Rebuild fonts and re-lay out controls for the new monitor DPI.
        makeFonts(dialog, HIWORD(wParam));
        SIZE client = layOut(dialog);
        const RECT *suggested = (const RECT *)lParam;
        RECT frame = {0, 0, client.cx, client.cy};
        DWORD style = (DWORD)GetWindowLongPtrW(handle, GWL_STYLE);
        DWORD extendedStyle = (DWORD)GetWindowLongPtrW(handle, GWL_EXSTYLE);
        AdjustWindowRectExForDpi(&frame, style, FALSE, extendedStyle, HIWORD(wParam));
        SetWindowPos(
            handle,
            NULL,
            suggested->left,
            suggested->top,
            frame.right - frame.left,
            frame.bottom - frame.top,
            SWP_NOZORDER | SWP_NOACTIVATE
        );
        InvalidateRect(handle, NULL, TRUE);
        return TRUE;
    }
    default:
        return FALSE;
    }
}

bool WLHandleDialogMessage(MSG *message) {
    if (!message->hwnd) {
        return false;
    }
    for (WLModalDialog *dialog = shownDialogs; dialog; dialog = dialog->next) {
        if (message->hwnd == dialog->handle || IsChild(dialog->handle, message->hwnd)) {
            return IsDialogMessageW(dialog->handle, message);
        }
    }
    return false;
}

// Display

/// Empty `DLGTEMPLATE` required by `CreateDialogIndirectParamW` (controls are created dynamically in `WM_INITDIALOG`).
typedef struct {
    DLGTEMPLATE header;
    WORD menu;
    WORD windowClass;
    WORD title;
} EmptyTemplate;

/// `DWORD`-aligned empty dialog template shared by all modal dialogs.
static _Alignas(4) const EmptyTemplate emptyTemplate = {
    .header = {.style = WS_POPUP | WS_CAPTION | WS_SYSMENU | DS_MODALFRAME},
};

/// Parameters passed to the windows thread to show a modal dialog.
typedef struct {
    WLModalDialog *dialog;
    WLWindow *owner;
    WLModalDialogCompletion completion;
    void *context;
} Showing;

/// Invokes `completion` with button `-1` and the dialog's initial field values when the dialog cannot be shown.
static void answerUnshown(const WLModalDialog *dialog, WLModalDialogCompletion completion, void *context) {
    completion(context, -1, (const uint16_t *const *)dialog->initialValues, dialog->fieldCount);
}

/// Creates and displays the modeless dialog over its owner window.
static void show(void *payload) {
    Showing showing = *(Showing *)payload;
    free(payload);
    WLModalDialog *dialog = showing.dialog;
    if (dialog->isCancelled || dialog->completion || !showing.owner->handle) {
        answerUnshown(dialog, showing.completion, showing.context);
        release(dialog);
        return;
    }
    HWND owner = showing.owner->handle;
    if (IsIconic(owner)) {
        ShowWindow(owner, SW_RESTORE);
    }
    dialog->owner = showing.owner;
    dialog->completion = showing.completion;
    dialog->context = showing.context;
    // `dialogProcedure` sets `dialog->handle` during `WM_INITDIALOG`.
    HWND handle = CreateDialogIndirectParamW(
        GetModuleHandleW(NULL),
        &emptyTemplate.header,
        owner,
        dialogProcedure,
        (LPARAM)dialog
    );
    if (!handle) {
        WLCheck(WLLastResult(), L"CreateDialogIndirectParam");
        dialog->handle = NULL;
        dialog->owner = NULL;
        answerUnshown(dialog, showing.completion, showing.context);
        release(dialog);
        return;
    }
    int length = GetWindowTextLengthW(owner);
    wchar_t *caption = WLAllocate(((size_t)length + 1) * sizeof(wchar_t));
    GetWindowTextW(owner, caption, length + 1);
    SetWindowTextW(handle, caption[0] ? caption : dialog->title);
    free(caption);
    dialog->next = shownDialogs;
    shownDialogs = dialog;
    WLWindowDialogStarted(showing.owner);
    EnableWindow(owner, FALSE);
    ShowWindow(handle, SW_SHOW);
    SetForegroundWindow(handle);
    // Focus the first text field (selecting its contents), or the primary button if there are no fields.
    HWND first = dialog->fieldCount > 0 ? dialog->fields[0] : dialog->buttonWindows[dialog->buttonCount - 1];
    SendMessageW(handle, WM_NEXTDLGCTL, (WPARAM)first, TRUE);
}

void WLModalDialogShow(WLModalDialog *dialog, WLWindow *owner, WLModalDialogCompletion completion, void *context) {
    Showing *showing = WLNew(Showing);
    *showing = (Showing){.dialog = dialog, .owner = owner, .completion = completion, .context = context};
    InterlockedIncrement(&dialog->references);
    WLPost(show, showing);
}

/// Parameters passed to the windows thread to dismiss a modal dialog.
typedef struct {
    WLModalDialog *dialog;
    WLModalDialogTextsReceiver receive;
    void *context;
} Dismissal;

/// Reads the current field texts, passes them to `dismissal->receive`, and closes the dialog.
static void dismiss(void *payload) {
    Dismissal *dismissal = payload;
    WLModalDialog *dialog = dismissal->dialog;
    wchar_t **texts = currentTexts(dialog);
    dismissal->receive(dismissal->context, (const uint16_t *const *)texts, dialog->fieldCount);
    freeTexts(texts, dialog->fieldCount);
    end(dialog, -1);
}

void WLModalDialogDismiss(WLModalDialog *dialog, WLModalDialogTextsReceiver receive, void *context) {
    // Mark cancelled immediately in case `show` has not run yet.
    InterlockedExchange(&dialog->isCancelled, TRUE);
    Dismissal dismissal = {.dialog = dialog, .receive = receive, .context = context};
    WLRun(dismiss, &dismissal);
}

/// Synchronous query payload for ``WLModalDialogWindow``.
typedef struct {
    WLModalDialog *dialog;
    HWND handle;
} WindowQuery;

/// Reads the dialog's current `HWND` on the windows thread.
static void findWindow(void *payload) {
    WindowQuery *query = payload;
    query->handle = query->dialog->handle;
}

void *WLModalDialogWindow(WLModalDialog *dialog) {
    WindowQuery query = {.dialog = dialog};
    WLRun(findWindow, &query);
    return query.handle;
}

/// Closes `dialog` if currently shown and releases the caller's reference.
static void releaseShown(void *payload) {
    WLModalDialog *dialog = payload;
    end(dialog, -1);
    release(dialog);
}

void WLModalDialogRelease(WLModalDialog *dialog) {
    InterlockedExchange(&dialog->isCancelled, TRUE);
    WLPost(releaseShown, dialog);
}

void WLModalDialogEndAll(void) {
    while (shownDialogs) {
        end(shownDialogs, -1);
    }
}
