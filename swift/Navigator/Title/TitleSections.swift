import NavigatorKit
import SwiftUI

// MARK: Actions

/// Play (or Resume) with a version chooser beside it, then Shuffle for
/// shows, Watched and the local Like (`detail-actions.tsx`). Play starts
/// the server's default version at once; the chevron opens the Streams
/// page to choose one.
struct TitleActions: View {
    let verb: String
    let detail: String?
    let isLoading: Bool
    let canPlay: Bool
    // parity: title.shuffle
    let showsShuffle: Bool
    let canShuffle: Bool
    let liked: Bool
    /// How far into what Play starts, once started.
    var progress: (fraction: Double, left: TimeLeftLabel)?
    /// Whether the title is marked watched. Nil hides the button.
    var watched: Bool?
    /// The signed-in library does not have this title.
    var missing = false
    let play: () -> Void
    let shuffle: () -> Void
    let like: () -> Void
    var toggleWatched: () -> Void = {}
    /// Opens the Streams page. Nil hides the chevron.
    var chooseStream: (() -> Void)?
    /// The Streams page is loading after the chevron.
    var isChoosing = false
    /// A secondary action, such as Download. When set, Play and the
    /// chevron take the first row and this leads a second row with
    /// Shuffle, Watched and Like, so the primary action stands apart.
    var secondary: AnyView?
    /// Seerr's slot: the Request pill in place of "Not in your Jellyfin
    /// library" for a missing title. A library show asks for more seasons
    /// from the episode rail's season header instead. Nil leaves the row alone.
    var request: AnyView?
    /// BunoFlix: the admin menu, last in the row. Nil without the rights.
    var admin: AnyView?
    /// Nuvio mode: the heart saves to its library, and the chevron lists sources.
    var nuvio = false
    /// Another place to play from, on a row of its own.
    var other: (title: String, symbol: String, open: () -> Void)?

