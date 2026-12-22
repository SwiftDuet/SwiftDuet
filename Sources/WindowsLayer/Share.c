// The system's share window: what it receives, and what the user chooses.
//
// The share window isn't modal and belongs to another process: showing it returns at once, it asks for the content with
// an event, and the user's choice arrives with others. The events arrive on the windows thread, which shows it.

#include "Runtime.h"
#include <process.h>
#include <shobjidl_core.h>
#include <stdlib.h>
#include <windows.applicationmodel.datatransfer.h>
#include <windows.foundation.h>
#include <windows.storage.h>

// Windows Runtime names, shortened from those of the SDK's headers for C.
typedef __x_ABI_CWindows_CApplicationModel_CDataTransfer_CIDataPackage DataPackage;
typedef __x_ABI_CWindows_CApplicationModel_CDataTransfer_CIDataPackage2 DataPackage2;
typedef __x_ABI_CWindows_CApplicationModel_CDataTransfer_CIDataPackage3 DataPackage3;
typedef __x_ABI_CWindows_CApplicationModel_CDataTransfer_CIDataPackage4 DataPackage4;
typedef __x_ABI_CWindows_CApplicationModel_CDataTransfer_CIDataPackagePropertySet DataPackageProperties;
typedef __x_ABI_CWindows_CApplicationModel_CDataTransfer_CIDataRequest DataRequest;
typedef __x_ABI_CWindows_CApplicationModel_CDataTransfer_CIDataRequestedEventArgs DataRequestedArguments;
typedef __x_ABI_CWindows_CApplicationModel_CDataTransfer_CIDataTransferManager TransferManager;
typedef __x_ABI_CWindows_CApplicationModel_CDataTransfer_CIDataTransferManagerStatics2 TransferManagerStatics;
typedef __x_ABI_CWindows_CFoundation_CIUriRuntimeClass Uri;
typedef __x_ABI_CWindows_CFoundation_CIUriRuntimeClassFactory UriFactory;
typedef __x_ABI_CWindows_CStorage_CIStorageFile StorageFile;
typedef __x_ABI_CWindows_CStorage_CIStorageFileStatics StorageFileStatics;
typedef __x_ABI_CWindows_CStorage_CIStorageItem StorageItem;
typedef __FIAsyncOperation_1_Windows__CStorage__CStorageFile StorageFileOperation;

// The interfaces' identifiers, which the SDK's headers only declare for C.
static const IID agileObjectID =
    {0x94ea2b94, 0xe9cc, 0x49e0, {0xc0, 0xff, 0xee, 0x64, 0xca, 0x8f, 0x5b, 0x90}};
static const IID inspectableID =
    {0xaf86e2e0, 0xb12d, 0x4c6a, {0x9c, 0x5a, 0xd7, 0xaa, 0x65, 0x10, 0x1e, 0x90}};
static const IID asyncInfoID =
    {0x00000036, 0x0000, 0x0000, {0xc0, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x46}};
static const IID dataPackageID =
    {0x61ebf5c7, 0xefea, 0x4346, {0x95, 0x54, 0x98, 0x1d, 0x7e, 0x19, 0x8f, 0xfe}};
static const IID dataPackage2ID =
    {0x041c1fe9, 0x2409, 0x45e1, {0xa5, 0x38, 0x4c, 0x53, 0xee, 0xee, 0x04, 0xa7}};
static const IID dataPackage3ID =
    {0x88f31f5d, 0x787b, 0x4d32, {0x96, 0x5a, 0xa9, 0x83, 0x81, 0x05, 0xa0, 0x56}};
static const IID dataPackage4ID =
    {0x13a24ec8, 0x9382, 0x536f, {0x85, 0x2a, 0x30, 0x45, 0xe1, 0xb2, 0x9a, 0x3b}};
static const IID transferManagerID =
    {0xa5caee9b, 0x8708, 0x49d1, {0x8d, 0x36, 0x67, 0xd2, 0x5a, 0x8d, 0xa0, 0x0c}};
static const IID transferManagerStaticsID =
    {0xc54ec2ec, 0x9f97, 0x4d63, {0x98, 0x68, 0x39, 0x5e, 0x27, 0x1a, 0xd8, 0xf5}};
static const IID transferManagerInteropID =
    {0x3a3dcd6c, 0x3eab, 0x43dc, {0xbc, 0xde, 0x45, 0x67, 0x1c, 0xe8, 0x00, 0xc8}};
