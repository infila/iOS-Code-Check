import Foundation
import Combine

/// Concrete worker functions, injected only to exercise cancellation/error races without UI automation.
struct ScanWorkflowServices {
    var select: @Sendable (ScanRequest, ScanOperation) throws -> ScanContextSummary = { try ProjectContextBuilder.selection($0, operation: $1) }
    var prepare: @Sendable (ScanRequest, ScanOperation) throws -> ScanContext = { try ProjectContextBuilder.build($0, operation: $1) }
    var inspect: @Sendable (ScanContext) throws -> ScanReport = { try Scanner.scan($0) }
    var build: @Sendable (ScanReport, ScanOperation) throws -> ScanReport = { try XcodeBuildRunner().check($0, operation: $1) }
    var export: @Sendable (ScanReport, URL, ScanOperation) throws -> Void = { report, url, operation in
        operation.update(L10n.text("workflow.progress.generate_json"), step: 1, totalSteps: 2)
        let data = try report.jsonData()
        operation.update(L10n.text("workflow.progress.save_json"), step: 2, totalSteps: 2)
        try data.write(to: url, options: .atomic)
    }
    func scan(_ request: ScanRequest, operation: ScanOperation) async throws -> ScanReport {
        operation.update(L10n.text("workflow.progress.prepare"), step: 1, totalSteps: 3)
        let prepared = try prepare(request, operation)
        try operation.checkpoint()
        var staticContext = prepared
        let staticControl = operation.child(channel: "static")
        let buildControl = operation.child(channel: "build")
        staticContext.operation = staticControl
        let context = staticContext
        let input = Scanner.buildInput(prepared)
        let inspect = self.inspect
        let build = self.build
        let inspection = Task.detached(priority: .userInitiated) {
            var preparedStatic = context
            preparedStatic.staticPreparation = try StaticScanPreparation(preparedStatic)
            let result = try inspect(preparedStatic)
            staticControl.update(L10n.text("workflow.progress.static_complete"), step: 6, totalSteps: 6)
            return (result, preparedStatic)
        }
        let compilation = Task.detached(priority: .userInitiated) {
            do {
                guard !input.context.targets.isEmpty else {
                    throw BuildCheckError.unavailable(L10n.text("workflow.missing_build_input"))
                }
                let result = try build(input, buildControl)
                buildControl.update(L10n.text("workflow.progress.build_complete"), step: 4, totalSteps: 4)
                return result
            } catch is CancellationError { throw CancellationError() }
            catch {
                try buildControl.checkpoint()
                buildControl.update(L10n.text("workflow.progress.build_unfinished"), step: 4, totalSteps: 4)
                return Scanner.unavailableBuild(error, in: input)
            }
        }
        do {
            let (scanned, preparedStatic) = try await inspection.value
            let built = try await compilation.value
            try operation.checkpoint()
            operation.update(L10n.text("workflow.progress.merge"), step: 3, totalSteps: 3)
            return try Scanner.mergingBuild(built, into: scanned, context: preparedStatic)
        } catch {
            operation.cancel()
            _ = try? await inspection.value
            _ = try? await compilation.value
            throw error
        }
    }

}

@MainActor
final class ScanWorkflow: ObservableObject {
    enum Activity { case selecting, scanning, exporting }
    struct Failure {
        var title: String
        var message: String
        var input: String
        var needsXcode = false
    }
    private enum RetryAction {
        case select(URL), scan(ScanRequest), export(URL)
    }
    private enum Output {
        case selected(ScanContextSummary, URL), scanned(ScanReport, ScanRequest), exported(URL)
    }
    private struct ReportKey: Hashable {
        var project: URL
        var configuration: String
    }
    private struct ProjectSelection {
        var targets: [ScanTarget]
        var configuration: String
    }
    private struct CachedReport {
        var report: ScanReport
        var exportURL: URL?
    }

    @Published private(set) var isStopping = false
    @Published private(set) var staticProgress: ScanOperationProgress?
    @Published private(set) var buildProgress: ScanOperationProgress?
    @Published private(set) var projectURL: URL?
    @Published private(set) var report: ScanReport?
    @Published private(set) var reportRevision = 0
    @Published private(set) var targets: [ScanTarget] = []
    @Published var configuration = "Release" {
        didSet { if configuration != oldValue { selectionChanged() } }
    }
    @Published private(set) var activity: Activity?
    @Published private(set) var progress: ScanOperationProgress?
    @Published private(set) var failure: Failure?
    @Published private(set) var wasCancelled = false
    @Published private(set) var lastExportURL: URL?
    @Published private(set) var statusMessage = L10n.text("workflow.initial")

