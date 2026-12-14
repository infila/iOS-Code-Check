import Foundation

enum AllTargetStaticChecksTests {
    enum Failure: Error { case assertion(String) }
    static func run() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("healthscan-all-static-" + UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        func expect(_ value: @autoclosure () -> Bool, _ message: String) throws {
            if !value() { throw Failure.assertion(message) }
        }
        func write(_ path: String, _ data: Data) throws {
            let url = root.appendingPathComponent(path)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url)
        }
        func text(_ path: String, _ text: String) throws { try write(path, Data(text.utf8)) }
        try text("Shared.swift", "let defaults = UserDefaults.standard; let view: UIWebView?\n// UIApplicationDelegate UISceneDelegate\n")
        try text("Library.swift", "let defaults = UserDefaults.standard\n")
        try text("Orphan.swift", "let defaults = UserDefaults.standard\n")
        try text("Mac.swift", "// WindowGroup\n")
        try text("Tests.swift", "import XCTest\n")
        let valid: [String: Any] = ["Fixture": "Resource"]
        try write("A/Resource.plist", PropertyListSerialization.data(fromPropertyList: valid, format: .xml, options: 0))
        try text("B/Resource.plist", "invalid plist fixture")
        var objects: [String: [String: Any]] = [
            "P": ["isa": "PBXProject", "mainGroup": "ROOT", "targets": ["A", "B", "MAC", "TEST", "LIB", "CLIP", "EXT", "MISSING", "UNKNOWN", "CONDITIONAL", "XCCONFIG"]],
            "ROOT": ["isa": "PBXGroup", "children": ["Shared", "Library", "Mac", "Tests", "AManifest", "BManifest"]]
        ]
        for (id, path) in [("Shared", "Shared.swift"), ("Library", "Library.swift"), ("Mac", "Mac.swift"), ("Tests", "Tests.swift"),
                           ("AManifest", "A/Resource.plist"), ("BManifest", "B/Resource.plist")] {
            objects[id] = ["isa": "PBXFileReference", "path": path]
        }
        let definitions = [
            ("A", "application", "iphoneos", "Shared", "AManifest"),
            ("B", "application", "iphoneos", "Shared", "BManifest"),
            ("MAC", "application", "macosx", "Mac", ""),
            ("TEST", "bundle.unit-test", "iphoneos", "Tests", ""),
            ("LIB", "framework", "iphoneos", "Library", ""),
            ("CLIP", "application.on-demand-install-capable", "iphoneos", "Shared", ""),
            ("EXT", "app-extension", "iphoneos", "Shared", ""),
            ("MISSING", "application", "iphoneos", "Shared", ""),
            ("UNKNOWN", "application", "$(SDK_CHOICE)", "Shared", ""),
            ("CONDITIONAL", "application", "macosx", "Shared", ""),
            ("XCCONFIG", "application", "macosx", "Shared", "")
        ]
        for (id, kind, sdk, source, manifest) in definitions {
            let config = id == "MISSING" ? "Debug" : "Release"
            objects[id] = ["isa": "PBXNativeTarget", "name": id, "productType": "com.apple.product-type." + kind,
                "buildConfigurationList": "C" + id, "buildPhases": ["S" + id, "R" + id]]
            objects["C" + id] = ["isa": "XCConfigurationList", "buildConfigurations": ["V" + id]]
            objects["V" + id] = ["isa": "XCBuildConfiguration", "name": config,
                "buildSettings": ["SDKROOT": sdk, "IPHONEOS_DEPLOYMENT_TARGET": id == "A" ? "13.0" : "12.0"]]
            objects["S" + id] = ["isa": "PBXSourcesBuildPhase", "files": ["BS" + id]]
            objects["BS" + id] = ["isa": "PBXBuildFile", "fileRef": source]
            objects["R" + id] = ["isa": "PBXResourcesBuildPhase", "files": manifest.isEmpty ? [] : ["BR" + id]]
            if !manifest.isEmpty { objects["BR" + id] = ["isa": "PBXBuildFile", "fileRef": manifest] }
        }
        objects["VXCCONFIG"]?["baseConfigurationReference"] = "OverrideConfig"
        objects["OverrideConfig"] = ["isa": "PBXFileReference", "path": "Overrides.xcconfig"]
        objects["VCONDITIONAL"]?["buildSettings"] = ["SDKROOT": "macosx", "SDKROOT[sdk=iphoneos*]": "iphoneos"]
        let project = root.appendingPathComponent("All.xcodeproj")
        try write("All.xcodeproj/project.pbxproj", PropertyListSerialization.data(fromPropertyList: ["rootObject": "P", "objects": objects], format: .xml, options: 0))
        let context = try ProjectContextBuilder.build(ScanRequest(root: project))
        // The entire scan must use the shared read snapshot even if disk contents change.
        try text("Shared.swift", "// changed after preparing the shared context\n")
        let report = try Scanner.scan(context)
        func check(_ id: String) -> CheckResult { report.priorityChecks.first { $0.id == id }! }
        func result(_ rule: String, _ target: String) -> CheckResult {
            check(rule).targetResults.first { $0.targetName == target }!.result
        }
        try expect(report.context.inspectsAllTargets && report.context.selectedTargetID == nil && report.context.targets.count == 11,
                   "Default scan covers every target without selecting an application")
        try expect(report.priorityChecks.count == 4 && report.priorityChecks.filter { $0.group != .buildDiagnostics }.allSatisfy {
            $0.targetResults.count == 10 && Set($0.targetResults.map(\.id)).count == 10
        }, "All retained static rules skip test targets; four P0 groups remain")
        try expect(Set(report.priorityChecks.filter { $0.group == .review }.map(\.id)) == ["REVIEW-01"]
            && report.priorityChecks.allSatisfy { check in
                check.targetResults.allSatisfy { $0.result.id == check.id }
            }, "All-target reports contain only the retained review rules and matching target results")
        try expect(result("REVIEW-01", "A").status == .clueFound && check("REVIEW-01").targetResults.allSatisfy { $0.targetName != "TEST" },
                   "Review evidence is scoped to explicit members and still uses the original source snapshot")
        try expect(check("REVIEW-01").summary.contains("UIWebView")
            && check("REVIEW-01").summary.contains("有 1 处调用了 UIWebView，该 API 已经在 iOS 12.0 弃用。")
            && !check("REVIEW-01").summary.contains("构建目标：")
            && !check("REVIEW-01").summary.contains("发现问题 0")
            && check("BUILD-02").summary.contains("缺少实际产物版本"),
            "Project summary uses concrete deduplicated observations, never target-status totals as issue counts")
        try expect(result("REVIEW-01", "A").summary.contains("有 1 处调用了 UIWebView，该 API 已经在 iOS 12.0 弃用。")
            && result("REVIEW-01", "B").summary == result("REVIEW-01", "A").summary,
            "Per-target results share verified deprecation wording without multiplying shared locations")
        try expect(!report.riskSummary.contains { $0.id.hasPrefix("PRIVACY-") }
                   && report.riskSummary.first { $0.id == "REVIEW-01" }?.count == 1,
                   "Summary counts unique source locations instead of summing per-target occurrences")
        try expect(result("BUILD-02", "A").evidence.contains { $0.detail.contains("13.0") }
                   && !result("BUILD-02", "A").evidence.contains { $0.detail.contains("12.0") },
                   "Each target uses its own requested configuration and settings")
        for rule in ["BUILD-02", "SCENE-01"] {
            try expect(result(rule, "MISSING").status == .needsVerification && result(rule, "MISSING").evidence.isEmpty,
                       "Missing configuration cannot pass, switch configurations, or claim a platform-specific exemption")
        }
        try expect(result("SCENE-01", "A").status == .riskFound && result("SCENE-01", "MAC").status == .notApplicable
                   && result("SCENE-01", "EXT").status == .notApplicable && result("SCENE-01", "UNKNOWN").status != .notApplicable,
                   "Missing Scene in known iOS members is reported; macOS/extensions stay inapplicable and unknown platforms stay unresolved")
        try expect(result("BUILD-02", "MAC").status == .notApplicable
                   && result("BUILD-02", "CLIP").status == .needsVerification && result("BUILD-02", "EXT").status == .needsVerification,
                   "App Clips and extensions retain submission checks; test bundles and other platforms explain inapplicability")
        for target in ["UNKNOWN", "CONDITIONAL", "XCCONFIG"] {
            try expect(result("SCENE-01", target).status != .notApplicable && result("BUILD-02", target).status == .needsVerification
                       && result("BUILD-02", target).missingInputs.contains(L10n.text("static.target.platform_unresolved")),
                       "Variables, conditional platform settings and xcconfig cannot justify platform exemptions")
        }
        let json = try JSONSerialization.jsonObject(with: report.jsonData()) as! [String: Any]
        let checks = json["priority_checks"] as! [[String: Any]]
        let sceneJSON = checks.first { $0["id"] as? String == "SCENE-01" }!
        let targets = sceneJSON["target_results"] as! [[String: Any]]
        try expect(json["schema_version"] as? Int == 28 && targets.count == 10
                   && targets.allSatisfy { $0["target_id"] != nil && $0["project_file"] != nil && $0["configuration"] != nil && $0["result"] != nil },
                   "JSON preserves the same target identity, applicability, status and full evidence as the UI")
        let encodedChecks = try JSONEncoder().encode(report.priorityChecks)
        let decoded = try JSONDecoder().decode([CheckResult].self, from: encodedChecks)
        try expect(decoded == report.priorityChecks, "Nested target results preserve their Codable model")
        let cancelled = ScanOperation(); cancelled.cancel()
        var stopped = context; stopped.operation = cancelled
        do { _ = try Scanner.scan(stopped); throw Failure.assertion("Cancelled target iteration must stop") }
        catch is CancellationError { }
        print("PASS all-target static: apps / App Clip / extension / tests / library / missing config and unknown platform / resource isolation / shared snapshot and dedup / per-target JSON / cancellation")
    }
}
