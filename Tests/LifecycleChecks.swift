import Foundation

enum LifecycleChecks {
    enum Failure: Error { case assertion(String) }
    static func run() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("healthscan-scene-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        func expect(_ value: @autoclosure () throws -> Bool, _ message: String) throws {
            if try !value() { throw Failure.assertion(message) }
        }
        let legacy = "@main class Launch: UIResponder, UIApplicationDelegate { var window: UIWindow? }"
        let scene = "class Renamed: UIResponder, UIWindowSceneDelegate {}"
        func info(delegate: String? = "$(PRODUCT_MODULE_NAME).Renamed", storyboard: String? = nil) -> [String: Any] {
            var entry: [String: Any] = ["UISceneConfigurationName": "Default", "UISceneClassName": "UIWindowScene"]
            entry["UISceneDelegateClassName"] = delegate
            entry["UISceneStoryboardFile"] = storyboard
            return ["UIApplicationSceneManifest": ["UIApplicationSupportsMultipleScenes": false,
                "UISceneConfigurations": ["UIWindowSceneSessionRoleApplication": [entry]]]]
        }
        func context(_ sources: [String: String], plist: [String: Any] = [:], sdk: String = "iphoneos",
                     kind: String = "application", extras: [String: String] = [:]) throws -> ScanContext {
            var result = try ProjectContextBuilder.build(ScanRequest(root: root))
            result.files = sources.keys.sorted() + ["Info.plist"]
            result.contents = sources.mapValues { Data($0.utf8) }
            result.contents["Info.plist"] = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            let type = "com.apple.product-type." + kind
            var settings = ["SDKROOT": sdk, "INFOPLIST_FILE": "Info.plist"]
            settings.merge(extras) { _, new in new }
            result.summary.targets = [ScanTarget(id: "APP", projectFile: "App.xcodeproj/project.pbxproj", name: "App", productType: type,
                configurations: [TargetConfiguration(name: "Release", declaredSettings: settings, baseConfigurationReferences: [])])]
            result.summary.selectedTargetID = "APP"; result.summary.inspectsAllTargets = false
            let members = sources.keys.sorted().enumerated().map { index, path in
                ProjectFileMembership(targetID: "APP", targetName: "App", projectFile: "App.xcodeproj/project.pbxproj",
                    phaseID: "P", phaseKind: path.hasSuffix(".storyboard") ? "resources" : "sources", buildFileID: String(index), referenceID: String(index),
                    file: path, conditions: [], pathNote: "")
            }
            result.summary.membership = ProjectMembership(targets: [ProjectTargetMembership(id: "APP", targetName: "App",
                projectFile: "App.xcodeproj/project.pbxproj", productType: type, configuration: "Release", files: members,
                linkedTargetIDs: [], embeddedTargetIDs: [], buildDependencyTargetIDs: [], resourceInventoryComplete: true, conditions: [], issues: [])])
            return result
        }
        func build(_ plist: [String: Any], platform: String = "ios", succeeded: Bool = true) -> SceneBuildEvidence {
            SceneBuildEvidence(platform: platform, moduleName: "App", plistPath: "/temporary/App.app/Info.plist",
                snapshotPath: "/retained/scene.plist", plist: ScenePlist.read(plist), buildSucceeded: succeeded)
        }
        func run(_ context: ScanContext, _ build: SceneBuildEvidence? = nil) throws -> CheckResult {
            try LifecycleScanner.scan(context, evidence: StaticEvidenceIndex(context), build: build)[0]
        }
        let configured = try context(["UnrelatedFilename.swift": scene], plist: info())
        let sourceOnly = try run(configured)
        try expect(sourceOnly.status == .notFound && sourceOnly.lifecycle?.sceneState == .present
            && sourceOnly.lifecycle?.enabledState == .present && sourceOnly.missingInputs.isEmpty,
                   "A target-owned delegate and its declared plist suffice; no window code, application entry or generated product is required")
        let complete = try run(configured, build(info(delegate: "App.Renamed")))
        try expect(complete.status == .notFound && complete.lifecycle?.configurationSource != sourceOnly.lifecycle?.configurationSource,
                   "Generated configuration retains its distinct provenance")
        let wrongModule = try run(configured, build(info(delegate: "Other.Renamed")))
        try expect(wrongModule.lifecycle?.sceneState == .present && wrongModule.lifecycle?.enabledState == .missing
            && wrongModule.status == .riskFound, "An unrelated module cannot enable the local Scene")
        let disabled = try run(context(["Scene.swift": scene]))
        try expect(disabled.lifecycle?.sceneState == .present && disabled.lifecycle?.enabledState == .missing
            && disabled.severity == .warning, "Presence alone cannot establish configuration enabling or a launch blocker")
        let absent = try run(context(["Launch.swift": legacy], plist: info()))
        try expect(absent.lifecycle?.sceneState == .missing && absent.status == .riskFound,
                   "A configuration reference cannot establish the presence of a missing Scene")
        let comments = try run(context(["SceneDelegate.swift": "// class Fake: UIWindowSceneDelegate {}\nlet hint = \"class Renamed: UISceneDelegate {}\""], plist: info()))
        try expect(comments.lifecycle?.sceneState == .missing && comments.evidence.allSatisfy { $0.kind != "scene_type" },
                   "Filename, comments and strings cannot establish Scene presence")
        let missingPlist = try run(context(["Scene.swift": scene], extras: ["INFOPLIST_FILE": "Missing.plist"]))
        try expect(missingPlist.status == .needsVerification && missingPlist.lifecycle?.enabledState == .pending,
                   "Missing target plist stays unknown rather than disabled")
        let unresolvedPlist = try run(context(["Scene.swift": scene], extras: ["INFOPLIST_FILE": "$(CONFIGURATION)/Info.plist"]))
        try expect(unresolvedPlist.lifecycle?.enabledState == .pending, "Unresolved plist paths cannot borrow another configuration")
        let generatedDisabled = try run(configured, build([:]))
        try expect(generatedDisabled.lifecycle?.enabledState == .missing, "Actual generated configuration overrides the source declaration")
        let failed = try run(configured, build([:], succeeded: false))
        try expect(failed.status == .notFound && failed.lifecycle?.configurationSource == sourceOnly.lifecycle?.configurationSource,
                   "Failed build evidence cannot override the declared target configuration")

