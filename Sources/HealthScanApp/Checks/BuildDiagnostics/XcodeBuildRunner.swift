import Foundation
import Darwin

enum BuildCheckError: LocalizedError {
    case missingXcode, setup(String), unavailable(String), command(String)
    var errorDescription: String? {
        switch self {
        case .missingXcode: return L10n.text("xcode.error.xcode_required")
        case .setup(let message): return L10n.format("xcode.error.xcode_setup", message)
        case .unavailable(let message), .command(let message): return message
        }
    }
    var needsXcode: Bool {
        switch self { case .missingXcode, .setup: return true; default: return false }
    }
}

struct BuildCommandResult {
    var status: Int32
    var output: String
    var error: String
}

/// Direct argv execution, with a separate process group so cancellation stops build children too.
enum LocalBuildCommand {
    static func run(_ executable: URL, _ arguments: [String], _ directory: URL,
                    _ environment: [String: String], _ log: URL?, _ operation: ScanOperation,
                    _ timeout: TimeInterval) throws -> BuildCommandResult {
        try operation.checkpoint()
        let fm = FileManager.default
        let temporary = fm.temporaryDirectory.appendingPathComponent("healthscan-command-" + UUID().uuidString)
        try fm.createDirectory(at: temporary, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: temporary) }
        let stdout = log ?? temporary.appendingPathComponent("stdout")
        let stderr = log ?? temporary.appendingPathComponent("stderr")
        let outFD = open(stdout.path, O_WRONLY | O_CREAT | O_TRUNC, S_IRUSR | S_IWUSR)
        let errFD = log == nil ? open(stderr.path, O_WRONLY | O_CREAT | O_TRUNC, S_IRUSR | S_IWUSR) : dup(outFD)
        guard outFD >= 0, errFD >= 0 else {
            if outFD >= 0 { close(outFD) }; if errFD >= 0 { close(errFD) }
            throw BuildCheckError.command(L10n.text("xcode.error.save_log"))
        }
        defer { close(outFD); close(errFD) }
        var actions: posix_spawn_file_actions_t?
        var attributes: posix_spawnattr_t?
        posix_spawn_file_actions_init(&actions)
        posix_spawnattr_init(&attributes)
        defer { posix_spawn_file_actions_destroy(&actions); posix_spawnattr_destroy(&attributes) }
        posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_adddup2(&actions, outFD, STDOUT_FILENO)
        posix_spawn_file_actions_adddup2(&actions, errFD, STDERR_FILENO)
        if #available(macOS 26.0, *) {
            posix_spawn_file_actions_addchdir(&actions, directory.path)
        } else {
            posix_spawn_file_actions_addchdir_np(&actions, directory.path)
        }
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT))
        posix_spawnattr_setpgroup(&attributes, 0)
        let argv = ([executable.path] + arguments).map { strdup($0) } + [nil]
        let envp = environment.sorted { $0.key < $1.key }.map { strdup($0.key + "=" + $0.value) } + [nil]
        defer { argv.forEach { free($0) }; envp.forEach { free($0) } }
        var pid: pid_t = 0
        let launched = argv.withUnsafeBufferPointer { args in
            envp.withUnsafeBufferPointer { env in
                posix_spawn(&pid, executable.path, &actions, &attributes,
                            UnsafeMutablePointer(mutating: args.baseAddress!), UnsafeMutablePointer(mutating: env.baseAddress!))
            }
        }
        guard launched == 0 else { throw BuildCheckError.command(L10n.format("xcode.error.launch", String(cString: strerror(launched)))) }
        let start = Date()
        var status: Int32 = 0
        var reaped = false
        defer {
            if !reaped {
                kill(-pid, SIGTERM)
                // Give Xcode and project scripts a short opportunity to stop before forcing cleanup.
                for _ in 0..<20 {
                    if waitpid(pid, &status, WNOHANG) == pid { reaped = true; break }
                    Thread.sleep(forTimeInterval: 0.05)
                }
                kill(-pid, SIGKILL)
                if !reaped { while waitpid(pid, &status, 0) == -1 && errno == EINTR {} }
            }
        }
        while true {
            try operation.checkpoint()
            let waited = waitpid(pid, &status, WNOHANG)
            if waited == pid { reaped = true; break }
            if waited == -1 && errno != EINTR { throw BuildCheckError.command(L10n.text("xcode.error.process_status")) }
            if Date().timeIntervalSince(start) > timeout { throw BuildCheckError.command(L10n.text("xcode.error.timeout")) }
            for path in Set([stdout.path, stderr.path]) {
                let size = (try? fm.attributesOfItem(atPath: path)[.size] as? NSNumber)?.intValue ?? 0
                if size > 64 * 1024 * 1024 { throw BuildCheckError.command(L10n.text("xcode.error.log_size")) }
            }
            if log != nil {
                operation.update(L10n.text("xcode.progress.build"), step: 3, totalSteps: 4,
                                 detail: L10n.format("xcode.elapsed", "\(Int(Date().timeIntervalSince(start)))"))
            }
            Thread.sleep(forTimeInterval: 0.1)
        }
        try operation.checkpoint()
        for path in Set([stdout.path, stderr.path]) {
            let size = (try? fm.attributesOfItem(atPath: path)[.size] as? NSNumber)?.intValue ?? 0
            guard size <= 64 * 1024 * 1024 else { throw BuildCheckError.command(L10n.text("xcode.error.log_truncated")) }
        }
        let exitCode = (status & 0x7f) == 0 ? (status >> 8) & 0xff : 128 + (status & 0x7f)
        return BuildCommandResult(status: exitCode,
            output: log == nil ? String(decoding: try Data(contentsOf: stdout), as: UTF8.self) : "",
            error: log == nil ? String(decoding: try Data(contentsOf: stderr), as: UTF8.self) : "")
    }
}