static const IID uriFactoryID =
    {0x44a9796f, 0x723e, 0x4fdf, {0xa2, 0x18, 0x03, 0x3e, 0x75, 0xb0, 0xc0, 0x84}};
static const IID storageFileStaticsID =
    {0x5984c710, 0xdaf2, 0x43c8, {0x8b, 0xb4, 0xa4, 0xd3, 0xea, 0xcf, 0xd0, 0x3f}};
static const IID storageItemID =
    {0x4207a996, 0xca2f, 0x42f7, {0xbd, 0xe8, 0x8b, 0x10, 0x45, 0x7a, 0x7f, 0x30}};

// Those of the generic interfaces, which the Windows Runtime derives from the names and identifiers of their types.
/// `IIterable<IStorageItem>`.
static const IID storageItemsID =
    {0xbb8b8418, 0x65d1, 0x544b, {0xb0, 0x83, 0x6d, 0x17, 0x2f, 0x56, 0x8c, 0x73}};
/// `IIterator<IStorageItem>`.
static const IID storageItemIteratorID =
    {0x05b487c2, 0x3830, 0x5d3c, {0x98, 0xda, 0x25, 0xfa, 0x11, 0x54, 0x2d, 0xbd}};
/// `TypedEventHandler<DataTransferManager, DataRequestedEventArgs>`.
static const IID dataRequestedID =
    {0xec6f9cc8, 0x46d0, 0x5e0e, {0xb4, 0xd2, 0x7d, 0x77, 0x73, 0xae, 0x37, 0xa0}};
/// `TypedEventHandler<DataTransferManager, TargetApplicationChosenEventArgs>`.
static const IID targetChosenID =
    {0xc4ac1ba2, 0x7851, 0x5a44, {0xbc, 0x8d, 0x3d, 0x7c, 0x71, 0x3f, 0x1f, 0x41}};
/// `TypedEventHandler<DataPackage, ShareCompletedEventArgs>`.
static const IID shareCompletedID =
    {0xf8f7e24a, 0x56fe, 0x58df, {0xbc, 0x15, 0x23, 0x65, 0xae, 0xc0, 0x39, 0x66}};
/// `TypedEventHandler<DataPackage, Object>`.
static const IID shareCanceledID =
    {0xc156b0c3, 0x1cbc, 0x5ca4, {0x90, 0x1c, 0x62, 0xc5, 0xa8, 0xca, 0x5c, 0xb5}};

static const wchar_t transferManagerName[] = L"Windows.ApplicationModel.DataTransfer.DataTransferManager";
static const wchar_t dataPackageName[] = L"Windows.ApplicationModel.DataTransfer.DataPackage";

// The files, as a collection of the Windows Runtime

/// The files to share, as the `IIterable<IStorageItem>` that a data package takes.
typedef struct {
    /// COM vtable pointer (must be the first member).
    const void *functions;
    volatile LONG references;
    size_t count;
    StorageItem *files[];
} StorageItems;

/// An `IIterator<IStorageItem>` over `items`.
typedef struct {
    /// COM vtable pointer (must be the first member).
    const void *functions;
    volatile LONG references;
    /// The files, retained.
    StorageItems *items;
    size_t index;
} StorageItemIterator;

/// COM vtable layout of `IIterable<IStorageItem>`.
typedef struct {
    HRESULT(STDMETHODCALLTYPE *query)(StorageItems *items, REFIID identifier, void **answer);
    ULONG(STDMETHODCALLTYPE *addReference)(StorageItems *items);
    ULONG(STDMETHODCALLTYPE *release)(StorageItems *items);
    HRESULT(STDMETHODCALLTYPE *getIdentifiers)(void *object, ULONG *count, IID **identifiers);
    HRESULT(STDMETHODCALLTYPE *getClassName)(void *object, HSTRING *name);
    HRESULT(STDMETHODCALLTYPE *getTrustLevel)(void *object, TrustLevel *level);
    HRESULT(STDMETHODCALLTYPE *first)(StorageItems *items, StorageItemIterator **iterator);
} StorageItemsFunctions;

