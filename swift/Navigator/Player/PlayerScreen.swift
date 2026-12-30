import NavigatorKit
import NuvioKit
import NavigatorPlayer
import SwiftUI

// parity: platform.tv
/// The full-screen player. Presented from `RootView` for any
/// `PlaybackRequest`; it fades in and out over the app, as the mobile player
/// does.
struct PlayerScreen: View {
    let request: PlaybackRequest

    @Environment(AppModel.self) private var appModel
    @Environment(PlaybackController.self) private var playback
    @Environment(\.dismiss) private var dismiss
    @State private var model: PlayerModel?
    @State private var run: PlayerRun?
    @State private var shown = false

    var body: some View {
        ZStack {
            Color.black
            if let model {
                PlayerContent(model: model, onClose: close)
            }
        }
        .ignoresSafeArea()
        .opacity(shown ? 1 : 0)
        .presentationBackground(.clear)
        #if os(iOS)
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        #endif
        .onAppear {
            PlayerOrientation.enterPlayer()
            guard model == nil else { return }
            let run = PlayerRun(preset: appModel.playbackPreferences.stillWatching)
            self.run = run
            let model = PlayerModel(request: request, appModel: appModel, run: run)
            wire(model)
            self.model = model
            // Start the engine once the fade has finished. Its first
            // creation and the video surface do main-thread work that
            // dropped frames from the fade on iPad. The loading screen covers
            // the wait, and the request takes longer than the fade anyway.
            withAnimation(.easeOut(duration: 0.25)) {
                shown = true
            } completion: {
                model.start()
            }
        }
        .onDisappear {
            model?.close()
            PlayerOrientation.leavePlayer()
        }
        // Keep the children's own identifiers (player-video, player-close).
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("player")
    }

    private func wire(_ model: PlayerModel) {
        model.onAdvance = { old, next in advance(from: old, to: next) }
        model.onStop = { close() }
        model.onSourcesFailed = { failed, reason in
            guard failed === self.model, let nuvio = failed.nuvio else { return }
            playback.showSourcesNext(NuvioSourceRequest(
                title: nuvio.title, item: failed.item,
                artwork: PlayerArtwork(backdrop: failed.metadata.artwork, logo: failed.metadata.logo),
                startSeconds: nuvio.startSeconds, note: reason))
            close()
        }
        model.onSwitchLive = { old, match in switchLive(from: old, to: match) }
    }

    /// Changes channel in place, as `advance` does for episodes.
    private func switchLive(from old: PlayerModel, to match: LiveMatch) {
        guard old === model, let run else { return }
        old.close(advancing: true)
        let artwork = match.image.flatMap { appModel.service?.imageURL($0, maxWidth: 1280) }
        let model = PlayerModel(request: PlaybackRequest(live: match, artwork: artwork), appModel: appModel, run: run)
        model.follow(old)
        wire(model)
        withAnimation(PlayerStyle.ease(0.24)) { self.model = model }
        model.start()
    }

    /// Plays the next episode in place: the screen, orientation and PiP host
    /// stay, and a new model opens behind the loading view. The old model's
    /// loop and engine stop first, so its late events cannot touch the new one.
    private func advance(from old: PlayerModel, to next: PreparedEpisode) {
        guard old === model, let run else { return }
        old.close(advancing: true)
        var request = PlaybackRequest(item: next.item, mediaSourceID: next.mediaSourceID)
        if let nuvio = next.nuvio {
            request.nuvio = nuvio
            request.artwork = PlayerArtwork(backdrop: old.metadata.artwork, logo: old.metadata.logo)
        }
        let model = PlayerModel(request: request, appModel: appModel, run: run, prepared: next)
        wire(model)
        withAnimation(PlayerStyle.ease(0.24)) { self.model = model }
        model.start()
    }

    private func close() {
        model?.close()
        withAnimation(.easeIn(duration: 0.2)) {
            shown = false
        } completion: {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) { dismiss() }
        }
    }
}

private struct PlayerContent: View {
    let model: PlayerModel
    let onClose: () -> Void

    @State private var pip = PlayerPictureInPicture()
    #if os(iOS)
    @State private var airPlay = PlayerAirPlayRoutes()
    @State private var adjustments = PlayerAdjustments()
    @State private var osdLocked = false
    @State private var showUnlockHint = false
    @State private var rotationLocked = false
    #endif
    @State private var sensorHousing: SensorHousingSide?
    /// Distances from the window bottom to the top of the visible title text
    /// and of the utility glass circles. Subtitles lift just above them.
    @State private var identityTop: Double?
    @State private var utilityCircleTop: Double?
    /// The skip pill's width and the Up Next card's size, to keep subtitles
    /// clear of them.
    @State private var pillWidth: Double = 0
    @State private var upNextSize: CGSize = .zero
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @AppStorage("bunoflix.subs.background") private var subtitleBackground = "off"
    @AppStorage("bunoflix.subs.raise") private var subtitleRaise: Double = 0
    @Environment(AppSettings.self) private var settings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(HapticsService.self) private var haptics

