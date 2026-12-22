import CoreGraphics
import Foundation
import ImageIO
import NaturalLanguage
import NavigatorKit
import Vision
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Finds a scene for Ask Buno.
///
/// 1. Read what is said: the file's own text subtitles, else SubDL's, with
///    sound captions ("[thunder]") merged in when SubDL has them.
/// 2. With a Gemini key saved, Gemini reads the whole script and picks the
///    moments (`BunoGemini`). An exact quote skips it: the film settles that.
/// 3. Without a key, or when Gemini can't answer, search on this device:
///    Apple's image classifier over the server's trickplay thumbnails, the
///    plot summary where it mentions the scene, and `BunoSceneMath` scoring
///    every moment of the film on all of that. Apple's language model only
///    breaks ties; it never chooses where to look.
@MainActor
enum BunoSceneFinder {
    typealias Cue = BunoSceneMath.Cue

    struct Match: Sendable {
        /// Best first; never empty. The player offers the rest in turn.
        let moments: [BunoSceneMoment]
        /// The film's own words or pictures back the first one up.
        let sure: Bool
        let note: String?
    }

    /// `words` is what the person typed, which can say more than the scene
    /// the assistant took from it.
    static func findScene(
        item: MediaItem,
        catalog: CatalogTitle?,
        scene: String,
        words: String,
        jellyfin: BunoJellyfin,
        onStatus: ((String) -> Void)? = nil
    ) async -> Match? {
        onStatus?("Reading subtitles…")
        let raw = await jellyfin.get("/Users/\(jellyfin.session.userID)/Items/\(item.id)", ["fields": "Chapters,Trickplay,MediaSources"])
        let info = BunoJSON.object(raw) ?? [:]
        async let plotLoad = fetchWikipediaPlot(title: item.kind == .episode ? (item.seriesName ?? item.name) : item.name,
                                                year: item.kind == .episode ? nil : item.year, isEpisode: item.kind == .episode)
        let (loaded, sourceNote) = await loadCues(item: item, info: info, catalog: catalog, jellyfin: jellyfin)
        var cues = loaded
        let quoted = BunoSceneMath.quoted(scene) != nil
        if !quoted, !cues.isEmpty, !BunoSubDL.apiKey.isEmpty {
            onStatus?("Checking sound cues…")
            cues = await mergeSoundCaptions(item: item, catalog: catalog, base: cues)
        }
        let runtime = (info.num("RunTimeTicks") ?? 0) / 10_000_000
        let total = runtime > 60 ? runtime : (cues.map(\.end).max() ?? 0)
        guard total > 60 else { return nil }
        // subtitles from another cut can run past this file.
        cues = cues.filter { $0.start < total }
        let lineCount = cues.count
        // chapters somebody named say where things are; "Chapter 7" does not.
        for case let chapter as JSONObject in info[arr: "Chapters"] {
            guard let name = chapter.str("Name"), let ticks = chapter.num("StartPositionTicks"),
                  name.range(of: #"^(chapter|scene)?\s*[\d:.]*$"#, options: [.regularExpression, .caseInsensitive]) == nil else { continue }
            cues.append(Cue(start: ticks / 10_000_000, end: ticks / 10_000_000 + 5, text: "[Chapter: \(name)]"))
        }

        onStatus?("Reading the plot…")
        let plot = await plotLoad
        guard !Task.isCancelled else { return nil }

        // what the search had to go on, for the player's note.
        var used = ["Looked for: \(scene)"]
        used.append(lineCount == 0 ? "Subtitles: none it could read" : "Subtitles: \(lineCount) lines from \(sourceNote == nil ? "the file" : "SubDL")")
        used.append(item.kind == .episode ? "Plot summary: not used for episodes" : plot.isEmpty ? "Plot summary: not found" : "Plot summary: found")

        // a line quoted word for word is settled by the subtitles alone.
        if quoted {
            let exact = await search(cues, total, BunoSceneMath.query(scene, keywords: [], lines: []), [], [], [])
            if let top = exact.first, top.evidence >= 0.85 {
                return Match(moments: exact.map { moment($0, by: "Matched the quote in the subtitles", used: used) }, sure: true, note: sourceNote)
            }
        }

        let key = BunoConfig.shared.geminiKey.bunoTrim
        var note = sourceNote
        if !key.isEmpty {
            onStatus?("Asking Gemini…")
            var name = item.name
            if item.kind == .episode {
                let code = [item.seasonNumber.map { "season \($0)" }, item.episodeNumber.map { "episode \($0)" }].compactMap { $0 }
                name = ([item.seriesName, code.joined(separator: " "), item.name] as [String?]).compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")
            } else if let year = item.year {
                name += " (\(year))"
            }
            do {
                let answer = try await BunoGemini.findScene(title: name, total: total, scene: scene, words: words, plot: plot, cues: cues, key: key)
                var moments: [BunoSceneMoment] = []
                for pick in answer.picks where moments.allSatisfy({ abs($0.seconds - pick.seconds) >= 45 }) {
                    let reason = pick.why.isEmpty ? "No reason given" : pick.why
                    let near = pick.quote.isEmpty ? [] : ["Near: \u{201C}\(pick.quote.prefix(140))\u{201D}"]
                    moments.append(BunoSceneMoment(seconds: pick.seconds, why: ([reason] + near + used + ["Found by \(answer.model)"]).joined(separator: "\n")))
                }
                if !moments.isEmpty {
                    // with no subtitles the times are from the model's memory of the film.
                    return Match(moments: moments, sure: answer.sure && lineCount > 0, note: sourceNote)
                }
                used.append("Gemini found nothing that fits")
            } catch {
                guard !Task.isCancelled else { return nil }
                used.append("\(error.message), so this was searched on the device")
                note = [sourceNote, error.message + "."].compactMap { $0 }.joined(separator: " ")
            }
        }
        return await findOnDevice(item: item, scene: scene, quoted: quoted, info: info, cues: cues, total: total, plot: plot,
                                  jellyfin: jellyfin, used: used, note: note, onStatus: onStatus)
    }

    private static func moment(_ hit: BunoSceneMath.Hit, by reason: String, used: [String]) -> BunoSceneMoment {
        let near = hit.text.isEmpty ? ["No dialogue here"] : ["Near: \u{201C}\(hit.text.prefix(140))\u{201D}"]
        return BunoSceneMoment(seconds: hit.start, why: ([reason] + near + used).joined(separator: "\n"))
    }

    private static func findOnDevice(
        item: MediaItem, scene: String, quoted: Bool, info: JSONObject, cues: [Cue], total: Double, plot: [String],
        jellyfin: BunoJellyfin, used: [String], note: String?, onStatus: ((String) -> Void)?
    ) async -> Match? {
        var used = used
        onStatus?("Thinking about the scene…")
        let plan = await planScene(question: scene, title: item.name, plot: plot)
        let query = BunoSceneMath.query(scene, keywords: plan.keywords, lines: plan.lines, related: nearWords)

        var priors: [BunoSceneMath.Prior] = []
        var plotLine = ""
        if !quoted {
            let alike = BunoSceneMath.standOut(await likeness(of: scene, to: plot))
            if let found = BunoSceneMath.plotSentence(plot, query: query, suggested: plan.sentence >= 0 ? plan.sentence : nil, similarity: alike) {
                plotLine = plot[found.index]
                let times = BunoSceneMath.alignPlot(plot, cues: cues, total: total)
                // less sure of the time when there is no dialogue to line the plot up with.
                priors.append(.init(center: times[found.index], spread: cues.isEmpty ? total * 0.08 : 240, weight: 1.3 * found.trust))
            }
            if let percent = plan.percent, (1...99).contains(percent) {
                // the small model's memory of a film is vague, so this is only a nudge.
                priors.append(.init(center: Double(percent) / 100 * total, spread: total * 0.18, weight: 0.25))
            }
        }

        var picture: [(time: Double, strength: Double)] = []
        if !quoted {
            if let strip = FilmStrip(info: info, itemID: item.id, jellyfin: jellyfin) {
                onStatus?("Looking through the film…")
                picture = await strip.look(for: query.concepts.map { Array($0.terms.filter { $0.value >= 0.6 }.keys) })
                used.append(picture.isEmpty ? "Preview images: nothing in them to look for" : "Preview images: \(picture.count) checked")
            } else {
                used.append("Preview images: the server has none")
            }
        }

        onStatus?("Picking the moment…")
        let windows = BunoSceneMath.windows(cues, total: total)
        let similarity = quoted ? [] : BunoSceneMath.standOut(await likeness(of: scene, to: windows.map(\.text)))
        let known = priors
        let seen = picture
        let hits = await search(cues, total, query, known, similarity, seen)
        guard let top = hits.first else { return nil }
        // nothing in the film, the plot or the wording points anywhere: say so instead of guessing.
        guard top.evidence >= 0.12 || !plotLine.isEmpty || query.placement != nil else { return nil }

        var order = hits
        let close = hits.filter { $0.score >= top.score * 0.75 }
        if close.count > 1, top.evidence < 0.75,
           let pick = await pickScene(question: scene, plot: plotLine, moments: close), pick > 0 {
            order.removeAll { $0 == close[pick] }
            order.insert(close[pick], at: 0)
        }
        if !plotLine.isEmpty { used.append("Plot line: \(plotLine.prefix(140))") }
        used.append("Searched on this device")
        let facts = used
        return Match(moments: order.map { moment($0, by: "\(Int($0.evidence * 100))% of what was asked shows up here", used: facts) },
                     sure: order[0].evidence >= 0.4, note: note)
    }

    @concurrent
    private nonisolated static func search(_ cues: [Cue], _ total: Double, _ query: BunoSceneMath.Query, _ priors: [BunoSceneMath.Prior],
                                           _ similarity: [Double], _ picture: [(time: Double, strength: Double)]) async -> [BunoSceneMath.Hit] {
        BunoSceneMath.search(cues: cues, total: total, query: query, priors: priors, similarity: similarity, picture: picture)
    }

    // MARK: Meaning

    /// Words the phone's own word list puts next to this one.
    private nonisolated static func nearWords(_ word: String) -> [(String, Double)] {
        guard let list = NLEmbedding.wordEmbedding(for: .english) else { return [] }
        return list.neighbors(for: word, maximumCount: 8).compactMap { near, distance in
            distance < 1 ? (near, 1 - distance * 0.5) : nil
        }
    }

    /// How alike each text reads to the request, higher is closer.
    @concurrent
    private nonisolated static func likeness(of request: String, to texts: [String]) async -> [Double] {
        guard let model = NLEmbedding.sentenceEmbedding(for: .english) else { return texts.map { _ in 0 } }
        let asked = request.lowercased()
        return texts.map { text in
            text.count < 8 ? 0 : 2 - model.distance(between: asked, and: String(text.lowercased().prefix(300)))
        }
    }

    // MARK: Subtitle loading

    private static func loadCues(item: MediaItem, info: JSONObject, catalog: CatalogTitle?, jellyfin: BunoJellyfin) async -> ([Cue], String?) {
        // 1. The file's own text subtitles.
        var foreign: [Cue] = []
        if let source = info[arr: "MediaSources"].first as? JSONObject, let sourceID = source.str("Id") {
            let textCodecs: Set<String> = ["srt", "subrip", "ass", "ssa", "webvtt", "vtt", "mov_text"]
            var tracks: [(index: Int, lang: String, isDefault: Bool, forced: Bool)] = []
            for case let m as JSONObject in source[arr: "MediaStreams"] {
                guard m.str("Type") == "Subtitle", let codec = m.str("Codec")?.lowercased(), textCodecs.contains(codec),
                      let index = m.int("Index") else { continue }
                tracks.append((index: index, lang: (m.str("Language") ?? "").lowercased(),
                               isDefault: BunoJSON.bool(m["IsDefault"]) ?? false, forced: BunoJSON.bool(m["IsForced"]) ?? false))
            }
            func rank(_ t: (index: Int, lang: String, isDefault: Bool, forced: Bool)) -> Int {
                (t.lang.hasPrefix("en") ? 0 : t.lang.isEmpty || t.lang == "und" ? 10 : 20) + (t.forced ? 5 : 0) + (t.isDefault ? 0 : 1)
            }
            for track in tracks.sorted(by: { rank($0) < rank($1) }).prefix(2) {
                let path = "/Videos/\(item.id)/\(sourceID)/Subtitles/\(track.index)/Stream.srt"
                // the server may have to pull the track out of a large file first, which can take a minute.
                guard let request = jellyfin.request(path, timeout: 90),
                      let (data, response) = try? await URLSession.shared.data(for: request),
                      (response as? HTTPURLResponse)?.statusCode == 200 else { continue }
                let parsed = parseSRT(String(decoding: data, as: UTF8.self))
                guard parsed.count >= 15 else { continue }
                if rank(track) < 20 { return (parsed, nil) }
                if foreign.isEmpty { foreign = parsed }
            }
        }

        // 2. SubDL English subtitle (without adding to library).
        if !BunoSubDL.apiKey.isEmpty {
            let isEp = item.kind == .episode
            let found = await BunoSubDL.search(
                name: isEp ? (item.seriesName ?? item.name) : item.name,
                year: item.year,
                isEpisode: isEp,
                season: item.seasonNumber,
                episode: item.episodeNumber,
                tmdbID: catalog?.tmdbID.map(String.init),
                imdbID: catalog?.id,
                languages: ["EN"]
            )
            let ordered = found.sorted { a, b in
                if a.hearingImpaired != b.hearingImpaired { return a.hearingImpaired }
                return a.downloads > b.downloads
            }
            let ep: (Int, Int)? = (item.seasonNumber != nil && item.episodeNumber != nil) ? (item.seasonNumber!, item.episodeNumber!) : nil
            for sub in ordered.prefix(3) {
                if let file = await BunoSubDL.download(result: sub, preferredEpisode: ep) {
                    let parsed = parseSRT(String(decoding: file.data, as: UTF8.self))
                    if parsed.count >= 15 {
                        return (parsed, "Matched via SubDL English subtitles.")
                    }
                }
            }
        }

        return (foreign, nil)
    }

    private static func mergeSoundCaptions(item: MediaItem, catalog: CatalogTitle?, base: [Cue]) async -> [Cue] {
        let hasSoundTags = base.prefix(80).contains { $0.text.contains("[") || $0.text.contains("(") }
        if hasSoundTags { return base }
        let isEp = item.kind == .episode
        let found = await BunoSubDL.search(
            name: isEp ? (item.seriesName ?? item.name) : item.name,
            year: item.year,
            isEpisode: isEp,
            season: item.seasonNumber,
            episode: item.episodeNumber,
            tmdbID: catalog?.tmdbID.map(String.init),
            imdbID: catalog?.id,
            languages: ["EN"]
        )
        guard let hi = found.first(where: \.hearingImpaired) else { return base }
        let ep: (Int, Int)? = (item.seasonNumber != nil && item.episodeNumber != nil) ? (item.seasonNumber!, item.episodeNumber!) : nil
        guard let file = await BunoSubDL.download(result: hi, preferredEpisode: ep) else { return base }
        let hiCues = parseSRT(String(decoding: file.data, as: UTF8.self))
        guard hiCues.count >= 15 else { return base }

        // Estimate scale (handles PAL 25 / 23.976) & offset from shared dialogue lines.
        let baseMap = Dictionary(base.compactMap { c -> (String, Double)? in
            let k = normLine(c.text)
            return k.count >= 16 ? (k, c.start) : nil
        }, uniquingKeysWith: { a, _ in a })

        var pairs: [(Double, Double)] = []
        for c in hiCues {
            let k = normLine(c.text)
            if k.count >= 16, let bt = baseMap[k] {
                pairs.append((c.start, bt))
            }
        }
        var scale = 1.0
        var offset = 0.0
        if pairs.count >= 6 {
            let first = pairs[0]
            let last = pairs[pairs.count - 1]
            let dt = last.0 - first.0
            if dt > 300 {
                let rawScale = (last.1 - first.1) / dt
                if abs(rawScale - 1.0) < 0.08 { scale = rawScale }
            }
            let offsets = pairs.map { $0.1 - scale * $0.0 }.sorted()
            offset = offsets[offsets.count / 2]
        }

        let extras = hiCues.compactMap { c -> Cue? in
            guard c.text.contains("[") || c.text.contains("(") else { return nil }
            let t = c.start * scale + offset
            guard t >= 0 else { return nil }
            return Cue(start: t, end: c.end * scale + offset, text: c.text)
        }
        return (base + extras).sorted { $0.start < $1.start }
    }

    // MARK: SRT parsing

    static func parseSRT(_ text: String) -> [Cue] {
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let blocks = normalized.components(separatedBy: "\n\n")
        var cues: [Cue] = []
        cues.reserveCapacity(blocks.count)
        for block in blocks {
            let lines = block.split(separator: "\n").map { String($0).bunoTrim }.filter { !$0.isEmpty }
            guard let arrowIdx = lines.firstIndex(where: { $0.contains("-->") }) else { continue }
            let parts = lines[arrowIdx].components(separatedBy: "-->")
            guard parts.count >= 2,
                  let start = parseTimestamp(parts[0]),
                  let end = parseTimestamp(parts[1]) else { continue }
            let body = lines[(arrowIdx + 1)...].joined(separator: " ")
                .replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
                .replacingOccurrences(of: #"\{\\[^}]+\}"#, with: "", options: .regularExpression)
                .bunoTrim
            if !body.isEmpty {
                cues.append(Cue(start: start, end: max(start, end), text: body))
            }
        }
        return cues
    }

    private static func parseTimestamp(_ raw: String) -> Double? {
        let s = raw.bunoTrim.split(separator: " ").first.map(String.init) ?? ""
        let clean = s.replacingOccurrences(of: ",", with: ".")
        let comps = clean.split(separator: ":").compactMap { Double($0) }
        if comps.count == 3 { return comps[0] * 3600 + comps[1] * 60 + comps[2] }
        if comps.count == 2 { return comps[0] * 60 + comps[1] }
        return nil
    }

    // MARK: Wikipedia plot + DP alignment

    private static func fetchWikipediaPlot(title: String, year: Int?, isEpisode: Bool) async -> [String] {
        // a series article sums up the whole show, which says nothing about where one episode's scene is.
        guard !isEpisode else { return [] }
        let query = year.map { "\(title) \($0) film" } ?? "\(title) film"
        guard let searchURL = BunoHTTP.url("https://en.wikipedia.org/w/api.php", "", [
            "action": "query", "list": "search", "srsearch": query, "srlimit": "1", "format": "json",
        ]),
        let sRes = await BunoHTTP.send(BunoHTTP.request(searchURL, timeout: 10)),
        sRes.status == 200,
        let sObj = BunoJSON.object(sRes.data),
        let first = (sObj[obj: "query"]?[arr: "search"].first as? JSONObject),
        let pageTitle = first.str("title") else { return [] }

        guard let extURL = BunoHTTP.url("https://en.wikipedia.org/w/api.php", "", [
            "action": "query", "prop": "extracts", "explaintext": "1", "titles": pageTitle, "format": "json",
        ]),
        let eRes = await BunoHTTP.send(BunoHTTP.request(extURL, timeout: 10)),
        eRes.status == 200,
        let pages = BunoJSON.object(eRes.data)?[obj: "query"]?[obj: "pages"],
        let page = pages.values.first as? JSONObject,
        let extract = page.str("extract") else { return [] }

        // Extract the == Plot == section.
        let lines = extract.components(separatedBy: "\n")
        var inPlot = false
        var plotLines: [String] = []
        for line in lines {
            let trimmed = line.bunoTrim
            if trimmed.hasPrefix("==") {
                let lower = trimmed.lowercased()
                if lower.contains("plot") || lower.contains("synopsis") {
                    inPlot = true
                    continue
                } else if inPlot {
                    break
                }
            }
            if inPlot, !trimmed.isEmpty { plotLines.append(trimmed) }
        }
        let joined = plotLines.joined(separator: " ")
        guard !joined.isEmpty else { return [] }
        var sentences: [String] = []
        joined.enumerateSubstrings(in: joined.startIndex..<joined.endIndex, options: .bySentences) { sub, _, _, _ in
            guard let s = sub?.bunoTrim, s.count >= 25 else { return }
            sentences.append(s)
        }
        return Array(sentences.prefix(60))
    }

    // MARK: On-device FoundationModels calls

    private struct ScenePlan {
        var sentence: Int = -1
        var percent: Int?
        var keywords: [String] = []
        var lines: [String] = []
    }

    private static func planScene(question: String, title: String, plot: [String]) async -> ScenePlan {
        #if canImport(FoundationModels)
        if #available(iOS 26, *), SystemLanguageModel.default.availability == .available {
            let numberedPlot = plot.prefix(45).enumerated().map { "\($0.offset): \($0.element)" }.joined(separator: "\n")
            let prompt = """
            Movie/show: \(title)
            Requested moment: \(question)
            Numbered plot:
            \(numberedPlot.isEmpty ? "(no plot available)" : numberedPlot)
            """
            let session = LanguageModelSession(
                model: .default,
                instructions: "Say which numbered plot sentence describes the requested moment, or -1 when none of them does. Most plots leave some scenes out, so -1 is often right. List words likely said or heard in the moment."
            )
            if let out = try? await session.respond(to: prompt, generating: BunoScenePlanOut.self, options: GenerationOptions(sampling: .greedy)) {
                return ScenePlan(
                    sentence: out.content.sentenceIndex,
                    percent: out.content.percent,
                    keywords: out.content.keywords,
                    lines: out.content.likelyLines
                )
            }
        }
        #endif
        // without the model the search still runs on the request's own words.
        return ScenePlan()
    }

    /// The model's choice between close moments, or nil when it gives none that exists.
    private static func pickScene(question: String, plot: String, moments: [BunoSceneMath.Hit]) async -> Int? {
        #if canImport(FoundationModels)
        if #available(iOS 26, *), SystemLanguageModel.default.availability == .available {
            let list = moments.enumerated().map { "\($0.offset) [\(formatTime($0.element.start))]: \($0.element.text.prefix(320))" }.joined(separator: "\n")
            let prompt = "Requested moment: \(question)\nPlot hint: \(plot)\nMoments:\n\(list)"
            let session = LanguageModelSession(model: .default, instructions: "Choose the moment whose dialogue and sounds best fit the request. Answer 0 when unsure.")
            if let out = try? await session.respond(to: prompt, generating: BunoScenePickOut.self, options: GenerationOptions(sampling: .greedy)),
               moments.indices.contains(out.content.index) {
                return out.content.index
            }
        }
        #endif
        return nil
    }

