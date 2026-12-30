import NavigatorKit
import SwiftUI
#if os(iOS)
import UIKit
#endif

// parity: home.hero
struct HeroCarousel: View {
    @Environment(AppModel.self) private var model
    @Environment(AppRouter.self) private var router
    @Environment(HapticsService.self) private var haptics
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.colorScheme) private var colorScheme

    let items: [CatalogEntry]
    let metrics: LayoutMetrics
    let signIn: () -> Void

    @State private var selectedID: String?
    @State private var frame: HeroFrame?
    @State private var ready: Set<String> = []
    @State private var warmRail = false
    @State private var details: [String: CatalogTitle] = [:]
    /// Titles whose fresh metadata already arrived during this visit.
    @State private var refreshed: Set<String> = []
    @State private var resolving = false
    @State private var playError: String?

    #if os(iOS)
    @State private var clock = HeroFrameClock()
    @State private var swipe: Swipe?
    @State private var settle: Settle?
    @State private var pending: Settle?
    @State private var railScrub: RailScrub?
    #endif

    private var selected: Int { items.firstIndex { $0.id == selectedID } ?? 0 }
    private var visible: HeroFrame {
        if let frame, frame.weights.count == items.count { return frame }
        return HeroFrame(count: items.count, selected: selected)
    }
    private var current: CatalogEntry { items[selected] }
    private var offsetDirection: Double { layoutDirection == .rightToLeft ? -1 : 1 }
    private var artworkHeight: CGFloat { max(1, metrics.heroHeight - 4) }
    private var backdropStretch: Bool { !reduceMotion && !LayoutMetrics.isTV }

    var body: some View {
        ZStack(alignment: .bottom) {
            artwork
            swipeSurface
            VStack(alignment: metrics.isWide ? .leading : .center, spacing: 0) {
                copy
                actions.padding(.top, 18)
                if items.count > 1 {
                    indicators.padding(.top, 12)
                        .frame(maxWidth: .infinity)
                }
            }
            .padding(.horizontal, metrics.heroPadding)
            .padding(.bottom, metrics.heroBottomGap)
        }
        .frame(height: metrics.heroHeight)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("home-hero")
        .task(id: "\(current.id)-\(model.metadataSettings.titleRevision)") {
            // The current slide first, then its neighbors, so a swipe lands on
            // the provider's backdrop instead of swapping to it on arrival.
            let metadata = model.metadataSettings.client
            for index in [selected, wrapped(selected + 1), wrapped(selected - 1)] {
                let entry = items[index]
                guard !refreshed.contains(entry.id) else { continue }
                await entry.loadHomeDetail(metadata: metadata) { details[entry.id] = $0 }
                guard !Task.isCancelled else { return }
                refreshed.insert(entry.id)
            }
        }
        .task(id: PlainLogoPrefetch(ids: items.map(\.id), light: colorScheme == .light)) {
            // In light mode, every slide's plain logo, current slide first.
            guard colorScheme == .light, !items.isEmpty else { return }
            let order = items.indices.map { wrapped(selected + $0) }
            let titles = order.compactMap { index in
                let entry = merged(items[index])
                return PlainLogoTitle(kind: entry.title.kind, imdbID: entry.title.id, tmdbID: entry.title.tmdbID)
            }
            await PlainLogos.shared.prefetch(titles, token: model.metadataSettings.preferences.tmdbToken)
        }
        .onChange(of: model.metadataSettings.titleRevision) {
            // The old provider's copy must not stay on screen or block the new one.
            details = [:]
            refreshed = []
        }
        .onChange(of: items.map(\.id)) { _, ids in
            details = details.filter { ids.contains($0.key) }
            refreshed = refreshed.filter { ids.contains($0) }
            resetMotion()
        }
        .onDisappear { resetMotion() }
        .alert("Could not start playback", isPresented: Binding(
            get: { playError != nil },
            set: { if !$0 { playError = nil } }
        )) {
            Button("OK") { playError = nil }
        } message: {
            Text(playError ?? "")
        }
    }

    /// Scrolling up moves the images slower than the page. Their light
    /// fade and the blend stay fixed to the hero.
    private var heroParallax: ArtworkParallax? {
        guard backdropStretch else { return nil }
        return ArtworkParallax { proxy in
            Motion.backdropParallaxOffset(scrolled: -proxy.frame(in: .named(HomeScrollSpace.viewport)).minY)
        }
    }

    private var artwork: some View {
        Palette.background
            .overlay(alignment: .top) {
                ZStack {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, entry in
                        // only the slide on screen and its neighbours stay built: every slide's
                        // parallax is worked out on each frame of a scroll.
                        if isNeighbor(index) || isPending(index) || visible.weights[index] > 0 {
                            // The provider's backdrop, as on the title page it opens.
                            HeroArtwork(entry: merged(entry), reveal: !warmRail && index == selected,
                                        parallax: heroParallax) { artworkReady(entry.id) }
                                .compositingGroup()
                                .opacity(visible.artworkOpacity(at: index))
                        }
                    }
                    HeroBlend(wide: metrics.isWide, light: colorScheme == .light)
                }
                .frame(height: artworkHeight)
                .clipped()
                .visualEffect { [backdropStretch, artworkHeight] content, proxy in
                    let pull = backdropStretch ? max(0, proxy.frame(in: .named(HomeScrollSpace.viewport)).minY) : 0
                    return content.scaleEffect(1 + pull / artworkHeight, anchor: .bottom)
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    /// Swiping changes the slide. A tap on the artwork, logo or text (the
    /// copy lets taps through) opens the title, as View does. VoiceOver uses
    /// View instead, so this layer stays hidden.
    private var swipeSurface: some View {
        Color.clear
            .contentShape(Rectangle())
            #if os(iOS)
            .gesture(HeroHorizontalPan(handle: handlePan))
            .onTapGesture {
                // A tap that stops a moving carousel only stops it.
                guard swipe == nil, settle == nil, pending == nil, railScrub == nil else { return }
                openCurrent()
            }
            #endif
            .accessibilityHidden(true)
    }

    private var copy: some View {
        ZStack(alignment: .bottomLeading) {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, entry in
                if warmRail || isNeighbor(index) || visible.copyWeights[index] > 0 {
                    // No text title while the provider's details may still bring a logo.
                    HeroCopy(entry: merged(entry), metrics: metrics,
                             waitsForLogo: merged(entry).title.logo == nil && !refreshed.contains(entry.id))
                        .opacity(pow(visible.copyWeights[index], 1.35))
                        .offset(x: reduceMotion ? 0 : visible.offsets[index] * offsetDirection * min(160, metrics.width * 0.32))
                        .accessibilityHidden(index != selected)
                        .accessibilityIdentifier("hero-current-\(index)")
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: metrics.isWide ? .leading : .center)
        .allowsHitTesting(false)
    }

    private var actions: some View {
        // One prominent action, as on the title page: Play gets the inverted
        // glass and leads. View, the owner-approved addition from mobile's
        // View-only hero, is a round glass icon button like the title page's
        // Like. Its icon is Info, not an arrow, because a lone arrow in a
        // carousel reads as "next slide".
        HStack(spacing: Spacing.m) {
            Button {
                if model.service == nil, !model.nuvioMode {
                    signIn()
                } else {
                    Task { await play() }
                }
            } label: {
                PlayActionLabel(isLoading: resolving)
            }
            .pillButton(.action, minWidth: ControlMetrics.pillMinWidth)
            .disabled(resolving)
            .accessibilityLabel("Play \(current.title.name)")
            .accessibilityIdentifier("hero-play-\(current.homeItem.id)")

            Button(action: openCurrent) {
                LucideIcon(.info, size: ControlMetrics.iconSize)
            }
            .glassIconButton()
            .accessibilityLabel("View \(current.title.name)")
            .accessibilityIdentifier("hero-view-\(current.homeItem.id)")
        }
    }

    /// The hero opens its title with the standard push, not the card zoom.
    /// It spans the full width from the top edge, so a zoom back to it cannot
    /// scale: it only crops the title page to the hero's height while the
    /// page's lower content fades over the rails.
    private func openCurrent() {
        haptics.play(.impact)
        // The page draws the hero's backdrop and logo from the image cache on
        // its first frame instead of fetching them again.
        let entry = merged(current)
        router.open(.title(for: entry.homeItem), artwork: .catalog(entry.title))
    }

    private var indicators: some View {
        #if os(iOS)
        PageDots(count: items.count, index: selected, weights: dotWeights, titles: items.map(\.title.name),
                 select: { pick($0) }, scrub: { scrub($0) }, release: { finishScrub($0) }, cancel: { finishScrub(selected) })
        #else
        PageDots(count: items.count, index: selected, weights: visible.weights, titles: items.map(\.title.name),
                 select: { pick($0) })
        #endif
    }

    private func merged(_ entry: CatalogEntry) -> CatalogEntry {
        // the memory copy covers a hero made again (Back to Home, a resize)
        // until this slide's own load lands.
        let detail = details[entry.id] ?? entry.memoryDetail(metadata: model.metadataSettings.client)
        return CatalogEntry(title: CatalogTitle.merge(entry.title, detail) ?? entry.title,
                            libraryItemID: entry.libraryItemID)
    }

    private func isPending(_ index: Int) -> Bool {
        #if os(iOS)
        pending?.index == index
        #else
        false
        #endif
    }

    private func isNeighbor(_ index: Int) -> Bool {
        [selected, wrapped(selected - 1), wrapped(selected + 1)].contains(index)
    }

    private func wrapped(_ index: Int) -> Int {
        (index % items.count + items.count) % items.count
    }

    private func artworkReady(_ id: String) {
        ready.insert(id)
        if id == current.id { warmRail = true }
        #if os(iOS)
        if let pending, items.indices.contains(pending.index), items[pending.index].id == id {
            self.pending = nil
            beginSettle(pending)
        }
        #endif
    }

    private func resetMotion() {
        frame = nil
        #if os(iOS)
        swipe = nil
        settle = nil
        pending = nil
        railScrub = nil
        clock.stop()
        #endif
    }

    private func pick(_ index: Int) {
        guard index != selected else { return }
        #if os(iOS)
        swipe = nil
        railScrub = nil
        beginSettle(Settle(from: visible, index: index, side: index > selected ? 1 : -1, mode: .tap, tick: true))
        #else
        selectedID = items[index].id
        #endif
    }

    private func play() async {
        if model.nuvioMode {
            guard !resolving else { return }
            haptics.play(.impact)
            resolving = true
            defer { resolving = false }
            let shown = merged(current)
            guard let target = await NuvioCatalog.playTarget(shown.homeItem, metadata: model.metadataSettings.client) else {
                playError = "Couldn't find an episode to play."
                return
            }
            router.open(.player(target, artwork: .catalog(shown.title)))
            return
        }
        guard let service = model.service, !resolving else { return }
        let item = current.homeItem
        // The hero's catalog artwork stands in for the library's on the
        // player's loading screen: the catalog summary has no library images.
        let shown = merged(current).title
        // the backdrop on screen, not the first candidate: when that one
        // failed the hero fell back to a later one, and the player would
        // load the failed one and draw black.
        let artwork = PlayerArtwork.catalog(shown)
        haptics.play(.impact)
        resolving = true
        defer { resolving = false }
        do {
            let target = try await service.playTarget(for: item)
            guard model.service?.session == service.session else { return }
            router.open(.player(target, artwork: artwork))
        } catch {
            playError = error.localizedDescription
        }
    }

    #if os(iOS)
    private struct Swipe {
        let from: HeroFrame
        let anchor: Int
        var target = 0.0
        var progress = 0.0
        /// The slide the presented midpoint currently points at.
        var detent: Int
    }

    private struct RailScrub {
        var detent: Int
        var position: Double
    }

    /// The dots sit under the finger during a scrub, even over slides whose
    /// artwork has not loaded. After a release onto such a slide, they stay
    /// on it until its artwork is ready and the settle begins.
    private var dotWeights: [Double] {
        if let railScrub { return HeroFrame.rail(count: items.count, position: railScrub.position).weights }
        if let pending, pending.mode.isScrub { return HeroFrame(count: items.count, selected: pending.index).weights }
        return visible.weights
    }

    private struct Settle {
        enum Mode {
            case swipe(velocity: Double)
            case tap
            case scrub

            var isScrub: Bool {
                if case .scrub = self { true } else { false }
            }

            var duration: Double {
                switch self {
                case .swipe: 0.33
                case .tap: 0.22
                case .scrub: 0.15
                }
            }

            func fraction(elapsed: Double) -> Double {
                let t = min(elapsed, duration)
                switch self {
                case let .swipe(velocity):
                    let decay = 22 - min(2.5, max(0, velocity))
                    let response = 1 - (1 + decay * t) * exp(-22 * t)
                    return response / (1 - (1 + decay * duration) * exp(-22 * duration))
                case .tap, .scrub:
                    return HeroMotion.easeOut(t / duration)
                }
            }
        }

        let from: HeroFrame
        let index: Int
        let side: Double
        let mode: Mode
        let tick: Bool
        var elapsed = 0.0
        var fraction = 0.0
    }

    private func handlePan(_ recognizer: UIPanGestureRecognizer) {
        guard items.count > 1 else { return }
        let width = max(1, metrics.width)
        let distance = -recognizer.translation(in: recognizer.view).x * offsetDirection / width
        let velocity = -recognizer.velocity(in: recognizer.view).x * offsetDirection / width
        switch recognizer.state {
        case .began:
            railScrub = nil
            settle = nil
            pending = nil
            swipe = Swipe(from: visible, anchor: selected, target: HeroMotion.drag(distance), detent: selected)
            clock.start(advanceFrame)
        case .changed:
            swipe?.target = HeroMotion.drag(distance)
        case .ended, .cancelled, .failed:
            guard let swipe else { return }
            self.swipe = nil
            let direction = recognizer.state == .ended ? HeroMotion.direction(distance: distance, velocity: velocity) : 0
            let index = wrapped(swipe.anchor + direction)
            let side = direction == 0 ? (distance < 0 ? 1.0 : -1.0) : Double(direction)
            let source = visible
            let initialVelocity = velocity * side / max(0.25, 1 - source.weights[index])
            beginSettle(Settle(from: source, index: index, side: side, mode: .swipe(velocity: initialVelocity),
                               tick: index != swipe.anchor && swipe.detent != index))
        default:
            break
        }
    }

    private func beginSettle(_ transition: Settle) {
        guard ready.contains(items[transition.index].id) || transition.index == selected else {
            pending = transition
            settle = nil
            clock.stop()
            return
        }
        pending = nil
        if transition.tick { haptics.play(.carousel) }
        selectedID = items[transition.index].id
        if reduceMotion {
            frame = nil
            settle = nil
            clock.stop()
        } else {
            settle = transition
            clock.start(advanceFrame)
        }
    }

    private func advanceFrame(_ delta: Double) {
        if var swipe {
            let index = wrapped(swipe.anchor + (swipe.target < 0 ? -1 : 1))
            let target = ready.contains(items[index].id) ? swipe.target : 0
            let step = min(0.15, delta * 9)
            swipe.progress += min(step, max(-step, target - swipe.progress))
            let direction = swipe.progress < 0 ? -1 : 1
            let incoming = wrapped(swipe.anchor + direction)
            frame = swipe.from.toward(incoming, side: Double(direction), fraction: abs(swipe.progress))
            // One tick each time the presented midpoint changes slide, back
            // to the anchor too. A small return margin absorbs finger jitter.
            let threshold = swipe.detent == incoming ? 0.46 : 0.5
            let detent = abs(swipe.progress) >= threshold ? incoming : swipe.anchor
            if detent != swipe.detent {
                haptics.play(.carousel)
                swipe.detent = detent
            }
            self.swipe = swipe
        } else if var settle {
            settle.elapsed += delta
            let desired = settle.elapsed >= settle.mode.duration ? 1 : settle.mode.fraction(elapsed: settle.elapsed)
            settle.fraction = min(desired, settle.fraction + min(0.15, delta * 9))
            if settle.fraction >= 1 {
                frame = nil
                self.settle = nil
                clock.stop()
            } else {
                frame = settle.from.toward(settle.index, side: settle.side, fraction: settle.fraction)
                self.settle = settle
            }
        }
    }

    /// The rail follows the finger directly, with no rate limit, as on mobile.
    /// A fast scrub reaches the end dots in the same frame as the finger.
    private func scrub(_ position: Double) {
        var scrub = railScrub ?? RailScrub(detent: selected, position: Double(selected))
        if railScrub == nil {
            swipe = nil
            settle = nil
            pending = nil
            clock.stop()
        }
        let detent = Int(position >= Double(scrub.detent) ? floor(position) : ceil(position))
        if detent != scrub.detent {
            haptics.play(.railDot)
            scrub.detent = detent
        }
        scrub.position = position
        railScrub = scrub
        let loaded = Set(items.indices.filter { ready.contains(items[$0].id) })
        frame = HeroFrame.rail(count: items.count, position: position, ready: loaded, fallback: selected)
    }

    private func finishScrub(_ index: Int) {
        let tick = index != (railScrub?.detent ?? selected) && index != selected
        railScrub = nil
        beginSettle(Settle(from: visible, index: index, side: index >= selected ? 1 : -1, mode: .scrub, tick: tick))
    }
    #endif
}

private struct PlainLogoPrefetch: Hashable {
    let ids: [String]
    let light: Bool
}

private struct HeroArtwork: View {
    let entry: CatalogEntry
    let reveal: Bool
    let parallax: ArtworkParallax?
    let ready: () -> Void

    var body: some View {
        ProgressiveArtwork(sources: ArtworkURL.hero(entry.title),
                           quality: .carousel, identity: entry.id, reveal: reveal, onReady: ready, parallax: parallax)
    }
}

private struct HeroCopy: View {
    let entry: CatalogEntry
    let metrics: LayoutMetrics
    var waitsForLogo = false

    var body: some View {
        VStack(alignment: metrics.isWide ? .leading : .center, spacing: 0) {
            TitleWordmark(
                url: entry.title.logo,
                title: entry.title.name,
                plainTitle: PlainLogoTitle(kind: entry.title.kind, imdbID: entry.title.id, tmdbID: entry.title.tmdbID),
                waitsForLogo: waitsForLogo,
                slot: CGSize(width: metrics.logoSize.width, height: (metrics.logoSize.height * 0.92).rounded()),
                alignment: metrics.isWide ? .bottomLeading : .bottom,
                canvasWidth: metrics.heroCopyWidth
            )
            .frame(height: metrics.logoSize.height, alignment: .bottom)

            MetadataLine(
                parts: HeroPresentation.metadata(for: entry.homeItem),
                role: metrics.isWide ? .metadataWide : .metadata,
                alignment: metrics.isWide ? .leading : .center
            )
            .padding(.top, metrics.heroIdentityGap)

            if metrics.isWide {
                Text(entry.title.overview ?? "")
                    .navigatorFont(.heroDescription)
                    .foregroundStyle(Palette.OnArtwork.description)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .topLeading)
                    .padding(.top, Spacing.m)
            }
        }
        .frame(width: metrics.heroCopyWidth, alignment: metrics.isWide ? .leading : .center)
    }
}

/// The hero's extra washes from `mobile/components/home/home-hero.tsx`: a
/// diagonal shade behind leading copy on wide windows, and in dark mode a
/// fade into the page background at the bottom edge.
private struct HeroBlend: View {
    let wide: Bool
    let light: Bool

    var body: some View {
        ZStack {
            if wide {
                let base = light ? Color.white : Color(hex: 0x0A0A0A)
                LinearGradient(
                    stops: [
                        .init(color: base.opacity(light ? 0.38 : 0.44), location: 0),
                        .init(color: base.opacity(light ? 0.14 : 0.16), location: 0.42),
                        .init(color: base.opacity(0), location: 1),
                    ],
                    startPoint: UnitPoint(x: 0, y: 0.7),
                    endPoint: UnitPoint(x: 0.8, y: 0.15)
                )
            }
            if !light {
                LinearGradient(
                    stops: [
                        .init(color: Palette.background.opacity(0), location: 0),
                        .init(color: Palette.background.opacity(0), location: 0.74),
                        .init(color: Palette.background.opacity(0.16), location: 0.89),
                        .init(color: Palette.background, location: 0.96),
                        .init(color: Palette.background, location: 1),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
        }
        .allowsHitTesting(false)
    }
}
