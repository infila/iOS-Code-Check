import Foundation

enum AllTargetBuildChecks {
    enum Failure: Error { case assertion(String) }
    static func run() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("healthscan-all-targets-" + UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        func expect(_ value: @autoclosure () -> Bool, _ message: String) throws {
            if !value() { throw Failure.assertion(message) }
        }
        let developer = root.appendingPathComponent("Fake Xcode.app/Contents/Developer")
        let executable = developer.appendingPathComponent("usr/bin/xcodebuild")
        try fm.createDirectory(at: executable.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: executable)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        try Data().write(to: developer.appendingPathComponent("../Info.plist").standardizedFileURL)
        let project = root.appendingPathComponent("App.xcodeproj")
        try fm.createDirectory(at: project, withIntermediateDirectories: true)
        for file in ["Source/Shared.swift", "Tests/Test.swift"] {
            let url = root.appendingPathComponent(file)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("// fixture\n".utf8).write(to: url)
        }
        func target(_ name: String, _ product: String = "application", _ config: String = "Release") -> ScanTarget {
            ScanTarget(id: "App.xcodeproj/project.pbxproj#" + name, projectFile: "App.xcodeproj/project.pbxproj", name: name,
                productType: "com.apple.product-type." + product,
                configurations: [TargetConfiguration(name: config, declaredSettings: [:], baseConfigurationReferences: [])])
        }
        let targets = [target("Main"), target("SharedLib", "framework"), target("Other"),
            target("UnitTests", "bundle.unit-test"), target("UITests", "bundle.ui-testing"),
            target("NoRelease", "application", "Debug"), target("UnknownPlatform")]
        let serialLog = """
        Command line invocation:
            /usr/bin/xcodebuild -jobs 1 build
        SwiftCompile normal arm64 \(root.path)/Source/Shared.swift (in target 'Main' from project 'App')
        \(root.path)/Source/Shared.swift:3:2: warning: shared warning
        SwiftEmitModule normal arm64 (in target 'UnitTests' from project 'App')
        \(root.path)/Source/Shared.swift:3:2: warning: shared warning
        SwiftCompile normal arm64 \(root.path)/Source/Shared.swift (in target 'UnitTests' from project 'App')
        ** BUILD SUCCEEDED **
        """
        let serial = try BuildLogParser.parse(serialLog, sourcePath: "serial.log", projectRoot: root)
        try expect(serial.isComplete && Set(serial.diagnostics.compactMap(\.target)) == Set(["Main", "UnitTests"]),
            "Explicit serial build and active task membership resolve shared-source ownership, including module emission")
        let parallel = try BuildLogParser.parse(serialLog.replacingOccurrences(of: "-jobs 1", with: "-jobs 4"), sourcePath: "parallel.log", projectRoot: root)
        try expect(!parallel.isComplete && parallel.diagnostics.allSatisfy { $0.target == nil },
            "Do not apply serial attribution to parallel/imported shared-source output")
        var input = try Scanner.scanProject(at: root)
        input.context.targets = targets
        input.context.selectedTargetID = nil
        var runner = XcodeBuildRunner()
        runner.developerDirectories = { [developer] }
        runner.recordsDirectory = root.appendingPathComponent("records")
        var executed: [String] = []
        var queryCounts: [[String]: Int] = [:]
        func json(_ value: Any) throws -> String { String(decoding: try JSONSerialization.data(withJSONObject: value), as: UTF8.self) }
        func row(_ name: String) -> [String: Any] {
            ["target": name, "buildSettings": ["PROJECT_FILE_PATH": project.path, "CONFIGURATION": "Release",
                "SDKROOT": name == "UnknownPlatform" ? "unsupported" : "/SDKs/MacOSX27.sdk", "PLATFORM_NAME": name == "UnknownPlatform" ? "unsupported" : "macosx"]]
        }
        runner.command = { tool, args, _, _, log, operation, _ in
            try operation.checkpoint()
            if tool.lastPathComponent == "xcode-select" { return BuildCommandResult(status: 0, output: developer.path, error: "") }
            if args == ["-version"] { return BuildCommandResult(status: 0, output: "Xcode 27.1", error: "") }
            if args == ["-checkFirstLaunchStatus"] { return BuildCommandResult(status: 0, output: "", error: "") }
            if args.contains("-list") {
                queryCounts[args, default: 0] += 1
                return BuildCommandResult(status: 0, output: try json(["project": ["schemes": ["Main", "Other"]]]), error: "")
            }
            let flag = args.contains("-scheme") ? "-scheme" : "-target"
            let name = args[args.firstIndex(of: flag)! + 1]
            if args.contains("-showBuildSettings") {
                queryCounts[args, default: 0] += 1
                return BuildCommandResult(status: 0, output: try json(name == "Main" ? [row("Main"), row("SharedLib")] : [row(name)]), error: "")
            }
            try expect(args.last == "build" && !args.contains("test") && !args.contains("test-without-building"), "Only build, never execute app/test actions")
            if name.contains("Tests") { try expect(flag == "-target", "Tests omitted from normal schemes are built explicitly") }
            executed.append(name)
            let source = root.appendingPathComponent("Source/Shared.swift").path
            var text = "Command line invocation:\n \"\(tool.path)\" -configuration Release build\n"
            func diagnostic(_ target: String, _ file: String, _ line: Int, _ level: String, _ message: String) -> String {
                "SwiftCompile normal arm64 \(file) (in target '\(target)' from project 'App')\n"
                    + "\(file):\(line):2: \(level): \(message) (in target '\(target)' from project 'App')\n"
            }
            text += diagnostic(name, source, 3, "warning", "shared warning")
            if name == "Main" {
                text += diagnostic("SharedLib", source, 3, "warning", "shared warning")
                text += "ld: warning: location-free message (in target 'Main' from project 'App')\n"
            }
            if name == "Other" {
                text += diagnostic(name, source, 3, "error", "shared warning")
                text += diagnostic(name, source, 3, "warning", "different warning")
            }
            if name == "UnitTests" { text += diagnostic(name, root.appendingPathComponent("Tests/Test.swift").path, 9, "error", "test compiler error") }
            if name == "UITests" { text += "ld: warning: location-free message (in target 'UITests' from project 'App')\n" }
            let failed = name == "Other" || name == "UnitTests"
            text += failed ? "** BUILD FAILED **\n" : "** BUILD SUCCEEDED **\n"
            try Data(text.utf8).write(to: log!)
            return BuildCommandResult(status: failed ? 65 : 0, output: "", error: "")
        }
        let checked = try runner.check(input, operation: ScanOperation())
        let build = checked.buildDiagnostics
        try expect(executed == ["Main", "Other", "UnitTests", "UITests"], "Reuse successful dependency and continue across failures; explicit unit/UI coverage: \(executed)")
        try expect(queryCounts.values.allSatisfy { $0 == 1 }, "Share scheme/settings queries within this scan")
        try expect(build.targetCoverage.count == 7 && build.targetCoverage[1].recordIDs == ["B1"], "Every target has a state; dependency reuses actual successful record")
        try expect(build.targetCoverage.filter { $0.status == .unavailable }.count == 2 && !build.statisticsComplete, "Missing config/platform stays unavailable; no silent config fallback")
        try expect(build.compilerErrors == 2 && build.compilerWarnings == 2 && build.totalWarnings == 4, "Dedup across targets without merging levels or different messages: \(String(describing: build.compilerWarnings))")
        let shared = build.diagnostics.first { $0.message == "shared warning" && $0.level == "warning" }!
        try expect(shared.origins.count == 5 && shared.rawOccurrences == 5 && shared.sourceReferences.count == 5,
                   "One issue preserves all target/log provenance and raw occurrences")
        try expect(build.diagnostics.filter { $0.message == "location-free message" }.count == 2, "Do not merge location-free errors based on text alone")
        let total = checked.directoryOverview.directories.first!
        try expect(total.compilerErrors == 2 && total.compilerWarnings == 2 && total.warnings == 4, "Existing table uses global deduplicated totals")
        let source = checked.directoryOverview.directories.first { $0.path == "Source" }!
        try expect(source.compilerWarnings == 2 && source.compilerErrors == 1, "Directory rows also count deduplicated issues")
        for breakdown in build.breakdowns {
            try expect(breakdown.groups.reduce(0) { $0 + $1.count } == breakdown.total, "All grouped counts reconcile after cross-target merging")
        }
        let jsonReport = try JSONSerialization.jsonObject(with: checked.jsonData()) as! [String: Any]
        let exported = jsonReport["build_diagnostics"] as! [String: Any]
        try expect(jsonReport["schema_version"] as? Int == 28 && exported["compiler_warnings"] as? Int == 2
            && (exported["target_coverage"] as? [Any])?.count == 7 && (exported["build_records"] as? [Any])?.count == 4,
                   "Export the same counts plus all coverage/evidence records")
        let baseCommand = runner.command
        runner.command = { tool, args, directory, environment, log, operation, timeout in
            let outcome = try baseCommand(tool, args, directory, environment, log, operation, timeout)
            if log != nil && args.contains("UITests") { throw BuildCheckError.command("fixture timeout") }
            return outcome
        }
        let interrupted = try runner.check(input, operation: ScanOperation()).buildDiagnostics
        let attempt = interrupted.buildRecords.last!
        try expect(attempt.execution?.arguments.contains("UITests") == true && attempt.execution?.exitCode == nil,
                   "An interrupted invocation retains exact arguments/times with unknown exit status")
        try expect(interrupted.compilerWarnings == 2 && interrupted.targetCoverage[4].status == .failed
            && interrupted.completenessIssues.contains { $0.contains("fixture timeout") },
                   "Timeout keeps collected diagnostics and other target results without claiming completion")
        print("PASS all targets: no product selection / unit and UI build only / dependency reuse / continue failures / missing inputs / global dedup / table and export parity")

        let environment = ProcessInfo.processInfo.environment
        if environment["HEALTHSCAN_ALL_TARGETS_SMOKE"] == "1" || environment["HEALTHSCAN_ALL_TARGETS_SMOKE_PROJECT"] != nil {
            let source: URL
            if let path = environment["HEALTHSCAN_ALL_TARGETS_SMOKE_PROJECT"] { source = URL(fileURLWithPath: path) }
            else { source = root.appendingPathComponent("RealFixture"); try writeRealFixture(at: source) }
            var real = XcodeBuildRunner()
            real.recordsDirectory = root.appendingPathComponent("real-records")
            let realRunner = real
            var services = ScanWorkflowServices()
            services.build = { report, operation in try realRunner.check(report, operation: operation) }
            let scanned = try await services.scan(ScanRequest(root: source), operation: ScanOperation())
            let realBuild = scanned.buildDiagnostics
            if let output = ProcessInfo.processInfo.environment["HEALTHSCAN_ALL_TARGETS_SMOKE_REPORT"] {
                try scanned.jsonData().write(to: URL(fileURLWithPath: output))
            }
            try expect(realBuild.targetCoverage.count == 4 && realBuild.targetCoverage.allSatisfy { $0.status == .succeeded },
                "Real app/app/unit/UI build coverage: \(realBuild.targetCoverage) / \(realBuild.completenessIssues)")
            try expect(realBuild.compilerWarnings == 1 && realBuild.compilerErrors == 0,
                "Real shared source warning deduplicates across all four targets: \(String(describing: realBuild.compilerWarnings))")
            let realShared = realBuild.diagnostics.first { $0.message.contains("Shared fixture warning") }!
            try expect(Set(realShared.origins.compactMap(\.target)).count == 4 && realShared.rawOccurrences >= 4,
                "Real warning keeps evidence from app and test compilers")
            print("PASS real all-target Xcode builds: two apps / unit + UI test bundles / one shared warning / no test execution")
        }
    }

