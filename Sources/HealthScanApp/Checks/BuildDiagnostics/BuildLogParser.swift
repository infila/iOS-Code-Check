import Foundation
import CryptoKit

/// A bounded, non-executing parser for raw xcodebuild / Swift / Clang text output.
/// Task associations are conservative: ambiguous parallel source ownership stays unknown.
enum BuildLogParser {
    enum LogError: LocalizedError {
        case tooLarge, unsupportedText, multipleBuilds, empty, testOutput
        var errorDescription: String? {
            switch self {
            case .tooLarge: return L10n.text("build_log.error.too_large")
            case .unsupportedText: return L10n.text("build_log.error.unsupported_text")
            case .multipleBuilds: return L10n.text("build_log.error.multiple_builds")
            case .empty: return L10n.text("build_log.error.empty")
            case .testOutput: return L10n.text("build_log.error.test_output")
            }
        }
    }

    private struct TaskInfo {
        var phase: DiagnosticPhase
        var target: String?
        var project: String?
        var architecture: String?
        var module: String?
        var files: Set<String>
        var identity: String { (project ?? "?") + "\u{1f}" + (target ?? "?") }
    }

    private struct DiagnosticKey: Hashable {
        var level: String
        var phase: DiagnosticPhase
        var target: String?
        var project: String?
        var file: String?
        var line: Int?
        var column: Int?
        var code: String?
        var message: String
        var unresolvedOccurrence: Int?
    }

