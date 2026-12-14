import Foundation

enum ScanEnvironmentChecks {
    enum Failure: Error { case assertion(String) }

    private final class Probe: @unchecked Sendable {
        private let condition = NSCondition()
        private var failure: BuildCheckError? = .missingXcode
        private var blocked = false
        private var calls = 0
        private var info = ScanEnvironmentInfo(xcodeVersion: "25.0", sdkVersions: ["iphoneos": "25.0"])
        let started = AsyncStream<Void>.makeStream()

        func configure(failure: BuildCheckError?, blocked: Bool = false, info: ScanEnvironmentInfo? = nil) {
            condition.lock()
            self.failure = failure
            self.blocked = blocked
            if let info { self.info = info }
            condition.broadcast()
            condition.unlock()
        }
        var count: Int { condition.lock(); defer { condition.unlock() }; return calls }
        func inspect(_ operation: ScanOperation) throws -> ScanEnvironmentInfo {
            condition.lock()
            calls += 1
            if blocked { started.continuation.yield(()) }
            while blocked {
                if !condition.wait(until: Date().addingTimeInterval(5)) {
                    condition.unlock()
                    throw Failure.assertion("Readiness worker timed out")
                }
            }
            let error = failure
            let info = self.info
            condition.unlock()
            try operation.checkpoint()
            if let error { throw error }
            return info
        }
    }

