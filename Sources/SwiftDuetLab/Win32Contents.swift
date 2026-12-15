#if os(Windows)
    import Foundation
    import LabVideo
    import SwiftDuet
    import WinSDK

    extension Win32Overlay {
        /// An overlay filled by a single control, which is as large as the overlay's host.
        ///
        /// - Parameters:
        ///   - makeControl: Creates the control in the host it's given. It's called on the windows' thread.
        ///   - notified: Receives what the control tells its parent with `WM_NOTIFY`. It's called on the windows'
        ///     thread.
        convenience init(
            control makeControl: @escaping @Sendable (HWND) -> Void,
            notified: (@Sendable (UnsafePointer<NMHDR>) -> Void)? = nil
        ) {
            self.init { host in
                makeControl(host)
            } handleMessage: { host, message, _, lParam in
                switch message {
                case UINT(WM_SIZE):
                    var area = RECT()
                    GetClientRect(host, &area)
                    MoveWindow(GetWindow(host, UINT(GW_CHILD)), 0, 0, area.right, area.bottom, true)
                    return 0
                case UINT(WM_NOTIFY):
                    if let header = UnsafePointer<NMHDR>(bitPattern: Int(lParam)) {
                        notified?(header)
                    }
                    return nil
                default:
                    return nil
                }
            }
        }

        /// A month calendar, one of Windows's controls.
        ///
        /// - Parameters:
        ///   - measured: Receives the size that the calendar needs, in points, once it exists.
        ///   - chosen: Receives the date chosen, at first today's.
        static func calendar(
            measured: @escaping @MainActor @Sendable (Size) -> Void,
            chosen: @escaping @MainActor @Sendable (DateComponents) -> Void
        ) -> Win32Overlay {
            /// Passes a date of the system's on to the main actor.
            @Sendable func pass(_ date: SYSTEMTIME) {
                let date = DateComponents(year: Int(date.wYear), month: Int(date.wMonth), day: Int(date.wDay))
                Task { @MainActor in
                    chosen(date)
                }
            }
            return Win32Overlay { host in
                var classes = INITCOMMONCONTROLSEX(
                    dwSize: DWORD(MemoryLayout<INITCOMMONCONTROLSEX>.size),
                    dwICC: DWORD(ICC_DATE_CLASSES)
                )
                InitCommonControlsEx(&classes)
                let calendar = "SysMonthCal32".withCString(encodedAs: UTF16.self) { name in
                    CreateWindowExW(0, name, nil, DWORD(WS_CHILD | WS_VISIBLE), 0, 0, 0, 0, host, nil, nil, nil)
                }
                // The system's font for text, in the size of the screen's scale. The calendar doesn't take it over, so
                // it lasts as long as the process, as the calendar may.
                let dpi = GetDpiForWindow(host)
                var metrics = NONCLIENTMETRICSW()
                metrics.cbSize = UINT(MemoryLayout<NONCLIENTMETRICSW>.size)
                SystemParametersInfoForDpi(UINT(SPI_GETNONCLIENTMETRICS), metrics.cbSize, &metrics, 0, dpi)
                let font = CreateFontIndirectW(&metrics.lfMessageFont)
                SendMessageW(calendar, UINT(WM_SETFONT), WPARAM(UInt(bitPattern: font)), 0)

                var needed = RECT()
                withUnsafeMutablePointer(to: &needed) { needed in
                    _ = SendMessageW(calendar, UINT(MCM_GETMINREQRECT), 0, LPARAM(Int(bitPattern: needed)))
                }
                let scale = Double(dpi) / 96
                let size = Size(width: Double(needed.right) / scale, height: Double(needed.bottom) / scale)
                Task { @MainActor in
                    measured(size)
                }
                var today = SYSTEMTIME()
                GetLocalTime(&today)
                pass(today)
            } notified: { header in
                if header.pointee.code == MCN_SELCHANGE {
                    header.withMemoryRebound(to: NMSELCHANGE.self, capacity: 1) { pass($0.pointee.stSelStart) }
                }
            }
        }

        /// A video player, made with Media Foundation, which draws in a window of its own.
        ///
        /// - Parameter failed: Called when the system can't play a file.
        static func video(failed: @escaping @MainActor @Sendable () -> Void) -> Win32Overlay {
            Win32Overlay { host in
                _ = LabVideoCreate(host)
            } notified: { header in
                if header.pointee.code == LabVideoFailed {
                    Task { @MainActor in
                        failed()
                    }
                }
            }
        }

        /// Plays a file in the player of ``video(failed:)``.
        func playVideo(_ file: URL) {
            guard let player = GetWindow(handle, UINT(GW_CHILD)) else {
                return
            }
            file.withUnsafeFileSystemRepresentation { path in
                guard let path else {
                    return
                }
                String(cString: path).withCString(encodedAs: UTF16.self) { LabVideoPlay(player, $0) }
            }
        }

        /// Pauses the player of ``video(failed:)``.
        func pauseVideo() {
            if let player = GetWindow(handle, UINT(GW_CHILD)) {
                LabVideoPause(player)
            }
        }
    }
#endif