        let swiftUI = "import SwiftUI\n@main struct Product: App { var body: some Scene { CustomScene() } }"
        let manifest: [String: Any] = ["UIApplicationSceneManifest": [String: Any]()]
        let swift = try run(context(["Product.swift": swiftUI], plist: manifest))
        try expect(swift.status == .notFound && swift.lifecycle?.sceneState == .present && swift.lifecycle?.enabledState == .present,
                   "SwiftUI Scene presence and its scene manifest need no custom delegate or window-body analysis")
        let swiftDisabled = try run(context(["Product.swift": swiftUI]))
        try expect(swiftDisabled.lifecycle?.sceneState == .present && swiftDisabled.lifecycle?.enabledState == .missing,
                   "SwiftUI source presence does not substitute for a target scene manifest")
        let customApp = try run(context(["Product.swift": "protocol App {}\n" + swiftUI], plist: manifest))
        try expect(customApp.lifecycle?.sceneState != .present, "A shadowed SwiftUI App cannot establish Scene presence")
        let emptyUIKit = try run(context(["Scene.swift": scene], plist: manifest))
        try expect(emptyUIKit.lifecycle?.enabledState == .missing, "An empty UIKit manifest does not enable an unreferenced delegate")
        var ignoredFields = info()
        var values = ignoredFields["UIApplicationSceneManifest"] as! [String: Any]
        values["UIApplicationSupportsMultipleScenes"] = "not a boolean"
        ignoredFields["UIApplicationSceneManifest"] = values
        try expect(try run(context(["Scene.swift": scene], plist: ignoredFields)).status == .notFound,
                   "Multiwindow flags are outside the narrowed check")
        let malformed: [String: Any] = ["UIApplicationSceneManifest": ["UISceneConfigurations": "wrong type"]]
        let invalid = try run(context(["Scene.swift": scene], plist: malformed))
        try expect(invalid.lifecycle?.enabledState == .pending && invalid.status == .needsVerification,
                   "Unreadable configuration cannot establish either enabling or a configuration-format risk check")

