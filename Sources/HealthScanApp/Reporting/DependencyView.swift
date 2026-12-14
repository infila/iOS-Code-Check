import SwiftUI

struct DependencyView: View {
    @Environment(\.locale) private var locale
    let report: DependencyReport
    private let managerWidth: CGFloat = 130
    private let nameWidth: CGFloat = 160
    private let statusWidth: CGFloat = 100

    private var managers: [String] {
        var seen = Set<String>()
        return report.records.map(\.manager).filter { seen.insert($0).inserted }
    }

    var body: some View {
        GroupBox(L10n.text("dependencies.title")) {
            VStack(alignment: .leading, spacing: 10) {
                Text(report.records.isEmpty ? L10n.text("dependencies.empty") :
                    L10n.format("dependencies.summary", String(report.records.count),
                        String(report.records.filter { $0.state == .missing }.count)))
                    .font(.headline)
                if !report.records.isEmpty {
                    HStack(spacing: 0) {
                        Text(L10n.text("dependencies.manager")).padding(.leading, 10)
                            .frame(width: managerWidth, alignment: .leading)
                        Text(L10n.text("dependencies.library")).padding(.leading, 10)
                            .frame(width: nameWidth, alignment: .leading)
                        Text(L10n.text("dependencies.reference_url")).padding(.leading, 10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Text(L10n.text("dependencies.status")).frame(width: statusWidth)
                    }.font(.caption).bold()
                    Divider()
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(managers, id: \.self) { manager in
                            managerGroup(manager)
                            Divider()
                        }
                    }
                }
                ForEach(report.notes, id: \.self) { note in
                    Text(L10n.display(note)).font(.caption).foregroundStyle(.orange).textSelection(.enabled)
                }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(4)
        }
    }

    private func managerGroup(_ manager: String) -> some View {
        let rows = report.records.filter { $0.manager == manager }
        return HStack(alignment: .top, spacing: 0) {
            // The first column spans the group's rows; row dividers stop at it.
            Text(manager).font(.callout).padding(.horizontal, 10).padding(.vertical, 8)
                .frame(width: managerWidth, alignment: .leading)
            Divider()
            VStack(alignment: .leading, spacing: 0) {
                ForEach(rows) { row in
                    HStack(spacing: 0) {
                        Text(row.name).font(.callout)
                            .padding(.leading, 10)
                            .frame(width: nameWidth, alignment: .leading)
                            .textSelection(.enabled)
                        Text(row.referenceURLText).font(.callout)
                            .lineLimit(2).truncationMode(.middle)
                            .padding(.horizontal, 10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                            .help(row.referenceURLText)
                        Image(systemName: row.state == .missing ? "xmark.circle.fill" : "checkmark.circle.fill")
                            .foregroundStyle(row.state == .missing ? Color.red : Color.green)
                            .font(.body)
                            .frame(width: statusWidth)
                            .accessibilityLabel(row.statusTitle)
                            .help(row.statusTitle)
                    }.padding(.vertical, 8)
                    if row.id != rows.last?.id { Divider() }
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}