    @Environment(HapticsService.self) private var haptics
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.usesLiquidGlass) private var usesLiquidGlass

    var body: some View {
        VStack(spacing: Spacing.m) {
            rows
            if let other {
                Button {
                    haptics.play(.selection)
                    other.open()
                } label: {
                    Label(other.title, systemImage: other.symbol)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity)
                }
                .pillButton(.secondary)
                .accessibilityIdentifier("title-other-source")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("title-actions")
    }

    private var rows: some View {
        Group {
            if let secondary, !missing {
                // The rows sit farther apart than the buttons in a row, so
                // they read as two groups.
                VStack(spacing: Spacing.m) {
                    HStack(spacing: Spacing.s) {
                        playButton
                        chooserButton
                    }
                    HStack(spacing: Spacing.s) {
                        secondary
                        shuffleButton
                        markButtons
                    }
                }
            } else {
                HStack(spacing: Spacing.s) {
                    if missing {
                        // with seerr connected, the request pill takes the place of the note that the title is missing
                        if let request { request } else { notInLibrary }
                    } else {
                        playButton
                        chooserButton
                    }
                    shuffleButton
                    markButtons
                }
            }
        }
    }

    @ViewBuilder
    private var chooserButton: some View {
        if let chooseStream, !missing {
            Button {
                guard !isChoosing else { return }
                haptics.play(.selection)
                chooseStream()
            } label: {
                ZStack {
                    LucideIcon(.chevronDown, size: ControlMetrics.iconSize, strokeWidth: ControlMetrics.actionIconStroke)
                        .opacity(isChoosing ? 0 : 1)
                    if isChoosing { ProgressView() }
                }
            }
            .glassIconButton()
            // The Streams page zooms out of the chevron and back into it.
            .zoomSource(StreamZoom.play, cornerRadius: ControlMetrics.minHeight / 2, style: .circular, clipsContent: false)
            .disabled(!canPlay)
            .accessibilityLabel(nuvio ? "Choose a source" : "Choose a version")
            .accessibilityValue(isChoosing ? "Loading" : "")
            .accessibilityIdentifier("title-streams")
        }
    }

    @ViewBuilder
    private var shuffleButton: some View {
        if showsShuffle && !missing {
            Button {
                haptics.play(.selection)
                shuffle()
            } label: {
                LucideIcon(.shuffle, size: ControlMetrics.iconSize, strokeWidth: ControlMetrics.actionIconStroke)
            }
            .glassIconButton()
            .zoomSource(StreamZoom.shuffle, cornerRadius: ControlMetrics.minHeight / 2, style: .circular, clipsContent: false)
            .disabled(!canShuffle)
            .accessibilityLabel("Choose a random episode")
            .accessibilityIdentifier("title-shuffle")
        }
    }

    @ViewBuilder
    private var markButtons: some View {
        if let watched, !missing {
            Button {
                // the state the tap is about to set
                haptics.play(watched ? .toggleOff : .toggleOn)
                toggleWatched()
            } label: {
                LucideIcon(.check, size: ControlMetrics.iconSize, strokeWidth: ControlMetrics.actionIconStroke)
                    .foregroundStyle(watched ? Palette.primary : Palette.foreground)
            }
            .glassIconButton()
            .accessibilityLabel(watched ? "Mark as unwatched" : "Mark as watched")
            .accessibilityAddTraits(watched ? .isSelected : [])
            .accessibilityIdentifier("title-watched")
        }

        Button {
            haptics.play(liked ? .toggleOff : .toggleOn)
            like()
        } label: {
            LucideIcon(.heart, size: ControlMetrics.iconSize, strokeWidth: ControlMetrics.actionIconStroke, filled: liked)
                .foregroundStyle(liked ? Palette.primary : Palette.foreground)
        }
        .glassIconButton()
        .accessibilityLabel(nuvio ? (liked ? "Remove from library" : "Add to library") : (liked ? "Remove local like" : "Like this title"))
        .accessibilityAddTraits(liked ? .isSelected : [])
        .accessibilityIdentifier("title-like")

        if let admin, !missing { admin }
    }

    private var playButton: some View {
        styledPlayButton
            // Loading keeps the button enabled and ignores taps instead:
            // disabled native glass turns grey for the moment it loads.
            .disabled(!canPlay)
            .accessibilityLabel(([detail.map { "\(verb) \($0)" } ?? verb] + [progress?.left.spoken].compactMap { $0 }).joined(separator: ", "))
            .accessibilityValue(isLoading ? "Loading" : "")
            .accessibilityHint(canPlay ? (chooseStream == nil ? "Find streams" : "Plays the default version") : "No episode is available to select")
            .accessibilityIdentifier("title-play")
    }

    @ViewBuilder
    private var styledPlayButton: some View {
        let button = Button {
            guard !isLoading else { return }
            haptics.play(.impact)
            play()
        } label: {
            PlayActionLabel(verb: verb, detail: detail, isLoading: isLoading,
                            progress: progress.map { ($0.fraction, $0.left.label) })
                .frame(maxWidth: .infinity)
        }

        #if os(iOS)
        if #available(iOS 26, *), usesLiquidGlass {
            let colors = Palette.Action.colors(for: colorScheme)
            button
                .buttonStyle(.glassProminent)
                .buttonBorderShape(.capsule)
                .controlSize(.large)
                .navigatorFont(.action)
                .lineLimit(1)
                .foregroundStyle(colors.label)
                .tint(colors.fill)
                .environment(\.pillLabel, colors.label)
                .environment(\.pillDetail, colors.detail)
                .environment(\.colorScheme, colors.glassScheme)
        } else {
            button.pillButton(.action)
        }
        #else
        button.pillButton(.action)
        #endif
    }

    /// The same glass as Like, disabled: there is nothing to play.
    private var notInLibrary: some View {
        Button {} label: {
            HStack(spacing: Spacing.s) {
                LucideIcon(.serverOff, size: ControlMetrics.iconSize)
                Text("Not in your Jellyfin library")
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
        }
        .pillButton(.secondary)
        .disabled(true)
        .accessibilityHint("Add this title to your Jellyfin server to play it")
        .accessibilityIdentifier("detail-not-in-library")
    }
}

// MARK: Synopsis

/// A description clamped to three lines, like the App Store and the Apple
/// TV app (`synopsis.tsx`). When it is longer, the whole block toggles it
/// and a "More" label sits on a fade at the end of the third line.
struct Synopsis: View {
    let text: String
    var identifier = "title-overview"

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var expanded = false
    @State private var fullHeight: CGFloat = 0
    @State private var clampedHeight: CGFloat = 0

