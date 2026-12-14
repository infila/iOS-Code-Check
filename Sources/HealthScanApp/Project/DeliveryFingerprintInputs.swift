import Foundation
import Darwin

/// A bounded collection of declared project inputs, independent of static-check
/// membership and the chosen build configuration. Never invokes Xcode or scripts.
final class DeliveryFingerprintInputs {
    typealias Issue = DeliveryFingerprint.Issue
    let root: URL
    let operation: ScanOperation?
    private(set) var paths = Set<String>()
    private(set) var issues: [Issue] = []
    private let fm = FileManager.default
    private var projects = Set<String>()
    private var containers = Set<String>()
    private static let generatedVariables: Set<String> = ["BUILT_PRODUCTS_DIR", "TARGET_BUILD_DIR", "BUILD_DIR",
        "CONFIGURATION_BUILD_DIR", "DERIVED_FILE_DIR", "DERIVED_SOURCES_DIR", "DERIVED_FILES_DIR",
        "TEMP_DIR", "TARGET_TEMP_DIR", "PROJECT_TEMP_DIR", "OBJROOT", "SYMROOT"]
    private static let fileSettings: Set<String> = ["INFOPLIST_FILE", "CODE_SIGN_ENTITLEMENTS",
        "SWIFT_OBJC_BRIDGING_HEADER", "GCC_PREFIX_HEADER", "MODULEMAP_FILE", "MODULEMAP_PRIVATE_FILE"]

