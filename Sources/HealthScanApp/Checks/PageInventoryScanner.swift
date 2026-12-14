import Foundation

/// Counts supported static page implementations, never runtime screens or migration hours.
enum PageInventoryScanner {
    private static let extensions: Set<String> = ["h", "m", "mm", "swift", "storyboard", "xib"]
    private static let controllers: Set<String> = ["UIViewController", "UITableViewController", "UICollectionViewController",
        "UINavigationController", "UITabBarController", "UISplitViewController", "UIPageViewController", "UIHostingController"]
    private static let containers: Set<String> = ["UINavigationController", "UITabBarController", "UISplitViewController", "UIPageViewController"]
    private static let wrappers: Set<String> = ["NavigationStack", "NavigationView", "Group", "AnyView", "Tab", "TabSection"]

    private struct Symbol {
        var id: String
        var name: String
        var bases: [String]
        var declarations: [(Int, PageSource.Declaration)]
        var primary: (Int, PageSource.Declaration)
        var language: String
    }

    private struct Node {
        var record: PageRecord
        var symbol: String?
        var resourceID: String?
        var independent = false
        var embedded = false
        var container = false
    }

    private enum Destination {
        case symbol(String), inlineController(Int, String), system, unresolved
    }

    static func scan(_ context: ScanContext, testFilter: TestTargetFilter) throws -> PageInventoryReport {
        try context.operation?.checkpoint()
        if testFilter.onlyTests {
            return PageInventoryReport(state: .skipped, excludedTestTargets: testFilter.targetNames)
        }
        let scope = testFilter.priorityContext(context)
        var files: [PageSource.File] = [], resources: [(String, Data)] = [], issues: [PageScanIssue] = []
        var checked = 0
        for path in scope.files where extensions.contains((path as NSString).pathExtension) {
            try context.operation?.checkpoint()
            guard let data = scope.contents[path] else {
                issues.append(PageScanIssue(file: path, kind: "unreadable")); continue
            }
            if ["storyboard", "xib"].contains((path as NSString).pathExtension) { resources.append((path, data)); continue }
            guard let source = String(data: data, encoding: .utf8) else {
                issues.append(PageScanIssue(file: path, kind: "unreadable")); continue
            }
            let file = try PageSource.parse(source, path: path, operation: context.operation)
            files.append(file); checked += 1
            if file.malformed { issues.append(PageScanIssue(file: path, kind: "parse_failed")) }
        }
        for gap in scope.summary.gaps where !issues.contains(where: { $0.file == gap.path }) {
            issues.append(PageScanIssue(file: gap.path, kind: "inventory_gap"))
        }
        var engine = Engine(context: scope, files: files, symbols: symbols(in: files))
        engine.addSourceCandidates()
        for (path, data) in resources {
            try context.operation?.checkpoint()
            guard let xml = InterfaceTree.parse(data) else {
                issues.append(PageScanIssue(file: path, kind: "parse_failed")); continue
            }
            checked += 1
            engine.addResource(xml, path: path)
        }
        try engine.collectReferences()
        let records = engine.finish()
        try context.operation?.checkpoint()
        let state: PageInventoryReport.State = checked == 0 ? .unavailable : (issues.isEmpty ? .scanned : .partial)
        return PageInventoryReport(state: state, checkedFiles: checked, excludedTestTargets: testFilter.targetNames,
            records: records, unresolvedEntries: Array(Set(engine.unresolved)).sorted {
                ($0.file, $0.line, $0.column, $0.kind) < ($1.file, $1.line, $1.column, $1.kind)
            }, issues: Array(Set(issues)).sorted { ($0.file, $0.kind) < ($1.file, $1.kind) })
    }

