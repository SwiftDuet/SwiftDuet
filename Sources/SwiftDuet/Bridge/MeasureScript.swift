import Foundation

/// JavaScript snippet that measures a page's natural size for fit-to-content window sizing.
///
/// Width is the page's intrinsic `max-content` width clamped between minimum and maximum bounds; height is the page's
/// resulting height at that width, also clamped.
enum MeasureScript {
    /// Body of a JavaScript function returning `[width, height]`, given `minimumWidth` and `maximumWidth` parameters.
    static let body = """
    const root = document.documentElement;
    const body = document.body;
    const saved = [root.style.width, root.style.height, body?.style.height];
    root.style.width = "max-content";
    const natural = Math.ceil(root.getBoundingClientRect().width);
    const width = Math.min(Math.max(natural, minimumWidth), maximumWidth);
    root.style.width = width + "px";
    // Without a doctype, <html> and <body> stretch to fill the window.
    root.style.height = "max-content";
    if (body) body.style.height = "max-content";
    const height = Math.ceil(root.getBoundingClientRect().height);
    [root.style.width, root.style.height] = saved;
    if (body) body.style.height = saved[2];
    return [width, height];
    """

    /// Converts the script's numeric `[width, height]` result into a `Size`, or returns `nil` if invalid.
    static func size(from numbers: [Double], minimum: Size, maximum: Size) -> Size? {
        guard numbers.count == 2, numbers.allSatisfy({ $0.isFinite && $0 > 0 }) else {
            return nil
        }
        return Size(width: numbers[0], height: min(max(numbers[1], minimum.height), maximum.height))
    }

    /// Converts the script's result as JSON text into a `Size`, or returns `nil` if the script failed (`json` is `nil`)
    /// or its result is invalid.
    static func size(fromJSON json: String?, minimum: Size, maximum: Size) -> Size? {
        guard let json, let numbers = try? JSONDecoder().decode([Double].self, from: Data(json.utf8)) else {
            return nil
        }
        return size(from: numbers, minimum: minimum, maximum: maximum)
    }
}
