/// Finds the paths written in `@Exposed("…")` attributes, so that the build-tool plugin can declare the files the
/// generator writes before it runs.
///
/// A plugin can't use swift-syntax, so this is a small scanner that skips comments and other string literals. The
/// generator checks the result: a path the scanner misses, or finds by mistake, stops the build with an error.
enum ExposedPaths {
    /// The paths of the `@Exposed` attributes in `source`, in order.
    static func find(in source: String) -> [String] {
        let text = Array(source.unicodeScalars)
        var paths: [String] = []
        var index = 0

        /// Whether `word` starts at `position`.
        func matches(_ word: String, at position: Int) -> Bool {
            let scalars = Array(word.unicodeScalars)
            guard position + scalars.count <= text.count else {
                return false
            }
            return Array(text[position ..< position + scalars.count]) == scalars
        }

        /// The position after the whitespace that starts at `position`.
        func skipWhitespace(from position: Int) -> Int {
            var position = position
            while position < text.count, text[position].properties.isWhitespace {
                position += 1
            }
            return position
        }

        /// The position after the string literal that starts at `position`, and its contents when it's a single-line
        /// literal without escapes, raw or not.
        func skipString(from position: Int) -> (end: Int, contents: String?) {
            var pounds = 0
            var position = position
            while position < text.count, text[position] == "#" {
                pounds += 1
                position += 1
            }
            let delimiter = String(repeating: "#", count: pounds)
            if matches("\"\"\"", at: position) {
                position += 3
                while position < text.count, !matches("\"\"\"" + delimiter, at: position) {
                    position += 1
                }
                return (min(position + 3 + pounds, text.count), nil)
            }
            position += 1
            var contents = ""
            var isPlain = true
            while position < text.count, text[position] != "\n" {
                if text[position] == "\\", matches("\\" + delimiter, at: position) {
                    isPlain = false
                    position += 2 + pounds
                    continue
                }
                if text[position] == "\"", matches("\"" + delimiter, at: position) {
                    return (position + 1 + pounds, isPlain ? contents : nil)
                }
                contents.unicodeScalars.append(text[position])
                position += 1
            }
            return (position, nil)
        }

        while index < text.count {
            if matches("//", at: index) {
                while index < text.count, text[index] != "\n" {
                    index += 1
                }
            }
            else if matches("/*", at: index) {
                var depth = 0
                repeat {
                    if matches("/*", at: index) {
                        depth += 1
                        index += 2
                    }
                    else if matches("*/", at: index) {
                        depth -= 1
                        index += 2
                    }
                    else {
                        index += 1
                    }
                }
                while depth > 0 && index < text.count
            }
            else if text[index] == "\"" || (text[index] == "#" && (matches("#\"", at: index) || matches(
                "##",
                at: index
            ))) {
                index = skipString(from: index).end
            }
            else if let attribute = ["@SwiftDuet.Exposed", "@Exposed"].first(where: { matches($0, at: index) }) {
                index += attribute.unicodeScalars.count
                let open = skipWhitespace(from: index)
                guard open < text.count, text[open] == "(" else {
                    continue
                }
                let start = skipWhitespace(from: open + 1)
                guard start < text.count, text[start] == "\"" || text[start] == "#" else {
                    continue
                }
                let string = skipString(from: start)
                if let contents = string.contents {
                    paths.append(contents)
                }
                index = string.end
            }
            else {
                index += 1
            }
        }
        return paths
    }

    /// The name of the file the generator writes for `path` in JavaScript: its last component, with `.js` instead of
    /// its extension. It follows the generator's rule, which PathWorks implements.
    static func javaScriptFileName(for path: String) -> String {
        let name = path.split(separator: "/").last.map(String.init) ?? ""
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex, name.index(after: dot) != name.endIndex else {
            return name + ".js"
        }
        return name[..<dot] + ".js"
    }
}