    // MARK: Text helpers

    private static func normLine(_ s: String) -> String {
        s.lowercased().replacingOccurrences(of: #"[^a-z0-9 ]"#, with: "", options: .regularExpression).bunoTrim
    }

    private static func formatTime(_ seconds: Double) -> String {
        let total = max(0, Int(seconds))
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }
}

#if canImport(FoundationModels)
@available(iOS 26, *)
@Generable
private struct BunoScenePlanOut {
    @Guide(description: "0-based index of the plot sentence describing the requested moment, or -1 if none.")
    var sentenceIndex: Int
    @Guide(description: "Estimated percent (0-100) through the movie where this moment happens.")
    var percent: Int
    @Guide(description: "Up to 8 distinctive single words likely spoken or captioned in this moment.")
    var keywords: [String]
    @Guide(description: "Up to 3 short spoken lines likely heard in this scene.")
    var likelyLines: [String]
}

@available(iOS 26, *)
@Generable
private struct BunoScenePickOut {
    @Guide(description: "0-based index of the moment that best matches the requested scene.")
    var index: Int
}
#endif

// MARK: - Picture

/// The server's trickplay thumbnails, looked through with Apple's on-device
/// image classifier.
private struct FilmStrip: Sendable {
    private let sheets: [URLRequest]
    private let width: Int
    private let height: Int
    private let columns: Int
    private let rows: Int
    private let count: Int
    private let interval: Double

