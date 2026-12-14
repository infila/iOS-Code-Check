import Foundation

/// A deliberately small metadata snapshot; never stores a whole Info.plist or source text.
struct SubmissionProduct: Codable, Hashable {
    var source: String
    var snapshotPath: String? = nil
    var bundleID: String?
    var platform: String?
    var sdkName: String?
    var xcodeVersion: String?
    var minimumOSVersion: String?
}

struct SubmissionBuildEvidence: Codable, Hashable {
    var settings: [String: String]
    var settingsSource: String
    /// The tool used for this invocation, separate from the product's DTXcode.
    var invokedXcodeVersion: String
    var product: SubmissionProduct? = nil
    var issues: [String] = []
}

struct SubmissionComparison: Codable, Hashable {
    var referenceDate: String
    var effectiveTime: String
    var datePrecision: String
    var requiredMinimumOS: String?
    var status: CheckStatus
    var summary: String
}

struct SubmissionAssessment: Codable, Hashable {
    var evaluatedOn: String
    var configurations: [SubmissionBuildEvidence]
    var products: [SubmissionProduct]
    var current: SubmissionComparison
    var next: SubmissionComparison
    var limitations: [String]
}

/// BUILD-02 owns deployment requirements; inputs are this target's settings and current build evidence.
enum SubmissionScanner {
    static let verifiedOn = "2026-11-15"
    static let upcomingURL = "https://developer.apple.com/news/upcoming-requirements/"
    static let futureURL = "https://developer.apple.com/app-store/submitting/"
    static let settingKeys: Set<String> = ["SDKROOT", "SDK_VERSION", "SDK_NAME", "PLATFORM_NAME", "SUPPORTED_PLATFORMS",
        "IPHONEOS_DEPLOYMENT_TARGET", "TVOS_DEPLOYMENT_TARGET", "WATCHOS_DEPLOYMENT_TARGET", "XROS_DEPLOYMENT_TARGET",
        "MACOSX_DEPLOYMENT_TARGET", "PRODUCT_BUNDLE_IDENTIFIER", "PRODUCT_NAME", "CONFIGURATION", "PROJECT_FILE_PATH",
        "IS_MACCATALYST", "EFFECTIVE_PLATFORM_NAME", "SDK_VARIANT"]