/// COM vtable layout of `IIterator<IStorageItem>`.
typedef struct {
    HRESULT(STDMETHODCALLTYPE *query)(StorageItemIterator *iterator, REFIID identifier, void **answer);
    ULONG(STDMETHODCALLTYPE *addReference)(StorageItemIterator *iterator);
    ULONG(STDMETHODCALLTYPE *release)(StorageItemIterator *iterator);
    HRESULT(STDMETHODCALLTYPE *getIdentifiers)(void *object, ULONG *count, IID **identifiers);
    HRESULT(STDMETHODCALLTYPE *getClassName)(void *object, HSTRING *name);
    HRESULT(STDMETHODCALLTYPE *getTrustLevel)(void *object, TrustLevel *level);
    HRESULT(STDMETHODCALLTYPE *getCurrent)(StorageItemIterator *iterator, StorageItem **item);
    HRESULT(STDMETHODCALLTYPE *getHasCurrent)(StorageItemIterator *iterator, boolean *hasCurrent);
    HRESULT(STDMETHODCALLTYPE *moveNext)(StorageItemIterator *iterator, boolean *hasCurrent);
    HRESULT(STDMETHODCALLTYPE *getMany)(
        StorageItemIterator *iterator,
        UINT32 capacity,
        StorageItem **items,
        UINT32 *count
    );
} StorageItemIteratorFunctions;

/// Answers a `QueryInterface` of `object`, which counts its references in `references` and can be used from any thread.
///
/// - Parameters:
///   - own: The interface that the object has.
///   - isInspectable: Whether it's one of the Windows Runtime's, which have `IInspectable` too, unlike the handlers.
static HRESULT query(
    void *object,
    volatile LONG *references,
    REFIID identifier,
    const IID *own,
    bool isInspectable,
    void **answer
) {
    if (!answer) {
        return E_POINTER;
    }
    bool hasInterface = IsEqualIID(identifier, &IID_IUnknown) || IsEqualIID(identifier, own)
        || IsEqualIID(identifier, &agileObjectID) || (isInspectable && IsEqualIID(identifier, &inspectableID));
    if (!hasInterface) {
        *answer = NULL;
        return E_NOINTERFACE;
    }
    InterlockedIncrement(references);
    *answer = object;
    return S_OK;
}

/// `IInspectable::GetIids`, which gives none: only language projections use it.
static HRESULT STDMETHODCALLTYPE getIdentifiers(void *object, ULONG *count, IID **identifiers) {
    (void)object;
    *count = 0;
    *identifiers = NULL;
    return S_OK;
}

/// `IInspectable::GetRuntimeClassName`, which gives an empty name.
static HRESULT STDMETHODCALLTYPE getClassName(void *object, HSTRING *name) {
    (void)object;
    *name = NULL;
    return S_OK;
}

/// `IInspectable::GetTrustLevel`.
static HRESULT STDMETHODCALLTYPE getTrustLevel(void *object, TrustLevel *level) {
    (void)object;
    *level = BaseTrust;
    return S_OK;
}

/// `QueryInterface` of the collection.
static HRESULT STDMETHODCALLTYPE queryItems(StorageItems *items, REFIID identifier, void **answer) {
    return query(items, &items->references, identifier, &storageItemsID, true, answer);
}

/// `AddRef` of the collection.
static ULONG STDMETHODCALLTYPE retainItems(StorageItems *items) {
    return (ULONG)InterlockedIncrement(&items->references);
}

/// `Release` of the collection.
static ULONG STDMETHODCALLTYPE releaseItems(StorageItems *items) {
    LONG references = InterlockedDecrement(&items->references);
    if (references == 0) {
        for (size_t index = 0; index < items->count; index += 1) {
            WL_RELEASE(items->files[index]);
        }
        free(items);
    }
    return (ULONG)references;
}

/// `QueryInterface` of the iterator.
static HRESULT STDMETHODCALLTYPE queryIterator(StorageItemIterator *iterator, REFIID identifier, void **answer) {
    return query(iterator, &iterator->references, identifier, &storageItemIteratorID, true, answer);
}

/// `AddRef` of the iterator.
static ULONG STDMETHODCALLTYPE retainIterator(StorageItemIterator *iterator) {
    return (ULONG)InterlockedIncrement(&iterator->references);
}

/// `Release` of the iterator.
static ULONG STDMETHODCALLTYPE releaseIterator(StorageItemIterator *iterator) {
    LONG references = InterlockedDecrement(&iterator->references);
    if (references == 0) {
        releaseItems(iterator->items);
        free(iterator);
    }
    return (ULONG)references;
}

/// `IIterator::get_Current`.
static HRESULT STDMETHODCALLTYPE getCurrent(StorageItemIterator *iterator, StorageItem **item) {
    if (iterator->index >= iterator->items->count) {
        *item = NULL;
        return E_BOUNDS;
    }
    *item = iterator->items->files[iterator->index];
    (*item)->lpVtbl->AddRef(*item);
    return S_OK;
}