    /// Nil when the server has made no trickplay images for this file.
    init?(info: JSONObject, itemID: String, jellyfin: BunoJellyfin) {
        guard let sourceID = (info[arr: "MediaSources"].first as? JSONObject)?.str("Id"),
              let sizes = info[obj: "Trickplay"]?[obj: sourceID] else { return nil }
        // the classifier works at about 300 points, so the smallest size at or above that.
        let usable = sizes.values.compactMap { $0 as? JSONObject }
            .sorted { ($0.int("Width") ?? 0) < ($1.int("Width") ?? 0) }
        guard let size = usable.first(where: { ($0.int("Width") ?? 0) >= 300 }) ?? usable.last,
              let width = size.int("Width"), let height = size.int("Height"),
              let columns = size.int("TileWidth"), let rows = size.int("TileHeight"),
              let count = size.int("ThumbnailCount"), let interval = size.num("Interval"),
              width > 0, height > 0, columns > 0, rows > 0, count > 0, interval > 0 else { return nil }
        self.width = width
        self.height = height
        self.columns = columns
        self.rows = rows
        self.count = count
        self.interval = interval / 1000
        let total = (count - 1) / (columns * rows) + 1
        sheets = (0..<total).compactMap {
            jellyfin.request("/Videos/\(itemID)/Trickplay/\(width)/\($0).jpg", ["mediaSourceId": sourceID], timeout: 20)
        }
        guard sheets.count == total else { return nil }
    }

