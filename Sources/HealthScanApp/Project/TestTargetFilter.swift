import Foundation

/// A deliberately coarse purpose filter, not a classification of every test file.
/// Uses the scan's source snapshot and explicit membership; never runs tests.
struct TestTargetFilter {
    var targetIDs: Set<String> = []
    var exclusiveFiles: Set<String> = []
    var targetNames: [String] = []
    var onlyTests = false

    init(_ context: ScanContext) throws {
        for target in context.summary.targets {
            try context.operation?.checkpoint()
            var isTest = target.productType.contains("test") || Self.testName(target.name)
            if !isTest, let member = context.summary.membership.targets.first(where: { $0.id == target.id }) {
                for file in member.files where ["sources", "headers"].contains(file.phaseKind) {
                    try context.operation?.checkpoint()
                    guard let path = file.file, let data = context.contents[path],
                          ScanText.supportedSourceExtensions.contains((path as NSString).pathExtension),
                          let text = String(data: data, encoding: .utf8) else { continue }
                    let code = ScanText.filteredSource(text)
                    if LifecycleSource.matches(#"(?m)^\s*(?:@testable\s+)?import\s+(?:class\s+)?XCTest\b|(?:\bclass|@interface)\s+\w+\s*:\s*[^\n{]*\bXCTestCase\b|^\s*#\s*(?:import|include)\s*<XCTest/"#, code)
                        || (LifecycleSource.matches(#"(?m)^\s*import\s+Testing\b"#, code)
                            && LifecycleSource.matches(#"@(?:Test|Suite)\b"#, code)) {
                        isTest = true; break
                    }
                }
            }
            if isTest { targetIDs.insert(target.id); targetNames.append(target.name) }
        }
        var owners: [String: Set<String>] = [:]
        for member in context.summary.membership.targets {
            try context.operation?.checkpoint()
            for file in member.files.compactMap(\.file) { owners[file, default: []].insert(member.id) }
        }
        exclusiveFiles = Set(owners.compactMap { path, ids in ids.isSubset(of: targetIDs) ? path : nil })
        let inspected = context.summary.inspectsAllTargets ? context.summary.targets.map(\.id)
            : context.summary.selectedTargetID.map { [$0] } ?? []
        onlyTests = !inspected.isEmpty && inspected.allSatisfy { targetIDs.contains($0) }
        targetNames = Array(Set(targetNames)).sorted()
    }

    var note: String { L10n.format("static.test_targets.skipped", targetNames.joined(separator: "、")) }

    func priorityContext(_ original: ScanContext) -> ScanContext {
        var context = original
        context.files = onlyTests ? [] : original.files.filter { !exclusiveFiles.contains($0) }
        context.summary.targets.removeAll { targetIDs.contains($0.id) }
        context.summary.membership.targets.removeAll { targetIDs.contains($0.id) }
        return context
    }

    func decorate(_ checks: [CheckResult]) -> [CheckResult] {
        guard !targetIDs.isEmpty else { return checks }
        return checks.map { original in
            var check = original
            check.checkedScope += "\n" + note
            if onlyTests {
                check.status = .notApplicable; check.severity = .information
                check.summary = L10n.text("static.test_targets.only_tests")
                check.evidence = []; check.targetResults = []; check.missingInputs = []
                check.lifecycle = nil; check.submission = nil
            }
            return check
        }
    }

    func priorityBuild(_ original: BuildDiagnostics) -> BuildDiagnostics {
        var build = original
        build.targetCoverage.removeAll { targetIDs.contains($0.id) }
        return build
    }

    private static func testName(_ name: String) -> Bool {
        if name.lowercased().hasPrefix("testflight") { return false }
        return LifecycleSource.matches(#"(?i)(?:^|[_\s.-])(?:tests?|testcases?|ui[_ -]?tests?|unit[_ -]?tests?)(?:$|[_\s.-])"#, name)
            || LifecycleSource.matches(#"(?:Tests?|TestCases?|UITests?|UnitTests?)$|^(?:Test|UITest|UnitTest)(?=[A-Z_ .-])"#, name)
    }
}
