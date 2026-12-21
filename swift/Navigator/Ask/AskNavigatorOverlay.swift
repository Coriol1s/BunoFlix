#if os(iOS)
import NavigatorKit
import SwiftUI

// parity: ask.overlay
/// Ask Navigator as on the web: a floating glass composer above the
/// keyboard, with the conversation in a glass panel over it. The screen it
/// opened from stays dimmed behind, and a tap there closes it.
struct AskNavigatorOverlay: View {
    let actions: AskNavigatorActions
    let close: (AskDestination?) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The dim behind. It fades in at once, so the tap shows a result.
    @State private var dimmed = false
    /// The composer and the card over it. With a field, they wait for the
    /// keyboard: shown before it, the composer sat at its resting place
    /// for a few frames and then jumped onto the rising keyboard.
    @State private var panelShown = false
    /// A panel with no keyboard under it rises 16 points on its own. On a
    /// keyboard it only fades, as the keyboard already carries it up.
    @State private var panelLift: CGFloat = 16
    @State private var keyboardShown = false
    @State private var closing = false
    @State private var destination: AskDestination?
    @State private var waitingForFade = false
    @State private var waitingForKeyboard = false
    @State private var closed = false

    var body: some View {
        ZStack(alignment: .bottom) {
            Color.black.opacity(dimmed ? 0.3 : 0)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture { dismiss(nil) }
                .accessibilityHidden(true)
            // the home indicator's inset is ignored, so only the keyboard
            // is left in the proxy. both cases come from one layout pass,
            // so the gap changes with the keyboard's own animation
            GeometryReader { proxy in
                let keyboard = proxy.safeAreaInsets.bottom > 0
                Group {
                    if #available(iOS 26, *), hasComposer {
                        AskNavigatorPanel(actions: actions, closing: closing) { dismiss($0) }
                    } else {
                        AskUnavailableView(availability: AskAvailability.current)
                    }
                }
                .padding(.horizontal, Spacing.m)
                .padding(.bottom, keyboard ? Spacing.s : restingGap)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                .opacity(panelShown ? 1 : 0)
                // a fade alone with reduce motion
                .offset(y: reduceMotion ? 0 : panelLift)
            }
            .ignoresSafeArea(.container, edges: .bottom)
        }
        // voiceover's two-finger scrub closes it, as the dim area does
        .accessibilityAction(.escape) { dismiss(nil) }
        .onAppear {
            withAnimation(Motion.reveal) { dimmed = true }
            // the unavailable card has no field, so no keyboard comes
            if !hasComposer { revealPanel(onKeyboard: false) }
        }
        .task {
            // a hardware keyboard, or a field that did not take focus,
            // brings no keyboard: the panel then rises on its own
            guard (try? await Task.sleep(for: .seconds(0.4))) != nil else { return }
            revealPanel(onKeyboard: false)
        }
        // posted as the keyboard starts to rise, before its first frame
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
            keyboardShown = true
            revealPanel(onKeyboard: true)
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidHideNotification)) { _ in
            keyboardShown = false
            guard waitingForKeyboard else { return }
            waitingForKeyboard = false
            finishClosing()
        }
    }

    private var hasComposer: Bool {
        if #available(iOS 26, *) { return AskAvailability.current == .available }
        return false
    }

    private func revealPanel(onKeyboard: Bool) {
        guard !panelShown, !closing else { return }
        if onKeyboard {
            // the composer sits on the keyboard and rises with its own
            // curve, so the glass only fades in on top of that motion
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) { panelLift = 0 }
            withAnimation(Motion.easeOut(0.25)) { panelShown = true }
        } else {
            withAnimation(Motion.reveal) {
                panelShown = true
                panelLift = 0
            }
        }
    }

    private func dismiss(_ destination: AskDestination?) {
        guard !closing else { return }
        // closing drops the composer's focus, so the keyboard slides down
        // and the composer sinks with it as it fades. the cover leaves
        // only once the keyboard is down: removed while it was up, the
        // keyboard vanished in one frame
        closing = true
        self.destination = destination
        waitingForFade = true
        waitingForKeyboard = keyboardShown
        withAnimation(Motion.easeOut(0.15)) {
            dimmed = false
            panelShown = false
        } completion: {
            waitingForFade = false
            finishClosing()
        }
        guard waitingForKeyboard else { return }
        Task {
            // in case the keyboard never reports itself hidden
            try? await Task.sleep(for: .seconds(0.8))
            waitingForKeyboard = false
            finishClosing()
        }
    }

    private func finishClosing() {
        guard closing, !closed, !waitingForFade, !waitingForKeyboard else { return }
        closed = true
        close(destination)
    }
}

