import Foundation
import SwiftDuet

extension LocalPage {
    /// Creates the page of the lab's HTML file `name`, in its resource bundle.
    init(lab name: String) {
        self.init(index: Bundle.module.url(forResource: name, withExtension: "html")!)
    }
}

extension Window {
    /// Attaches the window if unattached, or raises it if already attached.
    func open() {
        if isAttached {
            show()
        }
        else {
            Desktop.shared.attach(self)
        }
    }
}