    var body: some View {
        GeometryReader { proxy in
            let layout = metrics(proxy)
            ZStack {
                stage(layout: layout, size: proxy.size)
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .coordinateSpace(.named(Self.stageSpace))
        }
        .ignoresSafeArea()
        // Lets a faded control wake the chrome instead of acting, for the
        // Siri Remote, where a press lands on whichever control holds focus.
        .environment(model)
        #if os(iOS)
        .background {
            if UIDevice.current.userInterfaceIdiom == .phone {
                InterfaceOrientationReader { orientation in
                    switch orientation {
                    case .landscapeRight: sensorHousing = .leading
                    case .landscapeLeft: sensorHousing = .trailing
                    default: sensorHousing = nil
                    }
                }
            }
        }
        #endif
        #if os(tvOS)
        .onPlayPauseCommand { model.togglePlay() }
        .onExitCommand {
            if model.drawer != nil {
                model.closeDrawer()
            } else if model.upNextVisible {
                model.dismissUpNext()
            } else {
                onClose()
            }
        }
        .onMoveCommand { _ in model.showChrome() }
        #endif
        .onChange(of: model.engine?.pictureInPictureSourceID) {
            if let engine = model.engine { pip.sync(engine: engine) }
        }
        .onChange(of: model.firstFrame) {
            if let engine = model.engine { pip.sync(engine: engine) }
            #if os(iOS)
            // each episode brings a new engine, which must hear about a receiver already playing
            airPlay.attach(model.engine)
            #endif
        }
        .onDisappear {
            pip.stop()
            #if os(iOS)
            airPlay.stop()
            adjustments.restoreBrightness()
            #endif
        }
        #if os(iOS)
        .onChange(of: scenePhase) { _, phase in
            // brightness is the whole phone's; outside the player it goes back,
            // and the viewer's level returns with the app.
            if phase == .active {
                adjustments.reapplyChosenBrightness()
            } else {
                adjustments.restoreBrightness()
            }
        }
        .onAppear { adjustments.reapplyChosenBrightness() }
        #endif
    }

    nonisolated private static let stageSpace = "player-stage"

    private func metrics(_ proxy: GeometryProxy) -> PlayerLayoutMetrics {
        let insets = proxy.safeAreaInsets
        #if os(iOS)
        let fontScale = UIFontMetrics.default.scaledValue(for: 1, compatibleWith: UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(dynamicTypeSize)))
        let iPhone = UIDevice.current.userInterfaceIdiom == .phone
        #else
        let fontScale = 1.0
        let iPhone = false
        #endif
        return PlayerLayoutMetrics(
            width: proxy.size.width,
            height: proxy.size.height,
            insets: PlayerInsets(top: insets.top, leading: insets.leading, bottom: insets.bottom, trailing: insets.trailing),
            fontScale: fontScale,
            iPhone: iPhone,
            sensorHousing: sensorHousing
        )
    }

