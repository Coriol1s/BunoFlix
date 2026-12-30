import NavigatorKit
import NavigatorPlayer
import SwiftUI

// parity: player.tracks
/// The floating right drawer for audio and subtitle tracks and chapters.
/// Ported from `mobile/components/playback/player-drawer.tsx`.
struct PlayerDrawer: View {
    let model: PlayerModel
    let engine: any PlayerEngine
    let panel: PlayerModel.Drawer
    let layout: PlayerLayoutMetrics

    @State private var shown = false
    @State private var drag: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(AppSettings.self) private var settings

    private var width: CGFloat { layout.drawerWidth }
    private var slideOffset: CGFloat { width + layout.drawerTrailingInset + 24 }

    /// A drawer is a large surface, so it moves on a 0.45-second spring with
    /// no bounce: an overshoot would pull its edge away from the screen edge.
    /// It closes faster than it opens. The glass itself supplies the
    /// liquid feel when a control or row is pressed.
    static let openSpring = Animation.spring(duration: 0.45, bounce: 0)
    static let closeSpring = Animation.spring(duration: 0.3, bounce: 0)

    var body: some View {
        ZStack(alignment: .trailing) {
            Color.black.opacity(0.3)
                .opacity(shown ? 1 : 0)
                // A fade, not a spring: an opacity change shows no spring.
                .animation(reduceMotion ? nil : .easeOut(duration: shown ? 0.3 : 0.2), value: shown)
                .contentShape(Rectangle())
                .onTapGesture { dismiss() }
                .accessibilityElement()
                .accessibilityLabel("Dismiss \(panel.title)")
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { dismiss() }
                .accessibilityIdentifier("player-drawer-dismiss")

            surface
                .frame(width: width)
                .padding(.top, layout.drawerTopInset)
                .padding(.bottom, layout.drawerBottomInset)
                .padding(.trailing, layout.drawerTrailingInset)
                .offset(x: shown ? max(0, drag) : slideOffset)
                #if os(iOS)
                .gesture(swipe)
                #endif
        }
        .ignoresSafeArea()
        .onAppear {
            withAnimation(reduceMotion ? nil : Self.openSpring) { shown = true }
        }
        #if os(tvOS)
        .onExitCommand { dismiss() }
        #endif
    }

    private var shape: UnevenRoundedRectangle {
        UnevenRoundedRectangle(
            topLeadingRadius: PlayerLayoutMetrics.drawerRadius,
            bottomLeadingRadius: PlayerLayoutMetrics.drawerRadius,
            bottomTrailingRadius: layout.drawerTrailingRadius,
            topTrailingRadius: layout.drawerTrailingRadius,
            style: .continuous
        )
    }

