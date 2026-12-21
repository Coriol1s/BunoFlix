import NavigatorPlayer
import SwiftUI
import UIKit

// parity: player.speed
/// The playback speed control: a glass circle with a gauge, or the speed
/// when it is not 1×, that opens the system menu. The gauge is Lucide's,
/// like the other player buttons and the Android speed button.
///
/// On iOS the circle is an ordinary chrome button, so its interactive glass
/// grows under a held finger like its neighbours. The menu opens when the
/// finger lifts and sits above the circle instead of covering it. A menu
/// that opened on touch down (SwiftUI `Menu`, or a `UIButton` that shows its
/// menu as the primary action) gave the glass no time to respond.
///
/// An open menu rebuilds (and on tvOS blinks) when its view body runs again,
/// and the player's body runs with every clock tick. The view is `Equatable`
/// on its inputs, so callers apply `.equatable()` and the body runs only
/// when the speed, the list or the visibility changes.
struct PlayerSpeedMenu: View, Equatable {
    let rate: Double
    let speeds: [Double]
    let visible: Bool
    let size: CGFloat
    let iconSize: CGFloat
    /// The menu opened or closed. The player keeps its chrome up meanwhile.
    var onOpenChange: (Bool) -> Void = { _ in }
    let onSelect: (Double) -> Void

    #if os(iOS)
    @State private var anchor = SpeedMenuAnchor()
    /// How far above the circle the menu source sits. The menu reaches
    /// about 12 points below its source, which leaves a 10-point gap.
    private static let menuGap: CGFloat = 22
    #endif

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.rate == rhs.rate && lhs.speeds == rhs.speeds && lhs.visible == rhs.visible
            && lhs.size == rhs.size && lhs.iconSize == rhs.iconSize
    }

    private var label: String { PlayerTimelineMath.speedLabel(rate) }
    private var normal: Bool { abs(rate - 1) < 0.001 }

    var body: some View {
        #if os(iOS)
        menu
        #else
        uiKitMenu
        #endif
    }

    @ViewBuilder private var glyph: some View {
        Group {
            if normal {
                PlayerIconView(icon: .gauge, size: iconSize)
            } else {
                Text(label)
                    .playerFont(.speedBadge)
                    .minimumScaleFactor(0.7)
                    .lineLimit(1)
            }
        }
        .foregroundStyle(.white)
        // Fade the glyph inside the glass: Liquid Glass draws in its own
        // layer and ignores an opacity applied around it.
        .opacity(visible ? 1 : 0)
        .animation(PlayerStyle.ease(visible ? 0.2 : 0.16), value: visible)
        .frame(width: size, height: size)
    }

    #if os(iOS)
    /// A chrome button over a clear UIKit menu button. The chrome button
    /// takes the touch, so the glass flexes while the finger is down, and
    /// asks the menu button to present when the finger lifts.
    private var menu: some View {
        Button {
            guard visible else { return }
            anchor.present()
        } label: {
            glyph.contentShape(Circle())
        }
        // Plain glass at every speed: the label already shows a speed
        // other than 1×. White glass is kept for settings that are on.
        .buttonStyle(PlayerChromeButtonStyle(visible: visible))
        // The menu grows out of its source view and covers it. The source
        // is a thin strip just above the circle, so the open menu settles
        // above the control instead of on top of it.
        .overlay(alignment: .top) {
            SpeedMenuButton(rate: rate, speeds: speeds, anchor: anchor, onOpenChange: onOpenChange, onSelect: onSelect)
                .frame(height: 2)
                .offset(y: -Self.menuGap)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        // A 48-point target around the smaller circle.
        .frame(width: max(48, size), height: max(48, size))
        .contentShape(Rectangle())
        .allowsHitTesting(visible)
        .accessibilityLabel("Playback speed")
        .accessibilityValue(label)
        .accessibilityHint("Opens a menu")
        .accessibilityHidden(!visible)
        .accessibilityIdentifier("player-speed")
    }
    #else
    /// tvOS keeps a UIKit menu button, because a SwiftUI `Menu` blinks there.
    private var uiKitMenu: some View {
        ZStack {
            glyph
                .modifier(SpeedGlass(visible: visible))
                .allowsHitTesting(false)

            SpeedMenuButton(rate: rate, speeds: speeds, onOpenChange: onOpenChange, onSelect: onSelect)
                .frame(width: max(48, size), height: max(48, size))
                .allowsHitTesting(visible)
        }
        .frame(width: max(48, size), height: max(48, size))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Playback speed")
        .accessibilityValue(label)
        .accessibilityHidden(!visible)
        .accessibilityIdentifier("player-speed")
    }
    #endif
}