    static func day(_ date: Date) -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.calendar = Calendar(identifier: .gregorian)
        format.dateFormat = "yyyy-MM-dd"
        return format.string(from: date)
    }

    static func validDay(_ value: String) -> Bool {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.calendar = Calendar(identifier: .gregorian)
        format.dateFormat = "yyyy-MM-dd"
        format.isLenient = false
        return value.count == 10 && format.date(from: value).map { format.string(from: $0) == value } == true
    }

    /// DTXcode 2610 means 26.1.0, not Xcode 2610 or the locally installed Xcode.
    static func xcodeVersion(_ value: String?) -> String? {
        guard let value, value.count == 4, value.allSatisfy({ $0.isASCII && $0.isNumber }), let raw = Int(value), raw > 0 else { return nil }
        return "\(raw / 100).\((raw / 10) % 10).\(raw % 10)"
    }

    static func product(_ plist: [String: Any], source: String) -> SubmissionProduct {
        func string(_ key: String) -> String? { plist[key] as? String }
        return SubmissionProduct(source: source, bundleID: string("CFBundleIdentifier"),
            platform: string("DTPlatformName") ?? (plist["CFBundleSupportedPlatforms"] as? [String]).flatMap { $0.count == 1 ? $0[0].lowercased() : nil },
            sdkName: string("DTSDKName"), xcodeVersion: xcodeVersion(string("DTXcode")),
            minimumOSVersion: string("MinimumOSVersion") ?? string("LSMinimumSystemVersion"))
    }

    static func scan(_ context: ScanContext, build: [SubmissionBuildEvidence] = [],
                     evaluatedOn: String? = nil) -> [CheckResult] {
        let today = evaluatedOn ?? day(Date())
        let target = context.summary.selectedTarget
        let config = context.summary.selectedConfiguration
        let products = Array(Set(build.compactMap(\.product))).sorted { $0.source < $1.source }
        var inputIssues = build.flatMap(\.issues)
        if build.contains(where: { $0.product == nil }) { inputIssues.append(L10n.text("submission.product_missing")) }
        let configurations = Array(Set(build)).sorted { $0.settingsSource < $1.settingsSource }
        let platform = commonPlatform(products: products, build: build, declared: config)
        var check = context.pendingCheck(id: "BUILD-02", group: .submission,
            title: L10n.text("submission.title.deployment"),
            impact: L10n.text("submission.impact"), url: upcomingURL, missing: [], action: L10n.text("submission.action"))
        check.checkedScope = L10n.text("submission.scope")
        check.uncoveredScope = [L10n.text("submission.boundary")]
        check.evidence = (config?.declaredSettings ?? [:]).sorted { $0.key < $1.key }.map { key, value in
            ScanEvidence(file: target?.projectFile ?? context.request.root.path, kind: "declared_build_setting",
                detail: L10n.format("submission.declaration", key, value))
        }
        for entry in configurations {
            check.evidence += entry.settings.sorted { $0.key < $1.key }.map { key, value in
                ScanEvidence(file: entry.settingsSource, kind: "effective_build_setting",
                    detail: L10n.format("submission.resolved", key, value))
            }
            check.evidence.append(ScanEvidence(file: entry.settingsSource, kind: "build_tool_version",
                detail: L10n.format("submission.invoked_xcode", entry.invokedXcodeVersion)))
        }
        for value in products {
            check.evidence.append(ScanEvidence(file: value.snapshotPath ?? value.source, kind: "submission_product_metadata",
                detail: L10n.format("submission.product_versions", value.bundleID ?? L10n.text("common.unknown"),
                    value.platform ?? L10n.text("common.unknown"), value.xcodeVersion ?? L10n.text("common.unknown"),
                    value.sdkName ?? L10n.text("common.unknown"), value.minimumOSVersion ?? L10n.text("common.unknown"))))
        }
        let current = compare(date: today, platform: platform, products: products, build: build,
            complete: inputIssues.isEmpty, future: false)
        let next = compare(date: "2027-04", platform: platform, products: products, build: build,
            complete: inputIssues.isEmpty, future: true)
        var limitations = [L10n.text("submission.boundary")]
        if !build.isEmpty { limitations.append(L10n.text("submission.settings.boundary")) }
        check.submission = SubmissionAssessment(evaluatedOn: today,
            configurations: configurations, products: products, current: current, next: next, limitations: limitations)
        check.summary = L10n.join([L10n.format("submission.current", current.summary, localizing: [0]),
            L10n.format("submission.next", next.summary, localizing: [0])])
        check.status = current.status
        if check.status == .notFound && next.status == .riskFound { check.status = .clueFound }
        check.severity = current.status == .riskFound ? .blocker : (next.status == .riskFound ? .warning : .information)
        check.missingInputs = inputIssues
        if products.isEmpty && current.status != .notApplicable { check.missingInputs.append(L10n.text("submission.product_missing")) }
        if current.status == .needsVerification { check.missingInputs.append(current.summary) }
        if let target, knownNonDelivered(target.productType) {
            check.status = .notApplicable; check.severity = .information
            check.summary = L10n.text("static.target.no_submission"); check.missingInputs = []
            check.submission?.current.status = .notApplicable
            check.submission?.current.summary = check.summary
            check.submission?.next.status = .notApplicable
            check.submission?.next.summary = check.summary
        }
        check.basis = [
            RuleBasis(source: L10n.text("submission.rule.minimum"), url: upcomingURL,
                verifiedOn: verifiedOn, effectiveTime: "2026-09-09", datePrecision: "day"),
            RuleBasis(source: L10n.text("submission.rule.future_minimum"), url: futureURL,
                verifiedOn: verifiedOn, effectiveTime: "2027-04", datePrecision: "month")]
        return [check]
    }

    private static func knownNonDelivered(_ type: String) -> Bool {
        ["framework", "library.static", "library.dynamic", "tool", "bundle", "bundle.unit-test", "bundle.ui-testing", "xpc-service"]
            .contains { type == "com.apple.product-type." + $0 }
    }

    private static func normalizedPlatform(_ raw: String?) -> String? {
        guard let raw, !raw.contains("$") else { return nil }
        let name = URL(fileURLWithPath: raw).lastPathComponent.lowercased()
        if name.hasPrefix("iphoneos") || name.hasPrefix("iphonesimulator") { return "ios" }
        if name.hasPrefix("appletv") { return "tvos" }
        if name.hasPrefix("watch") { return "watchos" }
        if name.hasPrefix("xros") || name.hasPrefix("xrsimulator") { return "visionos" }
        if name.hasPrefix("macos") { return "macos" }
        return nil
    }

    private static func commonPlatform(products: [SubmissionProduct], build: [SubmissionBuildEvidence], declared: TargetConfiguration?) -> String? {
        var values: [String?] = []
        if !products.isEmpty { values = products.map { normalizedPlatform($0.platform) } }
        else if !build.isEmpty { values = build.map { normalizedPlatform($0.settings["PLATFORM_NAME"] ?? $0.settings["SDKROOT"]) } }
        else if let declared, declared.baseConfigurationReferences.isEmpty,
                !declared.declaredSettings.keys.contains(where: { $0.hasPrefix("SDKROOT[") || $0.hasPrefix("SUPPORTED_PLATFORMS[") }) {
            values = [normalizedPlatform(declared.declaredSettings["SDKROOT"])]
        }
        guard !values.isEmpty, values.allSatisfy({ $0 != nil }) else { return nil }
        let platforms = Set(values.compactMap { $0 })
        return platforms.count == 1 ? platforms.first : nil
    }

    private static func version(_ string: String?) -> [Int]? {
        guard let string else { return nil }
        let parts = string.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...4).contains(parts.count), parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy { $0.isASCII && $0.isNumber } }) else { return nil }
        let numbers = parts.compactMap { Int($0) }
        return numbers.count == parts.count ? numbers : nil
    }
    private static func atLeast(_ value: String?, _ required: Int) -> Bool? {
        version(value).map { $0[0] >= required }
    }
    private static func compare(date: String, platform: String?, products: [SubmissionProduct],
                                build: [SubmissionBuildEvidence], complete: Bool, future: Bool) -> SubmissionComparison {
        let futureRule = future || date >= "2027-04"
        let threshold = futureRule ? 15 : 13
        let effective = futureRule ? "2027-04" : "2026-09-09"
        var result = SubmissionComparison(referenceDate: date, effectiveTime: effective,
            datePrecision: futureRule ? "month" : "day", requiredMinimumOS: String(threshold),
            status: .needsVerification, summary: "")
        let requirement = L10n.format("submission.requirement.minimum", String(threshold))
        func finish(_ status: CheckStatus, _ key: String) -> SubmissionComparison {
            result.status = status; result.summary = L10n.format(key, requirement, localizing: [0]); return result
        }
        guard future || validDay(date) else { return finish(.needsVerification, "submission.invalid_date") }
        guard let platform else { return finish(.needsVerification, "submission.platform_missing") }
        guard platform == "ios" else {
            result.status = .notApplicable; result.summary = L10n.text("static.target.ios_deployment_only")
            return result
        }
        // April is a month-precision announcement, never an invented April 1 deadline.
        if !future && date.hasPrefix("2027-04") { return finish(.needsVerification, "submission.april_uncertain") }
        if !future && date < effective { return finish(.needsVerification, "submission.before_rules") }
        if products.isEmpty {
            let values = build.map { $0.settings["IPHONEOS_DEPLOYMENT_TARGET"] }
            if values.contains(where: { atLeast($0, threshold) == false }) {
                return finish(.riskFound, "submission.configuration_below")
            }
        }
        guard !products.isEmpty else { return finish(.needsVerification, "submission.unmeasured") }
        let states = products.map { product -> Bool? in
            // Simulator packages cannot be used as evidence of upload readiness.
            guard let rawPlatform = product.platform?.lowercased(),
                  ["iphoneos", "appletvos", "watchos", "xros"].contains(rawPlatform),
                  normalizedPlatform(rawPlatform) == platform else { return nil }
            return atLeast(product.minimumOSVersion, threshold)
        }
        if states.contains(where: { $0 == false }) { return finish(.riskFound, "submission.below") }
        guard complete, states.allSatisfy({ $0 == true }) else { return finish(.needsVerification, "submission.incomplete") }
        return finish(.notFound, "submission.meets")
    }
}
