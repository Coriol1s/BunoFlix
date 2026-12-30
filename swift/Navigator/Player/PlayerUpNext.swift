import NavigatorKit
import NavigatorPlayer
import SwiftUI

// The skip pill and the Up Next card, at the bottom trailing edge of the
// player. Plan: apple/docs/skip-and-next-episode.md, section 3.

// parity: player.skip-segments
/// "Skip intro" in a glass capsule, which turns into "Undo" for 5 seconds
/// after an auto-skip. It stays in the tree while its prompt exists and
/// fades with `visible`, so it can leave with its label. Sized by the
/// layout's thumb anchor: 40 points tall on a phone, 48 on a tablet.
struct PlayerSkipPill: View {
    let prompt: SkipPrompt
    let visible: Bool
    let anchor: PlayerSkipAnchor
    let action: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let kind = prompt.segment.kind
        PlayerChromeButton(
            accessibilityLabel: prompt.undo ? "Undo skip" : kind.skipLabel,
            // Hidden chrome stays in the tree tests read: name it only while it shows.
            identifier: visible ? (prompt.undo ? "player-skip-undo" : "player-skip-\(kind.identifier)") : nil,
            visible: visible,
            prominent: true,
            pill: true,
            haptic: .impact,
            fadeIn: 0.24,
            pillHeight: anchor.pillHeight,
            action: action
        ) {
            // 8, not 6: the chevrons' points nearly touched the first letter at 6
            HStack(spacing: 8) {
                icon
                    .id(prompt.undo)
                    .transition(iconSwap)
                Text(prompt.undo ? "Undo" : kind.skipLabel)
                    .playerFont(.skipPill(anchor.fontSize))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    // always its full width, so the pill grows to fit the
                    // label and never shows "Skip rec..."
                    .fixedSize()
                    .id(prompt.undo)
                    .transition(.opacity)
            }
            // 16 points of visible room on each side with the pill's 14.
            // The icon's box ends where its stroke does, so this is the
            // gap the eye sees.
            .padding(.horizontal, 2)
            .animation(reduceMotion ? PlayerStyle.ease(0.2) : .spring(duration: 0.3, bounce: 0), value: prompt.undo)
        }
        // Enters from 96% with the fade; Reduce Motion fades only.
        .scaleEffect(visible || reduceMotion ? 1 : 0.96, anchor: .trailing)
        .animation(reduceMotion ? nil : PlayerStyle.ease(visible ? 0.24 : 0.16), value: visible)
        .accessibilityHint(prompt.undo ? "Goes back to the start of the skipped part" : "")
    }

    /// The glyphs as tall as the label's capitals, with a stroke as heavy
    /// as its semibold stems. Their empty box sides are trimmed to the
    /// outer edge of the stroke, round caps included, so the padding and
    /// the gap to the text are the gaps the eye sees.
    @ViewBuilder private var icon: some View {
        if prompt.undo {
            // rotate-ccw spans x 3 to 21 of the grid's 24 points.
            let size = (anchor.fontSize * 1.13).rounded()
            let stroke = 2.75
            PlayerIconView(icon: .replay, size: size, strokeWidth: stroke)
                .padding(.horizontal, -size * (3 - stroke / 2) / 24)
        } else {
            // chevrons-right spans x 6 to 18 of the grid's 24 points.
            PlayerIconView(icon: .chevronsRight, size: anchor.iconSize, strokeWidth: anchor.iconStroke)
                .padding(.horizontal, -anchor.iconSize * (6 - anchor.iconStroke / 2) / 24)
        }
    }

    /// The contextual icon cross-fade: from 25% and a 4 point blur.
    private var iconSwap: AnyTransition {
        guard !reduceMotion else { return .opacity }
        return .opacity
            .combined(with: .scale(scale: 0.25))
            .combined(with: .modifier(active: IconBlur(radius: 4), identity: IconBlur(radius: 0)))
    }
}

private struct IconBlur: ViewModifier {
    let radius: CGFloat
    func body(content: Content) -> some View { content.blur(radius: radius) }
}

// parity: player.up-next
/// The next episode, offered from the credits: "S1 E3 · Title" with Watch
/// credits, and its still with a play button in a draining ring on the
/// trailing side, where the thumb rests. With autoplay off
/// it reads "Play next" and never moves on by itself. It also asks "Still
/// watching?".
struct PlayerUpNextCard: View {
    let model: PlayerModel
    let next: MediaItem
    let layout: PlayerLayoutMetrics
    /// The room between the stage's side insets.
    let availableWidth: CGFloat