    init(_ request: ScanRequest, operation: ScanOperation?) throws {
        root = ProjectContextBuilder.canonicalURL(request.root)
        self.operation = operation
        if let container = request.containerURL {
            try collectContainer(container)
        } else {
            // Directory entry points use only immediate containers, never unrelated
            // projects buried in documentation, backups or dependency caches.
            do {
                for url in try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil).sorted(by: { $0.path < $1.path })
                    where ["xcodeproj", "xcworkspace"].contains(url.pathExtension) {
                    try collectContainer(url)
                }
            } catch is CancellationError { throw CancellationError() }
            catch { issue(".", .unreadableDirectory) }
        }
        if projects.isEmpty { issue(".", .projectNotFound) }
    }

    private func issue(_ path: String, _ reason: Issue.Reason) { issues.append(Issue(path: path, reason: reason)) }
    func relative(_ url: URL) -> String? {
        var value = url.standardizedFileURL.path
        // Foundation can preserve /var or /tmp while root realpath uses /private.
        if root.path.hasPrefix("/private/"), value.hasPrefix("/var/") || value.hasPrefix("/tmp/") {
            value = "/private" + value
        }
        if value == root.path { return "." }
        guard value.hasPrefix(root.path + "/") else { return nil }
        return String(value.dropFirst(root.path.count + 1))
    }
    @discardableResult
    private func add(_ url: URL, origin: String) -> String? {
        guard let path = relative(url), relative(ProjectContextBuilder.canonicalURL(url)) != nil else {
            issue(origin, .outsideRoot); return nil
        }
        guard !DeliveryFingerprint.excludes(path) else { issue(origin, .excludedReference); return nil }
        paths.insert(path)
        return path
    }
    private func read(_ url: URL, origin: String) throws -> Data? {
        try operation?.checkpoint()
        guard add(url, origin: origin) != nil else { return nil }
        do { return try Data(contentsOf: url) }
        catch { issue(relative(url) ?? origin, fm.fileExists(atPath: url.path) ? .unreadableFile : .missingReference); return nil }
    }
    private func existing(_ url: URL) -> Bool { fm.fileExists(atPath: url.path) }
    private func optionalEntryExists(_ url: URL) -> Bool {
        var information = stat()
        if lstat(url.path, &information) == 0 { return true }
        if errno != ENOENT && errno != ENOTDIR { issue(relative(url) ?? url.lastPathComponent, .unreadableFile) }
        return false
    }
    private func optional(_ url: URL) { if optionalEntryExists(url) { add(url, origin: relative(url) ?? ".") } }

    private func collectContainer(_ input: URL) throws {
        try operation?.checkpoint()
        guard let path = relative(input), relative(ProjectContextBuilder.canonicalURL(input)) != nil else {
            issue(relative(input) ?? input.lastPathComponent, .outsideRoot); return
        }
        guard containers.insert(path).inserted else { return }
        if input.pathExtension == "xcodeproj" { try collectProject(input); return }
        guard input.pathExtension == "xcworkspace" else { issue(path, .unsupportedReference); return }
        let metadata = input.appendingPathComponent("contents.xcworkspacedata")
        guard let data = try read(metadata, origin: path),
              let xml = try? XMLDocument(data: data, options: [.nodeLoadExternalEntitiesNever]),
              let document = xml.rootElement(), document.name == "Workspace" else {
            issue(path, .invalidProject); return
        }
        try sharedConfiguration(input)
        // Embedded workspaces may use self: to denote their owning project.
        if input.deletingLastPathComponent().pathExtension == "xcodeproj" {
            try collectContainer(input.deletingLastPathComponent()); return
        }
        let directory = input.deletingLastPathComponent()
        func visit(_ node: XMLElement, base: URL) throws {
            let location = node.attribute(forName: "location")?.stringValue ?? "group:"
            let parts = location.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            let value = parts.count == 2 ? parts[1] : location
            let url: URL
            switch parts.first {
            case "group": url = base.appendingPathComponent(value)
            case "container": url = directory.appendingPathComponent(value)
            case "absolute": url = URL(fileURLWithPath: value)
            default:
                if node.name == "Workspace" { for child in (node.children ?? []).compactMap({ $0 as? XMLElement }) { try visit(child, base: base) }; return }
                issue(path, .unresolvedReference); return
            }
            if node.name == "FileRef" { try collectContainer(url) }
            for child in (node.children ?? []).compactMap({ $0 as? XMLElement }) {
                try visit(child, base: node.name == "Group" ? url : base)
            }
        }
        try visit(document, base: directory)
        dependencyDeclarations(directory)
    }

    private func sharedConfiguration(_ container: URL) throws {
        optional(container.appendingPathComponent("xcshareddata/swiftpm/Package.resolved"))
        optional(container.appendingPathComponent("xcshareddata/WorkspaceSettings.xcsettings"))
        let directory = container.appendingPathComponent("xcshareddata/xcschemes")
        guard optionalEntryExists(directory) else { return }
        do {
            for url in try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil).sorted(by: { $0.path < $1.path }) where url.pathExtension == "xcscheme" {
                guard let data = try read(url, origin: relative(url) ?? "."),
                      let xml = try? XMLDocument(data: data, options: [.nodeLoadExternalEntitiesNever]), xml.rootElement()?.name == "Scheme" else {
                    issue(relative(url) ?? ".", .unresolvedReference); continue
                }
                for node in (try? xml.nodes(forXPath: "//BuildableReference")) ?? [] {
                    guard let value = (node as? XMLElement)?.attribute(forName: "ReferencedContainer")?.stringValue,
                          value.hasPrefix("container:") else { issue(relative(url) ?? ".", .unresolvedReference); continue }
                    let owner = container.deletingLastPathComponent()
                    let base = owner.pathExtension == "xcodeproj" ? owner.deletingLastPathComponent() : owner
                    try collectContainer(base.appendingPathComponent(String(value.dropFirst("container:".count))))
                }
            }
        } catch is CancellationError { throw CancellationError() }
        catch { issue(relative(directory) ?? ".", .unreadableDirectory) }
    }

    private func dependencyDeclarations(_ base: URL) {
        for name in DependencyScanner.declarationNames.union(["Package.swift"]) { optional(base.appendingPathComponent(name)) }
        optional(base.appendingPathComponent("Pods/Manifest.lock"))
    }

    private func expand(_ raw: String, values: [String: String], origin: String) -> String? {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.hasPrefix("\""), value.hasSuffix("\""), value.count >= 2 { value.removeFirst(); value.removeLast() }
        for _ in 0..<16 {
            guard let match = ScanText.firstCaptureGroups(#"\$\(([^)]+)\)|\$\{([^}]+)\}"#, value) else { return value }
            let name = match.first(where: { !$0.isEmpty }) ?? ""
            // Implicit build outputs are not delivery inputs. An explicitly
            // configured value may instead name an existing delivered input.
            if Self.generatedVariables.contains(name), values[name] == nil { return nil }
            guard name == "inherited" || (values[name] != nil && values["__conditional:" + name] == nil) else {
                issue(origin, .unresolvedReference); return nil
            }
            let replacement = name == "inherited" ? "" : values[name]!
            value = value.replacingOccurrences(of: "$(" + name + ")", with: replacement)
                .replacingOccurrences(of: "${" + name + "}", with: replacement)
        }
        issue(origin, .unresolvedReference); return nil
    }
    private func inputURL(_ raw: String, base: URL, values: [String: String], origin: String) -> URL? {
        guard let value = expand(raw, values: values, origin: origin), !value.isEmpty else { return nil }
        guard !value.hasPrefix("~"), !value.contains("*"), !value.contains("?") else { issue(origin, .unresolvedReference); return nil }
        return value.hasPrefix("/") ? URL(fileURLWithPath: value) : base.appendingPathComponent(value)
    }

    private struct HeaderSearchPaths {
        var quoted: [URL] = []
        var angled: [URL] = []
    }

    private func headerRoots(base: URL, values: [String: String], origin: String) -> HeaderSearchPaths {
        var user: [URL] = [], normal: [URL] = [], system: [URL] = []
        for key in ["HEADER_SEARCH_PATHS", "USER_HEADER_SEARCH_PATHS", "SYSTEM_HEADER_SEARCH_PATHS"] {
            if values["__conditional:" + key] != nil { issue(origin + ":" + key, .unresolvedReference) }
            for item in LifecycleSource.captures(#"\"([^\"]+)\"|(\S+)"#, values[key] ?? "") {
                if let raw = item.first(where: { !$0.isEmpty }), raw != "$(inherited)",
                   let directory = inputURL(raw, base: base, values: values, origin: origin + ":" + key) {
                    if key == "USER_HEADER_SEARCH_PATHS" { user.append(directory) }
                    else if key == "SYSTEM_HEADER_SEARCH_PATHS" { system.append(directory) }
                    else { normal.append(directory) }
                }
            }
        }
        let legacy = expand(values["ALWAYS_SEARCH_USER_PATHS"] ?? "NO", values: values, origin: origin)?.uppercased()
        if values["__conditional:ALWAYS_SEARCH_USER_PATHS"] != nil { issue(origin, .unresolvedReference) }
        if let legacy, !["YES", "NO", "TRUE", "FALSE", "1", "0"].contains(legacy) { issue(origin, .unsupportedReference) }
        let alwaysSearchUser = ["YES", "TRUE", "1"].contains(legacy ?? "")
        return HeaderSearchPaths(quoted: user + normal + system, angled: (alwaysSearchUser ? user : []) + normal + system)
    }

    private func spliced(_ text: String) -> String {
        text.replacingOccurrences(of: "\\\r\n", with: "").replacingOccurrences(of: "\\\n", with: "")
    }

    private func configuration(_ url: URL, values: [String: String], stack: Set<String> = []) throws -> [String: String] {
        let path = relative(url) ?? url.lastPathComponent
        guard !stack.contains(path) else { issue(path, .unresolvedReference); return values }
        guard let data = try read(url, origin: path), let text = String(data: data, encoding: .utf8) else {
            issue(path, .unresolvedReference); return values
        }
        var next = stack; next.insert(path)
        var result = values
        for line in ScanText.filteredSource(spliced(text), preservingStrings: true).components(separatedBy: .newlines) {
            if let include = ScanText.firstCaptureGroups(#"^\s*#include(\?)?\s*[\"<]([^\">]+)[\">]"#, line) {
                guard let target = inputURL(include[1], base: url.deletingLastPathComponent(), values: result, origin: path) else { continue }
                if include[0] == "?", !existing(target) { continue }
                result = try configuration(target, values: result, stack: next)
            } else if let pair = ScanText.firstCaptureGroups(#"^\s*([A-Za-z_][A-Za-z_0-9]*(?:\[[^\]]+\])*)\s*=\s*(.*?)\s*;?\s*$"#, line) {
                result[pair[0]] = pair[1].replacingOccurrences(of: "$(inherited)", with: result[pair[0]] ?? "")
                    .replacingOccurrences(of: "${inherited}", with: result[pair[0]] ?? "")
                if pair[0].contains("[") { result["__conditional:" + String(pair[0].prefix { $0 != "[" })] = "1" }
            } else if let key = ScanText.firstCaptureGroups(#"^\s*([A-Za-z_][A-Za-z_0-9]*)\s*[+?]="#, line)?.first {
                result["__conditional:" + key] = "1"
                if Self.fileSettings.contains(key) { issue(path, .unsupportedReference) }
            }
        }
        return result
    }

    /// Follow literal local C-family includes only. Never reads system headers.
    private func headers(_ source: URL, roots: HeaderSearchPaths, visited: inout Set<String>) throws {
        guard visited.insert(source.standardizedFileURL.path).inserted else { return }
        guard let data = try read(source, origin: relative(source) ?? source.lastPathComponent) else { return }
        guard let text = String(data: data, encoding: .utf8) else { issue(relative(source) ?? ".", .unresolvedReference); return }
        for line in ScanText.filteredSource(spliced(text), preservingStrings: true).components(separatedBy: .newlines) {
            if let include = ScanText.firstCaptureGroups(#"^\s*#\s*(?:include|import)\s*([\"<])([^\">]+)[\">]"#, line) {
                let directories = include[0] == "\"" ? [source.deletingLastPathComponent()] + roots.quoted : roots.angled
                let candidates = directories.map { $0.appendingPathComponent(include[1]) }
                if let file = candidates.first(where: existing), add(file, origin: relative(source) ?? ".") != nil {
                    try headers(file, roots: roots, visited: &visited)
                } else if include[0] == "\"" { issue(relative(source) ?? ".", .missingReference) }
            } else if line.range(of: #"^\s*#\s*(?:include|import)\b"#, options: .regularExpression) != nil {
                issue(relative(source) ?? ".", .unsupportedReference)
            }
        }
    }

    /// Follow explicit ordinary-module header declarations, including submodules,
    /// private/textual headers and extern maps. Unsupported inferred layouts fail
    /// visibly instead of silently certifying a partial module dependency list.
    private func moduleMap(_ url: URL, roots: HeaderSearchPaths, visited: inout Set<String>) throws {
        guard visited.insert(url.standardizedFileURL.path).inserted else { return }
        let origin = relative(url) ?? url.lastPathComponent
        guard let data = try read(url, origin: origin), let text = String(data: data, encoding: .utf8) else {
            issue(origin, .unresolvedReference); return
        }
        let source = ScanText.filteredSource(spliced(text), preservingStrings: true)
        let tokens = LifecycleSource.captures(#"("(?:\\.|[^"\\])*")|([A-Za-z_][A-Za-z_0-9]*|\S)"#, source)
        func word(_ index: Int) -> String { tokens.indices.contains(index) ? tokens[index][1] : "" }
        func literal(_ index: Int) -> String? {
            guard tokens.indices.contains(index), !tokens[index][0].isEmpty else { issue(origin, .unsupportedReference); return nil }
            var characters = tokens[index][0].dropFirst().dropLast().makeIterator()
            var value = ""
            while let character = characters.next() {
                if character == "\\" {
                    guard let escaped = characters.next(), escaped == "\\" || escaped == "\"" else {
                        issue(origin, .unsupportedReference); return nil
                    }
                    value.append(escaped)
                } else { value.append(character) }
            }
            return value
        }
        for index in tokens.indices {
            try operation?.checkpoint()
            if word(index) == "header" {
                if word(index - 1) == "exclude" { continue }
                if word(index - 1) == "umbrella" { issue(origin, .unsupportedReference) }
                guard let raw = literal(index + 1),
                      let file = inputURL(raw, base: url.deletingLastPathComponent(), values: [:], origin: origin),
                      add(file, origin: origin) != nil else { continue }
                var headersVisited = Set<String>()
                try headers(file, roots: roots, visited: &headersVisited)
            } else if word(index) == "extern", word(index + 1) == "module" {
                var cursor = index + 2
                while tokens.indices.contains(cursor), tokens[cursor][0].isEmpty,
                      word(cursor).range(of: #"^[A-Za-z_][A-Za-z_0-9]*$|^\.$"#, options: .regularExpression) != nil { cursor += 1 }
                guard let raw = literal(cursor),
                      let file = inputURL(raw, base: url.deletingLastPathComponent(), values: [:], origin: origin) else { continue }
                try moduleMap(file, roots: roots, visited: &visited)
            } else if word(index) == "umbrella" || (word(index) == "framework" && word(index + 1) == "module") {
                issue(origin, .unsupportedReference)
            }
        }
    }

    private func collectProject(_ container: URL) throws {
        let url = container.appendingPathComponent("project.pbxproj")
        let path = relative(url) ?? container.lastPathComponent
        guard projects.insert(path).inserted else { return }
        guard let data = try read(url, origin: path),
              let plist = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any],
              let objects = plist["objects"] as? [String: [String: Any]], let projectID = plist["rootObject"] as? String,
              let project = objects[projectID], let targets = project["targets"] as? [String] else {
            issue(path, .invalidProject); return
        }
        let base = container.deletingLastPathComponent()
        if (project["projectDirPath"] as? String).map({ !$0.isEmpty }) == true
            || (project["projectRoot"] as? String).map({ !$0.isEmpty }) == true { issue(path, .unsupportedReference) }
        let defaults = ["SRCROOT": base.path, "SOURCE_ROOT": base.path, "PROJECT_DIR": base.path,
            "PROJECT_FILE_PATH": container.path, "PROJECT_NAME": container.deletingPathExtension().lastPathComponent]
        let productIDs = Set(targets.compactMap { objects[$0]?["productReference"] as? String })
        var parents: [String: [String]] = [:]
        for (id, object) in objects {
            for child in object["children"] as? [String] ?? [] { parents[child, default: []].append(id) }
        }
        func resolve(_ id: String, values: [String: String], stack: Set<String> = []) -> URL? {
            guard !stack.contains(id), let ref = objects[id] else { issue(path + "#" + id, .unresolvedReference); return nil }
            let tree = ref["sourceTree"] as? String ?? "<group>"
            if ["SDKROOT", "DEVELOPER_DIR"].contains(tree) { return nil }
            if tree == "BUILT_PRODUCTS_DIR" {
                if !productIDs.contains(id) { issue(path + "#" + id, .unsupportedReference) }
                return nil
            }
            var next = stack; next.insert(id)
            let parent: URL
            switch tree {
            case "<group>":
                if id == project["mainGroup"] as? String { parent = base }
                else if let owners = parents[id], owners.count == 1, let resolved = resolve(owners[0], values: values, stack: next) { parent = resolved }
                else { issue(path + "#" + id, .unresolvedReference); return nil }
            case "SOURCE_ROOT", "PROJECT_DIR": parent = base
            case "<absolute>": parent = base
            default:
                guard let resolved = inputURL("$(" + tree + ")", base: base, values: values, origin: path + "#" + id) else { return nil }
                parent = resolved
            }
            guard let value = ref["path"] as? String else {
                if ["PBXGroup", "PBXVariantGroup", "XCVersionGroup"].contains(ref["isa"] as? String ?? "") { return parent }
                issue(path + "#" + id, .unresolvedReference); return nil
            }
            return inputURL(value, base: parent, values: values, origin: path + "#" + id)
        }
        func reference(_ id: String, values: [String: String], stack: Set<String> = []) throws {
            guard !stack.contains(id), let ref = objects[id] else { issue(path + "#" + id, .unresolvedReference); return }
            if productIDs.contains(id) { return }
            let kind = ref["isa"] as? String ?? ""
            if kind == "XCVersionGroup" {
                guard let name = ref["path"] as? String, !name.isEmpty, let file = resolve(id, values: values) else {
                    issue(path + "#" + id, .unresolvedReference); return
                }
                add(file, origin: path + "#" + id)
                return
            }
            if kind == "PBXVariantGroup" {
                guard let children = ref["children"] as? [String], !children.isEmpty else { issue(path + "#" + id, .unresolvedReference); return }
                var next = stack; next.insert(id)
                for child in children { try reference(child, values: values, stack: next) }
                return
            }
            if kind == "PBXReferenceProxy", let proxy = ref["remoteRef"] as? String,
               let portal = objects[proxy]?["containerPortal"] as? String {
                try reference(portal, values: values, stack: stack.union([id])); return
            }
            guard kind == "PBXFileReference" else { issue(path + "#" + id, .unsupportedReference); return }
            guard let file = resolve(id, values: values) else { return }
            if file.pathExtension == "xcodeproj" { try collectContainer(file) }
            else if add(file, origin: path + "#" + id) != nil {
                if file.pathExtension.lowercased() == "modulemap" {
                    var visited = Set<String>()
                    try moduleMap(file, roots: headerRoots(base: base, values: values, origin: path), visited: &visited)
                    return
                }
                guard ["m", "mm", "c", "cc", "cpp", "cxx", "h", "hpp", "hh", "hxx"].contains(file.pathExtension.lowercased()) else { return }
                let roots = headerRoots(base: base, values: values, origin: path)
                var visited = Set<String>()
                try headers(file, roots: roots, visited: &visited)
            }
        }
        func configs(_ owner: [String: Any]) -> [[String: Any]] {
            guard let id = owner["buildConfigurationList"] as? String else { return [] }
            guard let ids = objects[id]?["buildConfigurations"] as? [String] else { issue(path + "#" + id, .unresolvedReference); return [] }
            return ids.compactMap { id in
                guard let config = objects[id] else { issue(path + "#" + id, .unresolvedReference); return nil }
                return config
            }
        }
        func settings(_ config: [String: Any], inherited: [String: String]) throws -> [String: String] {
            var result = inherited
            if let name = config["name"] as? String { result["CONFIGURATION"] = name }
            if let id = config["baseConfigurationReference"] as? String,
               let file = resolve(id, values: result) { result = try configuration(file, values: result) }
            let assignments = (config["buildSettings"] as? [String: Any] ?? [:]).mapValues { value in
                (value as? [String])?.map { "\"" + $0 + "\"" }.joined(separator: " ") ?? String(describing: value)
            }
            // Clear shadowed lower-level branches before applying this layer.
            // Doing this inside the assignment loop would depend on Dictionary order.
            for (key, raw) in assignments where !key.contains("[")
                && !raw.contains("$(inherited)") && !raw.contains("${inherited}") {
                for old in result.keys.filter({ String($0.prefix { $0 != "[" }) == key || $0 == "__conditional:" + key }) {
                    result.removeValue(forKey: old)
                }
            }
            for key in assignments.keys.sorted() {
                let raw = assignments[key]!
                result[key] = raw.replacingOccurrences(of: "$(inherited)", with: result[key] ?? "")
                    .replacingOccurrences(of: "${inherited}", with: result[key] ?? "")
                if key.contains("[") { result["__conditional:" + String(key.prefix { $0 != "[" })] = "1" }
            }
            return result
        }
        func configurationFiles(_ values: [String: String]) throws {
            for (key, value) in values where Self.fileSettings.contains(String(key.prefix { $0 != "[" })) && !value.isEmpty {
                if let file = inputURL(value, base: base, values: values, origin: path + ":" + key),
                   add(file, origin: path + ":" + key) != nil {
                    let setting = String(key.prefix { $0 != "[" })
                    if ["MODULEMAP_FILE", "MODULEMAP_PRIVATE_FILE"].contains(setting) {
                        var visited = Set<String>()
                        try moduleMap(file, roots: headerRoots(base: base, values: values, origin: path), visited: &visited)
                    } else if ["SWIFT_OBJC_BRIDGING_HEADER", "GCC_PREFIX_HEADER"].contains(setting) {
                        var visited = Set<String>()
                        try headers(file, roots: headerRoots(base: base, values: values, origin: path), visited: &visited)
                    }
                }
            }
        }
        let projectConfigs = configs(project)
        // Project settings are evaluated inside each target/configuration. Parsing
        // file-valued settings before TARGET_NAME exists both invents failures and
        // selects defaults that a target overrides. Still retain configuration
        // files for empty projects, without inventing target-dependent file inputs.
        if targets.isEmpty { for config in projectConfigs { _ = try settings(config, inherited: defaults) } }
        for id in targets {
            try operation?.checkpoint()
            guard let target = objects[id] else { issue(path + "#" + id, .unresolvedReference); continue }
            if !["PBXNativeTarget", "PBXAggregateTarget"].contains(target["isa"] as? String ?? "")
                || !(target["fileSystemSynchronizedGroups"] as? [String] ?? []).isEmpty
                || !(target["buildRules"] as? [String] ?? []).isEmpty { issue(path + "#" + id, .unsupportedReference) }
            for dependency in target["dependencies"] as? [String] ?? [] {
                if let local = objects[dependency]?["target"] as? String, targets.contains(local) { continue }
                if let proxy = objects[dependency]?["targetProxy"] as? String,
                   let portal = objects[proxy]?["containerPortal"] as? String {
                    if portal != projectID { try reference(portal, values: defaults) }
                } else { issue(path + "#" + dependency, .unresolvedReference) }
            }
            let configurations = configs(target)
            let names = Set((projectConfigs + configurations).map { $0["name"] as? String ?? "" })
            for name in names.isEmpty ? [""] : names.sorted() {
                var values = defaults
                values["TARGET_NAME"] = target["name"] as? String ?? id
                values["CONFIGURATION"] = name
                if let config = projectConfigs.first(where: { ($0["name"] as? String ?? "") == name }) {
                    values = try settings(config, inherited: values)
                }
                if let config = configurations.first(where: { ($0["name"] as? String ?? "") == name }) {
                    values = try settings(config, inherited: values)
                }
                try configurationFiles(values)
                guard let phases = target["buildPhases"] as? [String] else { issue(path + "#" + id, .unresolvedReference); continue }
                for phaseID in phases {
                    guard let phase = objects[phaseID] else { issue(path + "#" + phaseID, .unresolvedReference); continue }
                    let kind = phase["isa"] as? String ?? ""
                    if kind == "PBXShellScriptBuildPhase" {
                        for input in phase["inputPaths"] as? [String] ?? [] {
                            if let file = inputURL(input, base: base, values: values, origin: path + "#" + phaseID) { add(file, origin: path + "#" + phaseID) }
                        }
                        for input in phase["inputFileListPaths"] as? [String] ?? [] {
                            guard let file = inputURL(input, base: base, values: values, origin: path + "#" + phaseID),
                                  let data = try read(file, origin: path + "#" + phaseID) else { continue }
                            guard let text = String(data: data, encoding: .utf8) else { issue(relative(file) ?? path, .unresolvedReference); continue }
                            for line in text.components(separatedBy: .newlines) {
                                let entry = line.trimmingCharacters(in: .whitespaces)
                                if entry.isEmpty || entry.hasPrefix("#") { continue }
                                if let input = inputURL(entry, base: base, values: values, origin: relative(file) ?? path) { add(input, origin: relative(file) ?? path) }
                            }
                        }
                    } else if ["PBXSourcesBuildPhase", "PBXHeadersBuildPhase", "PBXResourcesBuildPhase", "PBXFrameworksBuildPhase", "PBXCopyFilesBuildPhase"].contains(kind) {
                        guard let files = phase["files"] as? [String] else { issue(path + "#" + phaseID, .unresolvedReference); continue }
                        for buildID in files {
                            if let ref = objects[buildID]?["fileRef"] as? String { try reference(ref, values: values) }
                            else if let product = objects[buildID]?["productRef"] as? String,
                                    let dependency = objects[product], dependency["isa"] as? String == "XCSwiftPackageProductDependency",
                                    let package = dependency["package"] as? String,
                                    objects[package]?["isa"] as? String == "XCRemoteSwiftPackageReference" { /* Definition and lockfile are included; downloaded caches are not delivery inputs. */ }
                            else { issue(path + "#" + buildID, .unsupportedReference) }
                        }
                    } else { issue(path + "#" + phaseID, .unsupportedReference) }
                }
            }
        }
        for reference in project["projectReferences"] as? [[String: Any]] ?? [] {
            if let id = reference["ProjectRef"] as? String { try referenceProject(id, resolve: { resolve($0, values: defaults) }) }
        }
        for id in project["packageReferences"] as? [String] ?? [] where objects[id]?["isa"] as? String == "XCLocalSwiftPackageReference" {
            issue(path + "#" + id, .unsupportedReference)
        }
        try sharedConfiguration(container)
        let embedded = container.appendingPathComponent("project.xcworkspace")
        if existing(embedded.appendingPathComponent("contents.xcworkspacedata")) { try collectContainer(embedded) }
        dependencyDeclarations(base)
    }

    private func referenceProject(_ id: String, resolve: (String) -> URL?) throws {
        if let url = resolve(id) { try collectContainer(url) }
    }
}
