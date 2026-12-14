import Foundation
import Darwin

enum DeliveryFingerprintChecks {
    enum Failure: Error { case assertion(String) }
    static func run() async throws {
        let fm = FileManager.default
        let temporary = fm.temporaryDirectory.appendingPathComponent("healthscan-fingerprint-" + UUID().uuidString)
        let root = temporary.appendingPathComponent("Customer")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: temporary) }
        func expect(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
            if try !condition() { throw Failure.assertion(message) }
        }
        func write(_ path: String, _ data: Data) throws {
            let url = root.appendingPathComponent(path)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url)
        }
        func text(_ path: String, _ value: String = "fixture") throws { try write(path, Data(value.utf8)) }
        let projectPath = "App.xcodeproj/project.pbxproj"
        let request = ScanRequest(root: root.appendingPathComponent("App.xcodeproj"))
        var objects: [String: [String: Any]] = [
            "P": ["isa": "PBXProject", "mainGroup": "ROOT", "targets": ["APP", "TEST"], "buildConfigurationList": "PC", "projectReferences": [["ProjectRef": "CHILD"]]],
            "ROOT": ["isa": "PBXGroup", "children": ["MAIN", "TESTSRC", "HEADER", "ASSETS", "BINARY", "COPY", "UNUSED", "DOC", "BASE", "CHILD", "PRODUCT", "SDK", "LOCALE"]],
            "APP": ["isa": "PBXNativeTarget", "name": "App", "buildConfigurationList": "TC", "buildPhases": ["SOURCES", "HEADERS", "RESOURCES", "LINKS", "COPIES", "SCRIPT"]],
            "TEST": ["isa": "PBXNativeTarget", "name": "AppTests", "productType": "com.apple.product-type.bundle.unit-test", "productReference": "PRODUCT", "buildConfigurationList": "TC", "buildPhases": ["TESTSOURCES"]],
            "PC": ["isa": "XCConfigurationList", "buildConfigurations": ["PR", "PD"]],
            "PR": ["isa": "XCBuildConfiguration", "name": "Release", "baseConfigurationReference": "BASE", "buildSettings": [:]],
            "PD": ["isa": "XCBuildConfiguration", "name": "Debug", "baseConfigurationReference": "BASE", "buildSettings": [:]],
            "TC": ["isa": "XCConfigurationList", "buildConfigurations": ["TR", "TD"]],
            "TR": ["isa": "XCBuildConfiguration", "name": "Release", "buildSettings": ["INFOPLIST_FILE": "Settings/Release.plist", "CODE_SIGN_ENTITLEMENTS": "Settings/App.entitlements", "SWIFT_OBJC_BRIDGING_HEADER": "Source/Bridge.h"]],
            "TD": ["isa": "XCBuildConfiguration", "name": "Debug", "buildSettings": ["INFOPLIST_FILE": "Settings/Debug.plist", "HEADER_SEARCH_PATHS": ["$(SRCROOT)/Headers"]]],
            "SOURCES": ["isa": "PBXSourcesBuildPhase", "files": ["BMAIN"]],
            "TESTSOURCES": ["isa": "PBXSourcesBuildPhase", "files": ["BTEST", "BMAIN"]],
            "HEADERS": ["isa": "PBXHeadersBuildPhase", "files": ["BHEADER"]],
            "RESOURCES": ["isa": "PBXResourcesBuildPhase", "files": ["BASSETS", "BLOCALE"]],
            "LINKS": ["isa": "PBXFrameworksBuildPhase", "files": ["BBINARY", "BSDK", "BPRODUCT"]],
            "COPIES": ["isa": "PBXCopyFilesBuildPhase", "files": ["BCOPY"]],
            "SCRIPT": ["isa": "PBXShellScriptBuildPhase", "shellScript": "echo fixture", "inputPaths": ["$(SRCROOT)/Scripts/build.sh"], "inputFileListPaths": ["$(SRCROOT)/Scripts/inputs.xcfilelist"]],
            "LOCALE": ["isa": "PBXVariantGroup", "name": "Localizable.strings", "children": ["EN", "ZH"]],
            "EN": ["isa": "PBXFileReference", "path": "en.lproj/Localizable.strings", "sourceTree": "SOURCE_ROOT"],
            "ZH": ["isa": "PBXFileReference", "path": "zh-Hans.lproj/Localizable.strings", "sourceTree": "SOURCE_ROOT"],
            "MAIN": ["isa": "PBXFileReference", "path": "Source/Main.m"],
            "TESTSRC": ["isa": "PBXFileReference", "path": "Tests/Test.swift"],
            "HEADER": ["isa": "PBXFileReference", "path": "Headers/Public.h"],
            "ASSETS": ["isa": "PBXFileReference", "path": "Assets.xcassets", "lastKnownFileType": "folder.assetcatalog"],
            "BINARY": ["isa": "PBXFileReference", "path": "Vendor/SDK.framework"],
            "COPY": ["isa": "PBXFileReference", "path": "Bundled/Help.md"],
            "UNUSED": ["isa": "PBXFileReference", "path": "Source/Unused.swift"],
            "DOC": ["isa": "PBXFileReference", "path": "README.md"],
            "BASE": ["isa": "PBXFileReference", "path": "Settings/Base.xcconfig"],
            "CHILD": ["isa": "PBXFileReference", "path": "Related/Child.xcodeproj"],
            "SDK": ["isa": "PBXFileReference", "path": "System/Library/Frameworks/UIKit.framework", "sourceTree": "SDKROOT"],
            "PRODUCT": ["isa": "PBXFileReference", "path": "AppTests.xctest", "sourceTree": "BUILT_PRODUCTS_DIR"]
        ]
        for (build, reference) in ["BMAIN": "MAIN", "BTEST": "TESTSRC", "BHEADER": "HEADER", "BASSETS": "ASSETS", "BBINARY": "BINARY", "BCOPY": "COPY", "BSDK": "SDK", "BPRODUCT": "PRODUCT", "BLOCALE": "LOCALE"] {
            objects[build] = ["isa": "PBXBuildFile", "fileRef": reference]
        }
        objects["BMAIN"]?["platformFilter"] = "ios"
        func saveProject() throws { try write(projectPath, PropertyListSerialization.data(fromPropertyList: ["rootObject": "P", "objects": objects], format: .xml, options: 0)) }
        try saveProject()
        try text("Source/Main.m", "#import \"Private.h\"\nint value = 1;\n")
        try text("Source/Private.h", "#define VALUE 1\n")
        try text("Source/Bridge.h", "#include \"Private.h\"\n")
        try text("Settings/Base.xcconfig", "#include \"Common.xcconfig\"\n#include? \"Absent.xcconfig\"\n")
        try text("Settings/Common.xcconfig", "INFOPLIST_FILE = $(SRCROOT)/Settings/Inherited.plist\n")
        try text("Scripts/inputs.xcfilelist", "# declared input\n$(SRCROOT)/Inputs/data.json\n$(BUILT_PRODUCTS_DIR)/Generated.dat\n")
        let expected = ["Tests/Test.swift", "Headers/Public.h", "Assets.xcassets/Icon.imageset/icon.png", "Assets.xcassets/Contents.json", "Bundled/Help.md", "Settings/Release.plist", "Settings/Debug.plist", "Settings/App.entitlements", "Scripts/build.sh", "Inputs/data.json", "en.lproj/Localizable.strings", "zh-Hans.lproj/Localizable.strings", "Podfile", "Podfile.lock", "Package.resolved", "App.xcodeproj/xcshareddata/xcschemes/App.xcscheme", "App.xcodeproj/project.xcworkspace/contents.xcworkspacedata", "App.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved", "Related/Child.m"]
        for file in expected { try text(file) }
        try text("App.xcodeproj/xcshareddata/xcschemes/App.xcscheme", "<Scheme><BuildAction><BuildableReference ReferencedContainer=\"container:App.xcodeproj\"/></BuildAction></Scheme>")
        try text("App.xcodeproj/project.xcworkspace/contents.xcworkspacedata", "<Workspace><FileRef location=\"self:\"/></Workspace>")
        let child: [String: Any] = ["rootObject": "P", "objects": [
            "P": ["isa": "PBXProject", "mainGroup": "ROOT", "targets": ["T"]], "ROOT": ["isa": "PBXGroup", "children": ["F"]],
            "T": ["isa": "PBXNativeTarget", "name": "Child", "buildPhases": ["S"]], "S": ["isa": "PBXSourcesBuildPhase", "files": ["B"]],
            "B": ["isa": "PBXBuildFile", "fileRef": "F"], "F": ["isa": "PBXFileReference", "path": "Child.m"]]]
        try write("Related/Child.xcodeproj/project.pbxproj", PropertyListSerialization.data(fromPropertyList: child, format: .xml, options: 0))
        try write("Vendor/SDK.framework/SDK", Data(repeating: 0xAC, count: 17 * 1024 * 1024))
        for file in ["README.md", "Docs/design.md", "Source/Unused.swift", "Logs/build.log", "Backup.zip", "Unrelated.xcodeproj/project.pbxproj", "App.xcodeproj/xcuserdata/User/state", "Vendor/SDK.framework/.DS_Store"] { try text(file) }
        func capture(_ input: ScanRequest? = nil) throws -> DeliveryFingerprint { try DeliveryFingerprint.capture(input ?? request) }
        let initial = try capture()
        try expect(initial.status == .complete && initial.value?.count == 64, "Complete reference input: \(initial.issues)")
        let names = Set(initial.files.map(\.path))
        try expect(expected.allSatisfy(names.contains) && names.contains(projectPath) && names.contains("Source/Private.h") && names.contains("Source/Bridge.h") && names.contains("Vendor/SDK.framework/SDK"), "All declared input categories and local quoted headers are selected")
        try expect(initial.files.filter { $0.path == "Source/Main.m" }.count == 1 && !names.contains("Source/Unused.swift") && !names.contains("README.md") && !names.contains("Logs/build.log") && !names.contains("Backup.zip") && !names.contains("Unrelated.xcodeproj/project.pbxproj") && !names.contains("Vendor/SDK.framework/.DS_Store"), "Shared references deduplicate; navigation-only and unrelated inputs do not contribute")
        try text("README.md", "edited docs"); try text("Docs/new.md", "new docs"); try text("random-report.json", "{}"); try text("health-scan-report.json", "{}"); try text("Source/Unused.swift", "unreferenced changed")
        try expect(try capture().value == initial.value, "Unrelated edits/additions and arbitrary report names do not change identity")
        try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1)], ofItemAtPath: root.appendingPathComponent("Source/Main.m").path)
        try expect(try capture().value == initial.value, "Timestamps do not contribute")
        let received = temporary.appendingPathComponent("Received")
        try fm.copyItem(at: root, to: received)
        try expect(try capture(ScanRequest(root: received.appendingPathComponent("App.xcodeproj"))).value == initial.value, "Same references and bytes under another root give the same fingerprint")
        try expect(try capture(ScanRequest(root: request.containerURL!, configuration: "Debug")).value == initial.value, "All configurations are included independently of the selected build configuration")
        for file in ["Tests/Test.swift", "Source/Private.h", "Settings/Debug.plist", "Bundled/Help.md", "Inputs/data.json", "Assets.xcassets/Icon.imageset/icon.png", "Vendor/SDK.framework/SDK"] {
            let original = try Data(contentsOf: root.appendingPathComponent(file))
            try text(file, "changed")
            try expect(try capture().value != initial.value, "Referenced bytes affect identity: " + file)
            try write(file, original)
        }
        try text("Assets.xcassets/new.json", "new")
        try expect(try capture().value != initial.value, "New contents of referenced folders contribute")
        try fm.removeItem(at: root.appendingPathComponent("Assets.xcassets/new.json"))
        // An input named build is still a declared source, not an automatic exclusion.
        let sourceReference = objects["MAIN"]
        try text("build/Main.m", "#include \"Private.h\"\n")
        try text("build/Private.h", "#define BUILD_INPUT 1\n")
        objects["MAIN"]?["path"] = "build/Main.m"; try saveProject()
        let buildNamed = try capture()
        try expect(buildNamed.status == .complete && buildNamed.files.contains { $0.path == "build/Main.m" }
            && buildNamed.files.contains { $0.path == "build/Private.h" }, "Explicit source inputs are not excluded by a generic directory name")
        objects["MAIN"] = sourceReference; try saveProject()
        // Base values, xcconfig includes and target overrides resolve local path variables.
        let targetConfig = objects["TR"]
        try text("Settings/Common.xcconfig", "INPUT_DIR = Settings\nINFOPLIST_FILE = $(SRCROOT)/Settings/Inherited.plist\n")
        try text("Settings/Sub/Target.plist")
        objects["TR"]?["buildSettings"] = ["INPUT_DIR": "$(inherited)/Sub", "INFOPLIST_FILE": "$(INPUT_DIR)/Target.plist"]
        try saveProject()
        let inherited = try capture()
        try expect(inherited.status == .complete && inherited.files.contains { $0.path == "Settings/Sub/Target.plist" }, "Inherited configuration variables resolve without consulting the host environment")
        objects["TR"] = targetConfig; try saveProject()
        try text("Settings/Common.xcconfig", "INFOPLIST_FILE = $(SRCROOT)/Settings/Inherited.plist\n")
        try fm.removeItem(at: root.appendingPathComponent("Tests/Test.swift"))
        let missing = try capture()
        try expect(missing.status == .incomplete && missing.value == nil && missing.issues.contains { $0.path == "Tests/Test.swift" && $0.reason == .missingReference }, "A referenced missing input invalidates the fingerprint")
        try text("Tests/Test.swift")
        for mode in ["unknown", "external", "sync", "package", "missing-list", "conditional-header", "ambiguous"] {
            let saved = objects
            switch mode {
            case "unknown": objects["MAIN"]?["path"] = "$(UNKNOWN)/Main.m"
            case "external": objects["MAIN"]?["path"] = "../../External/Main.m"
            case "sync": objects["APP"]?["fileSystemSynchronizedGroups"] = ["SYNC"]
            case "package": objects["P"]?["packageReferences"] = ["PACKAGE"]; objects["PACKAGE"] = ["isa": "XCLocalSwiftPackageReference", "relativePath": "Library"]
            case "missing-list": objects["SCRIPT"]?["inputFileListPaths"] = ["Missing.xcfilelist"]
            case "conditional-header": objects["TD"]?["buildSettings"] = ["HEADER_SEARCH_PATHS[sdk=iphonesimulator*]": "Headers"]
            default: objects["OTHER"] = ["isa": "PBXGroup", "path": "Other", "children": ["MAIN"]]
            }
            try saveProject()
            let failed = try capture()
            try expect(failed.status == .incomplete && failed.value == nil && !failed.issues.isEmpty, "Unresolved scope cannot silently fall back to a full directory: " + mode)
            objects = saved; try saveProject()
        }
        let sourceLink = root.appendingPathComponent("Inputs/data.json")
        try fm.removeItem(at: sourceLink)
        try text("PrivateData/actual.json", "linked data")
        try fm.createSymbolicLink(atPath: sourceLink.path, withDestinationPath: "../PrivateData/actual.json")
        let linked = try capture()
        try expect(linked.status == .complete && linked.files.contains { $0.path == "Inputs/data.json" && $0.kind == .symbolicLink } && linked.files.contains { $0.path == "PrivateData/actual.json" }, "Internal aliases and their actual inputs both contribute")
        try fm.removeItem(at: sourceLink)
        try fm.createSymbolicLink(atPath: sourceLink.path, withDestinationPath: "../../Outside/data.json")
        try expect(try capture().status == .incomplete, "External aliases do not read outside the delivery root")
        try fm.removeItem(at: sourceLink); try text("Inputs/data.json")
        if geteuid() != 0 {
            let file = root.appendingPathComponent("Inputs/data.json")
            try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
            defer { try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path) }
            try expect(try capture().status == .incomplete, "Unreadable referenced input is not silently omitted")
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        }
        let cancellation = ScanOperation(); cancellation.cancel()
        do { _ = try DeliveryFingerprint.capture(request, operation: cancellation); throw Failure.assertion("Cancellation must unwind") }
        catch is CancellationError { }
        try text("Selected.xcworkspace/contents.xcworkspacedata", "<Workspace><Group location=\"group:Related\"><FileRef location=\"group:Child.xcodeproj\"/></Group></Workspace>")
        let workspace = try capture(ScanRequest(root: root.appendingPathComponent("Selected.xcworkspace")))
        try expect(workspace.status == .complete && workspace.files.contains { $0.path == "Related/Child.m" } && !workspace.files.contains { $0.path == projectPath }, "Selected workspace only follows its declared projects")
        let report = try Scanner.scan(request)
        try expect(report.deliveryFingerprint?.status == .complete, "Report receives the single initial fingerprint")
        let data = try report.jsonData(), json = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        let fingerprint = json["delivery_fingerprint"] as! [String: Any]
        try expect(json["schema_version"] as? Int == 28 && fingerprint["rule_version"] as? String == "delivery-v4" && fingerprint["scope"] as? String == "target_references" && fingerprint["files"] != nil, "JSON explicitly identifies the changed scope and protocol")
        let decoder = JSONDecoder(); decoder.keyDecodingStrategy = .convertFromSnakeCase
        try expect(try decoder.decode(DeliveryFingerprint.self, from: JSONSerialization.data(withJSONObject: fingerprint)) == report.deliveryFingerprint, "Fingerprint wire round trip")
        var invalid = report; invalid.deliveryFingerprint = missing
        let invalidJSON = try JSONSerialization.jsonObject(with: invalid.jsonData()) as! [String: Any]
        try expect((invalidJSON["delivery_fingerprint"] as! [String: Any])["value"] is NSNull, "Incomplete fingerprints export null")
        let beforeStatic = try capture()
        let main = root.appendingPathComponent("Source/Main.m")
        let control = ScanOperation { update in
            if update.stage == L10n.text("scanner.progress.report") { try? Data("static changed".utf8).write(to: main) }
        }
        let staticReport = try Scanner.scan(request, operation: control)
        try expect(staticReport.deliveryFingerprint == beforeStatic, "Static-stage input changes do not trigger a second fingerprint")
        let beforeBuild = try capture()
        var workflow = ScanWorkflowServices()
        workflow.build = { input, _ in
            try Data("build changed".utf8).write(to: URL(fileURLWithPath: input.project).appendingPathComponent("Source/Main.m"))
            return input
        }
        let built = try await workflow.scan(request, operation: ScanOperation())
        try expect(built.deliveryFingerprint == beforeBuild, "Build completion preserves the initial fingerprint without recalculating")
        try protocolVector()
        print("PASS delivery fingerprint: target/config union / project and workspace closure / referenced folders and binaries / headers and scripts / unrelated edits ignored / unresolved scope / symlinks / failures / single initial capture / JSON and v4 protocol")
    }
    private static func protocolVector() throws {
        let entries = [DeliveryFingerprint.Entry(path: "A.swift", kind: .file, byteCount: 3, sha256: DeliveryFingerprint.digest(Data("abc".utf8))), DeliveryFingerprint.Entry(path: "资源/empty.bin", kind: .file, byteCount: 0, sha256: DeliveryFingerprint.digest(Data()))]
        guard DeliveryFingerprint.manifestDigest(entries) == "45abd3aa4ef93e2fb169bacdcd27d8d42d02a800700f761ce8eeeaa31b19b770" else { throw Failure.assertion("delivery-v4 protocol vector") }
    }
}