    private var truncates: Bool { fullHeight > clampedHeight + 1 }

    var body: some View {
        Button {
            guard truncates || expanded else { return }
            withAnimation(reduceMotion ? nil : Motion.expand) { expanded.toggle() }
        } label: {
            Text(text)
                .navigatorFont(.synopsis)
                .foregroundStyle(Palette.foreground)
                .multilineTextAlignment(.leading)
                .lineLimit(expanded ? nil : 3)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { if !expanded { clampedHeight = $0 } }
                .background(alignment: .top) {
                    Text(text)
                        .navigatorFont(.synopsis)
                        .fixedSize(horizontal: false, vertical: true)
                        .hidden()
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { fullHeight = $0 }
                }
                .overlay(alignment: .bottomTrailing) {
                    if truncates && !expanded {
                        more.transition(.opacity.animation(.easeOut(duration: 0.1)))
                    }
                }
                .clipped()
                .contentShape(Rectangle())
        }
        .buttonStyle(SynopsisPressStyle())
        .disabled(!truncates && !expanded)
        .accessibilityLabel(text)
        .accessibilityHint(truncates || expanded ? (expanded ? "Shows less of the description" : "Shows the full description") : "")
        .accessibilityIdentifier(identifier)
    }

    private var more: some View {
        HStack(spacing: 0) {
            LinearGradient(colors: [Palette.background.opacity(0), Palette.background], startPoint: .leading, endPoint: .trailing)
                .frame(width: 48)
            Text("More")
                .navigatorFont(TypeRole.synopsis.face(.semibold))
                .foregroundStyle(Palette.foreground)
                .padding(.leading, Spacing.xs)
                .background(Palette.background)
        }
        .fixedSize()
        .accessibilityHidden(true)
    }
}

private struct SynopsisPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.7 : 1)
    }
}

// MARK: Credits

// parity: title.cast
/// Creator, Director and Writer beside a label column as wide as
/// the longest label. The block fills the content column and reads from the
/// leading edge, even on phones where the facts above it are centered. At
/// large text sizes the values stack under their labels.
struct TitleCredits: View {
    let creators: [String]
    let directors: [String]
    let writers: [String]
    let width: CGFloat

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    /// Each row's label and values, in order. A label is plural for more
    /// than one value.
    private var rows: [(label: String, values: [String])] {
        [("Creator", creators), ("Director", directors), ("Writer", writers)]
            .filter { !$0.1.isEmpty }
            .map { ($0.1.count > 1 ? "\($0.0)s" : $0.0, $0.1) }
    }

    /// The gap between the label column and the values.
    private static let columnGap = Spacing.s

    /// Medium labels: muted gray at regular weight reads thin. Same size and
    /// line as the values.
    private static let labelRole = TypeRole.metadata

    private var labels: [String] { rows.map(\.label) }

