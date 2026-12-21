import NavigatorKit
import SwiftUI
#if os(iOS)
import AVFAudio
import MediaPlayer
import UIKit
#endif

/// What a vertical swipe on the video changes: brightness on the leading
/// half, volume on the trailing half, as in most mobile players.
enum PlayerAdjustKind: Equatable {
    case brightness
    case volume
}

#if os(iOS)
// parity: player.brightness-volume
/// Screen brightness and media volume from vertical swipes on the video.
///
/// Brightness is the screen's own, so it goes back to the value from before
/// the first swipe when the player closes or the app leaves the foreground.
/// The player keeps the level the viewer chose and puts it back when the
/// app or the player comes back, so the next swipe starts where the last
/// one ended. Volume is the system media volume and stays, like the
/// hardware buttons. It is set through a hidden `MPVolumeView`, which also
/// keeps the system volume HUD away while the player draws its own.
@MainActor
@Observable
final class PlayerAdjustments {
    /// The value being changed, while a swipe runs and a moment after.
    private(set) var kind: PlayerAdjustKind?
    /// 0 to 1.
    private(set) var level: Double = 0

    @ObservationIgnored private var startLevel = 0.0
    @ObservationIgnored private var originalBrightness: Double?
    @ObservationIgnored private var hideTask: Task<Void, Never>?
    @ObservationIgnored private var endStop = HapticEndStop()
    /// The last volume this player set, and when. The system reports a new
    /// volume a moment after the slider changes it, so a swipe that starts
    /// right after another one reads this instead.
    @ObservationIgnored private var lastVolume: (value: Double, at: TimeInterval)?
    @ObservationIgnored weak var volumeSlider: UISlider?

    /// The brightness the viewer chose in a player, for the rest of the
    /// app's run. Every player shares it, so a new episode keeps it too.
    private static var chosenBrightness: Double?
    /// The system brightness the player last gave back. If the screen no
    /// longer shows it, the viewer changed it outside the player (Control
    /// Center, Settings), and that choice wins over the player's.
    private static var restoredBrightness: Double?

    /// A full sweep takes three quarters of the video's height, so the whole
    /// range fits in one swipe that starts near either edge.
    static let travelFraction = 0.75
    /// The level shows this long after the finger lifts.
    static let lingerSeconds = 0.6
    /// How long the volume this player set wins over the system's reading.
    static let volumeSettleSeconds = 1.0

    func begin(_ kind: PlayerAdjustKind) {
        hideTask?.cancel()
        self.kind = kind
        startLevel = current(kind)
        level = startLevel
        endStop = HapticEndStop()
    }

    /// `fraction` is the travel since the swipe began, as a share of the
    /// video's height; up is positive. Returns true when the level has just
    /// hit 0 or 1, so the player can mark the stop with a haptic.
    @discardableResult
    func update(fraction: Double) -> Bool {
        guard let kind else { return false }
        let next = min(1, max(0, startLevel + fraction / Self.travelFraction))
        // checked before the no-change guard: pushing on from a level that is
        // already at the end still says so once.
        let stopped = endStop.reached(next)
        guard next != level else { return stopped }
        level = next
        apply(kind, next)
        return stopped
    }

    func end() {
        hideTask?.cancel()
        hideTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.lingerSeconds))
            guard !Task.isCancelled else { return }
            self?.kind = nil
        }
    }

    /// Gives the screen back the brightness it had before the first swipe.
    func restoreBrightness() {
        guard let originalBrightness else { return }
        Self.screen?.brightness = originalBrightness
        Self.restoredBrightness = originalBrightness
        self.originalBrightness = nil
    }

    /// Puts back the brightness the viewer chose, when the player opens or
    /// the app returns to the foreground with the player open.
    func reapplyChosenBrightness() {
        guard let chosen = Self.chosenBrightness, let screen = Self.screen else { return }
        if originalBrightness == nil, let restored = Self.restoredBrightness, abs(Double(screen.brightness) - restored) > 0.05 {
            Self.chosenBrightness = nil
            return
        }
        if originalBrightness == nil { originalBrightness = Double(screen.brightness) }
        screen.brightness = chosen
    }

    private func current(_ kind: PlayerAdjustKind) -> Double {
        switch kind {
        case .brightness:
            return Self.chosenBrightness ?? Double(Self.screen?.brightness ?? 0.5)
        case .volume:
            if let lastVolume, ProcessInfo.processInfo.systemUptime - lastVolume.at < Self.volumeSettleSeconds {
                return lastVolume.value
            }
            // the session's reading is the system volume itself; the slider
            // can hold a stale value while it is off screen.
            return Double(AVAudioSession.sharedInstance().outputVolume)
        }
    }

    private func apply(_ kind: PlayerAdjustKind, _ value: Double) {
        switch kind {
        case .brightness:
            guard let screen = Self.screen else { return }
            if originalBrightness == nil { originalBrightness = Double(screen.brightness) }
            screen.brightness = value
            Self.chosenBrightness = value
        case .volume:
            guard let slider = volumeSlider else { return }
            slider.value = Float(value)
            // setting the value alone only moves the slider on current iOS;
            // the value-changed action is what changes the system volume.
            slider.sendActions(for: .valueChanged)
            lastVolume = (value, ProcessInfo.processInfo.systemUptime)
        }
    }

    private static var screen: UIScreen? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        // an inactive scene (Control Center half open, a Slide Over app in
        // front) still owns the screen.
        return (scenes.first { $0.activationState == .foregroundActive }
            ?? scenes.first { $0.activationState == .foregroundInactive })?
            .screen
    }
}

/// An `MPVolumeView` kept on screen but invisible. Its slider is the only
/// public way to set the system volume, and while one is on screen iOS does
/// not draw its own volume HUD.
struct PlayerVolumeHost: UIViewRepresentable {
    let adjustments: PlayerAdjustments

    func makeUIView(context: Context) -> MPVolumeView {
        let view = MPVolumeView(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
        // fully transparent views count as hidden, and then the system HUD comes back.
        view.alpha = 0.01
        view.isUserInteractionEnabled = false
        view.accessibilityElementsHidden = true
        DispatchQueue.main.async {
            adjustments.volumeSlider = Self.slider(in: view)
        }
        return view
    }

    func updateUIView(_ view: MPVolumeView, context: Context) {
        // the slider is created lazily; look again until it is there.
        if adjustments.volumeSlider == nil {
            adjustments.volumeSlider = Self.slider(in: view)
        }
    }

    /// The slider can sit deeper than the first level (iPadOS nests it), so
    /// search the whole tree.
    private static func slider(in view: UIView) -> UISlider? {
        for subview in view.subviews {
            if let slider = subview as? UISlider { return slider }
            if let slider = slider(in: subview) { return slider }
        }
        return nil
    }
}

/// The level shown in the status pill while a swipe changes it.
struct PlayerAdjustLevel: View {
    let kind: PlayerAdjustKind
    let level: Double

    var body: some View {
        HStack(spacing: 10) {
            PlayerIconView(icon: icon, size: 15)
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.28))
                Capsule().fill(.white)
                    .frame(width: max(4, Self.barWidth * level))
                    .opacity(level > 0 ? 1 : 0)
            }
            .frame(width: Self.barWidth, height: 4)
        }
        .padding(.vertical, 4)
    }

    static let barWidth = 96.0

    private var icon: PlayerIcon {
        switch kind {
        case .brightness: .brightness
        case .volume: level <= 0 ? .volumeMuted : level < 0.5 ? .volumeLow : .volume
        }
    }
}
#endif