    private static func symbols(in files: [PageSource.File]) -> [Symbol] {
        var result: [Symbol] = [], objc: [String: [(Int, PageSource.Declaration)]] = [:]
        for (fileIndex, file) in files.enumerated() {
            for declaration in file.declarations {
                if ["interface", "implementation"].contains(declaration.kind) {
                    objc[declaration.name, default: []].append((fileIndex, declaration))
                } else {
                    let parents = file.declarations.filter { $0.body.contains(declaration.index) }.sorted { $0.body.count > $1.body.count }
                    let name = (parents.map(\.name) + [declaration.name]).joined(separator: ".")
                    result.append(Symbol(id: "\(file.path):\(declaration.index)", name: name, bases: declaration.bases,
                        declarations: [(fileIndex, declaration)], primary: (fileIndex, declaration), language: "swift"))
                }
            }
        }
        for name in objc.keys.sorted() {
            let entries = objc[name]!
            // A unique interface/implementation pair may live in separate directories.
            // Multiple definitions remain separated by their source stem.
            let definitions = entries.filter { $0.1.kind == "interface" && !$0.1.bases.isEmpty }
            let implementations = entries.filter { $0.1.implementation }
            let groups: [[(Int, PageSource.Declaration)]]
            if definitions.count <= 1 && implementations.count <= 1 { groups = [entries] }
            else {
                groups = Dictionary(grouping: entries) { (files[$0.0].path as NSString).deletingPathExtension }
                    .sorted { $0.key < $1.key }.map(\.value)
            }
            for group in groups {
                let primary = group.first(where: { $0.1.implementation }) ?? group[0]
                result.append(Symbol(id: "\(files[primary.0].path):\(primary.1.index)", name: name,
                    bases: Array(Set(group.flatMap { $0.1.bases })).sorted(), declarations: group,
                    primary: primary, language: "objc"))
            }
        }
        return result.sorted { $0.id < $1.id }
    }

    private struct Engine {
        var context: ScanContext
        var files: [PageSource.File]
        var symbols: [Symbol]
        var nodes: [String: Node] = [:]
        var resourceSymbols = Set<String>()
        var unresolved: [PageUnresolvedEntry] = []

        func resolve(_ name: String, file: Int? = nil) -> Symbol? {
            let matches = symbols.filter { $0.name == name || $0.name.split(separator: ".").last.map(String.init) == name }
            if matches.count == 1 { return matches[0] }
            if let file {
                let local = matches.filter { $0.declarations.contains { $0.0 == file } }
                if local.count == 1 { return local[0] }
            }
            return nil
        }

        func inherits(_ symbol: Symbol, from roots: Set<String>, visited: Set<String> = []) -> Bool {
            guard !visited.contains(symbol.id) else { return false }
            for base in symbol.bases {
                if let parent = resolve(base, file: symbol.primary.0) {
                    if inherits(parent, from: roots, visited: visited.union([symbol.id])) { return true }
                } else if roots.contains(base) { return true }
            }
            return false
        }

        func isView(_ symbol: Symbol) -> Bool {
            inherits(symbol, from: ["View"]) && files[symbol.primary.0].tokens.contains { $0.text == "SwiftUI" }
        }

        func origin(_ path: String) -> String {
            let components = path.split(separator: "/").map(String.init)
            if components.contains("Pods") || path.contains("Carthage/Checkouts/") || path.contains("SourcePackages/checkouts/") {
                return "dependency"
            }
            return context.summary.membership.targets.contains { $0.files.contains { $0.file == path } } ? "project" : "unknown"
        }

        func localizedResourceAnchor(_ path: String) -> String {
            // Only an explicit PBX resource group associates localized resources.
            // A matching filename in unrelated folders is insufficient.
            var relatives = Set([path])
            for target in context.summary.membership.targets {
                for member in target.files where member.file == path && member.phaseKind == "resources" {
                    relatives.formUnion(target.files.filter {
                        $0.phaseID == member.phaseID && $0.buildFileID == member.buildFileID
                            && $0.file.map { ($0 as NSString).lastPathComponent == (path as NSString).lastPathComponent } == true
                    }.compactMap(\.file))
                }
            }
            guard relatives.count > 1, relatives.allSatisfy({ $0.contains(".lproj/") }) else { return path }
            return relatives.sorted { left, right in
                if left.contains("Base.lproj/") != right.contains("Base.lproj/") { return left.contains("Base.lproj/") }
                return left < right
            }[0]
        }

