import NavigatorKit
import SwiftUI

/// The one place the player draws icons. Every case is a Lucide icon (the
/// mobile player uses `lucide-react-native` 1.x), drawn here from its SVG path
/// data on the 24-point grid with round caps and joins. `PlayerIconView` draws
/// through the shared `LucideIcon` (see `lucide`); only PiP and skip-forward,
/// which the shared set lacks, still draw from `paths`. Call sites pass mobile's sizes.
///
/// Mapping (case: Lucide name, mobile size, stroke width):
/// - close: `x`, chromeIconSize, 2
/// - play: `play` filled, playButtonSize * 0.42, 2
/// - pause: `pause` filled, playButtonSize * 0.42, 2
/// - replay: `rotate-ccw`, playButtonSize * 0.42 - 2 (17 on the error Retry), 2
/// - chevronsLeft / chevronsRight: `chevrons-left` / `chevrons-right`, 16, 2
/// - fastForward: `fast-forward` filled, 15, 2
/// - captions: `captions`, chromeIconSize + 1, 2
/// - captionsOff: `captions-off`, 18, 2
/// - listVideo: `list-video`, chromeIconSize, 2
/// - check: `check`, 17, 2
/// - circleHelp: `circle-question-mark` (formerly `circle-help`), 18, 2
/// - clapperboard: `clapperboard`, 16, 2
/// - earth: `earth` (mobile imports it as `Globe2`), 18, 2
/// - gauge: `gauge`, chromeIconSize, 2
/// - fitScan / fitCrop / fitStretch: `scan` / `crop` / `move-horizontal`, chromeIconSize, 2
/// - pip: `picture-in-picture-2`, chromeIconSize, 2 (mobile has no PiP button)
/// - skipForward: `skip-forward`, chromeIconSize, 2 (the desktop Next episode
///   button; the shared set lacks it, so it draws from `paths`)
/// - brightness: `sun`, 15, 2; volume / volumeLow / volumeMuted: `volume-2` /
///   `volume-1` / `volume-x`, 15, 2 (the swipe level pill; drawn from `paths`)
/// - seekBack / seekForward: not Lucide. Mobile's own `Seek10Icon` drawn on the
///   Lucide grid, seekButtonSize * 0.5, 1.75. Keep these paths after the move.
enum PlayerIcon {
    case close, play, pause, replay, chevronsLeft, chevronsRight, fastForward
    case captions, captionsOff, listVideo, check, circleHelp, clapperboard, earth, gauge
    case fitScan, fitCrop, fitStretch, pip, skipForward
    case airplay, minus, plus
    case brightness, volume, volumeLow, volumeMuted
    case seekBack, seekForward

    /// The Lucide icon name, or nil for the custom seek glyphs.
    var lucideName: String? {
        switch self {
        case .close: "x"
        case .play: "play"
        case .pause: "pause"
        case .replay: "rotate-ccw"
        case .chevronsLeft: "chevrons-left"
        case .chevronsRight: "chevrons-right"
        case .fastForward: "fast-forward"
        case .captions: "captions"
        case .captionsOff: "captions-off"
        case .listVideo: "list-video"
        case .check: "check"
        case .circleHelp: "circle-question-mark"
        case .clapperboard: "clapperboard"
        case .earth: "earth"
        case .gauge: "gauge"
        case .fitScan: "scan"
        case .fitCrop: "crop"
        case .fitStretch: "move-horizontal"
        case .pip: "picture-in-picture-2"
        case .skipForward: "skip-forward"
        case .airplay: "airplay"
        case .minus: "minus"
        case .plus: "plus"
        case .brightness: "sun"
        case .volume: "volume-2"
        case .volumeLow: "volume-1"
        case .volumeMuted: "volume-x"
        case .seekBack, .seekForward: nil
        }
    }

    /// The shared design-system icon, or nil where the set has none (PiP,
    /// which mobile does not show, and skip-forward), drawn from `paths`
    /// instead.
    var lucide: Lucide? {
        switch self {
        case .close: .x
        case .play: .play
        case .pause: .pause
        case .replay: .rotateCcw
        case .chevronsLeft: .chevronsLeft
        case .chevronsRight: .chevronsRight
        case .fastForward: .fastForward
        case .captions: .captions
        case .captionsOff: .captionsOff
        case .listVideo: .listVideo
        case .check: .check
        case .circleHelp: .circleHelp
        case .clapperboard: .clapperboard
        case .earth: .globe2
        case .gauge: .gauge
        case .fitScan: .scan
        case .fitCrop: .crop
        case .fitStretch: .moveHorizontal
        case .seekBack: .seek10Backward
        case .seekForward: .seek10Forward
        // drawn from the path data below: the generated lucide set has only the icons mobile imports
        case .brightness: .sun
        case .pip, .skipForward, .airplay, .minus, .plus, .volume, .volumeLow, .volumeMuted: nil
        }
    }