/// With the keyboard closed, the composer rests where iOS floats its tab
/// bar: 22 points above the screen edge, clear of the home indicator. The
/// safe area put it 42 points up, which left a band of empty space.
private let restingGap: CGFloat = 22

/// Radius of the composer capsule and the panel above it, so the two read
/// as one set.
private let askRadius: CGFloat = 26

/// How far the panel's content and the composer's mark sit in from the
/// glass, so both share one leading edge. More than the 16-point gap
/// between messages, so the messages read as inside the card. A 6-point
/// poster in a corner is concentric with the 26-point card.
private let askInset: CGFloat = 20

@available(iOS 26, *)
private struct AskNavigatorPanel: View {
    let actions: AskNavigatorActions
    /// True once the overlay starts to close.
    let closing: Bool
    let onDestination: (AskDestination) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(HapticsService.self) private var haptics
    @State private var conversation: AskNavigatorConversation?
    /// One ticker for the whole transcript, so a card and a piece of text
    /// that land together tick once.
    @State private var ticks: AskRevealTicks?
    @State private var draft = ""
    @State private var voice = BunoVoiceInput()
    @State private var transcriptHeight: CGFloat = 0
    /// The room above the composer. Past it, the transcript scrolls.
    @State private var transcriptRoom: CGFloat = .infinity
    @FocusState private var composerFocused: Bool