    @ViewBuilder private func stage(layout: PlayerLayoutMetrics, size: CGSize) -> some View {
        let engine = model.engine
        let live = model.firstFrame && !model.failed

        if let engine {
            PlayerVideoSurface(engine: engine)
                .accessibilityElement()
                .accessibilityLabel("Video")
                .accessibilityIdentifier("player-video")
            if live, !engine.subtitleBitmaps.isEmpty {
                PlayerSubtitleBitmaps(engine: engine)
            }
        } else {
            Color.black
                .accessibilityElement()
                .accessibilityIdentifier("player-video")
        }

        #if os(iOS)
        if live {
            PlayerGesturePlane(
                onTap: { model.surfaceTap() },
                onDoubleTap: { x in model.surfaceDoubleTap(x: x, width: size.width) },
                onHoldBegan: { model.beginSpeedBoost() },
                onHoldEnded: { model.endSpeedBoost() },
                onSwipeBegan: {
                    adjustments.begin($0)
                    haptics.prepare(.endStop)
                },
                // one firm tap when the level hits 0 or 100%; none while it moves,
                // since the pill already tracks the finger.
                onSwipe: { if adjustments.update(fraction: $0) { haptics.play(.endStop) } },
                onSwipeEnded: { adjustments.end() }
            )
            .accessibilityHidden(true)
            PlayerVolumeHost(adjustments: adjustments)
                .frame(width: 1, height: 1)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        #endif

        if live {
            LinearGradient(stops: PlayerStyle.scrimStops, startPoint: .top, endPoint: .bottom)
                .opacity(model.controlsVisible ? 1 : 0)
                .animation(reduceMotion ? nil : PlayerStyle.ease(model.controlsVisible ? 0.2 : 0.16), value: model.controlsVisible)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }

        if live {
            let main = engine?.subtitleText ?? ""
            let second = model.secondarySubtitleText
            let placement = settings.secondarySubtitlePlacement
            // above stacks with the main block, so it moves with the chrome
            // lift. top is its own layer, fixed near the top of the picture.
            if !main.isEmpty || (!second.isEmpty && placement == .above) {
                subtitles(main, above: placement == .above ? second : "", layout: layout, size: size)
            }
            if !second.isEmpty, placement == .top {
                secondarySubtitleTop(second, layout: layout, size: size)
            }
        }

        if live {
            transport(layout: layout, size: size)
        }

        if live {
            PlayerSeekFeedback(feedback: model.seekFeedback, layout: layout, size: size)
        }

        if model.failed {
            errorOverlay(layout: layout)
        }

        PlayerLoadingView(metadata: model.metadata, active: !model.firstFrame && !model.failed)
            // A new episode brings its own artwork and wordmark.
            .id(model.item.id)
            .opacity(!model.firstFrame && !model.failed ? 1 : 0)
            // Never takes touches, so a tap during its fade reaches the picture.
            .allowsHitTesting(false)
            .accessibilityHidden(model.firstFrame || model.failed)
            .animation(reduceMotion ? nil : PlayerStyle.ease(model.firstFrame ? 0.3 : 0.24), value: model.firstFrame)

        topBar(layout: layout)

        if live, let engine {
            bottomChrome(engine: engine, layout: layout, size: size)
        }

        if live {
            continuation(layout: layout, size: size)
        }

        if live, let engine, let panel = model.drawer {
            PlayerDrawer(model: model, engine: engine, panel: panel, layout: layout)
                .id(panel)
                .zIndex(40)
        }

        if !BunoMoonbase.shared.floatingReactions.isEmpty {
            VStack(alignment: .trailing, spacing: 6) {
                Spacer()
                ForEach(BunoMoonbase.shared.floatingReactions) { item in
                    HStack(spacing: 6) {
                        Text(item.emoji).font(.title3)
                        if !item.displayName.isEmpty {
                            Text(item.displayName)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.white)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(.black.opacity(0.55), in: Capsule())
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .padding(.trailing, layout.horizontalInset + 8)
            .padding(.bottom, 120)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
            .allowsHitTesting(false)
            .animation(.spring(duration: 0.35), value: BunoMoonbase.shared.floatingReactions)
            .zIndex(35)
        }

        #if os(iOS)
        if osdLocked {
            ZStack(alignment: .topTrailing) {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture {
                        withAnimation(.easeOut(duration: 0.2)) { showUnlockHint = true }
                        Task { @MainActor in
                            try? await Task.sleep(for: .seconds(3))
                            withAnimation(.easeOut(duration: 0.2)) { showUnlockHint = false }
                        }
                    }
                if showUnlockHint {
                    PlayerChromeButton(
                        accessibilityLabel: "Unlock controls",
                        identifier: "player-osd-unlock",
                        on: true,
                        pill: true
                    ) {
                        osdLocked = false
                        showUnlockHint = false
                        model.showChrome()
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "lock.open.fill")
                                .font(.system(size: 14, weight: .semibold))
                            Text("Unlock")
                                .font(.subheadline.weight(.semibold))
                        }
                        .foregroundStyle(.black)
                    }
                    .padding(.top, layout.topPadding)
                    .padding(.trailing, layout.horizontalInset)
                    .transition(.opacity)
                }
            }
            .ignoresSafeArea()
            .zIndex(50)
        }
        #endif

        markers
    }

    // MARK: Subtitles

    private func subtitles(_ text: String, above: String, layout: PlayerLayoutMetrics, size: CGSize) -> some View {
        // Above the title and utility circles while the chrome shows.
        let tops = model.controlsVisible ? [identityTop, utilityCircleTop].compactMap { $0 } : []
        var raised = tops.isEmpty && !model.controlsVisible
            ? layout.subtitleBaseBottom
            : PlayerSubtitleStyle.raisedBottom(visibleChromeTops: tops, estimate: layout.subtitleRaisedBottom)
        // Beside the skip pill or Up Next card: narrower, so centered lines
        // stay clear of it, or above it when that would leave too little room.
        var maxWidth = size.width * PlayerSubtitleStyle.maxWidthFraction
        if let overlay = continuationFrame(layout: layout) {
            let clear = size.width - 2 * (overlay.trailingExtent + PlayerSubtitleStyle.chromeGap)
            if clear >= size.width * 0.45 {
                maxWidth = min(maxWidth, clear)
            } else {
                raised = max(raised, overlay.top + PlayerSubtitleStyle.chromeGap)
            }
        }
        let lift = max(0, raised - layout.subtitleBaseBottom)
        return VStack {
            Spacer(minLength: 0)
            // the second line sits right above the main block; with no main
            // cue it takes the place the main block would have
            if !above.isEmpty {
                secondarySubtitleText(above, layout: layout)
                    .frame(maxWidth: maxWidth)
                    .padding(.bottom, text.isEmpty ? 0 : 4)
            }
            if !text.isEmpty {
                PlayerSubtitleText(
                    text: text,
                    fontSize: layout.subtitleFontSize,
                    size: settings.subtitleSize,
                    color: settings.subtitleColor,
                    outline: settings.subtitleOutline
                )
                    .modifier(BunoSubtitleBox(style: subtitleBackground))
                    .frame(maxWidth: maxWidth)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, layout.horizontalInset)
        .padding(.bottom, layout.subtitleBaseBottom + subtitleRaise)
        .offset(y: -lift)
        .animation(reduceMotion ? nil : PlayerStyle.ease(0.2), value: lift)
        .animation(reduceMotion ? nil : PlayerStyle.ease(0.2), value: maxWidth)
        .allowsHitTesting(false)
    }

    // parity: player.subtitle-secondary
    /// The second track in the main subtitles' color, weight and outline,
    /// with its own size and opacity.
    private func secondarySubtitleText(_ text: String, layout: PlayerLayoutMetrics) -> some View {
        PlayerSubtitleText(
            text: text,
            fontSize: layout.subtitleFontSize,
            size: settings.secondarySubtitleSize,
            color: settings.subtitleColor,
            outline: settings.subtitleOutline
        )
        .opacity(Double(settings.secondarySubtitleOpacity) / 100)
        .accessibilityIdentifier("player-subtitle-secondary")
    }

    /// Near the top of the picture, about 8% down and inside the safe area.
    private func secondarySubtitleTop(_ text: String, layout: PlayerLayoutMetrics, size: CGSize) -> some View {
        VStack {
            secondarySubtitleText(text, layout: layout)
                .frame(maxWidth: size.width * PlayerSubtitleStyle.maxWidthFraction)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, layout.horizontalInset)
        .padding(.top, PlayerSubtitleStyle.secondaryTop(height: size.height, topInset: layout.drawerTopInset))
        .allowsHitTesting(false)
    }

    // MARK: Skip pill and Up Next

    /// The skip pill and the Up Next card's play button sit on the layout's
    /// thumb anchor (`PlayerLayoutMetrics.skipAnchor`), centered on it at
    /// the trailing edge. The anchor clears the chrome, so they stay in one
    /// place when the chrome shows or hides.
    private func continuation(layout: PlayerLayoutMetrics, size: CGSize) -> some View {
        let anchor = layout.skipAnchor
        let cardVisible = model.upNextVisible
        return ZStack {
            if let prompt = model.skipPrompt {
                PlayerSkipPill(prompt: prompt, visible: model.skipPillVisible, anchor: anchor) {
                    model.activateSkipPrompt()
                }
                .onGeometryChange(for: Double.self, of: { $0.size.width }) { pillWidth = $0 }
                .anchored(trailing: anchor.trailing, centerFromBottom: anchor.centerFromBottom)
            }
            if !model.sceneMatches.isEmpty, !cardVisible {
                BunoSceneMatchPill(model: model, anchor: anchor)
                    // one row above the skip pill, so both can show.
                    .anchored(trailing: anchor.trailing, centerFromBottom: anchor.centerFromBottom + anchor.pillHeight + 14)
            }
            if cardVisible, let next = model.nextEpisode {
                PlayerUpNextCard(model: model, next: next, layout: layout, availableWidth: size.width - anchor.trailing * 2)
                    .onGeometryChange(for: CGSize.self, of: { $0.size }) { upNextSize = $0 }
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.98, anchor: .trailing)))
                    .anchored(trailing: anchor.trailing, centerFromBottom: upNextCenter(layout: layout))
            }
        }
        .animation(PlayerStyle.ease(cardVisible ? 0.24 : 0.16), value: cardVisible)
        .accessibilityElement(children: .contain)
        .accessibilityHidden(model.drawer != nil)
        .zIndex(25)
    }

