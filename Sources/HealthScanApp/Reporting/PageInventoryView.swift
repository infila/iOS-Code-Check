import SwiftUI

struct PageInventoryView: View {
    @Environment(\.locale) private var locale
    let report: PageInventoryReport?

    var body: some View {
        GroupBox(L10n.text("pages.title")) {
            VStack(alignment: .leading, spacing: 10) {
                if let report {
                    if report.state == .skipped {
                        Text(L10n.text("static.test_targets.only_tests"))
                    } else if report.state == .unavailable {
                        Text(L10n.text("pages.unavailable"))
                    } else {
                        Text(L10n.format("pages.summary", number(report.pageCount))).font(.headline)
                        Text(L10n.format("pages.secondary_counts", number(report.candidateCount),
                            number(report.embeddedCount), number(report.containerCount))).font(.callout)
                        if report.dependencyPageCount ?? 0 > 0 {
                            Text(L10n.format("pages.dependency_count", number(report.dependencyPageCount))).font(.callout)
                        }
                    }
                    if !report.unresolvedEntries.isEmpty {
                        DisclosureGroup(L10n.format("pages.unresolved_count", String(report.unresolvedEntries.count))) {
                            ForEach(report.unresolvedEntries) { entry in
                                Text("\(entry.file):\(entry.line):\(entry.column)")
                                    .font(.caption).textSelection(.enabled)
                            }
                        }
                    }
                    ForEach(report.issues, id: \.self) { issue in
                        Text(issueText(issue))
                            .font(.caption).foregroundStyle(.orange).textSelection(.enabled)
                    }
                    if !report.records.isEmpty {
                        DisclosureGroup(L10n.text("pages.details")) {
                            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 8) {
                                GridRow {
                                    Text(L10n.text("pages.column.name"))
                                    Text(L10n.text("pages.column.implementation"))
                                    Text(L10n.text("pages.column.role"))
                                    Text(L10n.text("pages.column.location"))
                                }.font(.caption.bold())
                                ForEach(report.records) { record in
                                    GridRow(alignment: .top) {
                                        VStack(alignment: .leading, spacing: 3) {
                                            Text(record.name)
                                            if record.conditional { Text(L10n.text("pages.conditional")).foregroundStyle(.orange) }
                                            if record.origin == "dependency" { Text(L10n.text("pages.dependency")).foregroundStyle(.secondary) }
                                        }
                                        Text(record.implementationTitle)
                                        Text(record.role.title)
                                        Text(record.locations.map { "\($0.file):\($0.line):\($0.column)" }.joined(separator: "\n"))
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                    }.font(.caption).textSelection(.enabled)
                                }
                            }.padding(.top, 6)
                        }
                    }
                } else {
                    Text(L10n.text("pages.not_collected"))
                }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(4)
        }
    }

    private func number(_ value: Int?) -> String { value.map(String.init) ?? "—" }
    private func issueText(_ issue: PageScanIssue) -> String {
        switch issue.kind {
        case "unreadable": return L10n.format("pages.issue.unreadable", issue.file)
        case "parse_failed": return L10n.format("pages.issue.parse_failed", issue.file)
        default: return L10n.format("pages.issue.inventory_gap", issue.file)
        }
    }
}
