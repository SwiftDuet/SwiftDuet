// Toast notifications: showing and removing them, and receiving the user's clicks.

#include "Internal.h"
#include <roapi.h>
#include <winstring.h>
#include <windows.data.xml.dom.h>
#include <windows.ui.notifications.h>
#include <notificationactivationcallback.h>

#pragma comment(lib, "runtimeobject")

// Windows Runtime names, shortened from those of the SDK's headers for C.
typedef __x_ABI_CWindows_CData_CXml_CDom_CIXmlDocument XmlDocument;
typedef __x_ABI_CWindows_CData_CXml_CDom_CIXmlDocumentIO XmlDocumentIO;
typedef __x_ABI_CWindows_CUI_CNotifications_CIToastNotificationManagerStatics ToastManager;
typedef __x_ABI_CWindows_CUI_CNotifications_CIToastNotificationManagerStatics2 ToastManager2;
typedef __x_ABI_CWindows_CUI_CNotifications_CIToastNotificationHistory ToastHistory;
typedef __x_ABI_CWindows_CUI_CNotifications_CIToastNotificationFactory ToastFactory;
typedef __x_ABI_CWindows_CUI_CNotifications_CIToastNotification ToastNotification;
typedef __x_ABI_CWindows_CUI_CNotifications_CIToastNotification2 ToastNotification2;
typedef __x_ABI_CWindows_CUI_CNotifications_CIToastNotifier ToastNotifier;
typedef __x_ABI_CWindows_CUI_CNotifications_CNotificationSetting ToastSetting;

// The interfaces' identifiers, which the SDK's headers only declare for C.
static const IID xmlDocumentID =
    {0xf7f3a506, 0x1e87, 0x42d6, {0xbc, 0xfb, 0xb8, 0xc8, 0x09, 0xfa, 0x54, 0x94}};
static const IID xmlDocumentIOID =
    {0x6cd0e74e, 0xee65, 0x4489, {0x9e, 0xbf, 0xca, 0x43, 0xe8, 0x7b, 0xa6, 0x37}};
static const IID toastManagerID =
    {0x50ac103f, 0xd235, 0x4598, {0xbb, 0xef, 0x98, 0xfe, 0x4d, 0x1a, 0x3a, 0xd4}};
static const IID toastManager2ID =
    {0x7ab93c52, 0x0e48, 0x4750, {0xba, 0x9d, 0x1a, 0x41, 0x13, 0x98, 0x18, 0x47}};
static const IID toastFactoryID =
    {0x04124b20, 0x82c6, 0x4229, {0xb1, 0x09, 0xfd, 0x9e, 0xd4, 0x66, 0x2b, 0x53}};
static const IID toastNotification2ID =
    {0x9dfb9fd1, 0x143a, 0x490e, {0x90, 0xbf, 0xb9, 0xfb, 0xa7, 0x13, 0x2d, 0xe7}};
static const IID activationCallbackID =
    {0x53e31837, 0x6600, 0x4a81, {0x93, 0x95, 0x75, 0xcf, 0xfe, 0x74, 0x6f, 0x94}};

/// Releases the COM object in `object`, unless it's `NULL`.
#define RELEASE(object)                       \
    do {                                      \
        if (object) {                         \
            (object)->lpVtbl->Release(object); \
        }                                     \
    } while (0)

/// Makes a Windows Runtime string with a copy of `text`, to be freed with `WindowsDeleteString`, which takes `NULL`.
static HRESULT makeString(const wchar_t *text, HSTRING *string) {
    return WindowsCreateString(text, (UINT32)wcslen(text), string);
}

/// Gets the object with the static methods of the Windows Runtime class `name`.
static HRESULT getFactory(const wchar_t *name, REFIID identifier, void **factory) {
    HSTRING string = NULL;
    HRESULT result = makeString(name, &string);
    if (SUCCEEDED(result)) {
        result = RoGetActivationFactory(string, identifier, factory);
    }
    WindowsDeleteString(string);
    return result;
}

