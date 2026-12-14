import Foundation

enum MembershipScope: String, LocalizedReportValue {
    case unselected = "membership.selection.unselected"
    case selected = "membership.selection.selected"
    case linked = "membership.selection.linked"
    case copied = "membership.selection.copied"
    case outside = "membership.selection.outside"
    case allTargets = "static.all_targets.member_scope"

    var relevantToSelection: Bool { [.selected, .linked, .copied].contains(self) }
}

struct ProjectFileMembership: Codable, Hashable, Identifiable {
    var targetID: String
    var targetName: String
    var projectFile: String
    var phaseID: String
    var phaseKind: String
    var buildFileID: String
    var referenceID: String
    var file: String?
    var conditions: [String]
    var pathNote: String
    var id: String { targetID + ":" + phaseID + ":" + buildFileID + ":" + referenceID }
    var status: String { file == nil ? L10n.text("membership.path_unresolved") : (conditions.isEmpty ? L10n.text("membership.explicit_member") : L10n.text("membership.conditional")) }
}

struct ProjectTargetMembership: Codable, Hashable, Identifiable {
    var id: String
    var targetName: String
    var projectFile: String
    var productType: String
    var configuration: String
    var files: [ProjectFileMembership]
    var linkedTargetIDs: [String]
    var embeddedTargetIDs: [String]
    var buildDependencyTargetIDs: [String]
    var resourceInventoryComplete: Bool
    var conditions: [String]
    var issues: [String]
    var selectedScope: MembershipScope = .unselected
    var conditionalLinkedTargetIDs: [String] = []
    var scopeConditions: [String] = []
    var linkedArtifactPaths: [String] = []
    var relevantToSelection: Bool {
        selectedScope.relevantToSelection
    }
}

struct ProjectMembership: Codable, Hashable {
    var targets: [ProjectTargetMembership] = []
    var issues: [String] = []
    var scopeNote: String = L10n.text("membership.scope_note")

    mutating func select(_ targetID: String?) {
        for index in targets.indices {
            targets[index].selectedScope = .unselected
            targets[index].scopeConditions = []
        }
        guard let targetID, targets.contains(where: { $0.id == targetID }) else { return }
        var related: [String: MembershipScope] = [targetID: .selected]
        var conditional: [String: Bool] = [targetID: false]
        var queue = [targetID]
        while !queue.isEmpty {
            let id = queue.removeFirst()
            guard let target = targets.first(where: { $0.id == id }) else { continue }
            for next in Set(target.linkedTargetIDs + target.embeddedTargetIDs) where next != targetID {
                let isCopy = target.embeddedTargetIDs.contains(next)
                let hasCondition = (conditional[id] ?? true) || !target.conditions.isEmpty
                    || target.conditionalLinkedTargetIDs.contains(next) || isCopy
                if conditional[next] == nil || (conditional[next] == true && !hasCondition) {
                    conditional[next] = hasCondition
                    related[next] = isCopy ? .copied : .linked
                    queue.append(next)
                }
            }
        }
        for index in targets.indices {
            let id = targets[index].id
            targets[index].selectedScope = related[id] ?? .outside
            if conditional[id] == true {
                targets[index].scopeConditions = [L10n.text("membership.selection.condition")]
            }
        }
    }

    mutating func selectAll() {
        for index in targets.indices {
            targets[index].selectedScope = .allTargets
            targets[index].scopeConditions = []
        }
    }
}

