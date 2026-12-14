import Foundation

struct ProjectMembershipChecks {
    enum Failure: Error { case assertion(String) }
    static func run() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("healthscan-membership-" + UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        func expect(_ value: @autoclosure () -> Bool, _ message: String) throws {
            if !value() { throw Failure.assertion(message) }
        }
        func write(_ path: String, _ data: Data) throws {
            let url = root.appendingPathComponent(path)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url)
        }
        let projectFile = "Product.xcodeproj/project.pbxproj"
        var objects: [String: [String: Any]] = [
            "PROJECT": ["isa": "PBXProject", "mainGroup": "ROOT", "targets": ["APP", "EXAMPLE", "SDK"], "buildConfigurationList": "CONFIGS"],
            "ROOT": ["isa": "PBXGroup", "children": ["VIRTUAL", "RESOURCE_REF", "EXAMPLE_RESOURCE_REF", "SDK_SOURCE"]],
            "VIRTUAL": ["isa": "PBXGroup", "name": "Display Name Only", "children": ["PHYSICAL"]],
            "PHYSICAL": ["isa": "PBXGroup", "path": "Source Folder", "children": ["SOURCE"]],
            "SOURCE": ["isa": "PBXFileReference", "path": "Shared.swift"],
            "SDK_SOURCE": ["isa": "PBXFileReference", "path": "SDK.swift", "sourceTree": "SOURCE_ROOT"],
            "RESOURCE_REF": ["isa": "PBXFileReference", "path": "Resource.plist"],
            "EXAMPLE_RESOURCE_REF": ["isa": "PBXFileReference", "path": "Example/Resource.plist"],
            "CONFIGS": ["isa": "XCConfigurationList", "buildConfigurations": ["RELEASE"]],
            "RELEASE": ["isa": "XCBuildConfiguration", "name": "Release", "buildSettings": [:]],
            "APP": ["isa": "PBXNativeTarget", "name": "Product", "productType": "com.apple.product-type.application", "buildConfigurationList": "CONFIGS", "buildPhases": ["APP_SOURCES", "APP_RESOURCES", "APP_LINKS"], "dependencies": ["BUILD_ONLY"]],
            "EXAMPLE": ["isa": "PBXNativeTarget", "name": "Example", "productType": "com.apple.product-type.application", "buildConfigurationList": "CONFIGS", "buildPhases": ["EXAMPLE_SOURCES", "EXAMPLE_RESOURCES"]],
            "SDK": ["isa": "PBXNativeTarget", "name": "Library", "productType": "com.apple.product-type.framework", "productReference": "SDK_PRODUCT", "buildConfigurationList": "CONFIGS", "buildPhases": ["SDK_SOURCES", "SDK_RESOURCES"]],
            "BUILD_ONLY": ["isa": "PBXTargetDependency", "target": "EXAMPLE"],
            "SDK_PRODUCT": ["isa": "PBXFileReference", "path": "Library.framework", "sourceTree": "BUILT_PRODUCTS_DIR"],
            "APP_SOURCES": ["isa": "PBXSourcesBuildPhase", "files": ["APP_SOURCE"]],
            "APP_RESOURCES": ["isa": "PBXResourcesBuildPhase", "files": []],
            "APP_LINKS": ["isa": "PBXFrameworksBuildPhase", "files": []],
            "EXAMPLE_SOURCES": ["isa": "PBXSourcesBuildPhase", "files": ["EXAMPLE_SOURCE"]],
            "EXAMPLE_RESOURCES": ["isa": "PBXResourcesBuildPhase", "files": ["EXAMPLE_RESOURCE"]],
            "SDK_SOURCES": ["isa": "PBXSourcesBuildPhase", "files": ["SDK_BUILD_SOURCE"]],
            "SDK_RESOURCES": ["isa": "PBXResourcesBuildPhase", "files": []],
            "APP_SOURCE": ["isa": "PBXBuildFile", "fileRef": "SOURCE"],
            "EXAMPLE_SOURCE": ["isa": "PBXBuildFile", "fileRef": "SOURCE"],
            "SDK_BUILD_SOURCE": ["isa": "PBXBuildFile", "fileRef": "SDK_SOURCE"],
            "APP_RESOURCE": ["isa": "PBXBuildFile", "fileRef": "RESOURCE_REF"],
            "EXAMPLE_RESOURCE": ["isa": "PBXBuildFile", "fileRef": "EXAMPLE_RESOURCE_REF"],
            "SDK_LINK": ["isa": "PBXBuildFile", "fileRef": "SDK_PRODUCT"]
        ]
        let valid: [String: Any] = ["Fixture": "Resource"]
        try write("Source Folder/Shared.swift", Data("let defaults = UserDefaults.standard\n".utf8))
        try write("SDK.swift", Data("let defaults = UserDefaults.standard\n".utf8))
        for path in ["Resource.plist", "Example/Resource.plist"] {
            try write(path, PropertyListSerialization.data(fromPropertyList: valid, format: .xml, options: 0))
        }
        func scan(_ target: String? = "APP", configuration: String = "Release") throws -> ScanReport {
            try write(projectFile, PropertyListSerialization.data(fromPropertyList: ["rootObject": "PROJECT", "objects": objects], format: .xml, options: 0))
            return try Scanner.scan(ScanRequest(root: root, targetID: target.map { projectFile + "#" + $0 }, configuration: configuration))
        }
        func target(_ report: ScanReport, _ id: String = "APP") -> ProjectTargetMembership {
            report.context.membership.targets.first { $0.id == projectFile + "#" + id }!
        }
        let unselected = try scan(nil)
        try expect(unselected.context.membership.targets.allSatisfy { $0.selectedScope == .allTargets }, "Default scan retains all component members")
        let isolated = try scan()
        try expect(target(isolated).selectedScope == .selected && target(isolated, "EXAMPLE").selectedScope == .outside, "Build-only dependency is distinct from a shipped component")
        let index = try ProjectMembershipIndex(isolated.context.membership)
        try expect(index.owners(of: "Source Folder/Shared.swift", phase: "sources").count == 2, "A shared source retains both target owners")
        try expect(index.owners(of: "Resource.plist", phase: "resources").isEmpty, "An unowned resource has no invented target")
        objects["APP_RESOURCES"]?["files"] = ["APP_RESOURCE"]
        let covered = try scan()
        try expect(target(covered).files.contains { $0.file == "Resource.plist" && $0.phaseKind == "resources" }, "Resource retains Resources evidence")
        objects["APP_LINKS"]?["files"] = ["SDK_LINK"]
        let linked = try scan()
        try expect(target(linked, "SDK").selectedScope == .linked, "Explicit product link retains target identity")
        objects["SDK_LINK"]?["platformFilter"] = "ios"
        let conditionalLink = try scan()
        try expect(!target(conditionalLink, "SDK").scopeConditions.isEmpty, "Conditional link retains unresolved delivery conditions")
        objects["SDK_LINK"]?.removeValue(forKey: "platformFilter")
        objects["APP_LINKS"]?["isa"] = "PBXCopyFilesBuildPhase"
        let copy = try scan()
        try expect(target(copy, "SDK").selectedScope == .copied && !target(copy, "SDK").scopeConditions.isEmpty, "Copy destination remains conditional")
        objects["APP_LINKS"]?["isa"] = "PBXFrameworksBuildPhase"
        objects["APP_SOURCE"]?["platformFilters"] = ["ios"]
        let conditionalSource = try scan()
        try expect(target(conditionalSource).files.contains { $0.phaseKind == "sources" && !$0.conditions.isEmpty }, "Conditional source evidence remains")
        objects["APP_SOURCE"]?.removeValue(forKey: "platformFilters")
        objects["RELEASE"]?["baseConfigurationReference"] = "CONFIG_FILE"
        let xcconfig = try scan()
        try expect(!target(xcconfig).conditions.isEmpty, "xcconfig retains unresolved conditions")
        objects["RELEASE"]?.removeValue(forKey: "baseConfigurationReference")
        objects["RELEASE"]?["buildSettings"] = ["EXCLUDED_SOURCE_FILE_NAMES[sdk=iphonesimulator*]": "Shared.swift"]
        let excluded = try scan()
        try expect(!target(excluded).conditions.isEmpty, "Conditional source exclusions retain conditions")
        objects["RELEASE"]?["buildSettings"] = [:]
        for mechanism in ["script", "sync", "rule", "unresolved", "folder", "deployment", "actionMask"] {
            let saved = objects
            switch mechanism {
            case "script": objects["APP"]?["buildPhases"] = ["APP_SOURCES", "APP_RESOURCES", "SCRIPT"]; objects["SCRIPT"] = ["isa": "PBXShellScriptBuildPhase"]
            case "sync": objects["APP"]?["fileSystemSynchronizedGroups"] = ["SYNC"]
            case "rule": objects["APP"]?["buildRules"] = ["RULE"]
            case "unresolved": objects["RESOURCE_REF"]?["path"] = "$(UNKNOWN)/Resource.plist"
            case "folder": objects["RESOURCE_REF"]?["lastKnownFileType"] = "folder"
            case "deployment": objects["APP_RESOURCES"]?["runOnlyForDeploymentPostprocessing"] = "1"
            default: objects["APP_RESOURCES"]?["buildActionMask"] = "8"
            }
            let incomplete = try scan()
            try expect(!target(incomplete).resourceInventoryComplete, "Incomplete resource mechanism stays unknown: " + mechanism)
            objects = saved
        }
        let json = try JSONSerialization.jsonObject(with: covered.jsonData()) as! [String: Any]
        try expect(json["schema_version"] as? Int == 28, "Versioned membership export")
        print("PASS membership: resource ownership / shared Sources / unrelated products / links and copies / conditional resources / JSON")

