import Foundation

/// Bounded, same-file string evaluation. Finding a name does not establish API
/// visibility, the receiving object's type, or whether the lookup executes.
enum DynamicLookupScanner {
    private static let functions = ["NSClassFromString": "object", "objc_getClass": "object",
                                    "NSSelectorFromString": "method", "sel_registerName": "method"]
    private struct Token {
        var text: String
        var literal: String? = nil
        var isString = false
        var line: Int
        var column: Int
        var scope: [Int]
        var conditional = false
    }
    private struct Binding {
        var index: Int
        var scope: [Int]
        var expression: Range<Int>?
    }
    private struct Function {
        var name: String
        var scope: [Int]
        var parameters: [String]
        var expression: Range<Int>
    }

    /// One lookup per file/line/column/function, independent of target ownership.
    static func lookupEvidence(_ evidence: [ScanEvidence], found: Bool) -> [ScanEvidence] {
        var seen: Set<String> = []
        return evidence.filter {
            guard $0.dynamicLookup != nil, ($0.dynamicLookup?.name != nil) == found else { return false }
            let key = "\($0.file):\($0.lines):\($0.dynamicLookup?.column ?? 0):\($0.symbol ?? "")"
            return seen.insert(key).inserted
        }.sorted { ($0.file, $0.lines.first ?? 0, $0.dynamicLookup?.column ?? 0) < ($1.file, $1.lines.first ?? 0, $1.dynamicLookup?.column ?? 0) }
    }

    static func summary(for evidence: [ScanEvidence]) -> String {
        let found = lookupEvidence(evidence, found: true), missing = lookupEvidence(evidence, found: false)
        let records = found + missing
        return L10n.format("mechanisms.lookup.summary", String(records.count), String(found.count), String(missing.count))
            + "\n" + L10n.format("mechanisms.identity.summary",
                String(records.filter { $0.dynamicLookup?.verification == .nonPublicName }.count),
                String(records.filter { $0.dynamicLookup?.verification == .needsVerification }.count),
                String(records.filter { $0.dynamicLookup?.verification == .publicName }.count))
    }

