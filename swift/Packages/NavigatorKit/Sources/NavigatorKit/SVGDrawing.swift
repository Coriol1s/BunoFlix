import CoreGraphics
import Foundation

/// A small SVG reader for the bundled network marks (`NetworkMarks.json`).
/// It covers what those files use: `svg`, `g`, `path`, `rect`, `polygon`,
/// `defs` and `clipPath`, with inherited `fill`, `fill-rule`,
/// `fill-opacity`, `stroke` and `stroke-width`, `translate`, `scale` and
/// `matrix` transforms, and `clip-path` references. Paths come out in
/// view box coordinates, ready to draw.
public struct SVGDrawing {
    public enum Paint: Equatable, Sendable {
        /// `__INK__`: the theme's foreground.
        case ink
        /// `__SURFACE__`: the tile behind the mark.
        case surface
        /// Any other color, as written in the file.
        case color(String)
    }

    public struct Shape {
        public let path: CGPath
        public let fill: Paint?
        public let fillOpacity: Double
        public let evenOdd: Bool
        public let stroke: Paint?
        public let strokeWidth: Double
        /// The clip in view box coordinates, when the shape or a group has one.
        public let clip: CGPath?
    }

    public let viewBox: CGRect
    public let shapes: [Shape]

    public var aspect: Double { viewBox.height > 0 ? viewBox.width / viewBox.height : 1 }

    public init?(svg: String) {
        guard let data = svg.data(using: .utf8) else { return nil }
        let reader = Reader()
        let parser = XMLParser(data: data)
        parser.delegate = reader
        guard parser.parse(), let root = reader.root, root.name == "svg" else { return nil }
        let box = Self.numbers(root.attributes["viewBox"] ?? "")
        let width = Double(root.attributes["width"] ?? "") ?? 0
        let height = Double(root.attributes["height"] ?? "") ?? 0
        viewBox = box.count == 4 ? CGRect(x: box[0], y: box[1], width: box[2], height: box[3]) : CGRect(x: 0, y: 0, width: width, height: height)
        var clips: [String: Node] = [:]
        root.collect(into: &clips)
        var output: [Shape] = []
        Self.walk(root, style: Style(), transform: .identity, clip: nil, clips: clips, into: &output)
        shapes = output
    }

    // MARK: Tree walk

    private struct Style {
        var fill: Paint? = .color("#000")
        var fillOpacity: Double = 1
        var evenOdd = false
        var stroke: Paint?
        var strokeWidth: Double = 1

        func applying(_ attributes: [String: String]) -> Style {
            var style = self
            if let fill = attributes["fill"] { style.fill = SVGDrawing.paint(fill) }
            if let opacity = attributes["fill-opacity"].flatMap(Double.init) { style.fillOpacity = opacity }
            if let rule = attributes["fill-rule"] { style.evenOdd = rule == "evenodd" }
            if let stroke = attributes["stroke"] { style.stroke = SVGDrawing.paint(stroke) }
            if let width = attributes["stroke-width"].flatMap(Double.init) { style.strokeWidth = width }
            return style
        }
    }

    private static func walk(_ node: Node, style: Style, transform: CGAffineTransform, clip: CGPath?, clips: [String: Node], into output: inout [Shape]) {
        guard node.name != "defs", node.name != "clipPath" else { return }
        let style = style.applying(node.attributes)
        let transform = (node.attributes["transform"].map(Self.transform) ?? .identity).concatenating(transform)
        var clip = clip
        if let reference = node.attributes["clip-path"], let id = Self.reference(reference), let clipNode = clips[id],
           let clipPath = Self.clipPath(clipNode, transform: transform) {
            clip = clip.map { $0.intersection(clipPath) } ?? clipPath
        }
        if let path = shapePath(node) {
            var matrix = transform
            if let transformed = path.copy(using: &matrix) {
                output.append(Shape(path: transformed, fill: style.fill, fillOpacity: style.fillOpacity, evenOdd: style.evenOdd,
                                    stroke: style.stroke, strokeWidth: style.strokeWidth * Self.scale(of: transform), clip: clip))
            }
        }
        for child in node.children {
            walk(child, style: style, transform: transform, clip: clip, clips: clips, into: &output)
        }
    }

