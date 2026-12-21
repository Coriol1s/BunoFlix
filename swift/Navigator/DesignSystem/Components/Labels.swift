import NavigatorKit
import SwiftUI

// MARK: Destructive menu item

/// A destructive menu item's label, with its icon in red like its text.
struct DestructiveMenuLabel: View {
    let title: String
    let systemImage: String

    init(_ title: String, systemImage: String) {
        self.title = title
        self.systemImage = systemImage
    }

    var body: some View {
        #if canImport(UIKit)
        Label {
            Text(title)
        } icon: {
            // menus draw item icons in the secondary color, even for destructive
            // items, and ignore foregroundStyle. an original-color image keeps
            // the system red the menu uses for the text
            Image(uiImage: UIImage(systemName: systemImage)?
                .withTintColor(.systemRed, renderingMode: .alwaysOriginal) ?? UIImage())
        }
        #else
        Label(title, systemImage: systemImage)
        #endif
    }
}

// MARK: Metadata line

/// One fact in a metadata line, optionally led by a filled icon (the rating
/// star).
struct MetadataFact: Hashable, ExpressibleByStringLiteral {
    var text: String
    var icon: Lucide?

    init(_ text: String, icon: Lucide? = nil) {
        self.text = text
        self.icon = icon
    }

    init(stringLiteral value: String) {
        self.init(value)
    }
}

/// Facts joined by a bold middle dot that is one point larger than the text,
/// with three-per-em spaces around it (the Home hero and episode facts).
/// Plain facts wrap as one line of text; facts with icons wrap fact by fact,
/// as `mobile/components/ui/metadata-line.tsx` does. VoiceOver reads the
/// facts separated by commas.
struct MetadataLine: View {
    let facts: [MetadataFact]
    var role: TypeRole = .metadata
    var color: Color = Palette.OnArtwork.metadata
    var separatorColor: Color = Palette.OnArtwork.separator
    var alignment: TextAlignment = .center
    /// A soft dark shadow for facts drawn straight on artwork.
    var shadow = false

    init(parts: [String], role: TypeRole = .metadata, color: Color = Palette.OnArtwork.metadata, separatorColor: Color = Palette.OnArtwork.separator, alignment: TextAlignment = .center, shadow: Bool = false) {
        self.init(facts: parts.map { MetadataFact($0) }, role: role, color: color, separatorColor: separatorColor, alignment: alignment, shadow: shadow)
    }

    init(facts: [MetadataFact], role: TypeRole = .metadata, color: Color = Palette.OnArtwork.metadata, separatorColor: Color = Palette.OnArtwork.separator, alignment: TextAlignment = .center, shadow: Bool = false) {
        self.facts = facts
        self.role = role
        self.color = color
        self.separatorColor = separatorColor
        self.alignment = alignment
        self.shadow = shadow
    }

    var body: some View {
        if !facts.isEmpty {
            Group {
                if facts.contains(where: { $0.icon != nil }) {
                    FlowLayout(spacing: 0, lineSpacing: Spacing.xxs, alignment: alignment) {
                        ForEach(Array(facts.enumerated()), id: \.offset) { index, fact in
                            HStack(spacing: 0) {
                                if index > 0 { separator }
                                if let icon = fact.icon {
                                    LucideIcon(icon, size: role.pointSize - 1, filled: true)
                                        .padding(.trailing, Spacing.xs)
                                }
                                Text(fact.text).navigatorFont(role)
                            }
                        }
                    }
                } else {
                    line
                        .multilineTextAlignment(alignment)
                        .navigatorFont(role)
                }
            }
            .foregroundStyle(color)
            .monospacedDigit()
            .shadow(color: shadow ? .black.opacity(0.5) : .clear, radius: shadow ? 3 : 0)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(facts.map(spoken).joined(separator: ", "))
        }
    }

    private var separator: Text {
        Text("\u{2004}·\u{2004}")
            .font(role.face(.bold).size(role.size + 1).font)
            .foregroundStyle(separatorColor)
    }

    private var line: Text {
        var text = Text(facts[0].text)
        for fact in facts.dropFirst() {
            text = Text("\(text)\(separator)\(Text(fact.text))")
        }
        return text
    }

    private func spoken(_ fact: MetadataFact) -> String {
        fact.icon == .star ? "Rated \(fact.text)" : fact.text
    }
}

// MARK: Badges and chips

/// A small rounded label (`mobile/components/ui/badge.tsx`): fully rounded,
/// 8 points of side padding, 12-point medium text.
struct Badge: View {
    enum Variant {
        case primary
        case secondary
        case destructive
        case outline
    }

    let text: String
    var variant: Variant = .primary
    var icon: Lucide?

    @Environment(\.displayScale) private var displayScale

