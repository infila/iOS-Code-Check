import Foundation

struct DirectoryInventory: Hashable {
    var path: String
    var directFileCount: Int
}

struct DirectoryOverviewRow: Codable, Hashable, Identifiable {
    var path: String
    var kind: String = "directory"
    var fileCount: Int?
    var codeLines: Int?
    var objcLines: Int? = nil
    var swiftLines: Int? = nil
    var unreadableCodeFiles: Int = 0
    var compilerErrors: Int? = nil
    var compilerWarnings: Int? = nil
    var warnings: Int? = nil
    /// A failed/unknown measurement must never be treated as an empty directory.
    var hasZeroCodeLines: Bool { kind == "directory" && codeLines == 0 && unreadableCodeFiles == 0 }
    var codeLinesText: String {
        if unreadableCodeFiles > 0 { return L10n.text("overview_view.read_failed") }
        return codeLines.map(String.init) ?? "—"
    }
    var languageShareText: String {
        guard let objcLines, let swiftLines, objcLines + swiftLines > 0 else { return "—" }
        let total = Double(objcLines + swiftLines)
        return String(format: "%.1f%%/%.1f%%", locale: Locale(identifier: "en_US_POSIX"),
                      Double(objcLines) / total * 100, Double(swiftLines) / total * 100)
    }
    var id: String { path }
    var depth: Int { path == "." || kind != "directory" ? 0 : path.split(separator: "/").count }
    var label: String {
        if path == "." { return L10n.text("overview.project_total") }
        if kind == "unlocated" { return L10n.text("common.unlocated_diagnostics") }
        if kind == "outside_inventory" { return L10n.text("overview.outside_inventory") }
        return path
    }
    enum CodingKeys: String, CodingKey {
        case path, kind, fileCount, codeLines, objcLines, swiftLines, unreadableCodeFiles, compilerErrors, compilerWarnings, warnings
    }
    func encode(to encoder: Encoder) throws {
        var out = encoder.container(keyedBy: CodingKeys.self)
        try out.encode(path, forKey: .path)
        try out.encode(kind, forKey: .kind)
        try out.encode(fileCount, forKey: .fileCount)
        try out.encode(codeLines, forKey: .codeLines)
        try out.encode(objcLines, forKey: .objcLines)
        try out.encode(swiftLines, forKey: .swiftLines)
        try out.encode(unreadableCodeFiles, forKey: .unreadableCodeFiles)
        try out.encode(compilerErrors, forKey: .compilerErrors)
        try out.encode(compilerWarnings, forKey: .compilerWarnings)
        try out.encode(warnings, forKey: .warnings)
    }
}

struct DirectoryOverview: Codable, Hashable {
    var directories: [DirectoryOverviewRow] = []
    var policy: String = L10n.text("overview.policy")

    /// Hide measured zero-line directories and diagnostic-only export groups.
    var displayedDirectories: [DirectoryOverviewRow] {
        directories.filter { $0.kind == "directory" && !$0.hasZeroCodeLines }
    }

    static func scan(_ context: ScanContext) throws -> DirectoryOverview {
        var rows: [String: DirectoryOverviewRow] = [:]
        func ensure(_ path: String) {
            if rows[path] == nil {
                rows[path] = DirectoryOverviewRow(path: path, fileCount: 0, codeLines: 0, objcLines: 0, swiftLines: 0)
            }
        }
        ensure(".")
        if context.directoryInventory.isEmpty {
            // Also supports small in-memory scanner fixtures without a filesystem inventory.
            for file in context.files {
                let directory = (file as NSString).deletingLastPathComponent
                for path in ancestors(directory) {
                    ensure(path)
                    rows[path]!.fileCount! += 1
                }
            }
        } else {
            for item in context.directoryInventory {
                try context.operation?.checkpoint()
                for path in ancestors(item.path) {
                    ensure(path)
                    rows[path]!.fileCount! += item.directFileCount
                }
            }
        }
        let extensions = Set(ScanText.sourceExtensions.keys).union(ScanText.supportedSourceExtensions)
        for file in context.files where extensions.contains((file as NSString).pathExtension) {
            try context.operation?.checkpoint()
            let paths = ancestors((file as NSString).deletingLastPathComponent)
            let data = context.contents[file]
            let readable = data.flatMap { String(data: $0, encoding: .utf8) } != nil
            let language = ScanText.sourceExtensions[(file as NSString).pathExtension]
            let lines = readable ? data.map { ScanText.countLines(in: $0) } : nil
            for path in paths {
                ensure(path)
                if let lines { rows[path]!.codeLines! += lines }
                else { rows[path]!.unreadableCodeFiles += 1 }
                // Preserve an unknown language total when any relevant file was unreadable.
                if language == "swift" {
                    if let lines { rows[path]!.swiftLines? += lines }
                    else { rows[path]!.swiftLines = nil }
                } else if language != nil {
                    if let lines { rows[path]!.objcLines? += lines }
                    else { rows[path]!.objcLines = nil }
                }
            }
        }
        // Filter only after descendant rollups so resource files still contribute
        // to retained ancestors, and parents containing nested code survive.
        return DirectoryOverview(directories: rows.values.filter { !$0.hasZeroCodeLines }.sorted { ordered($0.path, $1.path) })
    }

