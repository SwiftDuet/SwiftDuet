import CGTK
import Foundation
import Synchronization

// MARK: - GTKThread

/// Manages the dedicated GTK thread that initialises GTK, owns all GTK windows and WebKit webviews, and runs the GLib
/// main loop.
///
/// GTK and WebKitGTK must always be used from the same thread, which `@MainActor` does not guarantee: when Dispatch's
/// `dispatchMain()` drives the main queue (such as during tests), work may execute on any Dispatch thread, and running
/// the GLib main loop would otherwise block the main queue. For this reason, GTK runs on its own thread (matching how
/// Win32 windows operate on Windows), leaving the main thread solely for the main actor.
///
/// Objects that live on the GTK thread, such as ``GTKWindow`` and ``WebKitView``, must only be used there. The main
/// actor enqueues work in FIFO order using ``post(_:)``, and uses ``sync(_:)`` only when it needs a return value;
/// earlier operations always complete before later ones begin. The GTK thread never blocks waiting for the main actor
/// (which could itself be waiting on GTK); instead, it forwards events asynchronously via `@MainActor` tasks in order.
enum GTKThread {
    /// Queued work items for the GTK thread and whether a GLib idle source is currently scheduled to drain them.
    private static let queue = Mutex<(work: [@Sendable () -> Void], isScheduled: Bool)>(([], false))
    /// The POSIX thread handle once the GTK thread has started.
    private static let thread = Mutex<pthread_t?>(nil)
    /// The GTK application instance that owns all windows. Created and used exclusively on the GTK thread.
    private(set) nonisolated(unsafe) static var application: UnsafeMutablePointer<GtkApplication>!

    /// Starts the GTK thread on first call and waits until GTK is initialised.
    static func start() {
        _ = isStarted
    }

    /// Whether the GTK thread has started.
    private static let isStarted: Bool = {
        let ready = DispatchSemaphore(value: 0)
        let thread = Thread {
            run(ready: ready)
        }
        thread.name = "SwiftDuet GTK"
        thread.start()
        ready.wait()
        return true
    }()

    /// Whether the caller is executing on the GTK thread.
    static var isCurrent: Bool {
        guard let gtk = thread.withLock({ $0 }) else {
            return false
        }
        return pthread_equal(pthread_self(), gtk) != 0
    }

    /// Initialises GTK, registers the application instance, signals `ready`, and enters the GLib main loop permanently.
    ///
    /// GLib's program name defaults to the executable name unless the application has already set one, because GTK 4 no
    /// longer reads it from the command line and registering without `g_application_run` skips that step. GTK sets this
    /// name as the window class on X11 and the `app_id` on Wayland so desktops can match it against the `.desktop`
    /// file's `StartupWMClass`; otherwise both remain empty.
    ///
    /// In a Flatpak, it's the application's identifier instead. WebKitGTK names the sandbox of a page's process after
    /// it, and Flatpak refuses one that isn't named after the application, which would then stop.
    private static func run(ready: DispatchSemaphore) {
        thread.withLock { $0 = pthread_self() }
        if g_get_prgname() == nil, let name = Sandbox.applicationID ?? executableName {
            g_set_prgname(name)
        }
        guard let application = gtk_application_new(nil, CGTKApplicationNonUnique) else {
            preconditionFailure("SwiftDuet: could not create GTK's application")
        }
        self.application = application
        var error: UnsafeMutablePointer<GError>?
        // Registering the application initialises GTK.
        if g_application_register(gObject(application), nil, &error) == 0 {
            preconditionFailure("SwiftDuet: could not register GTK's application: \(takeMessage(of: error) ?? "")")
        }
        precondition(gtk_is_initialized() != 0, "SwiftDuet: GTK could not be initialised; is there a display?")
        ready.signal()
        let loop = g_main_loop_new(nil, 0)
        g_main_loop_run(loop)
    }

    /// The executable filename without its directory path, matching the `StartupWMClass` written by `sd-cli bundle`.
    static var executableName: String? {
        let name = Bundle.main.executableURL?.lastPathComponent
            ?? CommandLine.arguments.first.map { URL(fileURLWithPath: $0).lastPathComponent }
        return name?.isEmpty == false ? name : nil
    }

    /// Enqueues `work` to run asynchronously on the GTK thread after all previously queued items. Starts the GTK thread
    /// first if needed.
    ///
    /// - Parameter work: The closure to execute on the GTK thread. Marked `@Sendable` so it is not main-actor isolated
    /// even when created in `@MainActor` code.
    static func post(_ work: @escaping @Sendable () -> Void) {
        start()
        let mustSchedule = queue.withLock { state in
            state.work.append(work)
            defer { state.isScheduled = true }
            return !state.isScheduled
        }
        guard mustSchedule else {
            return
        }
        // Attaching a GLib source from another thread wakes up the main loop.
        let source = g_idle_source_new()
        g_source_set_priority(source, 0)
        g_source_set_callback(source, handleQueue, nil, nil)
        g_source_attach(source, nil)
        g_source_unref(source)
    }

    /// Enqueues `work` with `object`, as ``post(_:)`` does, so that main-actor code needn't copy a property into a
    /// constant for the closure to capture.
    ///
    /// - Parameters:
    ///   - object: An object of the GTK thread, such as a ``GTKWindow``.
    ///   - work: The closure to execute on the GTK thread, given `object`.
    static func post<Object: Sendable>(to object: Object, _ work: @escaping @Sendable (Object) -> Void) {
        post {
            work(object)
        }
    }

    /// Runs `work` on the GTK thread after all previously queued items and waits for its result, or executes it
    /// immediately if already on the GTK thread. Starts the GTK thread first if needed.
    static func sync<Result: Sendable>(_ work: @escaping @Sendable () -> Result) -> Result {
        if isCurrent {
            return work()
        }
        let result = Mutex<Result?>(nil)
        let done = DispatchSemaphore(value: 0)
        post {
            let value = work()
            result.withLock { $0 = value }
            done.signal()
        }
        done.wait()
        guard let value = result.withLock({ $0 }) else {
            preconditionFailure("SwiftDuet: work on GTK's thread returned nothing")
        }
        return value
    }

    /// Drains all queued work items in order until the queue is empty.
    fileprivate static func runQueue() {
        while true {
            let work = queue.withLock { state in
                let work = state.work
                state.work = []
                if work.isEmpty {
                    state.isScheduled = false
                }
                return work
            }
            guard !work.isEmpty else {
                return
            }
            for item in work {
                item()
            }
        }
    }
}

/// The `GSourceFunc` callback that drains the GTK thread work queue once.
private func handleQueue(_ data: gpointer?) -> gboolean {
    GTKThread.runQueue()
    return 0
}

// MARK: - EventRelay

/// Forwards events from an object on the GTK thread to a `@MainActor` handler as ordered main-actor tasks.
@MainActor
final class EventRelay<Event: Sendable> {
    /// The handler called when events arrive, configured once the owning object is ready.
    var handle: ((Event) -> Void)?

    /// Creates a relay with no handler configured.
    nonisolated init() {
    }

    /// Returns a thread-safe callback that can be called from the GTK thread to forward events to the main actor.
    nonisolated func sink() -> @Sendable (Event) -> Void {
        { [self] event in
            Task { @MainActor in
                handle?(event)
            }
        }
    }
}