    @MainActor
    static func run() async throws {
        func expect(_ value: @autoclosure () -> Bool, _ message: String) throws {
            if !value() { throw Failure.assertion(message) }
        }
        let probe = Probe()
        let environment = ScanEnvironment(inspect: { try probe.inspect($0) })
        try expect(!environment.isReady && environment.isChecking, "Disable selection before startup finishes")
        await environment.checkIfNeeded()
        try expect(!environment.isReady && !environment.isChecking && environment.failureReason != nil,
                   "Missing Xcode must disable selection and explain why")
        await environment.checkIfNeeded()
        try expect(probe.count == 1, "A failed check waits for explicit recheck")

        probe.configure(failure: nil, blocked: true)
        var starts = probe.started.stream.makeAsyncIterator()
        let retry = Task { await environment.check() }
        _ = await starts.next()
        try expect(environment.isChecking && !environment.isReady && environment.failureReason == nil && environment.info == nil,
                   "Recheck clears stale reasons and keeps selection disabled")
        await environment.check()
        try expect(probe.count == 2, "Repeated clicks cannot overlap checks; main actor stays responsive")
        probe.configure(failure: nil)
        await retry.value
        try expect(environment.isReady && !environment.isChecking && environment.failureReason == nil,
                   "Successful recheck enables selection and removes setup UI")
        try expect(environment.info?.warnings(on: "2026-11-16").count == 2,
                   "Outdated but usable tools warn without blocking project selection")
        await environment.checkIfNeeded()
        try expect(probe.count == 2, "View updates do not rerun a successful startup check")

        probe.configure(failure: nil, blocked: true)
        let cancelled = Task { await environment.check() }
        _ = await starts.next()
        cancelled.cancel()
        probe.configure(failure: nil)
        await cancelled.value
        try expect(!environment.isReady && environment.state == .unchecked, "Cancelled startup cannot unlock selection")
        await environment.checkIfNeeded()
        try expect(environment.isReady, "A reopened view can retry a cancelled check")
        probe.configure(failure: nil, info: ScanEnvironmentInfo(xcodeVersion: "27.1", sdkVersions: ["iphoneos": "27.0"]))
        await environment.check()
        try expect(environment.isReady && environment.info?.warnings(on: "2026-11-16").isEmpty == true,
            "Rechecking after an upgrade removes stale version warnings")

        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("healthscan-environment-" + UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let developer = root.appendingPathComponent("Xcode.app/Contents/Developer")
        let executable = developer.appendingPathComponent("usr/bin/xcodebuild")
        try fm.createDirectory(at: executable.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: executable)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        try Data().write(to: developer.appendingPathComponent("../Info.plist").standardizedFileURL)
        var runner = XcodeBuildRunner()
        runner.developerDirectories = { [developer] }
        var setupReady = true
        var missing = Set<String>()
        var queries: [[String]] = []
        runner.command = { tool, args, _, env, log, operation, _ in
            try operation.checkpoint()
            try expect(log == nil, "Preflight must never build or save a build log")
            if tool.lastPathComponent == "xcode-select" {
                return BuildCommandResult(status: 0, output: "/Library/Developer/CommandLineTools\n", error: "")
            }
            try expect(env["DEVELOPER_DIR"] == developer.path, "Preflight uses the same full Xcode fallback as builds")
            if args == ["-version"] { return BuildCommandResult(status: 0, output: "Xcode 26.1\nBuild version fixture\n", error: "") }
            if args == ["-checkFirstLaunchStatus"] {
                return BuildCommandResult(status: setupReady ? 0 : 69, output: "", error: "Complete first launch")
            }
            queries.append(args)
            try expect(tool.path == "/usr/bin/xcrun", "Component checks use xcrun with the selected developer directory")
            if args.last == "--show-sdk-version" {
                return BuildCommandResult(status: args[1] == "iphoneos" ? 0 : 1, output: "26.1\n", error: "")
            }
            let name = args[0] == "--find" ? args[1] : args[1] + " SDK"
            return BuildCommandResult(status: missing.contains(name) ? 1 : 0,
                output: args[0] == "--find" ? "/bin/echo\n" : root.path + "\n", error: "")
        }
        let info = try runner.checkEnvironment(operation: ScanOperation())
        try expect(info.xcodeVersion == "26.1" && info.sdkVersions == ["iphoneos": "26.1"],
                   "Collect versions from the selected full Xcode without building or requiring optional platforms")
        try expect(queries.count == 11 && !queries.contains { $0.contains("simctl") },
                   "Verify compiler, linker, resource tools and device/host SDKs without requiring simulator runtimes")
        missing = ["swiftc", "iphoneos SDK"]
        do {
            _ = try runner.checkEnvironment(operation: ScanOperation())
            throw Failure.assertion("Missing components must not pass")
        } catch let error as BuildCheckError {
            try expect(error.localizedDescription.contains("swiftc") && error.localizedDescription.contains("iOS SDK"),
                       "Show all missing components, not just the first")
        }
        queries = []
        setupReady = false
        do {
            _ = try runner.checkEnvironment(operation: ScanOperation())
            throw Failure.assertion("Incomplete first launch must not pass")
        } catch let error as BuildCheckError {
            try expect(error.needsXcode && queries.isEmpty, "Stop before component queries if Xcode setup is incomplete")
        }
        runner.developerDirectories = { [] }
        do {
            _ = try runner.checkEnvironment(operation: ScanOperation())
            throw Failure.assertion("Command Line Tools alone must not pass")
        } catch BuildCheckError.missingXcode { }
        let old = ScanEnvironmentInfo(xcodeVersion: "25.4", sdkVersions: ["iphoneos": "25.0"])
        try expect(old.warnings(on: "2026-11-16").contains { $0.contains("Xcode 26") }
            && old.warnings(on: "2026-11-16").contains { $0.contains("iOS / iPadOS") && $0.contains("26") },
            "Versions below the current threshold warn separately for Xcode and SDK")
        try expect(info.warnings(on: "2026-11-16").count == 1
            && info.warnings(on: "2026-11-16")[0].contains("2027 年 4 月"),
            "SDK 26 meets current requirements and receives a future upgrade reminder")
        let current = ScanEnvironmentInfo(xcodeVersion: "27.1", sdkVersions: ["iphoneos": "27.0", "watchos": "26.0"])
        try expect(info.warnings(on: "2027-04-01").first?.contains("具体生效日期") == true
            && info.warnings(on: "2027-04-30").first?.contains("具体生效日期") == true,
            "An announcement with month precision never invents an April 1 deadline")
        try expect(current.warnings(on: "2027-05-01").count == 1
            && current.warnings(on: "2027-05-01")[0].contains("watchOS"),
            "Check each installed platform SDK independently against the effective rule")
        let latest = ScanEnvironmentInfo(xcodeVersion: "27.1", sdkVersions: ["iphoneos": "27.0"])
        try expect(latest.warnings(on: "2026-11-16").isEmpty && latest.warnings(on: "2027-05-01").isEmpty,
            "Up-to-date Xcode and SDKs need no warning; absent optional SDKs do not block scanning")
        let unknown = ScanEnvironmentInfo(xcodeVersion: "fixture", sdkVersions: [:])
        try expect(unknown.warnings(on: "2026-11-16").count == 2,
            "Unreadable version values cannot silently pass")
        if ProcessInfo.processInfo.environment["HEALTHSCAN_ENVIRONMENT_SMOKE"] == "1" {
            let actual = try XcodeBuildRunner().checkEnvironment(operation: ScanOperation())
            try expect(!actual.xcodeVersion.isEmpty && actual.sdkVersions["iphoneos"] != nil,
                "Real preflight reads selected Xcode and device SDK versions without building a project")
            print("PASS real startup environment: " + actual.versionSummary)
        }
        print("PASS startup environment: initial gate / missing Xcode / first launch / components and SDKs / selected tool versions / outdated and upcoming warnings / optional SDKs / retry / cancellation")
    }
}