    /// How strongly each sampled frame shows the ideas asked for. Empty when
    /// the classifier has no label for any of them.
    @concurrent
    func look(for ideas: [[String]]) async -> [(time: Double, strength: Double)] {
        guard let labels = try? VNClassifyImageRequest().supportedIdentifiers() else { return [] }
        // label to the ideas it stands for.
        var wanted: [String: Int] = [:]
        for label in labels {
            let words = Set(label.split(separator: "_").map { BunoSceneMath.stem(String($0)) })
            if let idea = ideas.firstIndex(where: { !words.isDisjoint(with: $0) }) { wanted[label] = idea }
        }
        guard !wanted.isEmpty else { return [] }
        let found = Set(wanted.values).count
        let perSheet = columns * rows
        // about 400 frames, spread evenly over the whole film.
        let stride = max(1, count / 400)
        let map = wanted
        return await withTaskGroup(of: [(time: Double, strength: Double)].self) { group in
            var next = 0
            func add() {
                guard next < sheets.count else { return }
                let sheet = next
                next += 1
                group.addTask {
                    guard let (data, response) = try? await URLSession.shared.data(for: sheets[sheet]),
                          (response as? HTTPURLResponse)?.statusCode == 200 else { return [] }
                    // on its own threads: Vision holds the one it runs on.
                    return await HeavyWork.scan {
                        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return [] }
                        var out: [(time: Double, strength: Double)] = []
                        for cell in 0..<perSheet {
                            let index = sheet * perSheet + cell
                            guard index < count, index % stride == 0,
                                  let frame = image.cropping(to: CGRect(x: cell % columns * width, y: cell / columns * height,
                                                                        width: width, height: height)) else { continue }
                            let request = VNClassifyImageRequest()
                            guard (try? VNImageRequestHandler(cgImage: frame).perform([request])) != nil else { continue }
                            var best = [Int: Double]()
                            for result in request.results ?? [] {
                                guard let idea = map[result.identifier] else { continue }
                                best[idea] = max(best[idea] ?? 0, Double(result.confidence))
                            }
                            out.append((time: Double(index) * interval, strength: best.values.reduce(0, +) / Double(found)))
                        }
                        return out
                    }
                }
            }
            for _ in 0..<3 { add() }
            var all: [(time: Double, strength: Double)] = []
            for await part in group {
                all += part
                add()
            }
            return all.sorted { $0.time < $1.time }
        }
    }
}
