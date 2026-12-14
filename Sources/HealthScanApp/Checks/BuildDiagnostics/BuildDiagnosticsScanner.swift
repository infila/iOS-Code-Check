import Foundation

struct BuildDiagnosticsScan {
    var checks: [CheckResult]
    var diagnostics: BuildDiagnostics
}

enum BuildDiagnosticsScanner {
    static func unmeasured(in summary: ScanContextSummary) -> BuildDiagnosticsScan {
        let check = CheckResult(id: "BUILD-03", group: .buildDiagnostics,
            title: L10n.text("build_check.title"),
            summary: L10n.text("build_check.unmeasured.summary"),
            impact: L10n.text("build_check.unmeasured.impact"),
            applicability: summary.applicability, checkedScope: L10n.text("build_check.unmeasured.checked_scope"),
            uncoveredScope: [L10n.text("build_check.unmeasured.uncovered_scope")],
            missingInputs: [L10n.text("build_check.unmeasured.missing_inputs")],
            basis: [RuleBasis(source: L10n.text("build_check.unmeasured.basis"), url: nil,
                verifiedOn: nil, effectiveTime: nil, datePrecision: nil)],
            suggestedAction: L10n.text("build_check.unmeasured.action"))
        return BuildDiagnosticsScan(checks: [check], diagnostics: BuildDiagnostics())
    }

    static func readLog(at url: URL, projectRoot: URL, operation: ScanOperation? = nil) throws -> BuildDiagnosticsScan {
        let build = try BuildLogParser.read(at: url, projectRoot: projectRoot, operation: operation)
        return BuildDiagnosticsScan(checks: [checkResult(build, at: url)], diagnostics: build)
    }

    static func checkResult(_ build: BuildDiagnostics, at url: URL) -> CheckResult {
        let measured = build.totalErrors != nil
        var status: CheckStatus = .needsVerification
        var severity: CheckSeverity = .information
        if (build.totalErrors ?? 0) > 0 { status = .riskFound; severity = .blocker
        } else if (build.totalWarnings ?? 0) > 0 { status = .clueFound; severity = .warning
        } else if build.statisticsComplete { status = .notFound }
        let label = build.statisticsComplete ? L10n.text("build_check.scope.this_build") : L10n.text("build_check.scope.collected")
        let counts = measured ? L10n.format("build_check.counts", "\(label)", "\(build.totalErrors ?? 0)", "\(build.totalWarnings ?? 0)") : L10n.text("build_check.counts.unmeasured")
        return CheckResult(id: "BUILD-03", group: .buildDiagnostics,
            title: L10n.text("build_check.title"), status: status, severity: severity,
            summary: "\(build.buildStatus.title) · \(counts)。" + (build.countingCompletenessNote.map { "（\($0)）" } ?? ""),
            impact: L10n.text("build_check.impact"),
            applicability: L10n.format("build_check.applicability", "\(build.targets.isEmpty ? L10n.text("common.unknown") : build.targets.joined(separator: ", "))", "\(build.configuration ?? L10n.text("common.unknown"))"),
            checkedScope: build.scope, uncoveredScope: build.limitations,
            missingInputs: build.completenessIssues + [build.sourceMatchStatus],
            evidence: [ScanEvidence(file: url.path, lines: [], kind: build.recordOrigin == "app_build" ? "app_build_log" : "imported_build_log",
                detail: L10n.format("build_check.evidence", "\(build.sourceSHA256 ?? L10n.text("common.unknown"))"))],
            basis: [RuleBasis(source: L10n.text("build_check.basis"),
                url: nil, verifiedOn: nil, effectiveTime: nil, datePrecision: nil)],
            suggestedAction: L10n.text("build_check.action"))
    }
}
