import SwiftUI

struct DynamicMechanismView: View {
    @Environment(\.locale) private var locale
    let report: DynamicMechanismReport

    var body: some View {
        GroupBox(L10n.text("mechanisms.title")) {
            VStack(alignment: .leading, spacing: 10) {
                Text(report.summary).font(.headline)
                if report.state == .partial {
                    Text(L10n.text("mechanisms.partial")).font(.caption).foregroundStyle(.orange)
                }
                if !report.unreadableFiles.isEmpty {
                    Text(L10n.format("mechanisms.unreadable", String(report.unreadableFiles.count)))
                        .font(.caption).foregroundStyle(.orange)
                }
                if let lookups = report.lookupRecords, !lookups.isEmpty {
                    DisclosureGroup {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(DynamicLookupScanner.summary(for: lookups)).font(.caption)
                            ForEach([DynamicAPIIdentity.nonPublicName, .needsVerification, .publicName], id: \.self) { identity in
                                let matching = lookups.filter { ($0.dynamicLookup?.verification ?? .needsVerification) == identity }
                                if !matching.isEmpty {
                                    Text(L10n.format(identity.groupTitleKey, String(matching.count))).font(.caption).bold()
                                    ForEach(Array(matching.enumerated()), id: \.offset) { _, evidence in
                                        lookupView(evidence)
                                    }
                                }
                            }
                        }.padding(.top, 6)
                    } label: {
                        Text(L10n.format("mechanisms.category_summary", L10n.text("mechanisms.lookup.title"),
                            String(lookups.count), String(Set(lookups.map(\.file)).count)))
                    }
                }
                ForEach(DynamicMechanismCategory.allCases, id: \.self) { category in
                    let records = report.records.filter { $0.category == category }
                    if !records.isEmpty {
                        DisclosureGroup {
                            VStack(alignment: .leading, spacing: 10) {
                                ForEach(records) { record in
                                    recordView(record)
                                    if record.id != records.last?.id { Divider() }
                                }
                            }.padding(.top, 6)
                        } label: {
                            Text(L10n.format("mechanisms.category_summary", category.title, String(records.count),
                                String(Set(records.map(\.file)).count)))
                        }
                    }
                }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(4)
        }
    }

    private func lookupView(_ evidence: ScanEvidence) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(L10n.format("main.check.evidence", evidence.file,
                evidence.lines.isEmpty ? "" : ":" + evidence.lines.map(String.init).joined(separator: ",")
                    + (evidence.dynamicLookup.map { ":\($0.column)" } ?? ""), L10n.display(evidence.detail))).font(.caption)
            if let basis = evidence.dynamicLookup?.basis, let address = basis.url, let url = URL(string: address) {
                Link(basis.source, destination: url).font(.caption)
            }
            if (evidence.dynamicLookup?.verification ?? .needsVerification) == .needsVerification,
               let line = evidence.dynamicLookup?.sourceLine {
                sourceQuote(line)
            }
        }.textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
    }

    private func recordView(_ record: DynamicMechanismRecord) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(record.symbol).font(.callout).bold()
            Text("\(record.file):\(record.line):\(record.column)").font(.caption).foregroundStyle(.secondary)
            if record.conditional {
                Text(L10n.text("mechanisms.conditional")).font(.caption).foregroundStyle(.orange)
            }
            sourceQuote(record.sourceLine)
        }.textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
    }

    private func sourceQuote(_ line: String) -> some View {
        Text(line.trimmingCharacters(in: .whitespacesAndNewlines))
            .font(.system(.caption, design: .monospaced))
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(8)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
            .padding(.leading, 8)
    }
}
