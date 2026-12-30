import NavigatorKit
import NuvioKit
import SwiftUI

/// The two apps in one: BunoFlix plays the Jellyfin library, Nuvio plays
/// what addons and plugins find.
enum AppMode: String, CaseIterable, Identifiable {
    case bunoflix, nuvio

    var id: String { rawValue }
    var title: String { self == .bunoflix ? "BunoFlix" : "Nuvio" }
    var detail: String { self == .bunoflix ? "Your Jellyfin library" : "Your addons" }
}

/// Which app is open. The choice stays until it is changed in Settings.
@MainActor
@Observable
final class AppModeStore {
    static let shared = AppModeStore()

    private(set) var mode: AppMode
    /// The chooser is on screen.
    private(set) var isChoosing: Bool
    var asksEveryTime: Bool { didSet { UserDefaults.standard.set(asksEveryTime, forKey: "bunoflix.mode.asks") } }
    /// BunoFlix on its own, with no sign of Nuvio.
    var hidesNuvio: Bool { didSet { UserDefaults.standard.set(hidesNuvio, forKey: "bunoflix.mode.hidesNuvio") } }

    private init() {
        let defaults = UserDefaults.standard
        let chosen = defaults.string(forKey: "bunoflix.mode").flatMap(AppMode.init)
        let hides = defaults.bool(forKey: "bunoflix.mode.hidesNuvio")
        let asks = defaults.bool(forKey: "bunoflix.mode.asks")
        mode = hides ? .bunoflix : chosen ?? .bunoflix
        #if os(iOS)
        isChoosing = !hides && (chosen == nil || asks)
        #else
        isChoosing = false
        #endif
        asksEveryTime = asks
        hidesNuvio = hides
    }

    func choose(_ mode: AppMode, model: AppModel, router: AppRouter) {
        self.mode = mode
        isChoosing = false
        UserDefaults.standard.set(mode.rawValue, forKey: "bunoflix.mode")
        model.nuvioMode = mode == .nuvio
        router.open(mode: mode)
    }

    /// Other places to play a title from can be offered.
    var offersSources: Bool { !hidesNuvio && NuvioStore.shared.canFindSources }
}

#if os(iOS)
/// One app as a square tile with its name, as a streaming app draws profiles.
struct AppModeTile: View {
    let mode: AppMode
    let size: CGFloat
    var selected = false

    var body: some View {
        VStack(spacing: Spacing.m) {
            face
                .frame(width: size, height: size)
                .clipShape(shape)
                .overlay {
                    shape.strokeBorder(selected ? Palette.primary : Palette.foreground.opacity(0.12), lineWidth: selected ? 3 : 1)
                }
                .overlay(alignment: .topTrailing) {
                    if selected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: size * 0.2, weight: .semibold))
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(.white, Palette.primary)
                            .padding(size * 0.06)
                    }
                }
            VStack(spacing: 2) {
                Text(mode.title)
                    .font(.headline)
                    .foregroundStyle(Palette.foreground)
                Text(mode.detail)
                    .font(.caption)
                    .foregroundStyle(Palette.mutedForeground)
            }
            .lineLimit(1)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(mode.title), \(mode.detail)")
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier("app-mode-\(mode.rawValue)")
    }

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: size * 0.16, style: .continuous) }

    @ViewBuilder private var face: some View {
        switch mode {
        case .bunoflix:
            ZStack {
                LinearGradient(colors: [Color(hex: 0x3A0D12), Color(hex: 0x0A0A0A)], startPoint: .topLeading, endPoint: .bottomTrailing)
                Image("LaunchMark").resizable().scaledToFit().padding(size * 0.14)
            }
        case .nuvio:
            ZStack {
                LinearGradient(colors: [Color(hex: 0x4F46E5), Color(hex: 0x111827)], startPoint: .topLeading, endPoint: .bottomTrailing)
                Image(systemName: "puzzlepiece.extension.fill")
                    .font(.system(size: size * 0.42, weight: .semibold))
                    .foregroundStyle(.white)
            }
        }
    }
}