    /// The card's center: its play button on the thumb anchor, or just
    /// high enough that the card clears the utility circles, which it would
    /// otherwise cover when the chrome shows. It never moves with the chrome.
    private func upNextCenter(layout: PlayerLayoutMetrics) -> Double {
        let anchor = layout.skipAnchor
        let chromeTop = utilityCircleTop ?? layout.subtitleRaisedBottom
        return max(anchor.centerFromBottom, chromeTop + PlayerSubtitleStyle.chromeGap + upNextSize.height / 2).rounded()
    }

    /// Whether the Up Next card overlaps the center transport.
    private func upNextCoversTransport(layout: PlayerLayoutMetrics, size: CGSize) -> Bool {
        guard model.upNextVisible, let card = continuationFrame(layout: layout) else { return false }
        let halfWidth = layout.playButtonSize / 2 + layout.transportGap + layout.seekButtonSize
        let reachesAcross = size.width - card.trailingExtent < size.width / 2 + halfWidth
        let reachesUp = card.top > size.height / 2 - layout.playButtonSize / 2
        return reachesAcross && reachesUp
    }

    /// The visible pill or card: its top from the stage bottom, and how far
    /// it reaches in from the trailing edge. Nil when neither shows.
    private func continuationFrame(layout: PlayerLayoutMetrics) -> (top: Double, trailingExtent: Double)? {
        let anchor = layout.skipAnchor
        let size: CGSize
        if model.upNextVisible, upNextSize != .zero {
            size = upNextSize
        } else if model.skipPillVisible, pillWidth > 0 {
            size = CGSize(width: pillWidth, height: anchor.pillHeight)
        } else {
            return nil
        }
        let center = model.upNextVisible ? upNextCenter(layout: layout) : anchor.centerFromBottom
        return (center + size.height / 2, anchor.trailing + size.width)
    }

    // MARK: Center transport

    private func transport(layout: PlayerLayoutMetrics, size: CGSize) -> some View {
        // A landscape phone has no room for both: the Up Next card covers
        // the forward button, so the transport steps back while it shows.
        let visible = model.centerVisible && !upNextCoversTransport(layout: layout, size: size)
        let canSeek = model.engine?.canSeek ?? false
        let seekIcon = (layout.seekButtonSize * 0.5).rounded()
        let playIcon = (layout.playButtonSize * 0.42).rounded()
        let step = Int(PlayerTimelineMath.seekStep)
        let backStep = Int(PlayerTimelineMath.seekBackStep)
        return PlayerGlassGroup(spacing: 24) {
            HStack(spacing: layout.transportGap) {
                if model.live == nil {
                PlayerChromeButton(accessibilityLabel: "Back \(backStep) seconds", identifier: "player-back-10", size: layout.seekButtonSize, visible: visible, disabled: !canSeek) {
                    model.seek(by: -PlayerTimelineMath.seekBackStep)
                } label: {
                    if backStep == 10 {
                        PlayerIconView(icon: .seekBack, size: seekIcon)
                    } else {
                        Image(systemName: "gobackward.\(backStep)").font(.system(size: seekIcon, weight: .medium))
                    }
                }
                }

                PlayerChromeButton(
                    accessibilityLabel: model.isPlaying ? "Pause" : model.ended ? "Replay" : "Play",
                    identifier: "player-play-pause",
                    size: layout.playButtonSize,
                    visible: visible,
                    prominent: true,
                    haptic: .impact
                ) {
                    model.togglePlay()
                } label: {
                    if model.isPlaying {
                        PlayerIconView(icon: .pause, size: playIcon)
                    } else if model.ended {
                        PlayerIconView(icon: .replay, size: playIcon - 2)
                    } else {
                        // The triangle's optical center sits right of its box.
                        PlayerIconView(icon: .play, size: playIcon).padding(.leading, 3)
                    }
                }

                if model.live == nil {
                PlayerChromeButton(accessibilityLabel: "Forward \(step) seconds", identifier: "player-forward-10", size: layout.seekButtonSize, visible: visible, disabled: !canSeek) {
                    model.seek(by: PlayerTimelineMath.seekStep)
                } label: {
                    if step == 10 {
                        PlayerIconView(icon: .seekForward, size: seekIcon)
                    } else {
                        Image(systemName: "goforward.\(step)").font(.system(size: seekIcon, weight: .medium))
                    }
                }
                }
            }
        }
    }

    // MARK: Error

