import Foundation

/// Runs blocking picture work (Core Image, Vision, large drawings) on its own
/// threads.
///
/// Swift's async code shares a small pool, one thread per core. Core Image
/// and Vision hold their thread while they wait for work of their own, so a
/// screenful of them could take the whole pool, and then nothing async could
/// finish: no request, no picture, until the app restarted.
enum HeavyWork {
    private static let drawing = queue("draw", width: 3)
    private static let vision = queue("vision", width: 1)
    private static let scanning = queue("scan", width: 2)

    private static func queue(_ name: String, width: Int) -> OperationQueue {
        let queue = OperationQueue()
        queue.name = "com.coriolis.bunoflix.\(name)"
        queue.maxConcurrentOperationCount = width
        queue.qualityOfService = .userInitiated
        return queue
    }

    private static func run<T: Sendable>(on queue: OperationQueue, _ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            queue.addOperation { continuation.resume(returning: autoreleasepool { work() }) }
        }
    }

    /// Blurs and flattened cards.
    static func draw<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T { await run(on: drawing, work) }
    /// Finding the subject of a picture. One at a time.
    static func look<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T { await run(on: vision, work) }
    /// Going through a film's preview images for Ask Buno.
    static func scan<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T { await run(on: scanning, work) }
}

/// Notes when async work stops running while the app is open, for Personal
/// Tools > Health. It cannot free a blocked pool, but it tells that apart from
/// a network problem.
final class StallMonitor: @unchecked Sendable {
    static let shared = StallMonitor()
    private static let key = "bunoflix.diagnostics.lastStall"

    private let queue = DispatchQueue(label: "com.coriolis.bunoflix.stall")
    private let lock = NSLock()
    private var answered = Date()
    private var activeSince: Date?
    private var reported = false
    private var timer: DispatchSourceTimer?

    var lastStall: Date? { UserDefaults.standard.object(forKey: Self.key) as? Date }

    func setActive(_ active: Bool) {
        lock.withLock {
            activeSince = active ? Date() : nil
            answered = Date()
            reported = false
        }
        queue.async { [self] in
            guard timer == nil else { return }
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now() + 5, repeating: 5)
            timer.setEventHandler { [weak self] in self?.check() }
            timer.resume()
            self.timer = timer
        }
    }

    private func check() {
        let stuck: Bool = lock.withLock {
            guard let activeSince, Date().timeIntervalSince(activeSince) > 20 else { return false }
            guard Date().timeIntervalSince(answered) > 15, !reported else { return false }
            reported = true
            return true
        }
        if stuck { UserDefaults.standard.set(Date(), forKey: Self.key) }
        Task.detached(priority: .userInitiated) { [self] in
            lock.withLock {
                answered = Date()
                reported = false
            }
        }
    }
}