/// "What are you watching with?", before the first launch and whenever
/// Settings asks for it.
struct AppModeChooser: View {
    @Environment(AppModel.self) private var model
    @Environment(AppRouter.self) private var router
    @Environment(HapticsService.self) private var haptics
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown = false
    @State private var picked: AppMode?

    var body: some View {
        GeometryReader { proxy in
            let size = min(190, max(110, (min(proxy.size.width, 620) - 96) / 2))
            VStack(spacing: Spacing.xxxl) {
                Text("What are you watching with?")
                    .navigatorFont(.largeTitle)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(Palette.foreground)
                    .accessibilityAddTraits(.isHeader)
                HStack(alignment: .top, spacing: Spacing.xxl) {
                    ForEach(AppMode.allCases) { mode in
                        Button { pick(mode) } label: { AppModeTile(mode: mode, size: size) }
                            .cardButton()
                            .scaleEffect(picked == mode && !reduceMotion ? 1.12 : 1)
                            .opacity(picked == nil || picked == mode ? 1 : 0)
                    }
                }
                Text("You can switch any time at the top of Settings.")
                    .font(.footnote)
                    .foregroundStyle(Palette.mutedForeground)
                    .opacity(picked == nil ? 1 : 0)
            }
            .padding(Spacing.xxl)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .scaleEffect(shown || reduceMotion ? 1 : 0.92)
            .opacity(shown ? 1 : 0)
        }
        .background(Palette.background.ignoresSafeArea())
        .onAppear { withAnimation(.easeOut(duration: 0.35).delay(0.3)) { shown = true } }
        .accessibilityIdentifier("app-mode-chooser")
    }

    private func pick(_ mode: AppMode) {
        guard picked == nil else { return }
        haptics.play(.impact)
        withAnimation(.easeOut(duration: 0.25)) { picked = mode }
        Task {
            try? await Task.sleep(for: .milliseconds(reduceMotion ? 100 : 320))
            withAnimation(.easeOut(duration: 0.3)) { AppModeStore.shared.choose(mode, model: model, router: router) }
        }
    }
}

/// The same tiles at the top of Settings. A tap switches at once.
struct AppModeSection: View {
    @Environment(AppModel.self) private var model
    @Environment(AppRouter.self) private var router
    @Environment(HapticsService.self) private var haptics
    @State private var modes = AppModeStore.shared

    var body: some View {
        if !modes.hidesNuvio {
            Section {
                HStack(alignment: .top, spacing: Spacing.xxl) {
                    ForEach(AppMode.allCases) { mode in
                        Button {
                            guard mode != modes.mode else { return }
                            haptics.play(.impact)
                            // settings closes behind the switch, so coming back lands on the page before it.
                            router.pop()
                            withAnimation(.easeOut(duration: 0.3)) { modes.choose(mode, model: model, router: router) }
                        } label: {
                            AppModeTile(mode: mode, size: 96, selected: mode == modes.mode)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, Spacing.s)
                Toggle("Ask every time I open the app", isOn: $modes.asksEveryTime)
                    .accessibilityIdentifier("settings-mode-asks")
            }
            .groupedRows()
        }
    }
}

/// Near the end of Settings: BunoFlix without Nuvio.
struct HideNuvioSection: View {
    @Environment(AppModel.self) private var model
    @Environment(AppRouter.self) private var router
    @State private var modes = AppModeStore.shared

    var body: some View {
        Section {
            Toggle("Show Nuvio", isOn: Binding(get: { !modes.hidesNuvio }, set: { shows in
                if !shows, modes.mode == .nuvio {
                    router.pop()
                    modes.choose(.bunoflix, model: model, router: router)
                }
                modes.hidesNuvio = !shows
            }))
            .accessibilityIdentifier("settings-show-nuvio")
        } footer: {
            ListFooter("Off, BunoFlix works on its own. Your addons and history stay on this device.")
        }
        .groupedRows()
    }
}
#endif