    @Environment(AppModel.self) private var appModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    #if os(tvOS)
    @FocusState private var playFocused: Bool
    #endif

    // one inset on every side: at 10 the text and its capsule crowded the
    // top and bottom edges, which read tighter than the 14 at the leading side
    static let padding: CGFloat = 14
    static let stillRadius: CGFloat = 12
    /// Concentric with the still: its radius plus the padding.
    static let radius: CGFloat = stillRadius + padding

    private var stillWatching: Bool { model.upNext == .stillWatching }
    private var countdown: PlayerCountdown? { stillWatching ? nil : model.countdown }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Self.radius, style: .continuous)
        // The play button sits on the trailing side, on the thumb anchor.
        let content = HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 0) {
                header
                Text(next.upNextLine)
                    .playerFont(.upNextTitle)
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 2)
                actions
                    .padding(.top, 8)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            playButton
        }
        .padding(Self.padding)
        .frame(width: cardWidth)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(stillWatching ? "Still watching?" : "Up next")
        .accessibilityAction(.escape) { model.dismissUpNext() }
        .accessibilityIdentifier("player-up-next")
        #if os(tvOS)
        .focusSection()
        .onAppear { playFocused = true }
        #endif

        #if os(iOS)
        if #available(iOS 26, *), !reduceTransparency {
            content.glassEffect(.regular.tint(Color(red: 16 / 255, green: 16 / 255, blue: 20 / 255).opacity(0.34)), in: shape)
        } else {
            content.background(shape.fill(PlayerStyle.drawerFallbackFill.opacity(0.94)).shadow(color: .black.opacity(0.4), radius: 18, y: 12))
        }
        #else
        content.background(shape.fill(PlayerStyle.drawerFallbackFill.opacity(0.94)))
        #endif
    }

    private var cardWidth: CGFloat {
        min(availableWidth, layout.tablet ? 400 : 352)
    }

    private var stillWidth: CGFloat { layout.tablet ? 152 : 128 }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 8) {
            Text(caption)
                .playerFont(.upNextCaption)
                .foregroundStyle(.white.opacity(0.7))
                .lineLimit(1)
                .accessibilityAddTraits(.isHeader)
            if reduceMotion, let countdown {
                Spacer(minLength: 0)
                // Reduce Motion: the ring holds still and this counts instead.
                TimelineView(.periodic(from: .now, by: 0.25)) { context in
                    Text("Plays in \(PlayerContinuationMath.countdownSeconds(remaining: countdown.remaining(at: context.date))) s")
                        .playerFont(.upNextTimer)
                        .foregroundStyle(.white.opacity(0.7))
                        .lineLimit(1)
                }
                .accessibilityHidden(true)
            }
        }
    }

    private var caption: String {
        if stillWatching { return "Still watching?" }
        return model.countdown == nil ? "Play next" : "Up next"
    }

    // MARK: Play

    private var playButton: some View {
        Button {
            PlayerHaptics.play(.impact)
            model.playNext()
        } label: {
            ZStack {
                ArtworkImage(
                    sources: model.nextStill.map { [$0] } ?? PlayerModel.stillSources(for: next, service: appModel.service),
                    placeholder: Color.white.opacity(0.08),
                    identity: next.id,
                    symbol: false
                )
                .frame(width: stillWidth, height: (stillWidth * 9 / 16).rounded())
                .clipped()
                Color.black.opacity(0.24)
                UpNextPlayGlyph(countdown: countdown, reduceMotion: reduceMotion)
            }
            .frame(width: stillWidth, height: (stillWidth * 9 / 16).rounded())
            .clipShape(RoundedRectangle(cornerRadius: Self.stillRadius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Self.stillRadius, style: .continuous).strokeBorder(Color.white.opacity(0.1), lineWidth: 1))
            .contentShape(RoundedRectangle(cornerRadius: Self.stillRadius, style: .continuous))
        }
        .buttonStyle(UpNextPressStyle())
        #if os(tvOS)
        .focused($playFocused)
        #endif
        .accessibilityLabel("Play next episode: \(next.name)")
        .accessibilityValue(timerValue)
        .accessibilityIdentifier("player-up-next-play")
    }

    private var timerValue: String {
        guard let countdown, countdown.running else { return "" }
        let seconds = PlayerContinuationMath.countdownSeconds(remaining: countdown.remaining(at: .now))
        return "Plays in \(seconds) \(seconds == 1 ? "second" : "seconds")"
    }

    // MARK: Actions

    @ViewBuilder private var actions: some View {
        if stillWatching {
            HStack(spacing: 8) {
                UpNextTextButton(title: "Continue", prominent: true, identifier: "player-up-next-continue") {
                    model.playNext()
                }
                UpNextTextButton(title: "Stop", identifier: "player-up-next-stop") {
                    model.stopWatching()
                }
            }
        } else {
            UpNextTextButton(title: dismissTitle, identifier: "player-up-next-dismiss") {
                model.dismissUpNext()
            }
            .accessibilityHint(dismissTitle == "Watch credits" ? "Hides this and keeps playing" : "Hides this")
        }
    }

    /// "Watch credits" while credits play, "Cancel" otherwise.
    private var dismissTitle: String {
        let duration = model.duration
        let inCredits = model.upNext == .offered && SkipSegmentPlan.endCredits(in: model.segments, duration: duration) != nil
        return inCredits ? "Watch credits" : "Cancel"
    }
}

