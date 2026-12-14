import Foundation
import Darwin

/// Regressions for the three independently reproduced fingerprint failures.
enum DeliveryFingerprintRegressionChecks {
    enum Failure: Error { case assertion(String) }
    private static func expect(_ value: @autoclosure () throws -> Bool, _ message: String) throws {
        if try !value() { throw Failure.assertion(message) }
    }
    private final class Fixture {
        let root: URL
        var request: ScanRequest { ScanRequest(root: root.appendingPathComponent("App.xcodeproj")) }
        var objects: [String: [String: Any]] = [
            "P": ["isa": "PBXProject", "mainGroup": "ROOT", "targets": ["T"], "buildConfigurationList": "PC"],
            "ROOT": ["isa": "PBXGroup", "children": ["F", "BASE"]],
            "F": ["isa": "PBXFileReference", "path": "Source/main.c", "sourceTree": "SOURCE_ROOT"],
            "BASE": ["isa": "PBXFileReference", "path": "Config/$(TARGET_NAME).xcconfig", "sourceTree": "SOURCE_ROOT"],
            "T": ["isa": "PBXNativeTarget", "name": "App", "buildPhases": ["S"], "buildConfigurationList": "TC"],
            "S": ["isa": "PBXSourcesBuildPhase", "files": ["B"]], "B": ["isa": "PBXBuildFile", "fileRef": "F"],
            "PC": ["isa": "XCConfigurationList", "buildConfigurations": ["PR", "PD"]],
            "PR": ["isa": "XCBuildConfiguration", "name": "Release", "buildSettings": [:]],
            "PD": ["isa": "XCBuildConfiguration", "name": "Debug", "buildSettings": [:]],
            "TC": ["isa": "XCConfigurationList", "buildConfigurations": ["TR", "TD"]],
            "TR": ["isa": "XCBuildConfiguration", "name": "Release", "buildSettings": [:]],
            "TD": ["isa": "XCBuildConfiguration", "name": "Debug", "buildSettings": [:]]
        ]
        init() throws {
            root = FileManager.default.temporaryDirectory.appendingPathComponent("fingerprint-regression-" + UUID().uuidString)
            try text("Source/main.c", "int value;\n")
            try save()
        }
        deinit { try? FileManager.default.removeItem(at: root) }
        func text(_ path: String, _ value: String) throws {
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(value.utf8).write(to: url)
        }
        func save() throws {
            let url = root.appendingPathComponent("App.xcodeproj/project.pbxproj")
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try PropertyListSerialization.data(fromPropertyList: ["rootObject": "P", "objects": objects], format: .xml, options: 0).write(to: url)
        }
        func targetSettings(_ settings: [String: Any]) throws {
            objects["TR"]?["buildSettings"] = settings; objects["TD"]?["buildSettings"] = settings
            try save()
        }
        func capture() throws -> DeliveryFingerprint { try DeliveryFingerprint.capture(request) }
    }
    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        func increment() { lock.lock(); value += 1; lock.unlock() }
        var count: Int { lock.lock(); defer { lock.unlock() }; return value }
    }

    static func run() async throws {
        try headerSelection()
        try moduleMapReferences()
        try targetConfiguration()
        try additionalInputs()
        try repeatability()
        try await singleInitialCapture()
        print("PASS fingerprint regressions: quote/angle precedence vs Clang / explicit module headers and extern maps / effective target configuration / exactly one initial capture")
    }

    private static func headerSelection() throws {
        let fixture = try Fixture()
        var settings: [String: Any] = ["HEADER_SEARCH_PATHS": ["$(SRCROOT)/Headers"],
            "USER_HEADER_SEARCH_PATHS": ["$(SRCROOT)/User"], "ALWAYS_SEARCH_USER_PATHS": "NO", "USE_HEADERMAP": "NO"]
        try fixture.targetSettings(settings)
        try fixture.text("Source/main.c", "#include <Choice.h>\nint selected = PICK;\n")
        for (path, number) in ["Choice.h": 99, "Source/Choice.h": 10, "User/Choice.h": 20, "Headers/Choice.h": 30] {
            try fixture.text(path, "#define PICK \(number)\n")
        }
        let angle = try fixture.capture()
        let names = Set(angle.files.map(\.path))
        try expect(angle.status == .complete && names.contains("Headers/Choice.h")
            && !names.contains("Choice.h") && !names.contains("Source/Choice.h") && !names.contains("User/Choice.h"),
            "Angle includes must not choose the source directory, implicit project root, or quote-only paths")
        // Independent compiler evidence: -I and -iquote must choose the same header.
        let process = Process(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        process.arguments = ["clang", "-E", "-P", "-iquote", fixture.root.appendingPathComponent("User").path,
            "-I", fixture.root.appendingPathComponent("Headers").path, fixture.root.appendingPathComponent("Source/main.c").path]
        process.currentDirectoryURL = fixture.root; process.standardOutput = output
        try process.run()
        let preprocessed = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        try expect(process.terminationStatus == 0 && preprocessed.contains("selected = 30"), "Clang independently confirms the configured angle header")
        try fixture.text("Choice.h", "#define PICK 100\n")
        try fixture.text("Source/Choice.h", "#define PICK 11\n")
        try fixture.text("User/Choice.h", "#define PICK 21\n")
        try expect(try fixture.capture().value == angle.value, "Changing shadow files must not affect an angle include fingerprint")
        try fixture.text("Headers/Choice.h", "#define PICK 31\n")
        try expect(try fixture.capture().value != angle.value, "Changing the actual compiler-selected header must affect the fingerprint")
        try fixture.text("Source/main.c", "#include \"Choice.h\"\n")
        let local = try fixture.capture()
        try expect(local.status == .complete && local.files.contains { $0.path == "Source/Choice.h" }
            && !local.files.contains { $0.path == "User/Choice.h" || $0.path == "Headers/Choice.h" }, "Quoted includes search the source directory first")
        try FileManager.default.removeItem(at: fixture.root.appendingPathComponent("Source/Choice.h"))
        let user = try fixture.capture()
        try expect(user.status == .complete && user.files.contains { $0.path == "User/Choice.h" }
            && !user.files.contains { $0.path == "Headers/Choice.h" || $0.path == "Choice.h" }, "Quote-only paths precede normal paths without inventing a project-root search")
        settings["ALWAYS_SEARCH_USER_PATHS"] = "YES"; try fixture.targetSettings(settings)
        try fixture.text("Source/main.c", "#include <Choice.h>\n")
        let legacy = try fixture.capture()
        try expect(legacy.status == .complete && legacy.files.contains { $0.path == "User/Choice.h" }, "Explicit legacy user-path behavior is preserved")
        // A quoted transitive .inc is C input even without a header extension.
        try fixture.text("User/Choice.h", "#include \"Nested.inc\"\n")
        try fixture.text("User/Nested.inc", "#define NESTED 1\n")
        try expect(try fixture.capture().files.contains { $0.path == "User/Nested.inc" }, "Transitive textual headers remain included")
    }

    private static func moduleMapReferences() throws {
        let fixture = try Fixture()
        try fixture.targetSettings(["MODULEMAP_FILE": "Module/Custom.map", "MODULEMAP_PRIVATE_FILE": "Module/Private.map"])
        let map = """
        module Local {
            // header "NotAnInput.h"
            header "Public.h"
            private header "Private Header.h"
            textual header "Textual.inc"
            exclude header "Excluded.h"
            module Nested { header "Nested.h" }
            export *
        }
        extern module Extra "Extra.map"
        """
        try fixture.text("Module/Custom.map", map)
        try fixture.text("Module/Extra.map", "module Extra { header \"Extra.h\" }\nextern module Local \"Custom.map\"\n")
        try fixture.text("Module/Private.map", "module LocalPrivate { private header \"PrivateMap.h\" }\n")
        for path in ["Public.h", "Private Header.h", "Textual.inc", "Nested.h", "Extra.h", "PrivateMap.h", "Transitive.h", "Excluded.h"] {
            try fixture.text("Module/" + path, "#define VALUE 1\n")
        }
        try fixture.text("Module/Public.h", "#include \"Transitive.h\"\n")
        let initial = try fixture.capture()
        try expect(initial.status == .complete, "Explicit ordinary module declarations resolve: \(initial.issues)")
        let names = Set(initial.files.map(\.path))
        for path in ["Public.h", "Private Header.h", "Textual.inc", "Nested.h", "Extra.h", "PrivateMap.h", "Transitive.h"] {
            try expect(names.contains("Module/" + path), "Module header must be present: " + path)
            let original = try String(contentsOf: fixture.root.appendingPathComponent("Module/" + path), encoding: .utf8)
            try fixture.text("Module/" + path, "#define VALUE 2\n")
            try expect(try fixture.capture().value != initial.value, "Module header content must affect the fingerprint: " + path)
            try fixture.text("Module/" + path, original)
        }
        try expect(!names.contains("Module/Excluded.h") && !names.contains("Module/NotAnInput.h"), "Excluded declarations and comments do not invent header inputs")
        try fixture.text("Module/Excluded.h", "#define EXCLUDED_CHANGED 1\n")
        try expect(try fixture.capture().value == initial.value, "Excluded module headers do not affect identity")
        try FileManager.default.removeItem(at: fixture.root.appendingPathComponent("Module/Extra.h"))
        let missing = try fixture.capture()
        try expect(missing.status == .incomplete && missing.value == nil
            && missing.issues.contains { $0.path == "Module/Extra.h" && $0.reason == .missingReference }, "A missing extern-module header cannot produce a valid fingerprint")
        try fixture.text("Module/Extra.h", "#define VALUE 1\n")
        for unsupported in ["module Local { umbrella \"Headers\" }", "framework module Local { header \"Public.h\" }", "module Local { header HEADER_MACRO }"] {
            try fixture.text("Module/Custom.map", unsupported)
            let result = try fixture.capture()
            try expect(result.status == .incomplete && result.value == nil && result.issues.contains { $0.reason == .unsupportedReference }, "Unsupported module-map layout must not silently certify a partial list")
        }
    }

    private static func targetConfiguration() throws {
        let fixture = try Fixture()
        fixture.objects["P"]?["targets"] = ["T", "W"]
        fixture.objects["W"] = ["isa": "PBXNativeTarget", "name": "Widget", "buildPhases": ["S"], "buildConfigurationList": "TC"]
        for id in ["PR", "PD"] {
            fixture.objects[id]?["buildSettings"] = ["INFOPLIST_FILE": "$(TARGET_NAME)/$(CONFIGURATION)/Info.plist"]
            fixture.objects[id]?["baseConfigurationReference"] = "BASE"
        }
        for target in ["App", "Widget"] {
            try fixture.text("Config/" + target + ".xcconfig", "#include \"$(TARGET_NAME)-More.xcconfig\"\n")
            try fixture.text("Config/" + target + "-More.xcconfig", "GCC_PREPROCESSOR_DEFINITIONS = FLAG\n")
            for config in ["Release", "Debug"] { try fixture.text(target + "/" + config + "/Info.plist", "fixture") }
        }
        try fixture.save()
        let initial = try fixture.capture()
        try expect(initial.status == .complete, "Project paths are evaluated with each target/configuration: \(initial.issues)")
        let names = Set(initial.files.map(\.path))
        for target in ["App", "Widget"] {
            try expect(names.contains("Config/" + target + ".xcconfig") && names.contains("Config/" + target + "-More.xcconfig"), "Target-dependent base xcconfig and includes resolve in context")
            for config in ["Release", "Debug"] { try expect(names.contains(target + "/" + config + "/Info.plist"), "Every target/configuration effective plist is included") }
        }
        try fixture.text("Widget/Debug/Info.plist", "changed")
        try expect(try fixture.capture().value != initial.value, "Changing another target's Debug plist affects the fingerprint")
        // A target override must not retain or fail on an unused project default.
        for id in ["PR", "PD"] { fixture.objects[id]?["buildSettings"] = ["INFOPLIST_FILE": "MissingProjectDefault.plist"] }
        try fixture.targetSettings(["INFOPLIST_FILE": "$(TARGET_NAME)/$(CONFIGURATION)/Info.plist"])
        let overridden = try fixture.capture()
        try expect(overridden.status == .complete && !overridden.files.contains { $0.path == "MissingProjectDefault.plist" }, "Target overrides remove unused project default file inputs")
        try fixture.targetSettings(["INFOPLIST_FILE": "$(UNKNOWN)/Info.plist"])
        let unresolved = try fixture.capture()
        try expect(unresolved.status == .incomplete && unresolved.value == nil
            && unresolved.issues.contains { $0.reason == .unresolvedReference }, "Real unresolved variables still prevent a valid fingerprint")
    }

    private static func additionalInputs() throws {
        // A custom -isystem directory can contain delivered source, not just SDK headers.
        let system = try Fixture()
        try system.targetSettings(["SYSTEM_HEADER_SEARCH_PATHS": ["$(SRCROOT)/SystemHeaders"], "USE_HEADERMAP": "NO"])
        try system.text("Source/main.c", "#include <LocalSystem.h>\nint selected = PICK;\n")
        try system.text("SystemHeaders/LocalSystem.h", "#define PICK 41\n")
        let before = try system.capture()
        try expect(before.status == .complete && before.files.contains { $0.path == "SystemHeaders/LocalSystem.h" }, "Delivered headers in SYSTEM_HEADER_SEARCH_PATHS must not be silently omitted")
        let compiler = Process(), output = Pipe()
        compiler.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        compiler.arguments = ["clang", "-E", "-P", "-isystem", system.root.appendingPathComponent("SystemHeaders").path, system.root.appendingPathComponent("Source/main.c").path]
        compiler.standardOutput = output; try compiler.run()
        let result = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        compiler.waitUntilExit()
        try expect(compiler.terminationStatus == 0 && result.contains("selected = 41"), "Clang confirms the local system-header input")
        try system.text("SystemHeaders/LocalSystem.h", "#define PICK 42\n")
        try expect(try system.capture().value != before.value, "Local system-header changes affect identity")

        let continued = try Fixture()
        continued.objects["F"]?["path"] = "Source/main.C"; try continued.save()
        try continued.text("Source/main.C", "#include \\\r\n \"Continued.h\"\r\nint value;\r\n")
        try continued.text("Source/Continued.h", "#define VALUE 1\n")
        let continuation = try continued.capture()
        try expect(continuation.status == .complete && continuation.files.contains { $0.path == "Source/Continued.h" }, "Uppercase C-family extensions and CRLF-spliced includes are supported")
        try continued.text("Source/Continued.h", "#define VALUE 2\n")
        try expect(try continued.capture().value != continuation.value, "Spliced-include dependency changes affect identity")
        try continued.text("Config/App.xcconfig", "INFOPLIST_FILE = \\\r\n $(SRCROOT)/Info.plist\r\n")
        try continued.text("Info.plist", "fixture")
        for id in ["PR", "PD"] { continued.objects[id]?["baseConfigurationReference"] = "BASE" }
        try continued.save()
        try expect(try continued.capture().status == .complete, "CRLF-spliced xcconfig assignments are not misreported as missing")

        let overridden = try Fixture()
        for id in ["PR", "PD"] {
            overridden.objects[id]?["buildSettings"] = ["INFOPLIST_FILE[sdk=iphoneos*]": "Missing.plist", "HEADER_SEARCH_PATHS[sdk=iphoneos*]": "MissingHeaders"]
        }
        try overridden.text("Info.plist", "fixture")
        try overridden.text("Source/main.c", "#include <Real.h>\n")
        try overridden.text("Headers/Real.h", "#define REAL 1\n")
        try overridden.targetSettings(["INFOPLIST_FILE": "Info.plist", "HEADER_SEARCH_PATHS": ["$(SRCROOT)/Headers"]])
        let effective = try overridden.capture()
        try expect(effective.status == .complete && !effective.files.contains { $0.path == "Missing.plist" }
            && effective.files.contains { $0.path == "Headers/Real.h" }, "Literal target overrides remove lower-level conditional defaults and their unresolved markers")

        let generated = try Fixture()
        generated.objects["T"]?["buildPhases"] = ["S", "SCRIPT"]
        generated.objects["SCRIPT"] = ["isa": "PBXShellScriptBuildPhase", "inputPaths": ["$(BUILD_DIR)/Input.json"]]
        try generated.text("Delivered/Input.json", "first")
        try generated.targetSettings(["BUILD_DIR": "$(SRCROOT)/Delivered"])
        let declared = try generated.capture()
        try expect(declared.status == .complete && declared.files.contains { $0.path == "Delivered/Input.json" }, "An explicitly configured delivery path is not excluded just because its variable is named BUILD_DIR")
        try generated.text("Delivered/Input.json", "second")
        try expect(try generated.capture().value != declared.value, "Configured build-directory inputs affect identity")
        try generated.targetSettings([:])
        let implicit = try generated.capture()
        try expect(implicit.status == .complete && !implicit.files.contains { $0.path == "Delivered/Input.json" }, "Implicit generated build outputs remain outside the delivery input scope")

        let broken = try Fixture()
        let link = broken.root.appendingPathComponent("Package.resolved")
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "missing-lock.json")
        let missing = try broken.capture()
        try expect(missing.status == .incomplete && missing.value == nil, "A broken conventional lockfile link is not treated as an absent optional input")
        try FileManager.default.removeItem(at: link)
        if geteuid() != 0 {
            try broken.text("App.xcodeproj/xcshareddata/xcschemes/Shared.xcscheme", "<Scheme/>")
            let shared = broken.root.appendingPathComponent("App.xcodeproj/xcshareddata")
            try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: shared.path)
            defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: shared.path) }
            let denied = try broken.capture()
            try expect(denied.status == .incomplete && denied.value == nil, "Inaccessible optional shared metadata is not silently skipped")
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: shared.path)
        }
    }

    private static func repeatability() throws {
        let fixture = try Fixture()
        fixture.objects["ROOT"]?["children"] = ["F", "BASE", "PAYLOAD"]
        fixture.objects["PAYLOAD"] = ["isa": "PBXFileReference", "path": "Payload", "sourceTree": "SOURCE_ROOT"]
        fixture.objects["BPAYLOAD"] = ["isa": "PBXBuildFile", "fileRef": "PAYLOAD"]
        fixture.objects["RESOURCES"] = ["isa": "PBXResourcesBuildPhase", "files": ["BPAYLOAD"]]
        fixture.objects["T"]?["buildPhases"] = ["S", "RESOURCES"]
        for id in ["PR", "PD"] {
            fixture.objects[id]?["buildSettings"] = ["INFOPLIST_FILE[sdk=iphoneos*]": "Missing.plist", "HEADER_SEARCH_PATHS[sdk=iphoneos*]": "MissingHeaders"]
        }
        try fixture.text("Input/Info.plist", "fixture")
        try fixture.targetSettings(["INPUT_DIR": "$(SRCROOT)/Input", "INFOPLIST_FILE": "$(INPUT_DIR)/Info.plist",
            "HEADER_SEARCH_PATHS": ["$(SRCROOT)/Headers"], "ALWAYS_SEARCH_USER_PATHS": "NO"])
        let names = ["z.dat", "a.dat", "資料.dat", "Cafe\u{301}.dat"]
        for name in names { try fixture.text("Payload/" + name, name) }
        let initial = try fixture.capture()
        try expect(initial.status == .complete && initial.value != nil, "Repeatability fixture is complete")
        for _ in 0..<4 { try expect(try fixture.capture() == initial, "Repeated in-process capture has identical value, manifest and status") }
        for name in names { try FileManager.default.removeItem(at: fixture.root.appendingPathComponent("Payload/" + name)) }
        for name in names.reversed() { try fixture.text("Payload/" + name, name) }
        try expect(try fixture.capture() == initial, "Directory creation order, inode and timestamps do not alter the fingerprint")
        for _ in 0..<3 {
            let child = Process(), output = Pipe()
            child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
            child.arguments = ["--fingerprint-value", fixture.request.containerURL!.path]
            child.currentDirectoryURL = fixture.root; child.standardOutput = output
            try child.run()
            let value = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            child.waitUntilExit()
            try expect(child.terminationStatus == 0 && value == initial.value, "Independent processes with different Swift dictionary hash seeds produce the same fingerprint")
        }
        print("PASS fingerprint audit: local system headers / continued includes and uppercase extensions / conditional overrides / explicit generated-directory inputs / optional metadata failures / repeated and cross-process stability")
    }

    private static func singleInitialCapture() async throws {
        let fixture = try Fixture()
        try fixture.targetSettings(["MODULEMAP_FILE": "Module/module.modulemap"])
        try fixture.text("Module/module.modulemap", "module Local { header \"Foo.h\" }")
        try fixture.text("Module/Foo.h", "#define VALUE 1\n")
        let initial = try fixture.capture(), count = Counter()
        let source = fixture.root.appendingPathComponent("Source/main.c")
        let header = fixture.root.appendingPathComponent("Module/Foo.h")
        let operation = ScanOperation { update in
            if update.stage == L10n.text("fingerprint.progress.capture") { count.increment() }
            if update.stage == L10n.text("scanner.progress.report") { try? Data("int changed;\n".utf8).write(to: source) }
        }
        var services = ScanWorkflowServices()
        services.build = { input, _ in try Data("#define VALUE 2\n".utf8).write(to: header); return input }
        let report = try await services.scan(fixture.request, operation: operation)
        try expect(count.count == 1 && report.deliveryFingerprint == initial, "Static/build mutations preserve the one initial fingerprint and do not start a second capture")
        try expect(try fixture.capture().value != initial.value, "The mutation fixture really changed captured input bytes")
    }
}
