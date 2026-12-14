import Foundation

enum BuildSettingsFailureChecks {
    enum Failure: Error { case assertion(String) }
    static func run() throws {
        func expect(_ value: @autoclosure () -> Bool, _ message: String) throws {
            if !value() { throw Failure.assertion(message) }
        }
        let root = URL(fileURLWithPath: "/project")
        let names = ["Legacy", "LegacyTests"]
        let coverage = names.map {
            TargetBuildCoverage(id: "Legacy.xcodeproj/project.pbxproj#" + $0, projectFile: "Legacy.xcodeproj/project.pbxproj",
                target: $0, configuration: "Release", status: .failed, reason: "Build settings rejected", recordIDs: ["B1", "B2"])
        }
        var body = ""
        for (name, version) in zip(names, ["5.0", "5.1"]) {
            let suffix = " (in target '\(name)' from project 'Legacy')\n"
            body += "/project/Legacy.xcodeproj: error: The iOS deployment target 'IPHONEOS_DEPLOYMENT_TARGET' is set to \(version), but the range of supported deployment target versions is 15.0 to 27.1.x." + suffix
            body += "error: The armv7 architecture is deprecated. You should update your ARCHS build setting to remove the armv7 architecture." + suffix
            body += "warning: None of the architectures in ARCHS (armv7) are valid. Consider setting ARCHS to $(ARCHS_STANDARD)." + suffix
        }
        body += "warning: Run script build phase 'Run Script' will be run during every build because it does not specify any outputs. (in target 'LegacyTests' from project 'Legacy')\n"
        let invocation = "Command line invocation:\n /usr/bin/xcodebuild -project /project/Legacy.xcodeproj -configuration Release -jobs 1 build\n"
        let first = try BuildLogParser.parse(invocation + body + "** BUILD FAILED **\n", sourcePath: "app.log", projectRoot: root)
        let second = try BuildLogParser.parse(invocation + "warning: Building targets in manual order is deprecated - check project settings\n" + body + "** BUILD FAILED **\n", sourcePath: "tests.log", projectRoot: root)
        try expect(first.totalErrors == 4 && first.compilerErrors == nil && first.compilerWarnings == nil,
                   "A build stopped before source compilation must not claim zero compiler diagnostics")
        try expect(first.unknownPhaseErrors == 0 && first.phaseCounts.first { $0.phase == .buildSystem }?.errors == 4,
                   "Deployment target and deprecated architecture failures are build-system errors")
        let build = try BuildDiagnostics.merging([first, second], coverage: coverage, projectRoot: root, operation: ScanOperation())
        try expect(build.totalErrors == 4 && build.totalWarnings == 4 && build.compilerErrors == nil && build.compilerWarnings == nil,
                   "Dedup repeated settings failures by explicit project/target, retaining separate targets and the manual-order warning")
        try expect(build.buildErrorSummary.contains("4 处构建错误") && build.buildErrorSummary.contains("构建提前停止")
            && build.compilerErrorSummary.contains("未测量") && !build.statisticsComplete,
                   "Overview headline exposes actual build failures; compiler counts stay unmeasured")
        let arch = build.diagnostics.filter { $0.level == "error" && $0.message.contains("armv7") }
        try expect(arch.count == 2 && arch.allSatisfy { $0.rawOccurrences == 2 && $0.origins.count == 2 },
                   "Same settings error from different targets remains separate, repeat invocation evidence stays attached")
        var unmeasured = DirectoryOverview(directories: [DirectoryOverviewRow(path: ".", fileCount: 0, codeLines: 0)])
        unmeasured = unmeasured.merging(build, project: root.path)
        try expect(unmeasured.directories.first?.compilerErrors == nil && unmeasured.directories.first?.compilerWarnings == nil,
                   "Existing compiler table cells show unmeasured after preflight failure")
        let encoder = JSONEncoder(); encoder.keyEncodingStrategy = .convertToSnakeCase
        let json = try JSONSerialization.jsonObject(with: encoder.encode(build)) as! [String: Any]
        try expect(json["compiler_errors"] is NSNull && json["compiler_warnings"] is NSNull && json["total_errors"] as? Int == 4
            && (json["build_error_summary"] as? String)?.contains("4 处构建错误") == true,
                   "Export preserves null compiler counts and the actual build-error summary")
        let env = ProcessInfo.processInfo.environment
        if let directory = env["HEALTHSCAN_DIAGNOSTIC_LOG_DIRECTORY"], let project = env["HEALTHSCAN_DIAGNOSTIC_PROJECT"] {
            // Forensic replay reads existing evidence only; it never invokes Xcode or project scripts.
            let source = URL(fileURLWithPath: project)
            let context = try ProjectContextBuilder.build(ScanRequest(root: source))
            let logs = try FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: directory), includingPropertiesForKeys: nil)
                .map { $0.appendingPathComponent("build.log") }.filter { FileManager.default.fileExists(atPath: $0.path) }.sorted { $0.path < $1.path }
            let records = try logs.map { try BuildLogParser.read(at: $0, projectRoot: source) }
            let states = context.summary.targets.map {
                TargetBuildCoverage(id: $0.id, projectFile: $0.projectFile, target: $0.name,
                    configuration: "Release", status: .failed, reason: "Existing build failed before source compilation")
            }
            let replay = try BuildDiagnostics.merging(records, coverage: states, projectRoot: source, operation: ScanOperation())
            try expect(replay.totalErrors == 4 && replay.totalWarnings == 4 && replay.compilerErrors == nil && replay.compilerWarnings == nil,
                       "Original two-target evidence replays as four distinct build errors/four warnings, with unmeasured compiler counts")
            if let output = env["HEALTHSCAN_DIAGNOSTIC_REPORT"] {
                try encoder.encode(replay).write(to: URL(fileURLWithPath: output))
            }
            print("PASS original build evidence replay: 4 build errors / 4 build warnings / source compilation unmeasured")
        }
        print("PASS settings failures: pre-compiler stop / phase classification / repeated target settings dedup / visible blockers / null compiler table and export")
    }
}
