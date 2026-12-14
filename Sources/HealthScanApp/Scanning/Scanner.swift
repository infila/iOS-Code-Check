import Foundation

/// Coordinates modules. Scanned projects are read-only; no build, script, or network execution.
enum Scanner {
    static func scanProject(at root: URL) throws -> ScanReport {
        try scan(ScanRequest(root: root))
    }

    static func scan(_ request: ScanRequest, operation: ScanOperation? = nil) throws -> ScanReport {
        try operation?.checkpoint()
        operation?.update(L10n.text("project.progress.prepare"), step: 1, totalSteps: 6)
        let context = try ProjectContextBuilder.build(request, operation: operation)
        return try scan(context)
    }

    static func scan(_ context: ScanContext) throws -> ScanReport {
        let operation = context.operation
        try operation?.checkpoint()
        let preparation = try context.staticPreparation ?? StaticScanPreparation(context)
        let testFilter = preparation.testFilter
        let priority = testFilter.priorityContext(context)
        operation?.update(L10n.text("scanner.progress.review"), step: 2, totalSteps: 6)
        let evidence = preparation.evidence
        let membership = preparation.membership
        let review = try ReviewScanner.scan(priority, evidence: evidence)
        try operation?.checkpoint()
        operation?.update(L10n.text("scanner.progress.submission"), step: 3, totalSteps: 6)
        let submission = SubmissionScanner.scan(priority)
        try operation?.checkpoint()
        operation?.update(L10n.text("scanner.progress.lifecycle"), step: 4, totalSteps: 6)
        let lifecycle = try LifecycleScanner.scan(priority, evidence: evidence)
        try operation?.checkpoint()
        operation?.update(L10n.text("scanner.progress.build"), step: 5, totalSteps: 6)
        let build = BuildDiagnosticsScanner.unmeasured(in: context.summary)
        try operation?.checkpoint()
        operation?.update(L10n.text("scanner.progress.report"), step: 6, totalSteps: 6)
        let staticChecks = try AllTargetStaticChecks.collect(priority,
            repositoryChecks: review.checks + submission + lifecycle,
            evidence: evidence, membership: membership)
        try operation?.checkpoint()
        return try ScanReport(scannedAt: ISO8601DateFormatter().string(from: Date()),
            project: context.request.root.path, context: context.summary,
            priorityChecks: testFilter.decorate(staticChecks) + build.checks,
            findings: review.findings,
            buildDiagnostics: build.diagnostics, directoryOverview: DirectoryOverview.scan(context),
            dependencies: DependencyScanner.scan(context),
            dynamicMechanisms: DynamicMechanismScanner.report(priority, evidence: evidence,
                testFilter: testFilter), pageInventory: preparation.pageInventory,
            deliveryFingerprint: context.deliveryFingerprint)
    }

    static func buildInput(_ context: ScanContext) -> ScanReport {
        let unmeasured = BuildDiagnosticsScanner.unmeasured(in: context.summary)
        return ScanReport(scannedAt: ISO8601DateFormatter().string(from: Date()), project: context.request.root.path,
            context: context.summary, priorityChecks: unmeasured.checks, findings: [],
            buildDiagnostics: unmeasured.diagnostics)
    }

    static func unavailableBuild(_ error: Error, in report: ScanReport) -> ScanReport {
        var build = BuildDiagnostics()
        build.buildStatus = .unfinished
        build.parsingStatus = .unfinished
        build.unavailableReason = error.localizedDescription
        build.requiresXcodeSetup = (error as? BuildCheckError)?.needsXcode ?? false
        build.scope = L10n.text("scanner.scope.unmeasured")
        build.completenessIssues = [error.localizedDescription]
        build.targetCoverage = report.context.targets.map {
            TargetBuildCoverage(id: $0.id, projectFile: $0.projectFile, target: $0.name,
                configuration: report.context.requestedConfiguration, status: .unavailable, reason: error.localizedDescription)
        }
        var check = BuildDiagnosticsScanner.unmeasured(in: report.context).checks[0]
        check.summary = L10n.format("main.build_unfinished", error.localizedDescription, localizing: [0])
        check.missingInputs = [error.localizedDescription]
        check.suggestedAction = L10n.text("scanner.build_action")
        return report.replacingBuild(build, checks: [check])
    }

    static func mergingBuild(_ built: ScanReport, into scanned: ScanReport) -> ScanReport {
        scanned.replacingBuild(built.buildDiagnostics, checks: built.priorityChecks)
    }

