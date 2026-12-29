@testable import SwiftDuet
import Foundation
import Testing

@MainActor
struct WindowConfigurationTests {
    @Test func normalIsAnOrdinaryWindow() {
        let settings = WindowConfiguration.normal.appKit
        #expect(settings.kind == .window)
        #expect(settings.styleMask == [.titled, .closable, .miniaturizable, .resizable])
        #expect(settings.level == .normal)
        #expect(!settings.hidesOnDeactivate)
        #expect(settings.contentMinSize == nil)
        #expect(settings.contentMaxSize == nil)
        #expect(settings.owner == nil)
        #expect(settings.isOpaque)
        #expect(settings.backgroundColor == .standard)
        #expect(settings.hasShadow)
        #expect(settings.webViewDrawsBackground)
        #expect(settings.visualEffect == nil)
        #expect(!settings.acceptsFirstMouse)
    }

    @Test func normalIsAnOrdinaryWindowOnWindows() {
        let settings = WindowConfiguration.normal.win32
        #expect(settings.style == [.caption, .minimizeBox, .maximizeBox, .thickFrame])
        #expect(settings.extendedStyle.isEmpty)
        #expect(settings.isOpaque)
        #expect(settings.webViewDrawsBackground)
        #expect(settings.isCloseEnabled)
        #expect(settings.minimumClientSize == nil)
        #expect(settings.maximumClientSize == nil)
        #expect(settings.owner == nil)
        #expect(!settings.isOwnedByActiveWindow)
        #expect(settings.icon == nil)
        #expect(settings.pngIcon == nil)
    }

    @Test func toolWindowsHaveASmallTitleBarAndAnOwnerOnWindows() {
        let owner = Window()
        let settings = WindowConfiguration.tool(owner: owner).win32
        #expect(settings.style == [.caption, .thickFrame])
        #expect(settings.extendedStyle == .toolWindow)
        #expect(settings.isCloseEnabled)
        #expect(settings.owner === owner)
        #expect(!settings.isOwnedByActiveWindow)
    }

    @Test func toolWindowsOfTheApplicationFollowTheActiveWindowOnWindows() {
        let settings = WindowConfiguration.tool.win32
        #expect(settings.style == [.caption, .thickFrame])
        #expect(settings.extendedStyle == .toolWindow)
        #expect(settings.isOwnedByActiveWindow)
        #expect(settings.owner == nil)
    }

    @Test func modifiersChangeTheWindowsSettings() {
        let minimum = Size(width: 100, height: 50)
        let maximum = Size(width: 900, height: 700)
        let changed = WindowConfiguration.normal
            .minimumSize(minimum)
            .maximumSize(maximum)
            .resizable(false)
            .minimizable(false)
            .closable(false)
            .floating(true)
        #expect(changed.win32.minimumClientSize == minimum)
        #expect(changed.win32.maximumClientSize == maximum)
        #expect(changed.win32.style == [.caption, .maximizeBox])
        #expect(!changed.win32.isCloseEnabled)
        #expect(changed.win32.extendedStyle == .topmost)

        let undone = changed.minimumSize(nil).resizable(true).minimizable(true).closable(true).floating(false).win32
        #expect(undone.minimumClientSize == nil)
        #expect(undone.style == [.caption, .minimizeBox, .maximizeBox, .thickFrame])
        #expect(undone.isCloseEnabled)
        #expect(undone.extendedStyle.isEmpty)
    }

    @Test func modifiersChangeTheGTKSettings() {
        let minimum = Size(width: 100, height: 50)
        let maximum = Size(width: 900, height: 700)
        let changed = WindowConfiguration.normal
            .minimumSize(minimum)
            .maximumSize(maximum)
            .resizable(false)
            .closable(false)
            .frameless(true)
            .transparent(true)
            .minimizable(false)
            .floating(true)
            .gtk
        #expect(changed.minimumContentSize == minimum)
        #expect(changed.maximumContentSize == maximum)
        #expect(!changed.isResizable)
        #expect(!changed.isDeletable)
        #expect(!changed.isDecorated)
        #expect(!changed.isOpaque)
        #expect(!changed.webViewDrawsBackground)

        let normal = WindowConfiguration.normal.gtk
        #expect(normal.isResizable && normal.isDeletable && normal.isDecorated)
        #expect(normal.isOpaque && normal.webViewDrawsBackground)
        #expect(normal.transientFor == nil && !normal.isTransientForActiveWindow)
    }