    /// Generated in a temporary directory: it never becomes a target of HealthScanApp.
    private static func writeRealFixture(at root: URL) throws {
        let project = root.appendingPathComponent("Fixture.xcodeproj")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        let sources = [
            "Shared.swift": "#warning(\"Shared fixture warning\")\nfunc sharedValue() -> Int { 1 }\n",
            "Entry.swift": "import Foundation\n@main struct Entry { static func main() { fatalError(\"App must never run during scanning\") } }\n",
            "Checks.swift": "import XCTest\nfinal class CompilationOnlyChecks: XCTestCase { func testNeverRuns() { fatalError(\"Tests must never run during scanning\") } }\n"
        ]
        var objects: [String: [String: Any]] = [:]
        for (file, text) in sources {
            try Data(text.utf8).write(to: root.appendingPathComponent(file))
            objects[file] = ["isa": "PBXFileReference", "lastKnownFileType": "sourcecode.swift", "path": file, "sourceTree": "<group>"]
        }
        var products: [String] = [], targetIDs: [String] = []
        for (name, kind) in [("AppA", "application"), ("AppB", "application"), ("UnitTests", "bundle.unit-test"), ("UITests", "bundle.ui-testing")] {
            let app = kind == "application"
            targetIDs.append("T" + name); products.append("Product" + name)
            objects["Product" + name] = ["isa": "PBXFileReference", "explicitFileType": app ? "wrapper.application" : "wrapper.cfbundle",
                "path": name + (app ? ".app" : ".xctest"), "sourceTree": "BUILT_PRODUCTS_DIR"]
            let files = ["Shared.swift", app ? "Entry.swift" : "Checks.swift"]
            for file in files { objects["BF" + name + file] = ["isa": "PBXBuildFile", "fileRef": file] }
            objects["Phase" + name] = ["isa": "PBXSourcesBuildPhase", "buildActionMask": 2147483647,
                "files": files.map { "BF" + name + $0 }, "runOnlyForDeploymentPostprocessing": 0]
            objects["Framework" + name] = ["isa": "PBXFrameworksBuildPhase", "buildActionMask": 2147483647,
                "files": [String](), "runOnlyForDeploymentPostprocessing": 0]
            var settings = ["PRODUCT_NAME": "$(TARGET_NAME)", "PRODUCT_BUNDLE_IDENTIFIER": "local.healthscan.fixture." + name,
                "GENERATE_INFOPLIST_FILE": "YES", "CODE_SIGNING_ALLOWED": "NO", "SWIFT_VERSION": "5.0", "MACOSX_DEPLOYMENT_TARGET": "14.0",
                "SDKROOT": "macosx", "SUPPORTED_PLATFORMS": "macosx", "ENABLE_TESTING_SEARCH_PATHS": "YES",
                "SWIFT_OPTIMIZATION_LEVEL": "-Onone", "ALWAYS_SEARCH_USER_PATHS": "NO"]
            if name == "UITests" { settings["TEST_TARGET_NAME"] = "AppA" }
            objects["Config" + name] = ["isa": "XCBuildConfiguration", "name": "Release", "buildSettings": settings]
            objects["ConfigList" + name] = ["isa": "XCConfigurationList", "buildConfigurations": ["Config" + name],
                "defaultConfigurationIsVisible": 0, "defaultConfigurationName": "Release"]
            objects["T" + name] = ["isa": "PBXNativeTarget", "name": name, "productName": name,
                "productType": "com.apple.product-type." + kind, "productReference": "Product" + name,
                "buildConfigurationList": "ConfigList" + name, "buildPhases": ["Phase" + name, "Framework" + name],
                "dependencies": name == "UITests" ? ["DependencyUI"] : [], "buildRules": [String]()]
        }
        objects["DependencyUI"] = ["isa": "PBXTargetDependency", "target": "TAppA"]
        objects["Products"] = ["isa": "PBXGroup", "name": "Products", "sourceTree": "<group>", "children": products]
        objects["Main"] = ["isa": "PBXGroup", "sourceTree": "<group>", "children": sources.keys.sorted() + ["Products"]]
        objects["ProjectConfig"] = ["isa": "XCBuildConfiguration", "name": "Release", "buildSettings": [String: String]()]
        objects["ProjectConfigList"] = ["isa": "XCConfigurationList", "buildConfigurations": ["ProjectConfig"],
            "defaultConfigurationIsVisible": 0, "defaultConfigurationName": "Release"]
        objects["Project"] = ["isa": "PBXProject", "mainGroup": "Main", "productRefGroup": "Products",
            "buildConfigurationList": "ProjectConfigList", "targets": targetIDs, "compatibilityVersion": "Xcode 14.0",
            "developmentRegion": "en", "knownRegions": ["en"], "projectDirPath": "", "projectRoot": "",
            "attributes": ["TargetAttributes": ["TUITests": ["TestTargetID": "TAppA"]]]]
        let data = try PropertyListSerialization.data(fromPropertyList: ["archiveVersion": "1", "objectVersion": "56",
            "objects": objects, "rootObject": "Project"], format: .xml, options: 0)
        try data.write(to: project.appendingPathComponent("project.pbxproj"))
    }

}