/// `IIterator::get_HasCurrent`.
static HRESULT STDMETHODCALLTYPE getHasCurrent(StorageItemIterator *iterator, boolean *hasCurrent) {
    *hasCurrent = iterator->index < iterator->items->count;
    return S_OK;
}

/// `IIterator::MoveNext`.
static HRESULT STDMETHODCALLTYPE moveNext(StorageItemIterator *iterator, boolean *hasCurrent) {
    if (iterator->index < iterator->items->count) {
        iterator->index += 1;
    }
    return getHasCurrent(iterator, hasCurrent);
}

/// `IIterator::GetMany`.
static HRESULT STDMETHODCALLTYPE getMany(
    StorageItemIterator *iterator,
    UINT32 capacity,
    StorageItem **items,
    UINT32 *count
) {
    *count = 0;
    while (*count < capacity && SUCCEEDED(getCurrent(iterator, &items[*count]))) {
        *count += 1;
        iterator->index += 1;
    }
    return S_OK;
}

static const StorageItemIteratorFunctions iteratorFunctions = {
    .query = queryIterator,
    .addReference = retainIterator,
    .release = releaseIterator,
    .getIdentifiers = getIdentifiers,
    .getClassName = getClassName,
    .getTrustLevel = getTrustLevel,
    .getCurrent = getCurrent,
    .getHasCurrent = getHasCurrent,
    .moveNext = moveNext,
    .getMany = getMany,
};

/// `IIterable::First`.
static HRESULT STDMETHODCALLTYPE makeIterator(StorageItems *items, StorageItemIterator **iterator) {
    StorageItemIterator *made = WLNew(StorageItemIterator);
    retainItems(items);
    *made = (StorageItemIterator){.functions = &iteratorFunctions, .references = 1, .items = items};
    *iterator = made;
    return S_OK;
}

static const StorageItemsFunctions itemsFunctions = {
    .query = queryItems,
    .addReference = retainItems,
    .release = releaseItems,
    .getIdentifiers = getIdentifiers,
    .getClassName = getClassName,
    .getTrustLevel = getTrustLevel,
    .first = makeIterator,
};

// Share sheets

struct WLShareSheet {
    /// Reference count: 1 for the caller, 1 while it's shown, and 1 for each piece of work and event handler.
    volatile LONG references;
    /// Set if cancellation was requested, also for the thread that opens the files.
    volatile LONG isCancelled;
    wchar_t *title;
    wchar_t *text;
    wchar_t *link;
    wchar_t **paths;
    size_t pathCount;
    /// The files at `paths`, once they're open, or `NULL`.
    StorageItems *files;
    /// How opening the files ended.
    HRESULT filesResult;
    // The rest belongs to the windows thread once the sheet is shown.
    /// The window it's shown over, or `NULL` once it ended.
    WLWindow *owner;
    WLShareCompletion completion;
    void *context;
    /// Whether the share window is being prepared, when an end has to wait: calls to other processes handle the
    /// thread's work meanwhile.
    bool isPreparing;
    /// Whether it ended while it was being prepared, and how.
    bool endedEarly;
    HRESULT earlyResult;
    /// The objects that send events, or `NULL`, with the handlers' registrations.
    TransferManager *manager;
    EventRegistrationToken dataRequested;
    EventRegistrationToken targetChosen;
    DataPackage *package;
    DataPackage3 *completedPackage;
    EventRegistrationToken shareCompleted;
    DataPackage4 *canceledPackage;
    EventRegistrationToken shareCanceled;
};

WLShareSheet *WLShareSheetCreate(const WLShareContent *content) {
    WLShareSheet *sheet = WLNew(WLShareSheet);
    sheet->references = 1;
    sheet->title = WLCopy(content->title);
    sheet->text = WLCopy(content->text);
    sheet->link = WLCopy(content->link);
    sheet->pathCount = content->fileCount;
    if (content->fileCount > 0) {
        sheet->paths = WLAllocate(content->fileCount * sizeof(wchar_t *));
        for (size_t index = 0; index < content->fileCount; index += 1) {
            sheet->paths[index] = WLCopy(content->files[index]);
        }
    }
    return sheet;
}

/// Increments `sheet`'s reference count.
static void retain(WLShareSheet *sheet) {
    InterlockedIncrement(&sheet->references);
}

