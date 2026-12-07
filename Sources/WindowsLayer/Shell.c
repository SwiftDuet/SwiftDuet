// Messages, and what's left to other applications.

#include "Internal.h"
#include <shellapi.h>
#include <stdlib.h>

/// What ``WLShowError`` passes to the thread.
typedef struct {
    wchar_t *message;
    wchar_t *title;
    bool isQuestion;
    WLMessageCompletion completion;
    void *context;
} Message;

/// Shows a message, and returns when it ends.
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

/// Opens a URL.
static void openURL(void *payload) {
    wchar_t *url = payload;
    // It returns a number that is an error up to 32, in the type of a handle.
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
