import Foundation

struct LocalizationChecks {
    enum Failure: Error { case assertion(String) }

    static func run() throws {
        let previousLanguage = UserDefaults.standard.string(forKey: L10n.languagePreferenceKey)
        defer {
            if let previousLanguage { UserDefaults.standard.set(previousLanguage, forKey: L10n.languagePreferenceKey) }
            else { UserDefaults.standard.removeObject(forKey: L10n.languagePreferenceKey) }
        }
        func expect(_ condition: @autoclosure () -> Bool, _ message: String) throws {
            if !condition() { throw Failure.assertion(message) }
        }

        // Read the bundled copy, not the source file, so missing build resources fail.
        let path = Bundle.main.path(forResource: "Localizable", ofType: "strings", inDirectory: "zh-Hans.lproj")!
        let data = try Data(contentsOf: URL(fileURLWithPath: path))
        let table = try PropertyListSerialization.propertyList(from: data, format: nil) as! [String: String]
        UserDefaults.standard.removeObject(forKey: L10n.languagePreferenceKey)
        try expect(L10n.language == .english && L10n.text("main.start_scan") == "Start Scan",
            "The default is English regardless of system language")
        let rawLabel = L10n.text("common.warning")
        let cachedInput = L10n.format("main.input", rawLabel)
        let cachedRequirement = L10n.format("submission.requirement.minimum", "13")
        let cachedAssessment = L10n.format("submission.unmeasured", cachedRequirement, localizing: [0])
        let cachedSummary = L10n.join([
            L10n.format("review.observation.deprecated_api", "2", "UIWebView", "12.0"),
            L10n.format("submission.current", cachedAssessment, localizing: [0])
        ])
        let originalSummary = cachedSummary
        UserDefaults.standard.set("unsupported-language", forKey: L10n.languagePreferenceKey)
        try expect(L10n.language == .english, "An invalid saved language falls back to English")
        let translatedButtons = ["Start Scan", "开始扫描", "開始掃描", "スキャン開始", "Iniciar análisis"]
        let placeholders = try NSRegularExpression(pattern: #"%[1-9][0-9]*\$@|%%"#)
        func tokens(_ text: String) -> [String] {
            placeholders.matches(in: text, range: NSRange(text.startIndex..., in: text))
                .map { String(text[Range($0.range, in: text)!]) }.sorted()
        }
        for (language, button) in zip(AppLanguage.allCases, translatedButtons) {
            let resource = Bundle.main.path(forResource: "Localizable", ofType: "strings", inDirectory: language.rawValue + ".lproj")!
            let values = try PropertyListSerialization.propertyList(from: Data(contentsOf: URL(fileURLWithPath: resource)), format: nil) as! [String: String]
            try expect(Set(values.keys) == Set(table.keys), "Every language must have exactly the source keys: " + language.rawValue)
            for (key, source) in table {
                try expect(!values[key]!.isEmpty && tokens(source) == tokens(values[key]!),
                    "Translation must preserve placeholders: \(language.rawValue) / \(key)")
            }
            L10n.language = language
            try expect(UserDefaults.standard.string(forKey: L10n.languagePreferenceKey) == language.rawValue
                && L10n.text("main.start_scan") == button, "Language selection is saved and changes lookup immediately")
            let rawInput = "目录/100% %@ %1$@ 🚀\n次の行"
            let expected = String(format: values["main.input"]!, locale: language.locale, arguments: [rawInput])
            try expect(L10n.format("main.input", rawInput) == expected, "Keep raw paths and diagnostics intact in every language")
            func formatted(_ key: String, _ arguments: String...) -> String {
                String(format: values[key]!, locale: language.locale, arguments: arguments)
            }
            let requirement = formatted("submission.requirement.minimum", "13")
            let assessment = formatted("submission.unmeasured", requirement)
            let summary = formatted("review.observation.deprecated_api", "2", "UIWebView", "12.0")
                + "\n" + formatted("submission.current", assessment)
            try expect(L10n.display(cachedSummary) == summary && cachedSummary == originalSummary,
                "Cached multiline and nested report prose changes language without changing the export snapshot")
            try expect(L10n.display(cachedInput) == formatted("main.input", rawLabel),
                "Literal input must remain unchanged even when it matches another localized label")
            let encoded = try JSONEncoder().encode(CheckStatus.riskFound)
            let wireStatus = try JSONDecoder().decode(String.self, from: encoded)
            try expect(wireStatus == "发现风险",
                "Changing display language must not change JSON status values")
        }
        L10n.language = .simplifiedChinese
        let sourceDirectory = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/HealthScanApp")
        let references = try NSRegularExpression(pattern: #"L10n\.(text|format|source)\("([a-z0-9_.]+)""#)
        let placeholder = try NSRegularExpression(pattern: #"%[1-9][0-9]*\$@"#)
        guard let sourceFiles = FileManager.default.enumerator(at: sourceDirectory, includingPropertiesForKeys: nil) else {
            throw Failure.assertion("Cannot enumerate source files for localization checks")
        }
        for case let file as URL in sourceFiles
            where file.pathExtension == "swift" {
            let source = try String(contentsOf: file, encoding: .utf8)
            for match in references.matches(in: source, range: NSRange(source.startIndex..., in: source)) {
                let method = String(source[Range(match.range(at: 1), in: source)!])
                let key = String(source[Range(match.range(at: 2), in: source)!])
                guard let value = table[key] else { throw Failure.assertion("Missing localization: \(key) in \(file.lastPathComponent)") }
                let hasArguments = placeholder.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)) != nil
                try expect(method != "text" || !hasArguments, "A formatted template must use L10n.format: \(key)")
                try expect(method != "format" || hasArguments, "A format call must reference a template: \(key)")
            }
        }

        try expect(L10n.text("common.unlocated_diagnostics") == "未定位到源码的错误与警告", "Chinese source/fallback must resolve in the executable bundle")
        try expect(L10n.format("main.check.evidence", "A", "B", "C") == "AB — C", "Keep all ordered interpolation arguments")
        let rawInput = "目录/文件 %1$@ %@ 100%\n下一行"
        try expect(L10n.format("main.input", rawInput) == "检查对象：" + rawInput, "Never interpret a path or diagnostic argument as a format string")

        let encoder = JSONEncoder(), decoder = JSONDecoder()
        let statuses = ["发现风险", "发现线索", "未发现", "待验证", "不适用"]
        let displayStatuses = ["发现问题", "需要人工确认", "本次未查出问题", "暂时无法判断", "此项不适用"]
        for (index, status) in CheckStatus.allCases.enumerated() {
            let expected = statuses[index]
            let encoded = try encoder.encode(status)
            let stored = try decoder.decode(String.self, from: encoded)
            let decoded = try decoder.decode(CheckStatus.self, from: encoded)
            try expect(stored == expected && decoded == status && status.title == displayStatuses[index], "Plain-language status display keeps legacy JSON values")
        }
        try expect(CheckStatus.clueFound.explanation.contains("实际用途")
            && CheckStatus.needsVerification.explanation.contains("缺少")
            && CheckStatus.notFound.explanation.contains("检查范围"),
            "Status explanations distinguish found content, missing inputs, and bounded no-issue results")
        try expect(L10n.text("overview.unit.candidate_locations") == "处需要检查的位置"
            && L10n.text("overview.candidate_scope").contains("是否有问题")
            && !L10n.format("static.all_targets.summary", "5", "1", "2", "1", "1").contains("线索"),
            "Counts and summaries use plain words without turning matches into verified issues")
        for (severity, expected) in zip(CheckSeverity.allCases, ["信息", "警告", "阻碍"]) {
            let encoded = try encoder.encode(severity)
            let stored = try decoder.decode(String.self, from: encoded)
            let decoded = try decoder.decode(CheckSeverity.self, from: encoded)
            try expect(stored == expected && decoded == severity && severity.title == expected, "Severity display and schema v7 encoding must preserve Chinese")
        }
        print("PASS localization: five bundled languages / English default / saved selection / key and placeholder parity / cached nested report rendering / literal input / stable JSON enums")
    }
}
