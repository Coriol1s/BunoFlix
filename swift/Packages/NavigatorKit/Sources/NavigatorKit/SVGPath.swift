import CoreGraphics
import Foundation

/// One SVG shape element on an icon's 24 x 24 grid, as Lucide defines it.
public enum IconElement: Hashable, Sendable {
    case path(String)
    case circle(cx: Double, cy: Double, r: Double)
    case ellipse(cx: Double, cy: Double, rx: Double, ry: Double)
    case rect(x: Double, y: Double, width: Double, height: Double, rx: Double, ry: Double)
    case line(x1: Double, y1: Double, x2: Double, y2: Double)
    /// Flat x, y pairs.
    case polyline([Double])
    /// Flat x, y pairs, closed.
    case polygon([Double])
}

public enum SVGPathError: Error, Equatable {
    case unexpectedCharacter(Character, offset: Int)
    case missingNumber(offset: Int)
    case missingCommand(offset: Int)
}

/// Builds Core Graphics paths from SVG geometry: every path command
/// (M L H V C S Q T A Z, absolute and relative, with implicit repeats and
/// packed arc flags) and the basic shapes.
public enum SVGPath {
    /// The combined outline of `elements`.
    public static func path(for elements: [IconElement]) throws -> CGPath {
        let path = CGMutablePath()
        for element in elements {
            try add(element, to: path)
        }
        return path
    }

    /// Parses SVG path data such as `M5 12h14`.
    public static func parse(_ data: String) throws -> CGPath {
        let path = CGMutablePath()
        try add(data, to: path)
        return path
    }

    static func add(_ element: IconElement, to path: CGMutablePath) throws {
        switch element {
        case let .path(data):
            try add(data, to: path)
        case let .circle(cx, cy, r):
            path.addEllipse(in: CGRect(x: cx - r, y: cy - r, width: 2 * r, height: 2 * r))
        case let .ellipse(cx, cy, rx, ry):
            path.addEllipse(in: CGRect(x: cx - rx, y: cy - ry, width: 2 * rx, height: 2 * ry))
        case let .rect(x, y, width, height, rx, ry):
            let rect = CGRect(x: x, y: y, width: width, height: height)
            let cornerWidth = min(max(0, rx), width / 2)
            let cornerHeight = min(max(0, ry), height / 2)
            if cornerWidth > 0, cornerHeight > 0 {
                path.addRoundedRect(in: rect, cornerWidth: cornerWidth, cornerHeight: cornerHeight)
            } else {
                path.addRect(rect)
            }
        case let .line(x1, y1, x2, y2):
            path.move(to: CGPoint(x: x1, y: y1))
            path.addLine(to: CGPoint(x: x2, y: y2))
        case let .polyline(values), let .polygon(values):
            let points = stride(from: 0, to: values.count - 1, by: 2).map { CGPoint(x: values[$0], y: values[$0 + 1]) }
            guard let first = points.first else { return }
            path.move(to: first)
            for point in points.dropFirst() { path.addLine(to: point) }
            if case .polygon = element { path.closeSubpath() }
        }
    }