    static func mergingBuild(_ built: ScanReport, into scanned: ScanReport, context: ScanContext) throws -> ScanReport {
        var report = mergingBuild(built, into: scanned)
        let preparation = try context.staticPreparation ?? StaticScanPreparation(context)
        let testFilter = preparation.testFilter
        let priority = testFilter.priorityContext(context)
        let priorityBuild = testFilter.priorityBuild(built.buildDiagnostics)
        let evidence = preparation.evidence
        let membership = preparation.membership
        let selectedBuild = priorityBuild.targetCoverage.first {
            $0.id == context.summary.selectedTargetID && $0.configuration == context.summary.requestedConfiguration
        }?.sceneEvidence
        let base = try LifecycleScanner.scan(priority, evidence: evidence, build: selectedBuild)
            + SubmissionScanner.scan(priority, build: priorityBuild.targetCoverage.first {
                $0.id == context.summary.selectedTargetID && $0.configuration == context.summary.requestedConfiguration
            }?.submissionEvidence ?? [])
        let checks = try AllTargetStaticChecks.collect(priority, repositoryChecks: base,
            evidence: evidence, membership: membership, build: priorityBuild)
        report.priorityChecks.removeAll { [.lifecycle, .submission].contains($0.group) }
        report.priorityChecks += testFilter.decorate(checks)
        return report
    }

    /// A newly captured log replaces the previous build record; it never sums separate builds.
    static func attachingBuildLog(at url: URL, into report: ScanReport, operation: ScanOperation? = nil) throws -> ScanReport {
        let imported = try BuildDiagnosticsScanner.readLog(at: url, projectRoot: URL(fileURLWithPath: report.project), operation: operation)
        try operation?.checkpoint()
        return report.replacingBuild(imported.diagnostics, checks: imported.checks)
    }

}

/// Repository evidence is collected once. Each target is then evaluated using its
/// own configuration, explicit members and manifest ownership, without another read.
enum AllTargetStaticChecks {
    static func collect(_ context: ScanContext, repositoryChecks: [CheckResult],
                        evidence: StaticEvidenceIndex, membership: ProjectMembershipIndex, build: BuildDiagnostics? = nil) throws -> [CheckResult] {
        guard context.summary.inspectsAllTargets, !context.summary.targets.isEmpty else { return repositoryChecks }
        var results: [String: [TargetCheckResult]] = [:]
        for target in context.summary.targets {
            try context.operation?.checkpoint()
            let scoped = targetContext(target, in: context, membership: membership)
            let lifecycle = try LifecycleScanner.scan(scoped, evidence: evidence,
                build: build?.targetCoverage.first { $0.id == target.id && $0.configuration == context.summary.requestedConfiguration }?.sceneEvidence)
            let checks: [CheckResult]
            let submission = SubmissionScanner.scan(scoped, build: build?.targetCoverage.first {
                $0.id == target.id && $0.configuration == context.summary.requestedConfiguration
            }?.submissionEvidence ?? [])
            if repositoryChecks.allSatisfy({ [.lifecycle, .submission].contains($0.group) }) {
                checks = lifecycle + submission
            }
            else {
                let review = try ReviewScanner.scan(scoped, evidence: evidence)
                checks = review.checks + submission + lifecycle
            }
            let config = scoped.summary.selectedConfiguration
            let declared = config?.declaredSettings["SDKROOT"] ?? config?.declaredSettings["SUPPORTED_PLATFORMS"] ?? L10n.text("common.unknown")
            for original in checks {
                var check = original
                check.checkedScope = L10n.format("static.target.checked_scope", target.name, String(scoped.files.count)) + " " + check.checkedScope
                let member = membership.target(target.id)
                check.uncoveredScope += (member?.conditions ?? []) + (member?.issues ?? [])
                if member == nil { check.uncoveredScope.append(L10n.text("static.target.membership_missing")) }
                let declaredPlatform = config.flatMap { $0.baseConfigurationReferences.isEmpty ? platform($0.declaredSettings) : nil }
                if [.submission, .lifecycle].contains(check.group), declaredPlatform == nil, check.lifecycle?.platform == nil,
                   check.submission?.configurations.isEmpty != false, check.submission?.products.isEmpty != false {
                    check.missingInputs.append(L10n.text("static.target.platform_unresolved"))
                }
                if config == nil {
                    check.status = .needsVerification
                    check.severity = .information
                    check.summary = L10n.text("static.target.configuration_missing")
                    check.evidence = []
                    check.missingInputs.append(L10n.text("static.target.configuration_missing"))
                }
                results[check.id, default: []].append(TargetCheckResult(targetID: target.id, targetName: target.name,
                    projectFile: target.projectFile, productType: target.productType,
                    configuration: context.summary.requestedConfiguration, declaredPlatform: declared, result: check))
            }
        }
        return repositoryChecks.map { base in
            var check = base
            let rows = results[base.id] ?? []
            check.targetResults = rows
            if check.group == .lifecycle { check.lifecycle = nil }
            if check.group == .submission { check.submission = nil }
            var statuses = rows.map { $0.result.status }
            // Preserve real repository file-format risks and unassigned source clues.
            if base.group == .review, [.riskFound, .clueFound].contains(base.status) { statuses.append(base.status) }
            check.status = aggregateStatus(statuses)
            if rows.contains(where: { $0.result.severity == .blocker }) { check.severity = .blocker }
            else if rows.contains(where: { $0.result.severity == .warning }) { check.severity = .warning }
            check.applicability = context.summary.applicability
            // Product status counts are not issue counts. Keep concrete observations
            // on the headline; each target's status and reason remain in targetResults.
            if [.lifecycle, .submission].contains(base.group) || (!rows.isEmpty && rows.allSatisfy({ $0.result.status == .notApplicable })) {
                check.summary = L10n.join(rows.map {
                    L10n.format("report.target_summary", $0.targetName, $0.result.summary, localizing: [1])
                })
            } else {
                check.summary = base.summary
            }
            if [.submission, .lifecycle].contains(base.group) {
                var seen = Set<ScanEvidence>()
                check.evidence = rows.flatMap { $0.result.evidence }.filter { seen.insert($0).inserted }
            }
            check.missingInputs = Array(Set(rows.flatMap { $0.result.missingInputs })).sorted()
            check.uncoveredScope += [L10n.text("static.all_targets.evidence_boundary")]
            return check
        }
    }

