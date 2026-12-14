import Foundation

enum ReportOverviewChecks {
    enum Failure: Error { case assertion(String) }
    static func run() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("healthscan-overview-" + UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        func expect(_ value: @autoclosure () -> Bool, _ message: String) throws {
            if !value() { throw Failure.assertion(message) }
        }
        func write(_ file: String, _ text: String) throws {
            let url = root.appendingPathComponent(file)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        try write("README.md", "fixture\n")
        try write("Sources/A.swift", "let view: UIWebView?\nlet a = 1\n")
        try write("Sources/Nested/B.cpp", "int b;\n")
        try write("Pods/P.swift", "let p = 1\n")
        try write("Assets.xcassets/Icon.imageset/image.png", "fixture resource")
        try write("OtherResource.txt", "invalid plist")
        try write("Archive/Old.swift", "ignored\n")
        try write("DerivedData/Cache.swift", "ignored\n")
        try Data([0xff, 0xfe]).write(to: root.appendingPathComponent("Sources/Broken.swift"))
        try fm.createDirectory(at: root.appendingPathComponent("Empty"), withIntermediateDirectories: true)
        var report = try Scanner.scanProject(at: root)
        func row(_ path: String, in overview: DirectoryOverview) -> DirectoryOverviewRow? { overview.directories.first { $0.path == path } }
        let overview = report.directoryOverview
        try expect(row(".", in: overview)?.fileCount == 7 && row(".", in: overview)?.codeLines == 4, "Inventory includes resource files and dependency/C++ lines, excludes archive/cache")
        try expect(row("Sources", in: overview)?.fileCount == 3 && row("Sources", in: overview)?.codeLines == 3 && row("Sources", in: overview)?.unreadableCodeFiles == 1, "Directory totals roll up descendants and preserve unreadable source gap")
        try expect(row("Sources/Nested", in: overview)?.fileCount == 1 && row("Empty", in: overview) == nil,
            "Nested code directories survive while measured empty directories are skipped")
        try expect(row("Assets.xcassets", in: overview) == nil && row("Assets.xcassets/Icon.imageset", in: overview) == nil,
            "Resource-only directories are skipped after their files contribute to ancestor totals")
        try expect(row(".", in: overview)?.compilerErrors == nil && row(".", in: overview)?.warnings == nil, "No build means unmeasured per-directory diagnostics")
        try expect(row("Sources", in: overview)?.codeLinesText == "读取失败"
            && row(".", in: overview)?.codeLinesText == "读取失败",
            "Unreadable source replaces partial line counts in its directory and ancestors")
        try expect(row("Sources/Nested", in: overview)?.codeLinesText == "1"
            && overview.displayedDirectories.allSatisfy { $0.codeLines != 0 || $0.unreadableCodeFiles > 0 },
            "The final table has readable nonzero counts or explicit read failures")
        var missingContent = try ProjectContextBuilder.build(ScanRequest(root: root))
        missingContent.contents.removeValue(forKey: "Sources/A.swift")
        let missingOverview = try DirectoryOverview.scan(missingContent)
        try expect(row("Sources", in: missingOverview)?.unreadableCodeFiles == 2
            && row("Sources", in: missingOverview)?.codeLinesText == "读取失败",
            "Missing file content and invalid UTF-8 both surface as a failed code-line read")
        let json = try JSONSerialization.jsonObject(with: report.jsonData()) as! [String: Any]
        let exportedRows = (json["directory_overview"] as! [String: Any])["directories"] as! [[String: Any]]
        try expect(!exportedRows.contains { ["Empty", "Assets.xcassets", "Assets.xcassets/Icon.imageset"].contains($0["path"] as? String ?? "") },
            "Zero-line directory records are absent from exported statistics as well as the table")
        try expect(exportedRows.allSatisfy { $0["compiler_errors"] is NSNull && $0["compiler_warnings"] is NSNull && $0["warnings"] is NSNull }, "Unmeasured overview counts export explicit nulls")
        print("PASS overview: all file types / asset inventory / nested rollups / dependency and C++ code / empty directories / unreadable source / exclusions / null export")

        try write("Languages/Mixed/A.m", String(repeating: "// objc\n", count: 360))
        try write("Languages/Mixed/A.mm", "// objc++\n")
        try write("Languages/Mixed/A.h", "// header\n")
        try write("Languages/Mixed/B.swift", String(repeating: "// swift\n", count: 638))
        try write("Languages/Mixed/C.cpp", "// excluded from language shares\n")
        try write("Thirds/A.m", "// objc\n")
        try write("Thirds/B.swift", "// swift\n// swift\n")
        let languageReport = try Scanner.scanProject(at: root)
        let languageOverview = languageReport.directoryOverview
        try expect(row("Languages/Mixed", in: languageOverview)?.languageShareText == "36.2%/63.8%"
            && row("Languages", in: languageOverview)?.languageShareText == "36.2%/63.8%", "Language shares use line counts, include m/mm/h and descendants, and exclude C++")
        try expect(row("Languages", in: languageOverview)?.codeLines == 1001, "Total code lines still include C++")
        try expect(row("Thirds", in: languageOverview)?.languageShareText == "33.3%/66.7%", "Each share rounds to one decimal")
        try expect(row("Pods", in: languageOverview)?.languageShareText == "0.0%/100.0%", "Directory language shares include dependency sources and trailing decimal zero")
        try expect(row(".", in: languageOverview)?.languageShareText == "—"
            && row("Sources", in: languageOverview)?.languageShareText == "—", "Unreadable language files keep affected directory and ancestor shares unknown")
        try expect(row("Empty", in: languageOverview) == nil
            && row("Sources/Nested", in: languageOverview)?.languageShareText == "—", "Zero-line directories stay absent and C++-only directories have no ObjC/Swift share")
        let languageJSON = try JSONSerialization.jsonObject(with: languageReport.jsonData()) as! [String: Any]
        let languageRows = (languageJSON["directory_overview"] as! [String: Any])["directories"] as! [[String: Any]]
        let mixedJSON = languageRows.first { $0["path"] as? String == "Languages/Mixed" }!
        try expect(mixedJSON["objc_lines"] as? Int == 362 && mixedJSON["swift_lines"] as? Int == 638, "Export preserves the language counts used by the displayed shares")
        try expect(languageRows.first { $0["path"] as? String == "." }?["swift_lines"] is NSNull, "Unreadable language totals export null")
        print("PASS language shares: line-based percentages / one decimal / nested rollups / m-mm-h / dependencies / C++ exclusion / empty and unreadable sources / JSON counts")

        var zeroContext = try ProjectContextBuilder.build(ScanRequest(root: root))
        zeroContext.files = ["Parent/Nested/Code.swift", "Parent/Empty/Empty.swift", "Failure/Broken.swift", "Resources/icon.png"]
        zeroContext.contents = ["Parent/Nested/Code.swift": Data("let value = 1\n".utf8),
            "Parent/Empty/Empty.swift": Data(), "Failure/Broken.swift": Data([0xFF])]
        zeroContext.directoryInventory = [DirectoryInventory(path: ".", directFileCount: 0),
            DirectoryInventory(path: "Parent", directFileCount: 0), DirectoryInventory(path: "Parent/Nested", directFileCount: 1),
            DirectoryInventory(path: "Parent/Empty", directFileCount: 1), DirectoryInventory(path: "Failure", directFileCount: 1),
            DirectoryInventory(path: "Resources", directFileCount: 1)]
        let zeroOverview = try DirectoryOverview.scan(zeroContext)
        try expect(row("Parent", in: zeroOverview)?.codeLines == 1 && row("Parent", in: zeroOverview)?.fileCount == 2
            && row("Parent/Empty", in: zeroOverview) == nil && row("Resources", in: zeroOverview) == nil,
            "Filtering happens after nested code and all ordinary file counts have rolled up")
        try expect(row("Failure", in: zeroOverview)?.codeLines == 0 && row("Failure", in: zeroOverview)?.codeLinesText == "读取失败",
            "A zero collected lower bound with unreadable code is retained instead of mistaken for a measured zero")
        let unknown = DirectoryOverview(directories: [DirectoryOverviewRow(path: "Unknown", fileCount: nil, codeLines: nil)])
        try expect(unknown.displayedDirectories.count == 1, "Unknown code-line counts are not filtered as zero")
        let zeroLog = """
        SwiftCompile normal arm64 \(root.path)/Parent/Empty/Empty.swift (in target 'App' from project 'App')
        \(root.path)/Parent/Empty/Empty.swift:1:1: warning: diagnostic in a filtered directory (in target 'App' from project 'App')
        ** BUILD SUCCEEDED **
        """
        let zeroBuild = try BuildLogParser.parse(zeroLog, sourcePath: "zero.log", projectRoot: root)
        let zeroMerged = zeroOverview.merging(zeroBuild, project: root.path)
        try expect(row("Parent/Empty", in: zeroMerged) == nil && row("Parent", in: zeroMerged)?.compilerWarnings == 1
            && row(".", in: zeroMerged)?.compilerWarnings == 1 && row("@outside", in: zeroMerged)?.compilerWarnings == 1,
            "Filtered directory diagnostics still reach retained ancestors, totals and the complete export group")
        zeroContext.files = ["Empty.swift", "Resources/icon.png"]
        zeroContext.contents = ["Empty.swift": Data()]; zeroContext.directoryInventory = []
        let onlyZero = try DirectoryOverview.scan(zeroContext)
        let onlyZeroMerged = onlyZero.merging(zeroBuild, project: root.path)
        try expect(onlyZero.directories.isEmpty && onlyZeroMerged.displayedDirectories.isEmpty
            && row("@outside", in: onlyZeroMerged)?.compilerWarnings == 1,
            "An entirely zero-line project has no directory entries while its diagnostics remain exportable")
        print("PASS zero-line filtering: post-rollup / resources and empty sources / unreadable lower bounds / unknown counts / ancestor diagnostics / all-zero project")

        let text = """
        Command line invocation:
         /usr/bin/xcodebuild -scheme App -configuration Release build
        SwiftCompile normal arm64 \(root.path)/Sources/A.swift (in target 'App' from project 'App')
        \(root.path)/Sources/A.swift:1:1: error: first failure (in target 'App' from project 'App')
        \(root.path)/Sources/A.swift:2:1: warning: first warning (in target 'App' from project 'App')
        SwiftCompile normal x86_64 \(root.path)/Sources/A.swift (in target 'App' from project 'App')
        \(root.path)/Sources/A.swift:1:1: error: first failure (in target 'App' from project 'App')
        SwiftCompile normal arm64 /external/Other.swift (in target 'App' from project 'App')
        /external/Other.swift:5:1: error: outside failure (in target 'App' from project 'App')
        swiftc: error: location-free failure
        ld: warning: location-free warning
        ** BUILD FAILED **
        """
        let build = try BuildLogParser.parse(text, sourcePath: "fixture.log", projectRoot: root)
        try expect(build.compilerErrors == 3 && build.totalWarnings == 2, "Fixture has deduplicated error/warning counts")
        let merged = overview.merging(build, project: root.path)
        try expect(row(".", in: merged)?.compilerErrors == 3 && row(".", in: merged)?.warnings == 2, "Root totals include each diagnostic once")
        try expect(row("Sources", in: merged)?.compilerErrors == 1 && row("Sources", in: merged)?.warnings == 1, "Multiarc repeated errors are not double-counted in directory")
        try expect(row(".", in: merged)?.compilerWarnings == 1 && row("Sources", in: merged)?.compilerWarnings == 1
            && row("@unlocated", in: merged)?.compilerWarnings == 0, "Compiler warning column excludes linker warnings while preserving total build warnings")
        try expect(row("Languages", in: languageOverview.merging(build, project: root.path))?.languageShareText == "36.2%/63.8%", "Merging build diagnostics preserves directory language shares")
        try expect(row("@outside", in: merged)?.compilerErrors == 1 && row("@unlocated", in: merged)?.compilerErrors == 1 && row("@unlocated", in: merged)?.warnings == 1, "External and location-free diagnostics remain in the report")
        try expect(row("@outside", in: merged)?.fileCount == nil, "Evidence-only buckets do not fabricate inventory counts")
        try expect(merged.displayedDirectories.allSatisfy { $0.kind == "directory" }
            && !merged.displayedDirectories.contains { $0.path == "@unlocated" },
            "The table shows inventory directories and hides both outside-inventory and unlocated diagnostic rows")
        try expect(row("@unlocated", in: merged)?.codeLinesText == "—",
            "Diagnostic-only rows do not report source read failures")
        try expect(build.compilerErrorSummary.contains("3 处编译错误") && build.compilerErrorSummary.contains("构建提前停止") && !build.compilerErrorSummary.contains("错误太多"), "Build failure reports incomplete count with supported reason")
        var limited = try BuildLogParser.parse(text.replacingOccurrences(of: "swiftc: error: location-free failure", with: "swiftc: error: too many errors emitted, stopping now [-ferror-limit=]"), sourcePath: "limited.log", projectRoot: root)
        try expect(limited.stoppedByErrorLimit && limited.compilerErrorSummary.contains("由于错误太多，未统计完全"), "Exact requested caveat only when error-limit evidence exists")
        limited.isComplete = false
        report.buildDiagnostics = limited
        report.directoryOverview = merged
        report.priorityChecks.removeAll { $0.group == .buildDiagnostics }
        report.priorityChecks.append(BuildDiagnosticsScanner.checkResult(limited, at: root.appendingPathComponent("limited.log")))
        let summary = report.riskSummary
        try expect(summary.first?.id == "BUILD-03.compiler_errors" && summary.first?.count == 3, "Blocking compilation errors sort first by risk kind")
        try expect(summary.first { $0.id == "REVIEW-01" }?.count == 1 && summary.first { $0.id == "REVIEW-01" }?.status == .clueFound, "API reference remains a clue, not a verified violation")
        try expect(!summary.contains { ["REVIEW-03", "REVIEW-04", "REVIEW-05", "REVIEW-06", "REVIEW-07"].contains($0.id) },
            "Removed review capabilities never appear as pending or zero-count risks")
        let output = try JSONSerialization.jsonObject(with: report.jsonData()) as! [String: Any]
        let mergedRows = (output["directory_overview"] as! [String: Any])["directories"] as! [[String: Any]]
        try expect(mergedRows.first?["compiler_warnings"] as? Int == 1 && mergedRows.first?["warnings"] as? Int == 2, "Export distinguishes compiler warnings from total build warnings")
        let diagnostics = output["build_diagnostics"] as! [String: Any]
        try expect(diagnostics["counting_completeness_note"] as? String == "由于错误太多，未统计完全" && diagnostics["statistics_complete"] as? Bool == false && output["risk_summary"] != nil, "Final report exports the same counts, caveat and risk categories")
        let moduleWarnings = limited.breakdowns.first { $0.level == "warning" && $0.dimension == "module" }!
        try expect(moduleWarnings.groups.reduce(0) { $0 + $1.count } == limited.totalWarnings, "Module warnings include unknown group and reconcile to total")
        print("PASS overview and risks: diagnostic dedup / directory attribution / external and no-position buckets / truthful partial counts / error-limit caveat / risk sorting / candidate boundaries / module warnings / JSON parity")
    }
}
