import Foundation

/// Standalone regression checks; run via Tools/check-scanner.sh (no extra App target).
@main
struct ScannerArchitectureChecks {
    @MainActor
    static func main() async throws {
        if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--fingerprint-value" {
            let fingerprint = try DeliveryFingerprint.capture(ScanRequest(root: URL(fileURLWithPath: CommandLine.arguments[2])))
            print(fingerprint.value ?? "incomplete")
            return
        }
        let previousLanguage = UserDefaults.standard.string(forKey: L10n.languagePreferenceKey)
        defer {
            if let previousLanguage { UserDefaults.standard.set(previousLanguage, forKey: L10n.languagePreferenceKey) }
            else { UserDefaults.standard.removeObject(forKey: L10n.languagePreferenceKey) }
        }
        if CommandLine.arguments.contains("--state-language-only") {
            L10n.language = .english
            try StateValueChecks.run(translated: true)
            return
        }
        try LocalizationChecks.run()
        if CommandLine.arguments.contains("--localization-only") { return }
        L10n.language = .simplifiedChinese
        try StateValueChecks.run()
        try ScanIndexChecks.run()
        try await DeliveryFingerprintChecks.run()
        try await DeliveryFingerprintRegressionChecks.run()
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("healthscan-checks-" + UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        func write(_ path: String, _ text: String) throws {
            let url = root.appendingPathComponent(path)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
            precondition(condition(), message)
        }
        func check(_ report: ScanReport, _ id: String) -> CheckResult {
            guard let result = report.priorityChecks.first(where: { $0.id == id }) else {
                preconditionFailure("Missing check: " + id)
            }
            return result
        }

        let empty = try Scanner.scanProject(at: root)
        expect(Set(empty.priorityChecks.map(\.group)) == Set(CheckGroup.allCases), "All four P0 groups must survive missing inputs")
        expect(empty.priorityChecks.count == 4, "Every required rule must be represented")
        expect(empty.priorityChecks.allSatisfy { $0.isPriority && $0.status == .needsVerification }, "An empty folder cannot pass")
        expect(empty.context.selectedTargetID == nil, "No guessed product")
        let json = try JSONSerialization.jsonObject(with: empty.jsonData()) as! [String: Any]
        let diagnostics = json["build_diagnostics"] as! [String: Any]
        for key in ["compiler_errors", "compiler_warnings", "total_errors", "total_warnings"] {
            expect(diagnostics[key] is NSNull, "Unmeasured diagnostic count must be explicit null: " + key)
        }
        let exported = json["priority_checks"] as! [[String: Any]]
        expect(exported.count == empty.priorityChecks.count, "UI and JSON must share results")
        expect(exported.allSatisfy { $0["is_priority"] as? Bool == true }, "Priority markers must survive export")
        print("PASS empty inputs / four groups / all rules / null counts / export markers")

        try write("Product.xcodeproj/project.pbxproj", """
        // !$*UTF8*$!
        {
            archiveVersion = 1; objectVersion = 56;
            objects = {
                PROJECT = { isa = PBXProject; targets = (APP, SAMPLE); buildConfigurationList = PROJECT_CONFIGS; };
                PROJECT_CONFIGS = { isa = XCConfigurationList; buildConfigurations = (PROJECT_RELEASE); };
                PROJECT_RELEASE = { isa = XCBuildConfiguration; name = Release;
                    buildSettings = { SDKROOT = iphoneos; IPHONEOS_DEPLOYMENT_TARGET = 13.0; }; };
                APP = { isa = PBXNativeTarget; name = Product; productType = "com.apple.product-type.application";
                    buildConfigurationList = APP_CONFIGS; };
                SAMPLE = { isa = PBXNativeTarget; name = Example; productType = "com.apple.product-type.application";
                    buildConfigurationList = SAMPLE_CONFIGS; };
                APP_CONFIGS = { isa = XCConfigurationList; buildConfigurations = (APP_RELEASE, APP_DEBUG); };
                APP_RELEASE = { isa = XCBuildConfiguration; name = Release; baseConfigurationReference = BASE;
                    buildSettings = { IPHONEOS_DEPLOYMENT_TARGET = 15.0; }; };
                APP_DEBUG = { isa = XCBuildConfiguration; name = Debug;
                    buildSettings = { IPHONEOS_DEPLOYMENT_TARGET = 12.0; }; };
                SAMPLE_CONFIGS = { isa = XCConfigurationList; buildConfigurations = (SAMPLE_RELEASE); };
                SAMPLE_RELEASE = { isa = XCBuildConfiguration; name = Release;
                    buildSettings = { IPHONEOS_DEPLOYMENT_TARGET = 14.0; }; };
                BASE = { isa = PBXFileReference; path = Release.xcconfig; };
            };
            rootObject = PROJECT;
        }
        """)
        try write("Release.xcconfig", "IPHONEOS_DEPLOYMENT_TARGET = $(DEPLOYMENT_VERSION)\n")
        let multi = try Scanner.scanProject(at: root)
        expect(multi.context.targets.count == 2, "Must parse native target identities")
        expect(multi.context.selectedTargetID == nil, "Multiple products are all inspected without guessing a primary product")
        let product = multi.context.targets.first { $0.name == "Product" }!
        let release = try Scanner.scan(ScanRequest(root: root, targetID: product.id))
        expect(release.context.selectedConfiguration?.declaredSettings["IPHONEOS_DEPLOYMENT_TARGET"] == "15.0", "Release settings cannot use Debug or Example")
        expect(release.context.selectedConfiguration?.declaredSettings["SDKROOT"] == "iphoneos", "Preserve literal project declaration")
        expect(release.context.selectedConfiguration?.baseConfigurationReferences == ["Release.xcconfig"], "Retain unresolved base config evidence")
        expect(release.buildDiagnostics.configuration == nil && release.buildDiagnostics.target == nil, "Requested target/config cannot stand in for actual build metadata")
        expect(!release.priorityChecks.contains { $0.id == "BUILD-01" } && !release.riskSummary.contains { $0.id == "BUILD-01" }, "Environment versions are not an independent code check or risk")
        expect(check(release, "BUILD-02").evidence.allSatisfy { !$0.detail.contains("14.0") && !$0.detail.contains("12.0") }, "Product evidence cannot mix configurations")
        let debug = try Scanner.scan(ScanRequest(root: root, targetID: product.id, configuration: "Debug"))
        expect(debug.context.selectedConfiguration?.declaredSettings["IPHONEOS_DEPLOYMENT_TARGET"] == "12.0", "Explicit configuration selection")
        let missingConfig = try Scanner.scan(ScanRequest(root: root, targetID: product.id, configuration: "Distribution"))
        expect(missingConfig.context.selectedConfiguration == nil, "Unknown configuration cannot fall back silently")
        expect(check(missingConfig, "BUILD-02").evidence.isEmpty, "No substituted config evidence")
        let stale = try Scanner.scan(ScanRequest(root: root, targetID: "stale-target"))
        expect(stale.context.selectedTargetID == nil, "Stale selection cannot switch products")
        print("PASS native project parsing / explicit product / separate configs / unresolved xcconfig / stale selection")

        try write("Sources/Main.swift", "let view: UIWebView? = nil\n// WindowGroup is also a comment\n")
        try write("Pods/Vendor/SDK.swift", "let view: UIWebView? = nil\n")
        try write("Carthage/Other.swift", "let view: UIWebView? = nil\n")
        try write("SourcePackages/Vendor.swift", "let view: UIWebView? = nil\n")
        try write("Podfile.lock", """
        PODS:
          - 工具/Core (1.2.3):
            - Shared (~> 2.0)
        DEPENDENCIES:
          - 工具/Core
        """)
        try write("build/Generated.swift", "// excluded cache\n")
        try write("PrivacyInfo.xcprivacy", "invalid retired manifest fixture")
        try write("Example/Info.plist", """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0"><dict><key>UIApplicationSceneManifest</key><dict/></dict></plist>
        """)
        try fm.createSymbolicLink(atPath: root.appendingPathComponent("Linked.swift").path,
                                  withDestinationPath: root.appendingPathComponent("Sources/Main.swift").path)
        let populatedContext = try ProjectContextBuilder.build(ScanRequest(root: root, targetID: product.id))
        expect(!populatedContext.files.contains { $0.hasSuffix(".xcprivacy") }
            && populatedContext.contents["PrivacyInfo.xcprivacy"] == nil,
            "Retired privacy manifests are counted as ordinary files without reading or checking their contents")
        let populated = try Scanner.scan(populatedContext)
        expect(check(populated, "REVIEW-01").evidence.contains { $0.file.hasPrefix("Pods/") }, "Compliance candidates must include Pods sources")
        expect(check(populated, "REVIEW-01").evidence.contains { $0.file.hasPrefix("Carthage/") }, "Compliance candidates must include Carthage sources")
        expect(check(populated, "REVIEW-01").status == .clueFound, "API references are candidates, never confirmed violations")
        expect(!populated.priorityChecks.filter { $0.id != "SCENE-01" }.contains { $0.status == .riskFound || $0.status == .notFound }, "Source API candidates cannot pass or assert violations")
        expect(check(populated, "SCENE-01").status == .riskFound, "No Scene found is missing; comments and another product plist cannot establish lifecycle")
        expect(populated.context.gaps.contains { $0.path == "build" }, "Skipped coverage must be reported")
        expect(populated.context.gaps.contains { $0.path == "Linked.swift" }, "Symlink coverage must be reported")
        let populatedObject = try JSONSerialization.jsonObject(with: populated.jsonData()) as! [String: Any]
        expect(populatedObject["privacy"] == nil && Set(populated.priorityChecks.map(\.id)) == ["REVIEW-01", "BUILD-02", "SCENE-01", "BUILD-03"],
            "Removed privacy checks and report fields have no placeholders; all four retained checks remain")
        expect(["counts", "tests"].allSatisfy { populatedObject[$0] == nil } && populatedObject["dependencies"] is [String: Any],
            "Dependency presence is a report; removed code/test supplementary counts stay absent")
        expect(populated.directoryOverview.directories.first { $0.path == "." }?.swiftLines == 5,
            "Directory overview still includes readable dependency sources and excludes build caches")
        let populatedJSON = String(decoding: try populated.jsonData(), as: UTF8.self)
        expect(!populatedJSON.contains("UIWebView is a comment"), "Export must not contain source text")
        let buildRule = check(populated, "BUILD-02")
        expect(buildRule.basis.contains { $0.effectiveTime == "2027-04" && $0.datePrecision == "month" }, "Future date cannot invent a day")
        print("PASS dependency coverage / comment candidates / scene evidence / gaps / source privacy / month precision")

        // Preserve every matching line for each file/keyword, including positions beyond 20.
        let manyLines = (1...47).map { line in
            line == 23 ? "// no matching keyword" : "let a: UIWebView?; let b: UIWebView?; let c: UIAlertView?"
        }.joined(separator: "\n")
        try write("Sources/ManyMatches.swift", manyLines)
        let full = try Scanner.scan(ScanRequest(root: root, targetID: product.id))
        let expectedLines = Array(1...47).filter { $0 != 23 }
        let matches = full.findings.filter { $0.file == "Sources/ManyMatches.swift" }
        expect(matches.count == 2 && matches.allSatisfy { $0.lines == expectedLines }, "All file/keyword line numbers must remain complete and count a repeated keyword once per line")
        expect(check(full, "REVIEW-01").evidence.filter { $0.file == "Sources/ManyMatches.swift" }.allSatisfy { $0.lines == expectedLines }, "Priority evidence cannot truncate matching lines")
        let fullData = try full.jsonData()
        let fullJSON = try JSONSerialization.jsonObject(with: fullData) as! [String: Any]
        let exportedMatches = (fullJSON["findings"] as! [[String: Any]]).filter { $0["file"] as? String == "Sources/ManyMatches.swift" }
        expect(exportedMatches.count == 2 && exportedMatches.allSatisfy { $0["lines"] as? [Int] == expectedLines }, "JSON must retain the same complete line lists")
        expect(!String(decoding: fullData, as: UTF8.self).contains("UIWebView UIWebView UIAlertView"), "Complete positions must not export source text")
        print("PASS complete literal matches / per-keyword line counting / repeated symbols / priority and JSON parity")

        // A non-existent root and a malformed project must still produce a report, never a green verdict.
        do {
            _ = try Scanner.scanProject(at: root.appendingPathComponent("not-present"))
            preconditionFailure("Missing root must fail without replacing the previous report")
        } catch ScanInputError.invalidDirectory { }
        try write("Bad.xcodeproj/project.pbxproj", "not an Xcode project")
        let bad = try Scanner.scanProject(at: root)
        expect(bad.context.gaps.contains { $0.path == "Bad.xcodeproj/project.pbxproj" }, "Project parse failures cannot disappear")
        print("PASS missing directory / malformed project isolation")
        try ReviewChecks.run()
        try LifecycleChecks.run()
        try TestTargetChecks.run()
        try DependencyChecks.run()
        try DynamicMechanismChecks.run()
        try PageInventoryChecks.run()
        try await SubmissionChecks.run()
        try BuildDiagnosticsChecks.run()
        try BuildSettingsFailureChecks.run()
        try ProjectMembershipChecks.run()
        try ReportOverviewChecks.run()
        try await ScanWorkflowChecks.run()
        try await ProjectSelectionChecks.run()
        try await ReportCacheChecks.run()
        try await ScanEnvironmentChecks.run()
        try await XcodeBuildChecks.run()
        try await AllTargetBuildChecks.run()
        try AllTargetStaticChecksTests.run()
        print("All scanner, diagnostics, and main workflow checks passed.")
    }
}
