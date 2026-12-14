import Foundation

struct Finding: Codable, Hashable {
    var type: String        // Evidence kind, currently repository_literal_candidate.
    var symbol: String
    var severity: String    // Candidate information only; never an automatic compliance verdict.
    var file: String        // path relative to the scanned project root
    var lines: [Int]        // all matching line numbers, never code text
    var note: String
}

enum CheckGroup: String, Codable, CaseIterable, Hashable {
    case review, submission, lifecycle, buildDiagnostics

    var title: String {
        switch self {
        case .review: return L10n.text("report.group.review")
        case .submission: return L10n.text("report.group.submission")
        case .lifecycle: return L10n.text("report.group.lifecycle")
        case .buildDiagnostics: return L10n.text("report.group.build_diagnostics")
        }
    }
}

enum CheckStatus: String, LocalizedReportValue {
    case riskFound = "report.status.risk_found"
    case clueFound = "report.status.clue_found"
    case notFound = "report.status.not_found"
    case needsVerification = "common.needs_verification"
    case notApplicable = "report.status.not_applicable"

    // Keep existing JSON values separate from the wording shown to readers.
    var title: String {
        switch self {
        case .riskFound: return L10n.text("report.status_display.risk_found")
        case .clueFound: return L10n.text("report.status_display.clue_found")
        case .notFound: return L10n.text("report.status_display.not_found")
        case .needsVerification: return L10n.text("report.status_display.needs_verification")
        case .notApplicable: return L10n.text("report.status_display.not_applicable")
        }
    }

    var explanation: String {
        switch self {
        case .riskFound: return L10n.text("report.status_help.risk_found")
        case .clueFound: return L10n.text("report.status_help.clue_found")
        case .notFound: return L10n.text("report.status_help.not_found")
        case .needsVerification: return L10n.text("report.status_help.needs_verification")
        case .notApplicable: return L10n.text("report.status_help.not_applicable")
        }
    }
}

enum CheckSeverity: String, LocalizedReportValue {
    case information = "report.severity.information"
    case warning = "common.warning"
    case blocker = "report.severity.blocker"
}

struct ScanEvidence: Codable, Hashable {
    var file: String
    var lines: [Int] = []
    var kind: String
    var detail: String
    /// Recognized API name only; never a source excerpt, address or path literal.
    var symbol: String? = nil
    var dynamicLookup: DynamicLookupEvidence? = nil
}

struct DynamicLookupEvidence: Codable, Hashable {
    var column: Int
    /// object or method: this describes the extracted name, not its API visibility.
    var nameKind: String
    var name: String?
    var verification: DynamicAPIIdentity? = nil
    var verificationReason: String? = nil
    var basis: RuleBasis? = nil
    /// User-requested exception: the single physical call line, only when unresolved.
    var sourceLine: String? = nil
}

struct RuleBasis: Codable, Hashable {
    var source: String
    var url: String?
    var verifiedOn: String?
    var effectiveTime: String?
    var datePrecision: String?
}

struct CheckResult: Codable, Hashable, Identifiable {
    var id: String
    var group: CheckGroup
    var title: String
    var isPriority: Bool = true
    var status: CheckStatus = .needsVerification
    var severity: CheckSeverity = .information
    var summary: String
    var impact: String
    var applicability: String
    var checkedScope: String
    var uncoveredScope: [String]
    var missingInputs: [String]
    var evidence: [ScanEvidence] = []
    var basis: [RuleBasis]
    var suggestedAction: String
    var targetResults: [TargetCheckResult] = []
    var lifecycle: LifecycleAssessment? = nil
    var submission: SubmissionAssessment? = nil
}

struct TargetCheckResult: Codable, Hashable, Identifiable {
    var targetID: String
    var targetName: String
    var projectFile: String
    var productType: String
    var configuration: String
    /// Declared SDK/platform only, never a claim about the SDK used by a build.
    var declaredPlatform: String
    var result: CheckResult
    var id: String { targetID }
}

struct ScanReport: Codable, Hashable {
    var tool: String = "iOS Code Check"
    var version: String = "0.28.0"
    var schemaVersion: Int = 28
    var scanID: String = UUID().uuidString
    var scannedAt: String
    var project: String
    var context: ScanContextSummary
    var priorityChecks: [CheckResult]
    var findings: [Finding]
    var buildDiagnostics: BuildDiagnostics
    var directoryOverview: DirectoryOverview = DirectoryOverview()
    var dependencies: DependencyReport = DependencyReport()
    var dynamicMechanisms: DynamicMechanismReport? = nil
    var pageInventory: PageInventoryReport? = nil
    var deliveryFingerprint: DeliveryFingerprint? = nil

    var orderedPriorityChecks: [CheckResult] {
        priorityChecks.sorted {
            if $0.displayRank != $1.displayRank { return $0.displayRank < $1.displayRank }
            return $0.id < $1.id
        }
    }

    enum CodingKeys: String, CodingKey {
        case tool, version, schemaVersion, scanID, scannedAt, project, context, priorityChecks, findings
        case buildDiagnostics, directoryOverview, dependencies, dynamicMechanisms, pageInventory, deliveryFingerprint
    }
    private enum SummaryKeys: String, CodingKey { case riskSummary }
    func encode(to encoder: Encoder) throws {
        var out = encoder.container(keyedBy: CodingKeys.self)
        try out.encode(tool, forKey: .tool); try out.encode(version, forKey: .version)
        try out.encode(schemaVersion, forKey: .schemaVersion); try out.encode(scannedAt, forKey: .scannedAt)
        try out.encode(scanID, forKey: .scanID)
        try out.encode(project, forKey: .project); try out.encode(context, forKey: .context)
        try out.encode(priorityChecks, forKey: .priorityChecks)
        try out.encode(findings, forKey: .findings)
        try out.encode(buildDiagnostics, forKey: .buildDiagnostics)
        try out.encode(directoryOverview, forKey: .directoryOverview)
        try out.encode(dependencies, forKey: .dependencies)
        try out.encodeIfPresent(dynamicMechanisms, forKey: .dynamicMechanisms)
        try out.encodeIfPresent(pageInventory, forKey: .pageInventory)
        try out.encodeIfPresent(deliveryFingerprint, forKey: .deliveryFingerprint)
        var summary = encoder.container(keyedBy: SummaryKeys.self)
        try summary.encode(riskSummary, forKey: .riskSummary)
    }

    func jsonData() throws -> Data {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(self)
    }
}

extension CheckResult {
    /// Scene is presented as a child of Apple review; its stored rule group and
    /// detailed assessment remain unchanged for report consumers.
    var displayGroup: CheckGroup { id == "SCENE-01" ? .review : group }

    var displayRank: Int {
        switch status {
        case .riskFound: return 0
        case .clueFound: return 1
        case .needsVerification: return 3
        case .notFound, .notApplicable: return 4
        }
    }
}