/// Decrements the reference count of `payload` (`WLShareSheet *`) and frees it when it reaches zero.
static void release(void *payload) {
    WLShareSheet *sheet = payload;
    if (InterlockedDecrement(&sheet->references) != 0) {
        return;
    }
    if (sheet->files) {
        releaseItems(sheet->files);
    }
    for (size_t index = 0; index < sheet->pathCount; index += 1) {
        free(sheet->paths[index]);
    }
    free(sheet->paths);
    free(sheet->title);
    free(sheet->text);
    free(sheet->link);
    free(sheet);
}

void WLShareSheetRelease(WLShareSheet *sheet) {
    WLPost(release, sheet);
}

/// Stops receiving events and releases the objects that send them.
static void detach(WLShareSheet *sheet) {
    if (sheet->manager) {
        sheet->manager->lpVtbl->remove_DataRequested(sheet->manager, sheet->dataRequested);
        sheet->manager->lpVtbl->remove_TargetApplicationChosen(sheet->manager, sheet->targetChosen);
    }
    if (sheet->completedPackage) {
        sheet->completedPackage->lpVtbl->remove_ShareCompleted(sheet->completedPackage, sheet->shareCompleted);
    }
    if (sheet->canceledPackage) {
        sheet->canceledPackage->lpVtbl->remove_ShareCanceled(sheet->canceledPackage, sheet->shareCanceled);
    }
    WL_RELEASE(sheet->manager);
    WL_RELEASE(sheet->completedPackage);
    WL_RELEASE(sheet->canceledPackage);
    // The application that receives the content keeps the package while it reads it.
    WL_RELEASE(sheet->package);
    sheet->manager = NULL;
    sheet->completedPackage = NULL;
    sheet->canceledPackage = NULL;
    sheet->package = NULL;
}

/// Ends `sheet` with `result`, the first time it's called, on the windows thread.
static void end(WLShareSheet *sheet, HRESULT result) {
    WLWindow *owner = sheet->owner;
    if (!owner) {
        return;
    }
    if (sheet->isPreparing) {
        if (!sheet->endedEarly) {
            sheet->endedEarly = true;
            sheet->earlyResult = result;
        }
        return;
    }
    sheet->owner = NULL;
    detach(sheet);
    sheet->completion(sheet->context, result);
    // `owner` may be destroyed here if destruction was deferred.
    WLWindowDialogEnded(owner);
    release(sheet);
}

/// Ends `payload` (`WLShareSheet *`) because the user chose an application.
static void finishShared(void *payload) {
    end(payload, S_OK);
    release(payload);
}

/// Ends `payload` (`WLShareSheet *`) because the user, or the application, gave up.
static void finishCancelled(void *payload) {
    end(payload, WL_CANCELLED);
    release(payload);
}

void WLShareSheetCancel(WLShareSheet *sheet) {
    // Mark cancelled immediately in case the files are still being opened.
    InterlockedExchange(&sheet->isCancelled, TRUE);
    retain(sheet);
    WLPost(finishCancelled, sheet);
}

// Events

/// A handler of one of the events, a `TypedEventHandler` of the Windows Runtime.
typedef struct EventHandler {
    /// COM vtable pointer (must be the first member).
    const void *functions;
    volatile LONG references;
    const IID *identifier;
    /// The share sheet, retained.
    WLShareSheet *sheet;
    /// What the event does, with its arguments.
    void (*body)(WLShareSheet *sheet, void *arguments);
} EventHandler;

/// COM vtable layout of a `TypedEventHandler`, whose events all have an object as arguments.
typedef struct {
    HRESULT(STDMETHODCALLTYPE *query)(EventHandler *handler, REFIID identifier, void **answer);
    ULONG(STDMETHODCALLTYPE *addReference)(EventHandler *handler);
    ULONG(STDMETHODCALLTYPE *release)(EventHandler *handler);
    HRESULT(STDMETHODCALLTYPE *invoke)(EventHandler *handler, void *sender, void *arguments);
} EventHandlerFunctions;

/// `QueryInterface` of a handler.
static HRESULT STDMETHODCALLTYPE queryHandler(EventHandler *handler, REFIID identifier, void **answer) {
    return query(handler, &handler->references, identifier, handler->identifier, false, answer);
}

/// `AddRef` of a handler.
static ULONG STDMETHODCALLTYPE retainHandler(EventHandler *handler) {
    return (ULONG)InterlockedIncrement(&handler->references);
}

/// `Release` of a handler.
static ULONG STDMETHODCALLTYPE releaseHandler(EventHandler *handler) {
    LONG references = InterlockedDecrement(&handler->references);
    if (references == 0) {
        release(handler->sheet);
        free(handler);
    }
    return (ULONG)references;
}

