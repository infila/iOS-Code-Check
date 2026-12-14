import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct ContentView: View {
    @StateObject private var workflow = ScanWorkflow()
    @StateObject private var environment = ScanEnvironment()
    @AppStorage(L10n.languagePreferenceKey) private var language = AppLanguage.english
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hasStartedScan = false
    @State private var dockProgress: CGFloat = 0
    @State private var showsScanDetails = false

    var body: some View {
        ScrollViewReader { proxy in
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text(L10n.text("main.app_title")).font(.largeTitle).bold()
                    Spacer()
                    HStack(spacing: 6) {
                        Image(systemName: "globe").foregroundStyle(.secondary)
                        Picker(L10n.text("main.language"), selection: $language) {
                            ForEach(AppLanguage.allCases) { option in
                                Text(option.nativeName).tag(option)
                            }
                        }
                        .pickerStyle(.menu)
                        .labelsHidden()
                        .frame(width: 145)
                        .help(L10n.text("main.language"))
                        .disabled(workflow.isBusy)
                    }
                }
                GeometryReader { _ in
                    ZStack(alignment: .topLeading) {
                        scanContent
                            .opacity(showsScanDetails ? 1 : 0)
                            .allowsHitTesting(showsScanDetails)
                            .disabled(!showsScanDetails)
                            .accessibilityHidden(!showsScanDetails)
                        if workflow.projectURL != nil {
                            projectControls
                        } else {
                            projectSelection.transition(.opacity)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(20)
            .environment(\.locale, language.locale)
            .animation(.easeInOut(duration: 0.2), value: workflow.activity)
            .animation(.easeInOut(duration: 0.2), value: workflow.report != nil)
            .animation(.easeInOut(duration: 0.2), value: workflow.failure != nil)
            .animation(.easeInOut(duration: 0.2), value: workflow.projectURL)
            .animation(.easeInOut(duration: 0.2), value: environment.isChecking)
            .onChange(of: workflow.reportRevision) { _, _ in
                proxy.scrollTo("report-top", anchor: .top)
            }
            .onDisappear { workflow.cancel() }
            .task { await environment.checkIfNeeded() }
        }
    }

    private var scanContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            if hasStartedScan {
                // Reserve the toolbar's space while its actual controls stay in one overlay.
                Color.clear.frame(height: 32).allowsHitTesting(false)
            }
            if workflow.projectURL != nil {
                selectionIssue.transition(.opacity)
                if hasStartedScan {
                    environmentStatus.transition(.opacity)
                    buildNotice.transition(.opacity)
                }
            }
            if workflow.isBusy {
                operationStatus.transition(.opacity)
            }
            if let failure = workflow.failure {
                failureBox(failure).transition(.opacity)
            }
            if workflow.wasCancelled, workflow.canRetry {
                HStack {
                    Text(L10n.text("main.cancelled")).font(.callout)
                    Button(L10n.text("main.retry")) { workflow.retry() }
                }
                .transition(.opacity)
            }
            if let report = workflow.report {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        ReportOverviewView(report: report).id("report-top")
                        PageInventoryView(report: report.pageInventory)
                        DependencyView(report: report.dependencies)
                        if let mechanisms = report.dynamicMechanisms {
                            DynamicMechanismView(report: mechanisms)
                        }
                        priorityBox(report)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .transition(.opacity)
                HStack {
                    Spacer()
                    Button(L10n.text("main.export_report"), action: exportJSON)
                        .disabled(!workflow.canUseReport)
                    Spacer()
                }
                .overlay(alignment: .trailing) {
                    if let url = workflow.lastExportURL {
                        Button(L10n.text("main.show_in_finder")) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                            .font(.footnote)
                            .help(url.path)
                    }
                }
                .transition(.opacity)
            } else {
                Spacer()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var projectSelection: some View {
        VStack(spacing: 14) {
            Button(action: pickProject) {
                Label(L10n.text("main.select_folder"), systemImage: "folder")
                    .font(.title3.weight(.semibold))
                    .padding(.horizontal, 24).padding(.vertical, 12)
            }
            .buttonStyle(.borderedProminent).controlSize(.large)
            .disabled(!environment.isReady)
            Text(L10n.text("main.project_formats"))
                .font(.callout).foregroundStyle(.secondary)
            environmentStatus.transition(.opacity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var projectControls: some View {
        // These controls keep their identities throughout the transition.
        // Only their positions change; progress updates cannot replace the moving views.
        ProjectControlsLayout(dockProgress: dockProgress, isDocked: hasStartedScan) {
            Button(L10n.text("main.change_project"), action: pickProject)
                .buttonStyle(.borderedProminent).fixedSize()
                .disabled(workflow.isBusy || !environment.isReady)
                .opacity(!hasStartedScan || showsScanDetails ? 1 : 0)
                .accessibilityHidden(hasStartedScan && !showsScanDetails)
                .transaction {
                    if !showsScanDetails {
                        $0.animation = nil
                        $0.disablesAnimations = true
                    }
                }
            projectPath
            configurationPicker
                .opacity(!hasStartedScan || showsScanDetails ? 1 : 0)
                .accessibilityHidden(hasStartedScan && !showsScanDetails)
                .transaction {
                    if !showsScanDetails {
                        $0.animation = nil
                        $0.disablesAnimations = true
                    }
                }
            scanButton(compact: hasStartedScan)
            VStack(spacing: 8) {
                if !hasStartedScan {
                    environmentStatus
                    if workflow.activity == .selecting {
                        ProgressView(L10n.display(workflow.statusMessage)).controlSize(.small)
                    } else {
                        selectionIssue
                    }
                    if let failure = workflow.failure { failureBox(failure) }
                }
            }
            .frame(maxWidth: 520)
            .transition(.opacity)
        }
        .disabled(hasStartedScan && !showsScanDetails)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.7), value: dockProgress)
        .transaction {
            // A newly inserted layout can receive provisional bounds near the top.
            // Never animate the first layout or metadata/configuration changes before scanning.
            if !hasStartedScan {
                $0.animation = nil
                $0.disablesAnimations = true
            }
        }
    }

    @ViewBuilder
    private var environmentStatus: some View {
        if environment.isChecking {
            ProgressView(L10n.text("environment.checking"))
                .controlSize(.small).font(.callout)
        } else if let reason = environment.failureReason {
            VStack(alignment: .leading, spacing: 10) {
                Label(L10n.text("environment.unavailable"), systemImage: "exclamationmark.triangle")
                    .font(.callout.weight(.semibold))
                Text(L10n.display(reason)).font(.callout).textSelection(.enabled)
                HStack {
                    XcodeSetupView()
                    Spacer()
                    Button(L10n.text("environment.recheck")) {
                        Task { await environment.check() }
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
            .padding(12).frame(maxWidth: 520, alignment: .leading)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
        } else if let info = environment.info, !info.warnings().isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Label(L10n.text("environment.version_warning"), systemImage: "exclamationmark.triangle")
                    .font(.callout.weight(.semibold)).foregroundStyle(.orange)
                Text(info.versionSummary).font(.callout)
                ForEach(info.warnings(), id: \.self) { Text($0).font(.callout) }
                Text(L10n.text("environment.can_scan")).font(.caption).foregroundStyle(.secondary)
                HStack {
                    XcodeSetupView()
                    Spacer()
                    Button(L10n.text("environment.recheck_versions")) {
                        Task { await environment.check() }
                    }
                }
            }
            .padding(12).frame(maxWidth: 520, alignment: .leading)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
        }
    }

    @ViewBuilder
    private var buildNotice: some View {
        if let build = workflow.report?.buildDiagnostics, let reason = build.unavailableReason {
            VStack(alignment: .leading, spacing: 5) {
                Text(L10n.format("main.build_unfinished", L10n.display(reason))).font(.callout)
                if build.requiresXcodeSetup {
                    HStack {
                        XcodeSetupView()
                    }
                }
            }
        }
    }

    private var projectPath: some View {
        Text(workflow.projectURL?.path ?? "")
            .lineLimit(1).truncationMode(.middle).font(.caption)
            .help(workflow.projectURL?.path ?? "")
    }

    private func scanButton(compact: Bool) -> some View {
        Button(action: startScan) {
            Text(showsScanDetails && workflow.report != nil ? L10n.text("main.rescan") : L10n.text("main.start_scan"))
                .font(compact ? .body : .title3.weight(.semibold))
                .padding(.horizontal, compact ? 12 : 28)
                .padding(.vertical, compact ? 5 : 16)
                .frame(minWidth: compact ? nil : 220)
                .foregroundStyle(compact ? Color.primary : Color.white)
                .background(compact ? Color.primary.opacity(0.07) : Color.accentColor,
                            in: RoundedRectangle(cornerRadius: compact ? 6 : 28))
        }
        .buttonStyle(.plain)
        .fixedSize()
        .disabled(!workflow.canScanSelection || !environment.isReady)
        .opacity(workflow.canScanSelection && environment.isReady ? 1 : 0.5)
        .help(L10n.text("main.rescan_help"))
    }

    private func startScan() {
        // Start the actual workers immediately; the transition never delays scanning.
        guard workflow.scanSelection() != nil else { return }
        guard !hasStartedScan else { return }
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.7), completionCriteria: .removed) {
            hasStartedScan = true
            dockProgress = 1
        } completion: {
            // Reveal the toolbar and the latest progress/report only after movement finishes.
            withAnimation(.easeInOut(duration: 0.25)) {
                showsScanDetails = true
            }
        }
    }

    private var configurationPicker: some View {
        Picker(L10n.text("main.configuration"), selection: $workflow.configuration) {
            if !workflow.availableConfigurations.contains(workflow.configuration) {
                Text(L10n.format("main.configuration_missing", L10n.format("main.configuration_label", workflow.configuration)))
                    .tag(workflow.configuration)
            }
            ForEach(workflow.availableConfigurations, id: \.self) {
                Text(L10n.format("main.configuration_label", $0)).tag($0)
            }
        }
        .labelsHidden().frame(width: 150)
        .fixedSize().disabled(workflow.isBusy)
    }

    @ViewBuilder
    private var selectionIssue: some View {
        if workflow.targets.isEmpty {
            Text(L10n.text("main.products_missing"))
                .font(.caption).foregroundStyle(.secondary)
        } else if !workflow.availableConfigurations.contains(workflow.configuration) {
            Text(L10n.text("main.configuration_invalid"))
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var operationStatus: some View {
        GroupBox {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 4) {
                    if workflow.isStopping {
                        ProgressView(L10n.text("main.stopping"))
                    } else if workflow.staticProgress != nil || workflow.buildProgress != nil {
                        progressLine(L10n.text("main.static_scan"), workflow.staticProgress)
                        progressLine(L10n.text("build.phase.compilation"), workflow.buildProgress)
                    } else if let progress = workflow.progress {
                        Text(L10n.format("main.stage_progress", "\(progress.step)", "\(progress.totalSteps)", L10n.display(progress.stage))).font(.callout).bold()
                        ProgressView(value: progress.fraction).progressViewStyle(.linear)
                        if !progress.detail.isEmpty { Text(L10n.display(progress.detail)).font(.caption).foregroundStyle(.secondary) }
                    } else { ProgressView(L10n.display(workflow.statusMessage)) }
                }
                Spacer()
                if workflow.canCancel { Button(L10n.text("main.cancel")) { workflow.cancel() }.keyboardShortcut(.cancelAction) }
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(4)
        }
    }

    private func progressLine(_ title: String, _ value: ScanOperationProgress?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title + " · " + (value.map { L10n.display($0.stage) } ?? L10n.text("main.preparing"))).font(.callout)
            if let value, !value.detail.isEmpty { Text(L10n.display(value.detail)).font(.caption).foregroundStyle(.secondary) }
        }
    }

    private func failureBox(_ failure: ScanWorkflow.Failure) -> some View {
        GroupBox(L10n.display(failure.title)) {
            VStack(alignment: .leading, spacing: 8) {
                Text(L10n.display(failure.message)).font(.callout).textSelection(.enabled)
                Text(L10n.format("main.input", failure.input)).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                HStack {
                    if failure.needsXcode {
                        XcodeSetupView()
                    }
                    Button(L10n.text("main.retry_operation")) { workflow.retry() }.disabled(!workflow.canRetry)
                    Button(L10n.text("main.dismiss")) { workflow.dismissFailure() }
                }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(3)
        }
    }

    private func priorityBox(_ report: ScanReport) -> some View {
        GroupBox(L10n.text("main.priority.title")) {
            VStack(alignment: .leading, spacing: 14) {
                ForEach(orderedGroups(report), id: \.self) { group in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(group.title).font(.headline)
                        ForEach(report.orderedPriorityChecks.filter { $0.displayGroup == group }) { check in
                            checkRow(check)
                        }
                    }
                    if group != orderedGroups(report).last { Divider() }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(4)
        }
    }

    private func orderedGroups(_ report: ScanReport) -> [CheckGroup] {
        CheckGroup.allCases.filter { group in
            group != .buildDiagnostics && report.priorityChecks.contains { $0.displayGroup == group }
        }.sorted { left, right in
            let l = report.priorityChecks.filter { $0.displayGroup == left }.map(\.displayRank).min() ?? 3
            let r = report.priorityChecks.filter { $0.displayGroup == right }.map(\.displayRank).min() ?? 3
            return l == r ? CheckGroup.allCases.firstIndex(of: left)! < CheckGroup.allCases.firstIndex(of: right)! : l < r
        }
    }

    @ViewBuilder
    private func checkRow(_ check: CheckResult) -> some View {
        if check.id == "SCENE-01" {
            VStack(alignment: .leading, spacing: 3) {
                ForEach(Array(LifecycleScanner.conciseDescriptions(for: check).enumerated()), id: \.offset) { _, text in
                    Text(text).font(.callout)
                }
            }
        } else if check.id == "BUILD-02" {
            VStack(alignment: .leading, spacing: 6) {
                if check.targetResults.count != 1 {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(L10n.format("submission.view.overview", check.status.title))
                            .fontWeight(.semibold).help(check.status.explanation)
                        Text(L10n.display(check.summary))
                    }
                }
                ForEach(check.targetResults) { target in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(L10n.format("submission.view.target", target.targetName, target.configuration, target.result.status.title))
                            .fontWeight(.semibold).help(target.result.status.explanation)
                        Text(L10n.display(target.result.summary))
                    }
                }
            }
            .font(.callout)
        } else if check.id == "REVIEW-01" {
            DisclosureGroup {
                reviewNameDetails(check).font(.caption).padding(.vertical, 6)
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.display(check.title)).font(.callout).bold()
                    Text(L10n.display(check.summary)).font(.callout).foregroundStyle(.primary)
                }
            }
        }
    }

    private func reviewNameDetails(_ check: CheckResult) -> some View {
        let records = ReviewScanner.displayRecords(for: check)
        return VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(records.enumerated()), id: \.offset) { _, record in
                let evidence = record.evidence
                Text(L10n.format("main.check.evidence", evidence.file,
                    evidence.lines.isEmpty ? "" : ":" + evidence.lines.map(String.init).joined(separator: ","), L10n.display(evidence.detail)))
                    .textSelection(.enabled)
            }
            if records.isEmpty { Text(L10n.display(check.summary)) }
        }
    }

    private func pickProject() {
        guard environment.isReady, !workflow.isBusy else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.treatsFilePackagesAsDirectories = false
        // Both Xcode containers are directory packages, not ordinary data files.
        panel.allowedContentTypes = ["xcodeproj", "xcworkspace"].compactMap {
            UTType(filenameExtension: $0, conformingTo: .package)
        }
        panel.allowsMultipleSelection = false
        panel.prompt = L10n.text("main.open_project")
        panel.message = L10n.text("main.folder_panel") + "\n" + L10n.text("main.build_notice")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        workflow.selectProject(at: url)
    }

    private func exportJSON() {
        guard workflow.canUseReport else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "health-scan-report.json"
        panel.message = L10n.text("main.export_panel")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        workflow.exportReport(to: url)
    }
}