        func conditionalFile(_ path: String) -> Bool {
            context.summary.membership.targets.contains { target in
                target.files.contains { $0.file == path && !$0.conditions.isEmpty }
            }
        }

        mutating func addSourceCandidates() {
            for symbol in symbols where inherits(symbol, from: controllers) {
                let file = files[symbol.primary.0], declaration = symbol.primary.1
                let locations = symbol.declarations.map { files[$0.0].location($0.1.index) }
                let record = PageRecord(id: symbol.id, name: symbol.name, implementation: symbol.language, layout: "code",
                    role: .candidate, locations: locations, sharedSourceID: symbol.id,
                    conditional: symbol.declarations.contains { files[$0.0].tokens[$0.1.index].conditional }
                        || conditionalFile(file.path), origin: origin(file.path))
                let isContainer = inherits(symbol, from: containers)
                // A custom container with its own layout is not assumed to be a pure container.
                let body = file.tokens[declaration.body].map(\.text)
                let hasOwnLayout = body.contains("loadView") || body.contains("addSubview")
                nodes[symbol.id] = Node(record: record, symbol: symbol.id, container: isContainer && !hasOwnLayout)
            }
        }

        mutating func addResource(_ tree: InterfaceTree, path: String) {
            let storyboard = (path as NSString).pathExtension == "storyboard"
            let tags = ["viewController": "UIViewController", "tableViewController": "UITableViewController",
                        "collectionViewController": "UICollectionViewController", "navigationController": "UINavigationController",
                        "tabBarController": "UITabBarController", "splitViewController": "UISplitViewController",
                        "pageViewController": "UIPageViewController"]
            var resourceNodes: [String: String] = [:]
            for element in tree.elements {
                var builtin = tags[element.tag]
                let className = element.attributes["customClass"]
                let symbol = className.flatMap { resolve($0) }
                let fileOwner = element.attributes["placeholderIdentifier"] == "IBFilesOwner"
                if !storyboard && fileOwner, let symbol, inherits(symbol, from: controllers) { builtin = "UIViewController" }
                guard let builtin, storyboard || fileOwner || element.parentIsObjects else { continue }
                let resourceID = element.attributes["id"] ?? "\(element.line):\(element.column)"
                let anchor = localizedResourceAnchor(path)
                var id = "\(anchor)#\(resourceID)"
                let name = className ?? element.attributes["storyboardIdentifier"] ?? "\(builtin) [\(resourceID)]"
                let record = PageRecord(id: id, name: name, implementation: symbol?.language ?? "interface_builder",
                    layout: storyboard ? "storyboard" : "xib", role: .page,
                    locations: [PageLocation(file: path, line: element.line, column: element.column)]
                        + (symbol.map { [$0.primary].map { files[$0.0].location($0.1.index) } } ?? []),
                    sharedSourceID: symbol?.id, conditional: conditionalFile(path)
                        || symbol.map { files[$0.primary.0].tokens[$0.primary.1.index].conditional } == true, origin: origin(path))
                let isContainer = symbol.flatMap { nodes[$0.id]?.container } ?? containers.contains(builtin)
                if let previous = nodes[id] {
                    if previous.record.name == record.name && previous.symbol == symbol?.id {
                        nodes[id]?.record.locations += record.locations
                        resourceNodes[resourceID] = id
                        continue
                    }
                    // Divergent localized object identities are not forced together.
                    id = "\(path)#\(resourceID)"
                }
                nodes[id] = Node(record: record, symbol: symbol?.id, resourceID: resourceID, independent: true, container: isContainer)
                resourceNodes[resourceID] = id
                if let symbol { resourceSymbols.insert(symbol.id) }
            }
            for element in tree.elements where element.tag == "segue" {
                guard let destination = element.attributes["destination"], let key = resourceNodes[destination] else { continue }
                if element.attributes["kind"] == "embed" {
                    nodes[key]?.embedded = true
                    nodes[key]?.independent = false
                }
            }
            // Explicit standalone segues can also open a controller embedded elsewhere.
            for element in tree.elements where element.tag == "segue" && element.attributes["kind"] != "embed" {
                if let destination = element.attributes["destination"], let key = resourceNodes[destination] {
                    nodes[key]?.independent = true
                }
            }
        }