/// `Invoke` of a handler.
static HRESULT STDMETHODCALLTYPE invokeHandler(EventHandler *handler, void *sender, void *arguments) {
    (void)sender;
    handler->body(handler->sheet, arguments);
    return S_OK;
}

static const EventHandlerFunctions handlerFunctions = {queryHandler, retainHandler, releaseHandler, invokeHandler};

/// Makes a handler with a reference count of 1.
static EventHandler *makeHandler(
    WLShareSheet *sheet,
    const IID *identifier,
    void (*body)(WLShareSheet *sheet, void *arguments)
) {
    EventHandler *handler = WLNew(EventHandler);
    retain(sheet);
    *handler = (EventHandler){
        .functions = &handlerFunctions,
        .references = 1,
        .identifier = identifier,
        .sheet = sheet,
        .body = body,
    };
    return handler;
}

/// Gives the content to the share window, which asks for it once it's shown.
static void provideData(WLShareSheet *sheet, void *arguments) {
    DataRequestedArguments *requested = arguments;
    DataRequest *request = NULL;
    if (!requested || !sheet->package) {
        return;
    }
    HRESULT result = requested->lpVtbl->get_Request(requested, &request);
    if (SUCCEEDED(result)) {
        result = request->lpVtbl->put_Data(request, sheet->package);
    }
    WLCheck(result, L"DataRequest.Data");
    WL_RELEASE(request);
}

// The handlers below leave the end for later, because it removes them while they run.

/// Notes that the user chose an application, or that it received the content, whichever comes first.
static void noteShared(WLShareSheet *sheet, void *arguments) {
    (void)arguments;
    retain(sheet);
    WLPost(finishShared, sheet);
}

/// Notes that the user dismissed the share window.
static void noteCancelled(WLShareSheet *sheet, void *arguments) {
    (void)arguments;
    retain(sheet);
    WLPost(finishCancelled, sheet);
}

// The files

/// The value of `AsyncStatus` for an operation that is still running, and for one that succeeded.
#define ASYNC_STARTED 0
#define ASYNC_COMPLETED 1

/// Waits for `operation`, unless `sheet` is cancelled. Not for the windows thread.
static HRESULT waitForFile(StorageFileOperation *operation, const WLShareSheet *sheet) {
    IAsyncInfo *info = NULL;
    HRESULT result = operation->lpVtbl->QueryInterface(operation, &asyncInfoID, (void **)&info);
    if (FAILED(result)) {
        return result;
    }
    AsyncStatus status = ASYNC_STARTED;
    result = info->lpVtbl->get_Status(info, &status);
    while (SUCCEEDED(result) && (int)status == ASYNC_STARTED) {
        if (sheet->isCancelled) {
            info->lpVtbl->Cancel(info);
            result = WL_CANCELLED;
            break;
        }
        Sleep(5);
        result = info->lpVtbl->get_Status(info, &status);
    }
    if (SUCCEEDED(result) && (int)status != ASYNC_COMPLETED) {
        HRESULT error = E_FAIL;
        info->lpVtbl->get_ErrorCode(info, &error);
        result = FAILED(error) ? error : E_FAIL;
    }
    WL_RELEASE(info);
    return result;
}

/// Opens the file at `path`.
static HRESULT openFile(
    StorageFileStatics *statics,
    const wchar_t *path,
    const WLShareSheet *sheet,
    StorageItem **item
) {
    HSTRING string = NULL;
    StorageFileOperation *operation = NULL;
    StorageFile *file = NULL;
    HRESULT result = WLMakeString(path, &string);
    if (SUCCEEDED(result)) {
        result = statics->lpVtbl->GetFileFromPathAsync(statics, string, &operation);
    }
    if (SUCCEEDED(result)) {
        result = waitForFile(operation, sheet);
    }
    if (SUCCEEDED(result)) {
        result = operation->lpVtbl->GetResults(operation, &file);
    }
    if (SUCCEEDED(result)) {
        result = file->lpVtbl->QueryInterface(file, &storageItemID, (void **)item);
    }
    WL_RELEASE(file);
    WL_RELEASE(operation);
    WindowsDeleteString(string);
    return result;
}

static void showWindow(void *payload);