        func resolve(_ configuration: String = "Release", operation: ScanOperation? = nil) throws -> ProjectMembership {
            try ProjectMembershipResolver.resolve(projectFile: projectFile, objects: objects, project: objects["PROJECT"]!, root: root.standardizedFileURL, configuration: configuration, indexedFiles: [], operation: operation)
        }
        let missingConfig = try resolve("Debug")
        try expect(missingConfig.targets.allSatisfy { !$0.conditions.isEmpty && $0.configuration == "Debug" }, "No fallback to Release")
        objects["SOURCE"]?["sourceTree"] = "<absolute>"
        objects["SOURCE"]?["path"] = root.appendingPathComponent("Source Folder/Shared.swift").path
        let absolute = try resolve()
        let absoluteIndex = try ProjectMembershipIndex(absolute)
        try expect(absoluteIndex.owners(of: "Source Folder/Shared.swift", phase: "sources").count == 2, "In-root absolute reference")
        objects["SOURCE"]?["path"] = "/outside/Shared.swift"
        let outside = try resolve()
        try expect(outside.targets.first!.files.first { $0.referenceID == "SOURCE" }?.file == nil, "Outside root never guessed")
        objects["SOURCE"] = ["isa": "PBXFileReference", "path": "Shared.swift"]
        objects["ROOT"]?["children"] = ["VIRTUAL", "OTHER", "RESOURCE_REF", "EXAMPLE_RESOURCE_REF", "SDK_SOURCE"]
        objects["OTHER"] = ["isa": "PBXGroup", "path": "Other", "children": ["SOURCE", "ROOT"]]
        let ambiguous = try resolve()
        try expect(ambiguous.targets.first!.files.first { $0.referenceID == "SOURCE" }?.file == nil, "Ambiguous group paths cannot pick arbitrary owner")
        try expect(ambiguous.issues.contains { $0.contains("循环") } && ambiguous.issues.contains { $0.contains("歧义") }, "Cycles and ambiguity retained")
        objects["SOURCE"]?.removeValue(forKey: "path")
        objects["SOURCE"]?["name"] = "Shared.swift"
        let displayOnly = try resolve()
        try expect(displayOnly.targets.first!.files.first { $0.referenceID == "SOURCE" }?.file == nil, "Display name cannot replace missing path")
        let operation = ScanOperation()
        operation.cancel()
        do { _ = try resolve(operation: operation); throw Failure.assertion("Expected cancellation") }
        catch is CancellationError { }
        print("PASS membership resolver: virtual/physical groups / absolute and outside root / config absence / ambiguity and cycles / display names / cancellation")
    }
}
