#if os(Windows)
    import Foundation
    import LabVideo
    import SwiftDuet
    import WinSDK

    extension Win32Overlay {
        /// Creates an overlay hosting a single child control resized to fill its container.
        ///
        /// - Parameters:
        ///   - makeControl: Callback invoked on the windows thread to create the child control inside the host HWND.
        ///   - notified: Optional callback invoked on the windows thread when the child sends `WM_NOTIFY`.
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

        /// Creates a Win32 month-calendar overlay (`SysMonthCal32`).
        ///
        /// - Parameters:
        ///   - measured: Invoked on the main actor with the calendar's minimum required size in DIPs once created.
        ///   - chosen: Invoked on the main actor whenever the selected date changes (and initially with today's date).
        static func calendar(
            measured: @escaping @MainActor @Sendable (Size) -> Void,
            chosen: @escaping @MainActor @Sendable (DateComponents) -> Void
        ) -> Win32Overlay {
            /// Converts a Win32 `SYSTEMTIME` date to `DateComponents` and delivers it to `chosen` on the main actor.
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
                // Use the DPI-scaled system message font. The calendar does not take ownership of the HFONT handle, so
                // keep it alive for the process lifetime alongside the control.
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

        /// Creates a Media Foundation video player overlay rendered in a dedicated child window.
        ///
        /// - Parameter failed: Invoked on the main actor if playback fails.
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

        /// Loads and plays `file` in the player created by ``video(failed:)``.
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

        /// Pauses playback on the player created by ``video(failed:)``.
        func pauseVideo() {
            if let player = GetWindow(handle, UINT(GW_CHILD)) {
                LabVideoPause(player)
            }
        }
    }
#endif
