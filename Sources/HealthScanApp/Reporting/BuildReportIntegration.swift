import Foundation

extension ScanReport {
    /// Replace one scan's build result and refresh every presentation of its counts.
    func replacingBuild(_ build: BuildDiagnostics, checks: [CheckResult]) -> ScanReport {
        var result = self
        result.buildDiagnostics = build
        result.priorityChecks.removeAll { $0.group == .buildDiagnostics }
        result.priorityChecks += checks.filter { $0.group == .buildDiagnostics }
        result.directoryOverview = directoryOverview.merging(build, project: project)
        return result
    }
}