    var body: some View {
        HStack(spacing: Spacing.xs) {
            if let icon {
                LucideIcon(icon, size: 12)
            }
            Text(text)
        }
        .navigatorFont(.chip)
        .lineLimit(1)
        .foregroundStyle(foreground)
        .padding(.horizontal, Spacing.s)
        .padding(.vertical, Spacing.xxs)
        .background(background, in: Capsule())
        .overlay {
            if variant == .outline {
                Capsule().strokeBorder(Palette.border, lineWidth: 1 / displayScale)
            }
        }
        .fixedSize()
    }

    private var foreground: Color {
        switch variant {
        case .primary: Palette.primaryForeground
        case .secondary: Palette.secondaryForeground
        case .destructive: Palette.destructive
        case .outline: Palette.foreground
        }
    }

    private var background: Color {
        switch variant {
        case .primary: Palette.primary
        case .secondary: Palette.secondary
        case .destructive: Palette.destructive.opacity(0.2)
        case .outline: .clear
        }
    }
}

/// A fact chip on title pages (quality, audio, rating): at least 24 points
/// high, 12-point medium text, on glass with a secondary fallback. Genre
/// chips pass `material: false` for the quiet secondary fill.
struct DetailChip: View {
    let text: String
    var icon: Lucide?
    /// Fills the icon, as mobile does for the rating star.
    var filledIcon = false
    var material = true

    /// The icon grows with the chip text.
    @ScaledMetric(relativeTo: .caption) private var iconSize: CGFloat = 12

    var body: some View {
        HStack(spacing: Spacing.xs) {
            if let icon {
                // 2.25 grid units match the stem of the medium chip text.
                LucideIcon(icon, size: iconSize, strokeWidth: 2.25, filled: filledIcon)
            }
            Text(text)
        }
        .detailChip(material: material)
    }
}

extension View {
    /// The DetailChip surface around custom chip content, such as the IMDb
    /// wordmark or the Tomatometer. `leading` is the start padding.
    func detailChip(material: Bool = true, leading: CGFloat = Spacing.s) -> some View {
        navigatorFont(.chip)
            .lineLimit(1)
            .foregroundStyle(Palette.secondaryForeground)
            .padding(.leading, leading)
            .padding(.trailing, Spacing.s)
            .padding(.vertical, Spacing.xxs)
            .frame(minHeight: ControlMetrics.chipHeight)
            .modifier(DetailChipSurface(material: material))
            .fixedSize()
    }
}

private struct DetailChipSurface: ViewModifier {
    let material: Bool

    func body(content: Content) -> some View {
        if material {
            content.glassSurface(in: Capsule(), fallback: .fill(Palette.secondary))
        } else {
            content.background(Palette.secondary, in: Capsule())
        }
    }
}

// MARK: Shimmer

/// Loading text with a soft glint that crosses the glyphs every 1.8
/// seconds: 1.3 seconds of travel at a steady speed, then a rest.
///
/// The text draws once, filled by a moving gradient. An earlier version
/// laid a masked copy over the text, which doubled the glyph edges inside
/// the band, and its band spanned half the label, so whole words flared.
/// The band is now about four letters wide with a bell-shaped falloff and
/// no visible edge. It enters and leaves fully outside the text and runs
/// the other way in right-to-left languages. Reduce Motion or
/// `active: false` shows the text still.
struct ShimmerText: View {
    let text: String
    var role: TypeRole = .body
    var color: Color = Palette.mutedForeground
    var highlight: Color = Palette.foreground
    var active = true

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.layoutDirection) private var direction
    @State private var width: CGFloat = 0
    /// The first sweep starts as the label appears, so the glint enters
    /// from the leading edge instead of popping up mid-word.
    @State private var start = Date.now

    static let period = 1.8
    static let travel = 1.3

    var body: some View {
        let moving = active && !reduceMotion && width > 0
        TimelineView(.animation(paused: !moving)) { context in
            Text(text)
                .navigatorFont(role)
                .foregroundStyle(fill(at: moving ? context.date : nil))
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .accessibilityAddTraits(.updatesFrequently)
    }

    /// The glint's center sweeps from one half band before the text to one
    /// half band past it. Nil parks it off the leading edge.
    private func fill(at date: Date?) -> LinearGradient {
        let band = min(max(width * 0.3, 40), 72)
        var progress: CGFloat = 0
        if let date {
            let time = max(0, date.timeIntervalSince(start)).truncatingRemainder(dividingBy: Self.period)
            progress = min(1, time / Self.travel)
        }
        var center = -band / 2 + progress * (width + band)
        if direction == .rightToLeft { center = width - center }
        let span = max(width, 1)
        return LinearGradient(
            stops: stops,
            startPoint: UnitPoint(x: (center - band / 2) / span, y: 0.5),
            endPoint: UnitPoint(x: (center + band / 2) / span, y: 0.5)
        )
    }

    /// A raised-cosine bell sampled at nine stops, so the glint brightens
    /// and fades with no corner where a linear ramp meets the base color.
    private var stops: [Gradient.Stop] {
        (0...8).map { index in
            let location = Double(index) / 8
            let weight = (1 - cos(location * 2 * .pi)) / 2
            return Gradient.Stop(color: color.mix(with: highlight, by: weight), location: location)
        }
    }
}