    @ViewBuilder private var surface: some View {
        let content = VStack(alignment: .leading, spacing: 0) {
            Text(panel.title)
                .playerFont(.drawerTitle)
                .foregroundStyle(.white)
                .frame(minHeight: 44, alignment: .leading)
                .padding(.horizontal, 18)
                .padding(.vertical, 8)
                .accessibilityAddTraits(.isHeader)
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    switch panel {
                    case .tracks: tracks
                    case .chapters: chapters
                    case .party: BunoWatchPartyView(model: model)
                    case .quality: quality
                    case .channels: channels
                    }
                }
                .padding(.horizontal, 8)
                .padding(.top, 2)
                .padding(.bottom, 8)
            }
            .scrollIndicators(.automatic)
        }
        .clipShape(shape)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape) { dismiss() }
        .accessibilityIdentifier("player-drawer-\(panel.rawValue)")

        #if os(iOS)
        if #available(iOS 26, *), !reduceTransparency {
            content.glassEffect(.regular.tint(Color(red: 16 / 255, green: 16 / 255, blue: 20 / 255).opacity(0.34)), in: shape)
        } else {
            content.background(shape.fill(PlayerStyle.drawerFallbackFill).shadow(color: .black.opacity(0.45), radius: 20, y: 16))
        }
        #else
        content.background(shape.fill(PlayerStyle.drawerFallbackFill))
        #endif
    }

    // MARK: Tracks

    @ViewBuilder private var tracks: some View {
        let audio = PlayerTrackLanguage.sorted(Array(engine.audioTracks.enumerated())) { $0.element.display(index: $0.offset) }
        let subtitles = PlayerTrackLanguage.sorted(Array(engine.subtitleTracks.enumerated())) { $0.element.display(index: $0.offset) }
        if !audio.isEmpty {
            section("Audio") {
                ForEach(Array(audio.enumerated()), id: \.element.element.id) { position, entry in
                    let display = entry.element.display(index: entry.offset)
                    DrawerRow(
                        label: display.label,
                        detail: display.detail,
                        format: display.format,
                        formatDetail: display.formatDetail,
                        leading: .language(display.language, flag: display.flag),
                        selected: engine.selectedAudioTrackID == entry.element.id,
                        identifier: position == 0 ? "playback-audio-select-first" : "playback-audio-select-\(position)",
                        selectedIdentifier: "playback-audio-active"
                    ) { model.selectAudio(entry.element.id) }
                }
            }
        }
        if !subtitles.isEmpty {
            section("Subtitles") {
                DrawerRow(
                    label: "Off",
                    leading: .icon(.captionsOff),
                    selected: engine.selectedSubtitleTrackID == nil,
                    identifier: "playback-subtitle-off",
                    selectedIdentifier: "playback-subtitle-active"
                ) { model.selectSubtitle(nil) }
                ForEach(Array(subtitles.enumerated()), id: \.element.element.id) { position, entry in
                    let display = entry.element.display(index: entry.offset)
                    DrawerRow(
                        label: display.label,
                        detail: display.detail,
                        leading: .language(display.language, flag: display.flag),
                        selected: engine.selectedSubtitleTrackID == entry.element.id,
                        identifier: position == 0 ? "playback-subtitle-select-first" : "playback-subtitle-select-\(position)",
                        selectedIdentifier: "playback-subtitle-active"
                    ) { model.selectSubtitle(entry.element.id) }
                }
            }
        }
        secondarySubtitles
        subtitleSize
        if audio.isEmpty, subtitles.isEmpty {
            Text("No audio or subtitle tracks are available for this stream.")
                .playerFont(.drawerEmpty)
                .foregroundStyle(.white.opacity(0.65))
                .padding(12)
        }
        if model.live == nil, model.nuvio == nil { BunoSubDLDrawerSection(model: model) }
        // last, so the track lists keep their places; timing is the rarer change
        PlayerTimingSection(model: model, engine: engine)
    }

    // parity: player.subtitle-secondary
    /// A second text track drawn above or over the main one. Off, then every
    /// text track but the main one.
    @ViewBuilder private var secondarySubtitles: some View {
        let options = PlayerTrackLanguage.sorted(Array(model.secondarySubtitleOptions.enumerated())) {
            PlayerTrackLanguage.display(name: $0.element.title, language: $0.element.language, codec: $0.element.codec, index: $0.offset)
        }
        if !options.isEmpty {
            section("Second subtitles") {
                DrawerRow(
                    label: "Off",
                    leading: .icon(.captionsOff),
                    selected: model.secondarySubtitle.selectedIndex == nil,
                    identifier: "playback-second-subtitle-off",
                    selectedIdentifier: "playback-second-subtitle-active"
                ) { model.selectSecondarySubtitle(nil) }
                ForEach(Array(options.enumerated()), id: \.element.element.id) { position, entry in
                    let display = PlayerTrackLanguage.display(name: entry.element.title, language: entry.element.language, codec: entry.element.codec, index: entry.offset)
                    DrawerRow(
                        label: display.label,
                        detail: display.detail,
                        leading: .language(display.language, flag: display.flag),
                        selected: model.secondarySubtitle.selectedIndex == entry.element.streamIndex,
                        identifier: position == 0 ? "playback-second-subtitle-select-first" : "playback-second-subtitle-select-\(position)",
                        selectedIdentifier: "playback-second-subtitle-active"
                    ) { model.selectSecondarySubtitle(entry.element) }
                }
            }
        }
    }

    private func section(_ title: String, @ViewBuilder rows: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .playerFont(.drawerSection)
                .foregroundStyle(.white.opacity(0.58))
                .padding(.horizontal, 10)
                .accessibilityAddTraits(.isHeader)
            VStack(spacing: 2) { rows() }
        }
    }

    // BunoFlix: resize subtitles while watching; the same setting as
    // Settings > Subtitle appearance, so the choice sticks.
    @ViewBuilder private var subtitleSize: some View {
        if !engine.subtitleTracks.isEmpty || model.secondarySubtitleOptions.isEmpty == false {
            section("Subtitle size") {
                HStack(spacing: 8) {
                    sizeStep(icon: .minus, label: "Smaller subtitles", by: -1)
                    Text(settings.subtitleSize.title)
                        .playerFont(.drawerRow)
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .accessibilityIdentifier("player-subtitle-size")
                    sizeStep(icon: .plus, label: "Larger subtitles", by: 1)
                }
                .padding(.horizontal, 10)
                .frame(minHeight: 48)
            }
        }
    }

    private func sizeStep(icon: PlayerIcon, label: String, by step: Int) -> some View {
        let all = SubtitleSize.allCases
        let index = all.firstIndex(of: settings.subtitleSize) ?? 1
        let target = index + step
        let enabled = all.indices.contains(target)
        return Button {
            guard enabled else { return }
            PlayerHaptics.selection()
            settings.subtitleSize = all[target]
        } label: {
            PlayerIconView(icon: icon, size: 18)
                .frame(width: 44, height: 36)
                .background(.white.opacity(enabled ? 0.14 : 0.05), in: Capsule())
                .foregroundStyle(.white.opacity(enabled ? 1 : 0.35))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .disabled(!enabled)
    }

    // MARK: Quality

    // BunoFlix: every bitrate cap as a row, like the track lists. Original
    // plays the file as it is; a cap makes the server convert when the file
    // is above it.
    @ViewBuilder private var channels: some View {
        #if os(iOS)
        let hub = SportsHub.shared
        let board = hub.board
        // the group being watched comes first.
        let group = hub.groups.first { $0.channels.contains { $0.channelID == model.live?.channelID } }
        let shown = Set(group?.channels.map(\.channelID) ?? [])
        let live = board.live.filter { !shown.contains($0.channelID) }
        if let group {
            section(group.name) {
                ForEach(group.channels) { channelRow($0) }
            }
        }
        if group == nil || !live.isEmpty {
            section("Live now") {
                if live.isEmpty {
                    Text("Nothing else is live.").playerFont(.drawerEmpty).foregroundStyle(.white.opacity(0.7)).padding(10)
                }
                ForEach(live) { channelRow($0) }
            }
        }
        if group == nil, !board.channels.isEmpty {
            section("Other channels") {
                ForEach(board.channels) { channelRow($0) }
            }
        }
        #endif
    }

    private func channelRow(_ match: LiveMatch) -> some View {
        DrawerRow(label: match.title, detail: match.line.isEmpty ? nil : match.line, selected: match.channelID == model.live?.channelID) {
            model.switchLive(to: match)
        }
    }

    @ViewBuilder private var quality: some View {
        if let now = model.streamDescription {
            section("Now playing") {
                Text(now)
                    .playerFont(.drawerEmpty)
                    .foregroundStyle(.white.opacity(0.7))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
            }
        }
        section("Maximum bitrate") {
            ForEach(StreamingQuality.allCases, id: \.self) { option in
                DrawerRow(
                    label: option == .original ? "Original" : option.title,
                    detail: option == .original ? "No limit, plays the file as it is" : nil,
                    selected: model.streamingQuality == option,
                    identifier: "player-quality-\(option.rawValue)",
                    selectedIdentifier: "player-quality-active"
                ) {
                    model.selectStreamingQuality(option)
                }
            }
        }
    }

    // MARK: Chapters

    // parity: player.chapters
    @ViewBuilder private var chapters: some View {
        let list = model.chapters
        let current = PlayerTimelineMath.activeChapterIndex(list, currentTime: model.effectiveTime)
        let thumbnailWidth = (min(96, max(56, width * 0.25))).rounded()
        ScrollViewReader { proxy in
            VStack(spacing: 2) {
                ForEach(Array(list.enumerated()), id: \.offset) { index, chapter in
                    DrawerRow(
                        label: chapter.title.isEmpty ? "Chapter \(index + 1)" : chapter.title,
                        detail: PlayerClockFormat.playbackTime(chapter.time),
                        leading: .chapter(model.chapterPreviews.images[chapter.time], width: thumbnailWidth),
                        selected: current == index,
                        identifier: "player-chapter-\(index)",
                        selectedIdentifier: "player-chapter-active"
                    ) {
                        model.selectChapter(chapter)
                    }
                    .id(index)
                }
            }
            .onAppear {
                if let current { proxy.scrollTo(current, anchor: .center) }
            }
        }
    }

    // MARK: Dismissal

    private func dismiss() {
        guard shown else { return }
        guard !reduceMotion else {
            shown = false
            model.closeDrawer()
            return
        }
        withAnimation(Self.closeSpring, completionCriteria: .logicallyComplete) {
            shown = false
        } completion: {
            model.closeDrawer()
        }
    }

    #if os(iOS)
    private var swipe: some Gesture {
        DragGesture(minimumDistance: 12)
            .onChanged { value in
                guard abs(value.translation.width) > abs(value.translation.height) else { return }
                drag = max(0, value.translation.width)
            }
            .onEnded { value in
                let velocity = value.predictedEndTranslation.width - value.translation.width
                if drag > width * 0.28 || velocity > 650 * 0.25 {
                    dismiss()
                } else {
                    withAnimation(Self.closeSpring) { drag = 0 }
                }
            }
    }
    #endif
}

