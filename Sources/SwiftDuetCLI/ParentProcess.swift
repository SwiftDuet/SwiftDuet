import Foundation
#if os(Windows)
    import WinSDK
#endif

// MARK: - ParentProcess

/// Represents the parent process that spawned the current process.
struct ParentProcess {
    #if os(Windows)
        /// Parent process handle, or `nil` if it could not be opened.
        private let handle: HANDLE?

        /// Opens a handle to the parent process (which must still be running).
        init() {
            handle = Self.identifier.flatMap { OpenProcess(DWORD(SYNCHRONIZE), false, $0) }
        }

        /// Whether the parent process has terminated.
        var isGone: Bool {
            handle.map { WaitForSingleObject($0, 0) == WAIT_OBJECT_0 } ?? false
        }

        /// Parent PID resolved by walking the system process snapshot.
        private static var identifier: DWORD? {
            guard let snapshot = CreateToolhelp32Snapshot(DWORD(TH32CS_SNAPPROCESS), 0),
                  snapshot != INVALID_HANDLE_VALUE else {
                return nil
            }
            defer { CloseHandle(snapshot) }
            // The name of a Windows function, which the acronyms rule would change.
            // swiftformat:disable:next acronyms
            let current = GetCurrentProcessId()
            var entry = PROCESSENTRY32W()
            entry.dwSize = DWORD(MemoryLayout<PROCESSENTRY32W>.size)
            var isFound = Process32FirstW(snapshot, &entry)
            while isFound {
                if entry.th32ProcessID == current {
                    return entry.th32ParentProcessID
                }
                isFound = Process32NextW(snapshot, &entry)
            }
            return nil
        }
    #else
        /// Initial parent PID captured at startup.
        private let identifier = getppid()

        /// Whether the original parent process has exited (causing this process to be reparented).
        var isGone: Bool {
            getppid() != identifier
        }
    #endif
}
