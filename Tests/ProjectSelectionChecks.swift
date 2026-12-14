import Foundation

enum ProjectSelectionChecks {
    enum Failure: Error { case assertion(String) }

    @MainActor
    static func run() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("healthscan-selection-" + UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        func expect(_ condition: @autoclosure () -> Bool, _ message: String) throws {
            if !condition() { throw Failure.assertion(message) }
        }
        func samePath(_ path: String?, _ url: URL) -> Bool {
            path.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path } == url.resolvingSymlinksInPath().path
        }
        func write(_ path: String, _ text: String) throws {
            let url = root.appendingPathComponent(path)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        func project(_ path: String, _ name: String) throws {
            try write(path + "/project.pbxproj", """
            { objects = {
                P = { isa = PBXProject; targets = (APP, TEST); };
                APP = { isa = PBXNativeTarget; name = "\(name)"; productType = "com.apple.product-type.application"; buildConfigurationList = C; };
                TEST = { isa = PBXNativeTarget; name = "\(name)Tests"; productType = "com.apple.product-type.bundle.unit-test"; buildConfigurationList = C; };
                C = { isa = XCConfigurationList; buildConfigurations = (R, D); };
                R = { isa = XCBuildConfiguration; name = Release; };
                D = { isa = XCBuildConfiguration; name = Debug; };
            }; rootObject = P; }
            """)
        }
        try project("App.xcodeproj", "App")
        try project("Other.xcodeproj", "Other")
        try project("Dependencies/Kit.xcodeproj", "Kit")
        try write("Sources/Main.swift", "import Foundation\n")
        let input = root.appendingPathComponent("App.xcodeproj")
        let direct = try Scanner.scanProject(at: input)
        try expect(direct.project == root.path && samePath(direct.context.selectedContainer, input),
                   "Keep the selected container and scan sibling sources, not the bundle contents alone")
        try expect(direct.context.targets.map(\.name).sorted() == ["App", "AppTests"],
                   "Selected project includes tests and excludes neighboring projects: \(direct.context.targets.map(\.name)); gaps: \(direct.context.gaps)")
        try expect(direct.directoryOverview.directories.first { $0.path == "." }?.codeLines == 1, "Sources beside the project remain indexed")
        let selection = try ProjectContextBuilder.selection(ScanRequest(root: input))
        try expect(selection.targets == direct.context.targets && selection.indexedFileCount == 1
            && selection.readableFileCount == 1 && selection.membership.targets.isEmpty,
            "Project selection reads only its project file and shares target/configuration parsing with a full scan")
        let linkedProject = root.appendingPathComponent("Linked.xcodeproj")
        try fm.createDirectory(at: linkedProject, withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: linkedProject.appendingPathComponent("project.pbxproj"),
            withDestinationURL: input.appendingPathComponent("project.pbxproj"))
        let linkedSelection = try ProjectContextBuilder.selection(ScanRequest(root: linkedProject))
        try expect(linkedSelection.targets.isEmpty && linkedSelection.readableFileCount == 0
            && linkedSelection.gaps.contains { $0.path == "Linked.xcodeproj/project.pbxproj" },
            "Metadata-only selection preserves the source inventory's no-symlink policy")
        let workspace = root.appendingPathComponent("App.xcworkspace")
        try write("App.xcworkspace/contents.xcworkspacedata", """
        <Workspace><FileRef location="container:App.xcodeproj"/>
        <Group location="group:Dependencies"><FileRef location="group:Kit.xcodeproj"/></Group>
        <FileRef location="absolute:\(root.path)/App.xcodeproj"/>
        <FileRef location="group:Missing.xcodeproj"/>
        <FileRef location="group:../Outside.xcodeproj"/>
        <FileRef location="unknown:Unsupported.xcodeproj"/></Workspace>
        """)
        let grouped = try Scanner.scanProject(at: workspace)
        try expect(Set(grouped.context.targets.map(\.name)) == ["App", "AppTests", "Kit", "KitTests"],
                   "Workspace resolves container, nested group, and absolute references without neighboring projects or duplicates")
        try expect(grouped.context.gaps.contains { $0.path == "Missing.xcodeproj/project.pbxproj" }
                   && grouped.context.gaps.contains { $0.path.hasSuffix("Outside.xcodeproj") }
                   && grouped.context.gaps.contains { $0.path == "unknown:Unsupported.xcodeproj" },
                   "Missing, external, and unsupported workspace references must remain explicit coverage gaps")
        let workspaceSelection = try ProjectContextBuilder.selection(ScanRequest(root: workspace))
        try expect(workspaceSelection.targets == grouped.context.targets && workspaceSelection.indexedFileCount == 2
            && workspaceSelection.containerCoverageIssues == grouped.context.containerCoverageIssues,
            "Workspace selection reads only explicit project references and retains the same container gaps")
        let json = try JSONSerialization.jsonObject(with: grouped.jsonData()) as! [String: Any]
        try expect(samePath((json["context"] as? [String: Any])?["selected_container"] as? String, workspace),
                   "Export records the actual selected workspace")
        try write("App.xcodeproj/project.xcworkspace/contents.xcworkspacedata", "<Workspace><FileRef location='self:'/></Workspace>")
        let embedded = try Scanner.scanProject(at: input.appendingPathComponent("project.xcworkspace"))
        try expect(embedded.context.targets.map(\.name).sorted() == ["App", "AppTests"], "Embedded workspace represents its owning project")
        try write("Bad.xcworkspace/contents.xcworkspacedata", "invalid")
        do {
            _ = try Scanner.scanProject(at: root.appendingPathComponent("Bad.xcworkspace"))
            throw Failure.assertion("Malformed selected workspace must fail")
        } catch ScanInputError.invalidWorkspace { }

        var services = ScanWorkflowServices()
        services.build = { report, _ in Scanner.unavailableBuild(BuildCheckError.missingXcode, in: report) }
        let workflow = ScanWorkflow(services: services)
        await workflow.scanProject(at: workspace)?.value
        let original = workflow.report!
        try expect(samePath(workflow.projectURL?.path, workspace), "Display the chosen file, not its parent directory")
        workflow.configuration = "Debug"
        await workflow.scanSelection()?.value
        try expect(samePath(workflow.report?.context.selectedContainer, workspace)
                   && workflow.report?.context.targets.count == original.context.targets.count
                   && workflow.report?.context.requestedConfiguration == "Debug",
                   "Configuration changes and rescan must preserve workspace scope")
        let latest = workflow.report
        await workflow.scanProject(at: root.appendingPathComponent("Bad.xcworkspace"))?.value
        try expect(workflow.failure != nil && workflow.report == nil && samePath(workflow.projectURL?.path, root.appendingPathComponent("Bad.xcworkspace")),
                   "Invalid replacement clears the display instead of attributing the previous workspace's report to it")
        await workflow.selectProject(at: workspace)?.value
        try expect(workflow.report == latest && workflow.configuration == "Debug", "Return to the workspace's last selection and cached report")
        print("PASS project selection: project/workspace scope / nested references / coverage gaps / export / rescan / invalid replacement")
    }
}
