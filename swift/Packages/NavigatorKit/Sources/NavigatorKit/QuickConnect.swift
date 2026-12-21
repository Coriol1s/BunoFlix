import Foundation

/// Jellyfin Quick Connect rules that do not touch the network: code
/// formatting, the polling schedule and how server answers turn into errors.
/// `JellyfinService+QuickConnect.swift` makes the calls.
public enum QuickConnect {
    /// Jellyfin codes are six digits.
    public static let codeLength = 6

    /// The digits of what the user typed, at most six. Spaces, dashes and
    /// other characters drop out, so a pasted "123 456" still works.
    public static func normalizedCode(_ input: String) -> String {
        String(input.filter { $0.isASCII && $0.isWholeNumber }.prefix(codeLength))
    }

    /// True when the input holds a whole code.
    public static func isComplete(_ input: String) -> Bool {
        normalizedCode(input).count == codeLength
    }

    /// The code with a space between digits, so VoiceOver reads "1 2 3"
    /// instead of "one hundred twenty-three".
    public static func spokenCode(_ code: String) -> String {
        code.map(String.init).joined(separator: " ")
    }
}

/// A code the server issued to this device, with the secret that tracks it.
public struct QuickConnectCode: Equatable, Sendable {
    /// The six digits the user enters on a signed-in device.
    public var code: String
    /// The private value this device polls with. Never shown.
    public var secret: String

    public init(code: String, secret: String) {
        self.code = code
        self.secret = secret
    }
}

/// Where a waiting Quick Connect request stands.
public enum QuickConnectState: Equatable, Sendable {
    /// No signed-in device has approved the code yet.
    case waiting
    /// A signed-in device approved the code. Authenticate next.
    case approved

    /// The state from the server's `Authenticated` flag.
    public init(authenticated: Bool?) {
        self = authenticated == true ? .approved : .waiting
    }
}

/// What can go wrong with Quick Connect, in words a person can act on.
public enum QuickConnectError: LocalizedError, Equatable, Sendable {
    /// The server has Quick Connect turned off.
    case disabled
    /// The server no longer knows the code: it expired or was used.
    case expired
    /// No device is waiting with that code (when you authorize a device).
    case unknownCode
    /// The signed-in account may not authorize that request.
    case notAllowed
    /// The code is not six digits.
    case incompleteCode
    /// The server answered in a way Navigator did not expect.
    case rejected
    /// The server could not be reached.
    case unreachable

    public var errorDescription: String? {
        switch self {
        case .disabled: "Quick Connect is turned off on this server."
        case .expired: "This code expired. Get a new code to try again."
        case .unknownCode: "No device is waiting with that code. Check the code and try again."
        case .notAllowed: "Your account cannot authorize that device. Ask a server administrator for access."
        case .incompleteCode: "Enter the 6-digit code."
        case .rejected: "The server did not accept the request. Try again."
        case .unreachable: "Navigator could not reach the server. Check your connection and try again."
        }
    }

    /// The step a server answer belongs to. The same status means different
    /// things at each step.
    public enum Step: Sendable {
        case initiate
        case poll
        case authenticate
        case authorize
    }

    /// The error for an HTTP status the server returned at a step.
    public static func forStatus(_ status: Int, at step: Step) -> QuickConnectError {
        switch (step, status) {
        // Initiate answers 401 when Quick Connect is off.
        case (.initiate, 401), (.initiate, 403): .disabled
        // The secret is unknown: the request expired or was already used.
        case (.poll, 404), (.authenticate, 404): .expired
        case (.poll, 401), (.poll, 403): .disabled
        // Authenticate answers 400 or 401 when the request is not approved
        // or no longer valid.
        case (.authenticate, 400), (.authenticate, 401), (.authenticate, 403): .expired
        case (.authorize, 404): .unknownCode
        case (.authorize, 401): .disabled
        case (.authorize, 403): .notAllowed
        case (_, 500...): .unreachable
        default: .rejected
        }
    }

    /// The error for a transport failure, such as no network or a timeout.
    public static func forTransport(_ error: Error) -> QuickConnectError? {
        if error is URLError { return .unreachable }
        let nsError = error as NSError
        return nsError.domain == NSURLErrorDomain ? .unreachable : nil
    }
}

/// How often and how long to poll for approval.
public struct QuickConnectPolling: Sendable {
    /// The wait between two state checks.
    public var interval: Duration
    /// Network failures in a row before polling gives up.
    public var maxConsecutiveFailures: Int
    /// How long a code lives. Jellyfin drops a request after 10 minutes.
    public var lifetime: Duration

    /// A check every 1.5 seconds, so approval lands within about the time
    /// the drawer takes to close. Each check is one small request. Eight
    /// failures in a row (about 12 seconds) ride out a brief network drop.
    public static let standard = QuickConnectPolling(interval: .milliseconds(1500), maxConsecutiveFailures: 8, lifetime: .seconds(600))

    public init(interval: Duration, maxConsecutiveFailures: Int, lifetime: Duration) {
        self.interval = interval
        self.maxConsecutiveFailures = maxConsecutiveFailures
        self.lifetime = lifetime
    }

    /// The number of checks that fit in the lifetime, at least one.
    public var maxAttempts: Int {
        max(1, Int(lifetime / interval))
    }

    /// Checks the state until a device approves the code. Waits `interval`
    /// before each check. A network failure is retried until
    /// `maxConsecutiveFailures` happen in a row; any other error ends the
    /// wait at once. Throws `CancellationError` when the task is cancelled
    /// (the view went away or the user cancelled), and `.expired` when the
    /// lifetime runs out.
    public func waitForApproval(
        sleep: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        check: @Sendable () async throws -> QuickConnectState
    ) async throws {
        var failures = 0
        for _ in 0..<maxAttempts {
            try await sleep(interval)
            try Task.checkCancellation()
            do {
                if try await check() == .approved { return }
                failures = 0
            } catch let error as QuickConnectError where error == .unreachable {
                failures += 1
                if failures >= maxConsecutiveFailures { throw error }
            }
        }
        throw QuickConnectError.expired
    }
}
