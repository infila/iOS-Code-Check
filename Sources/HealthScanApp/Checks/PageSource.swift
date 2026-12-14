import Foundation

/// Bounded lexical structures for page inventory. This is not a Swift/Clang type checker.
enum PageSource {
    struct Token {
        var text: String
        var literal: Bool = false
        var line: Int
        var column: Int
        var conditional: Bool
    }

    struct Declaration {
        var name: String
        var bases: [String]
        var index: Int
        var body: Range<Int>
        var implementation: Bool
        var kind: String
    }

    struct File {
        var path: String
        var tokens: [Token]
        var pairs: [Int: Int]
        var declarations: [Declaration]
        var malformed: Bool

        func location(_ index: Int) -> PageLocation {
            PageLocation(file: path, line: tokens[index].line, column: tokens[index].column)
        }

        func owner(_ index: Int) -> Declaration? {
            declarations.filter { $0.body.contains(index) }.min { $0.body.count < $1.body.count }
        }

        func scope(_ index: Int) -> Int? {
            pairs.keys.filter { $0 < index && tokens[$0].text == "{" && (pairs[$0] ?? 0) >= index }.max()
        }

        func isVisible(_ definition: Int, at use: Int) -> Bool {
            guard definition < use else { return false }
            guard let open = scope(definition) else { return true }
            return open < use && (pairs[open] ?? 0) >= use
        }

        func expressionEnd(_ start: Int, limit: Int? = nil) -> Int {
            let end = min(limit ?? tokens.count, tokens.count)
            var index = start
            while index < end {
                let value = tokens[index].text
                if [";", ",", ")", "]", "}"].contains(value) { break }
                if index > start && tokens[index].line > tokens[index - 1].line
                    && ![".", "?", "!"].contains(value)
                    && !["=", ".", ","].contains(tokens[index - 1].text) { break }
                if ["(", "[", "{"].contains(value), let close = pairs[index] { index = close + 1 }
                else { index += 1 }
            }
            return index
        }

        /// A single preceding local binding, within its lexical scope. No call-chain traversal.
        func binding(_ name: String, before use: Int) -> Range<Int>? {
            guard use > 1 else { return nil }
            for index in stride(from: use - 1, through: 1, by: -1) where tokens[index].text == "=" {
                let left = index - 1
                var matches = tokens[left].text == name
                if !matches, tokens[left].text != ")" {
                    // Swift `let page: Type = ...`.
                    var cursor = left
                    while cursor > max(0, index - 12), ![";", "{", "}", "="].contains(tokens[cursor].text) {
                        if tokens[cursor].text == ":", cursor > 0, tokens[cursor - 1].text == name {
                            matches = true; break
                        }
                        cursor -= 1
                    }
                }
                guard matches, isVisible(index, at: use), index + 1 < use else { continue }
                if left > 0, tokens[left - 1].text == ".", left < 2 || tokens[left - 2].text != "self" { continue }
                let end = expressionEnd(index + 1, limit: use)
                if end > index + 1 { return (index + 1)..<end }
            }
            return nil
        }

        func arguments(_ open: Int) -> [Range<Int>] {
            guard let close = pairs[open] else { return [] }
            var result: [Range<Int>] = [], start = open + 1, index = start
            while index < close {
                if tokens[index].text == "," {
                    if start < index { result.append(start..<index) }
                    start = index + 1
                } else if ["(", "[", "{"].contains(tokens[index].text), let end = pairs[index] { index = end }
                index += 1
            }
            if start < close { result.append(start..<close) }
            return result
        }

        func value(_ argument: Range<Int>) -> Range<Int> {
            if argument.count >= 2, tokens[argument.lowerBound + 1].text == ":" {
                return (argument.lowerBound + 2)..<argument.upperBound
            }
            return argument
        }

        func labeledArgument(_ name: String, open: Int) -> Range<Int>? {
            arguments(open).first { tokens[$0.lowerBound].text == name && $0.count > 1
                && tokens[$0.lowerBound + 1].text == ":" }.map { value($0) }
        }
    }