/// The play glyph on the still, in a ring that drains over the countdown.
/// No ring without a countdown; a full, still ring with Reduce Motion.
private struct UpNextPlayGlyph: View {
    let countdown: PlayerCountdown?
    let reduceMotion: Bool

    static let size: CGFloat = 40
    static let lineWidth: CGFloat = 2.5

    var body: some View {
        ZStack {
            Circle().fill(Color.black.opacity(0.36))
            if let countdown {
                TimelineView(.animation(paused: !countdown.running || reduceMotion)) { context in
                    let fraction = reduceMotion ? 1 : countdown.fraction(at: context.date)
                    ZStack {
                        Circle().stroke(Color.white.opacity(0.26), lineWidth: Self.lineWidth)
                        Circle()
                            .trim(from: 0, to: fraction)
                            .stroke(Color.white, style: StrokeStyle(lineWidth: Self.lineWidth, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                    }
                    .padding(Self.lineWidth / 2)
                }
            }
            // The triangle's optical center sits right of its box.
            PlayerIconView(icon: .play, size: 16)
                .padding(.leading, 2)
        }
        .frame(width: Self.size, height: Self.size)
        .accessibilityHidden(true)
    }
}

/// A text button in the card: white for the main choice, faint glass-grey
/// otherwise. A 44-point target around a 32-point capsule.
private struct UpNextTextButton: View {
    let title: String
    var prominent = false
    let identifier: String
    let action: () -> Void

    var body: some View {
        Button {
            // Continue commits playback; Stop and Cancel stay quiet
            if prominent { PlayerHaptics.play(.impact) }
            action()
        } label: {
            Text(title)
                .playerFont(.upNextAction)
                .foregroundStyle(prominent ? Color.black : Color.white)
                .lineLimit(1)
                .padding(.horizontal, 14)
                .frame(minHeight: 32)
                .background(Capsule().fill(prominent ? Color.white : Color.white.opacity(0.16)))
                .frame(minHeight: 44)
                .contentShape(Rectangle())
                // The target reaches past the capsule without making the card taller.
                .padding(.vertical, -6)
        }
        .buttonStyle(UpNextPressStyle())
        .accessibilityIdentifier(identifier)
    }
}

/// The app's press: 0.97 from the center, or a dim with Reduce Motion. On
/// tvOS the focused control lifts instead.
private struct UpNextPressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        #if os(tvOS)
        configuration.label.modifier(UpNextFocus(pressed: configuration.isPressed))
        #else
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.97 : 1)
            .opacity(configuration.isPressed && reduceMotion ? 0.7 : 1)
            .animation(PlayerStyle.ease(configuration.isPressed ? 0.1 : 0.15), value: configuration.isPressed)
        #endif
    }
}

#if os(tvOS)
private struct UpNextFocus: ViewModifier {
    let pressed: Bool
    @Environment(\.isFocused) private var focused

    func body(content: Content) -> some View {
        content
            .scaleEffect(focused ? (pressed ? 1.02 : 1.08) : 1)
            .shadow(color: .black.opacity(focused ? 0.35 : 0), radius: 12, y: 8)
            .animation(.easeOut(duration: 0.15), value: focused)
            .animation(.easeOut(duration: 0.1), value: pressed)
    }
}
#endif
