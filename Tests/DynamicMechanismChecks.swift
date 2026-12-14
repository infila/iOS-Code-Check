import Foundation

enum DynamicMechanismChecks {
    enum Failure: Error { case assertion(String) }

    static func run() throws {
        func expect(_ value: @autoclosure () throws -> Bool, _ message: String) throws {
            if try !value() { throw Failure.assertion(message) }
        }
        func scan(_ source: String, _ file: String = "Hooks.m") throws -> [DynamicMechanismRecord] {
            try DynamicMechanismScanner.sourceRecords(source, file: file)
        }
        let source = """
        // neighbouring-source-must-not-export
        void install(void) {
            method_exchangeImplementations(first, second); method_exchangeImplementations(third, fourth);
            IMP old = method_setImplementation(method, replacement);
            class_addMethod(cls, selector, implementation, types);
            class_replaceMethod(cls, selector, implementation, types);
            object_setClass(object, subclass);
            Class cls = objc_allocateClassPair(base, "Generated", 0);
            objc_registerClassPair(cls);
            objc_disposeClassPair(cls);
        }
        @interface Proxy : NSProxy
        - (void)forwardInvocation:(NSInvocation *)invocation;
        @end
        @implementation Proxy
        - (id)forwardingTargetForSelector:(SEL)selector { return target; }
        - (NSMethodSignature *)methodSignatureForSelector:(SEL)selector { return signature; }
        - (void)forwardInvocation:(NSInvocation *)invocation { [invocation invokeWithTarget:target]; }
        + (BOOL)resolveInstanceMethod:(SEL)selector { return NO; }
        + (BOOL)resolveClassMethod:(SEL)selector { return NO; }
        - (void)forwardInvocation:(id)x extra:(id)y { }
        - (BOOL)resolveClassMethod:(SEL)selector { return NO; }
        @end
        """
        let records = try scan(source)
        try expect(records.count == 14 && records.filter { $0.category == .methodExchange }.count == 2
            && records.filter { $0.category == .messageForwarding }.count == 3,
            "All eight direct APIs and five hook implementations are recognized; declarations and different selectors are excluded: \(records.map(\.symbol))")
        try expect(records.filter { $0.line == 3 }.count == 2 && records[0].column != records[1].column,
            "Same-line calls remain distinct")
        try expect(records.filter { $0.kind == "method_implementation" }.count == 5,
            "Only implementation bodies count, not protocol or interface declarations")
        let multiline = try scan("// 🚀\r\nvoid f() { /* 中文 */ method_exchangeImplementations\r\n(first, second); }\r\n")
        try expect(multiline.count == 1 && multiline[0].line == 2
            && multiline[0].column == "void f() { /* 中文 */ ".utf16.count + 1
            && multiline[0].sourceLine == "void f() { /* 中文 */ method_exchangeImplementations",
            "UTF-16 columns, CRLF, Unicode and the single physical start line stay exact")
        try expect(try scan(#"""
        // method_exchangeImplementations(a, b);
        /* nested /* class_addMethod(a,b,c,d); */ object_setClass(a,b); */
        char *text = "objc_registerClassPair(cls)";
        char c = 'x';
        auto raw = R"TAG(method_setImplementation(a,b))TAG";
        extern IMP method_setImplementation(Method m, IMP imp);
        void method_exchangeImplementations(Method a, Method b);
        @protocol Forwarder
        - (void)forwardInvocation:(NSInvocation *)invocation;
        @end
        @implementation Other
        - (void)example { [obj forwardingTargetForSelector:selector]; obj.class_addMethod(a,b,c,d); }
        @end
        void f() { custom::class_addMethod(a,b,c,d); object->class_addMethod(a,b,c,d); }
        """#).isEmpty, "Comments, strings, C++ raw strings, prototypes, messages and unrelated member calls do not count")
        let conditional = try scan("""
        #define INSTALL() \\
            method_exchangeImplementations(a, b)
        #if FEATURE
        void enabled() { object_setClass(obj, cls); }
        #else
        void fallback() { class_addMethod(a,b,c,d); }
        #endif
        void normal() { method_setImplementation(a,b); }
        """)
        try expect(conditional.count == 3 && conditional.map(\.conditional) == [true, true, false],
            "Macro bodies are excluded and both conditional branches are marked unevaluated")
        try expect(try scan("#define class_addMethod(a,b,c,d) custom(a,b,c,d)\nvoid f() { class_addMethod(a,b,c,d); }").isEmpty,
            "Same-name macro calls do not claim runtime identity")
        try expect(try scan("void class_addMethod(int a, int b, int c, int d) {}\nvoid f() { class_addMethod(1,2,3,4); }").isEmpty,
            "Same-file function definitions suppress unqualified calls")
        try expect(try scan("void f() { IMP (*method_setImplementation)(Method, IMP) = callback; method_setImplementation(a,b); }").isEmpty,
            "Recognizable function-pointer bindings are not treated as runtime calls")
        let swift = try scan(#"""
        import ObjectiveC
        func install() {
            method_exchangeImplementations(a, b)
            method_setImplementation(a, b)
            ObjectiveC.class_addMethod(a, b, c, d)
            other.class_replaceMethod(a, b, c, d)
        }
        class Proxy: NSObject {
            override func forwardingTarget(for selector: Selector!) -> Any? { target }
            override class func resolveInstanceMethod(_ selector: Selector!) -> Bool { false }
            override class func resolveClassMethod(_ selector: ObjectiveC.Selector!) -> Bool { false }
            func forwardingTarget(for selector: Selector!) -> Any? { target }
            override func forwardingTarget(for value: Int) -> Any? { nil }
            func ordinary() { func forwardingTarget(for selector: Selector!) -> Any? { nil } }
        }
        protocol Fake { func forwardingTarget(for selector: Selector!) -> Any? }
        let text = #"method_exchangeImplementations(a,b)"#
        """#, "Hooks.swift")
        try expect(swift.count == 6 && swift.filter { $0.kind == "method_implementation" }.count == 3,
            "Swift direct/qualified calls and explicit Selector overrides count, unrelated members and ordinary methods do not: \(swift.map(\.symbol))")
        try expect(try scan("func class_addMethod(_ a: Int) {}\nclass_addMethod(1)\nlet object_setClass = closure\nobject_setClass(1,2)", "Custom.swift").isEmpty,
            "Swift same-file functions and bindings are conservatively excluded")
        try expect(try scan("void f() { ::class_addMethod(a,b,c,d); }").count == 1,
            "Explicit C++ global qualification is supported")
        try expect(try scan("void class_addMethod(int a, int b, int c, int d) {}\nvoid f() { ::class_addMethod(1,2,3,4); }").isEmpty,
            "Global qualification cannot bypass an identified same-file custom definition")
        try expect(try scan("void f(Callback class_addMethod) { class_addMethod(a,b,c,d); }").isEmpty,
            "Identifiable C parameter bindings suppress same-name calls")
        try expect(try scan("let value = 1\nclass_addMethod(a,b,c,d)", "Statements.swift").count == 1,
            "A Swift call beginning a new statement is recognized after a scalar expression")
        try expect(try scan("""
        void f() { objc_setAssociatedObject(a,b,c,d); class_copyPropertyList(a,b); NSClassFromString(name); }
        @implementation Object
        - (void)example { [self valueForKey:key]; [self addObserver:o forKeyPath:key options:0 context:NULL]; }
        @end
        """).isEmpty, "KVC/KVO, associated objects, reflection and existing lookup checks stay outside this addition")

        let root = FileManager.default.temporaryDirectory.appendingPathComponent("healthscan-mechanisms-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        var context = try ProjectContextBuilder.build(ScanRequest(root: root))
        context.files = ["Shared.m", "TestOnly.m", "Unknown.m", "Unreadable.m"]
        context.contents = ["Shared.m": Data(source.utf8), "TestOnly.m": Data(source.utf8),
            "Unknown.m": Data("void f() { object_setClass(obj, cls); }".utf8), "Unreadable.m": Data([0xFF])]
        func addTarget(_ id: String, _ type: String, _ files: [String]) {
            context.summary.targets.append(ScanTarget(id: id, projectFile: "P.xcodeproj/project.pbxproj", name: id,
                productType: type, configurations: [TargetConfiguration(name: "Release", declaredSettings: [:], baseConfigurationReferences: [])]))
            context.summary.membership.targets.append(ProjectTargetMembership(id: id, targetName: id, projectFile: "P.xcodeproj/project.pbxproj",
                productType: type, configuration: "Release", files: files.map { file in
                    ProjectFileMembership(targetID: id, targetName: id, projectFile: "P.xcodeproj/project.pbxproj",
                        phaseID: id, phaseKind: "sources", buildFileID: id + file, referenceID: file, file: file,
                        conditions: id == "AppB" ? ["platform condition"] : [], pathNote: "")
                }, linkedTargetIDs: [], embeddedTargetIDs: [], buildDependencyTargetIDs: [], resourceInventoryComplete: true, conditions: [], issues: []))
        }
        context.summary.inspectsAllTargets = true
        addTarget("AppA", "application", ["Shared.m"])
        addTarget("AppB", "application", ["Shared.m"])
        addTarget("Tests", "bundle.unit-test", ["Shared.m", "TestOnly.m"])
        context.staticPreparation = try StaticScanPreparation(context)
        // Editing the in-memory input after preparation cannot replace snapshot evidence.
        context.contents["Shared.m"] = Data([0xFF]) + Data("changed-source-must-not-export".utf8)
        let report = try Scanner.scan(context)
        let mechanisms = report.dynamicMechanisms!
        try expect(mechanisms.records.count == 15 && mechanisms.records.allSatisfy { $0.file != "TestOnly.m" }
            && mechanisms.excludedTestTargets == ["Tests"] && mechanisms.checkedFiles == 2
            && mechanisms.state == .partial && mechanisms.unreadableFiles == ["Unreadable.m"],
            "Shared sources survive test filtering; exclusive tests are skipped; unreadable source is explicit")
        try expect(mechanisms.records.filter { $0.file == "Shared.m" }.count == 14
            && mechanisms.records.filter { $0.file == "Unknown.m" }.count == 1,
            "Shared source sites count once and unassigned source is retained without ownership lookup")
        let data = try report.jsonData()
        let json = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        let exported = json["dynamic_mechanisms"] as! [String: Any]
        let exportedRecords = exported["records"] as! [[String: Any]]
        let encoded = String(decoding: data, as: UTF8.self)
        try expect(exportedRecords.count == 15 && exportedRecords.allSatisfy {
                $0["source_line"] != nil && $0["column"] != nil && $0["targets"] == nil
            }
            && !encoded.contains("neighbouring-source-must-not-export") && !encoded.contains("changed-source-must-not-export")
            && report.priorityChecks.count == 4, "UI model and JSON share evidence; only matched physical lines export; P0 checks stay four")
        try expect(try JSONDecoder().decode(ScanReport.self, from: JSONEncoder().encode(report)) == report,
            "New report data round-trips")
        let merged = Scanner.mergingBuild(Scanner.buildInput(context), into: report)
        try expect(merged.dynamicMechanisms == report.dynamicMechanisms, "Build replacement preserves the independent report")
        var withoutField = try JSONSerialization.jsonObject(with: JSONEncoder().encode(report)) as! [String: Any]
        withoutField.removeValue(forKey: "dynamicMechanisms")
        try expect(try JSONDecoder().decode(ScanReport.self, from: JSONSerialization.data(withJSONObject: withoutField)).dynamicMechanisms == nil,
            "Historical reports do not invent missing scan results")

        var testsOnly = context
        testsOnly.summary.targets.removeAll { $0.id != "Tests" }
        testsOnly.summary.membership.targets.removeAll { $0.id != "Tests" }
        testsOnly.staticPreparation = nil
        let skipped = try Scanner.scan(testsOnly).dynamicMechanisms!
        try expect(skipped.state == .skipped && skipped.records.isEmpty && skipped.checkedFiles == 0,
            "Test-only projects report skipped, never passed")
        var empty = try ProjectContextBuilder.build(ScanRequest(root: root))
        try expect(try Scanner.scan(empty).dynamicMechanisms?.state == .unavailable,
            "No readable source is unavailable, not a clean scan")
        empty.files = ["Plain.swift"]; empty.contents = ["Plain.swift": Data("let value = 1".utf8)]
        let clean = try Scanner.scan(empty).dynamicMechanisms!
        try expect(clean.state == .scanned && clean.records.isEmpty && clean.summary.contains("未发现已收录"),
            "A bounded no-match result does not claim migration compatibility")
        let cancelled = ScanOperation(); cancelled.cancel()
        do {
            _ = try DynamicMechanismScanner.sourceRecords(source, file: "F.m", operation: cancelled)
            throw Failure.assertion("Cancellation must stop scanning")
        } catch is CancellationError { }
        print("PASS dynamic mechanisms: finite APIs / hook bodies / Swift overrides / declarations and shadows / macro exclusion / conditions / Unicode and physical lines / shared snapshot / target and test filtering / JSON / build preservation / empty and cancellation")
    }
}
