import Foundation
import Darwin

struct ScanRequest: Equatable, Sendable {
    var root: URL
    var targetID: String? = nil
    var configuration: String = "Release"
    var containerURL: URL?

    init(root input: URL, targetID: String? = nil, configuration: String = "Release") {
        if ["xcodeproj", "xcworkspace"].contains(input.pathExtension) {
            containerURL = input.standardizedFileURL
            let parent = input.deletingLastPathComponent()
            root = parent.pathExtension == "xcodeproj" ? parent.deletingLastPathComponent() : parent
        } else {
            root = input
        }
        self.targetID = targetID
        self.configuration = configuration
    }
}

struct TargetConfiguration: Codable, Hashable {
    var name: String
    /// Literal project/target values only. These are not resolved Xcode build settings.
    var declaredSettings: [String: String]
    var baseConfigurationReferences: [String]
}

struct ScanTarget: Codable, Hashable, Identifiable {
    var id: String
    var projectFile: String
    var name: String
    var productType: String
    var configurations: [TargetConfiguration]
}

struct CoverageGap: Codable, Hashable {
    var path: String
    var reason: String
}

struct ScanContextSummary: Codable, Hashable {
    var targets: [ScanTarget]
    var selectedTargetID: String?
    var requestedConfiguration: String
    var selectionNote: String
    var indexedFileCount: Int
    var readableFileCount: Int
    var gaps: [CoverageGap]
    var limitations: [String]
    var membership: ProjectMembership = ProjectMembership()
    var rulesVersion: String = "P0 requirements 2026-11-15"
    var selectedContainer: String? = nil
    var containerCoverageIssues: [String]? = nil
    var inspectsAllTargets: Bool = false

    var selectedTarget: ScanTarget? { targets.first { $0.id == selectedTargetID } }
    var selectedConfiguration: TargetConfiguration? {
        selectedTarget?.configurations.first { $0.name == requestedConfiguration }
    }
    var applicability: String {
        if inspectsAllTargets {
            return L10n.format("static.all_targets.scope", String(targets.count), requestedConfiguration)
        }
        guard let target = selectedTarget else { return L10n.format("project.applicability.unselected", "\(requestedConfiguration)") }
        return L10n.format("project.applicability.selected", "\(target.name)", "\(requestedConfiguration)")
            + (selectedConfiguration?.declaredSettings["SDKROOT"] ?? L10n.text("common.unknown"))
    }
}

struct ScanContext {
    var request: ScanRequest
    var files: [String]
    var contents: [String: Data]
    var summary: ScanContextSummary
    var operation: ScanOperation? = nil
    var directoryInventory: [DirectoryInventory] = []
    var staticPreparation: StaticScanPreparation? = nil
    var dependencyArtifacts: [String] = []
    var deliveryFingerprint: DeliveryFingerprint? = nil

    func plist(at path: String) -> [String: Any]? {
        guard let data = contents[path] else { return nil }
        return (try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)) as? [String: Any]
    }
    func pendingCheck(id: String, group: CheckGroup, title: String, impact: String,
                      url: String?, missing: [String], action: String) -> CheckResult {
        var missingInputs = missing
        if !summary.inspectsAllTargets {
            if summary.selectedTarget == nil { missingInputs.append(L10n.text("project.missing_target")) }
            if summary.selectedConfiguration == nil { missingInputs.append(L10n.text("project.missing_configuration")) }
        } else if summary.targets.isEmpty {
            missingInputs.append(L10n.text("static.all_targets.no_targets"))
        }
        return CheckResult(id: id, group: group, title: title,
            summary: L10n.text("project.check.pending"), impact: impact,
            applicability: summary.applicability,
            checkedScope: L10n.text("project.check.checked_scope"),
            uncoveredScope: summary.limitations + [L10n.text("project.check.uncovered_scope")],
            missingInputs: missingInputs,
            basis: [RuleBasis(source: url == nil ? L10n.text("project.check.requirements_source") : L10n.text("project.check.official_basis"),
                              url: url, verifiedOn: url == nil ? nil : "2026-11-10",
                              effectiveTime: nil, datePrecision: nil)],
            suggestedAction: action)
    }
}

/// Fingerprints delivery files and reads selected files for static checks.
/// It never invokes Xcode, project scripts, or the network.
enum ProjectContextBuilder {
    static func build(_ request: ScanRequest, operation: ScanOperation? = nil) throws -> ScanContext {
        let fingerprint = try DeliveryFingerprint.capture(request, operation: operation)
        var context = try read(request, operation: operation, metadataOnly: false)
        context.deliveryFingerprint = fingerprint
        return context
    }