    private static func clipPath(_ node: Node, transform: CGAffineTransform) -> CGPath? {
        let path = CGMutablePath()
        func add(_ node: Node, _ transform: CGAffineTransform) {
            let transform = (node.attributes["transform"].map(Self.transform) ?? .identity).concatenating(transform)
            if let shape = shapePath(node) { path.addPath(shape, transform: transform) }
            node.children.forEach { add($0, transform) }
        }
        node.children.forEach { add($0, transform) }
        return path.isEmpty ? nil : path
    }

    private static func shapePath(_ node: Node) -> CGPath? {
        switch node.name {
        case "path":
            return node.attributes["d"].flatMap { try? SVGPath.parse($0) }
        case "rect":
            let value = { (key: String) in Double(node.attributes[key] ?? "") ?? 0 }
            let rect = CGRect(x: value("x"), y: value("y"), width: value("width"), height: value("height"))
            return rect.isEmpty ? nil : CGPath(rect: rect, transform: nil)
        case "polygon":
            let values = numbers(node.attributes["points"] ?? "")
            guard values.count >= 4 else { return nil }
            let path = CGMutablePath()
            path.move(to: CGPoint(x: values[0], y: values[1]))
            stride(from: 2, to: values.count - 1, by: 2).forEach { path.addLine(to: CGPoint(x: values[$0], y: values[$0 + 1])) }
            path.closeSubpath()
            return path
        default:
            return nil
        }
    }

    // MARK: Attribute values

    static func paint(_ value: String) -> Paint? {
        switch value.trimmingCharacters(in: .whitespaces) {
        case "none": nil
        case "__INK__": .ink
        case "__SURFACE__": .surface
        case let other: .color(other)
        }
    }

    static func numbers(_ value: String) -> [Double] {
        value.split(whereSeparator: { $0 == " " || $0 == "," || $0 == "\n" || $0 == "\t" }).compactMap { Double($0) }
    }

    static func reference(_ value: String) -> String? {
        guard let start = value.range(of: "url(#"), let end = value.range(of: ")", range: start.upperBound..<value.endIndex) else { return nil }
        return String(value[start.upperBound..<end.lowerBound])
    }

    /// Composes a transform list such as `translate(10 2) scale(0.5)`. As in
    /// SVG, the rightmost transform applies to the shape first.
    static func transform(_ value: String) -> CGAffineTransform {
        var result = CGAffineTransform.identity
        let scanner = value.replacingOccurrences(of: ",", with: " ")
        var remaining = Substring(scanner)
        var transforms: [CGAffineTransform] = []
        while let open = remaining.firstIndex(of: "("), let close = remaining[open...].firstIndex(of: ")") {
            let name = remaining[..<open].trimmingCharacters(in: .whitespaces)
            let values = numbers(String(remaining[remaining.index(after: open)..<close]))
            switch name {
            case "translate" where !values.isEmpty:
                transforms.append(CGAffineTransform(translationX: values[0], y: values.count > 1 ? values[1] : 0))
            case "scale" where !values.isEmpty:
                transforms.append(CGAffineTransform(scaleX: values[0], y: values.count > 1 ? values[1] : values[0]))
            case "matrix" where values.count == 6:
                transforms.append(CGAffineTransform(a: values[0], b: values[1], c: values[2], d: values[3], tx: values[4], ty: values[5]))
            default:
                break
            }
            remaining = remaining[remaining.index(after: close)...]
        }
        for transform in transforms.reversed() { result = result.concatenating(transform) }
        return result
    }

    private static func scale(of transform: CGAffineTransform) -> Double {
        sqrt(abs(transform.a * transform.d - transform.b * transform.c))
    }

    // MARK: XML

    private final class Node {
        let name: String
        let attributes: [String: String]
        var children: [Node] = []

        init(name: String, attributes: [String: String]) {
            self.name = name
            self.attributes = attributes
        }

        func collect(into clips: inout [String: Node]) {
            if name == "clipPath", let id = attributes["id"] { clips[id] = self }
            children.forEach { $0.collect(into: &clips) }
        }
    }

    private final class Reader: NSObject, XMLParserDelegate {
        var root: Node?
        private var stack: [Node] = []

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                    qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
            let node = Node(name: elementName, attributes: attributeDict)
            if let parent = stack.last { parent.children.append(node) } else { root = node }
            stack.append(node)
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
            _ = stack.popLast()
        }
    }
}

extension NetworkLogo {
    /// The mark as drawable shapes, with ink and surface left as roles.
    public var drawing: SVGDrawing? {
        SVGDrawing(svg: svg(ink: "__INK__", surface: "__SURFACE__"))
    }
}
