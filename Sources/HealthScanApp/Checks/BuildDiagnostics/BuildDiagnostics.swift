import Foundation

enum DiagnosticPhase: String, Codable, CaseIterable, Hashable {
    case compilation, linking, resources, dependencies, scripts, signing
    case buildSystem = "build_system"
    case other, unknown

    var title: String {
        switch self {
        case .compilation: return L10n.text("build.phase.compilation")
        case .linking: return L10n.text("build.phase.linking")
        case .resources: return L10n.text("build.phase.resources")
        case .dependencies: return L10n.text("build.phase.dependencies")
        case .scripts: return L10n.text("build.phase.scripts")
        case .signing: return L10n.text("build.phase.signing")
        case .buildSystem: return L10n.text("build.phase.build_system")
        case .other: return L10n.text("build.phase.other")
        case .unknown: return L10n.text("build.phase.unknown")
        }
    }
}

struct BuildDiagnostic: Codable, Hashable, Identifiable {
    var id: String
    var level: String
    var phase: DiagnosticPhase
    var target: String?
    var project: String?
    var module: String?
    var file: String?
    var line: Int?
    var column: Int?
    var diagnosticID: String?
    var message: String
    var architectures: [String]
    var rawOccurrences: Int
    var sourceReferences: [String]
    var logLines: [Int]
    var wasWarningPromoted: Bool?
    var attribution: String
    var origins: [DiagnosticOrigin] = []
}

struct DiagnosticOrigin: Codable, Hashable {
    var target: String?
    var project: String?
    var module: String?
    var recordID: String
    var sourceReferences: [String]
}

struct BuildRecord: Codable, Hashable, Identifiable {
    var id: String
    var execution: BuildExecution?
    var sourcePath: String?
    var sourceSHA256: String?
    var sourceByteCount: Int?
    var isComplete: Bool
    var buildStatus: BuildStatus
}

struct TargetBuildCoverage: Codable, Hashable, Identifiable {
    var id: String
    var projectFile: String
    var target: String
    var configuration: String
    var platform: String? = nil
    /// succeeded, failed, or unavailable. No entry implies no claim of coverage.
    var status: TargetBuildStatus
    var reason: String? = nil
    var recordIDs: [String] = []
    var sceneEvidence: SceneBuildEvidence? = nil
    var submissionEvidence: [SubmissionBuildEvidence]? = nil
}

struct DiagnosticCountGroup: Codable, Hashable, Identifiable {
    var name: String
    var count: Int
    var sharePercent: Double
    var id: String { name }
}

struct DiagnosticBreakdown: Codable, Hashable, Identifiable {
    var dimension: String
    var level: String
    var total: Int
    var groups: [DiagnosticCountGroup]
    var id: String { level + ":" + dimension }
}

struct DiagnosticPhaseCounts: Codable, Hashable, Identifiable {
    var phase: DiagnosticPhase
    var errors: Int
    var warnings: Int
    var id: String { phase.rawValue }
}

struct BuildExecution: Codable, Hashable {
    var executable: String
    var arguments: [String]
    var workingDirectory: String
    var developerDirectory: String
    var startedAt: String
    var endedAt: String
    var exitCode: Int32?
}