    /// Mobile fills these with the icon color (`fill="#ffffff"`).
    var filled: Bool {
        switch self {
        case .play, .pause, .fastForward: true
        default: false
        }
    }

    /// The stroke width on the 24-point grid.
    var strokeWidth: CGFloat {
        switch self {
        case .seekBack, .seekForward: 1.75
        default: 2
        }
    }

    /// SVG path data on the 24-point grid.
    var paths: [String] {
        switch self {
        case .close:
            ["M18 6 6 18", "m6 6 12 12"]
        case .play:
            ["M5 5a2 2 0 0 1 3.008-1.728l11.997 6.998a2 2 0 0 1 .003 3.458l-12 7A2 2 0 0 1 5 19z"]
        case .pause:
            [Self.rect(x: 14, y: 3, width: 5, height: 18, radius: 1),
             Self.rect(x: 5, y: 3, width: 5, height: 18, radius: 1)]
        case .replay:
            ["M3 12a9 9 0 1 0 9-9 9.75 9.75 0 0 0-6.74 2.74L3 8", "M3 3v5h5"]
        case .chevronsLeft:
            ["m11 17-5-5 5-5", "m18 17-5-5 5-5"]
        case .chevronsRight:
            ["m6 17 5-5-5-5", "m13 17 5-5-5-5"]
        case .fastForward:
            ["M12 6a2 2 0 0 1 3.414-1.414l6 6a2 2 0 0 1 0 2.828l-6 6A2 2 0 0 1 12 18z",
             "M2 6a2 2 0 0 1 3.414-1.414l6 6a2 2 0 0 1 0 2.828l-6 6A2 2 0 0 1 2 18z"]
        case .captions:
            [Self.rect(x: 3, y: 5, width: 18, height: 14, radius: 2), "M7 15h4M15 15h2M7 11h2M13 11h4"]
        case .captionsOff:
            ["M10.5 5H19a2 2 0 0 1 2 2v8.5", "M17 11h-.5", "M19 19H5a2 2 0 0 1-2-2V7a2 2 0 0 1 2-2", "m2 2 20 20", "M7 11h4", "M7 15h2.5"]
        case .listVideo:
            ["M21 5H3", "M10 12H3", "M10 19H3", "M15 12.003a1 1 0 0 1 1.517-.859l4.997 2.997a1 1 0 0 1 0 1.718l-4.997 2.997a1 1 0 0 1-1.517-.86z"]
        case .check:
            ["M20 6 9 17l-5-5"]
        case .circleHelp:
            [Self.circle(x: 12, y: 12, radius: 10), "M9 9.5a3 2.5 0 016 0c0 2-2 2-3 3.5", "M12 17h.01"]
        case .clapperboard:
            ["m12.296 3.464 3.02 3.956", "M20.2 6 3 11l-.9-2.4c-.3-1.1.3-2.2 1.3-2.5l13.5-4c1.1-.3 2.2.3 2.5 1.3z", "M3 11h18v8a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2z", "m6.18 5.276 3.1 3.899"]
        case .earth:
            ["M21.54 15H17a2 2 0 0 0-2 2v4.54", "M7 3.34V5a3 3 0 0 0 3 3a2 2 0 0 1 2 2c0 1.1.9 2 2 2a2 2 0 0 0 2-2c0-1.1.9-2 2-2h3.17", "M11 21.95V18a2 2 0 0 0-2-2a2 2 0 0 1-2-2v-1a2 2 0 0 0-2-2H2.05", Self.circle(x: 12, y: 12, radius: 10)]
        case .gauge:
            ["m12 14 4-4", "M3.34 19a10 10 0 1 1 17.32 0"]
        case .fitScan:
            ["M3 7V5a2 2 0 0 1 2-2h2", "M17 3h2a2 2 0 0 1 2 2v2", "M21 17v2a2 2 0 0 1-2 2h-2", "M7 21H5a2 2 0 0 1-2-2v-2"]
        case .fitCrop:
            ["M6 2v14a2 2 0 0 0 2 2h14", "M18 22V8a2 2 0 0 0-2-2H2"]
        case .fitStretch:
            ["m18 8 4 4-4 4", "M2 12h20", "m6 8-4 4 4 4"]
        case .pip:
            ["M21 9V6a2 2 0 0 0-2-2H4a2 2 0 0 0-2 2v10c0 1.1.9 2 2 2h4", Self.rect(x: 12, y: 13, width: 10, height: 7, radius: 2)]
        case .airplay:
            ["M5 17H4a2 2 0 0 1-2-2V5a2 2 0 0 1 2-2h16a2 2 0 0 1 2 2v10a2 2 0 0 1-2 2h-1", "m12 15 5 6H7Z"]
        case .minus:
            ["M5 12h14"]
        case .plus:
            ["M5 12h14", "M12 5v14"]
        case .brightness:
            [Self.circle(x: 12, y: 12, radius: 4), "M12 2v2", "M12 20v2", "m4.93 4.93 1.41 1.41", "m17.66 17.66 1.41 1.41",
             "M2 12h2", "M20 12h2", "m6.34 17.66-1.41 1.41", "m19.07 4.93-1.41 1.41"]
        case .volume:
            [Self.speaker, "M16 9a5 5 0 0 1 0 6", "M19.364 18.364a9 9 0 0 0 0-12.728"]
        case .volumeLow:
            [Self.speaker, "M16 9a5 5 0 0 1 0 6"]
        case .volumeMuted:
            [Self.speaker, "m22 9-6 6", "m16 9 6 6"]
        case .skipForward:
            ["M21 4v16", "M6.029 4.285A2 2 0 0 0 3 6v12a2 2 0 0 0 3.029 1.715l9.997-5.998a2 2 0 0 0 .01-3.437z"]
        case .seekBack:
            ["M10 4.5h2a8.5 8.5 0 1 1-7.36 4.25", "M12.5 2 10 4.5 12.5 7",
             "M7.75 11 9.25 9.5v7", Self.rect(x: 12.25, y: 9.5, width: 4.25, height: 7, radius: 2.125)]
        case .seekForward:
            ["M14 4.5h-2a8.5 8.5 0 1 0 7.36 4.25", "M11.5 2 14 4.5 11.5 7",
             "M7.75 11 9.25 9.5v7", Self.rect(x: 12.25, y: 9.5, width: 4.25, height: 7, radius: 2.125)]
        }
    }