    static func add(_ data: String, to path: CGMutablePath) throws {
        var scanner = Scanner(Array(data.utf8))
        var current = CGPoint.zero
        var start = CGPoint.zero
        var lastControl: CGPoint?
        var lastCommand: UInt8?

        while true {
            scanner.skipSeparators()
            guard let byte = scanner.peek() else { break }
            let command: UInt8
            if Scanner.isCommand(byte) {
                command = byte
                scanner.advance()
            } else if let previous = lastCommand, previous != UInt8(ascii: "Z"), previous != UInt8(ascii: "z") {
                // A number after a command repeats it. After a move, the
                // repeats are lines.
                switch previous {
                case UInt8(ascii: "M"): command = UInt8(ascii: "L")
                case UInt8(ascii: "m"): command = UInt8(ascii: "l")
                default: command = previous
                }
            } else {
                if Scanner.isNumberStart(byte) { throw SVGPathError.missingCommand(offset: scanner.offset) }
                throw SVGPathError.unexpectedCharacter(Character(UnicodeScalar(byte)), offset: scanner.offset)
            }

            let relative = command >= UInt8(ascii: "a")
            let origin = relative ? current : .zero
            var control: CGPoint?

            switch command | 0x20 {
            case UInt8(ascii: "m"):
                let point = try scanner.point(offset: origin)
                path.move(to: point)
                current = point
                start = point
            case UInt8(ascii: "l"):
                let point = try scanner.point(offset: origin)
                path.addLine(to: point)
                current = point
            case UInt8(ascii: "h"):
                let x = try scanner.number() + (relative ? current.x : 0)
                current = CGPoint(x: x, y: current.y)
                path.addLine(to: current)
            case UInt8(ascii: "v"):
                let y = try scanner.number() + (relative ? current.y : 0)
                current = CGPoint(x: current.x, y: y)
                path.addLine(to: current)
            case UInt8(ascii: "c"):
                let first = try scanner.point(offset: origin)
                let second = try scanner.point(offset: origin)
                let end = try scanner.point(offset: origin)
                path.addCurve(to: end, control1: first, control2: second)
                control = second
                current = end
            case UInt8(ascii: "s"):
                let first = reflect(lastControl, about: current, when: lastCommand, in: "CcSs")
                let second = try scanner.point(offset: origin)
                let end = try scanner.point(offset: origin)
                path.addCurve(to: end, control1: first, control2: second)
                control = second
                current = end
            case UInt8(ascii: "q"):
                let point = try scanner.point(offset: origin)
                let end = try scanner.point(offset: origin)
                path.addQuadCurve(to: end, control: point)
                control = point
                current = end
            case UInt8(ascii: "t"):
                let point = reflect(lastControl, about: current, when: lastCommand, in: "QqTt")
                let end = try scanner.point(offset: origin)
                path.addQuadCurve(to: end, control: point)
                control = point
                current = end
            case UInt8(ascii: "a"):
                let rx = try scanner.number()
                let ry = try scanner.number()
                let rotation = try scanner.number()
                let largeArc = try scanner.flag()
                let sweep = try scanner.flag()
                let end = try scanner.point(offset: origin)
                addArc(to: path, from: current, to: end, rx: rx, ry: ry, rotation: rotation, largeArc: largeArc, sweep: sweep)
                current = end
            case UInt8(ascii: "z"):
                path.closeSubpath()
                current = start
            default:
                throw SVGPathError.unexpectedCharacter(Character(UnicodeScalar(command)), offset: scanner.offset)
            }
            lastControl = control
            lastCommand = command
        }
    }

    private static func reflect(_ control: CGPoint?, about point: CGPoint, when command: UInt8?, in commands: String) -> CGPoint {
        guard let control, let command, commands.utf8.contains(command) else { return point }
        return CGPoint(x: 2 * point.x - control.x, y: 2 * point.y - control.y)
    }

    /// Converts an SVG endpoint arc to its center form (SVG 1.1, F.6.5) and
    /// adds it as a transformed unit circle arc.
    private static func addArc(to path: CGMutablePath, from p1: CGPoint, to p2: CGPoint, rx: Double, ry: Double, rotation: Double, largeArc: Bool, sweep: Bool) {
        var rx = abs(rx)
        var ry = abs(ry)
        if p1 == p2 { return }
        if rx == 0 || ry == 0 {
            path.addLine(to: p2)
            return
        }
        let phi = rotation * .pi / 180
        let cosPhi = cos(phi)
        let sinPhi = sin(phi)
        let dx = (p1.x - p2.x) / 2
        let dy = (p1.y - p2.y) / 2
        let x1 = cosPhi * dx + sinPhi * dy
        let y1 = -sinPhi * dx + cosPhi * dy
        let lambda = (x1 * x1) / (rx * rx) + (y1 * y1) / (ry * ry)
        if lambda > 1 {
            rx *= lambda.squareRoot()
            ry *= lambda.squareRoot()
        }
        let numerator = rx * rx * ry * ry - rx * rx * y1 * y1 - ry * ry * x1 * x1
        let denominator = rx * rx * y1 * y1 + ry * ry * x1 * x1
        let coefficient = (largeArc != sweep ? 1.0 : -1.0) * (max(0, numerator / denominator)).squareRoot()
        let cxPrime = coefficient * rx * y1 / ry
        let cyPrime = coefficient * -ry * x1 / rx
        let center = CGPoint(
            x: cosPhi * cxPrime - sinPhi * cyPrime + (p1.x + p2.x) / 2,
            y: sinPhi * cxPrime + cosPhi * cyPrime + (p1.y + p2.y) / 2
        )
        func angle(_ ux: Double, _ uy: Double, _ vx: Double, _ vy: Double) -> Double {
            atan2(ux * vy - uy * vx, ux * vx + uy * vy)
        }
        let startAngle = angle(1, 0, (x1 - cxPrime) / rx, (y1 - cyPrime) / ry)
        var delta = angle((x1 - cxPrime) / rx, (y1 - cyPrime) / ry, (-x1 - cxPrime) / rx, (-y1 - cyPrime) / ry)
        if !sweep, delta > 0 { delta -= 2 * .pi }
        if sweep, delta < 0 { delta += 2 * .pi }
        // Scale, then rotate, then move the unit circle to the ellipse.
        let transform = CGAffineTransform(translationX: center.x, y: center.y)
            .rotated(by: phi)
            .scaledBy(x: rx, y: ry)
        path.addArc(center: .zero, radius: 1, startAngle: startAngle, endAngle: startAngle + delta, clockwise: delta < 0, transform: transform)
    }
}