        mutating func mark(_ symbolID: String, embedded: Bool, conditional: Bool) {
            let resourceKeys = nodes.keys.filter { nodes[$0]?.symbol == symbolID && nodes[$0]?.resourceID != nil }
            let keys = resourceKeys.isEmpty ? [symbolID] : resourceKeys
            if nodes[symbolID] == nil, let symbol = symbols.first(where: { $0.id == symbolID }), isView(symbol) {
                let file = files[symbol.primary.0], declaration = symbol.primary.1
                nodes[symbolID] = Node(record: PageRecord(id: symbolID, name: symbol.name, implementation: "swiftui",
                    layout: "code", role: .page, locations: [file.location(declaration.index)], sharedSourceID: symbolID,
                    conditional: file.tokens[declaration.index].conditional, origin: origin(file.path)), symbol: symbolID)
            }
            for key in keys where nodes[key] != nil {
                var node = nodes[key]!
                if embedded { node.embedded = true }
                else { node.independent = true }
                node.record.conditional = node.record.conditional || conditional
                nodes[key] = node
            }
        }

        func destination(_ range: Range<Int>, file fileIndex: Int, visited: Set<String> = []) -> Destination {
            let file = files[fileIndex], tokens = file.tokens
            guard !range.isEmpty else { return .unresolved }
            var start = range.lowerBound
            while start < range.upperBound && ["@", "try", "await", "return"].contains(tokens[start].text) { start += 1 }
            guard start < range.upperBound else { return .unresolved }
            if tokens[start].text == "(", let close = file.pairs[start], close == range.upperBound - 1 {
                return destination((start + 1)..<close, file: fileIndex, visited: visited)
            }
            if tokens[start].text == "[" {
                // Objective-C [[Class alloc] init...] or [Class new].
                var cursor = start + 1
                while cursor < range.upperBound && tokens[cursor].text == "[" { cursor += 1 }
                if cursor + 1 < range.upperBound, ["alloc", "new"].contains(tokens[cursor + 1].text),
                   let symbol = resolve(tokens[cursor].text, file: fileIndex) { return .symbol(symbol.id) }
                if cursor + 1 < range.upperBound, ["alloc", "new"].contains(tokens[cursor + 1].text),
                   controllers.contains(tokens[cursor].text) { return .inlineController(start, tokens[cursor].text) }
                return .unresolved
            }
            if tokens[start].text == "self", let owner = file.owner(start), let symbol = resolve(owner.name, file: fileIndex) {
                return .symbol(symbol.id)
            }
            if PageSource.isIdentifier(tokens[start]) {
                var name = tokens[start].text, cursor = start + 1
                while cursor + 1 < range.upperBound, tokens[cursor].text == ".", PageSource.isIdentifier(tokens[cursor + 1]) {
                    name += "." + tokens[cursor + 1].text; cursor += 2
                }
                if cursor < range.upperBound, tokens[cursor].text == "<" {
                    while cursor < range.upperBound && tokens[cursor].text != ">" { cursor += 1 }; cursor += 1
                }
                if cursor < range.upperBound, tokens[cursor].text == "(" {
                    if let symbol = resolve(name, file: fileIndex) { return .symbol(symbol.id) }
                    let short = name.split(separator: ".").last.map(String.init) ?? name
                    if short == "UIHostingController", let content = file.labeledArgument("rootView", open: cursor) {
                        return destination(content, file: fileIndex, visited: visited)
                    }
                    if controllers.contains(short) { return .inlineController(start, short) }
                    if ["UIAlertController", "UIImagePickerController", "UIActivityViewController", "SFSafariViewController",
                        "UIDocumentPickerViewController"].contains(short) { return .system }
                }
                if cursor == range.upperBound, !visited.contains(name), let value = file.binding(name, before: start) {
                    return destination(value, file: fileIndex, visited: visited.union([name]))
                }
            }
            return .unresolved
        }

