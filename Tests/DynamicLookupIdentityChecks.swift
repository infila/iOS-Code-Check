import Foundation

enum DynamicLookupIdentityChecks {
    enum Failure: Error { case assertion(String) }
    static func run() throws {
        func expect(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
            if try !condition() { throw Failure.assertion(message) }
        }
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("healthscan-api-identity-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let lines = [
            "// 🚀 neighbouring-source-must-not-export",
            "NSClassFromString(\"UIView\")",
            "NSClassFromString(\"_WKProcessPoolConfiguration\")",
            "  let selector = NSSelectorFromString(\"setTitle:\") // 待核实的原始行",
            "NSClassFromString(fromServer)",
            "NSClassFromString(\"_NotInRules\")",
            "NSClassFromString(\"ThirdParty.CustomView\")",
            "let unrelated = \"other-source-must-not-export\"",
            "NSClassFromString(\"_WKWebsiteDataStoreConfiguration\"); NSClassFromString(fromServer)"]
        let source = lines.joined(separator: "\r\n") + "\r\n"
        let file = root.appendingPathComponent("Lookup.swift")
        try Data(source.utf8).write(to: file)
        var context = try ProjectContextBuilder.build(ScanRequest(root: root))
        let index = try StaticEvidenceIndex(context)
        // Classification and code lines both come from the original shared snapshot.
        try Data("NSClassFromString(changedAfterScan)\n".utf8).write(to: file)
        context.contents["Lookup.swift"] = Data("NSClassFromString(changedAfterScan)\n".utf8)
        let mechanisms = try DynamicMechanismScanner.report(context, evidence: index, testFilter: TestTargetFilter(context))
        let records = mechanisms.lookupRecords!
        func lookup(_ line: Int) -> DynamicLookupEvidence { records.first { $0.lines == [line] }!.dynamicLookup! }
        try expect(lookup(2).verification == .publicName && lookup(2).sourceLine == nil
            && lookup(2).basis?.source.contains("UIView.h") == true, "Public class names retain SDK declaration evidence and omit source")
        try expect(lookup(3).verification == .nonPublicName && lookup(3).sourceLine == nil
            && lookup(3).basis?.url == DynamicAPIIdentityRules.privateProjectURL
            && lookup(3).basis?.source.contains("Private") == true,
            "A private catalog name retains the evidenced risk classification, never a proven runtime violation")
        for line in [4, 5, 6, 7] {
            try expect(lookup(line).verification == .needsVerification && lookup(line).sourceLine == lines[line - 1],
                "Pending selector, external input, underscore and third-party name preserve exactly their original call line")
        }
        try expect(lookup(4).verificationReason?.contains("接收对象") == true && lookup(6).verificationReason?.contains("不代表非公开接口") == true,
            "A selector without a receiver and an unknown name never become private merely by their spelling")
        let sameLine = records.filter { $0.lines == [9] }
        try expect(sameLine.count == 2 && sameLine.filter { $0.dynamicLookup?.sourceLine != nil }.count == 1
            && sameLine.first { $0.dynamicLookup?.sourceLine != nil }?.dynamicLookup?.sourceLine == lines[8],
            "Same-line calls retain distinct classifications and the single physical pending source line")
        try expect(DynamicLookupScanner.summary(for: records).contains("命中非公开类名 2 处，待核实 5 处，已收录公开类名 1 处"),
            "Summary reports each classification without treating all extracted names as private")
        var report = try Scanner.scan(context)
        report.dynamicMechanisms = mechanisms
        let json = String(decoding: try report.jsonData(), as: UTF8.self)
        try expect(json.contains("source_line") && json.contains("fromServer") && json.contains("verification_reason")
            && !json.contains("neighbouring-source-must-not-export") && !json.contains("other-source-must-not-export")
            && !json.contains("changedAfterScan"), "Export includes requested call lines, never neighbouring code or later disk edits")
        let roundTrip = try JSONDecoder().decode(DynamicMechanismReport.self, from: JSONEncoder().encode(mechanisms))
        try expect(roundTrip == mechanisms, "Identity reasons, source lines and rule basis round trip in the independent report")
        let oldLookup = Data(#"{"column":1,"nameKind":"object","name":"UIView"}"#.utf8)
        let old = try JSONDecoder().decode(DynamicLookupEvidence.self, from: oldLookup)
        try expect(old.verification == nil && old.sourceLine == nil, "Existing name-only evidence remains readable without inventing verification")

        let collisions = """
        // class UIView {}
        let text = "class _WKWebsiteDataStoreConfiguration {}"
        @objc(_WKProcessPoolConfiguration) class LocalWrapper: NSObject {}
        class UIView: NSObject {}
        """
        let declarations = DynamicAPIIdentityRules.declaredNames(collisions)
        try expect(declarations.contains("UIView") && declarations.contains("_WKProcessPoolConfiguration")
            && !declarations.contains("_WKWebsiteDataStoreConfiguration"), "Collision index excludes comments/strings and includes ObjC runtime aliases")
        let publicCollision = DynamicAPIIdentityRules.verify(records.first { $0.lines == [2] }!, declarations: declarations)
        let rawPrivate = try DynamicLookupScanner.scan(source, file: "Lookup.swift", operation: nil).first { $0.lines == [3] }!
        let privateCollision = DynamicAPIIdentityRules.verify(rawPrivate, declarations: declarations)
        try expect(publicCollision.dynamicLookup?.verification == .needsVerification
            && privateCollision.dynamicLookup?.verification == .needsVerification && privateCollision.dynamicLookup?.sourceLine == lines[2],
            "Same-name source declarations do not claim a system identity")
        // Real integrated scans detect collisions in another file, not only at the lookup site.
        try Data(source.utf8).write(to: file)
        try Data(collisions.utf8).write(to: root.appendingPathComponent("Types.swift"))
        let integrated = try Scanner.scanProject(at: root)
        let identity = integrated.dynamicMechanisms!.lookupRecords!
        try expect(identity.first { $0.lines == [3] && $0.dynamicLookup != nil }?.dynamicLookup?.verification == .needsVerification,
            "Cross-file custom aliases suppress unproven non-public classification")
        try expect(integrated.priorityChecks.allSatisfy { $0.evidence.allSatisfy { $0.dynamicLookup == nil }
                && $0.targetResults.allSatisfy { $0.result.evidence.allSatisfy { $0.dynamicLookup == nil } } }
            && integrated.findings.allSatisfy { !$0.type.contains("dynamic_lookup") }
            && integrated.priorityChecks.first { $0.id == "REVIEW-01" }?.severity == .information,
            "Lookup evidence no longer affects Apple review, per-target review, findings or its severity")
        let exported = try JSONSerialization.jsonObject(with: integrated.jsonData()) as! [String: Any]
        try expect(((exported["dynamic_mechanisms"] as? [String: Any])?["lookup_records"] as? [[String: Any]])?.count == 8
            && !String(decoding: JSONSerialization.data(withJSONObject: exported["priority_checks"]!), as: UTF8.self).contains("dynamic_lookup"),
            "Lookups export once under dynamic mechanisms, never under priority checks")
        // Duplicate shared-source observations collapse without target attribution.
        let pending = privateCollision
        let displayed = DynamicLookupScanner.lookupEvidence([pending, pending], found: true)
        try expect(displayed.count == 1 && displayed[0].dynamicLookup?.sourceLine == lines[2],
            "Shared source and identity evidence render once without adding target attribution")
        for (name, reference) in DynamicAPIIdentityRules.publicClasses {
            let raw = ScanEvidence(file: "F", kind: "review_dynamic_lookup_candidate", detail: "", dynamicLookup:
                DynamicLookupEvidence(column: 1, nameKind: "object", name: name, sourceLine: "fixture"))
            let checked = DynamicAPIIdentityRules.verify(raw, declarations: [])
            try expect(!reference.header.isEmpty && checked.dynamicLookup?.verification == .publicName && checked.dynamicLookup?.basis?.verifiedOn != nil,
                "Every public catalog name has recorded declaration provenance")
        }
        print("PASS dynamic API identity: verified public/private names / unknown and selector conservatism / cross-file collisions / exact CRLF and Unicode call line / immutable snapshot / export and legacy decoding / shared targets")
    }
}
