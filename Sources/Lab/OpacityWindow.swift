import Foundation
import SwiftDuet

/// Demonstration window for ``Window/webViewOpacity``, with a slider that sets the opacity of another window's webview
/// and a button that shows that window.
///
/// The faded webview is another window's, so that the slider stays visible whatever its value: on Windows, the webview
/// is hidden below `0.5` and opaque from `0.5` up.
@Exposed("Web/OpacityWindow.js")
final class OpacityWindow: Window {
    /// Window whose webview the slider fades.
    private lazy var faded = FadedWindow(beside: self)

    /// The faded window's webview opacity as a percentage, shown beside the slider.
    @Tell var opacityText = "100 %"

    /// HTML page with the slider and the button.
    override var page: any Page {
        LocalPage(index: Bundle.module.url(forResource: "opacity", withExtension: "html")!)
    }

    /// Creates the window positioned beside `window`.
    init(beside window: Window) {
        super.init(
            title: "SwiftDuet Lab: Webview opacity",
            size: Size(width: 360, height: 220),
            position: .beside(window, .rightTop, spacing: 16)
        )
    }

    /// Sets the faded window's webview opacity, from `0` to `1`, whether or not it's shown.
    @Invocable func setOpacity(_ opacity: Double) {
        faded.webViewOpacity = opacity
        opacityText = "\(Int((faded.webViewOpacity * 100).rounded())) %"
    }

    /// Attaches the faded window if unattached, or raises it if already attached.
    @Invocable func showFaded() {
        if faded.isAttached {
            faded.show()
        }
        else {
            Desktop.shared.attach(faded)
        }
    }
}