        mutating func use(_ range: Range<Int>, file: Int, at index: Int, kind: String, embedded: Bool = false, swiftUI: Bool = false) {
            let input = files[file]
            let result = destination(range, file: file)
            switch result {
            case .symbol(let id):
                guard let symbol = symbols.first(where: { $0.id == id }), inherits(symbol, from: controllers) || isView(symbol) else {
                    addUnresolved(file, index, kind); return
                }
                let resources = nodes.values.filter { $0.symbol == id && $0.resourceID != nil }
                if resources.count > 1 {
                    // A class reference does not identify which of its resource layouts is used.
                    addUnresolved(file, index, "resource_binding")
                } else { mark(id, embedded: embedded, conditional: input.tokens[index].conditional) }
            case .system: break
            case .inlineController(let start, let name):
                let location = input.location(start), id = "\(input.path):controller:\(start)"
                var node = nodes[id] ?? Node(record: PageRecord(id: id, name: "\(name) [\(location.line):\(location.column)]",
                    implementation: (input.path as NSString).pathExtension == "swift" ? "swift" : "objc", layout: "code",
                    role: .page, locations: [location], sharedSourceID: nil,
                    conditional: input.tokens[start].conditional, origin: origin(input.path)), container: containers.contains(name))
                node.independent = node.independent || !embedded
                node.embedded = node.embedded || embedded
                nodes[id] = node
            case .unresolved:
                if swiftUI, let start = range.first, isInlineLayout(range, file: file) {
                    let location = input.location(start), id = "\(input.path):inline:\(start)"
                    nodes[id] = Node(record: PageRecord(id: id, name: "\(location.file):\(location.line)", implementation: "swiftui",
                        layout: "code", role: .page, locations: [location], sharedSourceID: nil,
                        conditional: input.tokens[index].conditional, origin: origin(input.path)), independent: true)
                } else { addUnresolved(file, index, kind) }
            }
        }

        mutating func addUnresolved(_ file: Int, _ index: Int, _ kind: String) {
            let location = files[file].location(index)
            unresolved.append(PageUnresolvedEntry(file: location.file, line: location.line, column: location.column, kind: kind))
        }

        func isInlineLayout(_ range: Range<Int>, file: Int) -> Bool {
            let names: Set<String> = ["VStack", "HStack", "ZStack", "List", "Form", "ScrollView", "Text", "GeometryReader"]
            return range.first.map { names.contains(files[file].tokens[$0].text) } ?? false
        }

        mutating func swiftUIContent(_ range: Range<Int>, file: Int, at index: Int, kind: String) {
            let input = files[file], tokens = input.tokens
            guard !range.isEmpty else { addUnresolved(file, index, kind); return }
            var start = range.lowerBound
            // Destination builders may declare closure parameters before `in`.
            if let separator = range.prefix(12).first(where: { tokens[$0].text == "in" }) { start = separator + 1 }
            if start < range.upperBound, tokens[start].text == "return" { start += 1 }
            guard start < range.upperBound else { addUnresolved(file, index, kind); return }
            if wrappers.contains(tokens[start].text), let open = (start..<range.upperBound).first(where: { tokens[$0].text == "{" }),
               let close = input.pairs[open] {
                swiftUIContent((open + 1)..<close, file: file, at: index, kind: kind); return
            }
            if tokens[start].text == "TabView" { return } // Its direct children are collected separately.
            if tokens[start].text == "if" || tokens[start].text == "switch" {
                addUnresolved(file, index, kind); return
            }
            // Resolve only the root expression, never every child View in its body.
            let end = input.expressionEnd(start, limit: range.upperBound)
            use(start..<end, file: file, at: index, kind: kind, swiftUI: true)
        }