/// One selectable row: a flag, icon or chapter frame, the label and detail,
/// and a checkmark when selected.
struct DrawerRow: View {
    /// Concentric with the drawer: its 24-point corner minus the 8-point inset.
    static let radius = PlayerLayoutMetrics.drawerRadius - 8

    enum Leading {
        case none
        case icon(PlayerIcon)
        case language(String?, flag: String?)
        case chapter(CGImage?, width: CGFloat)
    }

    let label: String
    var detail: String?
    /// An audio format logo key, drawn in place of the codec words.
    var format: String?
    /// The detail left beside the logo, such as `Commentary` or `5.1`.
    var formatDetail: String?
    var leading: Leading = .none
    let selected: Bool
    var identifier: String?
    var selectedIdentifier: String?
    let action: () -> Void

    var body: some View {
        Button {
            PlayerHaptics.selection()
            action()
        } label: {
            HStack(spacing: isChapter ? 12 : 10) {
                leadingView
                VStack(alignment: .leading, spacing: 2) {
                    Text(label)
                        .playerFont(.drawerRow)
                        .foregroundStyle(selected ? Color.white : Color.white.opacity(0.92))
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    if let format {
                        HStack(spacing: 6) {
                            // the same artwork as the stream filters, so a format reads the same everywhere.
                            // a little brighter than the detail text; the thin atmos and truehd marks wash out at 0.58
                            StreamFormatLogo(format: format, color: .white.opacity(0.72), lightInk: true, compact: true)
                            // a blank line keeps the row as tall as a text detail when the logo stands alone
                            Text(formatDetail ?? " ")
                                .playerFont(.drawerDetail)
                                .foregroundStyle(.white.opacity(0.58))
                                .lineLimit(1)
                        }
                    } else if let detail {
                        Text(detail)
                            .playerFont(.drawerDetail)
                            .foregroundStyle(.white.opacity(0.58))
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                ZStack {
                    if selected {
                        PlayerIconView(icon: .check, size: 17)
                            .accessibilityIdentifier(selectedIdentifier ?? "")
                    }
                }
                .frame(width: 20)
            }
            .padding(.leading, isChapter ? 6 : 10)
            .padding(.trailing, 10)
            .padding(.vertical, 6)
            .frame(minHeight: 48)
            .background(
                RoundedRectangle(cornerRadius: DrawerRow.radius, style: .continuous)
                    .fill(selected ? Color.white.opacity(0.14) : Color.clear)
            )
            .contentShape(RoundedRectangle(cornerRadius: DrawerRow.radius, style: .continuous))
        }
        .buttonStyle(DrawerRowStyle())
        .accessibilityLabel(detail.map { "\(label), \($0)" } ?? label)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
        .accessibilityIdentifier(identifier ?? "")
    }

    private var isChapter: Bool {
        if case .chapter = leading { return true }
        return false
    }

    @ViewBuilder private var leadingView: some View {
        switch leading {
        case .none:
            EmptyView()
        case .icon(let icon):
            PlayerIconView(icon: icon, size: 18, color: .white.opacity(0.62)).frame(width: 20)
        case .language(let language, let flag):
            if let flag {
                Image("flag-\(flag)")
                    .resizable()
                    .frame(width: 20, height: 20)
                    .clipShape(Circle())
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.1), lineWidth: 1))
                    .accessibilityHidden(true)
            } else {
                PlayerIconView(icon: language == nil ? .circleHelp : .earth, size: 18, color: .white.opacity(0.62)).frame(width: 20)
            }
        case .chapter(let image, let width):
            // Concentric with the row: its corner minus the 6-point inset.
            let shape = RoundedRectangle(cornerRadius: DrawerRow.radius - 6, style: .continuous)
            ZStack {
                shape.fill(Color.white.opacity(0.08))
                if let image {
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .transition(.opacity.animation(.easeOut(duration: 0.15)))
                } else {
                    PlayerIconView(icon: .clapperboard, size: 16, color: .white.opacity(0.5))
                }
            }
            .frame(width: width, height: (width * 9 / 16).rounded())
            .clipShape(shape)
            .overlay(shape.strokeBorder(Color.white.opacity(0.1), lineWidth: 1))
        }
    }
}

private struct DrawerRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(
                RoundedRectangle(cornerRadius: DrawerRow.radius, style: .continuous)
                    .fill(Color.white.opacity(configuration.isPressed ? 0.1 : 0))
            )
            #if os(tvOS)
            .modifier(TVFocusLift())
            #endif
    }
}

#if os(tvOS)
/// A focus highlight for custom-styled buttons on Apple TV.
struct TVFocusLift: ViewModifier {
    @Environment(\.isFocused) private var focused

    func body(content: Content) -> some View {
        content
            .background(RoundedRectangle(cornerRadius: DrawerRow.radius, style: .continuous).fill(Color.white.opacity(focused ? 0.2 : 0)))
            .scaleEffect(focused ? 1.03 : 1)
            .animation(.easeOut(duration: 0.15), value: focused)
    }
}
#endif
