import Foundation
import NavigatorKit

/// A moment a scene search found, and why it was picked. The player offers
/// them in turn and shows the reason behind its info button.
struct BunoSceneMoment: Hashable, Sendable {
    var seconds: Double
    var why: String
}

/// Finds a scene with Google's Gemini, using the person's own API key. The
/// film's title, its plot summary, its subtitles and the request are sent to
/// Google; nothing else is. Only scene searches use it.
enum BunoGemini {
    struct Failure: Error, Sendable {
        let message: String
    }

    struct Pick: Sendable {
        var seconds: Double
        var quote: String
        var why: String
    }

    struct Answer: Sendable {
        var picks: [Pick]
        var sure: Bool
        var model: String
    }

    /// Tried in order: the next one steps in when a model is retired, busy or
    /// out of free requests. All had a free tier in December 2026.
    private static let models = ["gemini-3.8-flash", "gemini-3.6-flash", "gemini-3.5-flash-lite", "gemini-flash-latest"]

    static func findScene(title: String, total: Double, scene: String, words: String, plot: [String],
                          cues: [BunoSceneMath.Cue], key: String) async throws(Failure) -> Answer {
        let script = BunoSceneMath.script(cues, total: total)
        let prompt = """
        Find a scene in a film or episode so a player can start from it.

        Title: \(title)
        Length: \(BunoSceneMath.clock(total))
        Scene wanted: \(scene)
        The person's exact words: \(words.isEmpty ? scene : words)

        Use what you know of this title together with the timed subtitles below. First work out which event the person \
        means, even when they describe it loosely, then find when it happens in this copy. Subtitles leave out what is \
        only seen: a gap with no dialogue is often the action itself, so use the lines just before and after an event to \
        place it. Characters may mention something long before or after it happens; choose the time it happens on screen, \
        not the time it is talked about.

        Reply with JSON only, in this shape:
        {"sure": true, "matches": [{"start": "0:47:12", "quote": "the nearest subtitle line, copied exactly", "why": "one short sentence"}]}
        Give up to 5 matches, the best first, each a different scene. "start" is where the scene begins, as h:mm:ss, never \
        past the length. "sure" is true only when the first match is clearly the scene wanted. If nothing fits, reply with \
        an empty list.

        Plot summary: \(plot.isEmpty ? "(none)" : plot.joined(separator: " "))

        Subtitles:
        \(script.isEmpty ? "(none; estimate the times from what you know of the title)" : script)
        """
        let (text, model) = try await ask(prompt, key: key)
        guard let object = jsonObject(in: text) else { throw Failure(message: "Gemini's answer couldn't be read") }
        let picks = object[arr: "matches"].compactMap { any -> Pick? in
            guard let raw = any as? JSONObject, let start = raw.str("start"), let time = BunoSceneMath.seconds(start),
                  time >= 0, time < total else { return nil }
            let quote = raw.str("quote") ?? ""
            return Pick(seconds: BunoSceneMath.settle(time, quote: quote, cues: cues), quote: quote, why: raw.str("why") ?? "")
        }
        return Answer(picks: picks, sure: BunoJSON.bool(object["sure"]) ?? false, model: model)
    }

    /// One tiny request, for the Test button.
    static func test(key: String) async -> String {
        guard !key.isEmpty else { return "Paste a Gemini API key first." }
        do {
            let (_, model) = try await ask("Reply with JSON only: {\"ok\": true}", key: key)
            return "Working, with \(model)."
        } catch {
            return error.message + "."
        }
    }

    // MARK: Request

    private static func ask(_ prompt: String, key: String) async throws(Failure) -> (text: String, model: String) {
        var last = Failure(message: "Gemini couldn't be reached")
        for model in models {
            // some models may not take the JSON setting; the prompt asks for JSON as well.
            for json in [true, false] {
                guard !Task.isCancelled else { throw Failure(message: "Stopped") }
                guard let url = URL(string: "https://generativelanguage.googleapis.com/v1beta/models/\(model):generateContent") else { break }
                var body: JSONObject = [
                    "contents": [["role": "user", "parts": [["text": prompt]]]],
                    // thrillers trip the default filters; this only lets ordinary film violence through.
                    "safetySettings": ["HARASSMENT", "HATE_SPEECH", "SEXUALLY_EXPLICIT", "DANGEROUS_CONTENT"].map {
                        ["category": "HARM_CATEGORY_\($0)", "threshold": "BLOCK_ONLY_HIGH"]
                    },
                ]
                if json { body["generationConfig"] = ["responseMimeType": "application/json"] }
                // the key travels in a header, so it never lands in an address or a log.
                let request = BunoHTTP.request(url, method: "POST", headers: ["x-goog-api-key": key], json: body, timeout: 90)
                let data: Data
                let status: Int
                do {
                    let (got, response) = try await URLSession.shared.data(for: request)
                    data = got
                    status = (response as? HTTPURLResponse)?.statusCode ?? 0
                } catch {
                    throw Failure(message: (error as? URLError)?.code == .timedOut ? "Gemini took too long" : "Gemini couldn't be reached")
                }
                let object = BunoJSON.object(data) ?? [:]
                if status == 200 {
                    let first = object[arr: "candidates"].first as? JSONObject
                    let text = (first?[obj: "content"]?[arr: "parts"] ?? [])
                        .compactMap { $0 as? JSONObject }
                        // thinking models may send their notes along; those are not the answer.
                        .filter { BunoJSON.bool($0["thought"]) != true }
                        .compactMap { $0.str("text") }
                        .joined()
                    if !text.isEmpty { return (text, model) }
                    last = Failure(message: object[obj: "promptFeedback"]?.str("blockReason") != nil
                        ? "Gemini declined this request" : "Gemini sent an empty answer")
                    break
                }
                let detail = object[obj: "error"]?.str("message") ?? ""
                if status == 401 || status == 403 || detail.localizedCaseInsensitiveContains("api key") {
                    throw Failure(message: "Google didn't accept the Gemini key")
                }
                if status == 429 {
                    last = Failure(message: "The Gemini key is out of requests for now")
                    break
                }
                last = Failure(message: "Gemini answered with an error (\(status))")
                // a bad request may only be about the JSON setting, so ask once more without it.
                if status != 400 { break }
            }
        }
        throw last
    }

    /// The JSON in an answer, with or without a code fence round it.
    private static func jsonObject(in text: String) -> JSONObject? {
        guard let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"), start < end else { return nil }
        return BunoJSON.object(Data(text[start...end].utf8))
    }
}
