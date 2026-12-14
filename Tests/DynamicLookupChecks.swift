import Foundation

enum DynamicLookupChecks {
    enum Failure: Error { case assertion(String) }
    static func run() throws {
        func expect(_ value: @autoclosure () throws -> Bool, _ message: String) throws {
            if try !value() { throw Failure.assertion(message) }
        }
        let source = ###"""
        // 🚀 NSClassFromString("Comment")
        let docs = #"NSClassFromString("StringContents")"#
        let prefix = "UI"
        let typeName = prefix + "View"
        func suffix(_ name: String) -> String { return name + "Controller" }
        NSClassFromString("UIView")
        NSClassFromString(typeName)
        NSClassFromString(suffix("UIView"))
        NSSelectorFromString("set" + "Title:")
        objc_getClass(#"App.CustomView"#)
        sel_registerName("refresh")
        NSClassFromString(serverValue)
        let dynamicName = "UI\(serverValue)"
        NSClassFromString(dynamicName)
        var mutableName = "UIView"
        NSClassFromString(mutableName)
        func argument(typeName: String) { NSClassFromString(typeName) }
        func scoped() { let typeName = "Local.View"; NSClassFromString(typeName) }
        func recursive() -> String { return recursive() }
        NSClassFromString(recursive())
        NSClassFromString("UIView"); NSClassFromString(serverValue)
        NSClassFromString("https://secret.example/path")
        NSClassFromString("../../private/path")
        NSClassFromString("UI\u0056iew")
        let unrelated = """
        NSClassFromString("MultilineContents")
        """
        obj.NSClassFromString("MemberMethod")
        """###
        let evidence = try DynamicLookupScanner.scan(source, file: "Lookup.swift", operation: nil)
        func record(_ line: Int) -> ScanEvidence? { evidence.first { $0.lines == [line] } }
        try expect(evidence.count == 17, "Only actual lookup expressions create records: \(evidence.count)")
        for (line, name) in [(6, "UIView"), (7, "UIView"), (8, "UIViewController"), (9, "setTitle:"),
                             (10, "App.CustomView"), (11, "refresh"), (18, "Local.View"), (24, "UIView")] {
            try expect(record(line)?.dynamicLookup?.name == name, "Resolve supported name at line \(line): \(String(describing: record(line)))")
        }
        for line in [12, 14, 16, 17, 20, 22, 23] {
            try expect(record(line) != nil && record(line)?.dynamicLookup?.name == nil,
                "External inputs, interpolation, mutation, shadowing, cycles and invalid names stay unresolved at \(line)")
        }
        try expect(evidence.filter { $0.lines == [21] }.count == 2
            && Set(evidence.filter { $0.lines == [21] }.compactMap { $0.dynamicLookup?.column }).count == 2,
            "Two calls on the same line retain separate columns")
        let found = DynamicLookupScanner.lookupEvidence(evidence + evidence, found: true)
        let missing = DynamicLookupScanner.lookupEvidence(evidence + evidence, found: false)
        try expect(found.count == 9 && missing.count == 8, "Shared target evidence deduplicates calls without merging same-line calls")
        try expect(record(9)?.dynamicLookup?.nameKind == "method" && record(6)?.dynamicLookup?.nameKind == "object",
            "Object and method names remain distinct")
        let objc = #"""
        NSString * const Prefix = @"UI";
        NSString * const Name = [Prefix stringByAppendingString:@"View"];
        NSClassFromString(Name);
        sel_registerName("setTitle:");
        """#
        let native = try DynamicLookupScanner.scan(objc, file: "Native.mm", operation: nil)
        try expect(native.map { $0.dynamicLookup?.name } == ["UIView", "setTitle:"], "ObjC immutable strings, concatenation and C literals resolve")
        let nativeShadow = #"""
        NSString * const Name = @"UIView";
        void inspect(NSString *Name) { NSClassFromString(Name); }
        void local() { NSString *Name = fromServer; NSClassFromString(Name); }
        """#
        let shadowedNames = try DynamicLookupScanner.scan(nativeShadow, file: "Shadow.mm", operation: nil)
        try expect(shadowedNames.count == 2 && shadowedNames.allSatisfy { $0.dynamicLookup?.name == nil },
            "ObjC parameters and mutable locals do not inherit an unrelated global constant")
        let conditional = #"""
        #if DEBUG
        let target = "DebugView"
        NSClassFromString(target)
        #else
        let target = "ReleaseView"
        NSClassFromString(target)
        #endif
        """#
        let conditionalNames = try DynamicLookupScanner.scan(conditional, file: "Conditional.swift", operation: nil)
        try expect(conditionalNames.count == 2 && conditionalNames.allSatisfy { $0.dynamicLookup?.name == nil },
            "Conditional constants do not guess a build configuration")
        let prototype = #"""
        Class NSClassFromString(NSString *name);
        SEL sel_registerName(const char *name);
        """#
        try expect(try DynamicLookupScanner.scan(prototype, file: "Declarations.h", operation: nil).isEmpty,
            "C/ObjC API declarations are not reported as calls")
        let shadow = #"""
        func NSClassFromString(_ name: String) -> String { return name }
        NSClassFromString("CustomFunction")
        """#
        try expect(try DynamicLookupScanner.scan(shadow, file: "Shadow.swift", operation: nil).isEmpty,
            "A locally declared function with an API name is not a system lookup")
        let overloads = #"""
        func name(_ value: String) -> String { return "First" }
        func name(_ value: Int) -> String { return "Second" }
        NSClassFromString(name("value"))
        """#
        let ambiguous = try DynamicLookupScanner.scan(overloads, file: "Overload.swift", operation: nil)
        try expect(ambiguous.count == 1 && ambiguous.first?.dynamicLookup?.name == nil, "Ambiguous helpers are not guessed")
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        let json = try JSONSerialization.jsonObject(with: encoder.encode(evidence)) as! [[String: Any]]
        try expect((json.first?["dynamic_lookup"] as? [String: Any])?["name"] as? String == "UIView",
            "Structured extraction results survive export")
        let verified = evidence.map { DynamicAPIIdentityRules.verify($0, declarations: []) }
        let exported = String(decoding: try encoder.encode(verified), as: UTF8.self)
        try expect(verified.first?.dynamicLookup?.verification == .publicName
            && verified.first?.dynamicLookup?.sourceLine == nil
            && verified.first { $0.lines == [12] }?.dynamicLookup?.sourceLine == "NSClassFromString(serverValue)"
            && exported.contains("source_line") && exported.contains("serverValue"),
            "Only pending lookups retain the requested physical call line; resolved public names omit source")
        let legacy = Data(#"{"file":"Old.swift","lines":[1],"kind":"review_dynamic_lookup_candidate","detail":"old","symbol":"NSClassFromString"}"#.utf8)
        try expect(try JSONDecoder().decode(ScanEvidence.self, from: legacy).dynamicLookup == nil,
            "Old evidence decodes without extraction metadata")
        print("PASS dynamic lookup: literals / constants / concatenation / helpers / scopes / unknown inputs / same-line and target dedup / ObjC and C / JSON")
    }
}