    static func scan(_ source: String, file: String, operation: ScanOperation?) throws -> [ScanEvidence] {
        let tokens = try tokenize(source, operation: operation)
        var pairs: [Int: Int] = [:], stack: [Int] = []
        for i in tokens.indices {
            if ["(", "[", "{"].contains(tokens[i].text) { stack.append(i) }
            else if [")", "]", "}"].contains(tokens[i].text), let open = stack.last,
                    ["(": ")", "[": "]", "{": "}"][tokens[open].text] == tokens[i].text {
                pairs[open] = i
                stack.removeLast()
            }
        }
        func visible(_ declaration: [Int], at scope: [Int]) -> Bool { scope.starts(with: declaration) }
        func split(_ range: Range<Int>, on separator: String) -> [Range<Int>] {
            var start = range.lowerBound, i = start, parts: [Range<Int>] = []
            while i < range.upperBound {
                if let close = pairs[i], close < range.upperBound { i = close + 1; continue }
                if tokens[i].text == separator { parts.append(start..<i); start = i + 1 }
                i += 1
            }
            parts.append(start..<range.upperBound)
            return parts
        }
        func expressionEnd(_ start: Int) -> Int {
            var i = start
            while i < tokens.count {
                if [";", "}"].contains(tokens[i].text) { break }
                if i > start, tokens[i].line > tokens[i - 1].line,
                   tokens[i - 1].text != "+", tokens[i].text != "+" { break }
                if let close = pairs[i] { i = close + 1 } else { i += 1 }
            }
            return i
        }
        var bindings: [String: [Binding]] = [:], helpers: [String: [Function]] = [:]
        var declarations: Set<Int> = []
        for i in tokens.indices {
            if i % 256 == 0 { try operation?.checkpoint() }
            let token = tokens[i]
            // Immutable Swift bindings; mutable bindings still shadow outer constants.
            if ["let", "var"].contains(token.text), i + 1 < tokens.count {
                let name = tokens[i + 1].text
                var equal = i + 2
                while equal < tokens.count, tokens[equal].line == token.line,
                      !["=", ";", "{", "}"].contains(tokens[equal].text) { equal += 1 }
                let value = equal < tokens.count && tokens[equal].text == "=" && token.text == "let" && !token.conditional
                    ? (equal + 1)..<expressionEnd(equal + 1) : nil
                bindings[name, default: []].append(Binding(index: i, scope: token.scope, expression: value))
            }
            // NSString * const Name, char * const Name, and constexpr names.
            if token.text == "=", i > 1 {
                var start = i - 1
                while start > 0, tokens[start - 1].line == token.line,
                      ![";", "{", "}"].contains(tokens[start - 1].text) { start -= 1 }
                let prefix = tokens[start..<i].map(\.text)
                let immutable = prefix.contains("constexpr") || (prefix.count >= 3 && prefix.suffix(3).first == "*" && prefix[prefix.count - 2] == "const")
                if !prefix.contains("let"), !prefix.contains("var"),
                   immutable || prefix.contains("NSString") || prefix.contains("char") {
                    bindings[tokens[i - 1].text, default: []].append(Binding(index: i, scope: token.scope,
                        expression: immutable && !token.conditional ? (i + 1)..<expressionEnd(i + 1) : nil))
                }
            }
            // C/ObjC declarations are not lookup calls. Parameters shadow file constants.
            if token.text == "(", i >= 2, let close = pairs[i],
               ["Class", "SEL", "void", "id", "char", "NSString", "int", "bool", "*"].contains(tokens[i - 2].text),
               close + 1 < tokens.count, ["{", ";"].contains(tokens[close + 1].text) {
                if functions[tokens[i - 1].text] != nil { declarations.insert(i - 1) }
                if tokens[close + 1].text == "{", close + 2 < tokens.count {
                    for parameter in split((i + 1)..<close, on: ",") where parameter.count >= 2 {
                        let name = tokens[parameter.upperBound - 1].text
                        bindings[name, default: []].append(Binding(index: close + 1, scope: tokens[close + 2].scope, expression: nil))
                    }
                }
            }
            // Only pure single-expression Swift helpers are evaluated, never executed.
            if token.text == "func", i + 2 < tokens.count, tokens[i + 2].text == "(", let close = pairs[i + 2] {
                declarations.insert(i + 1)
                var open = close + 1
                while open < tokens.count, !["{", ";", "}"].contains(tokens[open].text) { open += 1 }
                guard open < tokens.count, tokens[open].text == "{", let end = pairs[open] else { continue }
                let arguments = split((i + 3)..<close, on: ",")
                var names: [String] = [], supported = true
                for argument in arguments where !argument.isEmpty {
                    guard let colon = argument.first(where: { tokens[$0].text == ":" }), colon > argument.lowerBound else { supported = false; break }
                    let name = tokens[colon - 1].text
                    names.append(name)
                    bindings[name, default: []].append(Binding(index: open, scope: tokens[open + 1].scope, expression: nil))
                    if argument.contains(where: { ["=", "inout", "..."].contains(tokens[$0].text) }) { supported = false }
                }
                var start = open + 1, finish = end
                if start < finish, tokens[start].text == "return" { start += 1 }
                if start < finish, tokens[finish - 1].text == ";" { finish -= 1 }
                if supported, !token.conditional, start < finish {
                    helpers[tokens[i + 1].text, default: []].append(Function(name: tokens[i + 1].text,
                        scope: token.scope, parameters: names, expression: start..<finish))
                }
            }
        }
        // Avoid interpreting a user-defined lookup function as the Foundation/runtime API.
        let shadowedFunctions = Set(declarations.map { tokens[$0].text })
        func evaluate(_ original: Range<Int>, environment: [String: String] = [:], depth: Int = 0) -> String? {
            guard depth < 16, !original.isEmpty, original.count <= 512 else { return nil }
            var range = original
            while tokens[range.lowerBound].text == "(", pairs[range.lowerBound] == range.upperBound - 1 {
                range = (range.lowerBound + 1)..<(range.upperBound - 1)
                guard !range.isEmpty else { return nil }
            }
            let parts = split(range, on: "+")
            if parts.count > 1 {
                var result = ""
                for part in parts {
                    guard let value = evaluate(part, environment: environment, depth: depth + 1), result.utf16.count + value.utf16.count <= 512 else { return nil }
                    result += value
                }
                return result
            }
            let first = range.lowerBound, token = tokens[first]
            if range.count == 1 {
                if token.isString { return token.literal }
                if let value = environment[token.text] { return value }
                let candidates = (bindings[token.text] ?? []).filter { $0.index < first && visible($0.scope, at: token.scope) }
                guard let binding = candidates.max(by: { ($0.scope.count, $0.index) < ($1.scope.count, $1.index) }),
                      candidates.filter({ $0.scope.count == binding.scope.count }).count == 1,
                      let expression = binding.expression else { return nil }
                return evaluate(expression, environment: [:], depth: depth + 1)
            }
            if tokens[first].text == "[", pairs[first] == range.upperBound - 1,
               let append = ((first + 1)..<(range.upperBound - 1)).first(where: { tokens[$0].text == "stringByAppendingString" }),
               append + 1 < range.upperBound, tokens[append + 1].text == ":",
               let left = evaluate((first + 1)..<append, environment: environment, depth: depth + 1),
               let right = evaluate((append + 2)..<(range.upperBound - 1), environment: environment, depth: depth + 1) {
                return left + right
            }
            if first + 1 < range.upperBound, tokens[first + 1].text == "(", pairs[first + 1] == range.upperBound - 1 {
                let functions = (helpers[token.text] ?? []).filter { visible($0.scope, at: token.scope) }
                guard functions.count == 1, let function = functions.first else { return nil }
                var arguments = split((first + 2)..<(range.upperBound - 1), on: ",")
                if arguments.count == 1 && arguments[0].isEmpty { arguments = [] }
                guard arguments.count == function.parameters.count else { return nil }
                var values: [String: String] = [:]
                for (parameter, argument) in zip(function.parameters, arguments) {
                    var expression = argument
                    if expression.count >= 2, tokens[expression.lowerBound + 1].text == ":" { expression = (expression.lowerBound + 2)..<expression.upperBound }
                    guard let value = evaluate(expression, environment: environment, depth: depth + 1) else { return nil }
                    values[parameter] = value
                }
                return evaluate(function.expression, environment: values, depth: depth + 1)
            }
            return nil
        }
        var evidence: [ScanEvidence] = []
        let sourceLines = source.components(separatedBy: "\n")
        for i in tokens.indices {
            guard let kind = functions[tokens[i].text], !shadowedFunctions.contains(tokens[i].text),
                  !declarations.contains(i), i + 1 < tokens.count, tokens[i + 1].text == "(", let close = pairs[i + 1] else { continue }
            try operation?.checkpoint()
            if (bindings[tokens[i].text] ?? []).contains(where: { $0.index < i && visible($0.scope, at: tokens[i].scope) }) { continue }
            if i > 0, tokens[i - 1].text == ".", (i < 2 || tokens[i - 2].text != "Foundation") { continue }
            let arguments = split((i + 2)..<close, on: ",")
            let value = arguments.count == 1 ? evaluate(arguments[0]) : nil
            let pattern = kind == "object" ? #"^[A-Za-z_$][A-Za-z0-9_$.]*$"# : #"^(?:[A-Za-z_$][A-Za-z0-9_$]*:)+$|^[A-Za-z_$][A-Za-z0-9_$]*$"#
            let name = value.flatMap { $0.utf16.count <= 512 && $0.range(of: pattern, options: .regularExpression) != nil ? $0 : nil }
            let detail = name.map { L10n.format("mechanisms.lookup.found_detail", tokens[i].text,
                L10n.text(kind == "object" ? "mechanisms.lookup.object_name" : "mechanisms.lookup.method_name"), $0, localizing: [1]) }
                ?? L10n.format("mechanisms.lookup.not_found_detail", tokens[i].text)
            evidence.append(ScanEvidence(file: file, lines: [tokens[i].line], kind: "dynamic_lookup_candidate",
                detail: detail, symbol: tokens[i].text,
                dynamicLookup: DynamicLookupEvidence(column: tokens[i].column, nameKind: kind, name: name,
                    sourceLine: sourceLines[tokens[i].line - 1].replacingOccurrences(of: "\r", with: ""))))
        }
        return evidence
    }

