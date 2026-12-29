# ``SwiftDuet``

@Metadata {
    @PageImage(purpose: icon, source: "SwiftDuet-card", alt: "Swift braces joined by a double line to a web page window")
    @PageImage(purpose: card, source: "SwiftDuet-card", alt: "Swift braces joined by a double line to a web page window")
}

Native, multi-platform desktop applications in Swift with a web frontend.

## Topics

### Essentials

- ``Desktop``
- ``Window``
- ``DesktopDelegate``
- ``DocumentType``
- ``Appearance``
- ``Page``

### JavaScript Bridge

- ``Exposed(_:)``
- ``Tell(_:emit:)``
- ``TellEmission``
- ``Invocable(_:arguments:)``
- ``Ask(_:arguments:timeout:)-(_,_,TimeInterval?)``
- ``Ask(_:arguments:timeout:)-(_,_,Duration)``
- ``JavaScriptArguments``
- ``AskError``

### Pages

- ``LocalPage``
- ``LiteralPage``
- ``ExternalPage``
- ``WebSitePage``
- ``PageRequest``
- ``PageResponse``
- ``PageRange``

### Windows

- ``WindowConfiguration``
- ``AppKitWindowConfiguration``
- ``Win32WindowConfiguration``
- ``GTK4WindowConfiguration``
- ``WindowPosition``
- ``WindowShape``
- ``ShapePath``
- ``AttentionRequest``
- ``WebProcessGroup``

### Geometry and Color

- ``Size``
- ``Point``
- ``Rect``
- ``EdgeInsets``
- ``Color``

### Menus

- ``MenuBar``
- ``Menu``
- ``MenuItem``
- ``KeyboardShortcut``
- ``MenuBarBuilder``
- ``MenuBuilder``

### Hotkeys

- ``Hotkey``
- ``HotkeyError``

### Status Items

- ``StatusItem``
- ``StatusItemIcon``
- ``AppKitStatusItemIcon``
- ``Win32StatusItemIcon``
- ``GTK4StatusItemIcon``

### Modal Dialogs

- ``ModalDialog``
- ``ModalDialogMessage``
- ``ModalDialogField``
- ``ModalDialogAction``

### File Dialogs

- ``FileDialog``
- ``FileType``
- ``AppKitFileDialogConfiguration``
- ``Win32FileDialogConfiguration``
- ``GTK4FileDialogConfiguration``

### Printing

- ``PrintDialog``
- ``PrintDocument``
- ``PrintOrientation``
- ``PrintOutcome``
- ``AppKitPrintConfiguration``
- ``Win32PrintConfiguration``
- ``GTK4PrintConfiguration``

### Sharing

- ``ShareSheet``
- ``ShareItem``
- ``ShareOutcome``

### Settings and Secrets

- ``UserSettings``
- ``UserSetting``
- ``AppKitUserSettingsConfiguration``
- ``Win32UserSettingsConfiguration``
- ``LinuxUserSettingsConfiguration``
- ``Secrets``
- ``SecretsError``

### Notifications

- ``UserNotifications``
- ``UserNotification``
- ``UserNotificationAction``
- ``UserNotificationResponse``
- ``UserNotificationError``
- ``AppKitUserNotificationConfiguration``
- ``Win32UserNotificationConfiguration``
- ``GTK4UserNotificationConfiguration``

### System Services

- ``Clipboard``
- ``StandardTexts``
- ``SDLogger``
- ``SDLoggerSink``
- ``SDLoggerLogArray``
- ``SDLoggerLogEntry``
