import Foundation

enum SubmissionChecks {
    enum Failure: Error { case assertion(String) }
    @MainActor
    static func run() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("healthscan-submission-" + UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        func expect(_ condition: @autoclosure () -> Bool, _ message: String) throws {
            if !condition() { throw Failure.assertion(message) }
        }
        let target = ScanTarget(id: "P#APP", projectFile: "P.xcodeproj/project.pbxproj", name: "App",
            productType: "com.apple.product-type.application", configurations: [TargetConfiguration(name: "Release",
                declaredSettings: ["SDKROOT": "iphoneos", "IPHONEOS_DEPLOYMENT_TARGET": "$(MIN_OS)", "PRODUCT_BUNDLE_IDENTIFIER": "example.app"],
                baseConfigurationReferences: ["Release.xcconfig"])])
        var context = try ProjectContextBuilder.build(ScanRequest(root: root))
        context.summary.targets = [target]; context.summary.selectedTargetID = target.id
        context.summary.inspectsAllTargets = false
        let product = SubmissionProduct(source: "App.app/Info.plist", bundleID: "example.app", platform: "iphoneos",
            sdkName: "iphoneos26.0", xcodeVersion: "26.0.0", minimumOSVersion: "13.0")
        var entry = SubmissionBuildEvidence(settings: ["PLATFORM_NAME": "iphoneos", "IPHONEOS_DEPLOYMENT_TARGET": "13.0",
            "PRODUCT_BUNDLE_IDENTIFIER": "example.app"], settingsSource: "resolved.json", invokedXcodeVersion: "Xcode 27.1", product: product)
        func result(_ id: String, _ entries: [SubmissionBuildEvidence], date: String = "2026-11-15") -> CheckResult {
            SubmissionScanner.scan(context, build: entries, evaluatedOn: date).first { $0.id == id }!
        }
        try expect(SubmissionScanner.xcodeVersion("1530") == "15.3.0" && SubmissionScanner.xcodeVersion("2701") == "27.0.1"
            && SubmissionScanner.xcodeVersion("Xcode 27") == nil && SubmissionScanner.xcodeVersion(nil) == nil, "DTXcode is decoded without borrowing the installed tool")
        for minimum in ["12.0", "13.0", "14.0", "15.0"] {
            entry.product?.minimumOSVersion = minimum
            let assessment = result("BUILD-02", [entry]).submission!
            try expect(assessment.current.status == (minimum == "12.0" ? .riskFound : .notFound), "Current minimum OS boundary")
            try expect(assessment.next.status == (minimum == "15.0" ? .notFound : .riskFound), "Future minimum OS boundary")
        }
        entry.product = product
        entry.product?.sdkName = nil; entry.product?.xcodeVersion = nil
        try expect(result("BUILD-02", [entry]).submission?.current.status == .notFound,
            "Minimum OS assessment does not depend on Xcode or SDK metadata")
        entry.product?.minimumOSVersion = "$(MIN_OS)"
        try expect(result("BUILD-02", [entry]).status == .needsVerification, "Unresolved product values cannot pass")
        entry.product?.minimumOSVersion = "15.0"
        entry.product?.platform = "iphonesimulator"; entry.product?.sdkName = "iphonesimulator27.1"
        try expect(result("BUILD-02", [entry]).status == .needsVerification,
            "Simulator products never prove upload version compliance")
        entry.product = product
        entry.product?.sdkName = "iphoneos27.1"; entry.product?.minimumOSVersion = "15.0"
        for date in ["2027-03-31", "2027-04-01", "2027-04-30", "2027-05-01"] {
            let assessment = result("BUILD-02", [entry], date: date).submission!
            let uncertain = date.hasPrefix("2027-04")
            try expect(assessment.current.status == (uncertain ? .needsVerification : .notFound), "Month-only future date has no invented day")
            try expect(assessment.next.effectiveTime == "2027-04" && assessment.next.datePrecision == "month", "Future rule precision is retained")
        }
        try expect(result("BUILD-02", [entry], date: "2027-02-30").status == .needsVerification, "Invalid assessment dates do not pass")
        entry.product?.minimumOSVersion = "13.0"
        let current = result("BUILD-02", [entry])
        try expect(current.submission?.current.status == .notFound && current.submission?.next.status == .riskFound
            && current.status == .clueFound, "Upcoming gap is a reminder while current compliance remains separate")
        try expect(result("BUILD-02", [entry], date: "2027-05-01").status == .riskFound,
            "BUILD-02 applies the new requirement when the scan date reaches the next stage")
        let good = entry
        var older = entry; older.product?.minimumOSVersion = "12.0"
        try expect(result("BUILD-02", [good, older]).status == .riskFound, "One older variant cannot be erased by a passing variant")
        older.product = nil
        try expect(result("BUILD-02", [good, older]).submission?.current.status != .notFound, "Missing variant product cannot be hidden")
        entry.product = nil; entry.settings["IPHONEOS_DEPLOYMENT_TARGET"] = "12.0"
        try expect(result("BUILD-02", [entry]).status == .riskFound,
            "A known effective minimum OS gap is a submission risk without requiring a product")
        entry.settings["IPHONEOS_DEPLOYMENT_TARGET"] = "15.0"
        try expect(result("BUILD-02", [entry]).status == .needsVerification, "Passing settings alone cannot authenticate an actual product")
        for (platform, sdk) in [("appletvos", "appletvos27.0"), ("watchos", "watchos27.0"), ("xros", "xros27.0")] {
            var other = good; other.product?.platform = platform; other.product?.sdkName = sdk
            try expect(result("BUILD-02", [other]).status == .notApplicable,
                "Other Apple platforms do not use iOS deployment requirements")
        }
        var mac = good; mac.product?.platform = "macosx"; mac.product?.sdkName = "macosx27.0"
        try expect(result("BUILD-02", [mac]).status == .notApplicable,
            "macOS is not assigned an iOS deployment threshold")
        context.summary.targets[0].productType = "com.apple.product-type.framework"
        try expect(result("BUILD-02", [good]).status == .notApplicable, "Libraries are not standalone App submissions")
        context.summary.targets[0] = target

        let plist: [String: Any] = ["CFBundleIdentifier": "example.app", "DTPlatformName": "iphoneos", "DTSDKName": "iphoneos26.0",
            "DTXcode": "2600", "MinimumOSVersion": "13.0", "NSCameraUsageDescription": "do-not-export"]
        let captured = SubmissionScanner.product(plist, source: "App.app/Info.plist")
        try expect(captured.bundleID == "example.app" && captured.minimumOSVersion == "13.0" && captured.xcodeVersion == "26.0.0",
            "Current build metadata retains only the version snapshot")
        var capturedEntry = good; capturedEntry.product = captured
        let check = result("BUILD-02", [capturedEntry])
        let encoded = try JSONEncoder().encode(check)
        let decoded = try JSONDecoder().decode(CheckResult.self, from: encoded)
        try expect(decoded == check, "Structured comparison round trips")
        var report = try Scanner.scan(context)
        report.priorityChecks = [check]
        let json = String(decoding: try report.jsonData(), as: UTF8.self)
        try expect(json.contains("minimum_os_version") && json.contains("required_minimum_os") && json.contains("date_precision")
            && !json.contains("do-not-export"), "JSON preserves metadata, requirements and date precision, excluding unrelated plist content")
        let object = try JSONSerialization.jsonObject(with: report.jsonData()) as! [String: Any]
        let exportedContext = object["context"] as! [String: Any]
        let exportedCheck = (object["priority_checks"] as! [[String: Any]])[0]
        let assessment = exportedCheck["submission"] as! [String: Any]
        try expect(exportedContext["planned_submission_date"] == nil && exportedContext["submission_artifact"] == nil
            && assessment["planned_submission_date"] == nil && assessment["planned"] == nil,
            "Scan context and BUILD-02 export have no removed date or external package inputs")
        print("PASS submission: current build and resolved versions / current-future boundaries / April precision / missing metadata / simulator / platform isolation / JSON without submission options")
        if ProcessInfo.processInfo.environment["HEALTHSCAN_SUBMISSION_SMOKE"] == "1" { try await smoke(root: root) }
    }

