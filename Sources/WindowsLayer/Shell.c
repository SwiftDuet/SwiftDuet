// Error/confirmation message boxes, shell URL launching, file associations and the package's identity.

#include "Internal.h"
#include <appmodel.h>
#include <shellapi.h>
#include <shlobj.h>
#include <stdlib.h>

/// Parameters passed to the windows thread to display a message box.
typedef struct {
    wchar_t *message;
    wchar_t *title;
    bool isQuestion;
    WLMessageCompletion completion;
    void *context;
} Message;

/// Displays a modal `MessageBoxW` and invokes its completion callback.
static void showMessage(void *payload) {
    Message *message = payload;
    int answer = MessageBoxW(
        NULL,
        message->message,
        message->title,
        (message->isQuestion ? MB_YESNO : MB_OK) | MB_ICONERROR | MB_SETFOREGROUND
    );
    message->completion(message->context, answer == IDYES);
    free(message->message);
    free(message->title);
    free(message);
}

void WLShowError(
    const uint16_t *message,
    const uint16_t *title,
    bool isQuestion,
    WLMessageCompletion completion,
    void *context
) {
    if (FAILED(WLStart())) {
        completion(context, false);
        return;
    }
    Message *payload = WLNew(Message);
    *payload = (Message){
        .message = WLCopy(message),
        .title = WLCopy(title),
        .isQuestion = isQuestion,
        .completion = completion,
        .context = context,
    };
    WLPost(showMessage, payload);
}

/// Opens `payload` (a heap-allocated URL string) via `ShellExecuteW` and frees it.
static void openURL(void *payload) {
    wchar_t *url = payload;
    // `ShellExecuteW` returns an `HINSTANCE` whose integer value <= 32 indicates an error code.
    INT_PTR result = (INT_PTR)ShellExecuteW(NULL, L"open", url, NULL, NULL, SW_SHOWNORMAL);
    if (result <= 32) {
        WLReport(WLProblemWarning, L"%ls could not be opened: error %d", url, (int)result);
    }
    free(url);
}

void WLOpenURL(const uint16_t *url) {
    if (SUCCEEDED(WLStart())) {
        WLPost(openURL, WLCopy(url));
    }
}

void WLNotifyFileAssociationsChanged(void) {
    SHChangeNotify(SHCNE_ASSOCCHANGED, SHCNF_IDLIST, NULL, NULL);
}

bool WLIsPackaged(void) {
    UINT32 length = 0;
    // With a package, the error is that its name doesn't fit.
    return GetCurrentPackageFullName(&length, NULL) != APPMODEL_ERROR_NO_PACKAGE;
}
