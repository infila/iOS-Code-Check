import Foundation

struct DependencyRecord: Codable, Hashable, Identifiable {
    enum State: String, Codable { case found, missing }
    var manager: String
    var name: String
    var state: State
    var referenceURL: String? = nil
    var id: String { manager + ":" + name }
    var statusTitle: String { L10n.text(state == .missing ? "dependencies.missing" : "dependencies.found") }
    var referenceURLText: String { referenceURL ?? "-" }

    enum CodingKeys: String, CodingKey { case manager, name, state, referenceURL }
    func encode(to encoder: Encoder) throws {
        var out = encoder.container(keyedBy: CodingKeys.self)
        try out.encode(manager, forKey: .manager); try out.encode(name, forKey: .name)
        try out.encode(state, forKey: .state); try out.encode(referenceURL, forKey: .referenceURL)
    }
}

struct DependencyReport: Codable, Hashable {
    var records: [DependencyRecord] = []
    var notes: [String] = []
}

/// Declaration-to-local-presence check only. Never installs dependencies, executes
/// manifests, checks versions/completeness, or searches another project's caches.
enum DependencyScanner {
    static let declarationNames: Set<String> = ["Podfile", "Podfile.lock", "Manifest.lock", "Package.resolved",
        "Cartfile", "Cartfile.private", "Cartfile.resolved", ".gitmodules"]

    private struct Declaration {
        var manager: String
        var name: String
        var file: String
        var aliases: [String] = []
        var localPaths: [String] = []
        var referenceURL: String? = nil
    }