struct BuildDiagnostics: Codable, Hashable {
    var recordOrigin: String = "none"
    var execution: BuildExecution? = nil
    var unavailableReason: String? = nil
    var requiresXcodeSetup: Bool = false
    var buildRecords: [BuildRecord] = []
    var targetCoverage: [TargetBuildCoverage] = []
    var buildStatus: BuildStatus = .notStarted
    var parsingStatus: BuildParsingStatus = .pending
    var hasBuildRecord: Bool = false
    var isComplete: Bool = false
    var collectedAt: String? = nil
    var sourcePath: String? = nil
    var sourceSHA256: String? = nil
    var sourceByteCount: Int? = nil
    var buildTime: String? = nil
    var sourceRevision: String? = nil
    var sourceMatchStatus: String = L10n.text("build.result.pending")
    var scheme: String? = nil
    var target: String? = nil
    var targets: [String] = []
    var configuration: String? = nil
    var platform: String? = nil
    var architectures: [String] = []
    var xcodeVersion: String? = nil
    var sdkVersion: String? = nil
    var buildMode: String = L10n.text("common.unknown")
    var warningsAsErrorsEnabled: Bool? = nil
    var compilerErrors: Int? = nil
    var compilerWarnings: Int? = nil
    var totalErrors: Int? = nil
    var totalWarnings: Int? = nil
    var diagnostics: [BuildDiagnostic] = []
    var sourceReferences: [String] = []
    var phaseCounts: [DiagnosticPhaseCounts] = []
    var breakdowns: [DiagnosticBreakdown] = []
    var completenessIssues: [String] = []
    var unparsedDiagnosticLines: [Int] = []
    var failedPhases: [String] = []
    var scope: String = L10n.text("build.scope.unmeasured")
    var countingPolicy: String = L10n.text("build.counting_policy")
    var limitations: [String] = []

    var rawDiagnosticOccurrences: Int { diagnostics.reduce(0) { $0 + $1.rawOccurrences } }
    var otherErrors: Int? { totalErrors.map { _ in diagnostics.filter { $0.level == "error" && $0.phase != .compilation && $0.phase != .unknown }.count } }
    var otherWarnings: Int? { totalWarnings.map { _ in diagnostics.filter { $0.level == "warning" && $0.phase != .compilation && $0.phase != .unknown }.count } }
    var unknownPhaseErrors: Int? { totalErrors.map { _ in diagnostics.filter { $0.level == "error" && $0.phase == .unknown }.count } }
    var unknownPhaseWarnings: Int? { totalWarnings.map { _ in diagnostics.filter { $0.level == "warning" && $0.phase == .unknown }.count } }

