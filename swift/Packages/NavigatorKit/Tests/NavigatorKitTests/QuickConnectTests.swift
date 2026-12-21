import Foundation
@testable import NavigatorKit
import Testing

struct QuickConnectCodeTests {
    @Test func normalizedCodeKeepsSixDigits() {
        #expect(QuickConnect.normalizedCode(" 123 456 ") == "123456")
        #expect(QuickConnect.normalizedCode("12-34-56-78") == "123456")
        #expect(QuickConnect.normalizedCode("abc") == "")
        // Full-width and other non-ASCII digits drop out.
        #expect(QuickConnect.normalizedCode("１２3") == "3")
    }

    @Test func completeOnlyWithSixDigits() {
        #expect(QuickConnect.isComplete("123456"))
        #expect(QuickConnect.isComplete("123 456"))
        #expect(!QuickConnect.isComplete("12345"))
    }

    @Test func spokenCodeSpacesEachDigit() {
        #expect(QuickConnect.spokenCode("042195") == "0 4 2 1 9 5")
    }

    @Test func stateFollowsTheAuthenticatedFlag() {
        #expect(QuickConnectState(authenticated: true) == .approved)
        #expect(QuickConnectState(authenticated: false) == .waiting)
        #expect(QuickConnectState(authenticated: nil) == .waiting)
    }
}

struct QuickConnectErrorTests {
    @Test func statusMapsPerStep() {
        #expect(QuickConnectError.forStatus(401, at: .initiate) == .disabled)
        #expect(QuickConnectError.forStatus(404, at: .poll) == .expired)
        #expect(QuickConnectError.forStatus(401, at: .poll) == .disabled)
        #expect(QuickConnectError.forStatus(400, at: .authenticate) == .expired)
        #expect(QuickConnectError.forStatus(404, at: .authenticate) == .expired)
        #expect(QuickConnectError.forStatus(404, at: .authorize) == .unknownCode)
        #expect(QuickConnectError.forStatus(401, at: .authorize) == .disabled)
        #expect(QuickConnectError.forStatus(403, at: .authorize) == .notAllowed)
        #expect(QuickConnectError.forStatus(503, at: .poll) == .unreachable)
        #expect(QuickConnectError.forStatus(418, at: .initiate) == .rejected)
    }

    @Test func transportFailuresAreUnreachable() {
        #expect(QuickConnectError.forTransport(URLError(.notConnectedToInternet)) == .unreachable)
        #expect(QuickConnectError.forTransport(URLError(.timedOut)) == .unreachable)
        #expect(QuickConnectError.forTransport(CocoaError(.fileNoSuchFile)) == nil)
    }

    @Test func everyErrorHasPlainCopy() {
        let all: [QuickConnectError] = [.disabled, .expired, .unknownCode, .notAllowed, .incompleteCode, .rejected, .unreachable]
        for error in all {
            let text = try! #require(error.errorDescription)
            #expect(!text.isEmpty)
            #expect(!text.contains("\u{2014}"))
            #expect(text.hasSuffix("."))
        }
    }
}

/// Counts calls across the polling closures.
private actor Counter {
    var value = 0
    var sleeps: [Duration] = []
    func next() -> Int {
        value += 1
        return value
    }

    func slept(_ duration: Duration) {
        sleeps.append(duration)
    }
}

struct QuickConnectPollingTests {
    let polling = QuickConnectPolling(interval: .seconds(4), maxConsecutiveFailures: 3, lifetime: .seconds(20))

    @Test func standardPollsEveryOneAndAHalfSecondsForTenMinutes() {
        #expect(QuickConnectPolling.standard.interval == .milliseconds(1500))
        #expect(QuickConnectPolling.standard.maxAttempts == 400)
        #expect(QuickConnectPolling.standard.maxConsecutiveFailures == 8)
    }

    @Test func returnsOnceApproved() async throws {
        let counter = Counter()
        try await polling.waitForApproval(sleep: { await counter.slept($0) }) {
            await counter.next() >= 3 ? .approved : .waiting
        }
        #expect(await counter.value == 3)
        #expect(await counter.sleeps == [.seconds(4), .seconds(4), .seconds(4)])
    }

    @Test func expiresWhenTheLifetimeRunsOut() async {
        let counter = Counter()
        await #expect(throws: QuickConnectError.expired) {
            try await polling.waitForApproval(sleep: { _ in }) {
                _ = await counter.next()
                return .waiting
            }
        }
        #expect(await counter.value == 5)
    }

    @Test func retriesNetworkFailuresThenGivesUp() async {
        let counter = Counter()
        await #expect(throws: QuickConnectError.unreachable) {
            try await polling.waitForApproval(sleep: { _ in }) {
                _ = await counter.next()
                throw QuickConnectError.unreachable
            }
        }
        #expect(await counter.value == 3)
    }

    @Test func aSuccessResetsTheFailureCount() async throws {
        let counter = Counter()
        // Fails, fails, waits, fails, fails, then approves: never three in a row.
        try await polling.waitForApproval(sleep: { _ in }) {
            switch await counter.next() {
            case 1, 2, 4: throw QuickConnectError.unreachable
            case 3: return .waiting
            default: return .approved
            }
        }
        #expect(await counter.value == 5)
    }

    @Test func expiredCodeStopsAtOnce() async {
        let counter = Counter()
        await #expect(throws: QuickConnectError.expired) {
            try await polling.waitForApproval(sleep: { _ in }) {
                _ = await counter.next()
                throw QuickConnectError.expired
            }
        }
        #expect(await counter.value == 1)
    }

    @Test func cancellationStopsPolling() async {
        let counter = Counter()
        let task = Task {
            try await QuickConnectPolling.standard.waitForApproval {
                _ = await counter.next()
                return .waiting
            }
        }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(await counter.value == 0)
    }
}

/// Runs against Jellyfin's public demo server, which has Quick Connect on.
/// Opt in with `NAVIGATOR_LIVE_DEMO=1 swift test`. It only asks for a code
/// and checks that it is waiting; nothing approves it.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["NAVIGATOR_LIVE_DEMO"] == "1"))
struct DemoQuickConnectTests {
    let info = JellyfinService.ClientInfo(name: "Navigator", version: "0.1.0", deviceName: "swift test")

    @Test func initiateReturnsAWaitingCode() async throws {
        let server = try await JellyfinService.resolveServer(address: "demo.jellyfin.org/stable", deviceID: "navigator-swift-test-qc", clientInfo: info)
        guard await JellyfinService.isQuickConnectEnabled(on: server, deviceID: "navigator-swift-test-qc", clientInfo: info) else {
            print("Quick Connect is off on the demo server; skipping.")
            return
        }
        let code = try await JellyfinService.initiateQuickConnect(on: server, deviceID: "navigator-swift-test-qc", clientInfo: info)
        #expect(QuickConnect.isComplete(code.code))
        let state = try await JellyfinService.quickConnectState(code, on: server, deviceID: "navigator-swift-test-qc", clientInfo: info)
        #expect(state == .waiting)

        let unknown = QuickConnectCode(code: "000000", secret: "not-a-secret")
        await #expect(throws: QuickConnectError.expired) {
            _ = try await JellyfinService.quickConnectState(unknown, on: server, deviceID: "navigator-swift-test-qc", clientInfo: info)
        }
    }
}