    private static func targetContext(_ target: ScanTarget, in context: ScanContext, membership: ProjectMembershipIndex) -> ScanContext {
        var scoped = context
        scoped.request.targetID = target.id
        scoped.summary.inspectsAllTargets = false
        scoped.summary.selectedTargetID = target.id
        scoped.summary.membership.select(target.id)
        let member = membership.target(target.id)
        var files = Set(member?.files.compactMap(\.file) ?? [])
        if let info = scoped.summary.selectedConfiguration?.declaredSettings["INFOPLIST_FILE"],
           !info.contains("$("), !info.contains("${") {
            let projectDirectory = ((target.projectFile as NSString).deletingLastPathComponent as NSString).deletingLastPathComponent
            let path = info.hasPrefix("/") ? URL(fileURLWithPath: info)
                : context.request.root.appendingPathComponent(projectDirectory).appendingPathComponent(info)
            let root = context.request.root.path + "/"
            if path.standardizedFileURL.path.hasPrefix(root) { files.insert(String(path.standardizedFileURL.path.dropFirst(root.count))) }
        }
        scoped.files = context.files.filter { files.contains($0) }
        return scoped
    }

    private static func platform(_ settings: [String: String]) -> String? {
        guard !settings.keys.contains(where: { $0.hasPrefix("SDKROOT[") || $0.hasPrefix("SUPPORTED_PLATFORMS[") }) else { return nil }
        let raw = [settings["SDKROOT"], settings["SUPPORTED_PLATFORMS"]].compactMap { $0 }.joined(separator: " ")
        guard !raw.contains("$("), !raw.contains("${") else { return nil }
        let values = raw.split(separator: " ").map { URL(fileURLWithPath: String($0)).lastPathComponent.lowercased() }
        let resolved = values.map { value -> String? in
            if value.hasPrefix("iphone") { return "ios" }
            if value.hasPrefix("macos") { return "macos" }
            if value.hasPrefix("appletv") { return "tvos" }
            if value.hasPrefix("watch") { return "watchos" }
            if value.hasPrefix("xr") { return "visionos" }
            return nil
        }
        guard !resolved.isEmpty, resolved.allSatisfy({ $0 != nil }) else { return nil }
        let platforms = Set(resolved.compactMap { $0 })
        return platforms.count == 1 ? platforms.first : nil
    }

    private static func aggregateStatus(_ values: [CheckStatus]) -> CheckStatus {
        if values.contains(.riskFound) { return .riskFound }
        if values.contains(.clueFound) { return .clueFound }
        if values.contains(.needsVerification) || values.isEmpty { return .needsVerification }
        return values.allSatisfy { $0 == .notApplicable } ? .notApplicable : .notFound
    }
}