/// Keeps the path and scan button alive, and interpolates their actual coordinates.
/// The full-window overlay stays fixed even when progress or a report appears below it.
private struct ProjectControlsLayout: Layout {
    var dockProgress: CGFloat
    var isDocked: Bool

    var animatableData: CGFloat {
        get { dockProgress }
        set { dockProgress = newValue }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 5 else { return }
        let progress = min(1, max(0, dockProgress))
        let change = subviews[0].sizeThatFits(.unspecified)
        let configuration = subviews[2].sizeThatFits(.unspecified)
        let scan = subviews[3].sizeThatFits(.unspecified)
        let toolbarHeight = max(32, change.height, configuration.height, scan.height)
        let toolbarPathWidth = max(0, bounds.width - change.width - configuration.width - scan.width - 36)
        let centeredPathWidth = min(760, bounds.width)
        let pathWidth = interpolate(centeredPathWidth, toolbarPathWidth, progress)
        let path = subviews[1].sizeThatFits(ProposedViewSize(width: pathWidth, height: nil))
        let rowWidth = change.width + 12 + configuration.width
        let rowHeight = max(change.height, configuration.height)
        let heroButtonHeight: CGFloat = 52
        let groupHeight = path.height + 14 + heroButtonHeight + 14 + rowHeight
        let groupTop = bounds.midY - groupHeight / 2

        let centeredPath = CGPoint(x: bounds.midX, y: groupTop + path.height / 2)
        let dockedPath = CGPoint(x: bounds.minX + change.width + 12 + path.width / 2,
                                 y: bounds.minY + toolbarHeight / 2)
        let centeredScan = CGPoint(x: bounds.midX, y: groupTop + path.height + 14 + heroButtonHeight / 2)
        let dockedScan = CGPoint(x: bounds.maxX - scan.width / 2, y: bounds.minY + toolbarHeight / 2)

        subviews[1].place(at: interpolate(centeredPath, dockedPath, progress), anchor: .center,
                          proposal: ProposedViewSize(width: pathWidth, height: nil))
        subviews[3].place(at: interpolate(centeredScan, dockedScan, progress), anchor: .center,
                          proposal: .unspecified)

        // Hide these controls for the entire movement, then fade them in at their destination.
        let rowY = groupTop + groupHeight - rowHeight / 2
        subviews[0].place(at: isDocked
                         ? CGPoint(x: bounds.minX + change.width / 2, y: bounds.minY + toolbarHeight / 2)
                         : CGPoint(x: bounds.midX - rowWidth / 2 + change.width / 2, y: rowY),
                         anchor: .center, proposal: .unspecified)
        subviews[2].place(at: isDocked
                         ? CGPoint(x: bounds.maxX - scan.width - 12 - configuration.width / 2,
                                   y: bounds.minY + toolbarHeight / 2)
                         : CGPoint(x: bounds.midX + rowWidth / 2 - configuration.width / 2, y: rowY),
                         anchor: .center, proposal: .unspecified)
        subviews[4].place(at: CGPoint(x: bounds.midX, y: rowY + rowHeight / 2 + 14),
                          anchor: .top, proposal: ProposedViewSize(width: min(520, bounds.width), height: nil))
    }

    private func interpolate(_ start: CGFloat, _ end: CGFloat, _ progress: CGFloat) -> CGFloat {
        start + (end - start) * progress
    }

    private func interpolate(_ start: CGPoint, _ end: CGPoint, _ progress: CGFloat) -> CGPoint {
        CGPoint(x: interpolate(start.x, end.x, progress), y: interpolate(start.y, end.y, progress))
    }
}
