import Foundation
import Darwin

enum XcodeBuildChecks {
    enum Failure: Error { case assertion(String) }
    static func run() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("healthscan-xcode-" + UUID().uuidString)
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
        let vendor = root.appendingPathComponent("Vendor/Alamofire.framework")
        try fm.createDirectory(at: vendor, withIntermediateDirectories: true)
        try Data("invalid retired manifest".utf8).write(to: vendor.appendingPathComponent("PrivacyInfo.xcprivacy"))
        let target = ScanTarget(id: "App.xcodeproj/project.pbxproj#APP", projectFile: "App.xcodeproj/project.pbxproj",
            name: "App", productType: "com.apple.product-type.application",
            configurations: [TargetConfiguration(name: "Release", declaredSettings: [:], baseConfigurationReferences: [])])
        var report = try Scanner.scanProject(at: root)
        report.context.targets = [target]
        report.context.selectedTargetID = target.id
        report.project = root.path
        func json(_ object: Any) throws -> String { String(decoding: try JSONSerialization.data(withJSONObject: object), as: UTF8.self) }
        var schemes = ["App"]
        var queried: [String] = []
        var queriedContainers: [String] = []
        var failed = false
        var wrongProject = false
        var setupReady = true
        var statusWithoutErrors = false
        var ambiguousProduct = false
        var runner = XcodeBuildRunner()
        runner.developerDirectories = { [developer] }
        runner.recordsDirectory = root.appendingPathComponent("records")
        runner.command = { tool, args, directory, environment, log, operation, _ in
            try operation.checkpoint()
            try expect(["xcode-select", "xcodebuild"].contains(tool.lastPathComponent),
                "Dependency bundles must not trigger retired signature, binary-symbol or UUID inspection tools")
            if tool.lastPathComponent == "xcode-select" { return BuildCommandResult(status: 0, output: "/Library/Developer/CommandLineTools\n", error: "") }
            try expect(environment["DEVELOPER_DIR"] == developer.path, "Use located full Xcode without changing global settings")
            if args == ["-version"] { return BuildCommandResult(status: 0, output: "Xcode 27.1\nBuild version test", error: "") }
            if args == ["-checkFirstLaunchStatus"] { return BuildCommandResult(status: setupReady ? 0 : 69, output: "", error: setupReady ? "" : "Please complete setup") }
            if args.contains("-list") {
                queriedContainers.append(args[1])
                return BuildCommandResult(status: 0, output: try json(["project": ["schemes": schemes]]), error: "")
            }
            if args.contains("-showBuildSettings") {
                let flag = args.contains("-scheme") ? "-scheme" : "-target"
                let scheme = args[args.firstIndex(of: flag)! + 1]
                queried.append(scheme)
                return BuildCommandResult(status: 0, output: try json([["target": "App", "buildSettings": [
                    "PROJECT_FILE_PATH": wrongProject ? root.appendingPathComponent("Other.xcodeproj").path : project.path,
                    "CONFIGURATION": "Release", "PRODUCT_MODULE_NAME": "App", "SDKROOT": "/SDKs/iPhoneOS27.1.sdk", "PLATFORM_NAME": "iphoneos"]]]), error: "")
            }
            guard let log else { throw Failure.assertion("Only build writes a retained log") }
            try expect(directory.path == root.path && args.contains("generic/platform=iOS"), "Resolve platform from Xcode settings")
            try expect(args.contains("CODE_SIGNING_ALLOWED=NO") && !args.contains("test") && !args.contains("archive"), "Build without signing, testing, or archiving")
            let derived = URL(fileURLWithPath: args[args.firstIndex(of: "-derivedDataPath")! + 1])
            try fm.createDirectory(at: derived, withIntermediateDirectories: true)
            let productPlist = derived.appendingPathComponent("Build/Products/App Product.app/Info.plist")
            try fm.createDirectory(at: productPlist.deletingLastPathComponent(), withIntermediateDirectories: true)
            let productInfo: [String: Any] = ["DTSDKName": "iphoneos27.1", "DTPlatformName": "iphoneos",
                "DTXcode": "2710", "MinimumOSVersion": "15.0", "CFBundleIdentifier": "example.app",
                "NSCameraUsageDescription": "private permission prose"]
            try PropertyListSerialization.data(fromPropertyList: productInfo, format: .xml, options: 0).write(to: productPlist)
            let issue = failed ? "\(root.path)/Main.swift:3:2: error: fixture failure\n" : ""
            let ending = failed ? "** BUILD FAILED **" : "** BUILD SUCCEEDED **"
            var plistTask = "ProcessInfoPlistFile " + productPlist.path.replacingOccurrences(of: " ", with: "\\ ") + " input.plist (in target 'App' from project 'App')\n"
            if ambiguousProduct {
                let secondPlist = derived.appendingPathComponent("Build/Products/Other.app/Info.plist")
                try fm.createDirectory(at: secondPlist.deletingLastPathComponent(), withIntermediateDirectories: true)
                try PropertyListSerialization.data(fromPropertyList: productInfo, format: .xml, options: 0).write(to: secondPlist)
                plistTask += "ProcessInfoPlistFile " + secondPlist.path.replacingOccurrences(of: " ", with: "\\ ")
                    + " input.plist (in target 'App' from project 'App')\n"
            }
            let text = "Command line invocation:\n \"\(tool.path)\" -scheme App -configuration Release build\nSwiftCompile normal arm64 \(root.path)/Main.swift (in target 'App' from project 'App')\n" + plistTask + issue + ending + "\n"
            try Data(text.utf8).write(to: log)
            return BuildCommandResult(status: failed || statusWithoutErrors ? 65 : 0, output: "", error: "")
        }
        let built = try runner.check(report, operation: ScanOperation())
        try expect(built.buildDiagnostics.recordOrigin == "app_build" && built.buildDiagnostics.execution?.exitCode == 0, "Execution provenance is retained")
        try expect(built.buildDiagnostics.isComplete && built.buildDiagnostics.compilerErrors == 0, "Successful supported log can measure zero")
        let scene = built.buildDiagnostics.targetCoverage.first?.sceneEvidence
        try expect(scene?.platform == "ios" && scene?.plist?.manifestPresent == false,
                   "Scene metadata comes from the matching actual product task, including escaped paths")
        try expect(scene?.snapshotPath.map { fm.fileExists(atPath: $0) } == true
            && scene?.plistPath.map { !fm.fileExists(atPath: $0) } == true,
                   "Retain scene evidence before temporary products are removed")
        let snapshot = try String(contentsOfFile: scene!.snapshotPath!, encoding: .utf8)
        try expect(!snapshot.contains("private permission prose") && !snapshot.contains("DTSDKName"), "Scene snapshot excludes unrelated product plist contents")
        let submission = built.buildDiagnostics.targetCoverage.first?.submissionEvidence?.first
        try expect(submission?.product?.sdkName == "iphoneos27.1" && submission?.product?.xcodeVersion == "27.1.0"
                   && submission?.product?.minimumOSVersion == "15.0" && submission?.invokedXcodeVersion == "Xcode 27.1",
                   "Submission versions retain effective configuration, invoked tool and actual product metadata separately")
        let submissionSnapshot = try String(contentsOfFile: submission!.product!.snapshotPath!, encoding: .utf8)
        try expect(!submissionSnapshot.contains("private permission prose"), "Submission snapshot excludes permission prose")
        try expect(built.directoryOverview.directories.first { $0.path == "." }?.codeLines == report.directoryOverview.directories.first { $0.path == "." }?.codeLines && !built.buildDiagnostics.sourceMatchStatus.contains("历史"), "Build preserves static report and identifies current invocation")
        try expect(fm.fileExists(atPath: built.buildDiagnostics.sourcePath!) && !fm.fileExists(atPath: URL(fileURLWithPath: built.buildDiagnostics.sourcePath!).deletingLastPathComponent().appendingPathComponent("DerivedData").path), "Keep evidence and remove generated build products")
        let object = try JSONSerialization.jsonObject(with: built.jsonData()) as! [String: Any]
        let exported = object["build_diagnostics"] as! [String: Any]
        try expect(object["privacy"] == nil && exported["privacy_sdk_artifacts"] == nil
            && (exported["target_coverage"] as! [[String: Any]]).allSatisfy { $0["privacy_evidence"] == nil },
            "Build output removes all privacy data, including empty SDK and per-target evidence placeholders")
        let execution = exported["execution"] as! [String: Any]
        try expect(exported["record_origin"] as? String == "app_build" && execution["arguments"] != nil && execution["developer_directory"] != nil && execution["started_at"] != nil && execution["ended_at"] != nil, "Export exact invocation and actual timing")
        try expect(exported["has_imported_record"] == nil && exported["has_build_record"] as? Bool == true, "Schema no longer describes records as manual imports")
        ambiguousProduct = true
        let ambiguous = try runner.check(report, operation: ScanOperation())
        try expect(ambiguous.buildDiagnostics.statisticsComplete
            && ambiguous.buildDiagnostics.targetCoverage.first?.sceneEvidence == nil
            && ambiguous.buildDiagnostics.targetCoverage.first?.submissionEvidence?.allSatisfy { $0.product == nil } == true,
            "Two product plist paths for one target remain ambiguous for both Scene and submission, without changing compilation status")
        ambiguousProduct = false
        failed = true
        let failure = try runner.check(report, operation: ScanOperation())
        try expect(failure.buildDiagnostics.compilerErrors == 1 && failure.buildDiagnostics.buildStatus == .compilationFailed && !failure.buildDiagnostics.isComplete, "Failed build preserves collected compiler errors and incomplete scope")
        try expect(failure.buildDiagnostics.targetCoverage.first?.sceneEvidence == nil, "A failed build cannot authenticate a stale generated plist")
        try expect(failure.buildDiagnostics.targetCoverage.first?.submissionEvidence?.allSatisfy { $0.product == nil } == true,
                   "Failed builds retain only effective settings, never authenticate stale product versions")
        failed = false
        statusWithoutErrors = true
        let inconsistent = try runner.check(report, operation: ScanOperation())
        try expect(!inconsistent.buildDiagnostics.isComplete && inconsistent.priorityChecks.first { $0.id == "BUILD-03" }?.status != .notFound, "Nonzero process cannot pass even if text says succeeded")
        statusWithoutErrors = false
        wrongProject = true
        let mismatched = try runner.check(report, operation: ScanOperation())
        try expect(mismatched.buildDiagnostics.targetCoverage.first?.status == .unavailable && mismatched.buildDiagnostics.compilerErrors == nil,
                   "Mismatched project remains unmeasured without building another product")
        wrongProject = false
        schemes = ["Variant B", "Variant A"]
        queried = []
        let variants = try runner.check(report, operation: ScanOperation())
        try expect(variants.buildDiagnostics.buildRecords.count == 2 && variants.buildDiagnostics.statisticsComplete
            && queried == ["Variant A", "Variant B"], "All verified variants are scanned without manual exclusion")
        setupReady = false
        do { _ = try runner.check(report, operation: ScanOperation()); throw Failure.assertion("Incomplete setup must not compile") }
        catch let error as BuildCheckError { try expect(error.needsXcode, "Setup offers Open Xcode") }
        runner.developerDirectories = { [] }
        do { _ = try runner.check(report, operation: ScanOperation()); throw Failure.assertion("CLT alone is insufficient") }
        catch BuildCheckError.missingXcode { }
        print("PASS Xcode build: full Xcode detection / setup / matching target and config / variants / execution evidence / success and failure / export")