    enum CodingKeys: String, CodingKey {
        case unavailableReason, requiresXcodeSetup
        case recordOrigin, execution, buildRecords, targetCoverage
        case buildStatus
        case parsingStatus
        case hasBuildRecord
        case isComplete
        case collectedAt
        case sourcePath
        case sourceSHA256
        case sourceByteCount
        case buildTime
        case sourceRevision
        case sourceMatchStatus
        case scheme
        case target
        case targets
        case configuration
        case platform
        case architectures
        case xcodeVersion
        case sdkVersion
        case buildMode
        case warningsAsErrorsEnabled
        case compilerErrors
        case compilerWarnings
        case totalErrors
        case totalWarnings
        case diagnostics
        case sourceReferences
        case phaseCounts
        case breakdowns
        case completenessIssues
        case unparsedDiagnosticLines
        case failedPhases
        case scope
        case countingPolicy
        case limitations
    }
    private enum AggregateKeys: String, CodingKey {
        case statisticsComplete, countingCompletenessNote, compilerErrorSummary, buildErrorSummary
        case rawDiagnosticOccurrences
        case otherErrors
        case otherWarnings
        case unknownPhaseErrors
        case unknownPhaseWarnings
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(unavailableReason, forKey: .unavailableReason)
        try container.encode(requiresXcodeSetup, forKey: .requiresXcodeSetup)
        try container.encode(recordOrigin, forKey: .recordOrigin)
        try container.encode(execution, forKey: .execution)
        try container.encode(buildRecords, forKey: .buildRecords)
        try container.encode(targetCoverage, forKey: .targetCoverage)
        try container.encode(buildStatus, forKey: .buildStatus)
        try container.encode(parsingStatus, forKey: .parsingStatus)
        try container.encode(hasBuildRecord, forKey: .hasBuildRecord)
        try container.encode(isComplete, forKey: .isComplete)
        try container.encode(collectedAt, forKey: .collectedAt)
        try container.encode(sourcePath, forKey: .sourcePath)
        try container.encode(sourceSHA256, forKey: .sourceSHA256)
        try container.encode(sourceByteCount, forKey: .sourceByteCount)
        try container.encode(buildTime, forKey: .buildTime)
        try container.encode(sourceRevision, forKey: .sourceRevision)
        try container.encode(sourceMatchStatus, forKey: .sourceMatchStatus)
        try container.encode(scheme, forKey: .scheme)
        try container.encode(target, forKey: .target)
        try container.encode(targets, forKey: .targets)
        try container.encode(configuration, forKey: .configuration)
        try container.encode(platform, forKey: .platform)
        try container.encode(architectures, forKey: .architectures)
        try container.encode(xcodeVersion, forKey: .xcodeVersion)
        try container.encode(sdkVersion, forKey: .sdkVersion)
        try container.encode(buildMode, forKey: .buildMode)
        try container.encode(warningsAsErrorsEnabled, forKey: .warningsAsErrorsEnabled)
        try container.encode(compilerErrors, forKey: .compilerErrors)
        try container.encode(compilerWarnings, forKey: .compilerWarnings)
        try container.encode(totalErrors, forKey: .totalErrors)
        try container.encode(totalWarnings, forKey: .totalWarnings)
        try container.encode(diagnostics, forKey: .diagnostics)
        try container.encode(sourceReferences, forKey: .sourceReferences)
        try container.encode(phaseCounts, forKey: .phaseCounts)
        try container.encode(breakdowns, forKey: .breakdowns)
        try container.encode(completenessIssues, forKey: .completenessIssues)
        try container.encode(unparsedDiagnosticLines, forKey: .unparsedDiagnosticLines)
        try container.encode(failedPhases, forKey: .failedPhases)
        try container.encode(scope, forKey: .scope)
        try container.encode(countingPolicy, forKey: .countingPolicy)
        try container.encode(limitations, forKey: .limitations)
        var aggregates = encoder.container(keyedBy: AggregateKeys.self)
        try aggregates.encode(statisticsComplete, forKey: .statisticsComplete)
        try aggregates.encode(countingCompletenessNote, forKey: .countingCompletenessNote)
        try aggregates.encode(compilerErrorSummary, forKey: .compilerErrorSummary)
        try aggregates.encode(buildErrorSummary, forKey: .buildErrorSummary)
        try aggregates.encode(rawDiagnosticOccurrences, forKey: .rawDiagnosticOccurrences)
        try aggregates.encode(otherErrors, forKey: .otherErrors)
        try aggregates.encode(otherWarnings, forKey: .otherWarnings)
        try aggregates.encode(unknownPhaseErrors, forKey: .unknownPhaseErrors)
        try aggregates.encode(unknownPhaseWarnings, forKey: .unknownPhaseWarnings)
    }
}


extension BuildDiagnostic {
    func groupName(for dimension: String) -> String {
        if !origins.isEmpty && (dimension == "target" || dimension == "module") {
            let names = origins.map { origin in
                if dimension == "module" { return origin.module ?? L10n.text("common.unknown_module") }
                return origin.target.map { (origin.project.map { $0 + " / " } ?? "") + $0 } ?? L10n.text("common.unknown_target")
            }
            return Set(names).sorted().joined(separator: "、")
        }
        switch dimension {
        case "target": return target.map { (project.map { $0 + " / " } ?? "") + $0 } ?? L10n.text("common.unknown_target")
        case "module": return module ?? L10n.text("common.unknown_module")
        case "directory": return file.map { ($0 as NSString).deletingLastPathComponent }.map { $0.isEmpty ? "." : $0 } ?? L10n.text("common.unlocated_diagnostics")
        default: return file ?? L10n.text("common.unlocated_diagnostics")
        }
    }
}

