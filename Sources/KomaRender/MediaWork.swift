import Foundation

/// 同期的な AVAssetReader の待ちで Swift の協調スレッドを使い切ると、読取りに必要な
/// ほかの Task が再開できない。重いデコード・保存は専用のキューで同時数を制限する。
/// キュー内では別の MediaWork を待たず、ひとつの入出力だけを完結させる。
enum MediaWork {
    private static let queue: OperationQueue = {
        let q = OperationQueue()
        q.name = "Koma.MediaWork"; q.qualityOfService = .userInitiated
        q.maxConcurrentOperationCount = 3
        return q
    }()

    final class Cancellation: @unchecked Sendable {
        private let lock = NSLock()
        private var stopped = false
        func check() throws {
            if lock.withLock({ stopped }) { throw CancellationError() }
        }
        fileprivate func cancel() { lock.withLock { stopped = true } }
    }

    static func perform<T: Sendable>(_ work: @escaping @Sendable (Cancellation) throws -> T) async throws -> T {
        try Task.checkCancellation()
        let flag = Cancellation()
        return try await withTaskCancellationHandler {
            let result: Result<T, Error> = await withCheckedContinuation { c in
                queue.addOperation {
                    c.resume(returning: Result {
                        try flag.check()
                        return try autoreleasepool { try work(flag) }
                    })
                }
            }
            return try result.get()
        } onCancel: { flag.cancel() }
    }
}