        let storyboardInfo = info(delegate: nil, storyboard: "Main")
        let storyboardResult = try run(context(["Main.storyboard": "<document/>"], plist: storyboardInfo))
        try expect(storyboardResult.status == .notFound && storyboardResult.lifecycle?.sceneState == .present,
                   "A target resource and its scene reference suffice; no initial-controller parsing remains")
        let missingStoryboard = try run(context([:], plist: storyboardInfo))
        try expect(missingStoryboard.status == .riskFound && missingStoryboard.lifecycle?.sceneState == .missing,
                   "A storyboard reference without the target resource cannot establish presence")
        let dynamic = legacy.replacingOccurrences(of: "var window: UIWindow?", with:
            "func application(_ app: UIApplication, configurationForConnecting session: UISceneSession, options: UIScene.ConnectionOptions) -> UISceneConfiguration { let config = UISceneConfiguration(name: nil, sessionRole: session.role); config.delegateClass = Renamed.self; return config }")
        let dynamicOnly = try run(context(["Launch.swift": dynamic, "Scene.swift": scene]))
        try expect(dynamicOnly.lifecycle?.enabledState == .missing && !dynamicOnly.evidence.contains { $0.kind == "scene_dynamic_configuration" },
                   "Dynamic callbacks are outside the check and cannot substitute for configuration-file enabling")
        let oldCallback = legacy.replacingOccurrences(of: "var window: UIWindow?", with: "func applicationDidEnterBackground(_ app: UIApplication) { save() }")
        let old = try run(context(["Launch.swift": oldCallback, "Scene.swift": scene], plist: info()))
        try expect(old.status == .notFound && old.missingInputs.isEmpty, "Old callbacks do not add responsibility-migration checks")
        let conditional = try run(context(["Scene.swift": "#if RELEASE\n" + scene + "\n#endif"], plist: info()))
        try expect(conditional.lifecycle?.sceneState == .pending && conditional.lifecycle?.enabledState == .pending,
                   "Unresolved conditional Scene declarations stay pending")
        var incomplete = try context([:], plist: info())
        incomplete.summary.membership.targets[0].resourceInventoryComplete = false
        try expect(try run(incomplete).lifecycle?.sceneState == .missing, "No Scene found is missing even with an incomplete resource inventory")
        var podsProject = try context(["Launch.swift": legacy])
        podsProject.summary.targets[0].configurations[0].baseConfigurationReferences = ["Pods.xcconfig"]
        podsProject.summary.membership.targets[0].conditions = ["xcconfig"]
        podsProject.summary.membership.targets[0].issues = ["script"]
        podsProject.summary.membership.targets[0].resourceInventoryComplete = false
        let podsMissing = try run(podsProject, build([:], succeeded: false))
        try expect(podsMissing.status == .riskFound && podsMissing.lifecycle?.sceneState == .missing
            && podsMissing.lifecycle?.enabledState == .missing && podsMissing.lifecycle?.platform == "ios"
            && podsMissing.summary.contains("2027 年 4 月") && podsMissing.summary.contains("App Store")
            && podsMissing.basis.contains { $0.effectiveTime == "2027-04" },
            "CocoaPods, scripts and a failed build cannot hide absent Scene; include the dated submission impact and official basis")
        var scoped = try context(["Own.swift": legacy, "Other.swift": scene], plist: info())
        let shared = try StaticEvidenceIndex(scoped)
        scoped.files.removeAll { $0 == "Other.swift" }
        let isolated = try LifecycleScanner.scan(scoped, evidence: shared)[0]
        try expect(isolated.lifecycle?.sceneState == .missing, "Another target's Scene in a shared snapshot cannot satisfy this target")
        for kind in ["framework", "app-extension", "bundle.unit-test"] {
            try expect(try run(context(["Scene.swift": scene], kind: kind)).status == .notApplicable, "Non-App products stay inapplicable")
        }
        try expect(try run(context(["Scene.swift": scene], plist: info(), kind: "unknown")).status == .needsVerification,
                   "An unknown product type cannot pass the application check")
        for sdk in ["macosx", "watchos"] {
            try expect(try run(context(["Product.swift": swiftUI], sdk: sdk)).status == .notApplicable, "Native macOS and watchOS stay inapplicable")
        }
        for platform in ["ios", "tvos", "visionos", "catalyst"] {
            try expect(try run(configured, build(info(), platform: platform)).status == .notFound, "Applicable platforms share the same presence/enabling rule without version gates")
        }
        var summaryReport = try Scanner.scanProject(at: root)
        summaryReport.priorityChecks = [complete]
        try expect(summaryReport.riskSummary.first { $0.id == "SCENE-01" }?.count == nil,
                   "Scene evidence counts are not issue counts")
        try expect(complete.displayGroup == .review && complete.group == .lifecycle,
                   "Scene appears under Apple review while preserving the exported assessment contract")
        try expect(LifecycleScanner.conciseDescriptions(for: complete) == ["UIScene：已存在并启用"]
            && LifecycleScanner.conciseDescriptions(for: absent).first?.hasPrefix("UIScene：缺失；") == true
            && LifecycleScanner.conciseDescriptions(for: disabled).first?.hasPrefix("UIScene：未启用；") == true
            && LifecycleScanner.conciseDescriptions(for: missingPlist) == ["UIScene：存在，启用待核实"],
                   "The compact review subitem distinguishes missing, disabled, verified and unknown states")
        var compact = absent
        compact.targetResults = [
            TargetCheckResult(targetID: "A", targetName: "A", projectFile: "App.xcodeproj/project.pbxproj", productType: "application",
                configuration: "Release", declaredPlatform: "iphoneos", result: absent),
            TargetCheckResult(targetID: "B", targetName: "B", projectFile: "App.xcodeproj/project.pbxproj", productType: "application",
                configuration: "Release", declaredPlatform: "iphoneos", result: complete),
            TargetCheckResult(targetID: "LIB", targetName: "Library", projectFile: "App.xcodeproj/project.pbxproj", productType: "framework",
                configuration: "Release", declaredPlatform: "iphoneos", result: try run(context([:], kind: "framework")))
        ]
        let compactDescriptions = LifecycleScanner.conciseDescriptions(for: compact)
        try expect(compactDescriptions.count == 2 && compactDescriptions[0].hasPrefix("A · UIScene：缺失")
            && compactDescriptions[1] == "B · UIScene：已存在并启用"
            && !compactDescriptions.joined().contains("缺失原因"),
                   "Multi-target compact rows retain target differences without repeating the long reason or inapplicable products")
        let encoder = JSONEncoder(); encoder.keyEncodingStrategy = .convertToSnakeCase
        let data = try encoder.encode(complete.lifecycle!)
        let object = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        try expect(Set(object.keys) == ["platform", "configuration_source", "scene_state", "enabled_state"],
                   "Export only presence, enabling and their context; no window, SDK, migration or runtime fields")
        let encoded = try JSONEncoder().encode(complete)
        try expect(try JSONDecoder().decode(CheckResult.self, from: encoded) == complete, "The narrowed report round-trips")
        let operation = ScanOperation(); operation.cancel()
        var cancelled = configured; cancelled.operation = operation
        do { _ = try run(cancelled); throw Failure.assertion("Cancellation must stop Scene checking") }
        catch is CancellationError { }
        print("PASS Scene: presence / target config enabling / source and product provenance / target isolation / unknown inputs / SwiftUI / storyboard presence / removed checks / narrow JSON / cancellation")
    }
}