    private let services: ScanWorkflowServices
    private var activeID: UUID?
    private var control: ScanOperation?
    private var task: Task<Void, Never>?
    private var retryAction: RetryAction?
    // Session only: neither reports nor selection history are serialized or restored.
    private var reports: [ReportKey: CachedReport] = [:]
    private var projects: [URL: ProjectSelection] = [:]
    private var applyingSelection = false

    init(services: ScanWorkflowServices = ScanWorkflowServices()) { self.services = services }

    var isBusy: Bool { activity != nil }
    var canCancel: Bool { isBusy && activity != .exporting && !isStopping }
    var availableConfigurations: [String] { Array(Set(targets.flatMap { $0.configurations.map(\.name) })).sorted() }
    var canScanSelection: Bool { !isBusy && projectURL != nil && availableConfigurations.contains(configuration) }
    var canUseReport: Bool { report != nil && !isBusy }
    var canRetry: Bool {
        guard !isBusy, let retryAction else { return false }
        switch retryAction {
        case .scan, .select: return true
        case .export: return canUseReport
        }
    }

    private var reportKey: ReportKey? {
        projectURL.map { ReportKey(project: $0, configuration: configuration) }
    }
    private func selectionChanged() {
        guard !applyingSelection, !isBusy, let projectURL else { return }
        projects[projectURL] = ProjectSelection(targets: targets, configuration: configuration)
        showCachedReport()
    }
    private func showCachedReport() {
        let cached = reportKey.flatMap { reports[$0] }
        report = cached?.report
        lastExportURL = cached?.exportURL
        reportRevision += 1
        failure = nil
        retryAction = nil
        wasCancelled = false
    }
    private func applySelection(_ selection: ProjectSelection, project: URL) {
        applyingSelection = true
        projectURL = project
        targets = selection.targets
        configuration = selection.configuration
        applyingSelection = false
        projects[project] = selection
        showCachedReport()
    }

    /// Selection only: a cache miss clears the report and waits for an explicit scan.
    @discardableResult
    func selectProject(at url: URL) -> Task<Void, Never>? {
        guard !isBusy else { return nil }
        let project = url.standardizedFileURL.resolvingSymlinksInPath()
        if let selection = projects[project], !selection.targets.isEmpty {
            applySelection(selection, project: project)
            return nil
        }
        applySelection(ProjectSelection(targets: [], configuration: "Release"), project: project)
        let select = services.select
        return start(.selecting, message: L10n.text("workflow.selecting"), retry: .select(project)) {
            .selected(try select(ScanRequest(root: project), $0), project)
        }
    }

    @discardableResult
    func scanProject(at root: URL) -> Task<Void, Never>? {
        guard !isBusy else { return nil }
        let project = root.standardizedFileURL.resolvingSymlinksInPath()
        applySelection(ProjectSelection(targets: projects[project]?.targets ?? [], configuration: "Release"), project: project)
        return startScan(ScanRequest(root: project))
    }
    @discardableResult
    func scanSelection() -> Task<Void, Never>? {
        guard canScanSelection, let projectURL else { return nil }
        return startScan(ScanRequest(root: projectURL, configuration: configuration))
    }
    private func startScan(_ request: ScanRequest) -> Task<Void, Never>? {
        let services = self.services
        return start(.scanning, message: L10n.format("workflow.scanning", "\(request.root.lastPathComponent)"), retry: .scan(request)) {
            .scanned(try await services.scan(request, operation: $0), request)
        }
    }

    @discardableResult
    func exportReport(to url: URL) -> Task<Void, Never>? {
        guard canUseReport, let report else { return nil }
        let service = services.export
        return start(.exporting, message: L10n.text("workflow.exporting"), retry: .export(url)) {
            try service(report, url, $0)
            return .exported(url)
        }
    }

    func dismissFailure() {
        failure = nil
        retryAction = nil
        wasCancelled = false
    }