    var body: some View {
        VStack(spacing: Spacing.s) {
            if let conversation {
                if !conversation.messages.isEmpty {
                    // the card rises out of the composer it sits on
                    transcript(conversation)
                        // takes the room above the composer, so it can be
                        // measured; the empty part passes taps to the dim
                        .frame(maxHeight: .infinity, alignment: .bottom)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { transcriptRoom = $0 }
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.94, anchor: .bottom)))
                }
                composer(conversation)
            }
        }
        .animation(reduceMotion ? Motion.reveal : Motion.arrive, value: conversation?.messages.isEmpty)
        .onAppear {
            guard conversation == nil else { return }
            let conversation = AskNavigatorConversation(actions: actions)
            conversation.prewarm()
            conversation.haptics = haptics
            self.conversation = conversation
            ticks = AskRevealTicks(haptics: haptics)
            composerFocused = true
        }
        .onChange(of: conversation?.destination) { _, destination in
            if let destination { onDestination(destination) }
        }
        // the keyboard slides down with the overlay's fade; the overlay
        // waits for it before it leaves
        .onChange(of: closing) { _, closing in
            if closing {
                voice.stop()
                composerFocused = false
            }
        }
        .onDisappear { voice.stop() }
        .onChange(of: conversation?.isResponding) { was, now in
            // wakes the taptic engine while the model thinks, so the first
            // tick of the reply lands on its frame
            if now == true { haptics.prepare(.reveal) }
            // voiceover reads the finished reply, as a chat app would
            guard was == true, now == false, let reply = conversation?.messages.last,
                  reply.role == .navigator, !reply.text.isEmpty else { return }
            AccessibilityNotification.Announcement(reply.text).post()
        }
    }

    // MARK: Transcript

    private func transcript(_ conversation: AskNavigatorConversation) -> some View {
        let shape = RoundedRectangle(cornerRadius: askRadius, style: .continuous)
        return ScrollViewReader { reader in
            ScrollView {
                VStack(alignment: .leading, spacing: Spacing.l) {
                    ForEach(conversation.messages) { message in
                        AskMessageRow(message: message, working: conversation.isResponding && message.id == conversation.messages.last?.id,
                                      activity: conversation.activity) { entry in
                            conversation.open(entry)
                        }
                        .id(message.id)
                        .transition(arrival(for: message.role))
                    }
                }
                .padding(askInset)
                .frame(maxWidth: .infinity, alignment: .leading)
                .animation(reduceMotion ? Motion.reveal : Motion.arrive, value: conversation.messages.count)
                .environment(\.askRevealTicks, ticks)
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollDismissesKeyboard(.interactively)
            // pinned to the top while the card grows: the earlier lines
            // rise with its edge and new ones come up from below. pinned
            // to the bottom, the content jumped ahead of the growing card
            // and left it blank until the frame caught up
            .defaultScrollAnchor(.top, for: .sizeChanges)
            // hugs a short answer and scrolls a long one: as tall as its
            // content, up to the room above the composer
            .onScrollGeometryChange(for: CGFloat.self) { $0.contentSize.height } action: { _, height in
                // the card grows with its content instead of jumping a line
                // at a time; no overshoot, so its edge stays steady. the
                // whole change animates, not only the frame: an animation
                // on the frame alone left the glass, the clip and the
                // card's place to snap to the new size at once
                withAnimation(reduceMotion ? nil : Motion.arriveFrame) { transcriptHeight = height }
            }
            .frame(maxHeight: transcriptHeight)
            .onChange(of: transcriptHeight) {
                // only a transcript taller than its room scrolls to the
                // newest line, with the same spring the card grows by. the
                // last message, not a marker after it: a marker took the
                // list's 16-point spacing and padded the panel's bottom
                guard transcriptHeight > transcriptRoom + 0.5 else { return }
                withAnimation(reduceMotion ? nil : Motion.arriveFrame) {
                    reader.scrollTo(conversation.messages.last?.id, anchor: .bottom)
                }
            }
        }
        .clipShape(shape)
        .glassSurface(in: shape)
        // the web's teal beam while Navigator answers, on the card the
        // answer arrives in. on the thin composer the beam had too little
        // edge to show; the card appears with the question, so it is on
        // screen for the whole answer
        .navigatorBeam(active: conversation.isResponding, in: shape)
    }

    /// A question pops up from the composer's corner, as a sent message
    /// does in Messages. A reply only fades: its parts animate themselves.
    private func arrival(for role: AskMessage.Role) -> AnyTransition {
        guard !reduceMotion, role == .person else { return .opacity }
        return .opacity
            .combined(with: .scale(scale: 0.8, anchor: .bottomTrailing))
            .combined(with: .offset(y: 12))
    }

    // MARK: Composer

    /// The mark, field and send button share one glass capsule.
    private func composer(_ conversation: AskNavigatorConversation) -> some View {
        HStack(spacing: Spacing.m) {
            Image("ask-buno")
                .renderingMode(.template)
                .resizable()
                .scaledToFit()
                .frame(width: 22, height: 22)
                .foregroundStyle(Palette.foreground)
            TextField("", text: $draft, prompt: navigatorPrompt(placeholder))
                .foregroundStyle(Palette.foreground)
                .focused($composerFocused)
                .submitLabel(.send)
                .onSubmit { send(draft, in: conversation) }
                .accessibilityLabel("Message Buno")
                .accessibilityIdentifier("ask-composer")
            Button {
                haptics.play(.selection)
                voice.toggle { text, _ in
                    draft = text
                }
            } label: {
                Image(systemName: voice.isListening ? "mic.fill" : "mic")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(voice.isListening ? Color.red : Palette.mutedForeground)
                    .frame(width: 32, height: 32)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(voice.isListening ? "Stop voice input" : "Start voice input")
            .accessibilityIdentifier("ask-mic")
            AskSendButton(responding: conversation.isResponding, enabled: !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) {
                if conversation.isResponding {
                    haptics.play(.impact)
                    conversation.stop()
                } else {
                    // a light impact confirms the question went out; the
                    // keyboard's send key already clicks, so only the button plays it
                    haptics.play(.impact)
                    send(draft, in: conversation)
                }
            }
        }
        // 8 points around the 36-point send circle: concentric with the
        // 52-point capsule
        .glassField(leading: askInset, trailing: 4)
    }

    // the web composer's wording, scoped to what runs on this device
    private var placeholder: String {
        if let name = actions.context.name { return "Ask about \(name)…" }
        return "Ask about a movie or show…"
    }

    private func send(_ text: String, in conversation: AskNavigatorConversation) {
        voice.stop()
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !conversation.isResponding else { return }
        conversation.send(text)
        draft = ""
    }
}

/// Send, or Stop while Navigator answers. A ghost arrow while the field is
/// empty, as on the web, then a native glass circle tinted with the
/// foreground color, so it presses and flexes like the system's glass.
@available(iOS 26, *)
private struct AskSendButton: View {
    let responding: Bool
    let enabled: Bool
    let action: () -> Void

    var body: some View {
        let active = responding || enabled
        Button(action: action) {
            ZStack {
                if responding {
                    RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                        .fill(Palette.background)
                        .frame(width: 11, height: 11)
                } else {
                    LucideIcon(.arrowUp, size: 18, strokeWidth: 2.25)
                        .foregroundStyle(active ? Palette.background : Palette.mutedForeground)
                }
            }
            .frame(width: 36, height: 36)
            .glassEffect(active ? .regular.tint(Palette.foreground).interactive() : .identity, in: Circle())
            // a 44-point target inside the 52-point capsule
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
        }
        // the interactive glass is the press feedback
        .buttonStyle(.plain)
        .disabled(!active)
        .accessibilityLabel(responding ? "Stop response" : "Send message")
        .accessibilityIdentifier("ask-send")
    }
}

// MARK: Pieces

@available(iOS 26, *)
private struct AskMessageRow: View {
    let message: AskMessage
    let working: Bool
    let activity: String?
    let open: (CatalogEntry) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.askRevealTicks) private var ticks

    /// A title card drops into place from just above, a little small, and
    /// settles with the arrival spring.
    private var cardArrival: AnyTransition {
        reduceMotion ? .opacity : .opacity
            .combined(with: .scale(scale: 0.92, anchor: .top))
            .combined(with: .offset(y: -8))
    }

    var body: some View {
        switch message.role {
        case .person:
            Text(message.text)
                .navigatorFont(.body)
                .foregroundStyle(Palette.foreground)
                .padding(.horizontal, Spacing.m)
                .padding(.vertical, Spacing.s)
                // translucent, so the glass and the artwork behind it show
                // through, as the chips below a reply do
                .background(Palette.foreground.opacity(0.1), in: RoundedRectangle(cornerRadius: Radius.plate, style: .continuous))
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.leading, Spacing.huge)
                .accessibilityLabel("You: \(message.text)")
        case .navigator:
            // as on the web: the titles the reply used, then its words
            VStack(alignment: .leading, spacing: Spacing.m) {
                ForEach(message.results) { entry in
                    AskResultRow(entry: entry) { open(entry) }
                        .transition(cardArrival)
                        // a card ticks as it lands, as each piece of the reply's text does
                        .onAppear { ticks?.reveal() }
                }
                if message.text.isEmpty, working {
                    AskWorking(activity: activity)
                        // a new status line under each new card: sliding
                        // down, the old one crossed the card as it came in.
                        // the old one leaves in a tenth of a second; with
                        // no fade it stayed for the whole spring
                        .id(message.results.count)
                        .transition(.asymmetric(insertion: .opacity,
                                                removal: .opacity.animation(.easeOut(duration: 0.1))))
                } else if !message.text.isEmpty {
                    // writes itself in, a piece at a time
                    AskStreamingText(text: message.text)
                        .navigatorFont(.body)
                        .foregroundStyle(Palette.foreground)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .animation(reduceMotion ? Motion.reveal : Motion.arrive, value: message.results.count)
            .animation(Motion.reveal, value: message.text.isEmpty)
        }
    }
}

/// The status line while the model or a tool works.
private struct AskWorking: View {
    let activity: String?

    var body: some View {
        // the web's gap-2.5 between the loader and the label
        HStack(spacing: 10) {
            AskPixelLoader()
            // the same glint as "Finding versions" on a title page, at the
            // web's medium weight; regular read thin on the glass. the
            // reply's size and line, so the reply takes its place without
            // a jump in size or height
            ShimmerText(text: activity ?? "Thinking", role: .bodyMedium)
                .contentTransition(.opacity)
                .animation(Motion.select, value: activity)
        }
    }
}

/// The web's working mark (activity-status.tsx): a 3 by 3 grid of
/// 4.5-point dots that light up in a wave shaped like a chevron, so the
/// status reads as moving forward. Each cell runs the web's
/// `navigator-pixel-on` keyframes: 15% opacity, up to full by 18% of the
/// 650 ms cycle, held to 42%, then back down. Reduce Motion leaves the
/// cells still, as the web does.
private struct AskPixelLoader: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    // the wave starts as the mark appears, as css delays do
    @State private var start = Date.now

    // the web's 4 px cells sit beside 14 px text; scaled up for the 16 pt
    // label, the grid spans its capitals and descenders
    private static let cell: CGFloat = 4.5
    private static let gap: CGFloat = 1.5
    private static let period = 0.65
    private static let base = 0.15

    var body: some View {
        TimelineView(.animation(paused: reduceMotion)) { context in
            let elapsed = reduceMotion ? -1 : context.date.timeIntervalSince(start)
            Grid(horizontalSpacing: Self.gap, verticalSpacing: Self.gap) {
                ForEach(0..<3, id: \.self) { row in
                    GridRow {
                        ForEach(0..<3, id: \.self) { column in
                            // dots, not the web's 1-pixel-radius squares:
                            // ios draws its own status marks (typing
                            // dots, page dots) round
                            Circle()
                                .fill(Palette.foreground)
                                .frame(width: Self.cell, height: Self.cell)
                                .opacity(Self.opacity(row: row, column: column, elapsed: elapsed))
                        }
                    }
                }
            }
        }
        .accessibilityHidden(true)
    }

    /// The middle row leads and the outer rows trail by 90 ms a step, so
    /// the lit cells form a ">" that travels left to right.
    private static func opacity(row: Int, column: Int, elapsed: Double) -> Double {
        let delay = Double(column + abs(row - 1)) * 0.09
        // before its delay a cell rests at the base, as css does
        guard elapsed >= delay else { return base }
        let phase = (elapsed - delay).truncatingRemainder(dividingBy: period) / period
        // smoothstep stands in for the css ease-in-out of each segment
        func ease(_ t: Double) -> Double { t * t * (3 - 2 * t) }
        switch phase {
        case ..<0.18: return base + (1 - base) * ease(phase / 0.18)
        case ..<0.42: return 1
        default: return 1 - (1 - base) * ease((phase - 0.42) / 0.58)
        }
    }
}