/// Gets the static methods that make notifiers.
static HRESULT getManager(ToastManager **manager) {
    return getFactory(L"Windows.UI.Notifications.ToastNotificationManager", &toastManagerID, (void **)manager);
}

/// Gets the object that shows the toasts of the application `appID`.
static HRESULT getNotifier(HSTRING appID, ToastNotifier **notifier) {
    ToastManager *manager = NULL;
    HRESULT result = getManager(&manager);
    if (SUCCEEDED(result)) {
        result = manager->lpVtbl->CreateToastNotifierWithId(manager, appID, notifier);
    }
    RELEASE(manager);
    return result;
}

/// Gets the object that removes toasts from the notification centre.
static HRESULT getHistory(ToastHistory **history) {
    ToastManager2 *manager = NULL;
    HRESULT result = getFactory(
        L"Windows.UI.Notifications.ToastNotificationManager",
        &toastManager2ID,
        (void **)&manager
    );
    if (SUCCEEDED(result)) {
        result = manager->lpVtbl->get_History(manager, history);
    }
    RELEASE(manager);
    return result;
}

/// Makes an XML document from the text `xml`.
static HRESULT makeDocument(const wchar_t *xml, XmlDocument **document) {
    HSTRING name = NULL;
    HSTRING text = NULL;
    IInspectable *object = NULL;
    XmlDocumentIO *loader = NULL;
    HRESULT result = makeString(L"Windows.Data.Xml.Dom.XmlDocument", &name);
    if (SUCCEEDED(result)) {
        result = makeString(xml, &text);
    }
    if (SUCCEEDED(result)) {
        result = RoActivateInstance(name, &object);
    }
    if (SUCCEEDED(result)) {
        result = object->lpVtbl->QueryInterface(object, &xmlDocumentIOID, (void **)&loader);
    }
    if (SUCCEEDED(result)) {
        result = loader->lpVtbl->LoadXml(loader, text);
    }
    if (SUCCEEDED(result)) {
        result = object->lpVtbl->QueryInterface(object, &xmlDocumentID, (void **)document);
    }
    RELEASE(loader);
    RELEASE(object);
    WindowsDeleteString(text);
    WindowsDeleteString(name);
    return result;
}

/// Makes the toast that `xml` describes, with a tag and a group by which it's replaced and removed.
static HRESULT makeToast(const wchar_t *xml, HSTRING tag, HSTRING group, ToastNotification **toast) {
    XmlDocument *document = NULL;
    ToastFactory *factory = NULL;
    ToastNotification2 *newer = NULL;
    HRESULT result = makeDocument(xml, &document);
    if (SUCCEEDED(result)) {
        result = getFactory(L"Windows.UI.Notifications.ToastNotification", &toastFactoryID, (void **)&factory);
    }
    if (SUCCEEDED(result)) {
        result = factory->lpVtbl->CreateToastNotification(factory, document, toast);
    }
    if (SUCCEEDED(result)) {
        result = (*toast)->lpVtbl->QueryInterface(*toast, &toastNotification2ID, (void **)&newer);
    }
    if (SUCCEEDED(result)) {
        result = newer->lpVtbl->put_Tag(newer, tag);
    }
    if (SUCCEEDED(result)) {
        result = newer->lpVtbl->put_Group(newer, group);
    }
    RELEASE(newer);
    RELEASE(factory);
    RELEASE(document);
    return result;
}

// Calls

/// What a call about toasts needs on the windows thread.
typedef struct {
    /// The application's identifier or, to register the activator, the identifier of its class.
    const wchar_t *appID;
    const wchar_t *xml;
    const wchar_t *tag;
    const wchar_t *group;
    bool isEnabled;
    HRESULT result;
} ToastCall;

/// Runs `work` with `call` on the windows thread, starting it if needed.
static WLResult run(WLWork work, ToastCall *call) {
    HRESULT result = WLStart();
    if (FAILED(result)) {
        return result;
    }
    call->result = E_ABORT;
    WLRun(work, call);
    return call->result;
}

