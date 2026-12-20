@testable import SwiftDuet
import Foundation
import Testing

@MainActor
struct WindowSizeTests {
    @Test func sizesAreKeptWithinTheLimits() {
        let minimum = Size(width: 200, height: 100)
        let maximum = Size(width: 400, height: 300)
        #expect(Window.clamp(Size(width: 50, height: 500), minimum: minimum, maximum: maximum) == Size(
            width: 200,
            height: 300
        ))
        #expect(Window.clamp(Size(width: 300, height: 200), minimum: minimum, maximum: maximum) == Size(
            width: 300,
            height: 200
        ))
        #expect(Window.clamp(Size(width: 900, height: 900), minimum: nil, maximum: nil) == Size(
            width: 900,
            height: 900
        ))
        // Where the limits conflict, the minimum wins.
        #expect(Window
            .clamp(Size(width: 500, height: 500), minimum: Size(width: 450, height: 0), maximum: maximum) == Size(
                width: 450,
                height: 300
            ))
    }

    @Test func thePagesSizeIsReadFromTheScriptsJSON() {
        let minimum = Size(width: 200, height: 100)
        let maximum = Size(width: 400, height: 300)
        /// The size in `json`, within the limits.
        func size(_ json: String?) -> Size? {
            MeasureScript.size(fromJSON: json, minimum: minimum, maximum: maximum)
        }
        #expect(size("[320,240.5]") == Size(width: 320, height: 240.5))
        #expect(size("[320,50]") == Size(width: 320, height: 100))
        #expect(size("[320,900]") == Size(width: 320, height: 300))
        // The script failed, or gave something else.
        for json in [nil, "null", "[320]", "[0,240]", "{}", "nothing"] {
            #expect(size(json) == nil)
        }
    }

    @Test func windowsStartWithinTheirLimits() {
        let window = Window(
            size: Size(width: 1000, height: 50),
            configuration: .normal
                .minimumSize(Size(width: 0, height: 80))
                .maximumSize(Size(width: 600, height: 400))
        )
        #expect(window.size == Size(width: 600, height: 80))
        window.size = Size(width: 100, height: 900)
        #expect(window.size == Size(width: 100, height: 400))
    }
}