    /// The longest label at the current text size.
    private var labelWidth: CGFloat {
        let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(dynamicTypeSize))
        let font = UIFontMetrics(forTextStyle: .subheadline)
            .scaledFont(for: Self.labelRole.uiFont(scaled: false), compatibleWith: traits)
        return labels.map { ceil(($0 as NSString).size(withAttributes: [.font: font]).width) }.max() ?? 0
    }

    var body: some View {
        let labelWidth = labelWidth
        let stacked = labelWidth + Self.columnGap > width * 0.3
        VStack(alignment: .leading, spacing: Spacing.s) {
            ForEach(rows, id: \.label) { row in
                self.row(row.label, labelWidth: labelWidth, stacked: stacked) { value(row.values) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityIdentifier("title-credits")
    }

    private func value(_ names: [String]) -> some View {
        Text(names.joined(separator: ", "))
            .navigatorFont(.caption)
            .foregroundStyle(Palette.foreground)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func row<Value: View>(_ label: String, labelWidth: Double, stacked: Bool, @ViewBuilder value: () -> Value) -> some View {
        let title = Text(label).navigatorFont(Self.labelRole).foregroundStyle(Palette.mutedForeground)
        if stacked {
            VStack(alignment: .leading, spacing: Spacing.xs) { title; value() }
                .accessibilityElement(children: .combine)
        } else {
            HStack(alignment: .top, spacing: Self.columnGap) {
                title.frame(width: labelWidth, alignment: .leading)
                value()
            }
            .accessibilityElement(children: .combine)
        }
    }
}

// MARK: Cast

/// The cast rail: round portraits with initials underneath, the name and
/// the role, all cells the same height.
struct CastRail: View {
    let people: [TitlePerson]
    let metrics: LayoutMetrics

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let layout = CastRailLayout(fontScale: TypeRole.body.fontScale(at: dynamicTypeSize), roomy: metrics.isRoomy)
        VStack(alignment: .leading, spacing: Spacing.m) {
            Text("Cast")
                .navigatorFont(.railTitle)
                .foregroundStyle(Palette.foreground)
                .accessibilityAddTraits(.isHeader)
                .padding(.horizontal, metrics.gutter)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: layout.itemGap) {
                    ForEach(people) { CastCell(person: $0, layout: layout) }
                }
                .scrollTargetLayout()
            }
            .contentMargins(.horizontal, metrics.gutter, for: .scrollContent)
            .scrollIndicators(.hidden)
            .scrollTargetBehavior(.cardAligned)
            .frame(height: layout.height)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("title-cast")
    }
}

private struct CastCell: View {
    let person: TitlePerson
    let layout: CastRailLayout

    @Environment(AppModel.self) private var model
    @Environment(\.displayScale) private var displayScale
    @State private var nameLines = 2

    var body: some View {
        VStack(spacing: layout.avatarGap) {
            avatar
            VStack(spacing: layout.textGap) {
                Text(person.name)
                    .navigatorFont(.castName)
                    .lineLimit(person.role == nil ? 3 : 2)
                    // the name keeps its two lines; the copy area's fixed height was a point
                    // short of two name lines and a role, so the stack cut the name to one.
                    .fixedSize(horizontal: false, vertical: true)
                    .layoutPriority(1)
                    .onGeometryChange(for: Int.self) { proxy in
                        max(1, min(2, Int((proxy.size.height / layout.lineHeight).rounded())))
                    } action: { nameLines = $0 }
                if let role = person.role {
                    Text(role)
                        .navigatorFont(.castRole)
                        .foregroundStyle(Palette.mutedForeground)
                        .lineLimit(CastRailLayout.roleLineLimit(nameLines: nameLines))
                }
            }
            .multilineTextAlignment(.center)
            .foregroundStyle(Palette.foreground)
            .frame(width: layout.width, height: layout.copyHeight, alignment: .top)
        }
        .frame(width: layout.width, height: layout.height, alignment: .top)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([person.name, person.role].compactMap { $0 }.joined(separator: ", "))
    }

    private var avatar: some View {
        Circle()
            .fill(Palette.muted)
            .overlay {
                Text(initials)
                    .font(TypeRole.body.face(.medium).size(20).font)
                    .foregroundStyle(Palette.mutedForeground)
            }
            .overlay {
                if let url = imageURL {
                    ArtworkImage(url: url, placeholder: .clear, identity: person.id, symbol: false)
                }
            }
            .clipShape(Circle())
            .frame(width: layout.avatarSize, height: layout.avatarSize)
    }

    private var imageURL: URL? {
        if let image = person.image { return model.artworkURL(image, points: layout.avatarSize, scale: displayScale) }
        return person.publicImage
    }

    private var initials: String {
        person.name.split(separator: " ").prefix(2).compactMap { $0.first.map(String.init) }.joined()
    }
}

extension TypeRole {
    /// How much Dynamic Type scales this role, 1 at the default size.
    func fontScale(at size: DynamicTypeSize) -> Double {
        let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(size))
        return UIFontMetrics(forTextStyle: textStyle.uiTextStyle).scaledValue(for: pointSize, compatibleWith: traits) / pointSize
    }
}

// MARK: Networks

/// Credited TV networks (not streaming availability), with the bundled
/// vector marks on small tiles.
struct NetworkCredits: View {
    let networks: [TitleCompany]
    let metrics: LayoutMetrics

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.m) {
            Text("Networks")
                .navigatorFont(.railTitle)
                .foregroundStyle(Palette.foreground)
                .accessibilityAddTraits(.isHeader)
                .padding(.horizontal, metrics.gutter)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: Spacing.l) {
                    ForEach(networks) { NetworkTile(network: $0) }
                }
            }
            .contentMargins(.horizontal, metrics.gutter, for: .scrollContent)
            .scrollIndicators(.hidden)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("title-networks")
    }
}