/// Shows a toast.
static void show(void *payload) {
    ToastCall *call = payload;
    HSTRING appID = NULL;
    HSTRING tag = NULL;
    HSTRING group = NULL;
    ToastNotifier *notifier = NULL;
    ToastNotification *toast = NULL;
    HRESULT result = makeString(call->appID, &appID);
    if (SUCCEEDED(result)) {
        result = makeString(call->tag, &tag);
    }
    if (SUCCEEDED(result)) {
        result = makeString(call->group, &group);
    }
    if (SUCCEEDED(result)) {
        result = makeToast(call->xml, tag, group, &toast);
    }
    if (SUCCEEDED(result)) {
        result = getNotifier(appID, &notifier);
    }
    if (SUCCEEDED(result)) {
        result = notifier->lpVtbl->Show(notifier, toast);
    }
    RELEASE(notifier);
    RELEASE(toast);
    WindowsDeleteString(group);
    WindowsDeleteString(tag);
    WindowsDeleteString(appID);
    call->result = result;
}

WLResult WLShowToast(const uint16_t *appID, const uint16_t *xml, const uint16_t *tag, const uint16_t *group) {
    ToastCall call = {.appID = appID, .xml = xml, .tag = tag, .group = group};
    return run(show, &call);
}

/// Removes one toast, or all of the application's if the call has no tag.
static void removeToasts(void *payload) {
    ToastCall *call = payload;
    HSTRING appID = NULL;
    HSTRING tag = NULL;
    HSTRING group = NULL;
    ToastHistory *history = NULL;
    HRESULT result = makeString(call->appID, &appID);
    if (SUCCEEDED(result)) {
        result = getHistory(&history);
    }
    if (SUCCEEDED(result) && call->tag) {
        result = makeString(call->tag, &tag);
        if (SUCCEEDED(result)) {
            result = makeString(call->group, &group);
        }
        if (SUCCEEDED(result)) {
            result = history->lpVtbl->RemoveGroupedTagWithId(history, tag, group, appID);
        }
    }
    else if (SUCCEEDED(result)) {
        result = history->lpVtbl->ClearWithId(history, appID);
    }
    RELEASE(history);
    WindowsDeleteString(group);
    WindowsDeleteString(tag);
    WindowsDeleteString(appID);
    call->result = result;
}

WLResult WLRemoveToast(const uint16_t *appID, const uint16_t *tag, const uint16_t *group) {
    ToastCall call = {.appID = appID, .tag = tag, .group = group};
    return run(removeToasts, &call);
}

WLResult WLRemoveAllToasts(const uint16_t *appID) {
    ToastCall call = {.appID = appID};
    return run(removeToasts, &call);
}

/// Reads whether the user lets the application show toasts.
static void readSetting(void *payload) {
    ToastCall *call = payload;
    HSTRING appID = NULL;
    ToastNotifier *notifier = NULL;
    ToastSetting setting = 0;
    HRESULT result = makeString(call->appID, &appID);
    if (SUCCEEDED(result)) {
        result = getNotifier(appID, &notifier);
    }
    if (SUCCEEDED(result)) {
        result = notifier->lpVtbl->get_Setting(notifier, &setting);
    }
    // `NotificationSetting.Enabled` is 0; the others say who disabled them.
    call->isEnabled = setting == 0;
    RELEASE(notifier);
    WindowsDeleteString(appID);
    call->result = result;
}

WLResult WLGetToastsEnabled(const uint16_t *appID, bool *isEnabled) {
    ToastCall call = {.appID = appID};
    WLResult result = run(readSetting, &call);
    *isEnabled = call.isEnabled;
    return result;
}

// Clicks

/// Callback given to ``WLObserveToastClicks``.
static WLToastClickHandler _Nullable clickHandler;
/// COM's registration of the activator's class, or `0` if there's none.
static DWORD registration;

// The activator and its class factory are static, so counting their references isn't needed.

/// `AddRef` and `Release` of the static objects.
static ULONG STDMETHODCALLTYPE countReference(void *object) {
    (void)object;
    return 1;
}