    private static func tokenize(_ source: String, operation: ScanOperation?) throws -> [Token] {
        let input = Array(ScanText.filteredSource(source, preservingStrings: true).utf16)
        var i = 0, line = 1, column = 1, nextScope = 0, conditionalDepth = 0, scope: [Int] = [], tokens: [Token] = []
        func identifier(_ c: UInt16) -> Bool { (65...90).contains(c) || (97...122).contains(c) || (48...57).contains(c) || c == 95 || c == 36 }
        func advance(_ end: Int) {
            while i < end { if input[i] == 10 { line += 1; column = 1 } else { column += 1 }; i += 1 }
        }
        while i < input.count {
            if i % 1024 == 0 { try operation?.checkpoint() }
            if [9, 10, 13, 32].contains(input[i]) { advance(i + 1); continue }
            let start = i, tokenLine = line, tokenColumn = column
            var quote = i, hashes = 0
            if input[quote] == 64, quote + 1 < input.count, input[quote + 1] == 34 { quote += 1 }
            while quote < input.count && input[quote] == 35 { hashes += 1; quote += 1 }
            if quote < input.count, [34, 39].contains(input[quote]) {
                let character = input[quote]
                let width = quote + 2 < input.count && input[quote + 1] == character && input[quote + 2] == character ? 3 : 1
                let body = quote + width
                var end = body, close: Int? = nil
                while end < input.count {
                    if end % 4096 == 0 { try operation?.checkpoint() }
                    if hashes == 0, input[end] == 92 { end = min(input.count, end + 2); continue }
                    if end + width + hashes <= input.count,
                       (0..<width).allSatisfy({ input[end + $0] == character }),
                       (0..<hashes).allSatisfy({ input[end + width + $0] == 35 }) { close = end; break }
                    end += 1
                }
                var value: String? = nil
                if let close, character == 34, width == 1 {
                    let text = String(decoding: input[body..<close], as: UTF16.self)
                    if hashes > 0 {
                        if !text.contains("\\" + String(repeating: "#", count: hashes)) { value = text }
                    } else if !text.contains("\\(") {
                        let encoded = Data(("\"" + text + "\"").utf8)
                        value = try? JSONDecoder().decode(String.self, from: encoded)
                    }
                }
                tokens.append(Token(text: "<string>", literal: value, isString: true, line: tokenLine, column: tokenColumn, scope: scope, conditional: conditionalDepth > 0))
                advance(close.map { $0 + width + hashes } ?? input.count)
            } else if identifier(input[i]) {
                var end = i + 1
                while end < input.count && identifier(input[end]) { end += 1 }
                let text = String(decoding: input[start..<end], as: UTF16.self)
                if tokens.last?.text == "#", tokens.last?.line == tokenLine {
                    if ["if", "ifdef", "ifndef"].contains(text) { conditionalDepth += 1 }
                    if text == "endif" { conditionalDepth = max(0, conditionalDepth - 1) }
                }
                tokens.append(Token(text: text, line: tokenLine, column: tokenColumn, scope: scope, conditional: conditionalDepth > 0))
                advance(end)
            } else {
                let text = String(decoding: [input[i]], as: UTF16.self)
                if text == "}", !scope.isEmpty { scope.removeLast() }
                tokens.append(Token(text: text, line: tokenLine, column: tokenColumn, scope: scope, conditional: conditionalDepth > 0))
                if text == "{" { nextScope += 1; scope.append(nextScope) }
                advance(i + 1)
            }
        }
        return tokens
    }
}

