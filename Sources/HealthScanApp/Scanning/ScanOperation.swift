import Foundation

struct ScanOperationProgress: Sendable, Equatable {
    var sequence: UInt64
    var stage: String
    var step: Int
    var totalSteps: Int
    var detail: String
    var channel: String = "scan"

    /// Completed stages, not elapsed-time or byte-based overall progress.
    var fraction: Double { Double(max(0, min(step - 1, totalSteps))) / Double(max(1, totalSteps)) }
}

/// Shared by one worker and its UI owner. Cancellation is checked cooperatively;
/// callbacks never run while the lock is held and cannot modify scan inputs.
final class ScanOperation: @unchecked Sendable {
    private let parent: ScanOperation?
    private let lock = NSLock()
    private var cancelled = false
    private var sequence: UInt64 = 0
    private let onProgress: @Sendable (ScanOperationProgress) -> Void

    init(parent: ScanOperation? = nil, onProgress: @escaping @Sendable (ScanOperationProgress) -> Void = { _ in }) {
        self.parent = parent
        self.onProgress = onProgress
    }
    func child(channel: String) -> ScanOperation {
        ScanOperation(parent: self) { [weak self] value in
            self?.update(value.stage, step: value.step, totalSteps: value.totalSteps, detail: value.detail, channel: channel)
        }
    }
    func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }
    func checkpoint() throws {
        try parent?.checkpoint()
        lock.lock()
        let shouldCancel = cancelled
        lock.unlock()
        if shouldCancel { throw CancellationError() }
    }
    func update(_ stage: String, step: Int, totalSteps: Int, detail: String = "", channel: String = "scan") {
        if let parent, (try? parent.checkpoint()) == nil { return }
        lock.lock()
        guard !cancelled else { lock.unlock(); return }
        sequence += 1
        let progress = ScanOperationProgress(sequence: sequence, stage: stage,
            step: step, totalSteps: totalSteps, detail: detail, channel: channel)
        lock.unlock()
        onProgress(progress)
    }
}

enum ScanInputError: LocalizedError {
    case invalidDirectory
    case unreadableDirectory
    case invalidWorkspace
    var errorDescription: String? {
        switch self {
        case .invalidDirectory: return L10n.text("operation.error.invalid_directory")
        case .unreadableDirectory: return L10n.text("operation.error.unreadable_directory")
        case .invalidWorkspace: return L10n.text("operation.error.invalid_workspace")
        }
    }
}