/// Answers a `QueryInterface` of the static `object`, which has `IUnknown` and the interface `own`.
static HRESULT query(void *object, REFIID identifier, const IID *own, void **answer) {
    if (!answer) {
        return E_POINTER;
    }
    bool hasInterface = IsEqualIID(identifier, &IID_IUnknown) || IsEqualIID(identifier, own);
    *answer = hasInterface ? object : NULL;
    return hasInterface ? S_OK : E_NOINTERFACE;
}

/// `QueryInterface` of the activator.
static HRESULT STDMETHODCALLTYPE queryActivator(
    INotificationActivationCallback *activator,
    REFIID identifier,
    void **answer
) {
    return query(activator, identifier, &activationCallbackID, answer);
}

/// Receives a click on a toast or on one of its buttons, on the windows thread.
static HRESULT STDMETHODCALLTYPE activate(
    INotificationActivationCallback *activator,
    LPCWSTR appID,
    LPCWSTR argument,
    const NOTIFICATION_USER_INPUT_DATA *inputs,
    ULONG inputCount
) {
    (void)activator;
    (void)appID;
    (void)inputs;
    (void)inputCount;
    WLToastClickHandler _Nullable handler = clickHandler;
    if (handler && argument) {
        handler(argument);
    }
    return S_OK;
}

static INotificationActivationCallbackVtbl activatorFunctions = {
    .QueryInterface = queryActivator,
    .AddRef = (ULONG(STDMETHODCALLTYPE *)(INotificationActivationCallback *))countReference,
    .Release = (ULONG(STDMETHODCALLTYPE *)(INotificationActivationCallback *))countReference,
    .Activate = activate,
};
static INotificationActivationCallback activator = {.lpVtbl = &activatorFunctions};

/// `QueryInterface` of the class factory.
static HRESULT STDMETHODCALLTYPE queryFactory(IClassFactory *factory, REFIID identifier, void **answer) {
    return query(factory, identifier, &IID_IClassFactory, answer);
}

/// Gives COM the activator.
static HRESULT STDMETHODCALLTYPE createInstance(
    IClassFactory *factory,
    IUnknown *outer,
    REFIID identifier,
    void **answer
) {
    (void)factory;
    if (outer) {
        return CLASS_E_NOAGGREGATION;
    }
    return queryActivator(&activator, identifier, answer);
}

/// Does nothing: the application decides when it ends, not COM.
static HRESULT STDMETHODCALLTYPE lockServer(IClassFactory *factory, BOOL locks) {
    (void)factory;
    (void)locks;
    return S_OK;
}

static IClassFactoryVtbl factoryFunctions = {
    .QueryInterface = queryFactory,
    .AddRef = (ULONG(STDMETHODCALLTYPE *)(IClassFactory *))countReference,
    .Release = (ULONG(STDMETHODCALLTYPE *)(IClassFactory *))countReference,
    .CreateInstance = createInstance,
    .LockServer = lockServer,
};
static IClassFactory factory = {.lpVtbl = &factoryFunctions};

/// Registers the activator's class with COM on the windows thread, where COM then calls it.
static void registerActivator(void *payload) {
    ToastCall *call = payload;
    CLSID identifier;
    HRESULT result = CLSIDFromString(call->appID, &identifier);
    if (SUCCEEDED(result)) {
        result = CoRegisterClassObject(
            &identifier,
            (IUnknown *)&factory,
            CLSCTX_LOCAL_SERVER,
            REGCLS_MULTIPLEUSE,
            &registration
        );
    }
    call->result = result;
}

WLResult WLObserveToastClicks(const uint16_t *activatorID, WLToastClickHandler handler) {
    if (clickHandler) {
        return HRESULT_FROM_WIN32(ERROR_ALREADY_INITIALIZED);
    }
    clickHandler = handler;
    ToastCall call = {.appID = activatorID};
    WLResult result = run(registerActivator, &call);
    if (FAILED(result)) {
        clickHandler = NULL;
    }
    return result;
}

void WLToastEnd(void) {
    if (registration) {
        CoRevokeClassObject(registration);
        registration = 0;
    }
}
