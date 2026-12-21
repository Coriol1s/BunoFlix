import CoreGraphics
import Foundation
@testable import NavigatorKit
import Testing

@Suite struct SVGPathTests {
    private func close(_ a: CGRect, _ b: CGRect, tolerance: CGFloat = 0.01) -> Bool {
        abs(a.minX - b.minX) < tolerance && abs(a.minY - b.minY) < tolerance
            && abs(a.width - b.width) < tolerance && abs(a.height - b.height) < tolerance
    }

    @Test func absoluteAndRelativeLines() throws {
        let path = try SVGPath.parse("M5 12h14m-7-7 7 7-7 7")
        #expect(close(path.boundingBoxOfPath, CGRect(x: 5, y: 5, width: 14, height: 14)))
    }

    @Test func implicitLinesAfterMove() throws {
        let path = try SVGPath.parse("M2 2 22 2 22 22")
        #expect(close(path.boundingBoxOfPath, CGRect(x: 2, y: 2, width: 20, height: 20)))
    }

    @Test func halfCircleArc() throws {
        // From (2, 12) to (22, 12) with radius 10, sweeping through y = 2.
        let path = try SVGPath.parse("M2 12a10 10 0 0 1 20 0")
        #expect(close(path.boundingBoxOfPath, CGRect(x: 2, y: 2, width: 20, height: 10)))
    }

    @Test func packedArcFlags() throws {
        let packed = try SVGPath.parse("M2 12a10 10 0 0120 0")
        let spaced = try SVGPath.parse("M2 12a10 10 0 0 1 20 0")
        #expect(close(packed.boundingBoxOfPath, spaced.boundingBoxOfPath))
    }

    @Test func undersizedArcRadiusScalesUp() throws {
        let path = try SVGPath.parse("M0 0A1 1 0 0 1 10 0")
        #expect(close(path.boundingBoxOfPath, CGRect(x: 0, y: -5, width: 10, height: 5)))
    }

    @Test func smoothCurvesReflectControlPoints() throws {
        let path = try SVGPath.parse("M0 0C0 10 10 10 10 0S20-10 20 0")
        let box = path.boundingBoxOfPath
        #expect(box.minY < 0 && box.maxY > 0)
        #expect(abs(box.maxX - 20) < 0.01)
    }

    @Test func compactNumbers() throws {
        let path = try SVGPath.parse("M.5.5l1-1L3 3e0")
        #expect(close(path.boundingBoxOfPath, CGRect(x: 0.5, y: -0.5, width: 2.5, height: 3.5)))
    }

    @Test func rejectsGarbage() {
        #expect(throws: SVGPathError.self) { try SVGPath.parse("M0 0 X") }
        #expect(throws: SVGPathError.self) { try SVGPath.parse("12 12") }
        #expect(throws: SVGPathError.self) { try SVGPath.parse("M0") }
    }

    @Test func shapes() throws {
        let path = try SVGPath.path(for: [
            .circle(cx: 12, cy: 12, r: 10),
            .rect(x: 3, y: 3, width: 4, height: 4, rx: 1, ry: 1),
            .line(x1: 1, y1: 1, x2: 2, y2: 2),
            .polyline([4, 4, 5, 5, 6, 4]),
        ])
        #expect(close(path.boundingBoxOfPath, CGRect(x: 1, y: 1, width: 21, height: 21)))
    }
}

@Suite struct LucideTests {
    @Test(arguments: Lucide.allCases)
    func everyIconParsesInsideTheGrid(icon: Lucide) throws {
        let path = try SVGPath.path(for: icon.elements)
        #expect(!path.isEmpty)
        let box = path.boundingBoxOfPath
        #expect(box.minX >= -0.01 && box.minY >= -0.01 && box.maxX <= 24.01 && box.maxY <= 24.01)
    }

    @Test func coversEveryIconMobileImports() {
        let expected = [
            "ArrowRight", "Captions", "CaptionsOff", "Check", "ChevronLeft", "ChevronRight", "ChevronsLeft",
            "ChevronsRight", "ChevronsUpDown", "CircleHelp", "CircleMinus", "Clapperboard", "Crop", "ExternalLink",
            "FastForward", "Film", "Gauge", "Globe2", "Heart", "House", "Info", "ListVideo", "Lock", "Moon",
            "MoveHorizontal", "Pause", "Play", "RefreshCw", "RotateCcw", "Scan", "Search", "SearchX", "Server",
            "ServerOff", "Settings", "Shuffle", "SlidersHorizontal", "Star", "Sun", "Tv", "User", "X", "Zap",
        ]
        let cases = Set(Lucide.allCases.map { "\($0)" })
        for name in expected {
            #expect(cases.contains(name.prefix(1).lowercased() + name.dropFirst()), "Missing \(name)")
        }
        #expect(Lucide.packageVersion == "1.82.0")
    }

    @Test func seekGlyphsUseTheirThinnerStroke() {
        #expect(Lucide.seek10Backward.defaultStrokeWidth == 1.75)
        #expect(Lucide.play.defaultStrokeWidth == 2)
    }

    @Test func playMatchesLucideGeometry() throws {
        let box = Lucide.play.path.boundingBoxOfPath
        #expect(abs(box.minX - 5) < 0.01)
        // The rounded tip: a 2-point arc centered near x = 19.
        #expect(abs(box.maxX - 21) < 0.02, "maxX \(box.maxX)")
        #expect(abs(box.minY - 3.0) < 0.05 && abs(box.maxY - 21.0) < 0.05, "\(box)")
    }
}