/// Entry point of the thread that opens the files of `argument` (`WLShareSheet *`), which may be slow on a network, and
/// then leaves the share window to the windows thread.
static unsigned __stdcall openFiles(void *argument) {
    WLShareSheet *sheet = argument;
    StorageFileStatics *statics = NULL;
    HRESULT result = RoInitialize(RO_INIT_MULTITHREADED);
    bool isInitialized = SUCCEEDED(result);
    StorageItems *items = WLAllocate(sizeof(StorageItems) + sheet->pathCount * sizeof(StorageItem *));
    items->functions = &itemsFunctions;
    items->references = 1;
    if (SUCCEEDED(result)) {
        result = WLGetFactory(L"Windows.Storage.StorageFile", &storageFileStaticsID, (void **)&statics);
    }
    while (SUCCEEDED(result) && items->count < sheet->pathCount) {
        result = openFile(statics, sheet->paths[items->count], sheet, &items->files[items->count]);
        if (SUCCEEDED(result)) {
            items->count += 1;
        }
    }
    WL_RELEASE(statics);
    sheet->files = items;
    sheet->filesResult = result;
    if (isInitialized) {
        RoUninitialize();
    }
    // The thread's reference passes to the work.
    WLPost(showWindow, sheet);
    return 0;
}

// The content

/// Puts `link` in `package`.
static HRESULT setLink(DataPackage *package, const wchar_t *link) {
    HSTRING string = NULL;
    UriFactory *factory = NULL;
    Uri *uri = NULL;
    DataPackage2 *newer = NULL;
    HRESULT result = WLMakeString(link, &string);
    if (SUCCEEDED(result)) {
        result = WLGetFactory(L"Windows.Foundation.Uri", &uriFactoryID, (void **)&factory);
    }
    if (SUCCEEDED(result)) {
        result = factory->lpVtbl->CreateUri(factory, string, &uri);
    }
    if (SUCCEEDED(result)) {
        result = package->lpVtbl->QueryInterface(package, &dataPackage2ID, (void **)&newer);
    }
    if (SUCCEEDED(result)) {
        result = newer->lpVtbl->SetWebLink(newer, uri);
    }
    WL_RELEASE(newer);
    WL_RELEASE(uri);
    WL_RELEASE(factory);
    WindowsDeleteString(string);
    return result;
}

/// Puts `title` in `package`.
static HRESULT setTitle(DataPackage *package, const wchar_t *title) {
    HSTRING string = NULL;
    DataPackageProperties *properties = NULL;
    HRESULT result = WLMakeString(title, &string);
    if (SUCCEEDED(result)) {
        result = package->lpVtbl->get_Properties(package, &properties);
    }
    if (SUCCEEDED(result)) {
        result = properties->lpVtbl->put_Title(properties, string);
    }
    WL_RELEASE(properties);
    WindowsDeleteString(string);
    return result;
}

/// Makes `sheet`'s data package, and observes how sharing it ends.
static HRESULT makePackage(WLShareSheet *sheet) {
    HRESULT result = WLMakeObject(dataPackageName, &dataPackageID, (void **)&sheet->package);
    if (FAILED(result)) {
        return result;
    }
    DataPackage *package = sheet->package;
    result = setTitle(package, sheet->title);
    if (SUCCEEDED(result) && sheet->text) {
        HSTRING text = NULL;
        result = WLMakeString(sheet->text, &text);
        if (SUCCEEDED(result)) {
            result = package->lpVtbl->SetText(package, text);
        }
        WindowsDeleteString(text);
    }
    if (SUCCEEDED(result) && sheet->link) {
        result = setLink(package, sheet->link);
    }
    if (SUCCEEDED(result) && sheet->files) {
        result = package->lpVtbl->SetStorageItemsReadOnly(package, (void *)sheet->files);
    }
    if (SUCCEEDED(result)) {
        result = package->lpVtbl->QueryInterface(package, &dataPackage3ID, (void **)&sheet->completedPackage);
    }
    if (SUCCEEDED(result)) {
        EventHandler *handler = makeHandler(sheet, &shareCompletedID, noteShared);
        result = sheet->completedPackage->lpVtbl->add_ShareCompleted(
            sheet->completedPackage,
            (void *)handler,
            &sheet->shareCompleted
        );
        releaseHandler(handler);
    }
    if (SUCCEEDED(result)) {
        result = package->lpVtbl->QueryInterface(package, &dataPackage4ID, (void **)&sheet->canceledPackage);
    }
    if (SUCCEEDED(result)) {
        EventHandler *handler = makeHandler(sheet, &shareCanceledID, noteCancelled);
        result = sheet->canceledPackage->lpVtbl->add_ShareCanceled(
            sheet->canceledPackage,
            (void *)handler,
            &sheet->shareCanceled
        );
        releaseHandler(handler);
    }
    return result;
}

// Showing

