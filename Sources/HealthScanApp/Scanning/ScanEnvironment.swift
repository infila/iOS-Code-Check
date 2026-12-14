import Foundation
import Combine

struct ScanEnvironmentInfo: Equatable, Sendable {
    static let mobileSDKs = [("iphoneos", "iOS / iPadOS"), ("appletvos", "tvOS"),
                             ("watchos", "watchOS"), ("xros", "visionOS")]
    var xcodeVersion: String
    var sdkVersions: [String: String]

    var versionSummary: String {
        ([L10n.format("environment.xcode_version", xcodeVersion)] + Self.mobileSDKs.compactMap { sdk, name in
            sdkVersions[sdk].map { L10n.format("environment.sdk_version", name, $0) }
        }).joined(separator: " · ")
    }

    func warnings(on date: String = SubmissionScanner.day(Date())) -> [String] {
        var warnings: [String] = []
        // The announcement gives a month, not an April 1 deadline.
        let nextRule = date >= "2027-05"
        let requiredSDK = nextRule ? 27 : 26
        func major(_ value: String) -> Int? {
            let parts = value.split(separator: ".", omittingEmptySubsequences: false)
            guard !parts.isEmpty, parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy { $0.isASCII && $0.isNumber } }) else { return nil }
            return Int(parts[0])
        }
        if let version = major(xcodeVersion) {
            if version < 26 { warnings.append(L10n.text("environment.old_xcode")) }
        } else { warnings.append(L10n.text("environment.unknown_xcode_version")) }
        for (sdk, name) in Self.mobileSDKs {
            // Optional platform SDKs are checked when installed; iOS is required by preflight.
            guard let raw = sdkVersions[sdk] else {
                if sdk == "iphoneos" { warnings.append(L10n.format("environment.unknown_sdk_version", name)) }
                continue
            }
            guard let version = major(raw) else {
                warnings.append(L10n.format("environment.unknown_sdk_version", name)); continue
            }
            if version < requiredSDK {
                warnings.append(L10n.format("environment.old_sdk", name, String(requiredSDK)))
            } else if !nextRule && version < 27 {
                warnings.append(L10n.format(date.hasPrefix("2027-04")
                    ? "environment.april_sdk" : "environment.upcoming_sdk", name))
            }
        }
        return warnings
    }
}

/// Startup readiness is separate from scan progress and never produces a report.
@MainActor
final class ScanEnvironment: ObservableObject {
    enum State: Equatable {
        case unchecked, checking, ready, unavailable(String)
    }

    @Published private(set) var state: State = .unchecked
    @Published private(set) var info: ScanEnvironmentInfo?
    private let inspect: @Sendable (ScanOperation) throws -> ScanEnvironmentInfo

    init(inspect: @escaping @Sendable (ScanOperation) throws -> ScanEnvironmentInfo = {
        try XcodeBuildRunner().checkEnvironment(operation: $0)
    }) {
        self.inspect = inspect
    }

    var isReady: Bool { state == .ready }
    var isChecking: Bool { state == .unchecked || state == .checking }
    var failureReason: String? {
        if case .unavailable(let reason) = state { return reason }
        return nil
    }

    func checkIfNeeded() async {
        guard state == .unchecked else { return }
        await check()
    }

    func check() async {
        guard state != .checking else { return }
        state = .checking
        info = nil
        let operation = ScanOperation()
        let inspect = self.inspect
        let worker = Task.detached(priority: .userInitiated) {
            let info = try inspect(operation)
            try operation.checkpoint()
            return info
        }
        await withTaskCancellationHandler {
            do {
                let info = try await worker.value
                try Task.checkCancellation()
                self.info = info
                state = .ready
            } catch is CancellationError {
                state = .unchecked
            } catch {
                state = .unavailable(error.localizedDescription)
            }
        } onCancel: {
            operation.cancel()
        }
    }
}