// MARK: Section header

/// A rail heading: 20-point semibold on compact windows, 24 on roomy ones,
/// tight tracking, marked as a header for VoiceOver.
struct SectionHeader: View {
    let title: String
    let metrics: LayoutMetrics

    var body: some View {
        Text(title)
            .navigatorFont(metrics.sectionTitleRole)
            .foregroundStyle(Palette.foreground)
            .lineLimit(1)
            .accessibilityAddTraits(.isHeader)
    }
}

// MARK: Page dots

/// The hero page indicator: 6-point dots on a 24-point step that stretch to
/// a 16-point capsule when selected, on a glass pill. Tapping a dot or
/// scrubbing along the rail selects a page.
struct PageDots: View {
    let count: Int
    let index: Int
    let weights: [Double]
    var titles: [String] = []
    let select: (Int) -> Void
    var scrub: ((Double) -> Void)?
    var release: ((Int) -> Void)?
    var cancel: (() -> Void)?

    @Environment(\.displayScale) private var displayScale
    @Environment(\.layoutDirection) private var direction
    @Environment(\.usesLiquidGlass) private var usesGlass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(HapticsService.self) private var haptics
    @GestureState private var touching = false
    @State private var scrubbing = false
    @State private var touchOrigin: CGFloat?

    private static let step: CGFloat = 24
    private static let padding: CGFloat = 6

    var body: some View {
        dots
            .contentShape(Rectangle())
            #if os(iOS)
            .gesture(railGesture)
            .onChange(of: touching) { _, active in
                guard !active else { return }
                touchOrigin = nil
                if scrubbing {
                    scrubbing = false
                    cancel?()
                }
            }
            .task(id: touchOrigin) {
                guard let touchOrigin else { return }
                try? await Task.sleep(for: .milliseconds(180))
                guard !Task.isCancelled, touching, !scrubbing else { return }
                scrubbing = true
                scrub?(position(at: touchOrigin))
            }
            #endif
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Featured titles")
            .accessibilityValue("\(index + 1) of \(count)")
            .accessibilityIdentifier("hero-dots")
    }

    private var dots: some View {
        HStack(spacing: 0) {
            ForEach(0..<count, id: \.self) { dot in
                Button { select(dot) } label: {
                    let weight = weights[dot]
                    Capsule()
                        .fill(Palette.OnArtwork.dotInactive)
                        .overlay {
                            Capsule().fill(Palette.OnArtwork.dotActive).opacity(weight)
                        }
                        .frame(width: rounded(6 + 10 * weight), height: rounded(6))
                        .frame(width: Self.step, height: ControlMetrics.railHeight)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                #if os(iOS)
                .allowsHitTesting(false)
                #endif
                .accessibilityLabel("Featured title \(dot + 1)\(titles.indices.contains(dot) ? ": " + titles[dot] : "")")
                .accessibilityAddTraits(dot == index ? .isSelected : [])
                .accessibilityIdentifier("hero-slide-\(dot)")
            }
        }
        .padding(.horizontal, Self.padding)
        .padding(.vertical, -Self.padding)
        .glassSurface(in: Capsule(), interactive: true, fallback: .fill(Palette.secondary))
        .padding(.vertical, Self.padding)
        .scaleEffect(touching && !usesGlass && !reduceMotion ? 1.05 : 1)
        .animation(reduceMotion ? nil : .timingCurve(0.23, 1, 0.32, 1, duration: touching ? 0.11 : 0.15), value: touching)
        .frame(height: ControlMetrics.railHeight)
    }

    private func rounded(_ points: CGFloat) -> CGFloat {
        (points * displayScale).rounded() / displayScale
    }

    #if os(iOS)
    private var railGesture: some Gesture {
        DragGesture(minimumDistance: 0)
            .updating($touching) { _, isDown, _ in
                if !isDown { haptics.play(.railPress) }
                isDown = true
            }
            .onChanged { value in
                if touchOrigin == nil { touchOrigin = value.startLocation.x }
                guard scrubbing || abs(value.translation.width) > 3 else { return }
                scrubbing = true
                scrub?(position(at: value.location.x))
            }
            .onEnded { value in
                touchOrigin = nil
                let target = Int(position(at: value.location.x).rounded())
                if scrubbing {
                    scrubbing = false
                    release?(target)
                } else {
                    select(target)
                }
            }
    }
    #endif

    private func position(at x: CGFloat) -> Double {
        let position = Double(min(CGFloat(count - 1), max(0, (x - Self.padding) / Self.step - 0.5)))
        return direction == .rightToLeft ? Double(count - 1) - position : position
    }
}
