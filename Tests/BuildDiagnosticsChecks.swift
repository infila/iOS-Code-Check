import Foundation

struct BuildDiagnosticsChecks {
    enum Failure: Error { case assertion(String) }
    static func run() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("healthscan-diagnostics-" + UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        func expect(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
            if try condition() == false { throw Failure.assertion(message) }
        }
        let invocation = "Command line invocation:\n    /Applications/Xcode.app/Contents/Developer/usr/bin/xcodebuild -scheme \"My App\" -configuration Release -destination 'platform=iOS Simulator' build\n"
        let complete = invocation + """
        Xcode 27.1
        Build started at 2026-11-11T09:30:00-08:00
        SwiftCompile normal arm64 /project/Sources/A.swift (in target 'App' from project 'Product')
            /usr/bin/swiftc -module-name MainModule -warnings-as-errors -target arm64-apple-ios27.1-simulator -sdk /SDK/iPhoneSimulator27.1.sdk /project/Sources/A.swift
        /project/Sources/A.swift:10:2: warning: unused    value (in target 'App' from project 'Product')
        /project/Sources/A.swift:10:2: note: extra explanation
           10 | SECRET_SOURCE_BODY
              | warning: rendered duplicate
        SwiftCompile normal x86_64 /project/Sources/A.swift (in target 'App' from project 'Product')
            /usr/bin/swiftc -module-name MainModule -target x86_64-apple-ios27.1-simulator /project/Sources/A.swift
        /project/Sources/A.swift:10:2: warning: unused value (in target 'App' from project 'Product')
        /project/Sources/A.swift:12:3: error: broken call (in target 'App' from project 'Product')
        /project/Sources/A.swift:12:3: error: different message (in target 'App' from project 'Product')
        /project/Sources/A.swift:14:4: error: old API [-Werror,-Wdeprecated-declarations] (in target 'App' from project 'Product')
        /project/Sources/A.swift:15:1: fatal error: missing input (in target 'App' from project 'Product')
        /project/Sources/A.swift:10:2: error: unused value (in target 'App' from project 'Product')
        SwiftCompile normal arm64 /project/Sources/A.swift (in target 'Extension' from project 'Product')
            /usr/bin/swiftc -module-name ExtensionModule /project/Sources/A.swift
        /project/Sources/A.swift:10:2: warning: unused value (in target 'Extension' from project 'Product')
        Ld /tmp/App normal arm64 (in target 'App' from project 'Product')
        Undefined symbols for architecture arm64:
          "_MissingSymbol", referenced from:
        ld: symbol(s) not found for architecture arm64
        clang: error: linker command failed with exit code 1 (use -v to see invocation)
        ld: warning: duplicate library (in target 'App' from project 'Product')
        Ld /tmp/App normal x86_64 (in target 'App' from project 'Product')
        ld: warning: duplicate library (in target 'App' from project 'Product')
        CompileAssetCatalog /project/Images.xcassets (in target 'App' from project 'Product')
        /project/Images.xcassets: error: missing icon (in target 'App' from project 'Product')
        PhaseScriptExecution Validate /tmp/Script.sh (in target 'App' from project 'Product')
        warning: script problem (in target 'App' from project 'Product')
        CodeSign /tmp/App.app (in target 'App' from project 'Product')
        error: Signing for App requires a development team (in target 'App' from project 'Product')
        ResolvePackageDependencies (in target 'App' from project 'Product')
        error: package graph unavailable (in target 'App' from project 'Product')
        2026-11-11 09:31:00.000 appintentsmetadataprocessor[123:456] warning: metadata unavailable
        ** BUILD FAILED **
        The following build commands failed:
            SwiftCompile normal arm64 (in target 'App' from project 'Product')
        (1 failure)
        """
        let parsed = try BuildLogParser.parse(complete, sourcePath: "/logs/build.log", projectRoot: URL(fileURLWithPath: "/project"))
        try expect(parsed.isComplete, "Framed supported log should parse completely: \(parsed.completenessIssues)")
        try expect(parsed.buildStatus == .failed, "Record actual failure")
        try expect(parsed.compilerErrors == 5 && parsed.compilerWarnings == 2, "Compiler subset counts: \(String(describing: parsed.compilerErrors)) / \(String(describing: parsed.compilerWarnings))")
        try expect(parsed.totalErrors == 9 && parsed.totalWarnings == 5, "All stages count exactly once: \(String(describing: parsed.totalErrors)) / \(String(describing: parsed.totalWarnings))")
        let repeated = parsed.diagnostics.first { $0.message == "unused value" && $0.level == "warning" && $0.target == "App" }!
        try expect(repeated.rawOccurrences == 2 && repeated.architectures == ["arm64", "x86_64"], "Merge architecture duplicates and retain raw occurrences")
        try expect(repeated.sourceReferences.count == 2 && repeated.logLines.count == 2 && repeated.file == "Sources/A.swift", "Preserve relative location and source evidence")
        try expect(parsed.diagnostics.contains { $0.message == "unused value" && $0.target == "Extension" }, "Different targets stay distinct")
        try expect(parsed.diagnostics.filter { $0.file == "Sources/A.swift" && $0.line == 12 }.count == 2, "Different messages at one position stay distinct")
        try expect(parsed.diagnostics.filter { $0.wasWarningPromoted == true }.count == 1 && parsed.warningsAsErrorsEnabled == true, "Only explicit promotion evidence marks the individual diagnostic")
        try expect(parsed.scheme == "My App" && parsed.configuration == "Release" && parsed.sdkVersion == "27.1", "Parse quoted metadata without execution")
        try expect(parsed.buildTime == "2026-11-11T09:30:00-08:00" && parsed.xcodeVersion == "27.1", "Read explicit metadata only")
        try expect(parsed.phaseCounts.reduce(0) { $0 + $1.errors } == parsed.totalErrors, "Stage errors must sum to total")
        try expect(parsed.phaseCounts.reduce(0) { $0 + $1.warnings } == parsed.totalWarnings, "Stage warnings must sum to total")
        for breakdown in parsed.breakdowns {
            try expect(breakdown.groups.reduce(0) { $0 + $1.count } == breakdown.total, "Every location dimension must reconcile, including unknowns")
            try expect(breakdown.total == (breakdown.level == "error" ? 9 : 5), "Independent error/warning denominators")
        }
        try expect(parsed.breakdowns.contains { $0.groups.contains { $0.name == "未定位到源码的错误与警告" } }, "Keep diagnostics without source positions")
        print("PASS build diagnostics: phases / dedup / multiple architectures / promotion / metadata / aggregates")

        let success = try BuildLogParser.parse(invocation + "** BUILD SUCCEEDED **\n", sourcePath: "success.log", projectRoot: root)
        try expect(success.isComplete && success.totalErrors == 0 && success.compilerWarnings == 0, "Complete zero is a measured result")
        try expect(success.buildMode == "未知" && success.buildTime == nil && success.sourceRevision == nil, "Never infer full rebuild, date, or source state")
        let fragment = try BuildLogParser.parse("/project/A.swift:1:2: error: broken\n", sourcePath: "fragment.log", projectRoot: root)
        try expect(!fragment.isComplete && fragment.totalErrors == 1 && fragment.compilerErrors == nil && fragment.unknownPhaseErrors == 1, "Unknown phase must not masquerade as compiler error")
        let arbitrary = try BuildLogParser.parse("plain output with no build record", sourcePath: "plain.txt", projectRoot: root)
        try expect(arbitrary.totalErrors == nil && arbitrary.compilerWarnings == nil, "Unrecognized input is unmeasured, not zero")
        let cancelled = try BuildLogParser.parse(invocation + "** BUILD INTERRUPTED **\n", sourcePath: "cancel.log", projectRoot: root)
        try expect(cancelled.buildStatus == .cancelled && !cancelled.isComplete, "Cancelled builds retain partial scope")
        let truncated = try BuildLogParser.parse(invocation + "[output truncated]\n** BUILD SUCCEEDED **\n", sourcePath: "truncated.log", projectRoot: root)
        try expect(!truncated.isComplete, "Success marker cannot hide truncation")
        let malformed = try BuildLogParser.parse(invocation + "build-tool WARNING: unsupported diagnostic\n** BUILD SUCCEEDED **\n", sourcePath: "unsupported.log", projectRoot: root)
        try expect(!malformed.isComplete && !malformed.unparsedDiagnosticLines.isEmpty, "Do not silently drop unknown diagnostic formats")
        let decorated = try BuildLogParser.parse(invocation.replacingOccurrences(of: "\n", with: "\r\n") + "\u{001B}[33mld: warning: demo\u{001B}[0m\r\n** BUILD SUCCEEDED **\r\n", sourcePath: "ansi.log", projectRoot: root)
        try expect(decorated.totalWarnings == 1 && decorated.diagnostics.first?.phase == .linking, "ANSI and CRLF normalization")
        let archive = try BuildLogParser.parse(invocation + "** ARCHIVE SUCCEEDED **\n", sourcePath: "archive.log", projectRoot: root)
        try expect(archive.isComplete && archive.buildStatus == .succeeded, "Archive build boundary")
        do {
            _ = try BuildLogParser.parse(invocation + "Test Case '-[Tests testOne]' started.\n/project/Test.swift:1:1: error: assertion failed\n** TEST FAILED **\n", sourcePath: "test.log", projectRoot: root)
            throw Failure.assertion("Do not count test assertions as compiler errors")
        } catch BuildLogParser.LogError.testOutput { }
        print("PASS build diagnostics: zero / unknown / partial / cancelled / truncated / unsupported / ANSI")

        do {
            _ = try BuildLogParser.parse(invocation + "** BUILD SUCCEEDED **\n" + invocation + "** BUILD SUCCEEDED **\n", sourcePath: "two.log", projectRoot: root)
            throw Failure.assertion("Must reject concatenated builds")
        } catch BuildLogParser.LogError.multipleBuilds { }
        do {
            _ = try BuildLogParser.parse(invocation + "** BUILD SUCCEEDED **\n/project/B.swift:3:1: error: another build\n", sourcePath: "after.log", projectRoot: root)
            throw Failure.assertion("Diagnostics after end require separate capture")
        } catch BuildLogParser.LogError.multipleBuilds { }
        let ambiguous = try BuildLogParser.parse(invocation + """
        SwiftCompile normal arm64 /project/Shared.swift (in target 'App' from project 'P')
        SwiftCompile normal arm64 /project/Shared.swift (in target 'Extension' from project 'P')
        /project/Shared.swift:1:2: error: broken
        /project/Shared.swift:1:2: error: broken
        ** BUILD FAILED **
        """, sourcePath: "parallel.log", projectRoot: root)
        try expect(ambiguous.diagnostics.first?.target == nil && ambiguous.compilerErrors == 2 && !ambiguous.isComplete, "Ambiguous shared source must not inherit last target")
        try expect(ambiguous.diagnostics.first?.architectures.isEmpty == true, "Do not invent affected architecture from an ambiguous task")
        print("PASS build diagnostics: separate builds / conservative parallel attribution")

        let projectNames = try BuildLogParser.parse(invocation + """
        SwiftCompile normal arm64 /project/A.swift (in target 'App' from project 'One')
        /project/A.swift:1:1: error: same (in target 'App' from project 'One')
        SwiftCompile normal arm64 /project/A.swift (in target 'App' from project 'Two')
        /project/A.swift:1:1: error: same (in target 'App' from project 'Two')
        ** BUILD FAILED **
        """, sourcePath: "projects.log", projectRoot: root)
        try expect(projectNames.compilerErrors == 2 && projectNames.targets.count == 2, "Equal target names in different projects are distinct")
        let echoes = try BuildLogParser.parse(invocation + """
        SwiftCompile normal arm64 /project/A.swift (in target 'App' from project 'P')
        echo "error: not a diagnostic"
        /bin/sh -c 'echo "warning: not a diagnostic"'
        error: emit-module command failed with exit code 1
        /project/A.swift:1:1: error: message containing : note: stays an error (in target 'App' from project 'P')
        ** BUILD FAILED **
        """, sourcePath: "echo.log", projectRoot: root)
        try expect(echoes.totalErrors == 1 && echoes.totalWarnings == 0, "Ignore echoes and failure summaries; do not discard diagnostic messages mentioning notes")
        print("PASS build diagnostics: same target across projects / command echoes / failure summaries")

        var many = invocation
        for index in 1...7 {
            many += "SwiftCompile normal arm64 /project/F\(index).swift (in target 'T\(index)' from project 'P')\n"
            for line in 1...index { many += "/project/F\(index).swift:\(line):1: warning: item \(index) (in target 'T\(index)' from project 'P')\n" }
        }
        many += "** BUILD SUCCEEDED **\n"
        let ranked = try BuildLogParser.parse(many, sourcePath: "ranked.log", projectRoot: URL(fileURLWithPath: "/project"))
        let fileGroups = ranked.breakdowns.first { $0.dimension == "file" && $0.level == "warning" }!.groups
        try expect(fileGroups.count == 7 && fileGroups.prefix(5).map(\.count) == [7, 6, 5, 4, 3], "Top five ordering with full list retained")
        let original = try Scanner.scanProject(at: root)
        let log = root.appendingPathComponent("import.log")
        try Data(complete.utf8).write(to: log)
        let imported = try Scanner.attachingBuildLog(at: log, into: original)
        let json = try JSONSerialization.jsonObject(with: imported.jsonData()) as! [String: Any]
        let buildJSON = json["build_diagnostics"] as! [String: Any]
        try expect((buildJSON["total_errors"] as? Int) == 9 && buildJSON["phase_counts"] != nil && buildJSON["breakdowns"] != nil, "Export all counts and aggregates")
        try expect(buildJSON["source_revision"] is NSNull && buildJSON["source_sha256"] as? String != nil, "Unknown source state and immutable evidence hash")
        try expect(!String(decoding: try imported.jsonData(), as: UTF8.self).contains("SECRET_SOURCE_BODY"), "Do not export source context")
        try expect(imported.priorityChecks.count == 4 && imported.priorityChecks.filter { $0.group != .buildDiagnostics } == original.priorityChecks.filter { $0.group != .buildDiagnostics }, "Only replace BUILD-03")
        let unavailable = Scanner.unavailableBuild(BuildCheckError.missingXcode, in: imported)
        try expect(unavailable.buildDiagnostics.totalErrors == nil
            && unavailable.directoryOverview.directories.allSatisfy { $0.compilerErrors == nil && $0.compilerWarnings == nil && $0.warnings == nil }
            && unavailable.priorityChecks.count == 4
            && unavailable.priorityChecks.filter { $0.group != .buildDiagnostics } == original.priorityChecks.filter { $0.group != .buildDiagnostics },
            "An unavailable build clears stale measured counts in the report and directory table, preserving static checks")
        try Data((invocation + "** BUILD SUCCEEDED **\n").utf8).write(to: log)
        let replaced = try Scanner.attachingBuildLog(at: log, into: imported)
        try expect(replaced.buildDiagnostics.totalErrors == 0 && replaced.buildDiagnostics.rawDiagnosticOccurrences == 0, "Replace, never sum separate builds")
        try Data((invocation + "** BUILD SUCCEEDED **\n").utf16Data).write(to: log)
        let utf16 = try BuildLogParser.read(at: log, projectRoot: root)
        try expect(utf16.totalErrors == 0, "BOM UTF-16 import")
        try (Data([0xEF, 0xBB, 0xBF]) + Data((invocation + "** BUILD SUCCEEDED **\n").utf8)).write(to: log)
        let utf8BOM = try BuildLogParser.read(at: log, projectRoot: root)
        try expect(utf8BOM.isComplete && utf8BOM.totalErrors == 0, "UTF-8 BOM must not hide the invocation boundary")
        let sparse = root.appendingPathComponent("large.log")
        _ = fm.createFile(atPath: sparse.path, contents: nil)
        let handle = try FileHandle(forWritingTo: sparse)
        try handle.truncate(atOffset: 64 * 1024 * 1024 + 1)
        try handle.close()
        do {
            _ = try BuildLogParser.read(at: sparse, projectRoot: root)
            throw Failure.assertion("Oversize input must fail explicitly")
        } catch BuildLogParser.LogError.tooLarge { }
        print("PASS build diagnostics: top five / JSON / source privacy / replacement / UTF-16 / size bound")
    }
}

private extension String {
    var utf16Data: Data { data(using: .utf16)! }
}