    /// Lucide's speaker body, shared by the volume icons.
    static let speaker = "M11 4.702a.705.705 0 0 0-1.203-.498L6.413 7.587A1.4 1.4 0 0 1 5.416 8H3a1 1 0 0 0-1 1v6a1 1 0 0 0 1 1h2.416a1.4 1.4 0 0 1 .997.413l3.383 3.384A.705.705 0 0 0 11 19.298z"

    static func rect(x: Double, y: Double, width: Double, height: Double, radius: Double) -> String {
        let r = min(radius, width / 2, height / 2)
        return "M\(x + r) \(y)h\(width - 2 * r)a\(r) \(r) 0 0 1 \(r) \(r)v\(height - 2 * r)a\(r) \(r) 0 0 1 -\(r) \(r)h-\(width - 2 * r)a\(r) \(r) 0 0 1 -\(r) -\(r)v-\(height - 2 * r)a\(r) \(r) 0 0 1 \(r) -\(r)z"
    }

    static func circle(x: Double, y: Double, radius: Double) -> String {
        "M\(x - radius) \(y)a\(radius) \(radius) 0 1 0 \(2 * radius) 0a\(radius) \(radius) 0 1 0 -\(2 * radius) 0z"
    }
}

/// Draws a `PlayerIcon` at a point size.
struct PlayerIconView: View {
    let icon: PlayerIcon
    var size: CGFloat = 20
    var color: Color = .white
    /// A heavier stroke on the 24-point grid, for a glyph beside bold text.
    var strokeWidth: CGFloat?

    var body: some View {
        if let lucide = icon.lucide {
            LucideIcon(lucide, size: size, strokeWidth: strokeWidth ?? icon.strokeWidth, filled: icon.filled)
                .foregroundStyle(color)
        } else {
            canvas
        }
    }

