import Foundation
import CryptoKit
import Darwin

/// delivery-v4 hashes raw file bytes and root-relative UTF-8 paths.
/// Files excluded from static checks can still contribute to the digest.
struct DeliveryFingerprint: Codable, Hashable {
    enum Status: String, Codable { case complete, incomplete }
    enum Kind: String, Codable { case file, symbolicLink = "symbolic_link" }
    struct Entry: Codable, Hashable {
        var path: String
        var kind: Kind
        var byteCount: UInt64
        var sha256: String
    }
    struct Issue: Codable, Hashable {
        enum Reason: String, Codable {
            case unreadableFile = "unreadable_file", unreadableDirectory = "unreadable_directory"
            case unsupportedEntry = "unsupported_entry", fileChanged = "file_changed"
            case externalSymbolicLink = "external_symbolic_link", missingSymbolicLinkTarget = "missing_symbolic_link_target"
            case excludedSymbolicLinkTarget = "excluded_symbolic_link_target"
            case projectNotFound = "project_not_found", invalidProject = "invalid_project"
            case missingReference = "missing_reference", unresolvedReference = "unresolved_reference"
            case unsupportedReference = "unsupported_reference", outsideRoot = "outside_root", excludedReference = "excluded_reference"
        }
        var path: String
        var reason: Reason
    }

    var algorithm = "SHA-256"
    var ruleVersion = "delivery-v4"
    var scope = "target_references"
    var status: Status
    var value: String?
    var files: [Entry]
    var issues: [Issue]
    var excludedDirectoryNames = Self.directoryExclusions.sorted()
    var excludedFileNames = Self.fileExclusions.sorted()

    static let directoryExclusions: Set<String> = [
        ".git", ".svn", ".hg", "xcuserdata"
    ]
    static let fileExclusions: Set<String> = [".git", ".DS_Store"]

    var fileCount: Int { files.count }

    // Encode null explicitly when fingerprint input cannot be completely read.
    enum CodingKeys: String, CodingKey {
        case algorithm, ruleVersion, scope, status, value, files, issues, fileCount
        case excludedDirectoryNames, excludedFileNames
    }
    init(status: Status, value: String?, files: [Entry], issues: [Issue]) {
        self.status = status; self.value = value; self.files = files; self.issues = issues
    }
    init(from decoder: Decoder) throws {
        let input = try decoder.container(keyedBy: CodingKeys.self)
        algorithm = try input.decode(String.self, forKey: .algorithm)
        ruleVersion = try input.decode(String.self, forKey: .ruleVersion)
        scope = try input.decode(String.self, forKey: .scope)
        status = try input.decode(Status.self, forKey: .status)
        value = try input.decodeIfPresent(String.self, forKey: .value)
        files = try input.decode([Entry].self, forKey: .files)
        issues = try input.decode([Issue].self, forKey: .issues)
        excludedDirectoryNames = try input.decode([String].self, forKey: .excludedDirectoryNames)
        excludedFileNames = try input.decode([String].self, forKey: .excludedFileNames)
    }
    func encode(to encoder: Encoder) throws {
        var output = encoder.container(keyedBy: CodingKeys.self)
        try output.encode(algorithm, forKey: .algorithm)
        try output.encode(ruleVersion, forKey: .ruleVersion)
        try output.encode(scope, forKey: .scope)
        try output.encode(status, forKey: .status)
        try output.encode(value, forKey: .value)
        try output.encode(files, forKey: .files)
        try output.encode(issues, forKey: .issues)
        try output.encode(fileCount, forKey: .fileCount)
        try output.encode(excludedDirectoryNames, forKey: .excludedDirectoryNames)
        try output.encode(excludedFileNames, forKey: .excludedFileNames)
    }

