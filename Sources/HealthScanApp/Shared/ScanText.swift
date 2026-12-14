import Foundation

/// Text helpers shared by repository scans and build-log parsing.
enum ScanText {
    static let supportedSourceExtensions: Set<String> = ["m", "mm", "h", "swift", "c", "cc", "cpp", "cxx", "hpp", "hh", "pch"]
    static let sourceExtensions = ["m": "objc", "mm": "objcxx", "h": "objc_header", "swift": "swift"]

    static func countLines(in data: Data) -> Int {
        guard !data.isEmpty else { return 0 }
        return data.filter { $0 == 0x0A }.count + (data.last == 0x0A ? 0 : 1)
    }
    static func firstCaptureGroups(_ pattern: String, _ text: String) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        return (1..<match.numberOfRanges).map { index in
            Range(match.range(at: index), in: text).map { String(text[$0]) } ?? ""
        }
    }
    static func replacingMatches(_ pattern: String, in text: String, with replacement: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return text }
        return regex.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: replacement)
    }

    /// Replaces comment and string content with spaces while preserving UTF-16 offsets/newlines.
    /// Supports nested block comments, ObjC/Swift strings, multiline and Swift raw strings.
    static func filteredSource(_ source: String, preservingStrings: Bool = false) -> String {
        let input = Array(source.utf16)
        var output = input
        var index = 0
        func blank(_ start: Int, _ end: Int) {
            for offset in start..<end where input[offset] != 10 && input[offset] != 13 { output[offset] = 32 }
        }
        while index < input.count {
            let start = index
            if input[index] == 47, index + 1 < input.count, input[index + 1] == 47 {
                while index < input.count && input[index] != 10 { index += 1 }
                blank(start, index)
            } else if input[index] == 47, index + 1 < input.count, input[index + 1] == 42 {
                index += 2
                var depth = 1
                while index < input.count && depth > 0 {
                    if index + 1 < input.count && input[index] == 47 && input[index + 1] == 42 { depth += 1; index += 2
                    } else if index + 1 < input.count && input[index] == 42 && input[index + 1] == 47 { depth -= 1; index += 2
                    } else { index += 1 }
                }
                blank(start, index)
            } else if input[index] == 82, index + 1 < input.count, input[index + 1] == 34,
                      let open = input[(index + 2)..<min(input.count, index + 19)].firstIndex(of: 40) {
                // C++ R"delimiter(... )delimiter" raw string.
                let delimiter = Array(input[(index + 2)..<open])
                let ending: [UInt16] = [41] + delimiter + [34]
                index = open + 1
                while index < input.count {
                    if index + ending.count <= input.count && Array(input[index..<(index + ending.count)]) == ending { index += ending.count; break }
                    index += 1
                }
                if !preservingStrings { blank(start, index) }
            } else {
                var hashes = 0
                while index + hashes < input.count && input[index + hashes] == 35 { hashes += 1 }
                let quoteIndex = index + hashes
                if quoteIndex < input.count && (input[quoteIndex] == 34 || (hashes == 0 && input[quoteIndex] == 39)) {
                    let quote = input[quoteIndex]
                    let width = quote == 34 && quoteIndex + 2 < input.count && input[quoteIndex + 1] == quote && input[quoteIndex + 2] == quote ? 3 : 1
                    index = quoteIndex + width
                    while index < input.count {
                        if hashes == 0 && input[index] == 92 { index = min(input.count, index + 2); continue }
                        if index + width + hashes <= input.count && (0..<width).allSatisfy({ input[index + $0] == quote })
                            && (0..<hashes).allSatisfy({ input[index + width + $0] == 35 }) {
                            index += width + hashes
                            break
                        }
                        index += 1
                    }
                    if !preservingStrings { blank(start, index) }
                } else { index += 1 }
            }
        }
        return String(decoding: output, as: UTF16.self)
    }
}