    private var canvas: some View {
        Canvas { context, canvas in
            let scale = min(canvas.width, canvas.height) / 24
            let transform = CGAffineTransform(scaleX: scale, y: scale)
            for data in icon.paths {
                let path = Path(SVGPath.parse(data)).applying(transform)
                if icon.filled { context.fill(path, with: .color(color)) }
                context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: (strokeWidth ?? icon.strokeWidth) * scale, lineCap: .round, lineJoin: .round))
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// A small parser for SVG path data: M, L, H, V, C, S, Q, T, A and Z, absolute
/// and relative, including arc flags written without separators.
enum SVGPath {
    private static let cache = PathCache()

    static func parse(_ data: String) -> CGPath {
        if let cached = cache.path(data) { return cached }
        let path = build(data)
        cache.store(path, for: data)
        return path
    }

    private final class PathCache: @unchecked Sendable {
        private var paths: [String: CGPath] = [:]
        private let lock = NSLock()

        func path(_ key: String) -> CGPath? {
            lock.withLock { paths[key] }
        }

        func store(_ path: CGPath, for key: String) {
            lock.withLock { paths[key] = path }
        }
    }

    private struct Scanner {
        let chars: [Character]
        var index = 0

        mutating func skipSeparators() {
            while index < chars.count, chars[index] == " " || chars[index] == "," || chars[index] == "\n" || chars[index] == "\t" { index += 1 }
        }

        mutating func command() -> Character? {
            skipSeparators()
            guard index < chars.count, chars[index].isLetter else { return nil }
            defer { index += 1 }
            return chars[index]
        }

        var atNumber: Bool {
            var probe = self
            probe.skipSeparators()
            guard probe.index < chars.count else { return false }
            let c = probe.chars[probe.index]
            return c.isNumber || c == "-" || c == "+" || c == "."
        }

        mutating func number() -> CGFloat {
            skipSeparators()
            let start = index
            if index < chars.count, chars[index] == "-" || chars[index] == "+" { index += 1 }
            var seenDot = false
            var seenExponent = false
            while index < chars.count {
                let c = chars[index]
                if c.isNumber {
                    index += 1
                } else if c == ".", !seenDot, !seenExponent {
                    seenDot = true
                    index += 1
                } else if c == "e" || c == "E", !seenExponent {
                    seenExponent = true
                    index += 1
                    if index < chars.count, chars[index] == "-" || chars[index] == "+" { index += 1 }
                } else {
                    break
                }
            }
            return CGFloat(Double(String(chars[start..<index])) ?? 0)
        }

        /// Arc flags are single digits and may run into the next number.
        mutating func flag() -> Bool {
            skipSeparators()
            guard index < chars.count else { return false }
            defer { index += 1 }
            return chars[index] == "1"
        }
    }

    private static func build(_ data: String) -> CGPath {
        let path = CGMutablePath()
        var scanner = Scanner(chars: Array(data))
        var current = CGPoint.zero
        var start = CGPoint.zero
        var lastControl: CGPoint?
        var lastCommand: Character = "M"

        while true {
            var command: Character
            if let next = scanner.command() {
                command = next
            } else if scanner.atNumber {
                // Repeated parameters reuse the previous command; after a move
                // they become lines.
                command = lastCommand == "M" ? "L" : lastCommand == "m" ? "l" : lastCommand
            } else {
                break
            }
            let relative = command.isLowercase
            let base = relative ? current : .zero
            switch command.uppercased() {
            case "M":
                current = CGPoint(x: base.x + scanner.number(), y: base.y + scanner.number())
                start = current
                path.move(to: current)
                lastControl = nil
            case "L":
                current = CGPoint(x: base.x + scanner.number(), y: base.y + scanner.number())
                path.addLine(to: current)
                lastControl = nil
            case "H":
                current.x = (relative ? current.x : 0) + scanner.number()
                path.addLine(to: current)
                lastControl = nil
            case "V":
                current.y = (relative ? current.y : 0) + scanner.number()
                path.addLine(to: current)
                lastControl = nil
            case "C":
                let c1 = CGPoint(x: base.x + scanner.number(), y: base.y + scanner.number())
                let c2 = CGPoint(x: base.x + scanner.number(), y: base.y + scanner.number())
                let end = CGPoint(x: base.x + scanner.number(), y: base.y + scanner.number())
                path.addCurve(to: end, control1: c1, control2: c2)
                lastControl = c2
                current = end
            case "S":
                let c1 = lastControl.map { CGPoint(x: 2 * current.x - $0.x, y: 2 * current.y - $0.y) } ?? current
                let c2 = CGPoint(x: base.x + scanner.number(), y: base.y + scanner.number())
                let end = CGPoint(x: base.x + scanner.number(), y: base.y + scanner.number())
                path.addCurve(to: end, control1: c1, control2: c2)
                lastControl = c2
                current = end
            case "Q":
                let c = CGPoint(x: base.x + scanner.number(), y: base.y + scanner.number())
                let end = CGPoint(x: base.x + scanner.number(), y: base.y + scanner.number())
                path.addQuadCurve(to: end, control: c)
                lastControl = c
                current = end
            case "T":
                let c = lastControl.map { CGPoint(x: 2 * current.x - $0.x, y: 2 * current.y - $0.y) } ?? current
                let end = CGPoint(x: base.x + scanner.number(), y: base.y + scanner.number())
                path.addQuadCurve(to: end, control: c)
                lastControl = c
                current = end
            case "A":
                let rx = scanner.number()
                let ry = scanner.number()
                let rotation = scanner.number()
                let large = scanner.flag()
                let sweep = scanner.flag()
                let end = CGPoint(x: base.x + scanner.number(), y: base.y + scanner.number())
                addArc(to: path, from: current, to: end, rx: rx, ry: ry, rotation: rotation, large: large, sweep: sweep)
                current = end
                lastControl = nil
            case "Z":
                path.closeSubpath()
                current = start
                lastControl = nil
            default:
                return path
            }
            lastCommand = command
        }
        return path
    }

    /// Converts an SVG endpoint arc to cubic curves (SVG 1.1, appendix F.6).
    private static func addArc(to path: CGMutablePath, from p0: CGPoint, to p1: CGPoint, rx: CGFloat, ry: CGFloat, rotation: CGFloat, large: Bool, sweep: Bool) {
        var rx = abs(rx), ry = abs(ry)
        guard rx > 0, ry > 0, p0 != p1 else {
            path.addLine(to: p1)
            return
        }
        let phi = rotation * .pi / 180
        let cosPhi = cos(phi), sinPhi = sin(phi)
        let dx = (p0.x - p1.x) / 2, dy = (p0.y - p1.y) / 2
        let x1p = cosPhi * dx + sinPhi * dy
        let y1p = -sinPhi * dx + cosPhi * dy
        let lambda = (x1p * x1p) / (rx * rx) + (y1p * y1p) / (ry * ry)
        if lambda > 1 {
            rx *= sqrt(lambda)
            ry *= sqrt(lambda)
        }
        let numerator = rx * rx * ry * ry - rx * rx * y1p * y1p - ry * ry * x1p * x1p
        let denominator = rx * rx * y1p * y1p + ry * ry * x1p * x1p
        var coefficient = sqrt(max(0, numerator / denominator))
        if large == sweep { coefficient = -coefficient }
        let cxp = coefficient * rx * y1p / ry
        let cyp = -coefficient * ry * x1p / rx
        let cx = cosPhi * cxp - sinPhi * cyp + (p0.x + p1.x) / 2
        let cy = sinPhi * cxp + cosPhi * cyp + (p0.y + p1.y) / 2

        func angle(_ ux: CGFloat, _ uy: CGFloat, _ vx: CGFloat, _ vy: CGFloat) -> CGFloat {
            let sign: CGFloat = ux * vy - uy * vx < 0 ? -1 : 1
            let dot = (ux * vx + uy * vy) / (sqrt(ux * ux + uy * uy) * sqrt(vx * vx + vy * vy))
            return sign * acos(max(-1, min(1, dot)))
        }
        let theta1 = angle(1, 0, (x1p - cxp) / rx, (y1p - cyp) / ry)
        var delta = angle((x1p - cxp) / rx, (y1p - cyp) / ry, (-x1p - cxp) / rx, (-y1p - cyp) / ry)
        if !sweep, delta > 0 { delta -= 2 * .pi }
        if sweep, delta < 0 { delta += 2 * .pi }

        let segments = max(1, Int(ceil(abs(delta) / (.pi / 2))))
        let step = delta / CGFloat(segments)
        let kappa = 4 / 3 * tan(step / 4)
        var theta = theta1
        func point(_ t: CGFloat) -> CGPoint {
            CGPoint(x: cx + rx * cos(t) * cosPhi - ry * sin(t) * sinPhi, y: cy + rx * cos(t) * sinPhi + ry * sin(t) * cosPhi)
        }
        func derivative(_ t: CGFloat) -> CGPoint {
            CGPoint(x: -rx * sin(t) * cosPhi - ry * cos(t) * sinPhi, y: -rx * sin(t) * sinPhi + ry * cos(t) * cosPhi)
        }
        for _ in 0..<segments {
            let next = theta + step
            let start = point(theta), end = point(next)
            let d1 = derivative(theta), d2 = derivative(next)
            path.addCurve(
                to: end,
                control1: CGPoint(x: start.x + kappa * d1.x, y: start.y + kappa * d1.y),
                control2: CGPoint(x: end.x - kappa * d2.x, y: end.y - kappa * d2.y)
            )
            theta = next
        }
    }
}