    static func read(at url: URL, projectRoot: URL, operation: ScanOperation? = nil) throws -> BuildDiagnostics {
        try operation?.checkpoint()
        operation?.update(L10n.text("build_log.progress.read"), step: 1, totalSteps: 3)
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let limit = 64 * 1024 * 1024
        var data = Data()
        while data.count <= limit {
            try operation?.checkpoint()
            operation?.update(L10n.text("build_log.progress.read"), step: 1, totalSteps: 3, detail: L10n.format("build_log.bytes_read", "\(data.count / 1024)"))
            let chunk = try handle.read(upToCount: min(1024 * 1024, limit + 1 - data.count)) ?? Data()
            if chunk.isEmpty { break }
            data.append(chunk)
        }
        guard data.count <= limit else { throw LogError.tooLarge }
        let text: String?
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) {
            text = String(data: data, encoding: .utf16)
        } else {
            text = String(data: data, encoding: .utf8)
        }
        guard let text, !text.contains("\u{0000}") else { throw LogError.unsupportedText }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw LogError.empty }
        var result = try parse(text, sourcePath: url.path, projectRoot: projectRoot, operation: operation)
        try operation?.checkpoint()
        result.sourceSHA256 = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        result.sourceByteCount = data.count
        result.collectedAt = ISO8601DateFormatter().string(from: Date())
        return result
    }

    static func parse(_ text: String, sourcePath: String, projectRoot: URL, operation: ScanOperation? = nil) throws -> BuildDiagnostics {
        try operation?.checkpoint()
        operation?.update(L10n.text("build_log.progress.parse"), step: 2, totalSteps: 3)
        let withoutBOM = text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()) : text
        let clean = ScanText.replacingMatches(#"\x1B\[[0-?]*[ -/]*[@-~]"#, in: withoutBOM, with: "")
            .replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let lines = clean.components(separatedBy: "\n")
        if lines.contains(where: { $0.hasPrefix("Test Suite ") || $0.hasPrefix("Test Case ") || $0.hasPrefix("** TEST ") }) { throw LogError.testOutput }
        let invocations = lines.indices.filter { lines[$0].trimmingCharacters(in: .whitespaces) == "Command line invocation:" }
        let endings = lines.indices.filter { terminal(lines[$0]) != nil }
        guard invocations.count <= 1, endings.count <= 1 else { throw LogError.multipleBuilds }
        var result = BuildDiagnostics()
        result.hasBuildRecord = true
        result.recordOrigin = "text_log"
        result.sourceMatchStatus = L10n.text("build_log.source_match")
        result.sourcePath = sourcePath
        result.sourceReferences = [sourcePath]
        result.buildStatus = endings.first.flatMap { terminal(lines[$0]) } ?? .unknownEnd
        result.limitations = [
            L10n.text("build_log.limitation.formats"),
            L10n.text("build_log.limitation.interleaving"),
            L10n.text("build_log.limitation.historical"),
            L10n.text("build_log.limitation.read_only"),
            L10n.text("build_log.limitation.completeness")
        ]
        var tasks: [TaskInfo] = []
        var taskStarts: [Int: Int] = [:]
        var active: Int?
        var headerFound = false
        var commandFound = false
        var invocationCommands = 0
        var serialBuild = false
        var sdkVersions = Set<String>()
        var platforms = Set<String>()
        var architectures = Set<String>()
        for (index, line) in lines.enumerated() {
            try operation?.checkpoint()
            if index % 100 == 0 { operation?.update(L10n.text("build_log.progress.attribute"), step: 2, totalSteps: 3, detail: L10n.format("build_log.line_progress", "\(index + 1)", "\(lines.count)")) }
            if let phase = taskPhase(line) {
                let suffix = targetSuffix(line)
                let tokens = words(line)
                let arch = ScanText.firstCaptureGroups(#"\bnormal\s+(arm64e?|x86_64|i386|armv7s?)\b"#, line)?.first
                let info = TaskInfo(phase: phase, target: suffix?.target, project: suffix?.project,
                                    architecture: arch, module: nil, files: sourcePaths(tokens, root: projectRoot))
                tasks.append(info)
                active = tasks.count - 1
                taskStarts[index] = active
                headerFound = true
                if let arch { architectures.insert(arch) }
            }
            let tokens = words(line)
            if tokens.first.map({ URL(fileURLWithPath: $0).lastPathComponent == "xcodebuild" }) == true {
                invocationCommands += 1
                if invocationCommands > 1 { throw LogError.multipleBuilds }
                commandFound = true
                serialBuild = argument("-jobs", tokens) == "1"
                result.scheme = argument("-scheme", tokens) ?? result.scheme
                result.configuration = argument("-configuration", tokens) ?? result.configuration
                if let destination = argument("-destination", tokens),
                   let platform = ScanText.firstCaptureGroups(#"(?:^|,)platform=([^,]+)"#, destination)?.first { platforms.insert(platform) }
            }
            if let version = ScanText.firstCaptureGroups(#"^Xcode\s+([0-9.]+)\s*$"#, line)?.first { result.xcodeVersion = version }
            if let time = ScanText.firstCaptureGroups(#"^Build started (?:at |: ?)(\d{4}-\d{2}-\d{2}[^\n]*)$"#, line)?.first { result.buildTime = time }
            // Only command/header tokens, never an arbitrary diagnostic's quoted flags, supply metadata.
            let isCompilerCommand = tokens.first.map { ["swift-frontend", "swiftc", "clang", "clang++", "builtin-SwiftDriver", "builtin-swiftTaskExecution"].contains(URL(fileURLWithPath: $0).lastPathComponent) } ?? false
            if isCompilerCommand || taskStarts[index] != nil {
                if tokens.contains("-warnings-as-errors") || tokens.contains(where: { $0 == "-Werror" || $0.hasPrefix("-Werror=") }) {
                    result.warningsAsErrorsEnabled = true
                }
                if let module = argument("-module-name", tokens) ?? argument("-fmodule-name", tokens) {
                    if let active { tasks[active].module = module }
                }
                if let triple = argument("-target", tokens), let arch = triple.split(separator: "-").first {
                    architectures.insert(String(arch))
                    if let active { tasks[active].architecture = String(arch) }
                }
                if let sdk = argument("-isysroot", tokens) ?? argument("-sdk", tokens),
                   let parts = ScanText.firstCaptureGroups(#"(iPhoneOS|iPhoneSimulator|MacOSX|AppleTVOS|AppleTVSimulator|WatchOS|WatchSimulator|XROS|XRSimulator)([0-9.]+)\.sdk"#, sdk) {
                    platforms.insert(parts[0]); sdkVersions.insert(parts[1])
                }
                if isCompilerCommand, let active, tasks[active].phase == .compilation {
                    tasks[active].files.formUnion(sourcePaths(tokens, root: projectRoot))
                }
            }
        }
        result.sdkVersion = sdkVersions.count == 1 ? sdkVersions.first : nil
        result.platform = platforms.isEmpty ? nil : platforms.sorted().joined(separator: " / ")
        result.architectures = architectures.sorted()
        let tasksByFile = tasks.reduce(into: [String: [TaskInfo]]()) { mapping, task in
            for file in task.files { mapping[file, default: []].append(task) }
        }
        let knownIdentities = Set(tasks.filter { $0.target != nil }.map(\.identity))
        var current: TaskInfo?
        var keys: [DiagnosticKey: Int] = [:]
        var sawTruncation = false
        var hadAmbiguousIdentity = false
        for (index, rawLine) in lines.enumerated() {
            try operation?.checkpoint()
            if index % 100 == 0 { operation?.update(L10n.text("build_log.progress.diagnostics"), step: 2, totalSteps: 3, detail: L10n.format("build_log.line_progress", "\(index + 1)", "\(lines.count)")) }
            if let taskIndex = taskStarts[index] { current = tasks[taskIndex] }
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line == "..." || line == "…" || line.range(of: #"(?i)(output|log|日志|输出).{0,30}(truncated|截断)|\[.{0,10}truncated.{0,10}\]"#, options: .regularExpression) != nil {
                sawTruncation = true
            }
            if ignoredLine(line) { continue }
            guard let parsed = diagnosticLine(line) else {
                if ScanText.firstCaptureGroups(#"(?:^|[\s:])(?:fatal error|error|warning|WARNING|ERROR):\s*\S"#, line) != nil {
                    result.unparsedDiagnosticLines.append(index + 1)
                }
                continue
            }
            if let end = endings.first, index > end { throw LogError.multipleBuilds }
            let suffix = targetSuffix(parsed.message)
            let message = normalized(suffix?.remaining ?? parsed.message)
            let file = parsed.file.map { normalizePath($0, root: projectRoot) }
            let associations = file.flatMap { tasksByFile[$0] } ?? []
            let identities = Set(associations.filter { $0.target != nil }.map(\.identity))
            let uniqueTask = identities.count == 1 ? associations.first(where: { $0.target != nil }) : nil
            // App-generated builds limit Xcode to one build operation at a time.
            // Only then can an active task plus explicit file membership disambiguate
            // a shared file. Imported/parallel logs retain the conservative behavior.
            let serialTask = serialBuild ? current.flatMap { task in
                task.phase == .compilation && task.target != nil && associations.contains(where: { $0.identity == task.identity }) ? task : nil
            } : nil
            let taskMatch: TaskInfo?
            if let target = suffix?.target {
                let matching = associations.filter { $0.target == target && (suffix?.project == nil || $0.project == suffix?.project) }
                taskMatch = Set(matching.map(\.identity)).count == 1 ? matching.first : nil
            } else {
                taskMatch = serialTask ?? uniqueTask
            }
            var phase = parsed.phase
            var attribution = parsed.phase == .unknown ? L10n.text("build_log.attribution.unknown") : L10n.text("build_log.attribution.tool")
            if phase == .unknown, !associations.isEmpty, Set(associations.map(\.phase)).count == 1 {
                phase = associations[0].phase
                attribution = L10n.text("build_log.attribution.source_path")
            }
            // Explicit diagnostic suffix and a matching task context may provide a phase.
            if phase == .unknown, let current, (current.phase != .compilation || file != nil), let target = suffix?.target,
               current.target == target, (suffix?.project == nil || current.project == suffix?.project) {
                phase = current.phase
                attribution = L10n.text("build_log.attribution.target")
            }
            if phase == .unknown, file == nil, suffix == nil, knownIdentities.count == 1,
               let current, current.phase != .compilation {
                // Never classify an unlocated generic error as compiler output just because it follows compilation.
                phase = current.phase
                attribution = L10n.text("build_log.attribution.single_product")
            }
            let target = suffix?.target ?? taskMatch?.target
            let project = suffix?.project ?? taskMatch?.project
            let matchingIdentities = Set(associations.filter { suffix?.target == nil || $0.target == suffix?.target }.map(\.identity))
            let ambiguousIdentity = suffix?.project == nil && matchingIdentities.count > 1 && (suffix == nil ? serialTask == nil : true)
            if ambiguousIdentity { hadAmbiguousIdentity = true }
            var diagnosticArchitectures: [String] = []
            if let arch = parsed.architecture { diagnosticArchitectures.append(arch) }
            if let current, let arch = current.architecture, let file,
               current.files.contains(file), target == current.target, project == current.project, target != nil {
                diagnosticArchitectures.append(arch)
            }
            let matchingModules = Set(associations.filter { $0.target == target && $0.project == project }.compactMap(\.module))
            let module = matchingModules.count == 1 ? matchingModules.first : nil
            let code = ScanText.firstCaptureGroups(#"\[(-W[^\]]+|[A-Za-z]+[0-9][A-Za-z0-9_-]*)\]\s*$"#, message)?.first
            let promoted: Bool? = parsed.level == "error" && (code?.contains("-Werror") == true) ? true : nil
            if promoted == true { result.warningsAsErrorsEnabled = true }
            let key = DiagnosticKey(level: parsed.level, phase: phase, target: target, project: project,
                                    file: file, line: parsed.line, column: parsed.column, code: code, message: message,
                                    unresolvedOccurrence: ambiguousIdentity ? index : nil)
            let reference = sourcePath + "#L\(index + 1)"
            if let existing = keys[key] {
                result.diagnostics[existing].rawOccurrences += 1
                result.diagnostics[existing].sourceReferences.append(reference)
                result.diagnostics[existing].logLines.append(index + 1)
                result.diagnostics[existing].architectures = Array(Set(result.diagnostics[existing].architectures + diagnosticArchitectures)).sorted()
            } else {
                keys[key] = result.diagnostics.count
                result.diagnostics.append(BuildDiagnostic(id: String(format: "D%05d", result.diagnostics.count + 1),
                    level: parsed.level, phase: phase, target: target, project: project, module: module,
                    file: file, line: parsed.line, column: parsed.column, diagnosticID: code,
                    message: message, architectures: Array(Set(diagnosticArchitectures)).sorted(),
                    rawOccurrences: 1, sourceReferences: [reference], logLines: [index + 1],
                    wasWarningPromoted: promoted, attribution: attribution))
            }
        }
        if invocations.isEmpty || !commandFound { result.completenessIssues.append(L10n.text("build_log.issue.missing_start")) }
        if endings.isEmpty { result.completenessIssues.append(L10n.text("build_log.issue.missing_end")) }
        if sawTruncation { result.completenessIssues.append(L10n.text("build_log.issue.truncated")) }
        if !result.unparsedDiagnosticLines.isEmpty { result.completenessIssues.append(L10n.format("build_log.issue.unparsed", "\(result.unparsedDiagnosticLines.count)")) }
        if hadAmbiguousIdentity { result.completenessIssues.append(L10n.text("build_log.issue.ambiguous_identity")) }
        if result.diagnostics.contains(where: { $0.phase == .unknown }) { result.completenessIssues.append(L10n.text("build_log.issue.unknown_phase")) }
        if result.buildStatus == .cancelled { result.completenessIssues.append(L10n.text("build_log.issue.cancelled")) }
        if result.buildStatus == .failed {
            result.limitations.append(L10n.text("build_log.limitation.failed"))
            if !result.diagnostics.contains(where: { $0.level == "error" }) { result.completenessIssues.append(L10n.text("build_log.issue.failed_without_errors")) }
        }
        let measured = !result.diagnostics.isEmpty || (commandFound && !endings.isEmpty)
        // A failed settings/dependency check may stop before a compiler task runs.
        // Measuring build-system diagnostics is not evidence of zero compiler issues.
        let compilerMeasured = measured && (result.buildStatus == .succeeded
            || tasks.contains { $0.phase == .compilation }
            || result.diagnostics.contains { $0.phase == .compilation })
        result.updateCounts(measured: measured, compilerMeasured: compilerMeasured)
        if !headerFound && !commandFound && result.diagnostics.isEmpty {
            result.completenessIssues.append(L10n.text("build_log.issue.unrecognized"))
        }
        result.isComplete = measured && result.completenessIssues.isEmpty
        result.parsingStatus = result.isComplete ? .logComplete : .logPartial
        let diagnosticTargets = result.diagnostics.filter { $0.target != nil }.map { $0.groupName(for: "target") }
        let taskTargets = tasks.compactMap { task in task.target.map { (task.project.map { $0 + " / " } ?? "") + $0 } }
        result.targets = Array(Set(diagnosticTargets + taskTargets)).sorted()
        result.architectures = Array(Set(result.architectures + result.diagnostics.flatMap(\.architectures))).sorted()
        result.target = result.targets.count == 1 ? result.targets.first : nil
        result.failedPhases = Array(Set(result.diagnostics.filter { $0.level == "error" }.map { $0.phase.title })).sorted()
        result.scope = L10n.format("build_log.scope", "\(result.isComplete ? L10n.text("build_log.scope.complete") : L10n.text("build_log.scope.collected"))")
        try operation?.checkpoint()
        operation?.update(L10n.text("build_log.progress.summarize"), step: 3, totalSteps: 3)
        try result.summarize(operation: operation)
        try operation?.checkpoint()
        return result
    }

    private struct ParsedLine {
        var level: String
        var message: String
        var phase: DiagnosticPhase = .unknown
        var file: String? = nil
        var line: Int? = nil
        var column: Int? = nil
        var architecture: String? = nil
    }

    private static func diagnosticLine(_ line: String) -> ParsedLine? {
        if let parts = ScanText.firstCaptureGroups(#"^(.+?):([0-9]+)(?::([0-9]+))?:\s*(fatal error|error|warning):\s*(.+)$"#, line) {
            return ParsedLine(level: parts[3] == "warning" ? "warning" : "error", message: parts[4],
                              file: parts[0], line: Int(parts[1]), column: Int(parts[2]))
        }
        if let parts = ScanText.firstCaptureGroups(#"^Undefined symbols for architecture ([A-Za-z0-9_]+):$"#, line) {
            return ParsedLine(level: "error", message: "Undefined symbols (linker)", phase: .linking, architecture: parts[0])
        }
        if let parts = ScanText.firstCaptureGroups(#"^ld: (library not found .+|framework not found .+|symbol\(s\) not found for architecture .+)$"#, line) {
            // The symbol(s) summary duplicates the preceding Undefined symbols header.
            if parts[0].hasPrefix("symbol(s)") { return nil }
            return ParsedLine(level: "error", message: parts[0], phase: .linking)
        }
        if let parts = ScanText.firstCaptureGroups(#"^(?:--- )?xcodebuild:\s*(?:error|ERROR|warning|WARNING):\s*(.+)$"#, line) {
            return ParsedLine(level: line.contains("WARNING:") || line.contains("warning:") ? "warning" : "error", message: parts[0], phase: .buildSystem)
        }
        if let parts = ScanText.firstCaptureGroups(#"^\d{4}-\d{2}-\d{2}\s+\S+\s+([A-Za-z0-9_.-]+)\[[^\]]+\]\s+(warning|error):\s*(.+)$"#, line) {
            return ParsedLine(level: parts[1], message: parts[2], phase: .other)
        }
        if let parts = ScanText.firstCaptureGroups(#"^(?:(.+?):\s+)?(fatal error|error|warning):\s*(.+)$"#, line) {
            let prefix = parts[0]
            var phase: DiagnosticPhase = .unknown
            var file: String?
            switch prefix {
            case "ld", "lld": phase = .linking
            case "clang", "clang++", "swiftc", "swift-frontend": phase = .compilation
            case "codesign": phase = .signing
            case "": break
            default:
                guard !prefix.hasPrefix(" "), prefix.hasPrefix("/") || prefix.hasPrefix("./") || prefix.contains(".xcassets") else { return nil }
                guard !prefix.contains(" -") else { return nil }
                file = prefix
            }
            if parts[2].hasPrefix("Run script build phase ") || parts[2].hasPrefix("Skipping duplicate build file ") || parts[2].hasPrefix("no rule to process file ")
                || parts[2].hasPrefix("Building targets in manual order is deprecated")
                || parts[2].hasPrefix("Traditional headermap style is no longer supported")
                || parts[2].hasPrefix("None of the architectures in ARCHS (")
                || (parts[2].hasPrefix("The ") && parts[2].contains(" architecture is deprecated."))
                || (parts[2].contains("deployment target '") && parts[2].contains("range of supported deployment target versions")) { phase = .buildSystem }
            if parts[2].hasPrefix("Signing for ") || parts[2].hasPrefix("No profiles for ") || parts[2].hasPrefix("Code signing ") { phase = .signing }
            return ParsedLine(level: parts[1] == "warning" ? "warning" : "error", message: parts[2], phase: phase, file: file)
        }
        return nil
    }

    private static func ignoredLine(_ line: String) -> Bool {
        if line.hasPrefix("echo ") || line.hasPrefix("/bin/echo ") || line.hasPrefix("+ ") || line.hasPrefix("$ ") { return true }
        let tokens = words(line)
        if let first = tokens.first, first.hasPrefix("/"),
           ["swiftc", "swift-frontend", "clang", "clang++", "sh", "bash", "zsh"].contains(URL(fileURLWithPath: first).lastPathComponent) { return true }
        return line.isEmpty || line.hasPrefix("note:") || ScanText.firstCaptureGroups(#"^.+?:[0-9]+(?::[0-9]+)?:\s*note:"#, line) != nil
            || line.hasPrefix("|") || ScanText.firstCaptureGroups(#"^[0-9]+\s*\|"#, line) != nil
            || line.hasPrefix("Command ") && line.contains("failed with")
            || line.hasPrefix("clang: error: linker command failed")
            || ScanText.firstCaptureGroups(#"^error: (?:emit-module|compile|link) command failed with exit code"#, line) != nil
            || line.hasPrefix("error: command ") && line.contains("failed")
            || line.hasPrefix("ld: symbol(s) not found for architecture")
    }

    private static func taskPhase(_ line: String) -> DiagnosticPhase? {
        guard line.first != " ", let first = words(line).first else { return nil }
        if ["SwiftCompile", "SwiftEmitModule", "CompileC", "CompileSwift", "SwiftDriver", "SwiftDriverJobDiscovery", "SwiftDriverJob", "SwiftDriverCompilation", "CompileMetalFile"].contains(first) { return .compilation }
        if ["Ld", "Libtool"].contains(first) { return .linking }
        if ["CompileAssetCatalog", "CompileAssetCatalogVariant", "CompileStoryboard", "CompileXIB", "ProcessInfoPlistFile", "Copy", "CpResource", "CopyPNGFile", "LinkStoryboards"].contains(first) { return .resources }
        if ["ResolvePackageDependencies", "ResolvePackageGraph", "Resolve", "PreparePackages"].contains(first) { return .dependencies }
        if first == "PhaseScriptExecution" { return .scripts }
        if ["CodeSign", "ProcessProductPackaging", "Validate", "ValidateEmbeddedBinary"].contains(first) { return .signing }
        if first == "ExtractAppIntentsMetadata" { return .other }
        return nil
    }

    private static func terminal(_ line: String) -> BuildStatus? {
        switch line.trimmingCharacters(in: .whitespaces) {
        case "** BUILD SUCCEEDED **", "** ARCHIVE SUCCEEDED **": return .succeeded
        case "** BUILD FAILED **", "** ARCHIVE FAILED **": return .failed
        case "** BUILD CANCELLED **", "** BUILD CANCELED **", "** BUILD INTERRUPTED **": return .cancelled
        default: return nil
        }
    }

    private static func targetSuffix(_ text: String) -> (target: String, project: String?, remaining: String)? {
        guard let groups = ScanText.firstCaptureGroups(#"^(.*?)\s*\(in target '(.*?)'(?: from project '(.*?)')?\)\s*$"#, text) else { return nil }
        return (groups[1], groups[2].isEmpty ? nil : groups[2], groups[0])
    }

    private static func normalizePath(_ path: String, root: URL) -> String {
        let path = (path as NSString).standardizingPath
        let roots = Set([root.path, root.resolvingSymlinksInPath().path, "/private" + root.path])
        for base in roots.sorted(by: { $0.count > $1.count }) where path.hasPrefix(base + "/") {
            return String(path.dropFirst(base.count + 1))
        }
        return path
    }
    private static func sourcePaths(_ tokens: [String], root: URL) -> Set<String> {
        Set(tokens.filter {
            ["swift", "m", "mm", "c", "cc", "cpp", "cxx", "h", "metal"].contains(($0 as NSString).pathExtension)
                && !$0.hasPrefix("-") && !$0.hasPrefix("Compiling ")
        }.map { normalizePath($0, root: root) })
    }
    private static func normalized(_ string: String) -> String {
        string.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
    private static func argument(_ flag: String, _ tokens: [String]) -> String? {
        if let index = tokens.firstIndex(of: flag), index + 1 < tokens.count { return tokens[index + 1] }
        return tokens.first { $0.hasPrefix(flag + "=") }.map { String($0.dropFirst(flag.count + 1)) }
    }
    /// Shell tokenization for reading metadata only; never interpolation, expansion, or execution.
    static func words(_ line: String) -> [String] {
        var result: [String] = [], word = ""
        var quote: Character?, escaped = false
        for character in line {
            if escaped { word.append(character); escaped = false; continue }
            if character == "\\", quote != "'" { escaped = true; continue }
            if let current = quote {
                if character == current { quote = nil } else { word.append(character) }
            } else if character == "\"" || character == "'" { quote = character
            } else if character.isWhitespace {
                if !word.isEmpty { result.append(word); word = "" }
            } else { word.append(character) }
        }
        if !word.isEmpty { result.append(word) }
        return result
    }
}