        let workspace = root.appendingPathComponent("App.xcworkspace")
        try fm.createDirectory(at: workspace, withIntermediateDirectories: true)
        try Data("<Workspace><Group location='group:'><FileRef location='group:App.xcodeproj'/></Group></Workspace>".utf8)
            .write(to: workspace.appendingPathComponent("contents.xcworkspacedata"))
        let other = root.appendingPathComponent("Other.xcworkspace")
        try fm.createDirectory(at: other, withIntermediateDirectories: true)
        try Data("<Workspace><FileRef location='group:Other.xcodeproj'/></Workspace>".utf8)
            .write(to: other.appendingPathComponent("contents.xcworkspacedata"))
        let containers = try XcodeBuildRunner.containers(for: project, root: root, operation: ScanOperation())
        try expect(containers.map { $0.resolvingSymlinksInPath().path } == [workspace.resolvingSymlinksInPath().path], "Prefer only workspaces explicitly referencing selected project: \(containers.map(\.path))")
        runner.developerDirectories = { [developer] }
        setupReady = true
        schemes = ["App"]
        report.context.selectedContainer = project.path
        queriedContainers = []
        _ = try runner.check(report, operation: ScanOperation())
        try expect(queriedContainers == [project.path], "Explicit project selection must not switch to a neighboring workspace")
        report.context.selectedContainer = workspace.path
        queriedContainers = []
        let selectedWorkspace = try runner.check(report, operation: ScanOperation())
        try expect(queriedContainers == [workspace.path]
                   && selectedWorkspace.buildDiagnostics.execution?.arguments.prefix(2) == ["-workspace", workspace.path],
                   "The selected workspace must be queried and passed to the actual build")
        report.context.containerCoverageIssues = ["Missing.xcodeproj · fixture coverage gap"]
        let incompleteWorkspace = try runner.check(report, operation: ScanOperation())
        try expect(!incompleteWorkspace.buildDiagnostics.statisticsComplete
                   && incompleteWorkspace.buildDiagnostics.unavailableReason != nil
                   && incompleteWorkspace.priorityChecks.first { $0.id == "BUILD-03" }?.status != .notFound,
                   "A missing workspace reference must not turn a partial build into a complete zero-problem result")
        let macDestination = try XcodeBuildRunner.destination(["SDKROOT": "/SDK/MacOSX27.sdk"])
        try expect(macDestination == "platform=macOS", "macOS destination")
        print("PASS Xcode build: workspace references / nested groups / resolved SDK destinations")