    private func errorOverlay(layout: PlayerLayoutMetrics) -> some View {
        ZStack {
            Color.black.opacity(0.92)
            VStack(spacing: 10) {
                Text(model.liveSourceDown ? "This channel's source is down" : "Could not play this stream")
                    .playerFont(.errorTitle)
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("player-error")
                Text(model.live == nil ? "Retry playback or go back to choose another stream."
                     : model.liveSourceDown ? "It isn't sending a stream right now. Pick another channel, or try again later."
                     : "BunoFlix couldn't open this channel. Retry, or go back and pick another.")
                    .playerFont(.errorDetail)
                    .foregroundStyle(.white.opacity(0.68))
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 320)
                    .padding(.bottom, 8)
                if model.live != nil, !model.liveSourceDown, let problem = model.liveProblem {
                    Text(problem)
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.5))
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 420)
                        .padding(.bottom, 8)
                }
                PlayerChromeButton(accessibilityLabel: "Retry playback", identifier: "player-retry", prominent: true, pill: true, haptic: .impact) {
                    model.retry()
                } label: {
                    HStack(spacing: 8) {
                        PlayerIconView(icon: .replay, size: 17)
                        Text("Retry").playerFont(.retry).foregroundStyle(.white)
                    }
                }
                if model.nuvio != nil {
                    Button("Choose another source") { model.onSourcesFailed?(model, "Pick another source.") }
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.white.opacity(0.8))
                        .padding(.top, 6)
                }
            }
            .padding(.horizontal, layout.horizontalInset)
        }
        .onAppear {
            // the overlay mounts once per failure, so this fires once per error
            PlayerHaptics.play(.failure)
            AccessibilityNotification.Announcement(model.liveSourceDown ? "This channel's source is down" : "Could not play this stream").post()
        }
    }

    // MARK: Top bar

    private var adjustKind: PlayerAdjustKind? {
        #if os(iOS)
        adjustments.kind
        #else
        nil
        #endif
    }

    @ViewBuilder private func adjustPill(_ kind: PlayerAdjustKind) -> some View {
        #if os(iOS)
        PlayerStatusPill {
            PlayerAdjustLevel(kind: kind, level: adjustments.level)
        }
        .transition(.opacity)
        .accessibilityHidden(true)
        #endif
    }

    private func topBar(layout: PlayerLayoutMetrics) -> some View {
        let live = model.firstFrame && !model.failed
        let buffering = live && (model.engine?.isBuffering ?? false)
        return VStack {
            HStack(spacing: 0) {
                PlayerChromeButton(accessibilityLabel: "Close player", identifier: "player-close", size: layout.chromeButtonSize, visible: model.controlsVisible) {
                    onClose()
                } label: {
                    PlayerIconView(icon: .close, size: layout.chromeIconSize)
                }

                Spacer(minLength: 0)

                #if os(iOS)
                PlayerGlassGroup(spacing: 6) {
                    HStack(spacing: 0) {
                        if live {
                            let partyOn = BunoSyncPlay.shared.inGroup
                            if model.live == nil, model.nuvio == nil, BunoPlayerPrefs.partyEnabled || partyOn {
                            PlayerChromeButton(
                                accessibilityLabel: "Watch party",
                                identifier: "player-party",
                                size: layout.chromeButtonSize,
                                visible: model.secondaryVisible,
                                on: partyOn
                            ) {
                                model.toggleDrawer(.party)
                            } label: {
                                Image(systemName: "person.2.fill")
                                    .font(.system(size: layout.chromeIconSize - 2, weight: .semibold))
                                    .foregroundStyle(PlayerChromeButtonStyle.glyphColor(on: partyOn))
                            }
                            }
                            if model.canChangeStreamingQuality {
                                PlayerChromeButton(
                                    accessibilityLabel: "Quality",
                                    identifier: "player-quality-button",
                                    size: layout.chromeButtonSize,
                                    visible: model.secondaryVisible,
                                    on: model.streamingQuality != .original
                                ) {
                                    model.toggleDrawer(.quality)
                                } label: {
                                    Image(systemName: "gauge.with.dots.needle.67percent")
                                        .font(.system(size: layout.chromeIconSize - 2, weight: .semibold))
                                        .foregroundStyle(PlayerChromeButtonStyle.glyphColor(on: model.streamingQuality != .original))
                                }
                            }
                            PlayerChromeButton(
                                accessibilityLabel: rotationLocked ? "Unlock rotation" : "Lock rotation",
                                identifier: "player-rotation-lock",
                                size: layout.chromeButtonSize,
                                visible: model.secondaryVisible,
                                on: rotationLocked
                            ) {
                                rotationLocked = PlayerOrientation.toggleLock()
                            } label: {
                                Image(systemName: "lock.rotation")
                                    .font(.system(size: layout.chromeIconSize - 2, weight: .semibold))
                                    .foregroundStyle(PlayerChromeButtonStyle.glyphColor(on: rotationLocked))
                            }
                            PlayerChromeButton(
                                accessibilityLabel: "Lock controls",
                                identifier: "player-osd-lock",
                                size: layout.chromeButtonSize,
                                visible: model.secondaryVisible,
                                on: osdLocked
                            ) {
                                osdLocked = true
                                showUnlockHint = true
                                model.chromeVisible = false
                                Task { @MainActor in
                                    try? await Task.sleep(for: .seconds(2.5))
                                    withAnimation(.easeOut(duration: 0.2)) { showUnlockHint = false }
                                }
                            } label: {
                                Image(systemName: "lock.fill")
                                    .font(.system(size: layout.chromeIconSize - 3, weight: .semibold))
                                    .foregroundStyle(PlayerChromeButtonStyle.glyphColor(on: osdLocked))
                            }
                        }
                        if live, airPlay.available || airPlay.active {
                            PlayerAirPlayButton(
                                routes: airPlay,
                                size: layout.chromeButtonSize,
                                iconSize: layout.chromeIconSize,
                                visible: model.secondaryVisible
                            )
                        }
                        if live, pip.isPossible || pip.isActive {
                            PlayerChromeButton(
                                accessibilityLabel: pip.isActive ? "Exit Picture in Picture" : "Picture in Picture",
                                identifier: "player-pip",
                                size: layout.chromeButtonSize,
                                visible: model.secondaryVisible,
                                on: pip.isActive
                            ) {
                                pip.toggle()
                            } label: {
                                PlayerIconView(icon: .pip, size: layout.chromeIconSize, color: PlayerChromeButtonStyle.glyphColor(on: pip.isActive))
                            }
                        } else {
                            Color.clear.frame(width: 48, height: 48).accessibilityHidden(true)
                        }
                    }
                }
                #else
                Color.clear.frame(width: 48, height: 48).accessibilityHidden(true)
                #endif
            }
            // centered on the whole bar, so a second control on the right
            // (airplay beside picture in picture) does not push it off center
            .overlay {
                ZStack {
                    if let adjusting = adjustKind {
                        adjustPill(adjusting)
                    } else if model.speedBoost {
                        PlayerStatusPill {
                            PlayerIconView(icon: .fastForward, size: 15)
                            PlayerStatusText(text: "2× speed")
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("player-speed-boost")
                    } else if buffering {
                        PlayerStatusPill {
                            ProgressView().controlSize(.small).tint(.white)
                            PlayerStatusText(text: "Buffering…")
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("player-buffering")
                    }
                }
                // a short fade: the level comes and goes with every swipe.
                .animation(.easeOut(duration: 0.15), value: adjustKind)
                .frame(maxWidth: .infinity)
                // clears two 48-point controls on either side
                .padding(.horizontal, 104)
                .allowsHitTesting(false)
                .accessibilityHidden(!model.speedBoost && !buffering)
            }
            .padding(.top, layout.topPadding)
            .padding(.horizontal, layout.horizontalInset - (48 - layout.chromeButtonSize) / 2)
            // Without a container, the spacer and placeholders around Close
            // join its accessibility frame, and VoiceOver and UI tests
            // activate it in the middle of the bar.
            .accessibilityElement(children: .contain)
            Spacer(minLength: 0)
        }
        .accessibilityHidden(model.drawer != nil)
        .zIndex(30)
    }

    // MARK: Bottom chrome

    private func bottomChrome(engine: any PlayerEngine, layout: PlayerLayoutMetrics, size: CGSize) -> some View {
        let secondary = model.secondaryVisible
        let controls = model.controlsVisible
        let slack = (max(48, layout.chromeButtonSize) - layout.chromeButtonSize) / 2
        let columns = PlayerClockFormat.columnWidths(duration: model.duration, fontScale: fontScale)

        return VStack(spacing: 0) {
            Spacer(minLength: 0)
            VStack(spacing: 0) {
                Group {
                    if layout.stackTitleAndTools {
                        VStack(alignment: .leading, spacing: 4) {
                            identity(layout: layout, stacked: true)
                                .onGeometryChange(for: Double?.self, of: { Self.distanceToStageBottom($0) }) { identityTop = $0 }
                            utilities(engine: engine, layout: layout)
                                .onGeometryChange(for: Double?.self, of: { [size = layout.chromeButtonSize] in Self.circleTop($0, circleSize: size) }) { utilityCircleTop = $0 }
                                .padding(.trailing, -slack)
                                .frame(maxWidth: .infinity, alignment: .trailing)
                        }
                    } else {
                        HStack(alignment: .bottom, spacing: 12) {
                            identity(layout: layout, stacked: false)
                                .onGeometryChange(for: Double?.self, of: { Self.distanceToStageBottom($0) }) { identityTop = $0 }
                                .frame(maxWidth: .infinity, alignment: .leading)
                            utilities(engine: engine, layout: layout)
                                .onGeometryChange(for: Double?.self, of: { [size = layout.chromeButtonSize] in Self.circleTop($0, circleSize: size) }) { utilityCircleTop = $0 }
                                .padding(.trailing, -slack)
                                .fixedSize()
                        }
                    }
                }
                .padding(.bottom, -4)

                Group {
                    if model.live != nil {
                        liveBar(layout: layout)
                    } else if layout.inlineSideTimes {
                        HStack(spacing: PlayerTimelineMath.timeGap) {
                            PlayerElapsedTime(model: model, duration: model.duration, width: columns.elapsed)
                            PlayerTimelineView(model: model, engine: engine, visible: controls, windowHeight: size.height,
                                               tablet: layout.tablet)
                            PlayerTrailingTime(model: model, duration: model.duration, width: columns.trailing)
                        }
                        .environment(\.layoutDirection, .leftToRight)
                    } else {
                        VStack(spacing: 0) {
                            PlayerTimelineView(model: model, engine: engine, visible: controls, windowHeight: size.height,
                                               tablet: layout.tablet)
                            HStack {
                                PlayerElapsedTime(model: model, duration: model.duration)
                                Spacer(minLength: 8)
                                PlayerTrailingTime(model: model, duration: model.duration)
                            }
                            .padding(.top, -6)
                        }
                    }
                }
                .opacity(controls ? 1 : 0)
                .animation(reduceMotion ? nil : PlayerStyle.ease(controls ? 0.2 : 0.16), value: controls)
                .allowsHitTesting(controls)
                .accessibilityHidden(!controls)
            }
            .padding(.horizontal, layout.horizontalInset)
            .padding(.bottom, layout.chromeBottomPadding)
        }
        .allowsHitTesting(controls || secondary)
        .accessibilityHidden(model.drawer != nil)
        .zIndex(20)
    }

    /// A live channel has no timeline: the Live badge and the channel list.
    private func liveBar(layout: PlayerLayoutMetrics) -> some View {
        HStack {
            #if os(iOS)
            LiveTag()
            Spacer(minLength: 8)
            PlayerChromeButton(accessibilityLabel: "Other channels", identifier: "player-channels", visible: model.controlsVisible, pill: true) {
                model.toggleDrawer(.channels)
            } label: {
                HStack(spacing: 7) {
                    PlayerIconView(icon: .listVideo, size: 17)
                    Text("Channels").playerFont(.retry).foregroundStyle(.white)
                }
            }
            #endif
        }
        .padding(.top, 6)
    }

    /// Distance from this view's top edge to the bottom of the player stage.
    nonisolated private static func distanceToStageBottom(_ proxy: GeometryProxy) -> Double? {
        guard let stage = proxy.bounds(of: .named(Self.stageSpace)), proxy.size.height > 0 else { return nil }
        return stage.maxY
    }

    /// The utility circles are centered in taller touch targets. Measure to
    /// the top of the circle the viewer sees.
    nonisolated private static func circleTop(_ proxy: GeometryProxy, circleSize: Double) -> Double? {
        distanceToStageBottom(proxy).map { $0 - max(0, (proxy.size.height - circleSize) / 2) }
    }

    private var fontScale: Double {
        #if os(iOS)
        UIFontMetrics.default.scaledValue(for: 1, compatibleWith: UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(dynamicTypeSize)))
        #else
        1
        #endif
    }

    private func identity(layout: PlayerLayoutMetrics, stacked: Bool) -> some View {
        let visible = model.secondaryVisible
        return VStack(alignment: .leading, spacing: 3) {
            if let line = model.metadata.metadataLine {
                Text(line)
                    .playerFont(.metadata)
                    .foregroundStyle(PlayerStyle.metadataColor)
                    .lineLimit(2)
                    .accessibilityIdentifier("player-metadata")
            }
            if let logo = model.metadata.logo {
                TitleWordmark(
                    url: logo,
                    title: model.metadata.title,
                    slot: CGSize(width: min(260, layout.titleFontSize * 9), height: layout.titleFontSize * 2.1),
                    alignment: .bottomLeading,
                    fallbackRole: .resumeWordmarkFallback,
                    fallbackColor: .white
                )
                .shadow(color: .black.opacity(0.45), radius: 6, y: 2)
                .accessibilityIdentifier("player-title")
            } else {
                Text(model.metadata.title)
                    .playerFont(.title(layout.titleFontSize))
                    .lineSpacing(max(0, layout.titleLineHeight - layout.titleFontSize * 1.2))
                    .foregroundStyle(.white)
                    .lineLimit(layout.titleMaxLines)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("player-title")
            }
        }
        .padding(.bottom, stacked ? 0 : 6)
        .opacity(visible ? 1 : 0)
        .animation(reduceMotion ? nil : PlayerStyle.ease(visible ? 0.18 : 0.12), value: visible)
        .accessibilityElement(children: .contain)
        .accessibilityHidden(!visible)
    }

    private func utilities(engine: any PlayerEngine, layout: PlayerLayoutMetrics) -> some View {
        let visible = model.secondaryVisible
        let fit = engine.videoFit
        return PlayerGlassGroup(spacing: 6) {
            HStack(spacing: 0) {
                // First, so the other controls keep their places.
                if let next = model.nextEpisode {
                    PlayerChromeButton(
                        accessibilityLabel: "Play next episode: \(next.name)",
                        identifier: "player-next-episode",
                        size: layout.chromeButtonSize,
                        visible: visible
                    ) {
                        model.playNext()
                    } label: {
                        PlayerIconView(icon: .skipForward, size: layout.chromeIconSize)
                    }
                }

                if !model.chapters.isEmpty {
                    PlayerChromeButton(accessibilityLabel: "Chapters", identifier: "player-chapters", size: layout.chromeButtonSize, visible: visible) {
                        model.toggleDrawer(.chapters)
                    } label: {
                        PlayerIconView(icon: .listVideo, size: layout.chromeIconSize)
                    }
                    .accessibilityValue(model.drawer == .chapters ? "Expanded" : "Collapsed")
                }

                PlayerChromeButton(
                    accessibilityLabel: "Video framing: \(fit.label). Switch to \(fit.next.label)",
                    identifier: "player-fit",
                    size: layout.chromeButtonSize,
                    visible: visible
                ) {
                    model.cycleVideoFit()
                } label: {
                    PlayerIconView(icon: fit.icon, size: layout.chromeIconSize)
                }

                if model.canChangeSpeed {
                    PlayerSpeedMenu(
                        rate: engine.rate,
                        speeds: engine.supportedSpeeds,
                        visible: visible,
                        size: layout.chromeButtonSize,
                        iconSize: layout.chromeIconSize,
                        onOpenChange: { model.setSpeedMenuOpen($0) }
                    ) { rate in
                        model.setSpeed(rate)
                    }
                    .equatable()
                }

                if model.hasTracks || model.canChangeStreamingQuality {
                    // White while subtitles are on: the glyph is the same in
                    // both states, so a faint tint over a bright picture
                    // could not show it.
                    let subtitlesOn = engine.selectedSubtitleTrackID != nil
                    PlayerChromeButton(
                        accessibilityLabel: "Audio & subtitles",
                        identifier: "player-tracks",
                        size: layout.chromeButtonSize,
                        visible: visible,
                        on: subtitlesOn
                    ) {
                        model.toggleDrawer(.tracks)
                    } label: {
                        PlayerIconView(icon: .captions, size: layout.chromeIconSize + 1, color: PlayerChromeButtonStyle.glyphColor(on: subtitlesOn))
                    }
                    .accessibilityValue("\(subtitlesOn ? "Subtitles on" : "Subtitles off"), \(model.drawer == .tracks ? "Expanded" : "Collapsed")")
                }
            }
        }
    }

    // MARK: Markers

    /// Invisible state markers for automated playback checks. Each exists
    /// only in its state. Hidden chrome stays in the tree UI tests read, so
    /// `player-chrome-visible` is how a test knows the chrome is up.
    /// VoiceOver skips the markers; UI tests and Maestro still find them.
    @ViewBuilder private var markers: some View {
        if model.firstFrame, !model.failed {
            Color.clear
                .frame(width: 4, height: 4)
                .accessibilityElement()
                .accessibilityLabel("First frame")
                .accessibilityIdentifier("player-first-frame")
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        if model.firstFrame, !model.failed, model.controlsVisible {
            Color.clear
                .frame(width: 4, height: 4)
                .accessibilityElement()
                .accessibilityLabel("Controls shown")
                .accessibilityIdentifier("player-chrome-visible")
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        if model.progressed {
            Color.clear
                .frame(width: 4, height: 4)
                .accessibilityElement()
                .accessibilityLabel("Playback progressed")
                .accessibilityIdentifier("player-progressed")
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

private extension PlayerVideoFit {
    var icon: PlayerIcon {
        switch self {
        case .fit: .fitScan
        case .fill: .fitCrop
        case .stretch: .fitStretch
        }
    }
}

#if os(iOS)
/// The video's gesture plane: tap toggles the chrome, a double tap on the
/// left or right third seeks 10 seconds (the middle plays or pauses), and a
/// hold plays at 2× until release. The second tap must land within 220 ms,
/// as in the mobile app. A vertical swipe changes brightness on the leading
/// half and volume on the trailing half. SwiftUI gestures, so the chrome
/// above it takes its own touches first.
private struct PlayerGesturePlane: View {
    let onTap: () -> Void
    let onDoubleTap: (Double) -> Void
    let onHoldBegan: () -> Void
    let onHoldEnded: () -> Void
    let onSwipeBegan: (PlayerAdjustKind) -> Void
    let onSwipe: (Double) -> Void
    let onSwipeEnded: () -> Void

    @GestureState private var holding = false
    @State private var pendingTap: Task<Void, Never>?
    @State private var lastTap: (time: TimeInterval, x: Double)?
    @State private var holdEndedAt: TimeInterval = 0
    @State private var holdActive = false
    @State private var swipe: Swipe = .undecided
    @State private var size: CGSize = .zero

    private enum Swipe: Equatable {
        case undecided
        case adjusting
        /// A drag that is not a vertical swipe, or began at an edge.
        case ignored
    }

    /// Swipes that start this close to the top or bottom edge belong to the
    /// system (Control Center, notifications, the Home indicator).
    static let edgeGuard = 44.0
    /// Travel before a drag counts as a swipe; less stays a tap or a hold.
    static let swipeSlop = 12.0

    var body: some View {
        Color.clear
            .contentShape(Rectangle())
            .onGeometryChange(for: CGSize.self, of: { $0.size }) { size = $0 }
            .gesture(SpatialTapGesture().onEnded { value in tap(x: value.location.x) })
            .simultaneousGesture(hold)
            .simultaneousGesture(verticalSwipe)
            .onChange(of: holding) { _, isHolding in
                if isHolding {
                    // a swipe already under way keeps the finger; no 2x on top of it.
                    guard swipe != .adjusting else { return }
                    pendingTap?.cancel()
                    lastTap = nil
                    holdActive = true
                    onHoldBegan()
                } else if holdActive {
                    holdActive = false
                    holdEndedAt = ProcessInfo.processInfo.systemUptime
                    onHoldEnded()
                }
            }
    }

    private var verticalSwipe: some Gesture {
        DragGesture(minimumDistance: Self.swipeSlop, coordinateSpace: .local)
            .onChanged { value in
                switch swipe {
                case .ignored:
                    return
                case .undecided:
                    let dx = value.translation.width, dy = value.translation.height
                    let y = value.startLocation.y
                    guard !holdActive, size.height > 0, abs(dy) > abs(dx),
                          y > Self.edgeGuard, y < size.height - Self.edgeGuard
                    else {
                        swipe = .ignored
                        return
                    }
                    swipe = .adjusting
                    pendingTap?.cancel()
                    lastTap = nil
                    onSwipeBegan(value.startLocation.x < size.width / 2 ? .brightness : .volume)
                    onSwipe(-dy / size.height)
                case .adjusting:
                    onSwipe(-value.translation.height / size.height)
                }
            }
            .onEnded { _ in
                if swipe == .adjusting { onSwipeEnded() }
                swipe = .undecided
            }
    }

    private var hold: some Gesture {
        LongPressGesture(minimumDuration: 0.38, maximumDistance: 28)
            .sequenced(before: DragGesture(minimumDistance: 0))
            .updating($holding) { value, state, _ in
                if case .second(true, _) = value { state = true }
            }
    }

    private func tap(x: Double) {
        let now = ProcessInfo.processInfo.systemUptime
        // The release that ends a hold is not a tap.
        guard now - holdEndedAt > 0.15 else { return }
        if let lastTap, now - lastTap.time <= 0.22 {
            self.lastTap = nil
            pendingTap?.cancel()
            onDoubleTap(x)
            return
        }
        lastTap = (now, x)
        pendingTap?.cancel()
        pendingTap = Task {
            try? await Task.sleep(for: .milliseconds(220))
            guard !Task.isCancelled else { return }
            lastTap = nil
            onTap()
        }
    }
}
#endif

private extension View {
    /// Centers the view on a point measured from the stage's bottom and
    /// trailing edges.
    func anchored(trailing: Double, centerFromBottom: Double) -> some View {
        self
            // The bottom guide is the vertical center, so the padding puts
            // the center on the anchor.
            .alignmentGuide(.bottom) { $0[VerticalAlignment.center] }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
            .padding(.trailing, trailing)
            .padding(.bottom, centerFromBottom)
    }
}

/// BunoFlix: an optional box behind text subtitles (Settings > Subtitles).
struct BunoSubtitleBox: ViewModifier {
    let style: String

    func body(content: Content) -> some View {
        if style == "off" {
            content
        } else {
            content
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(Color.black.opacity(style == "solid" ? 0.9 : 0.5),
                            in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
    }
}

/// BunoFlix: after Ask Buno jumps to a scene, an info button that says why it
/// picked this moment and "Not this scene?" for the next one. They show for a
/// while after each jump, and with the controls after that.
private struct BunoSceneMatchPill: View {
    let model: PlayerModel
    let anchor: PlayerSkipAnchor
    @State private var fresh = true
    @State private var showsWhy = false

    private var why: String {
        model.sceneMatches.indices.contains(model.sceneIndex) ? model.sceneMatches[model.sceneIndex].why : ""
    }

    var body: some View {
        let visible = model.firstFrame && (fresh || showsWhy || model.chromeVisible) && !model.failed
        HStack(spacing: 10) {
            PlayerChromeButton(
                accessibilityLabel: showsWhy ? "Hide why this moment" : "Why this moment",
                identifier: visible ? "player-scene-why" : nil,
                size: anchor.pillHeight,
                visible: visible,
                on: showsWhy
            ) {
                showsWhy.toggle()
            } label: {
                Image(systemName: "info")
                    .font(.system(size: anchor.fontSize, weight: .semibold))
                    .foregroundStyle(showsWhy ? Color.black : Color.white)
            }
            if model.sceneMatches.count > 1 {
                PlayerChromeButton(
                    accessibilityLabel: "Not this scene? Try the next match",
                    identifier: visible ? "player-next-scene" : nil,
                    visible: visible,
                    prominent: true,
                    pill: true,
                    haptic: .impact,
                    fadeIn: 0.24,
                    pillHeight: anchor.pillHeight
                ) {
                    model.nextSceneMatch()
                } label: {
                    Text("Not this scene? \(model.sceneIndex + 1) of \(model.sceneMatches.count)")
                        .playerFont(.skipPill(anchor.fontSize))
                        .foregroundStyle(.white)
                        .monospacedDigit()
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.horizontal, 2)
                }
            }
        }
        // drawn over the picture above the buttons, so opening it moves nothing.
        .overlay(alignment: .bottomTrailing) {
            if showsWhy, visible {
                Text(why)
                    .font(.footnote)
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(width: 300, alignment: .leading)
                    .padding(14)
                    .background(Color.black.opacity(0.78), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .padding(.bottom, anchor.pillHeight + 16)
                    .allowsHitTesting(false)
            }
        }
        .task(id: "\(model.sceneIndex)-\(model.firstFrame)") {
            guard model.firstFrame else { return }
            fresh = true
            try? await Task.sleep(for: .seconds(20))
            if !Task.isCancelled { fresh = false }
        }
    }
}
