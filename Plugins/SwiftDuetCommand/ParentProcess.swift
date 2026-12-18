import Foundation
#if os(Windows)
    import WinSDK
#endif

// MARK: - ParentProcess

/// The process that started this one.
///
/// It's the same as sd-cli's: a plugin can't share code with it.
struct ParentProcess {
    #if os(Windows)
        /// The process, or `nil` if it couldn't be found.
        private let handle: HANDLE?

        /// Finds the process that started this one, which must be running.
        init() {
            handle = Self.identifier.flatMap { OpenProcess(DWORD(SYNCHRONIZE), false, $0) }
        }

        /// Whether the process has ended.
        var isGone: Bool {
            handle.map { WaitForSingleObject($0, 0) == WAIT_OBJECT_0 } ?? false
        }

        /// The identifier of the process, which Windows only tells in a list of them all.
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
        /// The identifier of the process.
        private let identifier = getppid()

        /// Whether the process has ended, which gives this one another parent.
        var isGone: Bool {
            getppid() != identifier
        }
    #endif
}