    static func scan(_ context: ScanContext) throws -> DependencyReport {
        var report = DependencyReport()
        var declarations: [Declaration] = []
        var podSourceURLs: [String: String] = [:]
        for file in context.files.sorted(by: declarationFileOrder) {
            try context.operation?.checkpoint()
            let filename = (file as NSString).lastPathComponent
            // Vendored projects' package manifests are not declarations of the
            // selected project's missing dependencies.
            let vendored = file.split(separator: "/").contains(where: { ["Pods", "Carthage", "node_modules", ".build"].contains(String($0)) })
            let podspec = filename.hasSuffix(".podspec") || filename.hasSuffix(".podspec.json")
            // Vendored podspecs supply URLs for existing records, not new dependencies.
            if filename != "Manifest.lock", vendored && !(podspec && file.split(separator: "/").contains("Pods")) { continue }
            guard declarationNames.contains(filename) || filename == "Package.swift" || filename == "project.pbxproj"
                || filename.hasSuffix(".podspec") || filename.hasSuffix(".podspec.json") else { continue }
            guard let data = context.contents[file], let text = String(data: data, encoding: .utf8) else {
                report.notes.append(L10n.format("dependencies.unreadable", file)); continue
            }
            func add(_ manager: String, _ name: String, aliases: [String] = [], paths: [String] = [], url: String? = nil) {
                guard !name.isEmpty else { return }
                declarations.append(Declaration(manager: manager, name: name, file: file, aliases: aliases, localPaths: paths,
                    referenceURL: remoteReference(url, allowsRelative: manager == "Git submodule")))
            }
            if filename.hasSuffix(".podspec") {
                let source = rubyWithoutComments(text)
                let name = ScanText.firstCaptureGroups(#"(?m)^\s*\w+\.name\s*=\s*["']([^"']+)["']"#, source)?.first
                    ?? (filename as NSString).deletingPathExtension
                if let body = ScanText.firstCaptureGroups(#"\b\w+\.source\s*=\s*\{([^}]+)\}"#, source)?.first,
                   let url = rubyReference(body), podSourceURLs[key(name)] == nil {
                    podSourceURLs[key(name)] = url
                }
                if vendored { continue }
                for line in source.components(separatedBy: .newlines) {
                    if let match = ScanText.firstCaptureGroups(#"^\s*\w+\.dependency\s*(?:\(\s*)?["']([^"']+)["']"#, line) {
                        add("CocoaPods", String(match[0].split(separator: "/")[0]))
                    }
                }
            } else if filename.hasSuffix(".podspec.json") {
                if let spec = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
                    let name = spec["name"] as? String ?? String(filename.dropLast(".podspec.json".count))
                    if let source = spec["source"] as? [String: Any],
                       let url = ["git", "http", "svn", "hg"].compactMap({ remoteReference(source[$0] as? String) }).first,
                       podSourceURLs[key(name)] == nil {
                        podSourceURLs[key(name)] = url
                    }
                    if vendored { continue }
                    func collect(_ spec: [String: Any]) {
                        for name in (spec["dependencies"] as? [String: Any] ?? [:]).keys.sorted() {
                            add("CocoaPods", String(name.split(separator: "/")[0]))
                        }
                        for child in spec["subspecs"] as? [[String: Any]] ?? [] { collect(child) }
                    }
                    collect(spec)
                } else { report.notes.append(L10n.format("dependencies.unreadable", file)) }
            } else { switch filename {
            case "Podfile":
                let source = ScanText.replacingMatches(#",\s*\n\s*"#, in: rubyWithoutComments(text), with: ", ")
                for line in source.components(separatedBy: .newlines) {
                    guard let match = ScanText.firstCaptureGroups(#"^\s*pod\s*(?:\(\s*)?["']([^"']+)["']"#, line) else { continue }
                    let name = String(match[0].split(separator: "/")[0])
                    let path = ScanText.firstCaptureGroups(#":path\s*=>\s*["']([^"']+)["']|path:\s*["']([^"']+)["']"#, line)?.first(where: { !$0.isEmpty })
                    add("CocoaPods", name, paths: path.map { [$0] } ?? [], url: rubyReference(line))
                }
            case "Podfile.lock", "Manifest.lock":
                var inPods = false
                for line in text.components(separatedBy: .newlines) {
                    if !line.hasPrefix(" "), !line.isEmpty { inPods = line == "PODS:" }
                    if inPods, let match = ScanText.firstCaptureGroups(#"^\s+- ([^\s(:]+)"#, line) {
                        add("CocoaPods", String(match[0].split(separator: "/")[0]))
                    }
                }
                // Local pod paths can be outside Pods, but must stay inside this root.
                var localName: String?, section = ""
                for line in text.components(separatedBy: .newlines) {
                    if !line.hasPrefix(" "), !line.isEmpty {
                        section = line; localName = nil
                    }
                    guard ["EXTERNAL SOURCES:", "CHECKOUT OPTIONS:"].contains(section) else { continue }
                    if let match = ScanText.firstCaptureGroups(#"^  ([^\s:]+):\s*$"#, line) { localName = match[0] }
                    if let name = localName, let match = ScanText.firstCaptureGroups(#"^\s+:path:\s*["']?([^"'\r\n]+)"#, line) {
                        add("CocoaPods", name, paths: [match[0].trimmingCharacters(in: .whitespaces)])
                    }
                    if let name = localName,
                       let match = ScanText.firstCaptureGroups(#"^\s+:(?:git|http|podspec|svn|hg):\s*(.+?)\s*$"#, line),
                       let url = remoteReference(unquoted(match[0])) {
                        add("CocoaPods", name, url: url)
                    }
                }
            case "Package.resolved":
                guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                      let pins = json["pins"] as? [[String: Any]] ?? (json["object"] as? [String: Any])?["pins"] as? [[String: Any]] else {
                    report.notes.append(L10n.format("dependencies.unreadable", file)); break
                }
                for pin in pins {
                    if let name = pin["identity"] as? String ?? pin["package"] as? String {
                        let location = pin["location"] as? String ?? pin["repositoryURL"] as? String
                        add("SwiftPM", name, aliases: location.map { [repositoryName($0)] } ?? [], url: location)
                    }
                }
            case "Package.swift":
                let source = ScanText.filteredSource(text, preservingStrings: true)
                for match in LifecycleSource.captures(#"\.package\s*\(([^)]*)\)"#, source) {
                    let body = match[0]
                    let name = ScanText.firstCaptureGroups(#"\bname\s*:\s*"([^"]+)""#, body)?.first
                    if let location = ScanText.firstCaptureGroups(#"\b(url|path)\s*:\s*"([^"]+)""#, body) {
                        let slug = repositoryName(location[1])
                        add("SwiftPM", slug, aliases: name.map { [$0] } ?? [], paths: location[0] == "path" ? [location[1]] : [],
                            url: location[0] == "url" ? location[1] : nil)
                    } else { report.notes.append(L10n.format("dependencies.dynamic", file)) }
                }
                for match in LifecycleSource.captures(#"\.binaryTarget\s*\(\s*name\s*:\s*"([^"]+)"\s*,\s*(path|url)\s*:\s*"([^"]+)""#, source) {
                    add("SwiftPM", match[0], paths: match[1] == "path" ? [match[2]] : [], url: match[1] == "url" ? match[2] : nil)
                }
            case "project.pbxproj":
                if let plist = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any],
                   let objects = plist["objects"] as? [String: [String: Any]] {
                    for objectID in objects.keys.sorted() {
                        let object = objects[objectID]!
                        if object["isa"] as? String == "XCRemoteSwiftPackageReference", let url = object["repositoryURL"] as? String {
                            add("SwiftPM", repositoryName(url), url: url)
                        } else if object["isa"] as? String == "XCLocalSwiftPackageReference", let path = object["relativePath"] as? String {
                            // pbxproj paths are relative to the project directory.
                            let parent = ((file as NSString).deletingLastPathComponent as NSString).deletingLastPathComponent
                            let relative = parent.isEmpty ? path : parent + "/" + path
                            add("SwiftPM", repositoryName(path), paths: [context.request.root.appendingPathComponent(relative).path])
                        }
                    }
                }
            case "Cartfile", "Cartfile.private", "Cartfile.resolved":
                for line in text.components(separatedBy: .newlines) {
                    if let match = ScanText.firstCaptureGroups(#"^\s*(github|git|binary)\s+"([^"]+)""#, line) {
                        let url = match[0] == "github" && !match[1].contains(":")
                            ? "https://github.com/" + match[1] : match[1]
                        add("Carthage", repositoryName(match[1]), url: url)
                    }
                }
            case ".gitmodules":
                var modulePath: String?, moduleURL: String?, inSubmodule = false
                func addModule() {
                    guard let path = modulePath else { return }
                    add("Git submodule", repositoryName(path), paths: [path], url: moduleURL)
                }
                for line in rubyWithoutComments(text).components(separatedBy: .newlines) {
                    if line.trimmingCharacters(in: .whitespaces).hasPrefix("[") {
                        addModule(); modulePath = nil; moduleURL = nil
                        inSubmodule = line.range(of: #"^\s*\[submodule\s+"#, options: .regularExpression) != nil
                    }
                    guard inSubmodule else { continue }
                    if let match = ScanText.firstCaptureGroups(#"^\s*path\s*=\s*(.+?)\s*$"#, line) {
                        modulePath = unquoted(match[0])
                    }
                    if let match = ScanText.firstCaptureGroups(#"^\s*url\s*=\s*(.+?)\s*$"#, line) {
                        moduleURL = unquoted(match[0])
                    }
                }
                addModule()
            default: break
            } }
        }

        // One actual source file, framework directory or library is sufficient.
        // Metadata such as podspecs, lockfiles and support headers do not count.
        var index: [String: String] = [:]
        let paths = context.files + context.directoryInventory.map(\.path) + context.dependencyArtifacts
        for path in paths.sorted() {
            try context.operation?.checkpoint()
            guard isArtifact(path) || (isSource(path) && !path.contains("/Target Support Files/") && (path as NSString).lastPathComponent != "Package.swift") else { continue }
            for component in path.split(separator: "/") {
                let stem = (String(component) as NSString).deletingPathExtension
                if index[key(stem)] == nil { index[key(stem)] = path }
                if stem.hasPrefix("lib"), index[key(String(stem.dropFirst(3)))] == nil { index[key(String(stem.dropFirst(3)))] = path }
            }
        }
        let groups = Dictionary(grouping: declarations, by: { $0.manager + ":" + key($0.name) })
        var seen = Set<String>()
        let orderedIDs = declarations.map { $0.manager + ":" + key($0.name) }.filter { seen.insert($0).inserted }
        for groupID in orderedIDs {
            try context.operation?.checkpoint()
            let group = groups[groupID]!
            let first = group[0]
            let aliases = Set(group.flatMap { [$0.name] + $0.aliases + (libraryAliases[key($0.name)].map { [$0] } ?? []) }).sorted()
            var found = aliases.compactMap { index[key($0)] }.sorted().first
            if found == nil {
                var candidates: [String] = []
                for entry in group {
                    let parent = (entry.file as NSString).deletingLastPathComponent
                    for path in entry.localPaths {
                        candidates.append(path.hasPrefix("/") ? path : (parent.isEmpty ? path : parent + "/" + path))
                    }
                    for alias in aliases {
                        for prefix in [".build/checkouts/", ".swiftpm/checkouts/", "SourcePackages/checkouts/",
                            ".build/artifacts/", ".swiftpm/artifacts/", "SourcePackages/artifacts/"] {
                            candidates.append((parent.isEmpty ? "" : parent + "/") + prefix + alias)
                        }
                    }
                }
                for candidate in Set(candidates).sorted() {
                    if let path = try localEvidence(candidate, context: context) { found = path; break }
                }
            }
            report.records.append(DependencyRecord(manager: first.manager, name: first.name,
                state: found == nil ? .missing : .found,
                referenceURL: group.compactMap(\.referenceURL).first ?? (first.manager == "CocoaPods" ? podSourceURLs[key(first.name)] : nil)))
        }
        report.notes = Array(Set(report.notes)).sorted()
        return report
    }

    private static let libraryAliases = ["lottieios": "Lottie", "boringsslgrpc": "BoringSSL"]
    private static func unquoted(_ value: String) -> String {
        let value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.count >= 2, let first = value.first, ["\"", "'"].contains(first), value.last == first else { return value }
        return String(value.dropFirst().dropLast())
    }

    /// Keep declared remote references, without guessing a repository from a library name.
    private static func remoteReference(_ value: String?, allowsRelative: Bool = false) -> String? {
        guard let value, !value.isEmpty, !value.contains(where: \.isWhitespace),
              !value.contains("#{"), !value.contains("\\("), !value.contains("${") else { return nil }
        if allowsRelative && (value.hasPrefix("../") || value.hasPrefix("./")) { return value }
        if value.range(of: #"^[^/@:]+@[^/:]+:.+$"#, options: .regularExpression) != nil { return value }
        guard let url = URLComponents(string: value), let scheme = url.scheme?.lowercased(),
              ["https", "http", "ssh", "git", "git+ssh", "git+https", "svn", "svn+ssh"].contains(scheme),
              url.host?.isEmpty == false else { return nil }
        return value
    }

    private static func rubyReference(_ source: String) -> String? {
        ScanText.firstCaptureGroups(#"(?::(?:git|http|podspec|svn|hg)\s*=>\s*|\b(?:git|http|podspec|svn|hg):\s*)["']([^"']+)["']"#, source)
            .flatMap { remoteReference($0.first) }
    }

    private static func rubyWithoutComments(_ text: String) -> String {
        text.components(separatedBy: .newlines).map { line in
            var quote: Character?, escaped = false, result = ""
            for character in line {
                if escaped { result.append(character); escaped = false; continue }
                if quote != nil && character == "\\" { result.append(character); escaped = true; continue }
                if let current = quote {
                    if character == current { quote = nil }
                } else if character == "\"" || character == "'" { quote = character
                } else if character == "#" { break }
                result.append(character)
            }
            return result
        }.joined(separator: "\n")
    }
    private static func key(_ name: String) -> String { name.lowercased().filter { $0.isLetter || $0.isNumber } }
    /// Prefer authored declarations to generated locks, retaining line order and
    /// the first occurrence across targets. Lock-only/transitive entries follow.
    private static func declarationFileOrder(_ lhs: String, _ rhs: String) -> Bool {
        func rank(_ file: String) -> Int {
            let name = (file as NSString).lastPathComponent
            switch name {
            case "Podfile": return 0
            case "Podfile.lock": return 1
            case "Manifest.lock": return 2
            case "Package.swift": return 4
            case "Package.resolved": return 5
            case "project.pbxproj": return 6
            case "Cartfile": return 7
            case "Cartfile.private": return 8
            case "Cartfile.resolved": return 9
            case ".gitmodules": return 10
            default: return file.hasSuffix(".podspec") || file.hasSuffix(".podspec.json") ? 3 : 11
            }
        }
        let left = rank(lhs), right = rank(rhs)
        return left == right ? lhs < rhs : left < right
    }
    private static func repositoryName(_ location: String) -> String {
        var path = location.components(separatedBy: "?")[0].components(separatedBy: "#")[0]
        while path.hasSuffix("/") { path.removeLast() }
        let name = (path as NSString).lastPathComponent
        return name.hasSuffix(".git") ? String(name.dropLast(4)) : ((name as NSString).pathExtension == "json" ? (name as NSString).deletingPathExtension : name)
    }
    private static func isSource(_ path: String) -> Bool {
        ScanText.supportedSourceExtensions.contains((path as NSString).pathExtension)
    }
    private static func isArtifact(_ path: String) -> Bool {
        ["framework", "xcframework", "a", "dylib"].contains((path as NSString).pathExtension)
    }
    private static func localEvidence(_ path: String, context: ScanContext) throws -> String? {
        let root = context.request.root.resolvingSymlinksInPath().standardizedFileURL
        let url = (path.hasPrefix("/") ? URL(fileURLWithPath: path) : root.appendingPathComponent(path)).standardizedFileURL.resolvingSymlinksInPath()
        guard url.path.hasPrefix(root.path + "/"), FileManager.default.fileExists(atPath: url.path) else { return nil }
        func relative(_ url: URL) -> String { String(url.path.dropFirst(root.path.count + 1)) }
        if isArtifact(url.path) || isSource(url.path) { return relative(url) }
        guard let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.isSymbolicLinkKey], options: [.skipsHiddenFiles]) else { return nil }
        for case let child as URL in enumerator {
            try context.operation?.checkpoint()
            if (try? child.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true { enumerator.skipDescendants(); continue }
            if ["Tests", "tests", "Documentation", "Examples", "Target Support Files"].contains(child.lastPathComponent) { enumerator.skipDescendants(); continue }
            if child.lastPathComponent != "Package.swift", isArtifact(child.path) || isSource(child.path) { return relative(child) }
        }
        return nil
    }
}
