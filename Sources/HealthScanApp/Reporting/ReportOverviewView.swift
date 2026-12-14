import SwiftUI

struct ReportOverviewView: View {
    @Environment(\.locale) private var locale
    let report: ScanReport
    private let widths: [CGFloat?] = [nil, 60, 100, 95, 120]

    var body: some View {
        GroupBox(L10n.text("overview_view.title")) {
            VStack(alignment: .leading, spacing: 10) {
                if let fingerprint = report.deliveryFingerprint {
                    deliveryFingerprint(fingerprint)
                    Divider()
                }
                if report.buildDiagnostics.statisticsComplete {
                    Text(L10n.format("overview_view.build_summary", buildStatus,
                        count(report.buildDiagnostics.totalErrors), count(report.buildDiagnostics.totalWarnings)))
                        .font(.headline)
                } else {
                    Text(L10n.text("build.statistics.not_completed")).font(.headline)
                }
                if let blocker = report.buildDiagnostics.diagnostics.first(where: { $0.level == "error" }) {
                    Text(L10n.format("overview_view.first_build_error", blocker.message))
                        .font(.caption).foregroundStyle(.orange).textSelection(.enabled)
                }
                LazyVStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 8) {
                        cell(L10n.text("overview_view.directory_column"), 0)
                        cell(L10n.text("overview_view.files_column"), 1)
                        cell(L10n.text("overview.category.compiler_warnings"), 2)
                        cell(L10n.text("overview_view.lines_column"), 3)
                        cell(L10n.text("overview_view.language_share_column"), 4)
                    }.font(.caption).bold()
                    Divider()
                    ForEach(report.directoryOverview.displayedDirectories) { row in
                        HStack(spacing: 8) {
                            HStack(spacing: 5) {
                                if row.path != ".", row.kind == "directory" {
                                    Image(systemName: "folder").foregroundStyle(.secondary)
                                }
                                Text(row.label).lineLimit(1).truncationMode(.middle)
                            }
                            .padding(.leading, CGFloat(min(5, row.depth)) * 10)
                            .frame(maxWidth: .infinity, alignment: .leading).help(row.label)
                            cell(row.fileCount.map(String.init) ?? "—", 1)
                            cell(count(row.compilerWarnings), 2)
                            cell(row.codeLinesText, 3)
                            cell(row.languageShareText, 4)
                        }
                        .font(.caption).monospacedDigit()
                        .padding(.vertical, 4)
                        .background(row.path == "." ? Color.secondary.opacity(0.1) : Color.clear)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(4)
        }
    }

    private func deliveryFingerprint(_ fingerprint: DeliveryFingerprint) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(L10n.text("fingerprint.title")).font(.headline)
            Text(L10n.format("fingerprint.rule", fingerprint.algorithm, fingerprint.ruleVersion))
                .font(.callout).textSelection(.enabled)
            if fingerprint.status == .complete, let value = fingerprint.value {
                Text(value)
                    .font(.system(.body, design: .monospaced))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(L10n.format("fingerprint.file_count", String(fingerprint.fileCount))).font(.callout)
            } else {
                Text(L10n.text("fingerprint.incomplete"))
                    .foregroundStyle(.orange)
                ForEach(fingerprint.issues, id: \.self) { issue in
                    Text(L10n.format("fingerprint.issue", issue.path, issue.reason.title, localizing: [1]))
                        .font(.callout).textSelection(.enabled)
                }
            }
        }
    }

    private func cell(_ text: String, _ index: Int) -> some View {
        Text(text)
            .frame(width: widths[index], alignment: index == 0 ? .leading : .trailing)
            .frame(maxWidth: index == 0 ? .infinity : nil, alignment: .leading)
    }
    private var buildStatus: String {
        let status = report.buildDiagnostics.buildStatus
        if status.isFailure {
            return L10n.text("overview_view.build_failed")
        }
        if status == .succeeded { return L10n.text("overview_view.build_succeeded") }
        return status.title
    }
    private func count(_ value: Int?) -> String {
        report.buildDiagnostics.formattedCount(value)
    }
}