        let env = ProcessInfo.processInfo.environment
        let literal = "$(touch should-not-exist); `echo unexpected` with spaces"
        let echo = try LocalBuildCommand.run(URL(fileURLWithPath: "/bin/echo"), [literal], root, env, nil, ScanOperation(), 5)
        try expect(echo.status == 0 && echo.output == literal + "\n" && !fm.fileExists(atPath: root.appendingPathComponent("should-not-exist").path), "Arguments never pass through a shell")
        let channels = try LocalBuildCommand.run(URL(fileURLWithPath: "/bin/sh"), ["-c", "pwd; echo diagnostic >&2; exit 7"], root, env, nil, ScanOperation(), 5)
        try expect(channels.status == 7 && URL(fileURLWithPath: channels.output.trimmingCharacters(in: .whitespacesAndNewlines)).resolvingSymlinksInPath().path == root.resolvingSymlinksInPath().path && channels.error == "diagnostic\n", "Correct cwd, exit status and separate query channels")
        let operation = ScanOperation()
        let childFile = root.appendingPathComponent("child.pid")
        let worker = Task.detached {
            try LocalBuildCommand.run(URL(fileURLWithPath: "/bin/sh"), ["-c", "sleep 30 & echo $! > child.pid; wait"], root, env, nil, operation, 10)
        }
        for _ in 0..<100 {
            if fm.fileExists(atPath: childFile.path) { break }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        let pid = Int32(try String(contentsOf: childFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines))!
        operation.cancel()
        do { _ = try await worker.value; throw Failure.assertion("Cancellation must throw") } catch is CancellationError { }
        for _ in 0..<50 {
            if kill(pid, 0) != 0 { break }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        try expect(kill(pid, 0) == -1 && errno == ESRCH, "Cancellation terminates child processes too")
        do {
            _ = try LocalBuildCommand.run(URL(fileURLWithPath: "/bin/sleep"), ["5"], root, env, nil, ScanOperation(), 0.1)
            throw Failure.assertion("Timeout must stop command")
        } catch BuildCheckError.command { }
        print("PASS build process: literal argv / working directory / stderr isolation / exit status / cancellation including children / timeout")

        if let path = env["HEALTHSCAN_XCODE_SMOKE_PROJECT"] {
            let source = URL(fileURLWithPath: path)
            var real = XcodeBuildRunner()
            real.recordsDirectory = root.appendingPathComponent("real-build")
            let realRunner = real
            var integrated = ScanWorkflowServices()
            integrated.build = { report, operation in try realRunner.check(report, operation: operation) }
            let request = ScanRequest(root: source, configuration: "Debug")
            let checked = try await integrated.scan(request, operation: ScanOperation())
            try expect(checked.buildDiagnostics.execution?.exitCode == 0 && checked.buildDiagnostics.compilerErrors == 0, "Real automatic Xcode build succeeds through integrated scan")
            try expect(checked.directoryOverview.directories.first?.compilerErrors == 0 && checked.priorityChecks.count == 4 && !checked.riskSummary.isEmpty, "Real final report merges overview, build and all risk checks")
            if env["HEALTHSCAN_SCENE_SMOKE_EXPECTED"] == "uikit" {
                let rows = checked.priorityChecks.first { $0.id == "SCENE-01" }?.targetResults ?? []
                try expect(rows.count == 1 && rows[0].result.lifecycle?.sceneState == .present
                    && rows[0].result.lifecycle?.enabledState == .present
                    && rows[0].result.lifecycle?.configurationSource == LifecycleScanner.message("source.generated"),
                           "Real UIKit source and generated product evidence survive the integrated scan merge")
            }
            print("PASS real Xcode build: " + checked.buildDiagnostics.buildStatus.title + " / compiler warnings " + String(checked.buildDiagnostics.compilerWarnings ?? -1))
        }
    }
}