    static func capture(_ request: ScanRequest, operation: ScanOperation? = nil) throws -> Self {
        try operation?.checkpoint()
        operation?.update(L10n.text("fingerprint.progress.capture"), step: 1, totalSteps: 6)
        let inputs = try DeliveryFingerprintInputs(request, operation: operation)
        let root = inputs.root
        let fm = FileManager.default
        func relative(_ url: URL) -> String? {
            inputs.relative(url)
        }
        var entries: [Entry] = []
        var issues = inputs.issues
        var visited = Set<String>()
        func visit(_ url: URL, explicit: Bool) throws {
            try operation?.checkpoint()
            guard let path = relative(url.standardizedFileURL) else {
                issues.append(Issue(path: url.lastPathComponent, reason: .outsideRoot)); return
            }
            guard visited.insert(path).inserted else { return }
            do {
                let metadata = try url.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey])
                if fileExclusions.contains(url.lastPathComponent)
                    || (metadata.isDirectory == true && metadata.isSymbolicLink != true && directoryExclusions.contains(url.lastPathComponent)) {
                    if explicit { issues.append(Issue(path: path, reason: .excludedReference)) }
                    return
                }
                let resolved = ProjectContextBuilder.canonicalURL(url)
                if metadata.isSymbolicLink == true {
                    let destination = try fm.destinationOfSymbolicLink(atPath: url.path)
                    let data = Data(destination.utf8)
                    entries.append(Entry(path: path, kind: .symbolicLink, byteCount: UInt64(data.count), sha256: digest(data)))
                    guard !destination.hasPrefix("/"), let targetPath = relative(resolved) else {
                        issues.append(Issue(path: path, reason: .externalSymbolicLink)); return
                    }
                    guard fm.fileExists(atPath: resolved.path) else {
                        issues.append(Issue(path: path, reason: .missingSymbolicLinkTarget)); return
                    }
                    guard !excludes(targetPath) else {
                        issues.append(Issue(path: path, reason: .excludedSymbolicLinkTarget)); return
                    }
                    // Selected aliases also select their internal targets, even when
                    // those targets have no independent build-phase reference.
                    try visit(resolved, explicit: true)
                } else if relative(resolved) == nil {
                    issues.append(Issue(path: path, reason: .outsideRoot))
                } else if metadata.isDirectory == true {
                    do {
                        for child in try fm.contentsOfDirectory(at: url, includingPropertiesForKeys: nil).sorted(by: { $0.path < $1.path }) {
                            try visit(child, explicit: false)
                        }
                    } catch is CancellationError { throw CancellationError() }
                    catch { issues.append(Issue(path: path, reason: .unreadableDirectory)) }
                } else if metadata.isRegularFile == true {
                    entries.append(try readFile(url, path: path, operation: operation))
                } else { issues.append(Issue(path: path, reason: .unsupportedEntry)) }
            } catch is CancellationError { throw CancellationError() }
            catch let issue as ReadFailure { issues.append(Issue(path: path, reason: issue.reason)) }
            catch { issues.append(Issue(path: path, reason: fm.fileExists(atPath: url.path) ? .unreadableFile : .missingReference)) }
        }
        for path in inputs.paths.sorted() { try visit(root.appendingPathComponent(path), explicit: true) }
        entries.sort { $0.path.utf8.lexicographicallyPrecedes($1.path.utf8) }
        issues = sortedIssues(issues)
        try operation?.checkpoint()
        return Self(status: issues.isEmpty ? .complete : .incomplete,
            value: issues.isEmpty ? manifestDigest(entries) : nil, files: entries, issues: issues)
    }

    static func excludes(_ path: String) -> Bool {
        let parts = path.split(separator: "/").map(String.init)
        return parts.dropLast().contains(where: directoryExclusions.contains)
            || parts.last.map { fileExclusions.contains($0) || directoryExclusions.contains($0) } == true
    }
    private static func sortedIssues(_ issues: [Issue]) -> [Issue] {
        Set(issues).sorted {
            if $0.path != $1.path { return $0.path.utf8.lexicographicallyPrecedes($1.path.utf8) }
            return $0.reason.rawValue < $1.reason.rawValue
        }
    }
    static func digest(_ data: Data) -> String { hex(SHA256.hash(data: data)) }
    private static func hex(_ digest: SHA256.Digest) -> String { digest.map { String(format: "%02x", $0) }.joined() }

    /// Domain, count, then [kind, path length, path, byte count, 64 ASCII hash bytes].
    /// All integers are UInt64 big endian, kinds are one byte (file=0, link=1).
    static func manifestDigest(_ files: [Entry]) -> String {
        var hasher = SHA256()
        func integer(_ value: UInt64) {
            var bigEndian = value.bigEndian
            withUnsafeBytes(of: &bigEndian) { hasher.update(data: Data($0)) }
        }
        hasher.update(data: Data("iOS Code Check delivery-v4\0".utf8))
        integer(UInt64(files.count))
        for entry in files {
            hasher.update(data: Data([entry.kind == .file ? 0 : 1]))
            let path = Data(entry.path.utf8)
            integer(UInt64(path.count)); hasher.update(data: path)
            integer(entry.byteCount); hasher.update(data: Data(entry.sha256.utf8))
        }
        return hex(hasher.finalize())
    }

    private struct ReadFailure: Error { var reason: Issue.Reason }
    private static func readFile(_ url: URL, path: String, operation: ScanOperation?) throws -> Entry {
        // Do not follow a replaced symlink or block on a replaced FIFO/device.
        let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard descriptor >= 0 else { throw ReadFailure(reason: .unreadableFile) }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? handle.close() }
        var before = stat()
        guard fstat(descriptor, &before) == 0, before.st_mode & S_IFMT == S_IFREG else {
            throw ReadFailure(reason: .unsupportedEntry)
        }
        var hasher = SHA256()
        var count: UInt64 = 0
        while true {
            try operation?.checkpoint()
            guard let data = try handle.read(upToCount: 1024 * 1024), !data.isEmpty else { break }
            count += UInt64(data.count); hasher.update(data: data)
        }
        var after = stat()
        guard fstat(descriptor, &after) == 0, before.st_size >= 0, count == UInt64(before.st_size),
              before.st_size == after.st_size, before.st_ino == after.st_ino, before.st_dev == after.st_dev,
              before.st_mtimespec.tv_sec == after.st_mtimespec.tv_sec,
              before.st_mtimespec.tv_nsec == after.st_mtimespec.tv_nsec,
              before.st_ctimespec.tv_sec == after.st_ctimespec.tv_sec,
              before.st_ctimespec.tv_nsec == after.st_ctimespec.tv_nsec else {
            throw ReadFailure(reason: .fileChanged)
        }
        return Entry(path: path, kind: .file, byteCount: count, sha256: hex(hasher.finalize()))
    }
}