        mutating func collectReferences() throws {
            for (fileIndex, file) in files.enumerated() {
                let tokens = file.tokens
                let swiftUI = tokens.contains { $0.text == "SwiftUI" }
                for index in tokens.indices where !tokens[index].literal {
                    try context.operation?.checkpoint()
                    let name = tokens[index].text
                    if ["pushViewController", "present", "presentViewController", "addChild", "addChildViewController"].contains(name),
                       index == 0 || !["func", "void"].contains(tokens[index - 1].text) {
                        let embedded = name.hasPrefix("addChild")
                        if index + 1 < tokens.count, tokens[index + 1].text == "(", let argument = file.arguments(index + 1).first {
                            use(file.value(argument), file: fileIndex, at: index, kind: embedded ? "embedded" : "navigation", embedded: embedded)
                        } else if index + 1 < tokens.count, tokens[index + 1].text == ":" {
                            let start = index + 2
                            var end = start
                            while end < tokens.count && tokens[end].text != "]" {
                                if end + 1 < tokens.count, tokens[end + 1].text == ":" { break }
                                if tokens[end].text == "[", let close = file.pairs[end] { end = close + 1 } else { end += 1 }
                            }
                            use(start..<end, file: fileIndex, at: index, kind: embedded ? "embedded" : "navigation", embedded: embedded)
                        }
                    }
                    if ["rootViewController", "setRootViewController", "initWithRootViewController"].contains(name), index + 1 < tokens.count {
                        if tokens[index + 1].text == "=" {
                            use((index + 2)..<file.expressionEnd(index + 2), file: fileIndex, at: index, kind: "root")
                        } else if tokens[index + 1].text == ":" {
                            let end = file.expressionEnd(index + 2)
                            use((index + 2)..<end, file: fileIndex, at: index, kind: "root")
                        }
                    }
                    if ["viewControllers", "setViewControllers"].contains(name), index + 1 < tokens.count,
                       ["=", ":", "("].contains(tokens[index + 1].text) {
                        var start = index + 2
                        if tokens[index + 1].text == "(", let first = file.arguments(index + 1).first { start = first.lowerBound }
                        if start < tokens.count, tokens[start].text == "@" { start += 1 }
                        if start < tokens.count, tokens[start].text == "[", let close = file.pairs[start] {
                            // Swift controller arrays; Objective-C @[...] has the same item boundaries.
                            var item = start + 1, cursor = item
                            while cursor <= close {
                                if cursor == close || tokens[cursor].text == "," {
                                    if item < cursor { use(item..<cursor, file: fileIndex, at: index, kind: "container_child") }
                                    item = cursor + 1
                                } else if ["(", "[", "{"].contains(tokens[cursor].text), let end = file.pairs[cursor] { cursor = end }
                                cursor += 1
                            }
                        }
                    }
                    if name == "UIHostingController", index + 1 < tokens.count, tokens[index + 1].text == "(",
                       let content = file.labeledArgument("rootView", open: index + 1) {
                        use(content, file: fileIndex, at: index, kind: "hosting", swiftUI: true)
                    }
                    // Explicit nib initializers supplement File's Owner bindings.
                    if ["nibName", "initWithNibName"].contains(name), index + 1 < tokens.count, tokens[index + 1].text == ":" {
                        var literal = index + 2
                        if literal < tokens.count, tokens[literal].text == "@" { literal += 1 }
                        if literal < tokens.count, tokens[literal].literal { bindNib(tokens[literal].text, file: fileIndex, at: index) }
                    }
                    guard swiftUI else { continue }
                    if ["WindowGroup", "NavigationLink", "navigationDestination", "sheet", "fullScreenCover", "TabView"].contains(name) {
                        let memberOnly = ["sheet", "fullScreenCover", "navigationDestination"].contains(name)
                        if memberOnly && (index == 0 || tokens[index - 1].text != ".") { continue }
                        var cursor = index + 1, argument: Range<Int>?
                        if cursor < tokens.count, tokens[cursor].text == "(", let close = file.pairs[cursor] {
                            argument = file.labeledArgument("destination", open: cursor)
                                ?? file.labeledArgument("content", open: cursor)
                            cursor = close + 1
                        }
                        if let argument { swiftUIContent(argument, file: fileIndex, at: index, kind: name) }
                        else if cursor < tokens.count, tokens[cursor].text == "{", let close = file.pairs[cursor] {
                            if name == "TabView" { collectTabs((cursor + 1)..<close, file: fileIndex, at: index) }
                            else { swiftUIContent((cursor + 1)..<close, file: fileIndex, at: index, kind: name) }
                        } else { addUnresolved(fileIndex, index, name) }
                    }
                }
                collectViewRouterCandidates(file: fileIndex)
            }
        }