    func merging(_ build: BuildDiagnostics, project: String) -> DirectoryOverview {
        let ordinary = directories.filter { $0.kind == "directory" && !$0.hasZeroCodeLines }
        var rows = Dictionary(uniqueKeysWithValues: ordinary.map { row in
            var row = row
            row.compilerErrors = build.compilerErrors.map { _ in 0 }
            row.compilerWarnings = build.compilerWarnings.map { _ in 0 }
            row.warnings = build.totalWarnings.map { _ in 0 }
            return (row.path, row)
        })
        var unlocated = DirectoryOverviewRow(path: "@unlocated", kind: "unlocated", fileCount: nil, codeLines: nil,
            compilerErrors: build.compilerErrors.map { _ in 0 }, compilerWarnings: build.compilerWarnings.map { _ in 0 }, warnings: build.totalWarnings.map { _ in 0 })
        var outside = DirectoryOverviewRow(path: "@outside", kind: "outside_inventory", fileCount: nil, codeLines: nil,
            compilerErrors: build.compilerErrors.map { _ in 0 }, compilerWarnings: build.compilerWarnings.map { _ in 0 }, warnings: build.totalWarnings.map { _ in 0 })
        for item in build.diagnostics {
            let error = item.level == "error" && item.phase == .compilation
            let warning = item.level == "warning"
            let compilerWarning = warning && item.phase == .compilation
            guard error || warning else { continue }
            let directory = item.file.flatMap { relativeDirectory($0, project: project) }
            if let directory {
                for path in Self.ancestors(directory) where rows[path] != nil {
                    if error { rows[path]!.compilerErrors? += 1 }
                    if compilerWarning { rows[path]!.compilerWarnings? += 1 }
                    if warning { rows[path]!.warnings? += 1 }
                }
            }
            if item.file == nil {
                if error { unlocated.compilerErrors? += 1 }
                if compilerWarning { unlocated.compilerWarnings? += 1 }
                if warning { unlocated.warnings? += 1 }
            } else if directory.flatMap({ rows[$0] }) == nil {
                // Includes zero-line directories removed from this table. Keep
                // their diagnostics without reintroducing the directory rows.
                if error { outside.compilerErrors? += 1 }
                if compilerWarning { outside.compilerWarnings? += 1 }
                if warning { outside.warnings? += 1 }
            }
        }
        // The total includes external/generated and location-free diagnostics exactly once.
        rows["."]?.compilerErrors = build.compilerErrors
        rows["."]?.compilerWarnings = build.compilerWarnings
        rows["."]?.warnings = build.totalWarnings
        var result = self
        result.directories = rows.values.sorted { Self.ordered($0.path, $1.path) }
        for row in [unlocated, outside] where (row.compilerErrors ?? 0) + (row.warnings ?? 0) > 0 {
            result.directories.append(row)
        }
        return result
    }

