import NavigatorKit
import SwiftUI
#if os(iOS)
import CoreHaptics
import UIKit
#endif

// parity: settings.haptics
/// Plays haptics for committed actions, and only while the Haptic feedback
/// setting is on. Read it from the environment:
///
///     @Environment(HapticsService.self) private var haptics
///     Button { haptics.play(.selection); ... }
///
/// The feedback kinds and their iOS generators live in NavigatorKit
/// (`HapticFeedback`). tvOS has no haptics; every call is a no-op there.
@MainActor
@Observable
final class HapticsService {
    @ObservationIgnored private let settings: AppSettings
    #if os(iOS)
    @ObservationIgnored private let selection = UISelectionFeedbackGenerator()
    @ObservationIgnored private let light = UIImpactFeedbackGenerator(style: .light)
    @ObservationIgnored private let soft = UIImpactFeedbackGenerator(style: .soft)
    @ObservationIgnored private let rigid = UIImpactFeedbackGenerator(style: .rigid)
    @ObservationIgnored private let notification = UINotificationFeedbackGenerator()
    @ObservationIgnored private let medium = UIImpactFeedbackGenerator(style: .medium)
    @ObservationIgnored private let heavy = UIImpactFeedbackGenerator(style: .heavy)
    // made on first use: most people never open Ask Navigator, and a
    // device without a taptic engine must not build an engine at all
    @ObservationIgnored private var summonEngine: CHHapticEngine?
    #endif

    init(settings: AppSettings) {
        self.settings = settings
    }

    /// Whether the Haptic feedback setting is on, for callers that own a
    /// generator of their own.
    var isEnabled: Bool { settings.hapticsEnabled }

    func play(_ feedback: HapticFeedback) {
        #if os(iOS)
        switch feedback.effect(enabled: settings.hapticsEnabled) {
        case .selection: selection.selectionChanged()
        case .lightImpact: light.impactOccurred()
        case .softImpact: soft.impactOccurred()
        case .rigidImpact: rigid.impactOccurred()
        case .success: notification.notificationOccurred(.success)
        case .mediumImpact: medium.impactOccurred()
        // a deletion should land, but full strength on a heavy impact is harsh
        case .heavyImpact: heavy.impactOccurred(intensity: 0.8)
        case .error: notification.notificationOccurred(.error)
        // the system switch plays a firm tick going on and a lighter one
        // going off, so on is rigid and off is soft at a lower intensity
        case .toggleOn: rigid.impactOccurred(intensity: 0.7)
        case .toggleOff: soft.impactOccurred(intensity: 0.5)
        case .summon: playSummon()
        // the picker wheel's tick: the system's own detent, made to repeat
        // many times a second without blurring into a buzz, as reply
        // pieces can. an impact at low intensity reads as a dull bump
        // instead, and can fade out on older taptic engines
        case .tick: selection.selectionChanged()
        case nil: break
        }
        #endif
    }

    /// Wakes the generator ahead of a gesture that will likely fire, such as
    /// a finger landing on the hero rail.
    func prepare(_ feedback: HapticFeedback) {
        #if os(iOS)
        switch feedback.effect(enabled: settings.hapticsEnabled) {
        case .selection, .tick: selection.prepare()
        case .lightImpact: light.prepare()
        case .softImpact: soft.prepare()
        case .rigidImpact: rigid.prepare()
        case .success, .error: notification.prepare()
        case .mediumImpact: medium.prepare()
        case .heavyImpact: heavy.prepare()
        case .toggleOn: rigid.prepare()
        case .toggleOff: soft.prepare()
        case .summon: startSummonEngine()
        case nil: break
        }
        #endif
    }

    #if os(iOS)
    // a 150 ms quick rise, then a crisp tick 40 ms after it ends, the same
    // shape as the android pattern so both phones feel summoned alike
    private func playSummon() {
        guard let engine = startSummonEngine(),
              let pattern = try? CHHapticPattern(events: Self.summonEvents, parameterCurves: Self.summonCurves),
              let player = try? engine.makePlayer(with: pattern),
              (try? player.start(atTime: CHHapticTimeImmediate)) != nil
        else {
            // no engine, or it failed: a soft bump still marks the moment
            soft.impactOccurred()
            return
        }
    }

    @discardableResult
    private func startSummonEngine() -> CHHapticEngine? {
        if summonEngine == nil {
            guard CHHapticEngine.capabilitiesForHardware().supportsHaptics,
                  let engine = try? CHHapticEngine()
            else { return nil }
            // haptics only, so the pattern never opens an audio session
            engine.playsHapticsOnly = true
            // the engine sleeps when idle and wakes on the next start
            engine.isAutoShutdownEnabled = true
            // the system stops the engine after an interruption; start it
            // again so the next summon still plays
            engine.resetHandler = { [weak engine] in
                try? engine?.start()
            }
            summonEngine = engine
        }
        do {
            try summonEngine?.start()
            return summonEngine
        } catch {
            // drop the broken engine so the next summon builds a fresh one
            summonEngine = nil
            return nil
        }
    }

    private static let summonEvents: [CHHapticEvent] = [
        CHHapticEvent(
            eventType: .hapticContinuous,
            parameters: [
                CHHapticEventParameter(parameterID: .hapticIntensity, value: 1),
                CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.15),
            ],
            relativeTime: 0,
            duration: 0.15
        ),
        CHHapticEvent(
            eventType: .hapticTransient,
            parameters: [
                CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.8),
                CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.6),
            ],
            relativeTime: 0.19
        ),
    ]

    // the swell's strength rises from a whisper to a firm press. the curve
    // scales every event after it, so it returns to full before the tick
    // to keep the tick at its own 0.8
    private static let summonCurves: [CHHapticParameterCurve] = [
        CHHapticParameterCurve(
            parameterID: .hapticIntensityControl,
            controlPoints: [
                .init(relativeTime: 0, value: 0.1),
                .init(relativeTime: 0.15, value: 0.45),
                .init(relativeTime: 0.16, value: 1),
            ],
            relativeTime: 0
        ),
    ]
    #endif
}

extension View {
    /// Plays `feedback` whenever `trigger` changes, for state-driven moments
    /// such as a carousel settling on another page.
    func haptic<T: Equatable>(_ feedback: HapticFeedback, trigger: T) -> some View {
        modifier(HapticTrigger(feedback: feedback, trigger: trigger))
    }
}

private struct HapticTrigger<T: Equatable>: ViewModifier {
    @Environment(HapticsService.self) private var haptics
    let feedback: HapticFeedback
    let trigger: T

    func body(content: Content) -> some View {
        content.onChange(of: trigger) { haptics.play(feedback) }
    }
}
