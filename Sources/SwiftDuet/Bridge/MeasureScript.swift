/// The script that measures a page, to size its window to fit it.
///
/// The width is the page's natural width (`max-content`), kept between a minimum and a maximum; the height is the
/// page's height at that width, kept within the same limits.
enum MeasureScript {
    /// The body of a JavaScript function that returns the width and the height. Its parameters are `minimumWidth` and
    /// `maximumWidth`.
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

    /// The size that the script's result describes, or `nil` if it's not one.
    static func size(from numbers: [Double], minimum: Size, maximum: Size) -> Size? {
        guard numbers.count == 2, numbers.allSatisfy({ $0.isFinite && $0 > 0 }) else {
            return nil
        }
        return Size(width: numbers[0], height: min(max(numbers[1], minimum.height), maximum.height))
    }
}
