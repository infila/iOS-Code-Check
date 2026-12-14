import Foundation

extension BuildDiagnostics {
    /// Measurement coverage is decided by the caller; missing coverage stays nil.
    mutating func updateCounts(measured: Bool, compilerMeasured: Bool) {
        compilerErrors = compilerMeasured ? diagnostics.filter { $0.level == "error" && $0.phase == .compilation }.count : nil
        compilerWarnings = compilerMeasured ? diagnostics.filter { $0.level == "warning" && $0.phase == .compilation }.count : nil
        totalErrors = measured ? diagnostics.filter { $0.level == "error" }.count : nil
        totalWarnings = measured ? diagnostics.filter { $0.level == "warning" }.count : nil
    }

    func formattedCount(_ value: Int?) -> String {
        guard statisticsComplete else { return L10n.text("build.statistics.not_completed") }
        guard let value else { return L10n.text("common.unmeasured") }
        return String(value)
    }

    mutating func summarize(operation: ScanOperation?) throws {
        phaseCounts = []
        breakdowns = []
        guard totalErrors != nil else { return }
        phaseCounts = DiagnosticPhase.allCases.map { phase in
            DiagnosticPhaseCounts(phase: phase, errors: diagnostics.filter { $0.phase == phase && $0.level == "error" }.count,
                                  warnings: diagnostics.filter { $0.phase == phase && $0.level == "warning" }.count)
        }
        for level in ["error", "warning"] {
            try operation?.checkpoint()
            let items = diagnostics.filter { $0.level == level }
            for dimension in ["target", "module", "directory", "file"] {
                let counts = try items.reduce(into: [String: Int]()) { counts, item in
                    try operation?.checkpoint()
                    let key = item.groupName(for: dimension)
                    counts[key, default: 0] += 1
                }
                var groups: [DiagnosticCountGroup] = []
                for (name, count) in counts {
                    let share = (Double(count) / Double(items.count) * 1000.0).rounded() / 10.0
                    groups.append(DiagnosticCountGroup(name: name, count: count, sharePercent: share))
                }
                groups.sort { left, right in
                    left.count == right.count ? left.name < right.name : left.count > right.count
                }
                breakdowns.append(DiagnosticBreakdown(dimension: dimension, level: level, total: items.count, groups: groups))
            }
        }
    }
}