struct XcodeBuildRunner {
    typealias Command = (URL, [String], URL, [String: String], URL?, ScanOperation, TimeInterval) throws -> BuildCommandResult
    var command: Command = LocalBuildCommand.run
    var developerDirectories: () -> [URL] = {
        let fm = FileManager.default
        var paths: [URL] = []
        for folder in [URL(fileURLWithPath: "/Applications"), fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications")] {
            for app in (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] where app.pathExtension == "app" {
                paths.append(app.appendingPathComponent("Contents/Developer"))
            }
        }
        return paths
    }
    var recordsDirectory: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("HealthScanApp/BuildChecks", isDirectory: true)

    private struct Toolchain {
        var developer: URL
        var executable: URL
        var environment: [String: String]
        var version: String
    }
    private struct Plan {
        var container: URL
        var scheme: String?
        var settings: [String: String]
        var rows: [[String: Any]]
    }

    private struct GeneratedInfoPlist {
        let file: URL
        let values: [String: Any]
    }

    func check(_ report: ScanReport, operation: ScanOperation) throws -> ScanReport {
        let root = URL(fileURLWithPath: report.project)
        let targets = report.context.targets
        guard !targets.isEmpty else { throw BuildCheckError.unavailable(L10n.text("xcode.all_targets.no_targets")) }
        let toolchain = try locateToolchain(root: root, operation: operation)
        let session = recordsDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: session, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let derived = session.appendingPathComponent("DerivedData", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: derived) }
        var builds: [BuildDiagnostics] = []
        var coverage: [TargetBuildCoverage] = []
        var submissionEvidence: [String: [SubmissionBuildEvidence]] = [:]
        var covered: [String: (String, String)] = [:]
        var sceneEvidence: [String: SceneBuildEvidence] = [:]
        var conflictingSceneEvidence = Set<String>()
        // Queries are shared across targets; a scheme can contain several dependencies.
        var queryCache: [[String]: BuildCommandResult] = [:]
        func query(_ args: [String]) throws -> BuildCommandResult {
            if let cached = queryCache[args] { return cached }
            // Resolving settings can write PIF/intermediate files too. Keep these in
            // the same isolated output tree as the actual build, including target-only queries.
            let isolation = args.contains("-showBuildSettings") ? [
                "SYMROOT=" + derived.appendingPathComponent("Build/Products").path,
                "OBJROOT=" + derived.appendingPathComponent("Build/Intermediates.noindex").path] : []
            let value = try command(toolchain.executable, args + isolation, root, toolchain.environment, nil, operation, 120)
            queryCache[args] = value
            return value
        }
        for (index, target) in targets.enumerated() {
            try operation.checkpoint()
            var item = TargetBuildCoverage(id: target.id, projectFile: target.projectFile, target: target.name,
                configuration: report.context.requestedConfiguration, status: .unavailable)
            let detail = L10n.format("xcode.all_targets.progress", "\(index + 1)", "\(targets.count)", target.name)
            operation.update(L10n.text("xcode.progress.select_scheme"), step: 2, totalSteps: 4, detail: detail)
            let targetOperation = ScanOperation(parent: operation) { value in
                operation.update(value.stage, step: value.step, totalSteps: value.totalSteps,
                    detail: detail + (value.detail.isEmpty ? "" : " · " + value.detail))
            }
            do {
                guard target.configurations.contains(where: { $0.name == report.context.requestedConfiguration }) else {
                    throw BuildCheckError.unavailable(L10n.text("xcode.all_targets.missing_configuration"))
                }
                if let (recordID, platform) = covered[target.id] {
                    item.status = .succeeded
                    item.platform = platform
                    item.recordIDs = [recordID]
                } else {
                    let plans = try plans(for: target, root: root, configuration: report.context.requestedConfiguration,
                        selectedContainer: report.context.selectedContainer.map { URL(fileURLWithPath: $0) },
                        operation: targetOperation, query: query)
                    for plan in plans {
                        try operation.checkpoint()
                        var submissionIndexes: [String: Int] = [:]
                        for candidate in targets {
                            guard let values = Self.matches(candidate, rows: plan.rows, root: root,
                                configuration: report.context.requestedConfiguration) else { continue }
                            let settings = values.filter { SubmissionScanner.settingKeys.contains($0.key) }
                            let snapshot = session.appendingPathComponent("submission-settings-" + UUID().uuidString + ".json")
                            var entry = SubmissionBuildEvidence(settings: settings,
                                settingsSource: snapshot.path, invokedXcodeVersion: toolchain.version)
                            do {
                                let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
                                try encoder.encode(settings).write(to: snapshot, options: .atomic)
                                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: snapshot.path)
                            } catch {
                                entry.settingsSource = "xcodebuild -showBuildSettings"
                                entry.issues.append(L10n.text("submission.capture_failed"))
                            }
                            submissionIndexes[candidate.id] = submissionEvidence[candidate.id, default: []].count
                            submissionEvidence[candidate.id, default: []].append(entry)
                        }
                        let build = try execute(plan, target: target, configuration: report.context.requestedConfiguration,
                            root: root, toolchain: toolchain, session: session, derived: derived, operation: targetOperation)
                        builds.append(build)
                        let products = try generatedInfoPlists(build, targets: targets, derived: derived, operation: targetOperation)
                        for candidate in targets {
                            guard let index = submissionIndexes[candidate.id] else { continue }
                            do {
                                if let generated = products[candidate.id] {
                                    var product = SubmissionScanner.product(generated.values, source: generated.file.path)
                                    let snapshot = session.appendingPathComponent("submission-product-" + UUID().uuidString + ".json")
                                    product.snapshotPath = snapshot.path
                                    let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
                                    try encoder.encode(product).write(to: snapshot, options: .atomic)
                                    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: snapshot.path)
                                    submissionEvidence[candidate.id]?[index].product = product
                                }
                            } catch is CancellationError { throw CancellationError() }
                            catch { submissionEvidence[candidate.id]?[index].issues.append(L10n.text("submission.capture_failed")) }
                        }
                        for candidate in targets where candidate.productType.hasPrefix("com.apple.product-type.application") {
                            guard !conflictingSceneEvidence.contains(candidate.id),
                                  let values = Self.matches(candidate, rows: plan.rows, root: root,
                                    configuration: report.context.requestedConfiguration) else { continue }
                            do {
                                if let generated = products[candidate.id] {
                                    let captured = try captureSceneEvidence(generated, settings: values,
                                        session: session, operation: targetOperation)
                                    if let previous = sceneEvidence[candidate.id],
                                       previous.platform != captured.platform
                                        || previous.plist != captured.plist || previous.moduleName != captured.moduleName {
                                        sceneEvidence[candidate.id] = nil
                                        conflictingSceneEvidence.insert(candidate.id)
                                    } else { sceneEvidence[candidate.id] = captured }
                                }
                            } catch is CancellationError { throw CancellationError() }
                            catch {
                                // Evidence capture does not change a successful compilation into a failure.
                                sceneEvidence[candidate.id] = nil
                                conflictingSceneEvidence.insert(candidate.id)
                            }
                        }
                        let recordID = "B\(builds.count)"
                        item.recordIDs.append(recordID)
                        item.platform = try Self.destination(plan.settings)
                        // Only a successful, fully parsed invocation plus actual task evidence can
                        // cover a dependency. A settings row alone does not prove it was built.
                        if build.statisticsComplete {
                            for candidate in targets {
                                guard let values = Self.matches(candidate, rows: plan.rows, root: root,
                                    configuration: report.context.requestedConfiguration),
                                      let platform = try? Self.destination(values) else { continue }
                                let project = URL(fileURLWithPath: candidate.projectFile).deletingLastPathComponent().deletingPathExtension().lastPathComponent
                                if build.targets.contains(project + " / " + candidate.name) {
                                    covered[candidate.id] = (recordID, platform)
                                }
                            }
                        } else {
                            let errors = build.diagnostics.filter { $0.level == "error" }
                            let ownErrors = errors.filter { $0.target == target.name }
                            let messages = (ownErrors.isEmpty ? errors : ownErrors).prefix(3).map(\.message)
                            item.reason = (messages + build.completenessIssues).joined(separator: "；")
                            if item.reason?.isEmpty != false { item.reason = L10n.text("xcode.all_targets.incomplete") }
                        }
                    }
                    item.status = item.reason == nil ? .succeeded : .failed
                }
            } catch is CancellationError { throw CancellationError() }
            catch {
                try operation.checkpoint()
                item.status = item.recordIDs.isEmpty ? .unavailable : .failed
                item.reason = error.localizedDescription
            }
            coverage.append(item)
        }
        for index in coverage.indices where coverage[index].status == .succeeded {
            coverage[index].sceneEvidence = sceneEvidence[coverage[index].id]
        }
        for index in coverage.indices { coverage[index].submissionEvidence = submissionEvidence[coverage[index].id] }
        var build = try BuildDiagnostics.merging(builds, coverage: coverage, projectRoot: root, operation: operation)
        if let issues = report.context.containerCoverageIssues, !issues.isEmpty {
            build.isComplete = false
            build.completenessIssues += issues
            build.unavailableReason = L10n.text("xcode.all_targets.incomplete")
            if build.buildStatus == .succeeded {
                build.buildStatus = .unfinished
            }
            build.parsingStatus = .buildPartial
        }
        var check = BuildDiagnosticsScanner.checkResult(build, at: session)
        check.evidence = build.buildRecords.compactMap { record in
            record.sourcePath.map { ScanEvidence(file: $0, lines: [], kind: "app_build_log",
                detail: L10n.format("build_check.evidence", record.sourceSHA256 ?? L10n.text("common.unknown"))) }
        }
        try operation.checkpoint()
        return report.replacingBuild(build, checks: [check])
    }

    /// Resolve each target's unique generated plist from a successful invocation once.
    /// Submission and Scene share the read values, but retain their own narrow snapshots.
    private func generatedInfoPlists(_ build: BuildDiagnostics, targets: [ScanTarget], derived: URL,
                                     operation: ScanOperation) throws -> [String: GeneratedInfoPlist] {
        try operation.checkpoint()
        guard build.execution?.exitCode == 0, build.buildStatus == .succeeded,
              let logPath = build.sourcePath, let data = try? Data(contentsOf: URL(fileURLWithPath: logPath)),
              let text = String(data: data, encoding: .utf8) else { return [:] }
        let targetsBySuffix = Dictionary(grouping: targets) { target in
            let project = URL(fileURLWithPath: target.projectFile).deletingLastPathComponent().deletingPathExtension().lastPathComponent
            return "(in target '" + target.name + "' from project '" + project + "')"
        }
        var paths: [String: Set<String>] = [:]
        let root = ProjectContextBuilder.canonicalURL(derived).path + "/"
        for line in text.components(separatedBy: .newlines) where line.hasPrefix("ProcessInfoPlistFile ") {
            try operation.checkpoint()
            for (suffix, matching) in targetsBySuffix where line.hasSuffix(suffix) {
                let words = BuildLogParser.words(String(line.dropLast(suffix.count)))
                guard words.count >= 2 else { continue }
                let path = ProjectContextBuilder.canonicalURL(URL(fileURLWithPath: words[1])).path
                guard path.hasPrefix(root), (path as NSString).lastPathComponent == "Info.plist" else { continue }
                for target in matching { paths[target.id, default: []].insert(path) }
            }
        }
        var decoded: [String: GeneratedInfoPlist] = [:]
        var attempted = Set<String>()
        var result: [String: GeneratedInfoPlist] = [:]
        for target in targets {
            try operation.checkpoint()
            guard let candidates = paths[target.id], candidates.count == 1, let path = candidates.first else { continue }
            if attempted.insert(path).inserted {
                let file = URL(fileURLWithPath: path)
                if let data = try? Data(contentsOf: file),
                   let plist = (try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)) as? [String: Any] {
                    decoded[path] = GeneratedInfoPlist(file: file, values: plist)
                }
            }
            result[target.id] = decoded[path]
        }
        return result
    }

    private func captureSceneEvidence(_ product: GeneratedInfoPlist, settings: [String: String],
                                      session: URL, operation: ScanOperation) throws -> SceneBuildEvidence {
        try operation.checkpoint()
        let path = product.file.path
        let plist = product.values
        var snapshot: [String: Any] = [:]
        for key in ["UIApplicationSceneManifest", "DTPlatformName"] { snapshot[key] = plist[key] }
        let url = session.appendingPathComponent("scene-" + UUID().uuidString + ".plist")
        try PropertyListSerialization.data(fromPropertyList: snapshot, format: .xml, options: 0).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        let platformName = plist["DTPlatformName"] as? String
        let platform: String?
        switch platformName {
        case "iphoneos", "iphonesimulator": platform = "ios"
        case "appletvos", "appletvsimulator": platform = "tvos"
        case "xros", "xrsimulator": platform = "visionos"
        case "watchos", "watchsimulator": platform = "watchos"
        case "macosx":
            platform = settings["IS_MACCATALYST"] == "YES" || settings["EFFECTIVE_PLATFORM_NAME"] == "-maccatalyst"
                || settings["SDK_VARIANT"] == "maccatalyst" ? "catalyst" : "appkit"
        default: platform = nil
        }
        return SceneBuildEvidence(platform: platform, moduleName: settings["PRODUCT_MODULE_NAME"], plistPath: path, snapshotPath: url.path,
            plist: ScenePlist.read(plist), buildSucceeded: true)
    }

    private func locateToolchain(root: URL, operation: ScanOperation) throws -> Toolchain {
        operation.update(L10n.text("xcode.progress.check_xcode"), step: 1, totalSteps: 4)
        var env = ProcessInfo.processInfo.environment
        let selected = try command(URL(fileURLWithPath: "/usr/bin/xcode-select"), ["-p"], root, env, nil, operation, 30)
        let selectedPath = selected.output.trimmingCharacters(in: .whitespacesAndNewlines)
        var directories = developerDirectories()
        if selected.status == 0 && !selectedPath.isEmpty { directories.insert(URL(fileURLWithPath: selectedPath), at: 0) }
        guard let developer = directories.first(where: {
            FileManager.default.isExecutableFile(atPath: $0.appendingPathComponent("usr/bin/xcodebuild").path)
                && FileManager.default.fileExists(atPath: $0.appendingPathComponent("../Info.plist").standardizedFileURL.path)
        }) else { throw BuildCheckError.missingXcode }
        let executable = developer.appendingPathComponent("usr/bin/xcodebuild")
        env["DEVELOPER_DIR"] = developer.path
        env["NSUnbufferedIO"] = "YES"
        let version = try command(executable, ["-version"], root, env, nil, operation, 60)
        guard version.status == 0 else { throw BuildCheckError.setup(String((version.error + version.output).suffix(2000))) }
        let firstLaunch = try command(executable, ["-checkFirstLaunchStatus"], root, env, nil, operation, 60)
        guard firstLaunch.status == 0 else { throw BuildCheckError.setup(String((firstLaunch.error + firstLaunch.output).suffix(2000))) }
        return Toolchain(developer: developer, executable: executable, environment: env,
            version: version.output.split(separator: "\n").first.map(String.init) ?? "")
    }

    /// Uses the same full-Xcode selection and first-launch checks as real builds.
    /// No project is opened, built, or modified during this preflight.
    func checkEnvironment(operation: ScanOperation) throws -> ScanEnvironmentInfo {
        let root = FileManager.default.temporaryDirectory
        let toolchain = try locateToolchain(root: root, operation: operation)
        var issues: [String] = []
        let xcrun = URL(fileURLWithPath: "/usr/bin/xcrun")
        for tool in ["swiftc", "clang", "ld", "actool", "ibtool"] {
            let result = try command(xcrun, ["--find", tool], root, toolchain.environment, nil, operation, 30)
            let path = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
            if result.status != 0 || !path.hasPrefix("/") || !FileManager.default.isExecutableFile(atPath: path) {
                issues.append(L10n.format("environment.missing_tool", tool))
            }
        }
        for sdk in ["iphoneos", "macosx"] {
            let result = try command(xcrun, ["--sdk", sdk, "--show-sdk-path"], root, toolchain.environment, nil, operation, 30)
            let path = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
            var directory: ObjCBool = false
            if result.status != 0 || !path.hasPrefix("/")
                || !FileManager.default.fileExists(atPath: path, isDirectory: &directory) || !directory.boolValue {
                issues.append(L10n.format("environment.missing_sdk", sdk == "iphoneos" ? "iOS" : "macOS"))
            }
        }
        if !issues.isEmpty {
            throw BuildCheckError.setup(issues.joined(separator: "\n"))
        }
        var sdkVersions: [String: String] = [:]
        for (sdk, _) in ScanEnvironmentInfo.mobileSDKs {
            let result = try command(xcrun, ["--sdk", sdk, "--show-sdk-version"], root, toolchain.environment, nil, operation, 30)
            if result.status == 0 {
                sdkVersions[sdk] = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return ScanEnvironmentInfo(xcodeVersion: toolchain.version.hasPrefix("Xcode ")
            ? String(toolchain.version.dropFirst(6)) : toolchain.version, sdkVersions: sdkVersions)
    }

    private static func matches(_ target: ScanTarget, rows: [[String: Any]], root: URL,
                                configuration: String) -> [String: String]? {
        let project = root.appendingPathComponent(target.projectFile).deletingLastPathComponent().resolvingSymlinksInPath()
        let matches = rows.filter { row in
            guard row["target"] as? String == target.name,
                  let values = row["buildSettings"] as? [String: String], let path = values["PROJECT_FILE_PATH"] else { return false }
            return URL(fileURLWithPath: path).resolvingSymlinksInPath() == project && values["CONFIGURATION"] == configuration
        }
        return matches.count == 1 ? matches[0]["buildSettings"] as? [String: String] : nil
    }

    private func plans(for target: ScanTarget, root: URL, configuration: String, selectedContainer: URL?, operation: ScanOperation,
                       query: ([String]) throws -> BuildCommandResult) throws -> [Plan] {
        let project = root.appendingPathComponent(target.projectFile).deletingLastPathComponent().standardizedFileURL
        // A scheme's normal build can omit its test targets. Build test bundles directly,
        // so test plans, selected tests, and build-for-running flags cannot hide them.
        let isTest = target.productType.contains("test")
        var candidates: [Plan] = []
        if !isTest {
            let containers = try selectedContainer.map { [$0] } ?? Self.containers(for: project, root: root, operation: operation)
            for container in containers {
                let base = [container.pathExtension == "xcworkspace" ? "-workspace" : "-project", container.path]
                let listed = try query(base + ["-list", "-json"])
                guard listed.status == 0,
                      let object = try? JSONSerialization.jsonObject(with: Data(listed.output.utf8)) as? [String: Any],
                      let content = (object["workspace"] ?? object["project"]) as? [String: Any],
                      let schemes = content["schemes"] as? [String] else { continue }
                for scheme in schemes.sorted() {
                    try operation.checkpoint()
                    let settings = try query(base + ["-scheme", scheme, "-configuration", configuration, "-showBuildSettings", "-json"])
                    guard settings.status == 0,
                          let rows = try? JSONSerialization.jsonObject(with: Data(settings.output.utf8)) as? [[String: Any]],
                          let values = Self.matches(target, rows: rows, root: root, configuration: configuration) else { continue }
                    candidates.append(Plan(container: container, scheme: scheme, settings: values, rows: rows))
                }
            }
            // A verified target-named scheme is a deterministic baseline. When no such
            // baseline exists, scan all matching variants rather than asking users to exclude one.
            let named = candidates.filter { $0.scheme == target.name }
            if !named.isEmpty { return named }
            if !candidates.isEmpty { return candidates }
        }
        // No scheme is required for a project's target build. This also covers test
        // targets omitted from every scheme. Xcode resolves the real SDK/settings.
        let settings = try query(["-project", project.path, "-target", target.name, "-configuration", configuration, "-showBuildSettings", "-json"])
        guard settings.status == 0,
              let rows = try? JSONSerialization.jsonObject(with: Data(settings.output.utf8)) as? [[String: Any]],
              let values = Self.matches(target, rows: rows, root: root, configuration: configuration) else {
            let output = String((settings.error + settings.output).suffix(2000))
            throw BuildCheckError.unavailable(L10n.format("xcode.all_targets.settings_failed", target.name, output))
        }
        return [Plan(container: project, scheme: nil, settings: values, rows: rows)]
    }

    private func execute(_ plan: Plan, target: ScanTarget, configuration: String, root: URL,
                         toolchain: Toolchain, session: URL, derived: URL, operation: ScanOperation) throws -> BuildDiagnostics {
        let destination = try Self.destination(plan.settings)
        let record = session.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: record, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let log = record.appendingPathComponent("build.log")
        var arguments = [plan.container.pathExtension == "xcworkspace" ? "-workspace" : "-project", plan.container.path]
        if let scheme = plan.scheme {
            arguments += ["-scheme", scheme, "-destination", destination, "-derivedDataPath", derived.path]
        } else {
            // -derivedDataPath requires a scheme. Explicit output paths isolate target builds too.
            arguments += ["-target", target.name, "-sdk", plan.settings["SDKROOT"] ?? plan.settings["PLATFORM_NAME"] ?? ""]
        }
        arguments += ["-configuration", configuration, "-jobs", "1",
            "SYMROOT=" + derived.appendingPathComponent("Build/Products").path,
            "OBJROOT=" + derived.appendingPathComponent("Build/Intermediates.noindex").path,
            "CLANG_MODULE_CACHE_PATH=" + derived.appendingPathComponent("ModuleCache.noindex").path,
            "SWIFT_MODULE_CACHE_PATH=" + derived.appendingPathComponent("ModuleCache.noindex").path,
            "SDK_STAT_CACHE_DIR=" + derived.path,
            "CODE_SIGNING_ALLOWED=NO", "CODE_SIGNING_REQUIRED=NO", "build"]
        let started = ISO8601DateFormatter().string(from: Date())
        operation.update(L10n.text("xcode.progress.build"), step: 3, totalSteps: 4)
        var outcome: BuildCommandResult?
        var interruption: String?
        do { outcome = try command(toolchain.executable, arguments, root, toolchain.environment, log, operation, 1800) }
        catch is CancellationError { throw CancellationError() }
        catch { try operation.checkpoint(); interruption = error.localizedDescription }
        operation.update(L10n.text("xcode.progress.results"), step: 4, totalSteps: 4)
        var build: BuildDiagnostics
        do { build = try BuildLogParser.read(at: log, projectRoot: root, operation: operation) }
        catch is CancellationError { throw CancellationError() }
        catch {
            build = BuildDiagnostics()
            build.sourcePath = log.path
            build.completenessIssues = [error.localizedDescription]
        }
        build.recordOrigin = "app_build"
        build.execution = BuildExecution(executable: toolchain.executable.path, arguments: arguments, workingDirectory: root.path,
            developerDirectory: toolchain.developer.path, startedAt: started,
            endedAt: ISO8601DateFormatter().string(from: Date()), exitCode: outcome?.status)
        build.buildTime = started
        build.xcodeVersion = toolchain.version
        build.scheme = plan.scheme
        build.configuration = configuration
        build.buildMode = L10n.text("xcode.build_mode")
        build.sourceMatchStatus = L10n.text("xcode.source_match")
        build.scope = L10n.format("xcode.scope", target.name, plan.scheme ?? target.name, configuration, destination)
        build.limitations.removeAll { $0 == L10n.text("build_log.limitation.historical") || $0 == L10n.text("build_log.limitation.read_only") }
        build.limitations += [L10n.text("xcode.limitation.execution"), L10n.text("xcode.limitation.cache"), L10n.text("xcode.limitation.snapshot")]
        if let interruption {
            build.completenessIssues.append(interruption)
            build.isComplete = false
        } else if outcome?.status != 0 {
            build.buildStatus = .compilationFailed
            build.completenessIssues.append(L10n.text("xcode.issue.process_failed"))
            build.isComplete = false
        } else if build.buildStatus != .succeeded {
            build.completenessIssues.append(L10n.text("xcode.issue.missing_success"))
            build.isComplete = false
        }
        build.parsingStatus = build.isComplete ? .buildComplete : .buildPartial
        return build
    }

    static func destination(_ settings: [String: String]) throws -> String {
        let sdk = URL(fileURLWithPath: settings["SDKROOT"] ?? "").lastPathComponent.lowercased()
        let platform = (settings["PLATFORM_NAME"] ?? "").lowercased()
        if platform == "macosx" || sdk.hasPrefix("macosx") { return "platform=macOS" }
        if platform.hasPrefix("iphone") || sdk.hasPrefix("iphone") { return "generic/platform=iOS" }
        if platform.hasPrefix("appletv") || sdk.hasPrefix("appletv") { return "generic/platform=tvOS" }
        if platform.hasPrefix("watch") || sdk.hasPrefix("watch") { return "generic/platform=watchOS" }
        if platform.hasPrefix("xr") || sdk.hasPrefix("xr") { return "generic/platform=visionOS" }
        throw BuildCheckError.unavailable(L10n.text("xcode.error.platform"))
    }

    static func containers(for project: URL, root: URL, operation: ScanOperation) throws -> [URL] {
        let fm = FileManager.default
        var workspaces: [URL] = []
        let ignored = Set(["Archive", ".git", ".build", "build", "DerivedData", "Pods", "Carthage", "node_modules", "SourcePackages"])
        let enumerator = fm.enumerator(at: root, includingPropertiesForKeys: [.isSymbolicLinkKey], options: [.skipsHiddenFiles])
        while let url = enumerator?.nextObject() as? URL {
            try operation.checkpoint()
            if (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true || ignored.contains(url.lastPathComponent) || url.pathExtension == "xcodeproj" {
                enumerator?.skipDescendants(); continue
            }
            guard url.pathExtension == "xcworkspace" else { continue }
            enumerator?.skipDescendants()
            guard let xml = try? XMLDocument(contentsOf: url.appendingPathComponent("contents.xcworkspacedata")), let node = xml.rootElement() else { continue }
            func references(_ element: XMLElement, base: URL) -> Bool {
                let location = element.attribute(forName: "location")?.stringValue ?? ""
                let parts = location.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
                let resolved: URL
                if parts.count == 2 {
                    switch parts[0] {
                    case "absolute": resolved = URL(fileURLWithPath: String(parts[1]))
                    case "container": resolved = url.deletingLastPathComponent().appendingPathComponent(String(parts[1]))
                    default: resolved = base.appendingPathComponent(String(parts[1]))
                    }
                } else { resolved = base }
                if element.name == "FileRef" && resolved.resolvingSymlinksInPath() == project.resolvingSymlinksInPath() { return true }
                return (element.children ?? []).compactMap { $0 as? XMLElement }.contains {
                    references($0, base: element.name == "Group" ? resolved : base)
                }
            }
            if references(node, base: url.deletingLastPathComponent()) { workspaces.append(url) }
        }
        return workspaces.isEmpty ? [project] : workspaces.sorted { $0.path < $1.path }
    }
}