/// A title the reply used, drawn like the top of its title page: the
/// type and genres, then the same glass fact chips. A tap opens the page.
private struct AskResultRow: View {
    let entry: CatalogEntry
    let action: () -> Void

    @Environment(AppModel.self) private var app
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The full title. Search results carry no genres, runtime or ratings,
    /// so the row loads them itself instead of slowing the request down.
    @State private var details: CatalogTitle?

    private var title: CatalogTitle { details ?? entry.title }

    var body: some View {
        Button(action: action) {
            // centered on the poster, as one block beside it
            HStack(alignment: .center, spacing: Spacing.m) {
                ArtworkImage(sources: ArtworkURL.candidates([title.poster], usage: .poster, pixelWidth: 52 * displayScale))
                    // as tall as the text block beside it, so neither
                    // leaves a gap above and below the other
                    .frame(width: 52, height: 78)
                    .clipShape(RoundedRectangle(cornerRadius: Radius.small, style: .continuous))
                VStack(alignment: .leading, spacing: Spacing.s) {
                    // the name and its identity line read as one group;
                    // the chips sit apart from them
                    VStack(alignment: .leading, spacing: Spacing.xxs) {
                        Text(title.name)
                            .navigatorFont(.bodyMedium)
                            .foregroundStyle(Palette.foreground)
                            .lineLimit(2)
                        MetadataLine(parts: identity, color: Palette.mutedForeground,
                                     separatorColor: Palette.mutedForeground, alignment: .leading)
                    }
                    TitleFacts(content: facts)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .contentShape(Rectangle())
        }
        .cardButton()
        .accessibilityElement(children: .combine)
        .accessibilityHint("Opens the title page")
        .accessibilityIdentifier("ask-result")
        .animation(reduceMotion ? nil : Motion.reveal, value: details?.id)
        .task(id: entry.id) {
            // tied titles arrive with details already loaded
            guard entry.title.genres == nil else { return details = entry.title }
            let full = try? await app.metadataSettings.client.title(kind: entry.title.kind, imdbID: entry.title.id)
            details = CatalogTitle.merge(entry.title, full) ?? entry.title
        }
    }

    /// "TV show · Drama · Mystery", the title page's identity line.
    private var identity: [String] {
        var item = MediaItem(id: title.id, kind: title.kind == .movie ? .movie : .series, name: title.name, overview: nil, year: title.year)
        item.genres = title.genres ?? []
        return HeroPresentation.metadata(for: item, rating: false)
    }

    /// The title page's chips: release, seasons or runtime, IMDb and the
    /// age rating.
    private var facts: TitleFacts.Content {
        var content = TitleFacts.Content()
        content.release = TitleFormat.titleRelease(date: TitleFormat.day(title.releaseDate), year: title.year)
        if title.kind == .series {
            content.seasons = TitleFormat.seasonCount(title.seasons?.map(\.number) ?? [])
        } else {
            content.runtime = TitleFormat.runtime(title.runtimeLabel)
        }
        content.imdb = TitleFormat.rating(title.imdbRating)
        content.certification = title.certification
        return content
    }
}

// parity: ask.availability
private struct AskUnavailableView: View {
    let availability: AskAvailability

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            HStack(spacing: Spacing.s) {
                Image("ask-buno")
                    .renderingMode(.template)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 20, height: 20)
                    .foregroundStyle(Palette.foreground)
                Text(title)
                    .navigatorFont(.headline)
                    .foregroundStyle(Palette.foreground)
            }
            Text(message)
                .navigatorFont(.caption)
                .foregroundStyle(Palette.mutedForeground)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(askInset)
        .glassSurface(in: RoundedRectangle(cornerRadius: askRadius, style: .continuous))
    }

