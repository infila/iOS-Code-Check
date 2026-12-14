import Foundation

enum ScanIndexChecks {
    enum Failure: Error { case assertion(String) }

    static func run() throws {
        func expect(_ value: @autoclosure () -> Bool, _ message: String) throws {
            if !value() { throw Failure.assertion(message) }
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("healthscan-index-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        var context = try ProjectContextBuilder.build(ScanRequest(root: root))
        context.files = ["B.swift", "Unreadable.swift", "A.m", "Included.cpp"]
        context.contents = [
            "B.swift": Data("let a: UIWebView?; let b: UIWebView?\r\n// 🚀 UIWebView\nlet c: UIWebView?\nclass Screen: UIWindowSceneDelegate {}\n".utf8),
            "A.m": Data([0xFF]) + Data(" UIWebView\n".utf8),
            "Included.cpp": Data("UIWebView *view;\n".utf8)
        ]
        let index = try StaticEvidenceIndex(context)
        let evidence = try index.reviewEvidence(for: "REVIEW-01", in: context)
        try expect(evidence.map(\.file) == ["B.swift", "Included.cpp"]
            && evidence.map(\.lines) == [[1, 3], [1]],
            "Real review evidence preserves file order and Unicode/CRLF positions, skips comments and unreadable UTF-8, and includes C++")
        var scoped = context
        scoped.files = ["B.swift"]
        scoped.contents = ["B.swift": Data("// snapshot changed for the next scan\n".utf8)]
        let reused = try index.reviewEvidence(for: "REVIEW-01", in: scoped)
        let scenes = try index.lifecycleSources(in: scoped)
        try expect(reused.map(\.lines) == [[1, 3]] && scenes.first?.types.first?.name == "Screen"
            && scenes.first?.types.first?.line == 4,
            "Review and Scene queries reuse the original snapshot without reading changed contents")
        let refreshed = try Scanner.scan(scoped)
        try expect(refreshed.priorityChecks.first { $0.id == "REVIEW-01" }?.evidence.isEmpty == true,
            "A new scan rebuilds its index; previous evidence cannot leak into a changed snapshot")

        func member(_ target: String, _ phase: String, _ file: String?, _ id: String) -> ProjectFileMembership {
            ProjectFileMembership(targetID: target, targetName: target, projectFile: "P.xcodeproj/project.pbxproj",
                phaseID: phase, phaseKind: phase, buildFileID: id, referenceID: id,
                file: file, conditions: id == "conditional" ? ["configuration condition"] : [], pathNote: "")
        }
        func target(_ name: String, _ files: [ProjectFileMembership]) -> ProjectTargetMembership {
            ProjectTargetMembership(id: name, targetName: name, projectFile: "P.xcodeproj/project.pbxproj", productType: "framework",
                configuration: "Release", files: files, linkedTargetIDs: [], embeddedTargetIDs: [], buildDependencyTargetIDs: [],
                resourceInventoryComplete: true, conditions: [], issues: [])
        }
        let a = member("App", "sources", "Shared.swift", "A")
        let conditional = member("App", "sources", "Shared.swift", "conditional")
        let b = member("SDK", "sources", "Shared.swift", "B")
        let resource = member("SDK", "resources", "Shared.swift", "R")
        let membership = ProjectMembership(targets: [target("App", [a, conditional, member("App", "sources", nil, "unresolved")]),
            target("SDK", [b, resource])])
        let ownership = try ProjectMembershipIndex(membership)
        try expect(ownership.owners(of: "Shared.swift", phase: "sources") == [a, conditional, b]
            && ownership.owners(of: "Shared.swift", phase: "resources") == [resource]
            && ownership.owners(of: "Missing.swift", phase: "sources").isEmpty
            && ownership.target("SDK") == membership.targets[1] && ownership.target("missing") == nil,
            "Ownership lookup retains order, shared/conditional entries and separate phases; unknown members stay unknown")

        let cancelled = ScanOperation(); cancelled.cancel()
        scoped.operation = cancelled
        func expectCancellation(_ work: () throws -> Void) throws {
            do { try work(); throw Failure.assertion("Index work must honor cancellation") }
            catch is CancellationError { }
        }
        try expectCancellation { _ = try StaticEvidenceIndex(scoped) }
        try expectCancellation { _ = try index.reviewEvidence(for: "REVIEW-01", in: scoped) }
        try expectCancellation { _ = try index.lifecycleSources(in: scoped) }
        try expectCancellation { _ = try ProjectMembershipIndex(membership, operation: cancelled) }
        scoped.files = []
        try expectCancellation { _ = try StaticEvidenceIndex(scoped) }
        try expectCancellation { _ = try index.reviewEvidence(for: "REVIEW-01", in: scoped) }
        try expectCancellation { _ = try index.lifecycleSources(in: scoped) }
        try expectCancellation { _ = try ProjectMembershipIndex(ProjectMembership(), operation: cancelled) }
        print("PASS scan indexes: immutable shared evidence / complete ordered positions / next-scan refresh / Scene declarations / ownership phases and conditions / cancellation")
    }
}
