import Foundation
import os

/// Return an authorized follow-up only for validated Concertino calls.
/// The provider stays isolated and never executes the calls itself.
public typealias GroupHostLookup = @Sendable (_ output: String) async throws -> String?

/// The CLI does its sign-in and permission handshake before requesting the
/// next post. Its blocking protocol always runs on a GCD worker. The app can
/// then commit the messages that arrived during startup on its own executor.
enum GroupHostInput {
    typealias Prepare = @Sendable () async throws -> String

    static func run(prepare: @escaping Prepare,
                    operation: @escaping @Sendable (Progress, () throws -> String) throws -> String) async throws -> String {
        try Task.checkCancellation()
        let cancellation = Progress(totalUnitCount: 1)
        let answer: String = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    continuation.resume(with: Result {
                        try operation(cancellation) { try wait(cancellation, prepare) }
                    })
                }
            }
        } onCancel: { cancellation.cancel() }
        try Task.checkCancellation()
        return answer
    }

    /// Bridge to the app's executor only from the blocking protocol worker.
    static func wait<T: Sendable>(_ cancellation: Progress, _ operation: @escaping @Sendable () async throws -> T) throws -> T {
        guard !cancellation.isCancelled else { throw CancellationError() }
        let result = OSAllocatedUnfairLock<Result<T, Error>?>(initialState: nil)
        let ready = DispatchSemaphore(value: 0)
        let task = Task {
            defer { ready.signal() }
            do {
                let value = try await operation()
                result.withLock { $0 = .success(value) }
            } catch { result.withLock { $0 = .failure(error) } }
        }
        while ready.wait(timeout: .now() + .milliseconds(50)) == .timedOut {
            if cancellation.isCancelled { task.cancel() }
        }
        guard !cancellation.isCancelled, let value = result.withLock({ $0 }) else { throw CancellationError() }
        return try value.get()
    }
}
