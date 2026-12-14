import Foundation

enum ReportCacheChecks {
    enum Failure: Error { case assertion(String) }
    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        func increment() { lock.lock(); value += 1; lock.unlock() }
        var count: Int { lock.lock(); defer { lock.unlock() }; return value }
    }

    @MainActor
    static func run() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("healthscan-cache-" + UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        func expect(_ condition: @autoclosure () -> Bool, _ message: String) throws {
            if !condition() { throw Failure.assertion(message) }
        }
        func write(_ path: String, _ text: String) throws {
            let url = root.appendingPathComponent(path)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        for project in ["App", "Other"] {
            try write(project + ".xcodeproj/project.pbxproj", """
            { objects = {
                P = { isa = PBXProject; targets = (APP, KIT); };
                APP = { isa = PBXNativeTarget; name = App; productType = "com.apple.product-type.application"; buildConfigurationList = C; };
                KIT = { isa = PBXNativeTarget; name = Kit; productType = "com.apple.product-type.framework"; buildConfigurationList = C; };
                C = { isa = XCConfigurationList; buildConfigurations = (R, D); };
                R = { isa = XCBuildConfiguration; name = Release; };
                D = { isa = XCBuildConfiguration; name = Debug; };
            }; rootObject = P; }
            """)
        }
        try write("Sources/Main.swift", "import Foundation\n")
        try write("App.xcworkspace/contents.xcworkspacedata", "<Workspace><FileRef location='group:App.xcodeproj'/></Workspace>")
        let app = root.appendingPathComponent("App.xcodeproj")
        let other = root.appendingPathComponent("Other.xcodeproj")
        let workspace = root.appendingPathComponent("App.xcworkspace")
        let builds = Counter(), inspections = Counter(), preparations = Counter(), selections = Counter()
        var services = ScanWorkflowServices()
        let select = services.select, prepare = services.prepare, inspect = services.inspect
        services.select = { request, operation in selections.increment(); return try select(request, operation) }
        services.prepare = { request, operation in preparations.increment(); return try prepare(request, operation) }
        services.inspect = { context in inspections.increment(); return try inspect(context) }
        services.build = { report, _ in
            builds.increment()
            return Scanner.unavailableBuild(BuildCheckError.unavailable("fixture: no real build"), in: report)
        }
        let workflow = ScanWorkflow(services: services)
        await workflow.selectProject(at: app)?.value
        try expect(workflow.projectURL?.path == app.path && workflow.report == nil && workflow.canScanSelection
                   && selections.count == 1 && preparations.count == 0 && inspections.count == 0 && builds.count == 0,
                   "Selection loads configuration controls and never scans automatically")
        await workflow.scanSelection()?.value
        let release = workflow.report!
        try expect(release.context.inspectsAllTargets && release.context.selectedTargetID == nil
                   && release.priorityChecks.filter { $0.group != .buildDiagnostics }.allSatisfy { $0.targetResults.count == 2 },
                   "The cache contains one whole-project report, including every target")
        let destination = root.appendingPathComponent("export.json")
        await workflow.exportReport(to: destination)?.value
        workflow.configuration = "Debug"
        try expect(workflow.report == nil && !workflow.canUseReport && workflow.lastExportURL == nil
                   && workflow.targets.count == 2 && workflow.canScanSelection && builds.count == 1,
                   "Uncached configuration clears report/export UI while retaining controls")
        try write("Sources/Main.swift", "import Foundation\nlet debug = 1\n")
        await workflow.scanSelection()?.value
        let debug = workflow.report!
        workflow.configuration = "Release"
        try expect(workflow.report == release && workflow.lastExportURL == destination && builds.count == 2,
                   "Cached configuration restores its snapshot and export link without scanning")
        let changing = workflow.selectProject(at: other)
        try expect(workflow.report == nil && !workflow.canUseReport, "Changing projects clears the report immediately")
        await changing?.value
        try expect(workflow.report == nil && workflow.targets.count == 2 && builds.count == 2,
                   "Same-named targets in another project cannot borrow this report")
        await workflow.selectProject(at: app)?.value
        try expect(workflow.configuration == "Release" && workflow.report == release,
                   "Returning to a project restores its last configuration and cached whole-project report")
        await workflow.selectProject(at: workspace)?.value
        try expect(workflow.report == nil && workflow.targets.count == 2,
                   "Workspace and project cannot share reports even when target IDs match")
        await workflow.scanSelection()?.value
        let workspaceReport = workflow.report!
        await workflow.selectProject(at: app)?.value
        try expect(workflow.report == release && workflow.report != workspaceReport, "Container identity is part of the cache key")
        try write("Sources/Main.swift", "import Foundation\nlet updated = 2\nlet extra = 3\n")
        await workflow.scanSelection()?.value
        let updated = workflow.report!
        try expect(updated.directoryOverview.directories.first { $0.path == "." }?.codeLines == 3 && updated != release && workflow.lastExportURL == nil,
                   "Rescan replaces only the current configuration and resets its export link")
        workflow.configuration = "Debug"
        try expect(workflow.report == debug, "Other configurations remain cached")
        workflow.configuration = "Release"
        try expect(workflow.report == updated && inspections.count == 4 && builds.count == 4,
                   "Only explicit scans invoke workers; returning uses the refreshed snapshot")
        let reopened = ScanWorkflow(services: services)
        try expect(reopened.projectURL == nil && reopened.report == nil, "New session has no selection or reports")
        await reopened.selectProject(at: app)?.value
        try expect(reopened.report == nil && reopened.lastExportURL == nil && builds.count == 4,
                   "A new session never reloads reports, including exported ones")
        try expect(fm.fileExists(atPath: destination.path), "Explicit exports survive independently of memory reports")
        print("PASS report cache: all-target report / container-config isolation / immediate blank state / snapshot and export / rescan replacement / fresh session")
    }
}