/// Gets the object that shares for the window `handle`, and observes what it asks and what the user chooses.
static HRESULT makeManager(WLShareSheet *sheet, IDataTransferManagerInterop *interop, HWND handle) {
    HRESULT result = interop->lpVtbl->GetForWindow(interop, handle, &transferManagerID, (void **)&sheet->manager);
    if (SUCCEEDED(result)) {
        EventHandler *handler = makeHandler(sheet, &dataRequestedID, provideData);
        result = sheet->manager->lpVtbl->add_DataRequested(sheet->manager, (void *)handler, &sheet->dataRequested);
        releaseHandler(handler);
    }
    if (SUCCEEDED(result)) {
        EventHandler *handler = makeHandler(sheet, &targetChosenID, noteShared);
        result = sheet->manager->lpVtbl->add_TargetApplicationChosen(
            sheet->manager,
            (void *)handler,
            &sheet->targetChosen
        );
        releaseHandler(handler);
    }
    return result;
}

/// Shows the share window for `payload` (`WLShareSheet *`), whose files are open, unless it ended meanwhile.
static void showWindow(void *payload) {
    WLShareSheet *sheet = payload;
    if (sheet->owner) {
        HWND handle = sheet->owner->handle;
        IDataTransferManagerInterop *interop = NULL;
        HRESULT result = sheet->filesResult;
        sheet->isPreparing = true;
        if (SUCCEEDED(result)) {
            result = makePackage(sheet);
        }
        if (SUCCEEDED(result)) {
            result = WLGetFactory(transferManagerName, &transferManagerInteropID, (void **)&interop);
        }
        if (SUCCEEDED(result)) {
            result = makeManager(sheet, interop, handle);
        }
        if (SUCCEEDED(result) && !sheet->endedEarly) {
            if (IsIconic(handle)) {
                ShowWindow(handle, SW_RESTORE);
            }
            result = interop->lpVtbl->ShowShareUIForWindow(interop, handle);
        }
        WL_RELEASE(interop);
        sheet->isPreparing = false;
        if (sheet->endedEarly) {
            end(sheet, sheet->earlyResult);
        }
        else if (FAILED(result)) {
            end(sheet, result);
        }
    }
    release(sheet);
}

/// Starts showing `payload` (`WLShareSheet *`), whose reference it takes.
static void start(void *payload) {
    WLShareSheet *sheet = payload;
    WLWindowDialogStarted(sheet->owner);
    if (sheet->isCancelled) {
        end(sheet, WL_CANCELLED);
        return;
    }
    retain(sheet);
    if (sheet->pathCount == 0) {
        showWindow(sheet);
        return;
    }
    // Keeps COM's multithreaded apartment, where the files are opened, for as long as the process runs: the application
    // that receives them may read them after the sheet, and the thread that opened them, are gone.
    static CO_MTA_USAGE_COOKIE apartment;
    if (!apartment) {
        WLCheck(CoIncrementMTAUsage(&apartment), L"CoIncrementMTAUsage");
    }
    HANDLE thread = (HANDLE)_beginthreadex(NULL, 0, openFiles, sheet, 0, NULL);
    if (thread) {
        CloseHandle(thread);
    }
    else {
        end(sheet, E_FAIL);
        release(sheet);
    }
}

void WLShareSheetShow(WLShareSheet *sheet, WLWindow *owner, WLShareCompletion completion, void *context) {
    sheet->owner = owner;
    sheet->completion = completion;
    sheet->context = context;
    retain(sheet);
    WLPost(start, sheet);
}

// Support

/// Writes in `payload` (`bool *`) whether the system can share, and tells when the user gives up.
static void readSupport(void *payload) {
    bool *isSupported = payload;
    TransferManagerStatics *statics = NULL;
    DataPackage4 *package = NULL;
    boolean canShare = false;
    HRESULT result = WLGetFactory(transferManagerName, &transferManagerStaticsID, (void **)&statics);
    if (SUCCEEDED(result)) {
        result = statics->lpVtbl->IsSupported(statics, &canShare);
    }
    if (SUCCEEDED(result)) {
        result = WLMakeObject(dataPackageName, &dataPackage4ID, (void **)&package);
    }
    *isSupported = SUCCEEDED(result) && canShare;
    WL_RELEASE(package);
    WL_RELEASE(statics);
}

bool WLShareIsSupported(void) {
    bool isSupported = false;
    if (SUCCEEDED(WLStart())) {
        WLRun(readSupport, &isSupported);
    }
    return isSupported;
}
