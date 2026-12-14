import Foundation

enum ScanWorkflowChecks {
    enum Failure: Error { case assertion(String) }
    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        func increment() { lock.lock(); value += 1; lock.unlock() }
        var count: Int { lock.lock(); defer { lock.unlock() }; return value }
    }
    private final class Gate: @unchecked Sendable {
        let started: AsyncStream<Void>
        private let continuation: AsyncStream<Void>.Continuation
        private let condition = NSCondition()
        private var released = false
        private var timedOut = false
        init() {
            let stream = AsyncStream<Void>.makeStream()
            started = stream.stream; continuation = stream.continuation
        }
        func block() {
            condition.lock(); continuation.yield(())
            while !released {
                if !condition.wait(until: Date().addingTimeInterval(5)) { timedOut = true; break }
            }
            condition.unlock()
        }
        var didTimeOut: Bool { condition.lock(); defer { condition.unlock() }; return timedOut }
        func release() { condition.lock(); released = true; condition.broadcast(); condition.unlock(); continuation.finish() }
    }

    @MainActor
    static func run() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("healthscan-workflow-" + UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        func expect(_ condition: @autoclosure () -> Bool, _ message: String) throws {
            if !condition() { throw Failure.assertion(message) }
        }
        func writeProject(at directory: URL) throws {
            let project = directory.appendingPathComponent("App.xcodeproj")
            try fm.createDirectory(at: project, withIntermediateDirectories: true)
            let objects: [String: Any] = [
                "P": ["isa": "PBXProject", "targets": ["T", "TT"]],
                "T": ["isa": "PBXNativeTarget", "name": "App", "productType": "com.apple.product-type.application", "buildConfigurationList": "C"],
                "TT": ["isa": "PBXNativeTarget", "name": "AppTests", "productType": "com.apple.product-type.bundle.unit-test", "buildConfigurationList": "C"],
                "C": ["isa": "XCConfigurationList", "buildConfigurations": ["R", "D"]],
                "R": ["isa": "XCBuildConfiguration", "name": "Release", "buildSettings": ["SDKROOT": "iphoneos"]],
                "D": ["isa": "XCBuildConfiguration", "name": "Debug", "buildSettings": ["SDKROOT": "iphoneos"]]
            ]
            try PropertyListSerialization.data(fromPropertyList: ["objects": objects, "rootObject": "P"], format: .xml, options: 0)
                .write(to: project.appendingPathComponent("project.pbxproj"))
            try Data("import Foundation\n".utf8).write(to: directory.appendingPathComponent("Main.swift"))
        }
        let first = root.appendingPathComponent("First")
        let second = root.appendingPathComponent("Second")
        try writeProject(at: first); try writeProject(at: second)
        let log = root.appendingPathComponent("build.log")
        let logText = "Command line invocation:\n /usr/bin/xcodebuild -scheme App -configuration Release build\nld: warning: fixture\n** BUILD SUCCEEDED **\n"
        try Data(logText.utf8).write(to: log)
        let builds = Counter()
        let preparations = Counter()
        var services = ScanWorkflowServices()
        let realPrepare = services.prepare
        services.prepare = { request, operation in preparations.increment(); return try realPrepare(request, operation) }
        services.build = { report, operation in
            builds.increment()
            return try Scanner.attachingBuildLog(at: log, into: report, operation: operation)
        }
        let workflow = ScanWorkflow(services: services)
        try expect(!workflow.canUseReport && !workflow.isBusy && workflow.report == nil, "Initial state")
        await workflow.scanProject(at: first)?.value
        let initial = workflow.report!
        try expect(initial.context.targets.count == 2 && initial.context.selectedTargetID == nil && initial.context.inspectsAllTargets,
                   "Apps and tests are scanned automatically without choosing a product")
        try expect(builds.count == 1 && preparations.count == 1, "One selection automatically starts one build and reads project once")
        try expect(initial.priorityChecks.count == 4 && initial.buildDiagnostics.totalWarnings == 1 && initial.directoryOverview.directories.first { $0.path == "." }?.codeLines == 1, "Merge diagnostics without losing static checks or directory statistics")
        try expect(initial.directoryOverview.directories.first?.warnings == 1, "Merged warning appears in overview")
        workflow.configuration = "Debug"
        try expect(!workflow.canUseReport && workflow.report == nil && !workflow.targets.isEmpty, "An uncached configuration clears the report and retains controls")
        try expect(workflow.exportReport(to: root.appendingPathComponent("stale.json")) == nil, "No export of another selection's report")
        workflow.configuration = "Release"
        try expect(workflow.report == initial && workflow.canUseReport, "Returning to a cached configuration restores the report immediately")
        workflow.configuration = "Absent"
        try expect(!workflow.canScanSelection, "No config fallback")
        workflow.configuration = "Release"
        print("PASS integrated workflow: automatic build / shared context / merged report / directory warning / selection isolation")

        let saved = root.appendingPathComponent("Missing/report.json")
        await workflow.exportReport(to: saved)?.value
        try expect(workflow.failure != nil && workflow.report == initial && workflow.canRetry, "Export failure retains merged report")
        try fm.createDirectory(at: saved.deletingLastPathComponent(), withIntermediateDirectories: true)
        await workflow.retry()?.value
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: saved)) as! [String: Any]
        try expect(json["directory_overview"] != nil && json["risk_summary"] != nil && workflow.lastExportURL == saved, "Export all sections atomically")
        await workflow.scanProject(at: root.appendingPathComponent("Absent"))?.value
        try expect(workflow.report == nil && workflow.projectURL?.path == root.appendingPathComponent("Absent").path && workflow.failure != nil, "Invalid new folder cannot show another project's report")
        await workflow.selectProject(at: first)?.value
        try expect(workflow.report == initial && workflow.lastExportURL == saved && workflow.failure == nil, "Return to the previous project's report and export link from memory")

        var unavailableServices = services
        unavailableServices.build = { _, _ in throw BuildCheckError.missingXcode }
        let unavailable = ScanWorkflow(services: unavailableServices)
        await unavailable.scanProject(at: first)?.value
        try expect(unavailable.report?.directoryOverview.directories.first { $0.path == "." }?.codeLines == initial.directoryOverview.directories.first { $0.path == "." }?.codeLines && unavailable.report?.priorityChecks.count == 4 && unavailable.failure == nil, "Missing Xcode does not discard other scan results")
        try expect(unavailable.report?.buildDiagnostics.requiresXcodeSetup == true && unavailable.report?.buildDiagnostics.compilerErrors == nil && unavailable.canUseReport, "Missing build is explicitly unmeasured and exportable")
        let unavailableJSON = try JSONSerialization.jsonObject(with: unavailable.report!.jsonData()) as! [String: Any]
        let unmeasured = unavailableJSON["build_diagnostics"] as! [String: Any]
        try expect(unmeasured["compiler_errors"] is NSNull && unmeasured["unavailable_reason"] != nil, "Export missing-Xcode reason and null count")
        let baseBuild = services.build
        await unavailable.scanProject(at: second)?.value
        try expect(unavailable.report?.project == second.path, "New project replaces report independently of target selection")
        print("PASS integrated workflow: missing Xcode / unresolved build / final export / failure preservation")

        let staticGate = Gate(), buildGate = Gate()
        defer { staticGate.release(); buildGate.release() }
        var parallelServices = services
        let realInspect = services.inspect
        parallelServices.inspect = { context in staticGate.block(); return try realInspect(context) }
        parallelServices.build = { report, operation in buildGate.block(); return try baseBuild(report, operation) }
        let parallel = ScanWorkflow(services: parallelServices)
        let scanning = parallel.scanProject(at: first)
        var staticStarted = staticGate.started.makeAsyncIterator()
        var buildStarted = buildGate.started.makeAsyncIterator()
        _ = await staticStarted.next(); _ = await buildStarted.next()
        try expect(!staticGate.didTimeOut && !buildGate.didTimeOut && parallel.isBusy && parallel.report == nil, "Static analysis and compilation start concurrently before either completes")
        staticGate.release()
        try expect(parallel.scanProject(at: second) == nil && !parallel.canUseReport, "No partial report or overlapping operation")
        buildGate.release()
        await scanning?.value
        try expect(parallel.report?.buildDiagnostics.totalWarnings == 1 && !parallel.isBusy, "Commit only merged final result")

        let stopGate = Gate()
        defer { stopGate.release() }
        var stoppingServices = services
        stoppingServices.build = { report, operation in
            if report.context.requestedConfiguration == "Debug" {
                stopGate.block()
                operation.update("晚到的构建进度", step: 4, totalSteps: 4)
            }
            return try baseBuild(report, operation)
        }
        let stopping = ScanWorkflow(services: stoppingServices)
        await stopping.scanProject(at: first)?.value
        let snapshot = stopping.report!
        stopping.configuration = "Debug"
        let delayed = stopping.scanSelection()
        var started = stopGate.started.makeAsyncIterator(); _ = await started.next()
        stopping.cancel()
        try expect(stopping.isBusy && stopping.isStopping && !stopping.canCancel && stopping.scanProject(at: second) == nil, "Wait for cancelled workers to stop before accepting new scan")
        stopGate.release(); await delayed?.value
        try expect(stopping.report == nil && !stopping.isBusy && stopping.wasCancelled, "Cancelled uncached selection stays empty without committing late output")
        stopping.configuration = "Release"
        try expect(stopping.report == snapshot, "Cancellation preserves other selections in memory")
        await stopping.scanProject(at: second)?.value
        try expect(stopping.projectURL?.path == second.path && stopping.report?.buildDiagnostics.totalWarnings == 1 && !stopping.wasCancelled, "Next scan commits new merged report")
        print("PASS integrated workflow: actual parallel start / final-only commit / cancellation joins workers / no overlap / late result isolation")

        let refreshGate = Gate(), refreshBuilds = Counter()
        defer { refreshGate.release() }
        var refreshServices = services
        refreshServices.build = { report, operation in
            refreshBuilds.increment()
            if refreshBuilds.count > 1 { refreshGate.block() }
            return try baseBuild(report, operation)
        }
        let refreshing = ScanWorkflow(services: refreshServices)
        await refreshing.scanProject(at: first)?.value
        let cachedBeforeRefresh = refreshing.report!
        let refresh = refreshing.scanSelection()
        var refreshStarted = refreshGate.started.makeAsyncIterator()
        _ = await refreshStarted.next()
        try expect(refreshing.report == cachedBeforeRefresh, "A rescan may show the cached report for the exact same selection")
        refreshing.cancel()
        refreshGate.release()
        await refresh?.value
        try expect(refreshing.report == cachedBeforeRefresh && refreshing.canRetry, "Cancelling a refresh preserves the current cached report")
        refreshing.configuration = "Debug"
        try expect(refreshing.report == nil && !refreshing.canRetry, "Selection changes discard retry actions belonging to the previous report")
        print("PASS cached refresh: same-selection snapshot / cancellation preserves cache / selection clears stale retry")

        let compilationStarted = DispatchSemaphore(value: 0)
        let stoppedAfterFailure = Counter()
        var failingServices = services
        failingServices.inspect = { context in
            if context.request.root.path == second.path {
                guard compilationStarted.wait(timeout: .now() + 5) == .success else { throw Failure.assertion("Compilation did not start in parallel") }
                throw ScanInputError.unreadableDirectory
            }
            return try realInspect(context)
        }
        failingServices.build = { report, operation in
            if report.project == second.path {
                compilationStarted.signal()
                do {
                    while true { try operation.checkpoint(); Thread.sleep(forTimeInterval: 0.01) }
                } catch {
                    stoppedAfterFailure.increment()
                    throw error
                }
            }
            return try baseBuild(report, operation)
        }
        let failing = ScanWorkflow(services: failingServices)
        await failing.scanProject(at: first)?.value
        let previous = failing.report!
        await failing.scanProject(at: second)?.value
        try expect(stoppedAfterFailure.count == 1 && failing.failure != nil && failing.report == nil && !failing.isBusy,
                   "Static failure cancels and joins active compilation without showing another project's report")
        await failing.selectProject(at: first)?.value
        try expect(failing.report == previous, "Static failure preserves the previous project in the memory cache")
        print("PASS integrated workflow: static failure stops active build and preserves cached reports")

        let exportGate = Gate()
        defer { exportGate.release() }
        var exportServices = services
        let realExport = services.export
        exportServices.export = { report, url, operation in exportGate.block(); try realExport(report, url, operation) }
        let saving = ScanWorkflow(services: exportServices)
        await saving.scanProject(at: first)?.value
        let destination = root.appendingPathComponent("atomic.json")
        let savingTask = saving.exportReport(to: destination)
        var exportStarted = exportGate.started.makeAsyncIterator(); _ = await exportStarted.next()
        saving.cancel()
        try expect(saving.isBusy && !saving.canCancel, "Atomic export cannot claim ambiguous cancellation")
        exportGate.release(); await savingTask?.value
        try expect(saving.lastExportURL == destination && fm.fileExists(atPath: destination.path), "Report saved only after write completes")
        let cancelled = ScanOperation(); cancelled.cancel()
        do { _ = try Scanner.scan(ScanRequest(root: first), operation: cancelled); throw Failure.assertion("Cancelled scan must unwind") }
        catch is CancellationError { }
        let child = cancelled.child(channel: "build")
        do { try child.checkpoint(); throw Failure.assertion("Child inherits cancellation") } catch is CancellationError { }
        print("PASS integrated workflow: atomic save / shared cancellation")
    }
}