        /// A finite custom-router pattern. These remain candidates: switching subviews
        /// alone cannot prove that the alternatives are whole business screens.
        mutating func collectViewRouterCandidates(file fileIndex: Int) {
            let file = files[fileIndex], tokens = file.tokens
            for index in tokens.indices where tokens[index].text == "switch" {
                guard let open = (index + 1..<tokens.count).first(where: { tokens[$0].text == "{" }),
                      let close = file.pairs[open] else { continue }
                var assignments: [String: Set<String>] = [:]
                for cursor in open + 1..<close where tokens[cursor].text == "=" && cursor > 0 {
                    let variable = tokens[cursor - 1].text
                    guard PageSource.isIdentifier(tokens[cursor - 1]), cursor + 1 < close,
                          case .symbol(let id) = destination((cursor + 1)..<file.expressionEnd(cursor + 1, limit: close), file: fileIndex),
                          let symbol = symbols.first(where: { $0.id == id }), inherits(symbol, from: ["UIView"]),
                          !inherits(symbol, from: controllers) else { continue }
                    assignments[variable, default: []].insert(id)
                }
                for (variable, ids) in assignments where ids.count > 1 {
                    let end = file.scope(index).flatMap { file.pairs[$0] } ?? tokens.count
                    guard close + 1 < end, (close + 1..<end).contains(where: { cursor in
                        tokens[cursor].text == "addSubview" && cursor + 2 < end
                            && ["(", ":"].contains(tokens[cursor + 1].text) && tokens[cursor + 2].text == variable
                    }) else { continue }
                    for id in ids {
                        guard nodes[id] == nil, let symbol = symbols.first(where: { $0.id == id }) else { continue }
                        let source = files[symbol.primary.0], declaration = symbol.primary.1
                        nodes[id] = Node(record: PageRecord(id: id, name: symbol.name, implementation: symbol.language, layout: "code",
                            role: .candidate, locations: [source.location(declaration.index)], sharedSourceID: id,
                            conditional: tokens[index].conditional || source.tokens[declaration.index].conditional,
                            origin: origin(source.path)), symbol: id)
                    }
                    addUnresolved(fileIndex, index, "view_router")
                }
            }
        }

        mutating func collectTabs(_ range: Range<Int>, file: Int, at index: Int) {
            let input = files[file], tokens = input.tokens
            var cursor = range.lowerBound
            while cursor < range.upperBound {
                if tokens[cursor].text == "." {
                    cursor += 2
                    if cursor < range.upperBound, ["(", "{"].contains(tokens[cursor].text), let close = input.pairs[cursor] { cursor = close + 1 }
                    continue
                }
                let end = input.expressionEnd(cursor, limit: range.upperBound)
                guard end > cursor else { cursor += 1; continue }
                swiftUIContent(cursor..<end, file: file, at: cursor, kind: "tab")
                cursor = end
            }
        }