/// One credited network, as mobile's `network-credits.tsx` draws it: its
/// bundled mark on a 112 × 56 tile with its name centered under it, small
/// and muted. Many marks are symbols alone (the CBC gem), so the name always
/// shows. With no matching mark the
/// tile shows a muted TV glyph, so every tile keeps the same shape.
private struct NetworkTile: View {
    let network: TitleCompany
    @Environment(\.colorScheme) private var colorScheme

    /// The largest drawing inside the tile. Marks get balanced sizes below
    /// this limit (`MeasuredNetworkMark.size(fitting:)`).
    private static let markLimit = CGSize(width: 88, height: 32)
    private static let width: CGFloat = 112

    var body: some View {
        let surface = colorScheme == .dark ? Palette.card : Palette.secondary
        VStack(spacing: Spacing.s) {
            Group {
                if let mark = network.measuredNetworkMark {
                    let size = mark.size(fitting: Self.markLimit)
                    NetworkMark(mark: mark, ink: Palette.foreground, surface: surface)
                        .frame(width: size.width, height: size.height)
                } else {
                    LucideIcon(.tv, size: 23)
                        .foregroundStyle(Palette.mutedForeground)
                }
            }
            .frame(width: Self.width, height: 56)
            .background(surface, in: RoundedRectangle(cornerRadius: Radius.large, style: .continuous))
            Text(network.name)
                .navigatorFont(TypeRole.cardSubtitle.face(.medium))
                .foregroundStyle(Palette.mutedForeground)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .frame(width: Self.width)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(network.name)
    }
}

/// Draws a network mark from its drawn bounds with the theme's ink and the
/// tile's surface.
struct NetworkMark: View {
    let mark: MeasuredNetworkMark
    let ink: Color
    let surface: Color

    var body: some View {
        Canvas { context, size in
            let box = mark.bounds
            guard box.width > 0, box.height > 0 else { return }
            let scale = min(size.width / box.width, size.height / box.height)
            context.translateBy(x: (size.width - box.width * scale) / 2, y: (size.height - box.height * scale) / 2)
            context.scaleBy(x: scale, y: scale)
            context.translateBy(x: -box.minX, y: -box.minY)
            for shape in mark.drawing.shapes {
                var layer = context
                if let clip = shape.clip { layer.clip(to: Path(clip)) }
                let path = Path(shape.path)
                if let fill = shape.fill {
                    layer.fill(path, with: .color(color(fill).opacity(shape.fillOpacity)), style: FillStyle(eoFill: shape.evenOdd))
                }
                if let stroke = shape.stroke {
                    layer.stroke(path, with: .color(color(stroke)), lineWidth: shape.strokeWidth)
                }
            }
        }
        .accessibilityHidden(true)
    }

    private func color(_ paint: SVGDrawing.Paint) -> Color {
        switch paint {
        case .ink: ink
        case .surface: surface
        case let .color(value): Color(svg: value) ?? ink
        }
    }
}

extension Color {
    /// `#rgb`, `#rrggbb`, `white` and `black`.
    init?(svg value: String) {
        let raw = value.trimmingCharacters(in: .whitespaces).lowercased()
        switch raw {
        case "white": self = .white; return
        case "black": self = .black; return
        default: break
        }
        guard raw.hasPrefix("#") else { return nil }
        var hex = String(raw.dropFirst())
        if hex.count == 3 { hex = hex.map { "\($0)\($0)" }.joined() }
        guard hex.count == 6, let number = UInt32(hex, radix: 16) else { return nil }
        self.init(hex: number)
    }
}

// MARK: Back

/// The round glass Back control on title and stream pages: a 21-point
/// chevron on a 40-point surface inside a 48-point target.
struct BackControl: View {
    var identifier = "title-back"
    var label = "Go back"
    let action: () -> Void

    @Environment(HapticsService.self) private var haptics

    var body: some View {
        Button {
            haptics.play(.selection)
            action()
        } label: {
            LucideIcon(.chevronLeft, size: 21)
        }
        .glassIconButton(compact: true)
        .accessibilityLabel(label)
        .accessibilityIdentifier(identifier)
    }
}
