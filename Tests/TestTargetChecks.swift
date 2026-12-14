import Foundation

enum TestTargetChecks {
    enum Failure: Error { case assertion(String) }
    static func run() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("healthscan-test-purpose-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        func expect(_ value: @autoclosure () throws -> Bool, _ message: String) throws {
            if try !value() { throw Failure.assertion(message) }
        }
        var context = try ProjectContextBuilder.build(ScanRequest(root: root))
        let source: [String: String] = [
            "App.swift": "class Launch: UIResponder, UIApplicationDelegate {}",
            "Cases.swift": "import XCTest\nfinal class Checks: XCTestCase { let old: UIWebView?; func testLookup() { _ = NSClassFromString(\"SecretTestClass\") } }",
            "Helpers.swift": "class Helper { let old: UIAlertView? }",
            "SwiftTests.swift": "import Testing\n@Test func example() { let old: UIActionSheet? = nil }",
            "ObjCChecks.h": "@interface Checks : XCTestCase\n@end",
            "Shared.swift": "let old: UIWebView? = nil\nlet cls = NSClassFromString(\"SharedView\")",
            "Comments.swift": "// import XCTest\nlet example = \"class Fake: XCTestCase {}\"",
            "TestResources.plist": "test-only resource fixture"
        ]
        context.files = source.keys.sorted(); context.contents = source.mapValues { Data($0.utf8) }
        func add(_ id: String, _ name: String, _ files: [String], kind: String = "application") {
            let type = "com.apple.product-type." + kind
            context.summary.targets.append(ScanTarget(id: id, projectFile: "App.xcodeproj/project.pbxproj", name: name,
                productType: type, configurations: [TargetConfiguration(name: "Release", declaredSettings: ["SDKROOT": "iphoneos"], baseConfigurationReferences: [])]))
            context.summary.membership.targets.append(ProjectTargetMembership(id: id, targetName: name,
                projectFile: "App.xcodeproj/project.pbxproj", productType: type, configuration: "Release",
                files: files.map { file in ProjectFileMembership(targetID: id, targetName: name, projectFile: "App.xcodeproj/project.pbxproj",
                    phaseID: id + "P", phaseKind: file.hasSuffix(".plist") ? "resources" : "sources",
                    buildFileID: id + file, referenceID: file, file: file, conditions: [], pathNote: "") },
                linkedTargetIDs: [], embeddedTargetIDs: [], buildDependencyTargetIDs: [], resourceInventoryComplete: true,
                conditions: [], issues: []))
        }
        add("APP", "Shipping", ["App.swift", "Shared.swift"])
        add("DECLARED", "Checks", ["Cases.swift", "Shared.swift", "TestResources.plist"], kind: "bundle.unit-test")
        add("SOURCE", "Diagnostics", ["Cases.swift", "TestResources.plist"])
        add("NAME", "SmokeTests", ["Helpers.swift"])
        add("SWIFT", "Validation", ["SwiftTests.swift"])
        add("OBJC", "ObjCChecks", ["ObjCChecks.h"])
        add("LATEST", "Latest", ["Comments.swift"])
        add("FLIGHT", "TestFlightDemo", ["Comments.swift"])
        let filter = try TestTargetFilter(context)
        let skipped: Set<String> = ["DECLARED", "SOURCE", "NAME", "SWIFT", "OBJC"]
        try expect(filter.targetIDs == skipped, "Recognize product type, test names, XCTest, Swift Testing and ObjC; ignore comments, strings, Latest and TestFlight names: \(filter.targetIDs.sorted())")
        try expect(filter.exclusiveFiles.contains("TestResources.plist") && !filter.exclusiveFiles.contains("Shared.swift"),
            "Only exclusively test-owned files are removed; production-shared sources remain")
        // The workflow reuses preparation for both inspection and post-build enrichment.
        var prepared = context
        prepared.staticPreparation = try StaticScanPreparation(prepared)
        let report = try Scanner.scan(prepared)
        let direct = try Scanner.scan(context)
        try expect(report.priorityChecks == direct.priorityChecks && report.findings == direct.findings,
            "Prepared and direct scans retain the same filtering and evidence")
        let staticChecks = report.priorityChecks.filter { $0.group != .buildDiagnostics }
        try expect(staticChecks.allSatisfy { check in
            check.targetResults.allSatisfy { !skipped.contains($0.targetID) }
                && check.checkedScope.contains("SmokeTests")
                && check.evidence.allSatisfy { !filter.exclusiveFiles.contains($0.file) }
        }, "All priority groups skip tests and retain an auditable explanation")
        let review = staticChecks.first { $0.id == "REVIEW-01" }!
        let lookups = report.dynamicMechanisms!.lookupRecords!
        try expect(lookups.count == 1 && lookups[0].file == "Shared.swift"
            && lookups[0].dynamicLookup?.name == "SharedView",
            "Independent lookup scanning retains shared production sources and excludes all test-only lookups")
        try expect(review.evidence.contains { $0.file == "Shared.swift" } && !review.summary.contains("UIAlertView")
            && !review.summary.contains("UIActionSheet") && !report.findings.contains { filter.exclusiveFiles.contains($0.file) },
            "Test-only review findings cannot leak through the repository summary or findings export")
        try expect(report.context.targets.count == 8,
            "Preserve the real project target inventory")
        var built = Scanner.buildInput(context)
        built.buildDiagnostics.compilerErrors = 2
        built.buildDiagnostics.targetCoverage = context.summary.targets.map { target in
            TargetBuildCoverage(id: target.id, projectFile: target.projectFile, target: target.name,
                configuration: "Release", status: .unavailable, reason: "fixture")
        }
        let merged = try Scanner.mergingBuild(built, into: report, context: prepared)
        try expect(merged.priorityChecks.filter { $0.group != .buildDiagnostics }.allSatisfy {
            $0.targetResults.allSatisfy { !skipped.contains($0.targetID) }
        } && merged.buildDiagnostics.targetCoverage.count == 8 && merged.buildDiagnostics.compilerErrors == 2,
            "Post-build enrichment still skips tests; compilation coverage and diagnostics remain complete")
        var onlyTests = context
        onlyTests.summary.targets.removeAll { !skipped.contains($0.id) }
        onlyTests.summary.membership.targets.removeAll { !skipped.contains($0.id) }
        let testsReport = try Scanner.scan(onlyTests)
        let testsMerged = try Scanner.mergingBuild(built, into: testsReport, context: onlyTests)
        for value in [testsReport, testsMerged] {
            try expect(value.priorityChecks.filter { $0.group != .buildDiagnostics }.allSatisfy {
                $0.status == .notApplicable && $0.targetResults.isEmpty && $0.evidence.isEmpty && $0.missingInputs.isEmpty
            } && value.findings.isEmpty,
                "An all-test project skips priority checks instead of reporting missing Scene or zero problems")
        }
        var selected = context
        selected.summary.inspectsAllTargets = false; selected.summary.selectedTargetID = "SOURCE"
        try expect(try Scanner.scan(selected).priorityChecks.filter { $0.group != .buildDiagnostics }.allSatisfy { $0.status == .notApplicable },
            "Explicitly selecting a heuristically identified test App also skips priority checks")
        let object = try JSONSerialization.jsonObject(with: merged.jsonData()) as! [String: Any]
        let exported = object["priority_checks"] as! [[String: Any]]
        try expect(exported.filter { $0["id"] as? String != "BUILD-03" }.allSatisfy { check in
            (check["target_results"] as? [[String: Any]] ?? []).allSatisfy { !skipped.contains($0["target_id"] as? String ?? "") }
        }, "JSON uses the same target exclusions as the interface")
        let operation = ScanOperation(); operation.cancel(); context.operation = operation
        do { _ = try TestTargetFilter(context); throw Failure.assertion("Expected cancellation") }
        catch is CancellationError { }
        print("PASS test targets: coarse purpose / all priority groups skipped / test-only source and resource filtering / shared files retained / post-build merge / all-test project / explicit selection / diagnostics retained / JSON / cancellation")
    }
}
