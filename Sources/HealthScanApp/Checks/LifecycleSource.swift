import Foundation

/// A bounded lexical structure index. It does not resolve Swift/ObjC types or execute code.
enum LifecycleSource {
    struct Declaration {
        var name: String
        var bases: [String]
        var isEntry: Bool
        var file: String
        var line: Int
        var conditional: Bool
        var hasSceneBody: Bool
    }
    struct File {
        var path: String
        var types: [Declaration]
        var importsSwiftUI: Bool
        var shadowsApp: Bool
    }

    static func matches(_ pattern: String, _ text: String) -> Bool {
        text.range(of: pattern, options: .regularExpression) != nil
    }
    static func captures(_ pattern: String, _ text: String) -> [[String]] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let ns = text as NSString
        return regex.matches(in: text, range: NSRange(location: 0, length: ns.length)).map { match in
            (1..<match.numberOfRanges).map { match.range(at: $0).location == NSNotFound ? "" : ns.substring(with: match.range(at: $0)) }
        }
    }
    private static func closingBrace(_ text: NSString, at open: Int) -> Int? {
        var depth = 0
        for index in open..<text.length {
            if text.character(at: index) == 123 { depth += 1 }
            if text.character(at: index) == 125 { depth -= 1; if depth == 0 { return index } }
        }
        return nil
    }
    static func parse(_ source: String, file: String, operation: ScanOperation?) throws -> File {
        try operation?.checkpoint()
        let code = ScanText.filteredSource(source)
        let ns = code as NSString
        let conditional = matches(#"(?m)^\s*#\s*(?:if|ifdef|ifndef)\b"#, code)
        func line(_ offset: Int) -> Int { ns.substring(to: offset).utf16.filter { $0 == 10 }.count + 1 }
        var types: [Declaration] = []
        let swift = try! NSRegularExpression(pattern: #"((?:(?:@\w+(?:\([^)]*\))?|public|internal|private|fileprivate|open|final)\s+)*)\b(?:class|struct)\s+(\w+)\s*:\s*([^{}]+)\{"#)
        for match in swift.matches(in: code, range: NSRange(location: 0, length: ns.length)) {
            try operation?.checkpoint()
            let open = NSMaxRange(match.range) - 1
            guard let close = closingBrace(ns, at: open) else { continue }
            let range = NSRange(location: open + 1, length: close - open - 1)
            let bases = ns.substring(with: match.range(at: 3)).split(separator: ",").map {
                $0.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "SwiftUI.", with: "").replacingOccurrences(of: "UIKit.", with: "")
            }
            let attributes = ns.substring(with: match.range(at: 1))
            types.append(Declaration(name: ns.substring(with: match.range(at: 2)), bases: bases,
                isEntry: matches(#"@main\b"#, attributes), file: file, line: line(match.range.location),
                conditional: conditional, hasSceneBody: matches(#"\bvar\s+body\s*:\s*some\s+(?:SwiftUI\.)?Scene\b"#, ns.substring(with: range))))
        }
        let objc = try! NSRegularExpression(pattern: #"@(interface|implementation)\s+(\w+)(?:\s*:\s*(\w+))?(?:\s*<([^>]+)>)?[^\n]*"#)
        for match in objc.matches(in: code, range: NSRange(location: 0, length: ns.length)) {
            try operation?.checkpoint()
            let start = NSMaxRange(match.range)
            let remaining = NSRange(location: start, length: ns.length - start)
            let end = ns.range(of: "@end", range: remaining)
            guard end.location != NSNotFound else { continue }
            let superclass = match.range(at: 3).location == NSNotFound ? [] : [ns.substring(with: match.range(at: 3))]
            let protocols = match.range(at: 4).location == NSNotFound ? [] : ns.substring(with: match.range(at: 4)).split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            types.append(Declaration(name: ns.substring(with: match.range(at: 2)), bases: superclass + protocols,
                isEntry: false, file: file, line: line(match.range.location), conditional: conditional, hasSceneBody: false))
        }
        return File(path: file, types: types,
            importsSwiftUI: matches(#"\bimport\s+SwiftUI\b"#, code),
            shadowsApp: matches(#"\b(?:protocol|typealias|class|struct)\s+App\b"#, code))
    }

    static func conforms(_ type: Declaration, to protocolName: String, in types: [Declaration], visited: Set<String> = []) -> Bool {
        guard !visited.contains(type.name) else { return false }
        let bases = Set(types.filter { $0.name == type.name }.flatMap(\.bases))
        if bases.contains(protocolName) { return true }
        let visited = visited.union([type.name])
        return types.filter { bases.contains($0.name) }
            .contains { conforms($0, to: protocolName, in: types, visited: visited) }
    }

}
