import Foundation
import Testing
@testable import NavigatorKit

struct TaskDeadlineTests {
    @Test func returnsAtTheLimitWhileTheTaskKeepsRunning() async {
        let slow = Task<Int, Never> {
            try? await Task.sleep(for: .seconds(2))
            return 7
        }
        let started = ContinuousClock.now
        let value = await TaskDeadline.value(of: slow, within: .milliseconds(100))
        let waited = ContinuousClock.now - started
        #expect(value == nil)
        #expect(waited < .seconds(1))
        // the task was not cancelled: it still answers.
        #expect(await slow.value == 7)
    }

    @Test func returnsTheValueWhenTheTaskFinishesFirst() async {
        let quick = Task<Int, Never> { 3 }
        #expect(await TaskDeadline.value(of: quick, within: .seconds(5)) == 3)
        let done = Task<Void, Never> {}
        #expect(await TaskDeadline.wait(for: done, within: .seconds(5)))
    }

    @Test func callerCancellationEndsTheWait() async {
        let slow = Task<Void, Never> { try? await Task.sleep(for: .seconds(5)) }
        let waiter = Task { await TaskDeadline.wait(for: slow, within: .seconds(5)) }
        try? await Task.sleep(for: .milliseconds(50))
        let started = ContinuousClock.now
        waiter.cancel()
        #expect(await waiter.value == false)
        #expect(ContinuousClock.now - started < .seconds(1))
        slow.cancel()
    }
}
