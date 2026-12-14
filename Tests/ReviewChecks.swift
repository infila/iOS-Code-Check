import Foundation

enum ReviewChecks {
    enum Failure: Error { case assertion(String) }
    static func run() throws {
        try DynamicLookupChecks.run()
        try DynamicLookupIdentityChecks.run()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("healthscan-review-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        func expect(_ condition: @autoclosure () -> Bool, _ message: String) throws {
            if !condition() { throw Failure.assertion(message) }
        }
        func write(_ file: String, _ text: String) throws {
            try Data(text.utf8).write(to: root.appendingPathComponent(file))
        }
        try write("App.swift", ###"""
        // 🚀 dlopen("x") UIWebView fatalError() inet_addr("1.2.3.4")
        let view: UIWebView? = nil
        dlopen("library", 0)
        try manager.removeItem(at: cache)
        let address = "https://192.0.2.1:8080/api"
        let browser = WKWebView()
        let config = RemoteConfig.remoteConfig()
        if isAppReview { showSpecialScreen() }
        Text("Coming soon")
        fatalError("unreachable")
        let docs = "dlopen() UIWebView RemoteConfig fatalError()"
        """###)
        try write("Ignored.swift", ###"""
        // UIWebView dlopen("payload") RemoteConfig fatalError()
        /* nested /* UIWebView */ Text("TODO") */
        let docs = #"UIWebView dlopen() fatalError()"#
        let code = """
        UIWebView RemoteConfig fatalError()
        """
        func dlopen() {}
        func fatalError() {}
        let notAnAPI = MyUIWebViewAdapter()
        // "http://192.0.2.2" "/System/Library" Text("开发中")
        """###)
        try write("Native.cpp", "auto handle = dlopen(name, 0); glDrawArrays(mode, first, count);\nstruct sockaddr_in addr;\n")
        let report = try Scanner.scanProject(at: root)
        let checks = report.priorityChecks.filter { $0.group == .review }
        try expect(checks.count == 1 && checks.allSatisfy { $0.isPriority && $0.status == .clueFound && $0.severity == .information },
                   "The retained API screening preserves evidence without asserting violations")
        try expect(checks.allSatisfy { !$0.missingInputs.isEmpty && !$0.uncoveredScope.isEmpty
            && $0.basis.first?.verifiedOn == "2026-11-14" && !$0.suggestedAction.hasPrefix("review.") },
                   "Every rule retains specific actions, evidence limits, official source and verified date")
        try expect(checks.flatMap(\.evidence).allSatisfy { $0.file != "Ignored.swift" && !($0.file == "App.swift" && $0.lines.contains(1)) },
                   "Comments, strings, same-name Swift declarations and identifier substrings do not create code signals")
        func check(_ id: String) -> CheckResult { checks.first { $0.id == id }! }
        try expect(check("REVIEW-01").evidence.first?.lines == [2], "Unicode comments preserve original source line numbers")
        try expect(check("REVIEW-01").evidence.contains { $0.file == "Native.cpp" && $0.symbol == "glDrawArrays" }, "C/C++ dependencies still participate in API screening")
        try expect(check("REVIEW-01").summary.contains("有 1 处调用了 UIWebView，该 API 已经在 iOS 12.0 弃用。")
            && check("REVIEW-01").evidence.first?.symbol == "UIWebView",
            "Retained summaries name the actual suspected issue and deduplicate source positions")
        var grouped = check("REVIEW-01")
        grouped.evidence = [
            ScanEvidence(file: "Shared.swift", lines: Array(1...29), kind: "review_legacy_api_candidate", detail: "", symbol: "UIWebView"),
            ScanEvidence(file: "Shared.swift", lines: [1, 2], kind: "review_legacy_api_candidate", detail: "duplicate target", symbol: "UIWebView"),
            ScanEvidence(file: "Other.swift", lines: [4], kind: "review_legacy_api_candidate", detail: "", symbol: "UIAlertView"),
            ScanEvidence(file: "Other.swift", lines: [5], kind: "review_dynamic_lookup_candidate", detail: "", symbol: "NSClassFromString")
        ]
        let concrete = ReviewScanner.summary(for: grouped)
        try expect(concrete.contains("有 29 处调用了 UIWebView，该 API 已经在 iOS 12.0 弃用。")
            && concrete.contains("有 1 处调用了 UIAlertView，该 API 已经在 iOS 9.0 弃用。")
            && !concrete.contains("动态接口查找")
            && !concrete.contains("非公开接口"),
            "29-position regression: shared locations count once, distinct API names and dynamic lookup remain separate")
        var merged = grouped
        let shared = ScanEvidence(file: "Shared.swift", lines: [1, 2, 3], kind: "review_legacy_api_candidate", detail: "grouped", symbol: "UIWebView")
        let lookup = ScanEvidence(file: "Lookup.swift", lines: [5], kind: "review_legacy_api_candidate", detail: "shared", symbol: "UIWebView")
        let orphan = ScanEvidence(file: "Orphan.swift", lines: [9], kind: "review_legacy_api_candidate", detail: "orphan", symbol: "UIAlertView")
        merged.evidence = [shared, lookup, orphan]
        var left = grouped, right = grouped
        var leftShared = shared, rightShared = shared
        leftShared.lines = [1, 2]; rightShared.lines = [2, 3]
        left.evidence = [leftShared, lookup]; right.evidence = [rightShared, lookup]
        var targetOnly = orphan
        targetOnly.file = "TargetOnly.swift"
        right.evidence.append(targetOnly)
        merged.targetResults = [
            TargetCheckResult(targetID: "A", targetName: "App", projectFile: "A.xcodeproj/project.pbxproj", productType: "application", configuration: "Release", declaredPlatform: "iphoneos", result: left),
            TargetCheckResult(targetID: "B", targetName: "App", projectFile: "B.xcodeproj/project.pbxproj", productType: "application", configuration: "Release", declaredPlatform: "iphoneos", result: right)
        ]
        let original = merged
        let records = ReviewScanner.displayRecords(for: merged)
        let sharedRecords = records.filter { $0.evidence.file == "Shared.swift" }
        try expect(records.count == 6 && sharedRecords.map(\.evidence.lines) == [[1], [2], [3]],
            "Shared records are deduplicated by source location without per-record target attribution")
        try expect(sharedRecords.allSatisfy { $0.evidence.detail.contains("有 1 处调用了 UIWebView") },
            "Single-location descriptions retain correct counts")
        try expect(records.filter { $0.evidence.file == "Lookup.swift" }.count == 1
            && records.first { $0.evidence.file == "Orphan.swift" } != nil
            && records.first { $0.evidence.file == "TargetOnly.swift" } != nil
            && merged == original,
            "Shared lookups display once, unassigned and target-only evidence survive, and per-target check results are unchanged")
        let versionedSource = """
        if false { let sheet: UIActionSheet? = nil }
        let alert: UIAlertView? = nil
        let search: UISearchDisplayController? = nil
        ABAddressBookCreate(); ABAddressBookCreate()
        let adapter = ABAddressBookApplicationAdapter()
        let delegate: UIWebViewDelegate? = nil
        // UIActionSheet UIAlertView UISearchDisplayController
        let docs = "UIActionSheet UIAlertView UISearchDisplayController"
        """
        try write("Versioned.swift", versionedSource)
        let versionedReport = try Scanner.scanProject(at: root)
        let versioned = versionedReport.priorityChecks.first { $0.id == "REVIEW-01" }!
        for (symbol, version) in [("UIActionSheet", "8.3"), ("UIAlertView", "9.0"),
                                  ("UISearchDisplayController", "8.0"), ("ABAddressBookCreate", "9.0")] {
            let expected = "有 1 处调用了 \(symbol)，该 API 已经在 iOS \(version) 弃用。"
            try expect(versioned.summary.contains(expected)
                && versioned.evidence.contains { $0.symbol == symbol && $0.detail == expected }
                && versioned.basis.contains { $0.source.contains(symbol) && $0.effectiveTime == "iOS " + version
                    && $0.verifiedOn == "2026-11-15" && $0.url?.hasPrefix("https://developer.apple.com/") == true },
                "Verified versions appear in summary, per-file evidence and official basis without a reachability gate: " + symbol)
        }
        try expect(versioned.summary.contains("ABAddressBookApplicationAdapter；弃用版本尚未核实")
            && versioned.summary.contains("UIWebViewDelegate；弃用版本尚未核实")
            && !versioned.summary.contains("是否实际使用"),
            "Unknown prefixed names and protocols do not inherit a class deprecation; runtime use is not requested")
        let upcoming = APIDeprecationRules.Deprecation(version: "99.0", upcoming: true,
            url: "https://developer.apple.com/documentation/", verifiedOn: "2026-11-15")
        try expect(upcoming.observation(count: 3, symbol: "FixtureAPI")
            == "有 3 处调用了 FixtureAPI，该 API 即将在 iOS 99.0 弃用。",
            "An explicitly announced future deprecation uses upcoming wording without inventing a live catalog entry")
        let catalogNames = APIDeprecationRules.entries.keys.sorted()
        let catalogSource = catalogNames.map {
            "let api = \($0).self; let other = Prefix\($0)Suffix.self // \($0)"
        }.joined(separator: "\n")
        let catalogEvidence = try ReviewScanner.sourceEvidence(catalogSource, file: "Catalog.swift", operation: nil)["REVIEW-01"] ?? []
        try expect(catalogEvidence.count == catalogNames.count,
            "Every catalog entry participates in scanning automatically; identifier substrings and comments add no matches")
        for (index, symbol) in catalogNames.enumerated() {
            let rule = APIDeprecationRules.entries[symbol]!
            try expect(catalogEvidence.contains { $0.symbol == symbol && $0.lines == [index + 1]
                && $0.detail == rule.observation(count: 1, symbol: symbol) }
                && !rule.verifiedOn.isEmpty && !rule.url.isEmpty && !rule.version.isEmpty,
                "Each extensible rule retains its source location, versioned prose and verification metadata: " + symbol)
        }
        let expandedExamples = [
            ("UILocalNotification", "10.0"), ("UIUserNotificationSettings", "10.0"),
            ("UIPopoverController", "9.0"), ("UITableViewRowAction", "13.0"),
            ("ALAssetsLibrary", "9.0"), ("ABPersonCreate", "9.0"), ("ABPeoplePickerNavigationController", "9.0"),
            ("SKPaymentQueue", "18.0"), ("SKProductsRequest", "18.0"),
            ("MKOverlayView", "13.0"), ("MKPinAnnotationView", "16.0"),
            ("MPMoviePlayerController", "9.0"), ("AVCaptureStillImageOutput", "10.0"),
            ("AudioSessionInitialize", "7.0"), ("UTTypeCreatePreferredIdentifierForTag", "15.0"),
            ("SecTrustEvaluate", "13.0"), ("SCNetworkReachabilityGetFlags", "17.4"),
            ("GLKViewController", "12.0"), ("glDrawArrays", "12.0"),
            ("CMStepCounter", "8.0"), ("CLGeocoder", "26.0"), ("NSBundleResourceRequest", "27.0")
        ]
        for (symbol, version) in expandedExamples {
            let rule = APIDeprecationRules.entries[symbol]
            try expect(rule?.version == version && rule?.sdkHeader?.contains(".framework/Headers/") == true,
                "Expanded cross-framework examples use the iOS version and exact SDK header: " + symbol)
        }
        try expect(APIDeprecationRules.entries.values.allSatisfy {
            $0.version.range(of: #"^[0-9]{1,2}\.[0-9]+(?:\.[0-9]+)?$"#, options: .regularExpression) != nil
        } && APIDeprecationRules.entries["NSURLConnection"] == nil
            && APIDeprecationRules.entries["NSLinguisticTagger"] == nil
            && APIDeprecationRules.entries["CLPlacemark"] == nil
            && APIDeprecationRules.entries["UIWebViewDelegate"] == nil,
            "Unspecified-version sentinels and member-only deprecations cannot become fabricated class deprecation versions")
        let objcSource = """
        ALAssetsLibrary *library = [ALAssetsLibrary new];
        [[SKPaymentQueue defaultQueue] addPayment:payment];
        SecTrustEvaluate(trust, &result); glDrawArrays(mode, 0, count);
        // SKPaymentQueue glDrawArrays ALAssetsLibrary
        NSString *docs = @"SKPaymentQueue glDrawArrays ALAssetsLibrary";
        let sameName = PrefixSKPaymentQueueSuffix.self
        """
        let objcEvidence = try ReviewScanner.sourceEvidence(objcSource, file: "Expanded.mm", operation: nil)["REVIEW-01"] ?? []
        try expect(objcEvidence.count == 4 && objcEvidence.allSatisfy { $0.lines.count == 1 && ($0.lines.first ?? 0) <= 3 }
            && objcEvidence.first { $0.symbol == "ALAssetsLibrary" }?.lines == [1],
            "Expanded Objective-C/C++ classes and C calls preserve positions and same-line dedup without comment, string or substring matches")
        let versionedJSON = try JSONSerialization.jsonObject(with: versionedReport.jsonData()) as! [String: Any]
        let versionedChecks = versionedJSON["priority_checks"] as! [[String: Any]]
        let versionedSummary = versionedJSON["risk_summary"] as! [[String: Any]]
        try expect(versionedChecks.first { $0["id"] as? String == "REVIEW-01" }?["summary"] as? String == versioned.summary
            && versionedSummary.first { $0["id"] as? String == "REVIEW-01" }?["note"] as? String == versioned.summary,
            "Exported priority check and risk overview preserve the same API counts and versions")
        let legacyEvidence = Data(#"{"file":"A.swift","lines":[1],"kind":"review_legacy_api_candidate","detail":"legacy"}"#.utf8)
        let decodedEvidence = try JSONDecoder().decode(ScanEvidence.self, from: legacyEvidence)
        try expect(decodedEvidence.symbol == nil, "Older evidence records decode without an API-name field")
        let additional = try ReviewScanner.sourceEvidence(
            #"let cls = NSClassFromString(name); evaluateJavaScript(script); let path = "/System/Library/fixture"; let engine = JSContext()"#, file: "Extra.swift", operation: nil)
        for id in ["REVIEW-01"] {
            var extra = checks.first { $0.id == id }!
            extra.evidence = additional[id] ?? []
            try expect(!ReviewScanner.summary(for: extra).contains("review.observation."), "All supported signal templates resolve")
        }
        let data = try report.jsonData()
        let json = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        let exported = (json["priority_checks"] as! [[String: Any]]).filter { ($0["id"] as? String)?.hasPrefix("REVIEW-") == true }
        try expect(exported.count == 1 && exported.allSatisfy { $0["is_priority"] as? Bool == true && $0["evidence"] != nil },
                   "JSON retains the single API review check and its evidence")
        let text = String(decoding: data, as: UTF8.self)
        try expect(!text.contains("192.0.2.1") && !text.contains("showSpecialScreen") && !text.contains("let browser"),
                   "Export includes locations and rule descriptions without source lines, literal addresses or paths")

        let removedSource = #"""
        dlopen(name, 0)
        dlsym(handle, "symbol")
        NSCreateObjectFileImageFromFile(path, &image)
        NSLinkModule(image, name, 0)
        let context = JSContext()
        JSEvaluateScript(context, script, nil, nil, 0, nil)
        webView.evaluateJavaScript(script)
        context.evaluateScript(script)
        [webView evaluateJavaScript:script completionHandler:nil];
        let paths = ["/System/Library/fixture", "/Library/fixture", "/private/var/mobile/fixture", "/var/root/fixture"]
        try manager.removeItem(at: cache)
        kill(pid, 9)
        let family = AF_INET
        let address = "https://192.0.2.1/api"
        let browser = WKWebView()
        let engine: CEFApp? = nil
        let config = RemoteConfig.remoteConfig()
        if isAppReview { showSpecialScreen() }
        Text("Coming soon")
        fatalError("unreachable")
        """#
        let removedEvidence = try ReviewScanner.sourceEvidence(removedSource, file: "Removed.swift", operation: nil)
        try expect(removedEvidence.isEmpty,
            "Removed capabilities collect no dynamic-loading, script, external-path or previously removed signals")
        try write("Removed.swift", removedSource)
        let rescanned = try Scanner.scanProject(at: root)
        let retainedIDs: Set<String> = ["REVIEW-01"]
        let removedIDs: Set<String> = ["REVIEW-02", "REVIEW-03", "REVIEW-04", "REVIEW-05", "REVIEW-06", "REVIEW-07", "BUILD-01"]
        let output = try JSONSerialization.jsonObject(with: rescanned.jsonData()) as! [String: Any]
        let outputChecks = output["priority_checks"] as! [[String: Any]]
        let outputSummary = output["risk_summary"] as! [[String: Any]]
        try expect(Set(rescanned.priorityChecks.filter { $0.group == .review }.map(\.id)) == retainedIDs
            && outputChecks.allSatisfy { !removedIDs.contains($0["id"] as? String ?? "") }
            && outputSummary.allSatisfy { !removedIDs.contains($0["id"] as? String ?? "") }
            && rescanned.findings.allSatisfy { retainedIDs.contains($0.symbol) && $0.file != "Removed.swift" },
            "Removed checks are absent from the report, risk summary and evidence export rather than left as pending rows")
        try expect(output["schema_version"] as? Int == 28 && output["version"] as? String == "0.28.0",
            "The reduced report contract is versioned explicitly")
        var context = try ProjectContextBuilder.build(ScanRequest(root: root))
        // No static match must not become full compliance or zero confirmed issues.
        context.files = ["Ignored.swift"]
        let emptyIndex = try StaticEvidenceIndex(context)
        let noSignals = try ReviewScanner.scan(context, evidence: emptyIndex)
        try expect(noSignals.checks.allSatisfy { $0.evidence.isEmpty && $0.status == .needsVerification },
                   "Absence of supported candidates is still pending complete review")
        let operation = ScanOperation(); operation.cancel()
        context.operation = operation
        do { _ = try ReviewScanner.scan(context, evidence: emptyIndex); throw Failure.assertion("Cancellation must stop review") }
        catch is CancellationError { }
        print("PASS review: API-only review / verified deprecation versions / upcoming wording / unknown-name fallback / overview export / lexical exclusions / C++ / removed dynamic-loading-script-path scan absent / JSON v16 / no-match / cancellation")
    }
}
