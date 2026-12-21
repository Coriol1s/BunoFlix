import Synchronization

/// Waits for a task with a time limit, without stopping the task.
///
/// Racing `await task.value` against a sleep in a task group does not
/// work: awaiting a task's value ignores cancellation, and a group only
/// returns once every child has finished, so the group still waits for the
/// whole task. These helpers return at the limit and leave the task
/// running, so its result still lands in whatever cache it fills.
public enum TaskDeadline {
    /// The task's value, or nil when `limit` passes first or the caller is
    /// cancelled.
    public static func value<T: Sendable>(of task: Task<T, Never>, within limit: Duration) async -> T? {
        let gate = Gate<T>()
        let sleeper = Task {
            try? await Task.sleep(for: limit)
            gate.finish(nil)
        }
        Task {
            let value = await task.value
            gate.finish(value)
            sleeper.cancel()
        }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { gate.wait($0) }
        } onCancel: {
            gate.finish(nil)
        }
    }

    /// Waits for the task, at most `limit`. Returns true when it finished in time.
    @discardableResult
    public static func wait(for task: Task<Void, Never>, within limit: Duration) async -> Bool {
        await value(of: task, within: limit) != nil
    }

    /// Hands the first answer to the waiter, once, whichever side arrives first.
    private final class Gate<T: Sendable>: Sendable {
        private struct State {
            var waiter: CheckedContinuation<T?, Never>?
            var answer: T??
        }

        private let state = Mutex(State())

        func wait(_ continuation: CheckedContinuation<T?, Never>) {
            let answer: T?? = state.withLock { state in
                if let answer = state.answer { return answer }
                state.waiter = continuation
                return nil
            }
            if let answer { continuation.resume(returning: answer) }
        }

        func finish(_ value: T?) {
            let waiter: CheckedContinuation<T?, Never>? = state.withLock { state in
                guard state.answer == nil else { return nil }
                state.answer = .some(value)
                defer { state.waiter = nil }
                return state.waiter
            }
            waiter?.resume(returning: value)
        }
    }
}