    @Test func toolWindowsAreTransientOnLinux() {
        let owner = Window()
        #expect(WindowConfiguration.tool.gtk.isTransientForActiveWindow)
        #expect(WindowConfiguration.tool.gtk.transientFor == nil)
        let owned = WindowConfiguration.tool(owner: owner).gtk
        #expect(owned.transientFor === owner)
        #expect(!owned.isTransientForActiveWindow)
    }

    @Test func pngIconSetsTheIconOfWindowsAndLinuxFromMemoryAndLeavesMacOSAlone() {
        let png = Data([0x89, 0x50, 0x4E, 0x47])
        let configuration = WindowConfiguration.normal.icon(png: png)
        #expect(configuration.win32.pngIcon == png)
        #expect(configuration.gtk.pngIcon == png)
        #expect(configuration.appKit.contentMinSize == WindowConfiguration.normal.appKit.contentMinSize)
        #expect(configuration.appKit.styleMask == WindowConfiguration.normal.appKit.styleMask)
    }

    @Test func pngIconFromAURLKeepsTheBytesOfTheFile() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "SwiftDuetIcon-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appending(path: "Icon.png")
        let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A])
        try png.write(to: file)
        let configuration = WindowConfiguration.normal.icon(png: file)
        try FileManager.default.removeItem(at: file)
        #expect(configuration.win32.pngIcon == png)
        #expect(configuration.gtk.pngIcon == png)
    }

    @Test func pngIconFromAFileThatCantBeReadChangesNothing() {
        let before = WindowConfiguration.normal.win32 { $0.icon = URL(filePath: "/Application/Icon.ico") }
        let after = before.icon(png: URL(filePath: "/Nowhere/Missing.png"))
        #expect(after.win32.pngIcon == nil)
        #expect(after.win32.icon == before.win32.icon)
    }

    @Test func transparentRemovesTheBackgroundsOfTheWindowAndThePage() {
        let transparent = WindowConfiguration.normal.transparent(true).appKit
        #expect(!transparent.webViewDrawsBackground)
        #expect(!transparent.isOpaque)
        #expect(transparent.backgroundColor == .clear)

        let opaque = WindowConfiguration.normal.transparent(true).transparent(false).appKit
        #expect(opaque.webViewDrawsBackground)
        #expect(opaque.isOpaque)
        #expect(opaque.backgroundColor == .standard)
    }

    @Test func backgroundColorPaintsEveryPlatformUntilThePagePaints() {
        let normal = WindowConfiguration.normal
        #expect(normal.win32.backgroundColor == nil)
        #expect(normal.gtk.backgroundColor == nil)

        let dark = Color(red: 30, green: 30, blue: 30)
        let painted = normal.backgroundColor(dark)
        #expect(painted.appKit.backgroundColor == .color(dark))
        #expect(painted.win32.backgroundColor == dark)
        #expect(painted.gtk.backgroundColor == dark)
        #expect(painted.appKit.webViewDrawsBackground)
        #expect(painted.appKit.isOpaque)

        let unpainted = painted.backgroundColor(nil)
        #expect(unpainted.appKit.backgroundColor == .standard)
        #expect(unpainted.win32.backgroundColor == nil)
        #expect(unpainted.gtk.backgroundColor == nil)
    }

    @Test func pagesAreInspectableInDebugBuildsUnlessTheConfigurationSaysOtherwise() {
        let normal = WindowConfiguration.normal
        #expect(normal.appKit.webViewIsInspectable == isDebugBuild)
        #expect(normal.win32.webViewIsInspectable == isDebugBuild)
        #expect(normal.gtk.webViewIsInspectable == isDebugBuild)

        for isInspectable in [true, false] {
            let configuration = normal.inspectable(isInspectable)
            #expect(configuration.appKit.webViewIsInspectable == isInspectable)
            #expect(configuration.win32.webViewIsInspectable == isInspectable)
            #expect(configuration.gtk.webViewIsInspectable == isInspectable)
        }
    }

    @Test func transparentReplacesTheBackgroundColor() {
        let dark = Color(red: 30, green: 30, blue: 30)
        for isTransparent in [true, false] {
            let configuration = WindowConfiguration.normal.backgroundColor(dark).transparent(isTransparent)
            #expect(configuration.appKit.backgroundColor == (isTransparent ? .clear : .standard))
            #expect(configuration.win32.backgroundColor == nil)
            #expect(configuration.gtk.backgroundColor == nil)
        }
        let tinted = WindowConfiguration.normal.transparent(true).backgroundColor(dark)
        #expect(tinted.appKit.backgroundColor == .color(dark))
        #expect(tinted.win32.backgroundColor == dark)
    }

    @Test func systemBackdropSetsTheMaterialAndRemovesThePagesBackgroundOnWindowsOnly() {
        #expect(WindowConfiguration.normal.win32.systemBackdrop == nil)
        for backdrop in [Win32WindowConfiguration.SystemBackdrop.mica, .micaAlt, .acrylic] {
            let configuration = WindowConfiguration.normal.systemBackdrop(backdrop)
            #expect(configuration.win32.systemBackdrop == backdrop)
            #expect(!configuration.win32.webViewDrawsBackground)
            #expect(configuration.win32.isOpaque)
            #expect(configuration.appKit.webViewDrawsBackground)
            #expect(configuration.appKit.visualEffect == nil)
            #expect(configuration.gtk.webViewDrawsBackground)
        }
        let undone = WindowConfiguration.normal.systemBackdrop(.mica).systemBackdrop(nil).win32
        #expect(undone.systemBackdrop == nil)
        #expect(undone.webViewDrawsBackground)
    }

    @Test func transparentReplacesTheSystemBackdrop() {
        for isTransparent in [true, false] {
            let settings = WindowConfiguration.normal.systemBackdrop(.acrylic).transparent(isTransparent).win32
            #expect(settings.systemBackdrop == nil)
            #expect(settings.webViewDrawsBackground == !isTransparent)
        }
        let painted = WindowConfiguration.normal.systemBackdrop(.mica)
            .backgroundColor(Color(red: 30, green: 30, blue: 30))
            .win32
        #expect(painted.systemBackdrop == .mica)
        #expect(!painted.webViewDrawsBackground)
    }

    @Test func transparentAndFramelessChangeTheWindowsSettings() {
        let changed = WindowConfiguration.normal.transparent(true).frameless(true)
        #expect(!changed.win32.isOpaque)
        #expect(!changed.win32.webViewDrawsBackground)
        #expect(changed.win32.style == [.minimizeBox, .maximizeBox, .thickFrame])

        let undone = changed.transparent(false).frameless(false).win32
        #expect(undone.isOpaque)
        #expect(undone.webViewDrawsBackground)
        #expect(undone.style == [.caption, .minimizeBox, .maximizeBox, .thickFrame])
    }

    @Test func framelessRemovesTheTitleBar() {
        let frameless = WindowConfiguration.normal.frameless(true).appKit
        #expect(frameless.styleMask == [.closable, .miniaturizable, .resizable])
        let framed = WindowConfiguration.normal.frameless(true).frameless(false).appKit
        #expect(framed.styleMask == [.titled, .closable, .miniaturizable, .resizable])
    }

    @Test func toolWindowsAreFloatingPanelsWithAnOwner() {
        let owner = Window()
        let settings = WindowConfiguration.tool(owner: owner).appKit
        #expect(settings.kind == .panel)
        #expect(settings.styleMask == [.titled, .closable, .resizable, .utilityWindow])
        #expect(settings.level == .floating)
        #expect(settings.hidesOnDeactivate)
        #expect(settings.acceptsFirstMouse)
        #expect(settings.owner === owner)
    }

    @Test func toolWindowsOfTheApplicationAreFloatingPanelsWithoutAnOwner() {
        let settings = WindowConfiguration.tool.appKit
        #expect(settings.kind == .panel)
        #expect(settings.styleMask == [.titled, .closable, .resizable, .utilityWindow])
        #expect(settings.level == .floating)
        #expect(settings.hidesOnDeactivate)
        #expect(settings.acceptsFirstMouse)
        #expect(settings.owner == nil)
        #expect(settings.webViewDrawsBackground)
    }

    @Test func hudToolWindowsAreHUDPanelsWithoutAPageBackground() {
        let owner = Window()
        for configuration in [WindowConfiguration.tool(hud: true), .tool(owner: owner, hud: true)] {
            let settings = configuration.appKit
            #expect(settings.kind == .panel)
            #expect(settings.styleMask == [.titled, .closable, .resizable, .utilityWindow, .hudWindow])
            #expect(!settings.webViewDrawsBackground)
            #expect(settings.isOpaque)
            #expect(settings.backgroundColor == .standard)
            #expect(configuration.win32.extendedStyle == WindowConfiguration.tool.win32.extendedStyle)
        }
        #expect(WindowConfiguration.tool(owner: owner, hud: true).appKit.owner === owner)
        #expect(WindowConfiguration.tool(hud: false).appKit.styleMask == WindowConfiguration.tool.appKit.styleMask)
    }

    @Test func modifiersChangeTheMacOSSettings() {
        let minimum = Size(width: 100, height: 50)
        let maximum = Size(width: 900, height: 700)
        let settings = WindowConfiguration.normal
            .minimumSize(minimum)
            .maximumSize(maximum)
            .resizable(false)
            .minimizable(false)
            .closable(false)
            .floating(true)
            .appKit
        #expect(settings.contentMinSize == minimum)
        #expect(settings.contentMaxSize == maximum)
        #expect(settings.styleMask == [.titled])
        #expect(settings.level == .floating)
        #expect(settings.kind == .window)
    }

    @Test func modifiersCanBeUndone() {
        let owner = Window()
        let settings = WindowConfiguration.tool(owner: owner)
            .closable(false)
            .closable(true)
            .floating(false)
            .minimumSize(Size(width: 10, height: 10))
            .minimumSize(nil)
            .appKit
        #expect(settings.styleMask == [.titled, .closable, .resizable, .utilityWindow])
        #expect(settings.level == .normal)
        #expect(settings.contentMinSize == nil)
    }

    @Test func modifiersLeaveTheOriginalUnchanged() {
        let original = WindowConfiguration.normal
        _ = original.resizable(false).appKit { $0.hidesOnDeactivate = true }
        #expect(original.appKit.styleMask.contains(.resizable))
        #expect(!original.appKit.hidesOnDeactivate)
    }

    @Test func platformModifiersChangeTheirPlatformsSettings() {
        let configuration = WindowConfiguration.normal
            .appKit { $0.hidesOnDeactivate = true }
            .win32 { $0.extendedStyle = .toolWindow }
        #expect(configuration.appKit.hidesOnDeactivate)
        #expect(configuration.win32.extendedStyle == .toolWindow)
    }

    @Test func theCoreReadsTheLimitsAndOwnerOfThisPlatform() {
        let owner = Window()
        let configuration = WindowConfiguration.tool(owner: owner)
            .minimumSize(Size(width: 1, height: 2))
            .maximumSize(Size(width: 3, height: 4))
        #expect(configuration.platformMinimumSize == Size(width: 1, height: 2))
        #expect(configuration.platformMaximumSize == Size(width: 3, height: 4))
        #expect(configuration.platformOwner === owner)
        #expect(configuration.platformIsToolWindow)
        #expect(WindowConfiguration.tool.platformIsToolWindow)
        #expect(!WindowConfiguration.normal.platformIsToolWindow)
    }

    @Test func theOwnerIsHeldWeakly() {
        var configuration = WindowConfiguration.normal
        do {
            let owner = Window()
            configuration = .tool(owner: owner)
            #expect(configuration.appKit.owner === owner)
            #expect(configuration.win32.owner === owner)
        }
        #expect(configuration.appKit.owner == nil)
        #expect(configuration.win32.owner == nil)
    }
}
