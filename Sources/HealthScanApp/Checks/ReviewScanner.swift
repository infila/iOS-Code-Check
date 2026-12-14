import Foundation

struct ReviewScan {
    var checks: [CheckResult]
    var findings: [Finding]
}

/// Bounded static review evidence, never a verdict about App Review or runtime behavior.
enum ReviewScanner {
    struct DisplayRecord {
        var evidence: ScanEvidence
    }

    /// Merge repository and target results by source site without attributing
    /// individual evidence records to targets.
    static func displayRecords(for check: CheckResult) -> [DisplayRecord] {
        var records: [ScanEvidence: DisplayRecord] = [:]
        func append(_ source: ScanEvidence) {
            let lines: [Int?] = source.lines.isEmpty ? [nil] : source.lines.map { Optional($0) }
            for line in lines {
                var key = source
                key.lines = line.map { [$0] } ?? []
                key.detail = ""
                var record = records[key] ?? DisplayRecord(evidence: source)
                record.evidence.lines = key.lines
                if line != nil, source.kind == "review_legacy_api_candidate", let symbol = source.symbol {
                    record.evidence.detail = APIDeprecationRules.entries[symbol]?.observation(count: 1, symbol: symbol)
                        ?? L10n.format("review.observation.legacy_api", "1", symbol)
                }
                records[key] = record
            }
        }
        for evidence in check.evidence { append(evidence) }
        for target in check.targetResults {
            for evidence in target.result.evidence { append(evidence) }
        }
        return records.values.sorted {
            ($0.evidence.file, $0.evidence.lines.first ?? 0, $0.evidence.dynamicLookup?.column ?? 0, $0.evidence.symbol ?? "", $0.evidence.kind)
                < ($1.evidence.file, $1.evidence.lines.first ?? 0, $1.evidence.dynamicLookup?.column ?? 0, $1.evidence.symbol ?? "", $1.evidence.kind)
        }
    }

    private struct SourcePattern {
        var rule: String
        var kind: String
        var expression: NSRegularExpression
        init(_ number: Int, _ kind: String, _ pattern: String) {
            rule = String(format: "REVIEW-%02d", number)
            self.kind = kind
            // Constant, regression-tested expressions; an invalid rule is a development error.
            expression = try! NSRegularExpression(pattern: pattern)
        }
    }

    private static let patterns: [SourcePattern] = [
        SourcePattern(1, "legacy_api", APIDeprecationRules.sourcePattern)
    ]

