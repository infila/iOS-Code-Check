import Foundation

enum DependencyChecks {
    enum Failure: Error { case assertion(String) }
    static func run() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("healthscan-dependencies-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        func write(_ path: String, _ text: String = "") throws {
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        func expect(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
            if try !condition() { throw Failure.assertion(message) }
        }
        try write("Podfile", """
        # pod 'CommentOnly'
        target 'App' do
          pod 'Present/Core'
          pod 'Missing'
          pod 'MetadataOnly'
          pod 'LocalName', :path => 'Vendor/OtherName'
        end
        target 'Extension' do
          pod 'LocalName', :path => 'Vendor/OtherName'
          pod 'Present/Extra'
          pod 'ExtensionOnly'
          pod 'lottie-ios'
        end
        """)
        try write("Podfile.lock", "PODS:\n  - Present/Core (1.0)\n  - Transitive (2.0)\nDEPENDENCIES:\n  - Present/Core\n")
        try write("Own.podspec", "s.dependency 'COnly'\ns.dependency 'SpecMissing'\n# s.dependency 'Ignored'")
        try write("Other.podspec.json", #"{"dependencies":{"JSONMissing":[">= 1"]},"subspecs":[{"dependencies":{"Present/Core":[]}}]}"#)
        try write("Pods/COnly/source.c", "int value = 1;")
        try write("Pods/Present/Some.swift", "struct Some {}")
        try write("Pods/Transitive/libTransitive.a")
        try write("Pods/Target Support Files/MetadataOnly/MetadataOnly.h", "// generated support header")
        try write("Vendor/OtherName/Sources/Library.m", "@implementation Library\n@end")
        try write("Cartfile", "github \"vendor/Prebuilt\" ~> 1.0\ngit \"https://example.com/NotFetched.git\" \"main\"")
        try write("Cartfile.resolved", "github \"vendor/Prebuilt\" \"1.0\"")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Carthage/Build/Prebuilt.xcframework"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Vendor/Lottie.framework"), withIntermediateDirectories: true)
        try write("Package.resolved", #"{"version":2,"pins":[{"identity":"swift-present","location":"https://example.com/swift-present.git","state":{"version":"1.0"}},{"identity":"swift-missing","state":{"revision":"123"}}]}"#)
        try write(".build/checkouts/swift-present/Sources/Core.swift", "struct Core {}")
        try write("Legacy/Package.resolved", #"{"object":{"pins":[{"package":"LegacyPackage","repositoryURL":"https://example.com/legacy-repo.git","state":{"version":"1.0"}}]},"version":1}"#)
        try write("Vendor/legacy-repo/Sources/Code.swift", "struct Code {}")
        try write("Package.swift", """
        import PackageDescription
        let package = Package(name: "Demo", dependencies: [
            .package(url: "https://example.com/swift-present.git", from: "1.0.0"),
            .package(path: "Vendor/LocalPackage")
        ], targets: [.binaryTarget(name: "BinaryMissing", url: "https://example.com/binary.zip", checksum: "abc"),
                    .binaryTarget(name: "BinaryPresent", url: "https://example.com/present.zip", checksum: "def")])
        """)
        try FileManager.default.createDirectory(at: root.appendingPathComponent(".build/artifacts/BinaryPresent/Library.xcframework"), withIntermediateDirectories: true)
        try write("Vendor/LocalPackage/Sources/Code.swift", "struct Code {}")
        try write(".gitmodules", "[submodule \"Shared\"]\n    path = Vendor/Submodule\n    url = https://example.com/shared.git\n")
        try write("Vendor/Submodule/Source.h", "@interface Source\n@end")
        let context = try ProjectContextBuilder.build(ScanRequest(root: root))
        let result = try DependencyScanner.scan(context)
        try expect(Array(result.records.prefix(5).map(\.name)) == ["Present", "Missing", "MetadataOnly", "LocalName", "ExtensionOnly"],
            "Preserve Podfile source order; a missing dependency cannot jump ahead and shared target entries appear only once")
        try expect(result.records.filter { $0.name == "LocalName" }.count == 1
            && result.records.firstIndex { $0.name == "Transitive" }! > result.records.firstIndex { $0.name == "ExtensionOnly" }!,
            "Lock-only dependencies follow authored declarations after cross-target deduplication")
        func row(_ name: String) throws -> DependencyRecord {
            guard let row = result.records.first(where: { $0.name == name }) else { throw Failure.assertion("Missing dependency: " + name) }
            return row
        }
        for name in ["Present", "Transitive", "LocalName", "Prebuilt", "swift-present", "LocalPackage", "Submodule", "COnly", "LegacyPackage", "BinaryPresent", "lottie-ios"] {
            try expect(try row(name).state == .found, "Source/framework/library presence must suffice: " + name)
        }
        for name in ["Missing", "MetadataOnly", "NotFetched", "swift-missing", "BinaryMissing", "SpecMissing", "JSONMissing"] {
            try expect(try row(name).state == .missing, "Declarations and metadata cannot substitute for local code: " + name)
        }
        try expect(result.records.filter { $0.name == "Present" }.count == 1 && !result.records.contains { $0.name == "CommentOnly" },
            "Merge manifest/lock/subspec declarations and ignore comments")
        let report = try Scanner.scan(context)
        let json = try JSONSerialization.jsonObject(with: report.jsonData()) as! [String: Any]
        let exported = json["dependencies"] as! [String: Any]
        let records = exported["records"] as! [[String: Any]]
        try expect(Array(records.prefix(5).compactMap { $0["name"] as? String }) == ["Present", "Missing", "MetadataOnly", "LocalName", "ExtensionOnly"],
            "Export uses the same deduplicated declaration order as the table")
        try expect(records.contains { $0["name"] as? String == "Missing" && $0["state"] as? String == "missing" }, "JSON includes missing rows and status")
        try expect(Set(exported.keys) == ["records", "notes"]
            && records.allSatisfy { Set($0.keys) == ["manager", "name", "state", "reference_url"] },
            "Dependency export includes reference URLs without declaration sources or found locations")
        try expect(records.contains { $0["name"] as? String == "MetadataOnly" && $0["reference_url"] is NSNull },
            "Missing URLs export as null rather than a display placeholder")
        try expect(try JSONDecoder().decode(ScanReport.self, from: JSONEncoder().encode(report)) == report, "Dependency reports round-trip")
        let operation = ScanOperation(); operation.cancel()
        var cancelled = context; cancelled.operation = operation
        do { _ = try DependencyScanner.scan(cancelled); throw Failure.assertion("Expected cancellation") }
        catch is CancellationError { }
        try referenceURLChecks()
        print("PASS dependencies: native managers / declarations and lockfiles / local source and binary presence / metadata exclusions / local checkouts / missing / JSON / cancellation")
    }

    private static func referenceURLChecks() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("healthscan-dependency-urls-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        func write(_ file: String, _ text: String) throws {
            let url = root.appendingPathComponent(file)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        try write("Podfile", """
        pod 'Direct/Core',
            git: 'https://example.com/direct.git'
        pod 'Direct/Other', :git => 'https://example.com/later.git'
        pod 'FromSpec'
        pod 'RubySource'
        pod 'JSONSource'
        pod 'NoURL' # :git => 'https://example.com/comment.git'
        pod 'Dynamic', :git => "https://example.com/#{repository}.git"
        pod 'LocalOnly', :path => 'Vendor/LocalOnly'
        """)
        try write("Podfile.lock", """
        PODS:
          - Direct/Core (1.0)
          - FromSpec (1.0)
          - LockGit (1.0)
          - CheckoutOnly (1.0)
          - LockedWithoutURL (1.0)
        EXTERNAL SOURCES:
          Direct:
            :git: https://example.com/lock-direct.git
          LockGit:
            :git: 'git@example.com:team/lock.git'
        CHECKOUT OPTIONS:
          CheckoutOnly:
            :git: https://example.com/checkout.git
        SPEC REPOS:
          https://cdn.cocoapods.org/:
            - LockedWithoutURL
        """)
        try write("Pods/Local Podspecs/FromSpec.podspec.json", #"{"name":"FromSpec","source":{"http":"https://example.com/sdk.zip"},"dependencies":{"VendoredChild":[]}}"#)
        try write("Own.podspec", """
        s.name = 'RubySource'
        s.homepage = 'https://example.com/not-source'
        s.source = {
          :git => 'https://example.com/ruby.git', :tag => s.version
        }
        """)
        try write("Other.podspec.json", #"{"name":"JSONSource","source":{"git":"https://example.com/json.git"},"dependencies":{"JSONChild":[]}}"#)
        try write("Package.swift", """
        let dependencies = [.package(url: "https://example.com/Manifest.git", from: "1.0.0"),
                            .package(path: "Vendor/LocalPackage")]
        let targets = [.binaryTarget(name: "Binary", url: "https://example.com/binary.zip", checksum: "abc")]
        """)
        try write("Package.resolved", #"{"version":2,"pins":[{"identity":"Manifest","location":"https://example.com/lock-manifest.git"},{"identity":"Pinned","location":"https://example.com/pinned.git"}]}"#)
        try write("Legacy/Package.resolved", #"{"version":1,"object":{"pins":[{"package":"Legacy","repositoryURL":"https://example.com/legacy.git"}]}}"#)
        try write("Latest/Package.resolved", #"{"version":3,"pins":[{"identity":"Latest","location":"ssh://git@example.com/latest.git"}]}"#)
        let project: [String: Any] = ["objects": ["REMOTE": ["isa": "XCRemoteSwiftPackageReference", "repositoryURL": "https://example.com/project.git"]]]
        let projectURL = root.appendingPathComponent("P.xcodeproj/project.pbxproj")
        try FileManager.default.createDirectory(at: projectURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: project, format: .xml, options: 0).write(to: projectURL)
        try write("Cartfile", """
        github "team/Hosted" ~> 1.0
        git "ssh://git@example.com/Carthage.git" "main"
        binary "https://example.com/Distribution.json" ~> 1.0
        """)
        try write(".gitmodules", """
        [submodule "One"]
            url = https://example.com/one.git
            path = Vendor/One
        [submodule "WithoutURL"]
            path = Vendor/WithoutURL
        [submodule "Two"]
            path = Vendor/Two
            url = "git@example.com:team/two.git"
        [submodule "Relative"]
            path = Vendor/Relative
            url = ../relative.git
        """)
        let report = try DependencyScanner.scan(ProjectContextBuilder.build(ScanRequest(root: root)))
        let expected = [
            "Direct": "https://example.com/direct.git", "FromSpec": "https://example.com/sdk.zip",
            "RubySource": "https://example.com/ruby.git", "JSONSource": "https://example.com/json.git",
            "LockGit": "git@example.com:team/lock.git", "CheckoutOnly": "https://example.com/checkout.git",
            "Manifest": "https://example.com/Manifest.git", "Pinned": "https://example.com/pinned.git",
            "Legacy": "https://example.com/legacy.git", "Latest": "ssh://git@example.com/latest.git",
            "project": "https://example.com/project.git", "Binary": "https://example.com/binary.zip",
            "Hosted": "https://github.com/team/Hosted", "Carthage": "ssh://git@example.com/Carthage.git",
            "Distribution": "https://example.com/Distribution.json", "One": "https://example.com/one.git",
            "Two": "git@example.com:team/two.git", "Relative": "../relative.git"
        ]
        for (name, url) in expected {
            guard report.records.first(where: { $0.name == name })?.referenceURL == url else {
                throw Failure.assertion("Wrong dependency reference URL: " + name)
            }
        }
        for name in ["NoURL", "Dynamic", "LocalOnly", "LocalPackage", "LockedWithoutURL", "JSONChild", "WithoutURL"] {
            guard let row = report.records.first(where: { $0.name == name }), row.referenceURL == nil, row.referenceURLText == "-" else {
                throw Failure.assertion("Do not invent a URL from a path, comment, registry or unrelated declaration: " + name)
            }
        }
        guard !report.records.contains(where: { $0.name == "VendoredChild" }),
              report.records.filter({ $0.name == "Direct" }).count == 1 else {
            throw Failure.assertion("URL metadata must not add vendored dependencies or duplicate records")
        }
        print("PASS dependency URLs: four managers / podspec source metadata / lockfiles / submodule isolation / declaration priority / missing placeholders")
    }
}