private struct Scanner {
    let bytes: [UInt8]
    var offset = 0

    init(_ bytes: [UInt8]) {
        self.bytes = bytes
    }

    func peek() -> UInt8? {
        offset < bytes.count ? bytes[offset] : nil
    }

    mutating func advance() {
        offset += 1
    }

    static func isCommand(_ byte: UInt8) -> Bool {
        "MmLlHhVvCcSsQqTtAaZz".utf8.contains(byte)
    }

    static func isNumberStart(_ byte: UInt8) -> Bool {
        (byte >= UInt8(ascii: "0") && byte <= UInt8(ascii: "9")) || byte == UInt8(ascii: "-") || byte == UInt8(ascii: "+") || byte == UInt8(ascii: ".")
    }

    mutating func skipSeparators() {
        while let byte = peek(), byte == UInt8(ascii: " ") || byte == UInt8(ascii: ",") || byte == UInt8(ascii: "\n") || byte == UInt8(ascii: "\t") || byte == UInt8(ascii: "\r") {
            advance()
        }
    }

    mutating func number() throws -> Double {
        skipSeparators()
        let begin = offset
        if let byte = peek(), byte == UInt8(ascii: "-") || byte == UInt8(ascii: "+") { advance() }
        var digits = false
        var dot = false
        while let byte = peek() {
            if byte >= UInt8(ascii: "0"), byte <= UInt8(ascii: "9") {
                digits = true
                advance()
            } else if byte == UInt8(ascii: "."), !dot {
                // A second dot starts the next number, as in `0.5.5`.
                dot = true
                advance()
            } else {
                break
            }
        }
        if digits, let byte = peek(), byte == UInt8(ascii: "e") || byte == UInt8(ascii: "E") {
            advance()
            if let sign = peek(), sign == UInt8(ascii: "-") || sign == UInt8(ascii: "+") { advance() }
            while let byte = peek(), byte >= UInt8(ascii: "0"), byte <= UInt8(ascii: "9") { advance() }
        }
        guard digits, let value = Double(String(decoding: bytes[begin..<offset], as: UTF8.self)) else {
            throw SVGPathError.missingNumber(offset: begin)
        }
        return value
    }

    /// Arc flags are one digit each and may be packed, as in `a1 1 0 01-1 1`.
    mutating func flag() throws -> Bool {
        skipSeparators()
        guard let byte = peek(), byte == UInt8(ascii: "0") || byte == UInt8(ascii: "1") else {
            throw SVGPathError.missingNumber(offset: offset)
        }
        advance()
        return byte == UInt8(ascii: "1")
    }

    mutating func point(offset origin: CGPoint) throws -> CGPoint {
        let x = try number()
        let y = try number()
        return CGPoint(x: origin.x + x, y: origin.y + y)
    }
}

extension Lucide {
    /// The icon outline on the 24 x 24 grid, parsed once per icon.
    public var path: CGPath {
        Self.outlines[self]?.path ?? CGMutablePath()
    }

    /// An immutable path. Core Graphics paths are safe to read from any
    /// thread once built; this wrapper only states that for the compiler.
    private struct Outline: @unchecked Sendable {
        let path: CGPath
    }

    private static let outlines: [Lucide: Outline] = Dictionary(uniqueKeysWithValues: allCases.map { icon in
        let path = (try? SVGPath.path(for: icon.elements)) ?? CGMutablePath()
        return (icon, Outline(path: path.copy() ?? path))
    })
}