extension DeliveryFingerprint.Issue.Reason {
    var title: String {
        switch self {
        case .unreadableFile: return L10n.text("fingerprint.issue.unreadable_file")
        case .unreadableDirectory: return L10n.text("fingerprint.issue.unreadable_directory")
        case .unsupportedEntry: return L10n.text("fingerprint.issue.unsupported_entry")
        case .fileChanged: return L10n.text("fingerprint.issue.file_changed")
        case .externalSymbolicLink: return L10n.text("fingerprint.issue.external_symbolic_link")
        case .missingSymbolicLinkTarget: return L10n.text("fingerprint.issue.missing_symbolic_link_target")
        case .excludedSymbolicLinkTarget: return L10n.text("fingerprint.issue.excluded_symbolic_link_target")
        case .projectNotFound: return L10n.text("fingerprint.issue.project_not_found")
        case .invalidProject: return L10n.text("fingerprint.issue.invalid_project")
        case .missingReference: return L10n.text("fingerprint.issue.missing_reference")
        case .unresolvedReference: return L10n.text("fingerprint.issue.unresolved_reference")
        case .unsupportedReference: return L10n.text("fingerprint.issue.unsupported_reference")
        case .outsideRoot: return L10n.text("fingerprint.issue.outside_root")
        case .excludedReference: return L10n.text("fingerprint.issue.excluded_reference")
        }
    }
}