#if !os(iOS)
private struct SpeedGlass: ViewModifier {
    let visible: Bool

    func body(content: Content) -> some View {
        content.background(Circle().fill(PlayerStyle.fallbackFill).opacity(visible ? 1 : 0))
    }
}
#endif

#if os(iOS)
/// Lets the SwiftUI button reach the UIKit button that owns the menu.
@MainActor
private final class SpeedMenuAnchor {
    weak var button: UIButton?

    func present() {
        // Shows the menu of a button whose primary action is its menu.
        button?.performPrimaryAction()
    }
}
#endif

/// A clear `UIButton` whose primary action opens the speed menu. The menu
/// is rebuilt only when the speed or the list changes, so an open menu
/// stays put. On iOS the chrome button above it takes the touches and opens
/// the menu with `performPrimaryAction()`; on tvOS it takes focus presses.
private struct SpeedMenuButton: UIViewRepresentable {
    let rate: Double
    let speeds: [Double]
    #if os(iOS)
    var anchor: SpeedMenuAnchor?
    #endif
    let onOpenChange: (Bool) -> Void
    let onSelect: (Double) -> Void

    final class Coordinator {
        var rate: Double?
        var speeds: [Double] = []
        var onSelect: (Double) -> Void = { _ in }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> MenuButton {
        let button = MenuButton(type: .system)
        button.backgroundColor = .clear
        button.showsMenuAsPrimaryAction = true
        button.preferredMenuElementOrder = .fixed
        button.accessibilityLabel = "Playback speed"
        button.accessibilityIdentifier = "player-speed-button"
        // The player is always dark, whatever the app's appearance.
        button.overrideUserInterfaceStyle = .dark
        #if os(iOS)
        button.isAccessibilityElement = false
        anchor?.button = button
        #endif
        update(button, context: context)
        return button
    }

    func updateUIView(_ button: MenuButton, context: Context) {
        #if os(iOS)
        anchor?.button = button
        #endif
        update(button, context: context)
    }

    private func update(_ button: MenuButton, context: Context) {
        let coordinator = context.coordinator
        coordinator.onSelect = onSelect
        button.onOpenChange = onOpenChange
        guard coordinator.rate != rate || coordinator.speeds != speeds else { return }
        coordinator.rate = rate
        coordinator.speeds = speeds
        let actions = speeds.map { speed in
            UIAction(
                title: PlayerTimelineMath.speedLabel(speed),
                state: abs(speed - rate) < 0.001 ? .on : .off
            ) { [weak coordinator] _ in
                PlayerHaptics.selection()
                coordinator?.onSelect(speed)
            }
        }
        button.menu = UIMenu(title: "Playback speed", options: .singleSelection, children: actions)
    }

    /// Reports the menu opening and closing.
    final class MenuButton: UIButton {
        var onOpenChange: (Bool) -> Void = { _ in }

        override func contextMenuInteraction(
            _ interaction: UIContextMenuInteraction,
            willDisplayMenuFor configuration: UIContextMenuConfiguration,
            animator: (any UIContextMenuInteractionAnimating)?
        ) {
            super.contextMenuInteraction(interaction, willDisplayMenuFor: configuration, animator: animator)
            onOpenChange(true)
        }

        override func contextMenuInteraction(
            _ interaction: UIContextMenuInteraction,
            willEndFor configuration: UIContextMenuConfiguration,
            animator: (any UIContextMenuInteractionAnimating)?
        ) {
            super.contextMenuInteraction(interaction, willEndFor: configuration, animator: animator)
            onOpenChange(false)
        }
    }
}