    private var title: String {
        availability == .preparing ? "Apple Intelligence is getting ready" : "Turn on Apple Intelligence"
    }

    private var message: String {
        availability == .preparing
            ? "Ask Buno runs on Apple’s on-device model, which is still downloading. Try again in a few minutes."
            : "Ask Buno runs on Apple’s on-device model. Turn on Apple Intelligence in the Settings app to use it."
    }
}

// MARK: Reveal ticks

/// A light tick each time a piece of a reply or a result card animates in,
/// so the answer can be felt as it writes itself. The throttle keeps a fast
/// stream from buzzing. Ticks follow the Haptic feedback setting.
@MainActor
final class AskRevealTicks {
    private let haptics: HapticsService
    private var throttle = HapticThrottle()

    init(haptics: HapticsService) {
        self.haptics = haptics
    }

    /// Plays a tick for one reveal, unless the last tick was too recent.
    func reveal() {
        guard throttle.allows(at: .now) else { return }
        haptics.play(.reveal)
    }
}

extension EnvironmentValues {
    /// The live conversation's reveal ticks. Nil outside it, so previews
    /// and other uses of the transcript views play nothing.
    @Entry var askRevealTicks: AskRevealTicks?
}

// MARK: Context

extension AskContext {
    /// The title page's title. A library page can play; a catalog page can
    /// only answer questions and open other titles.
    @MainActor
    init(page model: TitleModel) {
        let libraryItem = model.isCatalog ? nil : model.item
        var title = model.details?.metadata ?? model.catalog?.title
        if title == nil, let details = model.details {
            // a library title with no provider match still has facts
            var fallback = CatalogTitle(id: details.imdbID ?? details.item.id,
                                        kind: details.item.kind == .movie ? .movie : .series, name: details.item.name)
            fallback.year = details.item.year
            fallback.overview = details.overview
            fallback.certification = details.certification
            fallback.runtimeLabel = details.runtimeLabel
            fallback.genres = details.genres
            fallback.imdbRating = details.communityRating
            fallback.people = details.people
            title = fallback
        }
        self.init(title: title, libraryItem: libraryItem)
    }
}
#endif