    private static func smoke(root: URL) async throws {
        let project = root.appendingPathComponent("Real.xcodeproj")
        let fm = FileManager.default
        try fm.createDirectory(at: project, withIntermediateDirectories: true)
        try Data("import UIKit\n@main final class AppDelegate: UIResponder, UIApplicationDelegate {}\n".utf8)
            .write(to: root.appendingPathComponent("Main.swift"))
        try Data("BASE_MIN = 15.0\nIPHONEOS_DEPLOYMENT_TARGET = $(BASE_MIN)\n".utf8).write(to: root.appendingPathComponent("Base.xcconfig"))
        try Data("#include \"Base.xcconfig\"\nIPHONEOS_DEPLOYMENT_TARGET[sdk=iphoneos*] = $(inherited)\n".utf8)
            .write(to: root.appendingPathComponent("Release.xcconfig"))
        let objects: [String: Any] = [
            "P": ["isa": "PBXProject", "mainGroup": "ROOT", "targets": ["APP"], "buildConfigurationList": "PC", "compatibilityVersion": "Xcode 14.0"],
            "ROOT": ["isa": "PBXGroup", "children": ["SRC", "CFG", "PRODUCTS"], "sourceTree": "<group>"],
            "PRODUCTS": ["isa": "PBXGroup", "children": ["PRODUCT"], "name": "Products", "sourceTree": "<group>"],
            "PRODUCT": ["isa": "PBXFileReference", "explicitFileType": "wrapper.application", "path": "Smoke.app", "sourceTree": "BUILT_PRODUCTS_DIR"],
            "SRC": ["isa": "PBXFileReference", "path": "Main.swift", "lastKnownFileType": "sourcecode.swift", "sourceTree": "<group>"],
            "CFG": ["isa": "PBXFileReference", "path": "Release.xcconfig", "lastKnownFileType": "text.xcconfig", "sourceTree": "<group>"],
            "APP": ["isa": "PBXNativeTarget", "name": "Smoke", "productName": "Smoke", "productReference": "PRODUCT",
                "productType": "com.apple.product-type.application", "buildPhases": ["SOURCES"], "buildConfigurationList": "TC"],
            "SOURCES": ["isa": "PBXSourcesBuildPhase", "files": ["BF"], "buildActionMask": 2147483647],
            "BF": ["isa": "PBXBuildFile", "fileRef": "SRC"],
            "PC": ["isa": "XCConfigurationList", "buildConfigurations": ["PR"], "defaultConfigurationName": "Release"],
            "TC": ["isa": "XCConfigurationList", "buildConfigurations": ["TR"], "defaultConfigurationName": "Release"],
            "PR": ["isa": "XCBuildConfiguration", "name": "Release", "buildSettings": ["SDKROOT": "iphoneos", "SWIFT_VERSION": "5.0",
                "CODE_SIGNING_ALLOWED": "NO", "GENERATE_INFOPLIST_FILE": "YES", "PRODUCT_NAME": "$(TARGET_NAME)", "SWIFT_OPTIMIZATION_LEVEL": "-Onone"]],
            "TR": ["isa": "XCBuildConfiguration", "name": "Release", "baseConfigurationReference": "CFG",
                "buildSettings": ["PRODUCT_BUNDLE_IDENTIFIER": "example.smoke", "TARGETED_DEVICE_FAMILY": "1,2"]]]
        try PropertyListSerialization.data(fromPropertyList: ["archiveVersion": "1", "objectVersion": "56", "objects": objects, "rootObject": "P"],
            format: .xml, options: 0).write(to: project.appendingPathComponent("project.pbxproj"))
        let context = try ProjectContextBuilder.build(ScanRequest(root: project))
        let scanned = try Scanner.scan(context)
        var runner = XcodeBuildRunner(); runner.recordsDirectory = root.appendingPathComponent("smoke-records")
        let built = try runner.check(Scanner.buildInput(context), operation: ScanOperation())
        let report = try Scanner.mergingBuild(built, into: scanned, context: context)
        guard let metadata = report.buildDiagnostics.targetCoverage.first?.submissionEvidence?.first,
              metadata.settings["IPHONEOS_DEPLOYMENT_TARGET"] == "15.0", metadata.product?.minimumOSVersion == "15.0",
              metadata.product?.sdkName?.hasPrefix("iphoneos") == true, metadata.product?.xcodeVersion != nil,
              report.priorityChecks.first(where: { $0.id == "BUILD-02" })?.targetResults.first?.result.submission?.current.status == .notFound else {
            throw Failure.assertion("Real iOS smoke: xcconfig include / inherited / variable / condition / generated metadata / merged decision: \(report.buildDiagnostics.unavailableReason ?? "") \(metadataDescription(report))")
        }
        print("PASS real iOS submission smoke: Xcode resolves xcconfig / inheritance / variable / SDK condition; actual Xcode, SDK, minimum OS and merged checks")
    }

    private static func metadataDescription(_ report: ScanReport) -> String {
        String(describing: report.buildDiagnostics.targetCoverage.map { ($0.status, $0.reason, $0.submissionEvidence) })
    }
}
