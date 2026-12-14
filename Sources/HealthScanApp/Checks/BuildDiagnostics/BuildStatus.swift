import Foundation

enum BuildStatus: String, LocalizedReportValue {
    case notStarted = "build.status.not_started"
    case succeeded = "build.status.succeeded"
    case failed = "build.status.failed"
    case compilationFailed = "build.status.compilation_failed"
    case cancelled = "build_log.status.cancelled"
    case unknownEnd = "build_log.status.unknown_end"
    case unfinished = "scanner.status.unfinished"

    var isFailure: Bool { self == .failed || self == .compilationFailed }
}

enum BuildParsingStatus: String, LocalizedReportValue {
    case pending = "build.result.pending"
    case logComplete = "build_log.parsing.complete"
    case logPartial = "build_log.parsing.partial"
    case buildComplete = "xcode.parsing.complete"
    case buildPartial = "xcode.parsing.partial"
    case unfinished = "scanner.statistics.unfinished"
}

enum TargetBuildStatus: String, Codable, Hashable {
    case succeeded, failed, unavailable

    var title: String {
        switch self {
        case .succeeded: return L10n.text("build_view.coverage.succeeded")
        case .failed: return L10n.text("build_view.coverage.failed")
        case .unavailable: return L10n.text("build_view.coverage.unavailable")
        }
    }
}