/// Resolves classic PBX group/file references and explicit build phases, without calling Xcode.
/// Unsupported or ambiguous objects remain visible as unresolved conditions; folder location alone
/// never creates target membership. Build dependencies are kept separate from shipped components.
enum ProjectMembershipResolver {
    static func resolve(projectFile: String, objects: [String: [String: Any]], project: [String: Any],
                        root: URL, configuration: String, indexedFiles: Set<String>, operation: ScanOperation?) throws -> ProjectMembership {
        var result = ProjectMembership()
        let projectDirectory = ((projectFile as NSString).deletingLastPathComponent as NSString).deletingLastPathComponent
        var base = root.appendingPathComponent(projectDirectory).standardizedFileURL
        var projectPathUnresolved = false
        if let path = project["projectDirPath"] as? String, !path.isEmpty {
            if hasVariables(path) { projectPathUnresolved = true }
            else { base = base.appendingPathComponent(path).standardizedFileURL }
        }
        if let projectRoot = project["projectRoot"] as? String, !projectRoot.isEmpty {
            projectPathUnresolved = true
            result.issues.append(L10n.format("membership.issue.project_root", projectFile))
        }
        var paths: [String: Set<String>] = [:]
        var pathIssues: [String: [String]] = [:]
        func recordIssue(_ id: String, _ message: String) { pathIssues[id, default: []].append(message) }
        func location(_ object: [String: Any], parent: URL?, id: String) -> URL? {
            let tree = object["sourceTree"] as? String ?? "<group>"
            let path = object["path"] as? String ?? ""
            guard !hasVariables(path), !path.hasPrefix("~"), !projectPathUnresolved else {
                recordIssue(id, L10n.text("membership.issue.unresolved_path")); return nil
            }
            switch tree {
            case "<group>":
                guard let parent else { recordIssue(id, L10n.text("membership.issue.parent_group")); return nil }
                return path.hasPrefix("/") ? URL(fileURLWithPath: path).standardizedFileURL : parent.appendingPathComponent(path).standardizedFileURL
            case "SOURCE_ROOT", "PROJECT_DIR":
                return path.hasPrefix("/") ? URL(fileURLWithPath: path).standardizedFileURL : base.appendingPathComponent(path).standardizedFileURL
            case "<absolute>":
                guard path.hasPrefix("/") else { recordIssue(id, L10n.text("membership.issue.absolute_path")); return nil }
                return URL(fileURLWithPath: path).standardizedFileURL
            default:
                recordIssue(id, L10n.format("membership.issue.source_tree", "\(tree)"))
                return nil
            }
        }
        func relative(_ url: URL) -> String? {
            var roots = [root.path]
            if root.path.hasPrefix("/private/var/") || root.path.hasPrefix("/private/tmp/") || root.path == "/private/tmp" {
                roots.append(String(root.path.dropFirst("/private".count)))
            }
            for base in roots where url.path.hasPrefix(base + "/") {
                return String(url.path.dropFirst(base.count + 1))
            }
            return nil
        }
        func visit(_ id: String, parent: URL?, stack: Set<String>) throws {
            try operation?.checkpoint()
            guard !stack.contains(id) else { recordIssue(id, L10n.text("membership.issue.group_cycle")); return }
            guard let object = objects[id] else { recordIssue(id, L10n.text("membership.issue.missing_object")); return }
            let isa = object["isa"] as? String ?? ""
            if isa == "PBXFileSystemSynchronizedRootGroup" {
                recordIssue(id, L10n.text("membership.issue.synchronized_group")); return
            }
            let resolved = location(object, parent: parent, id: id)
            if isa == "PBXGroup" || isa == "PBXVariantGroup" || isa == "XCVersionGroup" {
                var nextStack = stack; nextStack.insert(id)
                for child in object["children"] as? [String] ?? [] { try visit(child, parent: resolved, stack: nextStack) }
            } else if isa == "PBXFileReference" {
                guard let path = object["path"] as? String, !path.isEmpty else { recordIssue(id, L10n.text("membership.issue.missing_file_path")); return }
                if let resolved, let path = relative(resolved) { paths[id, default: []].insert(path) }
                else if resolved != nil { recordIssue(id, L10n.text("membership.issue.outside_root")) }
            }
        }
        if let main = project["mainGroup"] as? String { try visit(main, parent: base, stack: []) }
        else { result.issues.append(L10n.format("membership.issue.main_group", projectFile)) }
        func resolvedPaths(_ refID: String) -> [String] {
            guard let ref = objects[refID] else { recordIssue(refID, L10n.text("membership.issue.missing_reference")); return [] }
            if paths[refID] == nil, ["SOURCE_ROOT", "PROJECT_DIR", "<absolute>"].contains(ref["sourceTree"] as? String ?? "") {
                if let url = location(ref, parent: nil, id: refID), let path = relative(url) { paths[refID] = [path] }
            }
            let values = Array(paths[refID] ?? []).sorted()
            if values.count > 1 { recordIssue(refID, L10n.text("membership.issue.ambiguous_parents")); return [] }
            return values
        }
        func configurations(_ owner: [String: Any]) -> [[String: Any]] {
            guard let list = owner["buildConfigurationList"] as? String,
                  let ids = objects[list]?["buildConfigurations"] as? [String] else { return [] }
            return ids.compactMap { objects[$0] }
        }
        let parentConfig = configurations(project).first { $0["name"] as? String == configuration }
        let targetIDs = project["targets"] as? [String] ?? []
        var productTargets: [String: [String]] = [:]
        for id in targetIDs {
            if let ref = objects[id]?["productReference"] as? String { productTargets[ref, default: []].append(projectFile + "#" + id) }
        }
        for id in targetIDs {
            try operation?.checkpoint()
            guard let target = objects[id], target["isa"] as? String == "PBXNativeTarget" else { continue }
            let fullID = projectFile + "#" + id
            let name = target["name"] as? String ?? id
            let config = configurations(target).first { $0["name"] as? String == configuration }
            var conditions: [String] = []
            let productType = target["productType"] as? String ?? ""
            let machOType = (config?["buildSettings"] as? [String: Any])?["MACH_O_TYPE"] as? String
            if productType.contains("library.") || machOType == "staticlib" {
                conditions.append(L10n.text("membership.condition.library_container"))
            }
            if config == nil { conditions.append(L10n.format("membership.condition.configuration", "\(configuration)")) }
            for owner in [parentConfig, config].compactMap({ $0 }) {
                if owner["baseConfigurationReference"] != nil { conditions.append(L10n.text("membership.condition.xcconfig")) }
                for key in (owner["buildSettings"] as? [String: Any] ?? [:]).keys.sorted() {
                    if key.hasPrefix("EXCLUDED_SOURCE_FILE_NAMES") || key.hasPrefix("INCLUDED_SOURCE_FILE_NAMES") {
                        conditions.append(L10n.format("membership.condition.file_filter", "\(configuration)", "\(key)"))
                    }
                }
            }
            var entries: [ProjectFileMembership] = []
            var linkedArtifacts = Set<String>()
            var linked = Set<String>(), embedded = Set<String>(), dependencies = Set<String>(), conditionalLinks = Set<String>()
            var issues: [String] = []
            let phases = target["buildPhases"] as? [String]
            var inventoryComplete = phases != nil
            if phases == nil { issues.append(L10n.text("membership.issue.build_phases")) }
            if !(target["fileSystemSynchronizedGroups"] as? [String] ?? []).isEmpty {
                inventoryComplete = false
                issues.append(L10n.text("membership.issue.target_sync_group"))
            }
            if !(target["buildRules"] as? [String] ?? []).isEmpty {
                inventoryComplete = false
                issues.append(L10n.text("membership.issue.build_rules"))
            }
            for dependencyID in target["dependencies"] as? [String] ?? [] {
                if let dependency = objects[dependencyID]?["target"] as? String, targetIDs.contains(dependency) {
                    dependencies.insert(projectFile + "#" + dependency)
                } else { issues.append(L10n.format("membership.issue.build_dependency", "\(dependencyID)")) }
            }
            for phaseID in phases ?? [] {
                try operation?.checkpoint()
                guard let phase = objects[phaseID] else { inventoryComplete = false; issues.append(L10n.format("membership.issue.missing_phase", "\(phaseID)")); continue }
                let isa = phase["isa"] as? String ?? L10n.text("common.unknown")
                if isa == "PBXShellScriptBuildPhase" {
                    inventoryComplete = false
                    issues.append(L10n.text("membership.issue.script"))
                    continue
                }
                let phaseKind: String
                switch isa {
                case "PBXSourcesBuildPhase": phaseKind = "sources"
                case "PBXResourcesBuildPhase": phaseKind = "resources"
                case "PBXHeadersBuildPhase": phaseKind = "headers"
                case "PBXFrameworksBuildPhase": phaseKind = "frameworks"
                case "PBXCopyFilesBuildPhase": phaseKind = "copy"
                default:
                    inventoryComplete = false
                    issues.append(L10n.format("membership.issue.unsupported_phase", "\(isa)"))
                    continue
                }
                guard let buildFiles = phase["files"] as? [String] else { inventoryComplete = false; issues.append(L10n.format("membership.issue.phase_files", "\(phaseID)")); continue }
                for buildID in buildFiles {
                    try operation?.checkpoint()
                    let build = objects[buildID] ?? [:]
                    guard let refID = build["fileRef"] as? String else {
                        if phaseKind != "frameworks" { inventoryComplete = false }
                        issues.append(L10n.format("membership.issue.build_file_reference", "\(phaseID)", "\(buildID)"))
                        continue
                    }
                    let products = productTargets[refID] ?? []
                    let deploymentOnly = (phase["runOnlyForDeploymentPostprocessing"] as? NSNumber)?.boolValue == true
                        || (phase["runOnlyForDeploymentPostprocessing"] as? String).map { $0 != "0" } == true
                    let actionFiltered = phase["buildActionMask"].map { String(describing: $0) != "2147483647" } ?? false
                    if phaseKind == "frameworks" {
                        linked.formUnion(products)
                        if products.isEmpty { linkedArtifacts.formUnion(resolvedPaths(refID)) }
                        if deploymentOnly || actionFiltered || build["platformFilter"] != nil || !(build["platformFilters"] as? [String] ?? []).isEmpty { conditionalLinks.formUnion(products) }
                        continue
                    }
                    if phaseKind == "copy" {
                        embedded.formUnion(products)
                        if products.isEmpty { inventoryComplete = false; issues.append(L10n.text("membership.issue.foreign_copy")) }
                        // Explicit copy phases do not count as ordinary resource membership.
                        continue
                    }
                    let ref = objects[refID] ?? [:]
                    var refs = [refID]
                    if ref["isa"] as? String == "PBXVariantGroup" { refs = ref["children"] as? [String] ?? [] }
                    if refs.isEmpty { inventoryComplete = false; issues.append(L10n.format("membership.issue.variant_group", "\(refID)")) }
                    for child in refs {
                        let childRef = objects[child] ?? [:]
                        let resolved = resolvedPaths(child)
                        var fileConditions = conditions
                        if deploymentOnly { fileConditions.append(L10n.text("membership.condition.deployment_only")) }
                        if actionFiltered { fileConditions.append(L10n.text("membership.condition.build_action")) }
                        if build["platformFilter"] != nil || !(build["platformFilters"] as? [String] ?? []).isEmpty {
                            fileConditions.append(L10n.text("membership.condition.platform_filter"))
                        }
                        let kind = (childRef["explicitFileType"] ?? childRef["lastKnownFileType"]) as? String ?? ""
                        if kind == "folder" || childRef["isa"] as? String == "XCVersionGroup" {
                            fileConditions.append(L10n.text("membership.condition.folder_resource"))
                        }
                        if phaseKind == "resources", resolved.isEmpty || !fileConditions.isEmpty { inventoryComplete = false }
                        let path = resolved.first
                        let note: String
                        if let path {
                            note = indexedFiles.contains(path) ? L10n.text("membership.path.indexed") : L10n.text("membership.path.unindexed")
                        } else { note = (pathIssues[child] ?? [L10n.text("membership.path.no_unique_path")]).joined(separator: "；") }
                        entries.append(ProjectFileMembership(targetID: fullID, targetName: name, projectFile: projectFile,
                            phaseID: phaseID, phaseKind: phaseKind, buildFileID: buildID, referenceID: child,
                            file: path, conditions: Array(Set(fileConditions)).sorted(), pathNote: note))
                    }
                }
            }
            if !conditions.isEmpty { inventoryComplete = false }
            result.targets.append(ProjectTargetMembership(id: fullID, targetName: name, projectFile: projectFile,
                productType: target["productType"] as? String ?? L10n.text("common.unknown"), configuration: configuration,
                files: entries.sorted { $0.id < $1.id }, linkedTargetIDs: linked.sorted(), embeddedTargetIDs: embedded.sorted(),
                buildDependencyTargetIDs: dependencies.sorted(), resourceInventoryComplete: inventoryComplete,
                conditions: Array(Set(conditions)).sorted(), issues: Array(Set(issues)).sorted(), conditionalLinkedTargetIDs: conditionalLinks.sorted(),
                linkedArtifactPaths: linkedArtifacts.sorted()))
        }
        // Retain graph/path anomalies even when an affected reference isn't a selected build input.
        for id in pathIssues.keys.sorted() {
            result.issues += Array(Set(pathIssues[id] ?? [])).sorted().map { projectFile + "#" + id + "：" + $0 }
        }
        return result
    }

    private static func hasVariables(_ text: String) -> Bool { text.contains("$(") || text.contains("${") }
}
