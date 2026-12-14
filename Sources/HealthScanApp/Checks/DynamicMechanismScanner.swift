import Foundation

enum DynamicMechanismCategory: String, Codable, CaseIterable, Hashable {
    case methodExchange = "method_exchange"
    case runtimeMutation = "runtime_mutation"
    case messageForwarding = "message_forwarding"

    var title: String {
        switch self {
        case .methodExchange: return L10n.text("mechanisms.category.method_exchange")
        case .runtimeMutation: return L10n.text("mechanisms.category.runtime_mutation")
        case .messageForwarding: return L10n.text("mechanisms.category.message_forwarding")
        }
    }
}

struct DynamicMechanismRecord: Codable, Hashable, Identifiable {
    var category: DynamicMechanismCategory
    var symbol: String
    /// direct_call or method_implementation; neither proves runtime execution.
    var kind: String
    var file: String
    var line: Int
    /// One-based UTF-16 column, consistent with the existing dynamic lookup scan.
    var column: Int
    var sourceLine: String
    var conditional: Bool

    var id: String { "\(file):\(line):\(column):\(symbol):\(kind)" }
}

struct DynamicMechanismReport: Codable, Hashable {
    enum State: String, Codable { case scanned, partial, unavailable, skipped }
    var state: State
    var checkedFiles: Int
    var unreadableFiles: [String]
    var excludedTestTargets: [String]
    var records: [DynamicMechanismRecord]
    var limitations: [String]
    var basis: [RuleBasis]
    /// Nil means an older report did not store lookup results in this section.
    var lookupRecords: [ScanEvidence]? = nil

    var summary: String {
        if state == .skipped { return L10n.text("static.test_targets.only_tests") }
        if state == .unavailable { return L10n.text("mechanisms.unavailable") }
        let lookups = lookupRecords ?? []
        if records.isEmpty && lookups.isEmpty { return L10n.text("mechanisms.empty") }
        return L10n.format("mechanisms.summary", String(records.count + lookups.count),
            String(Set(records.map(\.file) + lookups.map(\.file)).count))
    }
}

