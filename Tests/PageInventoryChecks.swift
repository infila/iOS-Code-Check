import Foundation

enum PageInventoryChecks {
    enum Failure: Error { case assertion(String) }

    static func run() throws {
        func expect(_ value: @autoclosure () throws -> Bool, _ message: String) throws {
            if try !value() { throw Failure.assertion(message) }
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("healthscan-pages-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let empty = try ProjectContextBuilder.build(ScanRequest(root: root))
        func context(_ sources: [String: String]) -> ScanContext {
            var result = empty
            result.files = sources.keys.sorted()
            result.contents = sources.mapValues { Data($0.utf8) }
            return result
        }
        func inventory(_ sources: [String: String]) throws -> PageInventoryReport {
            let input = context(sources)
            return try PageInventoryScanner.scan(input, testFilter: TestTargetFilter(input))
        }
        let plain = try inventory(["Pages.swift": """
        import UIKit
        class BasePage: UIViewController {}
        class LoginPage: BasePage { override func loadView() { view = LoginView() } }
        class LoginView: UIView {}
        class DetailPage: UIViewController {}
        class ChildPage: UIViewController {}
        class Navigation: UINavigationController {}
        func launch() {
            let login = LoginPage()
            nav.pushViewController(login, animated: true)
            other.present(LoginPage(), animated: true)
            window.rootViewController = DetailPage()
            parent.addChild(ChildPage())
        }
        """])
        try expect(plain.pageCount == 2 && plain.embeddedCount == 1 && plain.containerCount == 1
            && plain.candidateCount == 1 && !plain.records.contains { $0.name == "LoginView" },
            "Code-only pages resolve inheritance/bindings, deduplicate entrances and exclude ordinary UIView: \(plain.records)")

        let objc = try inventory(["Login.h": "@interface Login : UIViewController\n@end",
            "Login.m": """
            @implementation Login
            - (void)open { [nav pushViewController:[[Login alloc] init] animated:YES]; }
            @end
            """])
        try expect(objc.pageCount == 1 && objc.records.count == 1 && objc.records[0].locations.count == 2,
            "ObjC header/implementation pair forms one page")
        let objcRoot = try inventory(["Root.m": #"""
        @interface Home : UIViewController
        @end
        void launch() {
            UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:[[Home alloc] init]];
            window.rootViewController = nav;
        }
        auto raw = R"TAG(" class Fake: UIViewController {} nav.present(Fake(), animated: true) ")TAG";
        """#])
        try expect(objcRoot.pageCount == 1 && objcRoot.containerCount == 1 && objcRoot.records.count == 2,
            "ObjC navigation initializers expose their content; C++ raw strings cannot inject pages")

        let storyboard = """
        <?xml version="1.0" encoding="UTF-8"?>
        <document><scenes>
          <scene><objects><navigationController id="nav"/></objects></scene>
          <scene><objects><viewController id="a" customClass="DetailPage"><view/></viewController></objects></scene>
          <scene><objects><viewController id="b" customClass="DetailPage"><view/></viewController></objects></scene>
          <scene><objects><viewController id="parent"><connections><segue destination="child" kind="embed"/></connections></viewController></objects></scene>
          <scene><objects><viewController id="child" customClass="ChildPage"/></objects></scene>
        </scenes></document>
        """
        let resource = try inventory(["Main.storyboard": storyboard,
            "Pages.swift": "class DetailPage: UIViewController {}\nclass ChildPage: UIViewController {}"])
        try expect(resource.pageCount == 3 && resource.containerCount == 1 && resource.embeddedCount == 1
            && resource.candidateCount == 0 && resource.records.filter { $0.name == "DetailPage" }.count == 2,
            "Distinct scenes sharing one class stay distinct without a third source page; embed/container roles remain separate")
        let sharedIDs = resource.records.filter { $0.name == "DetailPage" }.compactMap(\.sharedSourceID)
        try expect(sharedIDs.count == 2 && Set(sharedIDs).count == 1, "Resource layouts keep a shared source link")

        let xib = try inventory(["Login.xib": """
        <document><objects><customObject id="owner" placeholderIdentifier="IBFilesOwner" customClass="Login"/><view id="view"/></objects></document>
        """, "Cell.xib": "<document><objects><tableViewCell id=\"cell\"/></objects></document>",
            "Login.swift": "class Login: UIViewController {}"])
        try expect(xib.pageCount == 1 && xib.records.count == 1 && xib.records[0].layout == "xib",
            "Bound XIB and controller merge; an ordinary cell XIB adds no page")
        let nibInit = try inventory(["Form.xib": "<document><objects><view id=\"root\"/></objects></document>",
            "Form.swift": "class Form: UIViewController {}\nfunc open() { nav.present(Form(nibName: \"Form\", bundle: nil), animated: true) }"])
        try expect(nibInit.pageCount == 1 && nibInit.records.count == 1 && nibInit.records[0].layout == "xib",
            "An explicit nib initializer binds a view-only XIB without an extra source page")
        let arrays = try inventory(["Tabs.swift": """
        class A: UIViewController {}
        class B: UIViewController {}
        func setup() { tabs.viewControllers = [A(), B()] }
        """])
        try expect(arrays.pageCount == 2, "Explicit controller arrays provide page entries")
        let genericController = try inventory(["Generic.swift": """
        func setup() {
            let page = UIViewController()
            page.view = LoginView()
            window.rootViewController = page
            nav.present(page, animated: true)
            nav.present(UIAlertController(), animated: true)
        }
        class LoginView: UIView {}
        """])
        try expect(genericController.pageCount == 1 && genericController.records.count == 1,
            "A generic controller can implement a hand-written page; repeated use merges and system alerts are excluded")

        let swiftUI = try inventory(["Pages.swift": """
        import SwiftUI
        struct Product: App { var body: some Scene { WindowGroup { Home() } } }
        struct Home: View {
            var body: some View {
                VStack {
                    Row()
                    NavigationLink(destination: Details()) { Text("Open") }
                    NavigationLink { Details() } label: { Text("Again") }
                }.sheet(isPresented: $show) { Editor() }
            }
        }
        struct Details: View { var body: some View { Text("Detail") } }
        struct Editor: View { var body: some View { Text("Edit") } }
        struct Row: View { var body: some View { Text("Row") } }
        func bridge() { window.rootViewController = UIHostingController(rootView: Home()) }
        """])
        try expect(swiftUI.pageCount == 3 && Set(swiftUI.records.map(\.name)) == ["Home", "Details", "Editor"],
            "SwiftUI boundaries count pages, not ordinary View declarations/labels; HostingController adds no duplicate: \(swiftUI.records)")
        let tabs = try inventory(["Tabs.swift": """
        import SwiftUI
        struct Product: App { var body: some Scene { WindowGroup { TabView {
            Home().tabItem { Text("Home") }
            NavigationStack { Settings() }.tabItem { Text("Settings") }
        } } } }
        struct Home: View { var body: some View { Text("Home") } }
        struct Settings: View { var body: some View { Text("Settings") } }
        """])
        try expect(tabs.pageCount == 2, "Tab roots count separately without wrapper/label pages: \(tabs.records)")

        let routing = try inventory(["Router.swift": """
        import UIKit
        class A: UIView {}
        class B: UIView {}
        class Card: UIView {}
        func route(_ route: Route) {
            var content: UIView
            switch route {
            case .a: content = A()
            case .b: content = B()
            }
            container.addSubview(content)
        }
        """])
        try expect(routing.pageCount == 0 && routing.candidateCount == 2 && routing.unresolvedEntries.count == 1,
            "A bounded UIView router produces candidates, not a fabricated exact page count")

        let uncertain = try inventory(["Pages.swift": #"""
        class Screen: UIViewController {}
        let string = "window.rootViewController = Screen()"
        // nav.pushViewController(Screen(), animated: true)
        let raw = #"nav.present(Screen(), animated: true)"#
        func a() { let page = Screen() }
        func b() { nav.present(page, animated: true) }
        func c() { nav.present(factory.make(), animated: true) }
        """#])
        try expect(uncertain.pageCount == 0 && uncertain.candidateCount == 1 && uncertain.unresolvedEntries.count == 2,
            "Comments/strings and out-of-scope bindings cannot invent pages; factories retain unresolved entries")
        let conditional = try inventory(["Page.swift": """
        #if FEATURE
        class Screen: UIViewController {}
        func open() { nav.present(Screen(), animated: true) }
        #endif
        """])
        try expect(conditional.pageCount == 1 && conditional.records[0].conditional,
            "Unevaluated conditional pages are flagged")
        let collision = try inventory(["A.swift": "class Detail: UIViewController {}",
            "B.swift": "class Detail: UIViewController {}", "Router.swift": "func open() { window.rootViewController = Detail() }"])
        try expect(collision.pageCount == 0 && collision.candidateCount == 2 && collision.unresolvedEntries.count == 1,
            "Ambiguous names from different files are never forcibly merged")
        let dependency = try inventory(["Pods/SDK/Page.swift": "class VendorPage: UIViewController {}\nfunc open() { window.rootViewController = VendorPage() }"])
        try expect(dependency.pageCount == 0 && dependency.dependencyPageCount == 1,
            "Known dependency page implementations do not inflate the project count")
        let broken = try inventory(["Bad.xib": "<document><view>", "Empty.swift": ""])
        try expect(broken.state == .partial && broken.pageCount == 0 && broken.issues.count == 1,
            "Bad XML preserves concrete partial status")
        var unavailable = context([:])
        unavailable.files = ["Unreadable.swift"]
        let missing = try PageInventoryScanner.scan(unavailable, testFilter: TestTargetFilter(unavailable))
        try expect(missing.state == .unavailable && missing.pageCount == nil, "Unavailable is not zero")

        var filtered = context(["Shared.swift": "class Shared: UIViewController {}\nfunc open() { window.rootViewController = Shared() }",
            "OnlyTest.swift": "class OnlyTest: UIViewController {}\nfunc open() { window.rootViewController = OnlyTest() }"])
        func addTarget(_ name: String, _ files: [String], test: Bool) {
            filtered.summary.targets.append(ScanTarget(id: name, projectFile: "P.xcodeproj/project.pbxproj", name: name,
                productType: test ? "bundle.unit-test" : "application", configurations: []))
            filtered.summary.membership.targets.append(ProjectTargetMembership(id: name, targetName: name, projectFile: "P.xcodeproj/project.pbxproj",
                productType: test ? "bundle.unit-test" : "application", configuration: "Release", files: files.map {
                    ProjectFileMembership(targetID: name, targetName: name, projectFile: "P.xcodeproj/project.pbxproj", phaseID: "Sources",
                        phaseKind: "sources", buildFileID: $0, referenceID: $0, file: $0, conditions: [], pathNote: "")
                }, linkedTargetIDs: [], embeddedTargetIDs: [], buildDependencyTargetIDs: [], resourceInventoryComplete: true, conditions: [], issues: []))
        }
        filtered.summary.inspectsAllTargets = true
        addTarget("App", ["Shared.swift"], test: false)
        addTarget("Tests", ["Shared.swift", "OnlyTest.swift"], test: true)
        var testsOnly = filtered
        testsOnly.summary.targets.removeAll { $0.id != "Tests" }
        testsOnly.summary.membership.targets.removeAll { $0.id != "Tests" }
        let skipped = try PageInventoryScanner.scan(testsOnly, testFilter: TestTargetFilter(testsOnly))
        try expect(skipped.state == .skipped && skipped.pageCount == nil && skipped.records.isEmpty,
            "All-test projects are skipped instead of reporting zero pages")
        var localized = filtered
        localized.files = ["Base.lproj/Main.storyboard", "en.lproj/Main.storyboard"]
        localized.contents = Dictionary(uniqueKeysWithValues: localized.files.map { ($0, Data(storyboard.utf8)) })
        localized.summary.membership.targets[0].files = localized.files.map {
            ProjectFileMembership(targetID: "App", targetName: "App", projectFile: "P.xcodeproj/project.pbxproj", phaseID: "Resources",
                phaseKind: "resources", buildFileID: "LocalizedGroup", referenceID: $0, file: $0, conditions: [], pathNote: "")
        }
        let localizedPages = try PageInventoryScanner.scan(localized, testFilter: TestTargetFilter(localized))
        try expect(localizedPages.pageCount == 3 && localizedPages.records.count == 5
            && localizedPages.records.allSatisfy { $0.locations.count == 2 },
            "Only explicit localized resource groups merge matching scene identities")
        filtered.staticPreparation = try StaticScanPreparation(filtered)
        filtered.contents["Shared.swift"] = Data("changed-snapshot-must-not-export".utf8)
        let report = try Scanner.scan(filtered)
        try expect(report.pageInventory?.pageCount == 1 && report.pageInventory?.records.first?.name == "Shared",
            "Test-only members are excluded and shared snapshot survives later edits")
        let merged = Scanner.mergingBuild(Scanner.buildInput(filtered), into: report)
        try expect(merged.pageInventory == report.pageInventory && report.priorityChecks.count == 4,
            "Build merge preserves independent page inventory and four P0 checks")
        let json = try JSONSerialization.jsonObject(with: report.jsonData()) as! [String: Any]
        let pages = json["page_inventory"] as! [String: Any]
        let records = pages["records"] as! [[String: Any]]
        try expect(pages["page_count"] as? Int == 1 && records.count == 1
            && records[0]["basis"] == nil && records[0]["evidence"] == nil && records[0]["target"] == nil
            && records[0]["source_line"] == nil, "Export retains counts/locations without recognition reasons, target fields or source")
        let encoder = JSONEncoder(), decoder = JSONDecoder()
        try expect(try decoder.decode(PageInventoryReport.self, from: encoder.encode(report.pageInventory!)) == report.pageInventory!,
            "Page inventory round-trips")
        var legacy = try JSONSerialization.jsonObject(with: encoder.encode(report)) as! [String: Any]
        legacy.removeValue(forKey: "pageInventory")
        legacy["schemaVersion"] = 25; legacy["version"] = "0.25.0"
        let old = try decoder.decode(ScanReport.self, from: JSONSerialization.data(withJSONObject: legacy))
        try expect(old.pageInventory == nil, "Older reports do not synthesize an empty page inventory")

        let path = root.appendingPathComponent("Bound.xib")
        try Data("<document><objects><view id=\"root\"/></objects></document>".utf8).write(to: path)
        let read = try ProjectContextBuilder.build(ScanRequest(root: root))
        try expect(read.contents["Bound.xib"] != nil, "XIB joins the shared pre-read snapshot")
        var cancelled = context(["P.swift": "class P: UIViewController {}"])
        let operation = ScanOperation(); operation.cancel(); cancelled.operation = operation
        do {
            _ = try PageInventoryScanner.scan(cancelled, testFilter: TestTargetFilter(empty))
            throw Failure.assertion("Page inventory must honor cancellation")
        } catch is CancellationError { }
        print("PASS page inventory: code/ObjC/resources/SwiftUI/router candidates/deduplication/filtering/snapshot/JSON")
    }
}