        mutating func bindNib(_ name: String, file: Int, at index: Int) {
            let input = files[file]
            var symbol: Symbol?
            // Locate a surrounding Swift initializer, or an Objective-C allocation.
            if let open = input.pairs.keys.filter({ $0 < index && input.tokens[$0].text == "(" && (input.pairs[$0] ?? 0) > index }).max(), open > 0 {
                symbol = resolve(input.tokens[open - 1].text, file: file)
            }
            if symbol == nil, let open = input.pairs.keys.filter({ $0 < index && input.tokens[$0].text == "[" && (input.pairs[$0] ?? 0) > index }).max() {
                let end = input.pairs[open]!
                if case .symbol(let id) = destination(open..<(end + 1), file: file) {
                    symbol = symbols.first { $0.id == id }
                }
            }
            // Only self/super initializers inherit the current declaration's identity.
            let preceding = input.tokens[max(0, index - 5)..<index].map(\.text)
            if symbol == nil, preceding.contains("self") || preceding.contains("super"),
               let owner = input.owner(index) { symbol = resolve(owner.name, file: file) }
            guard let symbol, inherits(symbol, from: controllers) else { return }
            let matching = context.files.filter { ($0 as NSString).pathExtension == "xib" && (($0 as NSString).lastPathComponent as NSString).deletingPathExtension == name }
            guard matching.count == 1, let path = matching.first,
                  !nodes.values.contains(where: { $0.record.layout == "xib" && $0.record.locations.contains { $0.file == path } && $0.symbol == symbol.id }) else { return }
            // The resource must have been successfully parsed before it can add a page.
            guard let data = context.contents[path], InterfaceTree.parse(data) != nil else { return }
            let id = "\(path)#bound:\(symbol.id)"
            nodes[id] = Node(record: PageRecord(id: id, name: symbol.name, implementation: symbol.language, layout: "xib", role: .page,
                locations: [PageLocation(file: path, line: 1, column: 1), files[symbol.primary.0].location(symbol.primary.1.index)],
                sharedSourceID: symbol.id, conditional: input.tokens[index].conditional, origin: origin(path)), symbol: symbol.id, resourceID: path, independent: true)
            resourceSymbols.insert(symbol.id)
        }

        mutating func finish() -> [PageRecord] {
            // Source is a shared implementation link, not an extra page alongside resources.
            for key in resourceSymbols { nodes.removeValue(forKey: key) }
            for key in nodes.keys {
                var node = nodes[key]!
                if node.container { node.record.role = .container }
                else if node.independent { node.record.role = .page }
                else if node.embedded { node.record.role = .embedded }
                else { node.record.role = .candidate }
                node.record.locations = Array(Set(node.record.locations)).sorted {
                    ($0.file, $0.line, $0.column) < ($1.file, $1.line, $1.column)
                }
                nodes[key] = node
            }
            return nodes.values.map(\.record).sorted { ($0.name, $0.id) < ($1.name, $1.id) }
        }
    }

    /// No external entities or DTDs. Keep XML object IDs separate from source symbols.
    private final class InterfaceTree: NSObject, XMLParserDelegate {
        struct Element {
            var tag: String
            var attributes: [String: String]
            var line: Int
            var column: Int
            var parentIsObjects: Bool
        }
        var elements: [Element] = []
        private var stack: [String] = []

        static func parse(_ data: Data) -> InterfaceTree? {
            guard !String(decoding: data, as: UTF8.self).uppercased().contains("<!DOCTYPE") else { return nil }
            let tree = InterfaceTree(), parser = XMLParser(data: data)
            parser.shouldResolveExternalEntities = false; parser.delegate = tree
            return parser.parse() && tree.elements.first?.tag == "document" ? tree : nil
        }
        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String]) {
            elements.append(Element(tag: elementName, attributes: attributeDict, line: max(1, parser.lineNumber),
                column: max(1, parser.columnNumber), parentIsObjects: stack.last == "objects"))
            stack.append(elementName)
        }
        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) { _ = stack.popLast() }
    }
}
