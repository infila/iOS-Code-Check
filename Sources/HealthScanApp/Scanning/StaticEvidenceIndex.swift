import Foundation

/// Immutable evidence from one scan's file snapshot. Targets filter the same evidence;
/// they never decode shared sources again.
struct StaticEvidenceIndex {
    private var review: [String: [String: [ScanEvidence]]] = [:]
    private var lifecycle: [String: LifecycleSource.File] = [:]
    private var dynamicMechanisms: [String: [DynamicMechanismRecord]] = [:]
    private var dynamicLookups: [String: [ScanEvidence]] = [:]
    private(set) var readableSourceFiles: Set<String> = []
    /// Conservative collision check across the read snapshot, including dependencies.
    private(set) var lookupDeclarationNames: Set<String> = []

    init(_ context: ScanContext) throws {
        try context.operation?.checkpoint()
        for path in context.files {
            try context.operation?.checkpoint()
            if ScanText.supportedSourceExtensions.contains((path as NSString).pathExtension),
               let data = context.contents[path], let source = String(data: data, encoding: .utf8) {
                readableSourceFiles.insert(path)
                review[path] = try ReviewScanner.sourceEvidence(source, file: path, operation: context.operation)
                lookupDeclarationNames.formUnion(DynamicAPIIdentityRules.declaredNames(source))
                lifecycle[path] = try LifecycleSource.parse(source, file: path, operation: context.operation)
                dynamicMechanisms[path] = try DynamicMechanismScanner.sourceRecords(source, file: path, operation: context.operation)
                dynamicLookups[path] = try DynamicLookupScanner.scan(source, file: path, operation: context.operation)
            }
        }
    }

    func dynamicLookupRecords(in context: ScanContext) throws -> [ScanEvidence] {
        try context.operation?.checkpoint()
        return try Set(context.files).sorted().flatMap { path in
            try context.operation?.checkpoint()
            return (dynamicLookups[path] ?? []).map { DynamicAPIIdentityRules.verify($0, declarations: lookupDeclarationNames) }
        }
    }

    func dynamicMechanismRecords(in context: ScanContext) throws -> [DynamicMechanismRecord] {
        try context.operation?.checkpoint()
        return try Set(context.files).sorted().flatMap { path in
            try context.operation?.checkpoint()
            return dynamicMechanisms[path] ?? []
        }
    }

    func lifecycleSources(in context: ScanContext) throws -> [LifecycleSource.File] {
        try context.operation?.checkpoint()
        return try context.files.compactMap { path in
            try context.operation?.checkpoint()
            return lifecycle[path]
        }
    }

    func reviewEvidence(for rule: String, in context: ScanContext) throws -> [ScanEvidence] {
        try context.operation?.checkpoint()
        return try context.files.flatMap { path in
            try context.operation?.checkpoint()
            return review[path]?[rule] ?? []
        }
    }
}

/// Runtime-only preparation shared by static inspection and post-build enrichment.
/// Constructed after test-purpose filtering, so excluded declarations cannot leak back in.
struct StaticScanPreparation {
    let testFilter: TestTargetFilter
    let evidence: StaticEvidenceIndex
    let membership: ProjectMembershipIndex
    let pageInventory: PageInventoryReport

    init(_ context: ScanContext) throws {
        testFilter = try TestTargetFilter(context)
        let priority = testFilter.priorityContext(context)
        evidence = try StaticEvidenceIndex(priority)
        membership = try ProjectMembershipIndex(priority.summary.membership, operation: context.operation)
        pageInventory = try PageInventoryScanner.scan(context, testFilter: testFilter)
    }
}
