import CGTK
import Foundation
import Synchronization

// MARK: - GTKThread

/// GTK's thread: the one that initialises GTK, owns its windows and WebKit's webviews, and runs GLib's main loop.
///
/// GTK and WebKitGTK must always be used from the same thread, and the main actor doesn't promise one: where Dispatch's
/// `dispatchMain()` runs the main queue, as when tests run, any of Dispatch's threads may run it. And while GLib's loop
/// runs, it doesn't run the main queue. So GTK has a thread of its own, as Win32's windows do on Windows, and the main
/// one runs only the main actor.
///
/// The objects that live on GTK's thread, such as ``GTKWindow`` and ``WebKitView``, are used only there. The main actor
/// leaves work to the thread with ``post(_:)``, in order, and waits with ``sync(_:)`` only for what it needs answered;
/// what was asked before is done before. The thread never waits for the main actor, which may be waiting for it: it
/// sends its events as main-actor tasks, which arrive in order, a moment after they happen.
enum GTKThread {
    /// The work left to the thread, in order, and whether a source that runs it is attached to GLib's context.
    private static let queue = Mutex<(work: [@Sendable () -> Void], isScheduled: Bool)>(([], false))
    /// The thread, once it started.
    private static let thread = Mutex<pthread_t?>(nil)
    /// GTK's application object, which owns the windows. Used only on the thread, which creates it.
    private(set) nonisolated(unsafe) static var application: UnsafeMutablePointer<GtkApplication>!

    /// Starts the thread and waits until GTK is initialised, the first time it's called.
    static func start() {
        _ = isStarted
    }

    /// Whether the thread started.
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

    /// Whether the code that asks runs on GTK's thread.
    static var isCurrent: Bool {
        guard let gtk = thread.withLock({ $0 }) else {
            return false
        }
        return pthread_equal(pthread_self(), gtk) != 0
    }

    /// Initialises GTK, with an application object that is registered at once, says that it's ready, and runs GLib's
    /// main loop for good.
    ///
    /// GLib's program name is the executable's name first, unless the application gave one: GTK 4 doesn't take it from
    /// the command line, and the application is registered without `g_application_run`, which would. GTK gives it to
    /// the windows, as their class on X11 and their `app_id` on Wayland, which desktops match with the `.desktop`
    /// file's `StartupWMClass`; without it, both are empty.
    private static func run(ready: DispatchSemaphore) {
        thread.withLock { $0 = pthread_self() }
        if g_get_prgname() == nil, let name = executableName {
            g_set_prgname(name)
        }
        guard let application = gtk_application_new(nil, CGTKApplicationNonUnique) else {
            preconditionFailure("SwiftDuet: could not create GTK's application")
        }
        self.application = application
        var error: UnsafeMutablePointer<GError>?
        // Registering it initialises GTK.
        if g_application_register(gObject(application), nil, &error) == 0 {
            preconditionFailure("SwiftDuet: could not register GTK's application: \(takeMessage(of: error) ?? "")")
        }
        precondition(gtk_is_initialized() != 0, "SwiftDuet: GTK could not be initialised; is there a display?")
        ready.signal()
        let loop = g_main_loop_new(nil, 0)
        g_main_loop_run(loop)
    }

    /// The executable's file name, without its directory, which is what `sd-cli bundle` writes as `StartupWMClass`.
    static var executableName: String? {
        let name = Bundle.main.executableURL?.lastPathComponent
            ?? CommandLine.arguments.first.map { URL(fileURLWithPath: $0).lastPathComponent }
        return name?.isEmpty == false ? name : nil
    }

    /// Leaves work to GTK's thread, which does it after what was left before. The thread starts first, if it hasn't.
    ///
    /// - Parameter work: What to do on GTK's thread. It's `@Sendable`, so it isn't isolated to the main actor even when
    /// it's written in main-actor code, and can run there.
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
        // GLib wakes the thread when a source is attached from another one.
        let source = g_idle_source_new()
        g_source_set_priority(source, 0)
        g_source_set_callback(source, handleQueue, nil, nil)
        g_source_attach(source, nil)
        g_source_unref(source)
    }

    /// Does work on GTK's thread, after what was left before, and waits for its result. On GTK's thread, it does the
    /// work at once. The thread starts first, if it hasn't.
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

    /// Does the work left to the thread, in order, until there's none.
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

/// The `GSourceFunc` that runs the work left to GTK's thread, once.
private func handleQueue(_ data: gpointer?) -> gboolean {
    GTKThread.runQueue()
    return 0
}

// MARK: - EventRelay

/// Passes the events of an object on GTK's thread to a handler on the main actor, as main-actor tasks, which arrive in
/// order.
@MainActor
final class EventRelay<Event: Sendable> {
    /// What handles the events, set once the object that handles them exists.
    var handle: ((Event) -> Void)?

    /// Creates a relay without a handler.
    nonisolated init() {
    }

    /// The function that the object on GTK's thread calls with its events. It's made outside the main actor, so that it
    /// can run on GTK's thread.
    nonisolated func sink() -> @Sendable (Event) -> Void {
        { [self] event in
            Task { @MainActor in
                handle?(event)
            }
        }
    }
}
