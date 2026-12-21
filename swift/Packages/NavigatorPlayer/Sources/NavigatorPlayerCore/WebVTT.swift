import Foundation

/// A timed text cue the host draws over the video.
public struct PlayerTextCue: Equatable, Sendable {
    public var start: Double
    public var end: Double
    public var text: String

    public init(start: Double, end: Double, text: String) {
        self.start = start
        self.end = end
        self.text = text
    }
}

/// A small WebVTT reader for the AVPlayer fallback, which has no decoder for
/// the server's external text subtitles. Positioning settings are ignored, as
/// in the engine path; inline tags are stripped.
public enum WebVTT {
    public static func parse(_ text: String) -> [PlayerTextCue] {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
        var cues: [PlayerTextCue] = []
        var index = 0
        while index < lines.count {
            let line = lines[index]
            guard line.contains("-->") else { index += 1; continue }
            let parts = line.components(separatedBy: "-->")
            let startText = parts[0].trimmingCharacters(in: .whitespaces)
            let endText = parts[1].trimmingCharacters(in: .whitespaces).split(separator: " ").first.map(String.init) ?? ""
            index += 1
            var body: [String] = []
            while index < lines.count, !lines[index].trimmingCharacters(in: .whitespaces).isEmpty {
                body.append(lines[index])
                index += 1
            }
            guard let start = timestamp(startText), let end = timestamp(endText), end > start else { continue }
            let cueText = stripTags(body.joined(separator: "\n"))
            if !cueText.isEmpty { cues.append(PlayerTextCue(start: start, end: end, text: cueText)) }
        }
        return cues.sorted { $0.start < $1.start }
    }

    /// `01:02:03.456` or `02:03.456` in seconds.
    public static func timestamp(_ text: String) -> Double? {
        let fields = text.replacingOccurrences(of: ",", with: ".").split(separator: ":")
        guard (2...3).contains(fields.count) else { return nil }
        var seconds = 0.0
        for field in fields {
            guard let value = Double(field) else { return nil }
            seconds = seconds * 60 + value
        }
        return seconds
    }

    static func stripTags(_ text: String) -> String {
        var result = ""
        var inTag = false
        for character in text {
            if character == "<" { inTag = true; continue }
            if character == ">" { inTag = false; continue }
            if !inTag { result.append(character) }
        }
        return result
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&nbsp;", with: "\u{00A0}")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The text of every cue showing at `time`, one per line.
    public static func activeText(_ cues: [PlayerTextCue], at time: Double) -> String {
        guard time.isFinite else { return "" }
        return cues.filter { $0.start <= time && time < $0.end }.map(\.text).joined(separator: "\n")
    }

    /// The text showing at playback `clock` for a track the viewer has retimed
    /// by `delay` seconds. A later delay shows each line after its time, so
    /// the lookup uses an earlier clock.
    public static func activeText(_ cues: [PlayerTextCue], clock: Double, delay: Double) -> String {
        activeText(cues, at: clock - delay)
    }
}
