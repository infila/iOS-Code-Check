import Foundation

/// Runtime-only index. The report retains the original ordered membership records.
/// Rebuilt for each scan, so a new project snapshot cannot reuse stale ownership.
struct ProjectMembershipIndex {
    private var targetsByID: [String: ProjectTargetMembership] = [:]
    private var ownersByPhase: [String: [String: [ProjectFileMembership]]] = [:]

    init(_ membership: ProjectMembership, operation: ScanOperation? = nil) throws {
        try operation?.checkpoint()
        for target in membership.targets {
            try operation?.checkpoint()
            if targetsByID[target.id] == nil { targetsByID[target.id] = target }
            for member in target.files {
                try operation?.checkpoint()
                guard let path = member.file else { continue }
                ownersByPhase[member.phaseKind, default: [:]][path, default: []].append(member)
            }
        }
    }

    func target(_ id: String) -> ProjectTargetMembership? { targetsByID[id] }

    func owners(of file: String, phase: String) -> [ProjectFileMembership] {
        ownersByPhase[phase]?[file] ?? []
    }
}