/// Name evidence only: never a claim that the runtime target was resolved or invoked.
enum DynamicAPIIdentity: String, Codable, CaseIterable {
    case publicName = "public_name"
    case nonPublicName = "non_public_name"
    case needsVerification = "needs_verification"

    var groupTitleKey: String {
        switch self {
        case .publicName: return "mechanisms.identity.public_group"
        case .nonPublicName: return "mechanisms.identity.private_group"
        case .needsVerification: return "mechanisms.identity.pending_group"
        }
    }
}

/// Small, verified offline catalog. Absence and underscore prefixes prove nothing.
enum DynamicAPIIdentityRules {
    static let verifiedOn = "2026-11-15"
    static let privateProjectURL = "https://github.com/WebKit/WebKit/blob/main/Source/WebKit/WebKit.xcodeproj/project.pbxproj"
    static let privateClasses: Set<String> = ["_WKProcessPoolConfiguration", "_WKWebsiteDataStoreConfiguration"]

    static func declaredNames(_ source: String) -> Set<String> {
        let code = ScanText.filteredSource(source)
        let patterns = [#"\b(?:class|struct|actor|enum|protocol|typealias)\s+([A-Za-z_$][A-Za-z0-9_$]*)"#,
            #"@(?:interface|implementation)\s+([A-Za-z_$][A-Za-z0-9_$]*)"#,
            #"@objc\s*\(\s*([A-Za-z_$][A-Za-z0-9_$]*)\s*\)"#]
        return Set(patterns.flatMap { LifecycleSource.captures($0, code).compactMap(\.first) })
    }

    static func verify(_ evidence: ScanEvidence, declarations: Set<String>) -> ScanEvidence {
        guard var lookup = evidence.dynamicLookup else { return evidence }
        var result = evidence
        lookup.verification = .needsVerification
        lookup.basis = nil
        if let name = lookup.name {
            if lookup.nameKind != "object" {
                lookup.verificationReason = L10n.text("mechanisms.identity.method_unknown")
            } else if declarations.contains(name) {
                lookup.verificationReason = L10n.text("mechanisms.identity.local_collision")
            } else if let reference = publicClasses[name] {
                lookup.verification = .publicName
                lookup.verificationReason = L10n.text("mechanisms.identity.public_reason")
                lookup.basis = RuleBasis(source: "iPhoneOS 27.1 SDK · " + reference.header + " · @interface " + name,
                    url: "https://developer.apple.com/documentation/" + reference.framework.lowercased(),
                    verifiedOn: verifiedOn, effectiveTime: nil, datePrecision: nil)
            } else if privateClasses.contains(name) {
                lookup.verification = .nonPublicName
                lookup.verificationReason = L10n.text("mechanisms.identity.private_reason")
                lookup.basis = RuleBasis(source: "WebKit · " + name + ".h · ATTRIBUTES = (Private)",
                    url: privateProjectURL, verifiedOn: verifiedOn, effectiveTime: nil, datePrecision: nil)
            } else {
                lookup.verificationReason = L10n.text("mechanisms.identity.unknown_name")
            }
        } else {
            lookup.verificationReason = L10n.text("mechanisms.identity.no_name")
        }
        if lookup.verification != .needsVerification { lookup.sourceLine = nil }
        result.dynamicLookup = lookup
        return result
    }

    struct PublicClass {
        var framework: String
        var header: String
    }

    // Exact Objective-C class declarations verified in the SDK public headers.
    static let publicClasses: [String: PublicClass] = [
        "NSArray": PublicClass(framework: "Foundation", header: "System/Library/Frameworks/Foundation.framework/Headers/NSArray.h"),
        "NSAttributedString": PublicClass(framework: "Foundation", header: "System/Library/Frameworks/Foundation.framework/Headers/NSAttributedString.h"),
        "NSBundle": PublicClass(framework: "Foundation", header: "System/Library/Frameworks/Foundation.framework/Headers/NSBundle.h"),
        "NSData": PublicClass(framework: "Foundation", header: "System/Library/Frameworks/Foundation.framework/Headers/NSData.h"),
        "NSDate": PublicClass(framework: "Foundation", header: "System/Library/Frameworks/Foundation.framework/Headers/NSDate.h"),
        "NSDictionary": PublicClass(framework: "Foundation", header: "System/Library/Frameworks/Foundation.framework/Headers/NSDictionary.h"),
        "NSError": PublicClass(framework: "Foundation", header: "System/Library/Frameworks/Foundation.framework/Headers/NSError.h"),
        "NSException": PublicClass(framework: "Foundation", header: "System/Library/Frameworks/Foundation.framework/Headers/NSException.h"),
        "NSFileManager": PublicClass(framework: "Foundation", header: "System/Library/Frameworks/Foundation.framework/Headers/NSFileManager.h"),
        "NSMutableArray": PublicClass(framework: "Foundation", header: "System/Library/Frameworks/Foundation.framework/Headers/NSArray.h"),
        "NSMutableData": PublicClass(framework: "Foundation", header: "System/Library/Frameworks/Foundation.framework/Headers/NSData.h"),
        "NSMutableDictionary": PublicClass(framework: "Foundation", header: "System/Library/Frameworks/Foundation.framework/Headers/NSDictionary.h"),
        "NSMutableSet": PublicClass(framework: "Foundation", header: "System/Library/Frameworks/Foundation.framework/Headers/NSSet.h"),
        "NSMutableString": PublicClass(framework: "Foundation", header: "System/Library/Frameworks/Foundation.framework/Headers/NSString.h"),
        "NSNotificationCenter": PublicClass(framework: "Foundation", header: "System/Library/Frameworks/Foundation.framework/Headers/NSNotification.h"),
        "NSNumber": PublicClass(framework: "Foundation", header: "System/Library/Frameworks/Foundation.framework/Headers/NSValue.h"),
        "NSObject": PublicClass(framework: "ObjectiveC", header: "usr/include/objc/NSObject.h"),
        "NSOperation": PublicClass(framework: "Foundation", header: "System/Library/Frameworks/Foundation.framework/Headers/NSOperation.h"),
        "NSOperationQueue": PublicClass(framework: "Foundation", header: "System/Library/Frameworks/Foundation.framework/Headers/NSOperation.h"),
        "NSProcessInfo": PublicClass(framework: "Foundation", header: "System/Library/Frameworks/Foundation.framework/Headers/NSProcessInfo.h"),
        "NSRegularExpression": PublicClass(framework: "Foundation", header: "System/Library/Frameworks/Foundation.framework/Headers/NSRegularExpression.h"),
        "NSRunLoop": PublicClass(framework: "Foundation", header: "System/Library/Frameworks/Foundation.framework/Headers/NSRunLoop.h"),
        "NSSet": PublicClass(framework: "Foundation", header: "System/Library/Frameworks/Foundation.framework/Headers/NSSet.h"),
        "NSString": PublicClass(framework: "Foundation", header: "System/Library/Frameworks/Foundation.framework/Headers/NSString.h"),
        "NSThread": PublicClass(framework: "Foundation", header: "System/Library/Frameworks/Foundation.framework/Headers/NSThread.h"),
        "NSTimer": PublicClass(framework: "Foundation", header: "System/Library/Frameworks/Foundation.framework/Headers/NSTimer.h"),
        "NSURL": PublicClass(framework: "Foundation", header: "System/Library/Frameworks/Foundation.framework/Headers/NSURL.h"),
        "NSURLSession": PublicClass(framework: "Foundation", header: "System/Library/Frameworks/Foundation.framework/Headers/NSURLSession.h"),
        "NSUUID": PublicClass(framework: "Foundation", header: "System/Library/Frameworks/Foundation.framework/Headers/NSUUID.h"),
        "NSUserDefaults": PublicClass(framework: "Foundation", header: "System/Library/Frameworks/Foundation.framework/Headers/NSUserDefaults.h"),
        "UIAlertController": PublicClass(framework: "UIKit", header: "System/Library/Frameworks/UIKit.framework/Headers/UIAlertController.h"),
        "UIApplication": PublicClass(framework: "UIKit", header: "System/Library/Frameworks/UIKit.framework/Headers/UIApplication.h"),
        "UIButton": PublicClass(framework: "UIKit", header: "System/Library/Frameworks/UIKit.framework/Headers/UIButton.h"),
        "UICollectionView": PublicClass(framework: "UIKit", header: "System/Library/Frameworks/UIKit.framework/Headers/UICollectionView.h"),
        "UIColor": PublicClass(framework: "UIKit", header: "System/Library/Frameworks/UIKit.framework/Headers/UIColor.h"),
        "UIDevice": PublicClass(framework: "UIKit", header: "System/Library/Frameworks/UIKit.framework/Headers/UIDevice.h"),
        "UIFont": PublicClass(framework: "UIKit", header: "System/Library/Frameworks/UIKit.framework/Headers/UIFont.h"),
        "UIImage": PublicClass(framework: "UIKit", header: "System/Library/Frameworks/UIKit.framework/Headers/UIImage.h"),
        "UIImageView": PublicClass(framework: "UIKit", header: "System/Library/Frameworks/UIKit.framework/Headers/UIImageView.h"),
        "UILabel": PublicClass(framework: "UIKit", header: "System/Library/Frameworks/UIKit.framework/Headers/UILabel.h"),
        "UINavigationController": PublicClass(framework: "UIKit", header: "System/Library/Frameworks/UIKit.framework/Headers/UINavigationController.h"),
        "UIScene": PublicClass(framework: "UIKit", header: "System/Library/Frameworks/UIKit.framework/Headers/UIScene.h"),
        "UIScreen": PublicClass(framework: "UIKit", header: "System/Library/Frameworks/UIKit.framework/Headers/UIScreen.h"),
        "UIScrollView": PublicClass(framework: "UIKit", header: "System/Library/Frameworks/UIKit.framework/Headers/UIScrollView.h"),
        "UIStoryboard": PublicClass(framework: "UIKit", header: "System/Library/Frameworks/UIKit.framework/Headers/UIStoryboard.h"),
        "UITabBarController": PublicClass(framework: "UIKit", header: "System/Library/Frameworks/UIKit.framework/Headers/UITabBarController.h"),
        "UITableView": PublicClass(framework: "UIKit", header: "System/Library/Frameworks/UIKit.framework/Headers/UITableView.h"),
        "UITableViewCell": PublicClass(framework: "UIKit", header: "System/Library/Frameworks/UIKit.framework/Headers/UITableViewCell.h"),
        "UITextField": PublicClass(framework: "UIKit", header: "System/Library/Frameworks/UIKit.framework/Headers/UITextField.h"),
        "UITextView": PublicClass(framework: "UIKit", header: "System/Library/Frameworks/UIKit.framework/Headers/UITextView.h"),
        "UIView": PublicClass(framework: "UIKit", header: "System/Library/Frameworks/UIKit.framework/Headers/UIView.h"),
        "UIViewController": PublicClass(framework: "UIKit", header: "System/Library/Frameworks/UIKit.framework/Headers/UIViewController.h"),
        "UIWebView": PublicClass(framework: "UIKit", header: "System/Library/Frameworks/UIKit.framework/Headers/UIWebView.h"),
        "UIWindow": PublicClass(framework: "UIKit", header: "System/Library/Frameworks/UIKit.framework/Headers/UIWindow.h"),
        "UIWindowScene": PublicClass(framework: "UIKit", header: "System/Library/Frameworks/UIKit.framework/Headers/UIWindowScene.h"),
        "WKFrameInfo": PublicClass(framework: "WebKit", header: "System/Library/Frameworks/WebKit.framework/Headers/WKFrameInfo.h"),
        "WKNavigation": PublicClass(framework: "WebKit", header: "System/Library/Frameworks/WebKit.framework/Headers/WKNavigation.h"),
        "WKProcessPool": PublicClass(framework: "WebKit", header: "System/Library/Frameworks/WebKit.framework/Headers/WKProcessPool.h"),
        "WKScriptMessage": PublicClass(framework: "WebKit", header: "System/Library/Frameworks/WebKit.framework/Headers/WKScriptMessage.h"),
        "WKUserContentController": PublicClass(framework: "WebKit", header: "System/Library/Frameworks/WebKit.framework/Headers/WKUserContentController.h"),
        "WKUserScript": PublicClass(framework: "WebKit", header: "System/Library/Frameworks/WebKit.framework/Headers/WKUserScript.h"),
        "WKWebView": PublicClass(framework: "WebKit", header: "System/Library/Frameworks/WebKit.framework/Headers/WKWebView.h"),
        "WKWebViewConfiguration": PublicClass(framework: "WebKit", header: "System/Library/Frameworks/WebKit.framework/Headers/WKWebViewConfiguration.h"),
        "WKWebsiteDataStore": PublicClass(framework: "WebKit", header: "System/Library/Frameworks/WebKit.framework/Headers/WKWebsiteDataStore.h"),
    ]
}