    private func relativeDirectory(_ file: String, project: String) -> String? {
        let root = URL(fileURLWithPath: project).resolvingSymlinksInPath().standardizedFileURL.path
        let absolute = file.hasPrefix("/") ? URL(fileURLWithPath: file) : URL(fileURLWithPath: project).appendingPathComponent(file)
        let path = absolute.resolvingSymlinksInPath().standardizedFileURL.path
        guard path.hasPrefix(root + "/") else { return nil }
        let relative = String(path.dropFirst(root.count + 1))
        let directory = (relative as NSString).deletingLastPathComponent
        return directory.isEmpty ? "." : directory
    }
    private static func ancestors(_ directory: String) -> [String] {
        let parts = directory == "." ? [] : directory.split(separator: "/").map(String.init)
        return ["."] + (1...max(1, parts.count)).compactMap { count in
            count <= parts.count ? parts.prefix(count).joined(separator: "/") : nil
        }
    }
    private static func ordered(_ lhs: String, _ rhs: String) -> Bool {
        if lhs == "." { return rhs != "." }
        if rhs == "." { return false }
        return lhs.split(separator: "/").lexicographicallyPrecedes(rhs.split(separator: "/"))
    }
}

struct RiskCategorySummary: Codable, Hashable, Identifiable {
    var id: String
    var group: CheckGroup
    var title: String
    var count: Int?
    var unit: String
    var status: CheckStatus
    var severity: CheckSeverity
    var note: String
    var rank: Int {
        if status == .riskFound { return severity == .blocker ? 0 : 1 }
        if status == .clueFound { return 2 }
        if status == .needsVerification { return 3 }
        return 4
    }
    enum CodingKeys: String, CodingKey { case id, group, title, count, unit, status, severity, note }
    func encode(to encoder: Encoder) throws {
        var out = encoder.container(keyedBy: CodingKeys.self)
        try out.encode(id, forKey: .id); try out.encode(group, forKey: .group)
        try out.encode(title, forKey: .title); try out.encode(count, forKey: .count)
        try out.encode(unit, forKey: .unit); try out.encode(status, forKey: .status)
        try out.encode(severity, forKey: .severity); try out.encode(note, forKey: .note)
    }
}

extension ScanReport {
    var riskSummary: [RiskCategorySummary] {
        var rows = priorityChecks.filter { $0.group != .buildDiagnostics }.map { check -> RiskCategorySummary in
            let count: Int?
            let unit: String
            let note: String
            if check.id == "SCENE-01" {
                // Types, configuration files and window methods are evidence for one
                // assessment; their number is not a count of verified startup defects.
                count = nil
                unit = ""
                note = check.summary
            } else if check.status == .clueFound || check.status == .riskFound {
                let sites = check.evidence.flatMap { evidence in
                    evidence.lines.isEmpty ? [evidence.file] : evidence.lines.map { evidence.file + ":\($0)" }
                }
                count = Set(sites).count
                unit = check.status == .riskFound ? L10n.text("overview.unit.located_issues") : L10n.text("overview.unit.candidate_locations")
                note = check.status == .clueFound && check.group != .review ? L10n.text("overview.candidate_scope") : check.summary
            } else {
                count = nil
                unit = ""
                note = check.summary
            }
            return RiskCategorySummary(id: check.id, group: check.group, title: check.title, count: count, unit: unit,
                status: check.status, severity: check.severity, note: note)
        }
        let build = buildDiagnostics
        for (id, title, count, error) in [
            ("compiler_errors", L10n.text("overview.category.compiler_errors"), build.compilerErrors, true),
            ("other_errors", L10n.text("overview.category.other_errors"), build.otherErrors, true),
            ("compiler_warnings", L10n.text("overview.category.compiler_warnings"), build.compilerWarnings, false),
            ("other_warnings", L10n.text("overview.category.other_warnings"), build.otherWarnings, false),
            ("unknown_errors", L10n.text("overview.category.unknown_errors"), build.unknownPhaseErrors, true),
            ("unknown_warnings", L10n.text("overview.category.unknown_warnings"), build.unknownPhaseWarnings, false)
        ] {
            let found = (count ?? 0) > 0
            rows.append(RiskCategorySummary(id: "BUILD-03." + id, group: .buildDiagnostics, title: title, count: count, unit: L10n.text("overview.unit.locations"),
                status: found ? (error ? .riskFound : .clueFound) : (count == nil || !build.statisticsComplete ? .needsVerification : .notFound),
                severity: found ? (error ? .blocker : .warning) : .information,
                note: build.countingCompletenessNote ?? L10n.text("overview.build_scope")))
        }
        return rows.sorted { $0.rank == $1.rank ? $0.id < $1.id : $0.rank < $1.rank }
    }
}