    func cancel() {
        guard canCancel else { return }
        control?.cancel()
        isStopping = true
        statusMessage = L10n.text("main.stopping")
    }
    private func completeCancellation() {
        task?.cancel()
        // Invalidate before allowing another operation. Late results/progress cannot replace the report.
        finish()
        failure = nil
        wasCancelled = true
        statusMessage = report == nil ? L10n.text("workflow.cancelled.no_report") : L10n.text("workflow.cancelled.previous_report")
    }
    @discardableResult
    func retry() -> Task<Void, Never>? {
        guard canRetry, let retryAction else { return nil }
        switch retryAction {
        case .select(let url): return selectProject(at: url)
        case .scan(let request): return startScan(request)
        case .export(let url): return exportReport(to: url)
        }
    }

    private func start(_ activity: Activity, message: String, retry: RetryAction,
                       work: @escaping @Sendable (ScanOperation) async throws -> Output) -> Task<Void, Never>? {
        guard !isBusy else { return nil }
        let id = UUID()
        activeID = id
        self.activity = activity
        progress = nil
        staticProgress = nil
        buildProgress = nil
        failure = nil
        wasCancelled = false
        retryAction = retry
        statusMessage = message
        let operation = ScanOperation { [weak self] update in
            Task { @MainActor in
                guard let self, self.activeID == id else { return }
                if update.channel == "static", update.sequence > (self.staticProgress?.sequence ?? 0) { self.staticProgress = update }
                if update.channel == "build", update.sequence > (self.buildProgress?.sequence ?? 0) { self.buildProgress = update }
                if update.sequence > (self.progress?.sequence ?? 0) { self.progress = update }
            }
        }
        control = operation
        let worker = Task.detached(priority: .userInitiated) {
            try operation.checkpoint()
            return try await work(operation)
        }
        let waiter = Task { @MainActor [weak self] in
            do {
                let output = try await worker.value
                try operation.checkpoint()
                guard let self, self.activeID == id else { return }
                switch output {
                case .selected(let summary, let project):
                    self.applySelection(ProjectSelection(targets: summary.targets,
                        configuration: summary.requestedConfiguration), project: project)
                case .scanned(let report, let request):
                    let project = (request.containerURL ?? request.root).standardizedFileURL.resolvingSymlinksInPath()
                    let key = ReportKey(project: project,
                        configuration: report.context.requestedConfiguration)
                    self.reports[key] = CachedReport(report: report)
                    self.applySelection(ProjectSelection(targets: report.context.targets,
                        configuration: key.configuration), project: project)
                    self.statusMessage = report.context.targets.isEmpty
                        ? L10n.text("workflow.complete.no_product")
                        : (report.buildDiagnostics.unavailableReason == nil ? L10n.text("workflow.complete.success") : L10n.text("workflow.complete.build_unfinished"))
                case .exported(let url):
                    self.lastExportURL = url
                    if let key = self.reportKey { self.reports[key]?.exportURL = url }
                    self.statusMessage = L10n.format("workflow.exported", "\(url.lastPathComponent)")
                }
                self.finish()
                self.retryAction = nil
            } catch is CancellationError {
                guard let self, self.activeID == id else { return }
                if self.activity != .exporting { self.completeCancellation() }
                else {
                    self.failure = Failure(title: L10n.text("workflow.export_interrupted"), message: L10n.text("workflow.export_interrupted_message"), input: L10n.text("workflow.current_report"))
                    self.statusMessage = L10n.text("workflow.export_cancelled")
                    self.finish()
                }
            } catch {
                guard let self, self.activeID == id else { return }
                let title: String
                switch activity {
                case .selecting: title = L10n.text("workflow.selection_failed")
                case .scanning: title = L10n.text("workflow.scan_failed")
                case .exporting: title = L10n.text("workflow.export_failed")
                }
                let input: String
                switch retry {
                case .select(let url): input = url.path
                case .scan(let request): input = request.root.path + " · " + request.configuration
                case .export(let url): input = url.path
                }
                self.failure = Failure(title: title, message: error.localizedDescription, input: input,
                                       needsXcode: (error as? BuildCheckError)?.needsXcode ?? false)
                self.statusMessage = L10n.join([title,
                    self.report == nil ? L10n.text("workflow.retry") : L10n.text("workflow.previous_report_preserved")], separator: " · ")
                self.finish()
            }
        }
        task = waiter
        return waiter
    }

    private func finish() {
        activeID = nil
        control = nil
        task = nil
        activity = nil
        isStopping = false
        progress = nil
        staticProgress = nil
        buildProgress = nil
    }
}