/// Finite lexical rules for explicit calls and hook implementations. No macro
/// expansion, symbol resolution, call-graph traversal or runtime compatibility verdict.
enum DynamicMechanismScanner {
    static let callCategories: [String: DynamicMechanismCategory] = [
        "method_exchangeImplementations": .methodExchange,
        "method_setImplementation": .runtimeMutation,
        "class_addMethod": .runtimeMutation,
        "class_replaceMethod": .runtimeMutation,
        "object_setClass": .runtimeMutation,
        "objc_allocateClassPair": .runtimeMutation,
        "objc_registerClassPair": .runtimeMutation,
        "objc_disposeClassPair": .runtimeMutation
    ]
    private static let hooks: [String: DynamicMechanismCategory] = [
        "forwardingTargetForSelector": .messageForwarding,
        "methodSignatureForSelector": .messageForwarding,
        "forwardInvocation": .messageForwarding,
        "resolveInstanceMethod": .runtimeMutation,
        "resolveClassMethod": .runtimeMutation
    ]
    private struct Token {
        var text: String
        var line: Int
        var column: Int
        var conditional: Bool
    }
    private static let tokenExpression = try! NSRegularExpression(pattern: #"[\p{L}_$][\p{L}\p{N}_$]*|::|->|[^\s]"#)
    private static let directiveExpression = try! NSRegularExpression(pattern: #"^\s*#\s*(define|undef|ifdef|ifndef|if|elif|else|endif|include|import|pragma|error|warning|line)\b"#)

    static func sourceRecords(_ source: String, file: String, operation: ScanOperation? = nil) throws -> [DynamicMechanismRecord] {
        try operation?.checkpoint()
        guard callCategories.keys.contains(where: { source.contains($0) })
            || hooks.keys.contains(where: { source.contains($0) }) || source.contains("forwardingTarget") else { return [] }
        let lines = source.components(separatedBy: "\n").map { $0.hasSuffix("\r") ? String($0.dropLast()) : $0 }
        let filteredLines = ScanText.filteredSource(source).components(separatedBy: "\n")
        var masked: [String] = [], conditionalLines: [Bool] = []
        var depth = 0, continuation = false, shadowed = Set<String>()
        for line in filteredLines {
            try operation?.checkpoint()
            let match = directiveExpression.firstMatch(in: line, range: NSRange(line.startIndex..., in: line))
            conditionalLines.append(depth > 0)
            if let match, let range = Range(match.range(at: 1), in: line) {
                let directive = String(line[range])
                if ["if", "ifdef", "ifndef"].contains(directive) { depth += 1 }
                if directive == "endif" { depth = max(0, depth - 1) }
                if ["define", "undef"].contains(directive),
                   let name = ScanText.firstCaptureGroups(#"^\s*#\s*(?:define|undef)\s+([A-Za-z_][A-Za-z0-9_]*)"#, line)?.first {
                    shadowed.insert(name)
                }
            }
            if match != nil || continuation {
                masked.append(String(repeating: " ", count: line.utf16.count))
                continuation = line.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("\\")
            } else { masked.append(line) }
        }
        let code = masked.joined(separator: "\n")
        let nsCode = code as NSString
        var lineStarts = [0], offset = 0
        for line in masked.dropLast() { offset += line.utf16.count + 1; lineStarts.append(offset) }
        var tokens: [Token] = [], lineIndex = 0
        for match in tokenExpression.matches(in: code, range: NSRange(code.startIndex..., in: code)) {
            if tokens.count % 256 == 0 { try operation?.checkpoint() }
            while lineIndex + 1 < lineStarts.count && lineStarts[lineIndex + 1] <= match.range.location { lineIndex += 1 }
            tokens.append(Token(text: nsCode.substring(with: match.range), line: lineIndex + 1,
                column: match.range.location - lineStarts[lineIndex] + 1, conditional: conditionalLines[lineIndex]))
        }
        var pairs: [Int: Int] = [:], stack: [Int] = [], braces: [Int] = []
        var enclosingBrace: [Int: Int] = [:]
        for i in tokens.indices {
            if i % 256 == 0 { try operation?.checkpoint() }
            if let parent = braces.last { enclosingBrace[i] = parent }
            let text = tokens[i].text
            if ["(", "[", "{"].contains(text) {
                stack.append(i)
                if text == "{" { braces.append(i) }
            } else if let open = stack.last, ["(": ")", "[": "]", "{": "}"][tokens[open].text] == text {
                pairs[open] = i; stack.removeLast()
                if text == "}" { braces.removeLast() }
            }
        }
        func word(_ i: Int) -> String { tokens.indices.contains(i) ? tokens[i].text : "" }
        func isIdentifier(_ text: String) -> Bool {
            text.first.map { $0.isLetter || $0 == "_" || $0 == "$" } ?? false
        }
        // Conservatively suppress bare same-file custom functions, bindings and
        // function-pointer variables. A prototype alone is not a function definition.
        for i in tokens.indices where callCategories[word(i)] != nil {
            let previous = word(i - 1), next = word(i + 1)
            if ["func", "let", "var"].contains(previous)
                || ((["*", "&"].contains(previous) || isIdentifier(previous)
                    && !["return", "throw", "try", "await", "case"].contains(previous)) && [")", "=", ",", ";"].contains(next)) {
                shadowed.insert(word(i))
            }
            if next == "(", let close = pairs[i + 1], word(close + 1) == "{",
               (isIdentifier(previous) && !["return", "throw", "try", "await"].contains(previous) || previous == "*") {
                shadowed.insert(word(i))
            }
        }
        var records: [DynamicMechanismRecord] = []
        func append(_ i: Int, symbol: String, category: DynamicMechanismCategory, kind: String) {
            let token = tokens[i]
            records.append(DynamicMechanismRecord(category: category, symbol: symbol, kind: kind, file: file,
                line: token.line, column: token.column, sourceLine: lines[token.line - 1], conditional: token.conditional))
        }
        let callPrefixes: Set<String> = ["", "{", "}", ";", "=", "(", ",", "return", "try", "await", "!", "?", ":", "&", "|"]
        for i in tokens.indices {
            if i % 256 == 0 { try operation?.checkpoint() }
            guard let category = callCategories[word(i)], word(i + 1) == "(", pairs[i + 1] != nil else { continue }
            let previous = word(i - 1)
            let qualified = file.hasSuffix(".swift") && previous == "." && word(i - 2) == "ObjectiveC"
                && word(i - 3) != "."
            let global = previous == "::" && !isIdentifier(word(i - 2)) && word(i - 2) != ">"
            let swiftNewStatement = file.hasSuffix(".swift") && i > 0 && tokens[i - 1].line < tokens[i].line
                && masked[tokens[i].line - 1].prefix(tokens[i].column - 1).allSatisfy(\.isWhitespace)
            guard (qualified || !shadowed.contains(word(i)) && (global || callPrefixes.contains(previous) || swiftNewStatement)) else { continue }
            // A bare Objective-C message selector is not a C runtime call.
            if previous == "(", word(i - 2) == "selector" { continue }
            append(i, symbol: word(i), category: category, kind: "direct_call")
        }
        // Objective-C hooks must have one selector argument, a body, and appear
        // at implementation scope. Interface/protocol declarations and calls do not count.
        var implementation = false
        for i in tokens.indices {
            if word(i) == "@", enclosingBrace[i] == nil {
                if word(i + 1) == "implementation" { implementation = true }
                if ["end", "interface", "protocol"].contains(word(i + 1)) { implementation = false }
            }
            guard implementation, enclosingBrace[i] == nil, ["-", "+"].contains(word(i)),
                  word(i + 1) == "(", let returnEnd = pairs[i + 1],
                  let category = hooks[word(returnEnd + 1)], word(returnEnd + 2) == ":",
                  word(returnEnd + 3) == "(", let typeEnd = pairs[returnEnd + 3],
                  isIdentifier(word(typeEnd + 1)), word(typeEnd + 2) == "{", pairs[typeEnd + 2] != nil else { continue }
            let name = word(returnEnd + 1)
            if name.hasPrefix("resolve"), word(i) != "+" { continue }
            append(i, symbol: name + ":", category: category, kind: "method_implementation")
        }
        // Only explicit Swift overrides of the three Swift-accessible hooks.
        // NSInvocation and methodSignatureForSelector are unavailable in Swift.
        if file.hasSuffix(".swift") {
            var typeBodies = Set<Int>()
            for i in tokens.indices where ["class", "extension"].contains(word(i)) && isIdentifier(word(i + 1)) && word(i + 1) != "func" {
                var j = i + 2
                while j < tokens.count && !["{", "}", ";"].contains(word(j)) { j += 1 }
                if word(j) == "{" { typeBodies.insert(j) }
            }
            for i in tokens.indices where word(i) == "func" {
                guard let parent = enclosingBrace[i], typeBodies.contains(parent) else { continue }
                let name = word(i + 1)
                guard ["forwardingTarget", "resolveInstanceMethod", "resolveClassMethod"].contains(name),
                      word(i + 2) == "(", let close = pairs[i + 2] else { continue }
                var start = i
                while start > parent + 1 && !["{", "}", ";", "var", "let", "func"].contains(word(start - 1)) { start -= 1 }
                let modifiers = tokens[start..<i].map(\.text)
                guard modifiers.contains("override"), name == "forwardingTarget" || modifiers.contains("class") else { continue }
                let parameters = tokens[(i + 3)..<close].map(\.text)
                guard parameters.count >= 4, parameters[0] == (name == "forwardingTarget" ? "for" : "_"),
                      isIdentifier(parameters[1]), parameters[2] == ":",
                      parameters[3] == "Selector" || parameters.dropFirst(3).starts(with: ["ObjectiveC", ".", "Selector"]),
                      !parameters.contains(","), !parameters.contains("=") else { continue }
                var body = close + 1
                while body < tokens.count && !["{", "}", ";"].contains(word(body)) { body += 1 }
                guard word(body) == "{", pairs[body] != nil else { continue }
                let symbol = name == "forwardingTarget" ? "forwardingTarget(for:)" : name + "(_:)"
                append(i, symbol: symbol, category: name == "forwardingTarget" ? .messageForwarding : .runtimeMutation,
                    kind: "method_implementation")
            }
        }
        return records.sorted { ($0.line, $0.column, $0.symbol) < ($1.line, $1.column, $1.symbol) }
    }

    static func report(_ context: ScanContext, evidence: StaticEvidenceIndex,
                       testFilter: TestTargetFilter) throws -> DynamicMechanismReport {
        try context.operation?.checkpoint()
        let sources = Set(context.files).filter { ScanText.supportedSourceExtensions.contains(($0 as NSString).pathExtension) }
        let unreadable = sources.filter { !evidence.readableSourceFiles.contains($0) }.sorted()
        let records = try evidence.dynamicMechanismRecords(in: context)
        let lookups = try evidence.dynamicLookupRecords(in: context)
        let checked = sources.count - unreadable.count
        let state: DynamicMechanismReport.State = testFilter.onlyTests ? .skipped : checked == 0 ? .unavailable
            : !unreadable.isEmpty || !context.summary.gaps.isEmpty ? .partial : .scanned
        return DynamicMechanismReport(state: state, checkedFiles: checked, unreadableFiles: unreadable,
            excludedTestTargets: testFilter.targetNames, records: records,
            limitations: [L10n.text("mechanisms.limitations"), L10n.text("mechanisms.lookup.limitations"),
                L10n.format("mechanisms.identity.scope", String(DynamicAPIIdentityRules.publicClasses.count), String(DynamicAPIIdentityRules.privateClasses.count))]
                + context.summary.limitations
                + context.summary.gaps.map { $0.path + ": " + $0.reason },
            basis: [RuleBasis(source: "Objective-C Runtime", url: "https://developer.apple.com/documentation/objectivec/objective-c-runtime",
                verifiedOn: "2026-11-16", effectiveTime: nil, datePrecision: nil),
                RuleBasis(source: "NSObject — Forwarding Messages / Dynamically Resolving Methods",
                    url: "https://developer.apple.com/documentation/objectivec/nsobject-swift.class",
                    verifiedOn: "2026-11-16", effectiveTime: nil, datePrecision: nil)],
            lookupRecords: lookups)
    }
}
