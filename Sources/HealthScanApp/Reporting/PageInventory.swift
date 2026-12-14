import Foundation

enum PageRole: String, Codable, CaseIterable, Hashable {
    case page, candidate, embedded, container

    var title: String {
        switch self {
        case .page: return L10n.text("pages.role.page")
        case .candidate: return L10n.text("pages.role.candidate")
        case .embedded: return L10n.text("pages.role.embedded")
        case .container: return L10n.text("pages.role.container")
        }
    }
}

struct PageLocation: Codable, Hashable {
    var file: String
    var line: Int
    var column: Int
}

struct PageRecord: Codable, Hashable, Identifiable {
    var id: String
    var name: String
    /// objc, swift, swiftui or interface_builder. Resources supplement the language.
    var implementation: String
    /// code, storyboard or xib.
    var layout: String
    var role: PageRole
    var locations: [PageLocation]
    /// A shared implementation does not merge distinct resource layouts.
    var sharedSourceID: String?
    var conditional: Bool
    /// Known dependency paths are separated; unknown origin is never called first-party.
    var origin: String

    var implementationTitle: String {
        let language = ["objc": "ObjC", "swift": "Swift", "swiftui": "SwiftUI",
                        "interface_builder": "Interface Builder"][implementation] ?? implementation
        let resource: String
        switch layout {
        case "storyboard": resource = L10n.text("pages.layout.storyboard")
        case "xib": resource = L10n.text("pages.layout.xib")
        default: resource = L10n.text("pages.layout.code")
        }
        return language + " · " + resource
    }
}

struct PageUnresolvedEntry: Codable, Hashable, Identifiable {
    var file: String
    var line: Int
    var column: Int
    /// A location of an unparsed entry, never an inferred number of pages.
    var kind: String
    var id: String { "\(file):\(line):\(column):\(kind)" }
}

struct PageScanIssue: Codable, Hashable {
    var file: String
    /// unreadable, parse_failed or inventory_gap.
    var kind: String
}

struct PageInventoryReport: Codable, Hashable {
    enum State: String, Codable { case scanned, partial, unavailable, skipped }
    var state: State
    var checkedFiles: Int
    var excludedTestTargets: [String]
    var records: [PageRecord]
    var unresolvedEntries: [PageUnresolvedEntry]
    var issues: [PageScanIssue]

    /// Null for unavailable/skipped scans. Partial results describe observations only.
    var pageCount: Int? { count(.page) }
    var candidateCount: Int? { count(.candidate) }
    var embeddedCount: Int? { count(.embedded) }
    var containerCount: Int? { count(.container) }
    var dependencyPageCount: Int? {
        measured ? records.filter { $0.role == .page && $0.origin == "dependency" }.count : nil
    }
    private var measured: Bool { state == .scanned || state == .partial }
    private func count(_ role: PageRole) -> Int? {
        measured ? records.filter { $0.role == role && $0.origin != "dependency" }.count : nil
    }

    enum CodingKeys: String, CodingKey {
        case state, checkedFiles, excludedTestTargets, records, unresolvedEntries, issues
        case pageCount, candidateCount, embeddedCount, containerCount, dependencyPageCount
    }

    init(state: State, checkedFiles: Int = 0, excludedTestTargets: [String] = [],
         records: [PageRecord] = [], unresolvedEntries: [PageUnresolvedEntry] = [], issues: [PageScanIssue] = []) {
        self.state = state; self.checkedFiles = checkedFiles; self.excludedTestTargets = excludedTestTargets
        self.records = records; self.unresolvedEntries = unresolvedEntries; self.issues = issues
    }

    init(from decoder: Decoder) throws {
        let data = try decoder.container(keyedBy: CodingKeys.self)
        state = try data.decode(State.self, forKey: .state)
        checkedFiles = try data.decode(Int.self, forKey: .checkedFiles)
        excludedTestTargets = try data.decode([String].self, forKey: .excludedTestTargets)
        records = try data.decode([PageRecord].self, forKey: .records)
        unresolvedEntries = try data.decode([PageUnresolvedEntry].self, forKey: .unresolvedEntries)
        issues = try data.decode([PageScanIssue].self, forKey: .issues)
    }

    func encode(to encoder: Encoder) throws {
        var data = encoder.container(keyedBy: CodingKeys.self)
        try data.encode(state, forKey: .state); try data.encode(checkedFiles, forKey: .checkedFiles)
        try data.encode(excludedTestTargets, forKey: .excludedTestTargets)
        try data.encode(records, forKey: .records); try data.encode(unresolvedEntries, forKey: .unresolvedEntries)
        try data.encode(issues, forKey: .issues)
        try data.encode(pageCount, forKey: .pageCount); try data.encode(candidateCount, forKey: .candidateCount)
        try data.encode(embeddedCount, forKey: .embeddedCount); try data.encode(containerCount, forKey: .containerCount)
        try data.encode(dependencyPageCount, forKey: .dependencyPageCount)
    }
}
