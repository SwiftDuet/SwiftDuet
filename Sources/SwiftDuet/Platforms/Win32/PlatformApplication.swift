import Foundation
import WindowsLayerBindings

// MARK: - PlatformApplication

/// The Windows side of ``Desktop``: the main thread's run loop, the application's menu bar, and termination.
///
/// The windows, with their messages, are on a thread of their own, so the main one only runs the main actor.
@MainActor
final class PlatformApplication {
    /// The application's name: its executable's.
    nonisolated static var name: String {
        Bundle.main.executableURL?.deletingPathExtension().lastPathComponent ?? "SwiftDuet"
    }

    /// The status with which the process exits, or `nil` while it runs.
    private var exitStatus: Int32?
    /// The application's menu bar, or `nil` if it has none.
    private(set) var menuBar: ResolvedMenuBar?
    /// The window that shows the application's menu bar: the one attached when no other window was. It keeps the menu
    /// bar while it's detached, and shows it again if it's attached again.
    private weak var menuBarWindow: Window?

    /// Sends the problems of the windows' thread to the log.
    init() {
        WindowsThread.reportProblems { level, message in
            switch level {
            case .debug: SDLogger.swiftDuet.debug(message)
            case .warning: SDLogger.swiftDuet.warning(message)
            }
        }
    }

    /// Tells the delegate that launching finished, and runs the main actor until the process exits.
    func run() -> Never {
        precondition(Thread.isMainThread, "SwiftDuet: Desktop.run() wasn't called on the main thread")
        Desktop.shared.delegate?.didFinishLaunching()
        while true {
            if let exitStatus {
                WindowsThread.stop()
                exit(exitStatus)
            }
            // It returns after each thing that it does.
            _ = RunLoop.main.run(mode: .default, before: .distantFuture)
        }
    }

    /// Does nothing: Windows has no Dock.
    func setShowsDockIcon(_ showsDockIcon: Bool) {
    }

    /// Changes the application's menu bar, or takes it away for `nil`, in the window that shows it.
    func setMenuBar(_ bar: ResolvedMenuBar?) {
        menuBar = bar
        menuBarWindow?.native?.showMenuBar()
    }

    /// Makes a window that is being attached the one that shows the application's menu bar, if no other window is
    /// attached.
    func windowWillAttach(_ window: Window) {
        if !Desktop.shared.windows.contains(where: { $0 !== window && $0.isAttached }) {
            menuBarWindow = window
        }
    }

    /// Whether a window is the one that shows the application's menu bar, unless it has one of its own.
    func showsMenuBar(in window: Window) -> Bool {
        menuBarWindow === window
    }

    /// Tells the user about a problem that keeps the application from working, offering to open a page that may solve
    /// it, and terminates without asking anyone.
    func fail(_ problem: String, help: URL?) {
        SystemShell.showError(problem, title: Self.name, isQuestion: help != nil) { [self] isAccepted in
            if isAccepted, let help {
                SystemShell.open(help)
            }
            terminate(status: EXIT_FAILURE)
        }
    }

    /// Terminates the application, whose windows and delegate have already agreed, with the given exit status.
    func terminate(status: Int32 = EXIT_SUCCESS) {
        guard exitStatus == nil else {
            return
        }
        exitStatus = status
        Desktop.shared.delegate?.willTerminate()
        // A dialog that is open keeps its thread busy.
        Desktop.shared.dialogs.cancel()
        for window in Desktop.shared.windows {
            window.dialogs.cancel()
        }
    }
}