    /// Collected once per file, then reused by repository and target-scoped reports.
    static func sourceEvidence(_ source: String, file: String, operation: ScanOperation?) throws -> [String: [ScanEvidence]] {
        try operation?.checkpoint()
        let code = ScanText.filteredSource(source)
        let newlines = source.utf16.enumerated().compactMap { $0.element == 10 ? $0.offset : nil }
        func lineNumber(_ offset: Int) -> Int {
            var low = 0, high = newlines.count
            while low < high {
                let middle = (low + high) / 2
                if newlines[middle] < offset { low = middle + 1 } else { high = middle }
            }
            return low + 1
        }
        var result: [String: [ScanEvidence]] = [:]
        for pattern in patterns {
            try operation?.checkpoint()
            let ns = code as NSString
            var groups: [String: Set<Int>] = [:]
            var order: [String] = []
            for match in pattern.expression.matches(in: code, range: NSRange(location: 0, length: ns.length)) {
                try operation?.checkpoint()
                // Matching a function declaration is not evidence of invoking the system API.
                let start = max(0, match.range.location - 80)
                let prefix = ns.substring(with: NSRange(location: start, length: match.range.location - start))
                if prefix.range(of: #"\bfunc\s+$"#, options: .regularExpression) != nil { continue }
                let matched = ns.substring(with: match.range)
                let symbol = matched.range(of: #"[A-Za-z_][A-Za-z0-9_]*"#, options: .regularExpression).map { String(matched[$0]) } ?? ""
                if groups[symbol] == nil { order.append(symbol) }
                groups[symbol, default: []].insert(lineNumber(match.range.location))
            }
            for symbol in order {
                let signalKey = "review.signal." + pattern.kind
                let detail: String
                if pattern.kind == "legacy_api", let deprecation = APIDeprecationRules.entries[symbol] {
                    detail = deprecation.observation(count: groups[symbol]!.count, symbol: symbol)
                } else {
                    detail = symbol.isEmpty ? L10n.text(signalKey) : L10n.format("review.named_signal", symbol, L10n.text(signalKey), localizing: [1])
                }
                result[pattern.rule, default: []].append(ScanEvidence(file: file, lines: groups[symbol]!.sorted(),
                    kind: "review_" + pattern.kind + "_candidate",
                    detail: detail,
                    symbol: symbol.isEmpty ? nil : symbol))
            }
        }
        return result
    }

    static func scan(_ context: ScanContext, evidence: StaticEvidenceIndex) throws -> ReviewScan {
        let definitions = [(1, "public_api")]
        let checks = try definitions.map { number, title -> CheckResult in
            try context.operation?.checkpoint()
            let number = String(format: "%02d", number)
            let id = "REVIEW-" + number
            let titleKey = "review.title." + title
            let ruleKey = "review.rule." + number
            let basisKey = "review.basis." + number
            var check = context.pendingCheck(id: id, group: .review,
                title: L10n.text(titleKey), impact: L10n.text(ruleKey + ".impact"),
                url: "https://developer.apple.com/app-store/review/guidelines/",
                missing: [L10n.text(ruleKey + ".missing")],
                action: L10n.text(ruleKey + ".action"))
            check.checkedScope = L10n.format("review.checked_scope", String(context.files.filter {
                ScanText.supportedSourceExtensions.contains(($0 as NSString).pathExtension)
                    && context.contents[$0].flatMap { String(data: $0, encoding: .utf8) } != nil
            }.count))
            if id == "REVIEW-01" {
                check.checkedScope += "\n" + L10n.format("review.deprecation_scope", String(APIDeprecationRules.entries.count))
            }
            check.uncoveredScope += [L10n.text("review.limitations")]
            check.evidence = try evidence.reviewEvidence(for: id, in: context)
            check.status = check.evidence.isEmpty ? .needsVerification : .clueFound
            check.summary = summary(for: check)
            check.basis = [RuleBasis(source: L10n.text(basisKey),
                url: "https://developer.apple.com/app-store/review/guidelines/",
                verifiedOn: "2026-11-14", effectiveTime: nil, datePrecision: nil)]
            for symbol in Set(check.evidence.filter { $0.kind == "review_legacy_api_candidate" }.compactMap(\.symbol)).sorted() {
                guard let deprecation = APIDeprecationRules.entries[symbol] else { continue }
                let source = L10n.format("review.basis.deprecation", symbol, deprecation.version)
                    + (deprecation.sdkHeader.map { " · " + $0 } ?? "")
                check.basis.append(RuleBasis(source: source,
                    url: deprecation.url, verifiedOn: deprecation.verifiedOn,
                    effectiveTime: "iOS " + deprecation.version, datePrecision: "os_version"))
            }
            return check
        }
        return ReviewScan(checks: checks, findings: checks.flatMap { check in
            check.evidence.map { item in
                Finding(type: item.kind, symbol: check.id, severity: "INFO", file: item.file,
                    lines: item.lines, note: item.detail)
            }
        })
    }

    /// Counts are per concrete signal, never a count of proven App Review violations.
    static func summary(for check: CheckResult) -> String {
        guard check.group == .review else { return check.summary }
        let kinds = patterns.filter { $0.rule == check.id }.map(\.kind)
        var statements: [String] = []
        for kind in kinds {
            let evidenceKind = "review_" + kind + "_candidate"
            let evidence = check.evidence.filter { $0.kind == evidenceKind }
            guard !evidence.isEmpty else { continue }
            func count(_ items: [ScanEvidence]) -> Int {
                Set(items.flatMap { item in
                    item.lines.isEmpty ? [item.file] : item.lines.map { item.file + ":\($0)" }
                }).count
            }
            if kind == "legacy_api" {
                let symbols = Set(evidence.compactMap(\.symbol)).sorted()
                for symbol in symbols {
                    let locations = count(evidence.filter { $0.symbol == symbol })
                    if let deprecation = APIDeprecationRules.entries[symbol] {
                        statements.append(deprecation.observation(count: locations, symbol: symbol))
                    } else {
                        statements.append(L10n.format("review.observation.legacy_api", String(locations), symbol))
                    }
                }
                let unnamed = evidence.filter { $0.symbol == nil }
                if !unnamed.isEmpty {
                    statements.append(L10n.format("review.observation.legacy_api_unnamed", String(count(unnamed))))
                }
            }
        }
        if statements.isEmpty { statements.append(L10n.text("review.no_records")) }
        return L10n.join(statements)
    }
}