    /// Selection needs target identities and configurations, not a source snapshot or membership.
    static func selection(_ request: ScanRequest, operation: ScanOperation? = nil) throws -> ScanContextSummary {
        try read(request, operation: operation, metadataOnly: true).summary
    }

    private static func read(_ request: ScanRequest, operation: ScanOperation?, metadataOnly: Bool) throws -> ScanContext {
        try operation?.checkpoint()
        // Foundation can retain /var while enumeration emits /private/var. Canonicalize the
        // root with realpath once; never resolve individual symlink entries we intend to skip.
        let root = canonicalURL(request.root)
        let fm = FileManager.default
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: root.path, isDirectory: &isDirectory), isDirectory.boolValue else { throw ScanInputError.invalidDirectory }
        guard fm.isReadableFile(atPath: root.path) else { throw ScanInputError.unreadableDirectory }
        var visited = 0
        var files: [String] = []
        var contents: [String: Data] = [:]
        var gaps: [CoverageGap] = []
        var directoryCounts: [String: Int] = [".": 0]
        var dependencyArtifacts: [String] = []
        func relative(_ url: URL) -> String {
            let prefix = root.path + "/"
            return url.path.hasPrefix(prefix) ? String(url.path.dropFirst(prefix.count)) : url.path
        }
        let container = request.containerURL.map(canonicalURL)
        var containerGaps: [CoverageGap] = []
        let selectedProjects = try container.map {
            try projectFiles(in: $0, root: root, gaps: &containerGaps, operation: operation)
        }
        gaps += containerGaps
        let skipped = Set([".git", ".svn", ".hg", "DerivedData", "build", ".build", "node_modules", "xcuserdata", "Archive"])
        let extensions = Set(ScanText.sourceExtensions.keys).union(ScanText.supportedSourceExtensions).union(["plist", "xcconfig", "pbxproj", "storyboard", "xib", "podspec"])
        let names = DependencyScanner.declarationNames
        if metadataOnly, let selectedProjects {
            for path in selectedProjects.sorted() {
                try operation?.checkpoint()
                let url = root.appendingPathComponent(path)
                guard fm.fileExists(atPath: url.path) else { continue }
                do {
                    let values = try url.resourceValues(forKeys: [.fileSizeKey, .isSymbolicLinkKey])
                    if values.isSymbolicLink == true {
                        gaps.append(CoverageGap(path: path, reason: L10n.text("project.gap.symlink")))
                        continue
                    }
                    files.append(path)
                    guard (values.fileSize ?? 0) <= 16 * 1024 * 1024 else {
                        gaps.append(CoverageGap(path: path, reason: L10n.text("project.gap.too_large")))
                        continue
                    }
                    contents[path] = try Data(contentsOf: url)
                } catch {
                    gaps.append(CoverageGap(path: path, reason: L10n.text("project.gap.unreadable")))
                }
            }
        } else if let enumerator = fm.enumerator(at: root,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey],
            options: [], errorHandler: { url, _ in
                gaps.append(CoverageGap(path: relative(url), reason: L10n.text("project.gap.enumeration")))
                return true
            }) {
            for case let url as URL in enumerator {
                try operation?.checkpoint()
                visited += 1
                if visited % 100 == 0 {
                    operation?.update(L10n.text("project.progress.prepare"), step: 1, totalSteps: 6,
                        detail: L10n.format("project.progress.files", "\(visited)", "\(files.count)", "\(contents.count)"))
                }
                let path = relative(url)
                do {
                    let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey])
                    if values.isSymbolicLink == true {
                        gaps.append(CoverageGap(path: path, reason: L10n.text("project.gap.symlink")))
                        if values.isDirectory == true { enumerator.skipDescendants() }
                        continue
                    }
                    if values.isDirectory == true {
                        if skipped.contains(url.lastPathComponent) {
                            gaps.append(CoverageGap(path: path, reason: L10n.text("project.gap.skipped")))
                            enumerator.skipDescendants()
                        } else if url.pathExtension == "xcassets" {
                            gaps.append(CoverageGap(path: path, reason: L10n.text("project.gap.assets")))
                        } else if ["framework", "xcframework", "app", "xcarchive", "xcresult"].contains(url.pathExtension) {
                            gaps.append(CoverageGap(path: path, reason: L10n.text("project.gap.metadata")))
                            if url.pathExtension == "xcresult" { enumerator.skipDescendants() }
                        }
                        if !skipped.contains(url.lastPathComponent), url.pathExtension != "xcresult" {
                            directoryCounts[path] = directoryCounts[path] ?? 0
                        }
                        continue
                    }
                    if metadataOnly && url.lastPathComponent != "project.pbxproj" { continue }
                    let directory = (path as NSString).deletingLastPathComponent
                    directoryCounts[directory.isEmpty ? "." : directory, default: 0] += 1
                    if path.split(separator: "/").contains(where: { $0.hasSuffix(".xcassets") }) { continue }
                    if ["a", "dylib"].contains(url.pathExtension) {
                        dependencyArtifacts.append(path)
                        gaps.append(CoverageGap(path: path, reason: L10n.text("project.gap.binary")))
                        continue
                    }
                    guard extensions.contains(url.pathExtension) || names.contains(url.lastPathComponent) || url.lastPathComponent.hasSuffix(".podspec.json") else { continue }
                    files.append(path)
                    guard (values.fileSize ?? 0) <= 16 * 1024 * 1024 else {
                        gaps.append(CoverageGap(path: path, reason: L10n.text("project.gap.too_large")))
                        continue
                    }
                    contents[path] = try Data(contentsOf: url)
                } catch {
                    gaps.append(CoverageGap(path: path, reason: L10n.text("project.gap.unreadable")))
                }
            }
        } else {
            throw ScanInputError.unreadableDirectory
        }
        try operation?.checkpoint()
        var targets: [ScanTarget] = []
        var membership = ProjectMembership()
        for path in files.sorted() where path.hasSuffix("project.pbxproj") {
            try operation?.checkpoint()
            if let selectedProjects, !selectedProjects.contains(path) { continue }
            guard let data = contents[path],
                  let plist = (try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)) as? [String: Any],
                  let objects = plist["objects"] as? [String: [String: Any]],
                  let rootID = plist["rootObject"] as? String,
                  let project = objects[rootID], let targetIDs = project["targets"] as? [String] else {
                gaps.append(CoverageGap(path: path, reason: L10n.text("project.gap.project_parsing")))
                if selectedProjects != nil { containerGaps.append(gaps.last!) }
                continue
            }
            func configurations(_ owner: [String: Any]) -> [[String: Any]] {
                guard let list = owner["buildConfigurationList"] as? String,
                      let ids = objects[list]?["buildConfigurations"] as? [String] else { return [] }
                return ids.compactMap { objects[$0] }
            }
            if !metadataOnly {
                let projectMembership = try ProjectMembershipResolver.resolve(projectFile: path, objects: objects,
                    project: project, root: root, configuration: request.configuration,
                    indexedFiles: Set(files), operation: operation)
                membership.targets += projectMembership.targets
                membership.issues += projectMembership.issues
            }
            let projectConfigurations = configurations(project)
            let allowed = Set(["SDKROOT", "SUPPORTED_PLATFORMS", "IPHONEOS_DEPLOYMENT_TARGET",
                               "MACOSX_DEPLOYMENT_TARGET", "TVOS_DEPLOYMENT_TARGET", "WATCHOS_DEPLOYMENT_TARGET",
                               "XROS_DEPLOYMENT_TARGET", "SWIFT_VERSION", "INFOPLIST_FILE", "GENERATE_INFOPLIST_FILE",
                               "SUPPORTS_MACCATALYST", "IS_MACCATALYST", "SDK_VARIANT", "EFFECTIVE_PLATFORM_NAME"])
            for id in targetIDs {
                guard let target = objects[id],
                      ["PBXNativeTarget", "PBXAggregateTarget", "PBXLegacyTarget"].contains(target["isa"] as? String ?? "") else { continue }
                let configs = configurations(target).map { config -> TargetConfiguration in
                    let name = config["name"] as? String ?? L10n.text("common.unknown")
                    let parent = projectConfigurations.first { $0["name"] as? String == name } ?? [:]
                    var settings: [String: String] = [:]
                    for owner in [parent, config] {
                        for (key, value) in owner["buildSettings"] as? [String: Any] ?? [:]
                            where allowed.contains(key.components(separatedBy: "[")[0]) {
                            settings[key] = (value as? String) ?? (value as? [String])?.joined(separator: " ")
                        }
                    }
                    let refs = [parent, config].compactMap { $0["baseConfigurationReference"] as? String }
                    return TargetConfiguration(name: name, declaredSettings: settings,
                        baseConfigurationReferences: refs.map { (objects[$0]?["path"] as? String) ?? $0 })
                }
                targets.append(ScanTarget(id: path + "#" + id, projectFile: path,
                    name: target["name"] as? String ?? id,
                    productType: target["productType"] as? String ?? L10n.text("common.unknown"), configurations: configs))
            }
        }
        targets.sort { $0.id < $1.id }
        let selected: String? = request.targetID.flatMap { id in targets.contains { $0.id == id } ? id : nil }
        if request.targetID == nil { membership.selectAll() }
        else { membership.select(selected) }
        let note: String
        if let selected, let target = targets.first(where: { $0.id == selected }) {
            note = target.configurations.contains { $0.name == request.configuration }
                ? L10n.text("project.selection.selected")
                : L10n.text("project.selection.invalid_configuration")
        } else if request.targetID == nil {
            note = L10n.text("static.all_targets.note")
        } else {
            note = L10n.text("project.selection.required")
        }
        return ScanContext(request: request, files: files.sorted(), contents: contents,
            summary: ScanContextSummary(targets: targets, selectedTargetID: selected,
                requestedConfiguration: request.configuration, selectionNote: note,
                indexedFileCount: files.count, readableFileCount: contents.count, gaps: gaps.sorted { $0.path < $1.path },
                limitations: [L10n.text("project.limitation.membership"),
                              L10n.text("project.limitation.dependencies"),
                              L10n.text("project.limitation.static_scan"),
                              L10n.text("project.limitation.candidates"),
                              L10n.text("project.limitation.languages") ], membership: membership,
                selectedContainer: container?.path,
                containerCoverageIssues: container.map { _ in containerGaps.map { $0.path + " · " + $0.reason } },
                inspectsAllTargets: request.targetID == nil), operation: operation,
            directoryInventory: directoryCounts.map { DirectoryInventory(path: $0.key, directFileCount: $0.value) },
            dependencyArtifacts: dependencyArtifacts)
    }

    static func canonicalURL(_ url: URL) -> URL {
        let path = url.withUnsafeFileSystemRepresentation { pointer -> String? in
            guard let pointer, let resolved = realpath(pointer, nil) else { return nil }
            defer { free(resolved) }
            return String(cString: resolved)
        }
        return URL(fileURLWithPath: path ?? url.standardizedFileURL.path, isDirectory: true)
    }

    /// Resolve only explicitly referenced projects. Source inventory remains within the
    /// selected container's parent directory; external references are reported as gaps.
    private static func projectFiles(in container: URL, root: URL, gaps: inout [CoverageGap],
                                     operation: ScanOperation?) throws -> Set<String> {
        var projects: Set<String> = []
        var visited: Set<URL> = []
        func collect(_ url: URL) throws {
            try operation?.checkpoint()
            let url = canonicalURL(url)
            guard visited.insert(url).inserted else { return }
            guard url.path.hasPrefix(root.path + "/") else {
                gaps.append(CoverageGap(path: url.path, reason: L10n.text("project.gap.external_reference")))
                return
            }
            if url.pathExtension == "xcodeproj" {
                let file = url.appendingPathComponent("project.pbxproj")
                let path = String(file.path.dropFirst(root.path.count + 1))
                projects.insert(path)
                if !FileManager.default.isReadableFile(atPath: file.path) {
                    gaps.append(CoverageGap(path: path, reason: L10n.text("project.gap.unreadable")))
                }
                return
            }
            // Xcode's embedded workspace represents its enclosing project.
            if url.deletingLastPathComponent().pathExtension == "xcodeproj" {
                try collect(url.deletingLastPathComponent())
                return
            }
            guard let xml = try? XMLDocument(contentsOf: url.appendingPathComponent("contents.xcworkspacedata"),
                                             options: [.nodeLoadExternalEntitiesNever]),
                  let node = xml.rootElement(), node.name == "Workspace" else {
                throw ScanInputError.invalidWorkspace
            }
            let directory = url.deletingLastPathComponent()
            func references(_ element: XMLElement, base: URL) throws {
                try operation?.checkpoint()
                let location = element.attribute(forName: "location")?.stringValue ?? "group:"
                let parts = location.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
                let path = parts.count == 2 ? String(parts[1]) : location
                let resolved: URL
                switch parts.first.map(String.init) {
                case "absolute" where parts.count == 2: resolved = URL(fileURLWithPath: path)
                case "container" where parts.count == 2: resolved = directory.appendingPathComponent(path)
                case "group", nil: resolved = base.appendingPathComponent(path)
                default:
                    gaps.append(CoverageGap(path: location, reason: L10n.text("project.gap.workspace_reference")))
                    return
                }
                if element.name == "FileRef", ["xcodeproj", "xcworkspace"].contains(resolved.pathExtension) {
                    try collect(resolved)
                }
                for child in (element.children ?? []).compactMap({ $0 as? XMLElement }) {
                    try references(child, base: element.name == "Group" ? resolved : base)
                }
            }
            try references(node, base: directory)
        }
        try collect(container)
        return projects
    }
}
