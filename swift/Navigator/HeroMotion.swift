import SwiftUI

/// Gesture targets and the composition presented on screen have separate
/// clocks. An interrupted settle starts from the last displayed composition.
struct HeroFrame: Equatable {
    let weights: [Double]
    let offsets: [Double]
    let copyWeights: [Double]

    init(count: Int, selected: Int) {
        weights = (0..<count).map { $0 == selected ? 1 : 0 }
        offsets = Array(repeating: 0, count: count)
        copyWeights = weights
    }

    init(weights: [Double], offsets: [Double], copyWeights: [Double]? = nil) {
        self.weights = weights
        self.offsets = offsets
        self.copyWeights = copyWeights ?? weights
    }

    func artworkOpacity(at index: Int) -> Double {
        let weight = weights[index]
        return weight > 0 ? weight / weights.prefix(index + 1).reduce(0, +) : 0
    }

    func toward(_ index: Int, side: Double, fraction: Double) -> Self {
        let reenters = copyWeights[index] > 0 && offsets[index] * side < 0
        var nextWeights = weights.map { $0 * (1 - fraction) }
        nextWeights[index] += fraction
        var nextCopyWeights = copyWeights.map { $0 * (1 - fraction) }
        nextCopyWeights[index] += fraction
        let nextOffsets = offsets.indices.map { slide in
            let start = copyWeights[slide] > 0 ? offsets[slide] : slide == index ? side : -side
            let end = slide == index ? 0 : -side
            return start + (end - start) * fraction
        }
        guard reenters else { return Self(weights: nextWeights, offsets: nextOffsets, copyWeights: nextCopyWeights) }
        var copyOffsets = nextOffsets
        copyOffsets[index] = fraction < 0.2
            ? offsets[index] * (1 - fraction / 0.2)
            : side * (1 - (fraction - 0.2) / 0.8)
        nextCopyWeights[index] = fraction < 0.2
            ? copyWeights[index] * (1 - fraction / 0.2)
            : (fraction - 0.2) / 0.8
        // Only the copy re-enters. Artwork and dots keep the original mix.
        return Self(weights: nextWeights, offsets: copyOffsets, copyWeights: nextCopyWeights)
    }

    /// The rail mix under the finger. With `ready`, the blend uses only the
    /// nearest ready slide on each side, as `railWeights` does on mobile, so
    /// the artwork never waits for a slide that has not loaded. The dots pass
    /// no `ready` and stay under the finger.
    static func rail(count: Int, position: Double, ready: Set<Int>? = nil, fallback: Int = 0) -> Self {
        let lower = floor(position)
        let biased = lower + HeroMotion.magnetic(position - lower)
        var before = Int(floor(biased))
        var after = Int(ceil(biased))
        if let ready {
            while before >= 0, !ready.contains(before) { before -= 1 }
            while after < count, !ready.contains(after) { after += 1 }
        }
        let weights: [Double]
        if before < 0, after >= count {
            weights = Self(count: count, selected: fallback).weights
        } else if before < 0 || after >= count || before == after {
            weights = Self(count: count, selected: before < 0 ? after : before).weights
        } else {
            let fraction = (biased - Double(before)) / Double(after - before)
            weights = (0..<count).map { $0 == before ? 1 - fraction : $0 == after ? fraction : 0 }
        }
        let offsets = weights.enumerated().map { index, weight in
            (Double(index) < biased ? -1.0 : 1.0) * (1 - weight)
        }
        return Self(weights: weights, offsets: offsets)
    }
}

enum HeroMotion {
    static func magnetic(_ progress: Double) -> Double {
        let magnitude = abs(progress)
        guard magnitude > 0.2, magnitude < 0.8 else { return progress }
        let position = (magnitude - 0.2) / 0.6
        let envelope = sin(.pi * position)
        let nudge = -0.07 * sin(2 * .pi * position) * envelope * envelope
        return progress < 0 ? -(magnitude + nudge) : magnitude + nudge
    }

    static func drag(_ progress: Double) -> Double {
        let excess = abs(progress) - 0.72
        guard excess > 0 else { return magnetic(progress) }
        let resisted = 0.72 + excess / (1 + excess / 0.18)
        return magnetic(progress < 0 ? -resisted : resisted)
    }

    static func easeOut(_ progress: Double) -> Double {
        var low = 0.0
        var high = 1.0
        for _ in 0..<14 {
            let t = (low + high) / 2
            let inverse = 1 - t
            let x = 3 * inverse * inverse * t * 0.23 + 3 * inverse * t * t * 0.32 + t * t * t
            if x < progress { low = t } else { high = t }
        }
        return 1 - pow(1 - (low + high) / 2, 3)
    }

    static func direction(distance: Double, velocity: Double) -> Int {
        let projected = abs(distance) >= 0.33 ? distance : distance + velocity * 0.15
        if projected >= 0.33 { return 1 }
        if projected <= -0.33 { return -1 }
        return 0
    }
}

#if os(iOS)
import UIKit

/// Fail immediately on a vertical drag so the parent scroll view retains
/// its own pan, deceleration, and rubber band.
struct HeroHorizontalPan: UIGestureRecognizerRepresentable {
    let handle: (UIPanGestureRecognizer) -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let recognizer = UIPanGestureRecognizer()
        recognizer.maximumNumberOfTouches = 1
        recognizer.delegate = context.coordinator
        return recognizer
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
        handle(recognizer)
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let pan = gestureRecognizer as? UIPanGestureRecognizer else { return false }
            let velocity = pan.velocity(in: pan.view)
            return abs(velocity.x) > abs(velocity.y)
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            otherGestureRecognizer.view is UIScrollView
        }
    }
}

/// A single display link runs while the swipe is tracking or settling. UIKit
/// can report multiple touches between frames, but each loop presents at most
/// one capped step. No display link is retained at rest.
@MainActor
final class HeroFrameClock: NSObject {
    private var link: CADisplayLink?
    private var previous: CFTimeInterval?
    private var update: ((Double) -> Void)?

    func start(_ update: @escaping (Double) -> Void) {
        self.update = update
        guard link == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(tick))
        link.preferredFrameRateRange = .proMotion
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    func stop() {
        link?.invalidate()
        link = nil
        previous = nil
        update = nil
    }

    @objc private func tick(_ link: CADisplayLink) {
        let timestamp = link.timestamp
        guard let previous else { self.previous = timestamp; return }
        guard timestamp > previous else { return }
        self.previous = timestamp
        update?(min(timestamp - previous, 1.0 / 60))
    }
}

extension CAFrameRateRange {
    /// 120 frames a second where the screen has them.
    static let proMotion = CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)
}

/// Asks for the full 120 Hz while a page scrolls. Without it iPadOS may
/// settle on a lower rate when it thinks little is changing on screen.
@MainActor
final class ScrollRateBooster: NSObject {
    static let shared = ScrollRateBooster()
    private var link: CADisplayLink?

    var isOn = false {
        didSet {
            guard oldValue != isOn else { return }
            link?.invalidate()
            link = nil
            guard isOn else { return }
            let link = CADisplayLink(target: self, selector: #selector(tick))
            link.preferredFrameRateRange = .proMotion
            link.add(to: .main, forMode: .common)
            self.link = link
        }
    }

    @objc private func tick(_ link: CADisplayLink) {}
}
#endif