    static func parse(_ source: String, path: String, operation: ScanOperation?) throws -> File {
        let tokens = try tokenize(source, operation: operation)
        var pairs: [Int: Int] = [:], stack: [Int] = [], malformed = false
        for index in tokens.indices where !tokens[index].literal {
            let text = tokens[index].text
            if ["(", "[", "{"].contains(text) { stack.append(index) }
            else if let wanted = [")": "(", "]": "[", "}": "{"][text] {
                if let open = stack.last, tokens[open].text == wanted { pairs[open] = index; stack.removeLast() }
                else { malformed = true }
            }
        }
        malformed = malformed || !stack.isEmpty
        var declarations: [Declaration] = []
        for index in tokens.indices where !tokens[index].literal {
            try operation?.checkpoint()
            let text = tokens[index].text
            if ["class", "struct", "enum"].contains(text), index + 1 < tokens.count,
               isIdentifier(tokens[index + 1]), !["func", "var", "let"].contains(tokens[index + 1].text) {
                var cursor = index + 2, colon: Int?
                // Stop at declaration delimiters; never borrow another type's body.
                while cursor < tokens.count && !["{", "}", ";", "="].contains(tokens[cursor].text) {
                    if ["class", "struct", "enum", "func"].contains(tokens[cursor].text) { break }
                    if tokens[cursor].text == ":", colon == nil { colon = cursor }
                    cursor += 1
                }
                guard cursor < tokens.count, tokens[cursor].text == "{", let close = pairs[cursor] else { continue }
                var bases: [String] = []
                if let colon {
                    var baseStart = colon + 1, current = baseStart, angle = 0
                    while current <= cursor {
                        if current == cursor || (tokens[current].text == "," && angle == 0) {
                            let identifiers = tokens[baseStart..<current].prefix { $0.text != "<" && $0.text != "where" }
                                .filter { isIdentifier($0) }.map(\.text)
                            if let name = identifiers.last { bases.append(name) }
                            baseStart = current + 1
                        } else if tokens[current].text == "<" { angle += 1 }
                        else if tokens[current].text == ">" { angle = max(0, angle - 1) }
                        current += 1
                    }
                }
                declarations.append(Declaration(name: tokens[index + 1].text, bases: bases, index: index,
                    body: (cursor + 1)..<close, implementation: true, kind: text))
            } else if text == "@", index + 2 < tokens.count,
                      ["interface", "implementation"].contains(tokens[index + 1].text) {
                let kind = tokens[index + 1].text, name = tokens[index + 2].text
                guard isIdentifier(tokens[index + 2]), let end = (index + 3..<tokens.count).first(where: {
                    tokens[$0].text == "@" && $0 + 1 < tokens.count && tokens[$0 + 1].text == "end"
                }) else { malformed = true; continue }
                var bases: [String] = []
                if index + 4 < tokens.count, tokens[index + 3].text == ":" { bases = [tokens[index + 4].text] }
                declarations.append(Declaration(name: name, bases: bases, index: index,
                    body: (index + 3)..<end, implementation: kind == "implementation", kind: kind))
            }
        }
        return File(path: path, tokens: tokens, pairs: pairs, declarations: declarations, malformed: malformed)
    }