extension BuildDiagnostics {
    /// Merge only records from this scan. Keep raw log attribution, but count a located
    /// diagnostic once across targets and architectures. Explicit target-level build
    /// settings diagnostics can repeat across invocations; ambiguous evidence stays separate.
    static func merging(_ builds: [BuildDiagnostics], coverage: [TargetBuildCoverage],
                        projectRoot: URL, operation: ScanOperation) throws -> BuildDiagnostics {
        struct Key: Hashable {
            var level: String
            var phase: DiagnosticPhase
            var file: String?
            var line: Int?
            var column: Int?
            var code: String?
            var message: String
            var unresolved: String?
        }
        var result = builds.first ?? BuildDiagnostics()
        result.targetCoverage = coverage
        result.buildRecords = builds.enumerated().map { index, build in
            BuildRecord(id: "B\(index + 1)", execution: build.execution, sourcePath: build.sourcePath,
                sourceSHA256: build.sourceSHA256, sourceByteCount: build.sourceByteCount,
                isComplete: build.statisticsComplete, buildStatus: build.buildStatus)
        }
        result.diagnostics = []
        var keys: [Key: Int] = [:]
        for (index, build) in builds.enumerated() {
            for var diagnostic in build.diagnostics {
                try operation.checkpoint()
                let resolved = diagnostic.file != nil && diagnostic.line != nil && diagnostic.target != nil
                    && diagnostic.project != nil && diagnostic.phase != .unknown
                let absolute = diagnostic.file.map { path in
                    (path.hasPrefix("/") ? URL(fileURLWithPath: path) : projectRoot.appendingPathComponent(path))
                        .standardizedFileURL.resolvingSymlinksInPath().path
                }
                let settingOwners = coverage.filter { item in
                    item.target == diagnostic.target && URL(fileURLWithPath: item.projectFile)
                        .deletingLastPathComponent().deletingPathExtension().lastPathComponent == diagnostic.project
                }
                // Settings errors need not have a source line. With an unambiguous
                // project/target identity, the same settings diagnostic in this scan
                // can be deduplicated across invocations, but not across targets.
                let settingOwner = diagnostic.phase == .buildSystem && settingOwners.count == 1 ? settingOwners[0].id : nil
                let key = Key(level: diagnostic.level, phase: diagnostic.phase, file: absolute,
                    line: diagnostic.line, column: diagnostic.column, code: diagnostic.diagnosticID,
                    message: diagnostic.message.split(whereSeparator: \.isWhitespace).joined(separator: " "),
                    unresolved: resolved ? nil : (settingOwner.map { "settings:" + $0 } ?? "B\(index + 1):\(diagnostic.id)"))
                diagnostic.origins = [DiagnosticOrigin(target: diagnostic.target, project: diagnostic.project,
                    module: diagnostic.module, recordID: "B\(index + 1)", sourceReferences: diagnostic.sourceReferences)]
                if let existing = keys[key] {
                    result.diagnostics[existing].rawOccurrences += diagnostic.rawOccurrences
                    result.diagnostics[existing].sourceReferences += diagnostic.sourceReferences
                    result.diagnostics[existing].architectures = Array(Set(result.diagnostics[existing].architectures + diagnostic.architectures)).sorted()
                    result.diagnostics[existing].origins += diagnostic.origins
                    // Line numbers belong to individual logs; use origins/sourceReferences for merged evidence.
                    result.diagnostics[existing].logLines = []
                    if result.diagnostics[existing].target != diagnostic.target { result.diagnostics[existing].target = nil }
                    if result.diagnostics[existing].project != diagnostic.project { result.diagnostics[existing].project = nil }
                    if result.diagnostics[existing].module != diagnostic.module { result.diagnostics[existing].module = nil }
                } else {
                    keys[key] = result.diagnostics.count
                    diagnostic.id = String(format: "D%05d", result.diagnostics.count + 1)
                    result.diagnostics.append(diagnostic)
                }
            }
        }
        result.hasBuildRecord = builds.contains(where: \.hasBuildRecord)
        result.recordOrigin = "app_build"
        let measured = !result.diagnostics.isEmpty || builds.contains { $0.totalErrors != nil }
        let compilerMeasured = builds.contains { $0.compilerErrors != nil }
        result.updateCounts(measured: measured, compilerMeasured: compilerMeasured)
        result.isComplete = !coverage.isEmpty && coverage.allSatisfy { $0.status == .succeeded }
            && !builds.isEmpty && builds.allSatisfy(\.statisticsComplete)
        result.completenessIssues = Array(Set(builds.flatMap(\.completenessIssues) + coverage.compactMap { item in
            item.reason.map { item.target + " · " + $0 }
        })).sorted()
        result.unavailableReason = coverage.allSatisfy { $0.status == .succeeded } ? nil : L10n.text("xcode.all_targets.incomplete")
        result.buildStatus = result.isComplete ? .succeeded
            : (builds.contains { ($0.execution?.exitCode ?? 0) != 0 || $0.buildStatus.isFailure }
                ? .compilationFailed : .unfinished)
        result.parsingStatus = result.isComplete ? .buildComplete : .buildPartial
        result.targets = Array(Set(builds.flatMap(\.targets))).sorted()
        result.architectures = Array(Set(builds.flatMap(\.architectures))).sorted()
        result.warningsAsErrorsEnabled = builds.contains { $0.warningsAsErrorsEnabled == true } ? true : nil
        result.sourceReferences = builds.compactMap(\.sourcePath)
        result.failedPhases = Array(Set(builds.flatMap(\.failedPhases))).sorted()
        result.limitations = Array(Set(builds.flatMap(\.limitations))).sorted()
        result.countingPolicy = L10n.text("xcode.all_targets.counting_policy")
        result.scope = L10n.format("xcode.all_targets.scope", "\(coverage.count)", "\(coverage.first?.configuration ?? "")")
        if builds.count != 1 {
            // A multi-command scan has no single invocation, log fingerprint, scheme, or SDK.
            result.execution = nil
            result.sourcePath = nil
            result.sourceSHA256 = nil
            result.sourceByteCount = nil
            result.scheme = nil
            result.target = nil
            result.platform = nil
            result.sdkVersion = nil
        }
        try result.summarize(operation: operation)
        return result
    }

    var stoppedByErrorLimit: Bool {
        diagnostics.contains {
            guard $0.level == "error" else { return false }
            let message = $0.message.lowercased()
            return message.contains("too many errors emitted") || message.contains("error limit reached")
                || message.contains("maximum number of errors")
        }
    }
    var statisticsComplete: Bool { isComplete && buildStatus == .succeeded && (execution?.exitCode ?? 0) == 0 && !stoppedByErrorLimit }
    var countingCompletenessNote: String? {
        guard compilerErrors != nil || totalWarnings != nil else { return unavailableReason ?? L10n.text("build.statistics.unfinished") }
        if stoppedByErrorLimit { return L10n.text("build.statistics.error_limit") }
        if !statisticsComplete {
            if buildStatus.isFailure || (execution?.exitCode ?? 0) != 0 { return L10n.text("build.statistics.stopped") }
            return L10n.text("build.statistics.incomplete")
        }
        return nil
    }
    var compilerErrorSummary: String {
        guard let count = compilerErrors else { return L10n.text("build.compiler_errors.unmeasured") }
        let suffix = countingCompletenessNote.map { "（\($0)）" } ?? L10n.text("build.scope.this_build")
        return L10n.format("build.compiler_errors.count", "\(count)", suffix)
    }
    var buildErrorSummary: String {
        guard let count = totalErrors else { return L10n.text("build.total_errors.unmeasured") }
        let suffix = countingCompletenessNote.map { "（\($0)）" } ?? L10n.text("build.scope.this_build")
        return L10n.format("build.total_errors.count", "\(count)", suffix)
    }
}