    static func isIdentifier(_ token: Token) -> Bool {
        !token.literal && token.text.range(of: #"^[\p{L}_$][\p{L}\p{N}_$]*$"#, options: .regularExpression) != nil
    }

    private static func tokenize(_ source: String, operation: ScanOperation?) throws -> [Token] {
        let units = Array(ScanText.filteredSource(source, preservingStrings: true).utf16)
        var index = 0, line = 1, column = 1, conditionDepth = 0, beginning = true
        var tokens: [Token] = []
        func advance() {
            if units[index] == 10 { line += 1; column = 1; beginning = true }
            else { column += 1 }
            index += 1
        }
        func identifier(_ unit: UInt16) -> Bool {
            unit == 95 || unit == 36 || (unit >= 48 && unit <= 57)
                || (unit >= 65 && unit <= 90) || (unit >= 97 && unit <= 122) || unit >= 128
        }
        while index < units.count {
            if index % 1024 == 0 { try operation?.checkpoint() }
            if [9, 10, 13, 32].contains(units[index]) { advance(); continue }
            if beginning, units[index] == 35 {
                var end = index
                while end < units.count && units[end] != 10 { end += 1 }
                let directive = String(decoding: units[index..<end], as: UTF16.self)
                if directive.range(of: #"^#\s*(if|ifdef|ifndef)\b"#, options: .regularExpression) != nil { conditionDepth += 1 }
                if directive.range(of: #"^#\s*endif\b"#, options: .regularExpression) != nil { conditionDepth = max(0, conditionDepth - 1) }
                if directive.range(of: #"^#\s*[A-Za-z]+\b"#, options: .regularExpression) != nil {
                    var continued: Bool
                    repeat {
                        continued = end > index && units[end - 1] == 92
                        while index < end { advance() }
                        if index < units.count { advance() }
                        end = index
                        while end < units.count && units[end] != 10 { end += 1 }
                    } while continued && index < units.count
                    continue
                }
            }
            beginning = false
            let start = index, tokenLine = line, tokenColumn = column
            // Objective-C++ raw strings may contain quotes and entire fake declarations.
            if units[index] == 82, index + 1 < units.count, units[index + 1] == 34,
               let open = units[(index + 2)..<min(units.count, index + 19)].firstIndex(of: 40) {
                let ending: [UInt16] = [41] + Array(units[(index + 2)..<open]) + [34]
                while index <= open { advance() }
                while index < units.count {
                    if index + ending.count <= units.count && Array(units[index..<(index + ending.count)]) == ending {
                        for _ in ending { advance() }; break
                    }
                    advance()
                }
                tokens.append(Token(text: "", literal: true, line: tokenLine, column: tokenColumn, conditional: conditionDepth > 0))
                continue
            }
            var hashes = 0
            while index + hashes < units.count && units[index + hashes] == 35 { hashes += 1 }
            let quoteIndex = index + hashes
            if quoteIndex < units.count && (units[quoteIndex] == 34 || (hashes == 0 && units[quoteIndex] == 39)) {
                let quote = units[quoteIndex]
                let width = quote == 34 && quoteIndex + 2 < units.count && units[quoteIndex + 1] == 34 && units[quoteIndex + 2] == 34 ? 3 : 1
                while index < quoteIndex + width { advance() }
                let content = index
                var contentEnd = index
                while index < units.count {
                    if hashes == 0 && units[index] == 92 {
                        advance(); if index < units.count { advance() }; continue
                    }
                    if index + width + hashes <= units.count,
                       (0..<width).allSatisfy({ units[index + $0] == quote }),
                       (0..<hashes).allSatisfy({ units[index + width + $0] == 35 }) {
                        contentEnd = index
                        for _ in 0..<(width + hashes) { advance() }
                        break
                    }
                    advance(); contentEnd = index
                }
                let value = String(decoding: units[content..<contentEnd], as: UTF16.self)
                tokens.append(Token(text: value, literal: true, line: tokenLine, column: tokenColumn, conditional: conditionDepth > 0))
            } else if identifier(units[index]), !(units[index] >= 48 && units[index] <= 57) {
                advance()
                while index < units.count && identifier(units[index]) { advance() }
                tokens.append(Token(text: String(decoding: units[start..<index], as: UTF16.self), line: tokenLine,
                    column: tokenColumn, conditional: conditionDepth > 0))
            } else {
                advance()
                tokens.append(Token(text: String(decoding: units[start..<index], as: UTF16.self), line: tokenLine,
                    column: tokenColumn, conditional: conditionDepth > 0))
            }
        }
        return tokens
    }
}
