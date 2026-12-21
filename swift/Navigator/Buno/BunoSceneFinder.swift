import Foundation
import NavigatorKit
#if canImport(FoundationModels)
import FoundationModels
#endif

/// On-device scene finder for Ask Buno.
///
/// Pipeline (100% on-device Apple Foundation Models):
/// 1. Get English dialogue cues from the Jellyfin file's text subtitles,
///    falling back to SubDL (not added to the library).
/// 2. Merge hearing-impaired sound captions ("[thunder]") from SubDL when
///    available, aligned via shared dialogue lines (handles 25 / 23.976 fps).
/// 3. Fetch Wikipedia plot summary -> `planScene` picks the target plot
///    sentence + keywords + likely lines -> monotonic DP `alignPlot` maps
///    plot sentences onto 60-second dialogue bins -> search that span and
///    let `pickScene` choose the exact cue timestamp.
/// 4. Without a plot, scan 10-minute dialogue chunks via `rateChunk`.
@MainActor
enum BunoSceneFinder {
    struct Cue: Sendable {
        var start: Double
        var end: Double
        var text: String
    }

    struct Match: Sendable {
        let startSeconds: Double
        let line: String
        let note: String?
    }

    private static let stopWords: Set<String> = [
        "the", "a", "an", "and", "or", "to", "of", "in", "on", "at", "is", "it",
        "where", "when", "scene", "part", "says", "say", "said", "that", "this",
        "with", "from", "play", "for", "he", "she", "they", "his", "her", "their",
        "movie", "film", "show", "episode", "moment", "go", "take", "me", "jump",
        "skip", "bit", "one", "gets", "get", "main", "character", "guy", "was",
        "are", "be", "by", "who", "what", "into", "up", "out", "him", "them",
    ]

    static func findScene(
        item: MediaItem,
        catalog: CatalogTitle?,
        scene: String,
        jellyfin: BunoJellyfin,
        onStatus: ((String) -> Void)? = nil
    ) async -> Match? {
        onStatus?("Reading subtitles…")
        let (rawCues, sourceNote) = await loadCues(item: item, catalog: catalog, jellyfin: jellyfin)
        var cues = rawCues

        onStatus?("Reading plot…")
        let plot = await fetchWikipediaPlot(title: item.kind == .episode ? (item.seriesName ?? item.name) : item.name, year: item.year)
        let plan = await planScene(question: scene, title: item.name, plot: plot)

        if cues.isEmpty {
            // No subtitles anywhere: approximate from plot sentence position if we have runtime/chapters.
            guard let runtime = await itemRuntimeSeconds(item: item, jellyfin: jellyfin), runtime > 60 else { return nil }
            let frac: Double?
            if plan.sentence >= 0, !plot.isEmpty {
                frac = (Double(plan.sentence) + 0.5) / Double(plot.count)
            } else if let pct = plan.percent {
                frac = max(0, min(100, Double(pct))) / 100.0
            } else {
                frac = nil
            }
            guard let frac else { return nil }
            let line = (plan.sentence >= 0 && plan.sentence < plot.count) ? plot[plan.sentence] : scene
            return Match(startSeconds: max(0, runtime * frac - 15), line: line, note: "Estimated from plot position (no subtitles found).")
        }

        // Merge hearing-impaired sound captions from SubDL when describing a moment.
        onStatus?("Checking sound cues…")
        if !BunoSubDL.apiKey.isEmpty {
            cues = await mergeSoundCaptions(item: item, catalog: catalog, base: cues)
        }

        let totalSec = max(cues.last?.end ?? 0, (await itemRuntimeSeconds(item: item, jellyfin: jellyfin)) ?? 0)
        guard totalSec > 30 else { return nil }

        let plotLine = (plan.sentence >= 0 && plan.sentence < plot.count) ? plot[plan.sentence] : ""
        var keywords = Set<String>()
        for k in plan.keywords { keywords.formUnion(stems(k)) }
        keywords.formUnion(stems(scene))
        if !plotLine.isEmpty { keywords.formUnion(stems(plotLine)) }
        keywords = keywords.filter { $0.count >= 3 && !stopWords.contains($0) }

        // Align plot sentences monotonically with 60s dialogue bins.
        var span: (Double, Double)?
        if plot.count >= 3, plan.sentence >= 0, plan.sentence < plot.count {
            onStatus?("Aligning plot with film…")
            let timeline = alignPlot(plot: plot, cues: cues, totalSeconds: totalSec)
            let t0 = timeline[plan.sentence]
            let t1 = (plan.sentence + 1 < timeline.count) ? timeline[plan.sentence + 1] : t0 + 300
            let end = min(max(t0 + 240, t1 + 120), t0 + 720)
            span = (max(0, t0 - 150), min(totalSec, end))
        } else if let pct = plan.percent {
            let center = max(0, min(100, Double(pct))) / 100.0 * totalSec
            span = (max(0, center - 600), min(totalSec, center + 600))
        }

        // Fallback: score 10-minute dialogue chunks if no plot anchor exists.
        if span == nil {
            onStatus?("Scanning dialogue…")
            span = await scanChunks(cues: cues, question: scene, plotLine: plotLine, totalSec: totalSec)
        }

        let window = span ?? (0, totalSec)
        let candidates = rankWindows(cues: cues, span: window, keywords: keywords, lines: plan.lines)
        guard !candidates.isEmpty else { return nil }

        onStatus?("Picking exact moment…")
        let pickedIndex = await pickScene(question: scene, plot: plotLine, moments: candidates)
        let best = candidates[min(max(0, pickedIndex), candidates.count - 1)]
        return Match(startSeconds: max(0, best.start - 10), line: best.text, note: sourceNote)
    }

    // MARK: Subtitle loading

    private static func loadCues(item: MediaItem, catalog: CatalogTitle?, jellyfin: BunoJellyfin) async -> ([Cue], String?) {
        // 1. Jellyfin file's own text subtitle stream.
        if let raw = await jellyfin.get("/Users/\(jellyfin.session.userID)/Items/\(item.id)"),
           let obj = BunoJSON.object(raw),
           let sources = obj["MediaSources"] as? [Any],
           let source = sources.first as? JSONObject,
           let sourceID = source.str("Id"),
           let streams = source["MediaStreams"] as? [Any] {
            let textCodecs: Set<String> = ["srt", "subrip", "ass", "ssa", "webvtt", "vtt", "mov_text"]
            let candidates: [(index: Int, lang: String, isDefault: Bool)] = streams.compactMap { s in
                guard let m = s as? JSONObject, m.str("Type") == "Subtitle",
                      let codec = m.str("Codec")?.lowercased(), textCodecs.contains(codec),
                      let idx = m.int("Index") else { return nil }
                return (idx, (m.str("Language") ?? "").lowercased(), BunoJSON.bool(m["IsDefault"]) ?? false)
            }
            let preferred = candidates.sorted { a, b in
                let aEn = a.lang.hasPrefix("en")
                let bEn = b.lang.hasPrefix("en")
                if aEn != bEn { return aEn }
                if a.isDefault != b.isDefault { return a.isDefault }
                return a.index < b.index
            }.first
            if let preferred,
               let subData = await jellyfin.get("/Videos/\(item.id)/\(sourceID)/Subtitles/\(preferred.index)/Stream.srt") {
                let parsed = parseSRT(String(decoding: subData, as: UTF8.self))
                if parsed.count >= 15 { return (parsed, nil) }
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

        return ([], nil)
    }

    private static func itemRuntimeSeconds(item: MediaItem, jellyfin: BunoJellyfin) async -> Double? {
        guard let raw = await jellyfin.get("/Users/\(jellyfin.session.userID)/Items/\(item.id)"),
              let obj = BunoJSON.object(raw),
              let ticks = BunoJSON.double(obj["RunTimeTicks"]), ticks > 0 else { return nil }
        return ticks / 10_000_000.0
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

    private static func fetchWikipediaPlot(title: String, year: Int?) async -> [String] {
        let query = year.map { "\(title) \($0) film" } ?? title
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
        return Array(sentences.prefix(40))
    }

    /// Monotonic DP aligning plot sentences `0..<M` onto 60-second dialogue bins `0..<N`.
    static func alignPlot(plot: [String], cues: [Cue], totalSeconds: Double) -> [Double] {
        let binSec = 60.0
        let nBins = max(1, Int(ceil(totalSeconds / binSec)))
        var bins = Array(repeating: Set<String>(), count: nBins)
        for c in cues {
            let idx = min(nBins - 1, max(0, Int(c.start / binSec)))
            bins[idx].formUnion(stems(c.text))
        }
        let plotSets = plot.map { stems($0).filter { $0.count >= 3 && !stopWords.contains($0) } }
        let m = plotSets.count
        var score = Array(repeating: Array(repeating: 0.0, count: nBins), count: m)
        for i in 0..<m {
            let ps = plotSets[i]
            if ps.isEmpty { continue }
            for j in 0..<nBins {
                let overlap = ps.intersection(bins[j]).count
                let expected = Double(i) / Double(max(1, m - 1))
                let actual = Double(j) / Double(max(1, nBins - 1))
                let prior = -0.35 * abs(expected - actual)
                score[i][j] = Double(overlap) + prior
            }
        }
        var dp = Array(repeating: Array(repeating: -1e9, count: nBins), count: m)
        var back = Array(repeating: Array(repeating: 0, count: nBins), count: m)
        for j in 0..<nBins { dp[0][j] = score[0][j] }
        if m > 1 {
            for i in 1..<m {
                var bestVal = -1e9
                var bestIdx = 0
                for j in 0..<nBins {
                    if dp[i - 1][j] > bestVal {
                        bestVal = dp[i - 1][j]
                        bestIdx = j
                    }
                    dp[i][j] = bestVal + score[i][j]
                    back[i][j] = bestIdx
                }
            }
        }
        var result = Array(repeating: 0.0, count: m)
        var cur = 0
        for j in 1..<nBins where dp[m - 1][j] > dp[m - 1][cur] { cur = j }
        for i in stride(from: m - 1, through: 0, by: -1) {
            result[i] = Double(cur) * binSec
            cur = back[i][cur]
        }
        return result
    }

    private static func rankWindows(cues: [Cue], span: (Double, Double), keywords: Set<String>, lines: [String]) -> [Cue] {
        let slice = cues.filter { $0.start >= span.0 && $0.start <= span.1 }
        guard !slice.isEmpty else { return [] }
        let step = 30.0
        var buckets: [Int: [Cue]] = [:]
        for c in slice {
            let b = Int((c.start - span.0) / step)
            buckets[b, default: []].append(c)
        }
        let lineTokens = lines.map { stems($0).filter { $0.count >= 3 && !stopWords.contains($0) } }.filter { !$0.isEmpty }
        var scored: [(Double, Cue)] = []
        for (_, group) in buckets {
            let combined = group.map(\.text).joined(separator: " ")
            let toks = stems(combined)
            var s = Double(toks.intersection(keywords).count)
            for lt in lineTokens {
                let hit = Double(toks.intersection(lt).count) / Double(lt.count)
                if hit >= 0.5 { s += 2.5 * hit }
            }
            if combined.contains("[") || combined.contains("(") { s += 0.35 }
            scored.append((s, Cue(start: group[0].start, end: group.last!.end, text: String(combined.prefix(240)))))
        }
        return scored.sorted { $0.0 > $1.0 }.prefix(8).map(\.1)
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
            let numberedPlot = plot.prefix(35).enumerated().map { "\($0.offset): \($0.element)" }.joined(separator: "\n")
            let prompt = """
            Movie/show: \(title)
            Requested moment: \(question)
            Numbered plot:
            \(numberedPlot.isEmpty ? "(no plot available)" : numberedPlot)
            """
            let session = LanguageModelSession(
                model: .default,
                instructions: "Pick the exact numbered plot sentence matching the requested moment and list keywords/sound cues."
            )
            if let out = try? await session.respond(to: prompt, generating: BunoScenePlanOut.self, options: GenerationOptions(samplingMode: .greedy)) {
                return ScenePlan(
                    sentence: out.content.sentenceIndex,
                    percent: out.content.percent,
                    keywords: out.content.keywords,
                    lines: out.content.likelyLines
                )
            }
        }
        #endif
        // Deterministic fallback if model unavailable.
        let qStems = stems(question).filter { $0.count >= 3 && !stopWords.contains($0) }
        var bestIdx = -1
        var bestScore = 0
        for (i, line) in plot.enumerated() {
            let hit = stems(line).intersection(qStems).count
            if hit > bestScore { bestScore = hit; bestIdx = i }
        }
        return ScenePlan(sentence: bestIdx, percent: nil, keywords: Array(qStems), lines: [])
    }

    private static func pickScene(question: String, plot: String, moments: [Cue]) async -> Int {
        guard moments.count > 1 else { return 0 }
        #if canImport(FoundationModels)
        if #available(iOS 26, *), SystemLanguageModel.default.availability == .available {
            let list = moments.enumerated().map { "\($0.offset) [\(formatTime($0.element.start))]: \($0.element.text)" }.joined(separator: "\n")
            let prompt = "Requested moment: \(question)\nPlot hint: \(plot)\nMoments:\n\(list)"
            let session = LanguageModelSession(model: .default, instructions: "Choose the single best matching moment index.")
            if let out = try? await session.respond(to: prompt, generating: BunoScenePickOut.self, options: GenerationOptions(samplingMode: .greedy)) {
                return out.content.index
            }
        }
        #endif
        return 0
    }

    private static func scanChunks(cues: [Cue], question: String, plotLine: String, totalSec: Double) async -> (Double, Double)? {
        #if canImport(FoundationModels)
        if #available(iOS 26, *), SystemLanguageModel.default.availability == .available {
            let chunkSec = 600.0
            let count = max(1, Int(ceil(totalSec / chunkSec)))
            var bestScore = -1
            var bestChunk = 0
            let session = LanguageModelSession(model: .default, instructions: "Rate 0-10 whether the requested moment occurs in this excerpt.")
            for i in 0..<min(count, 20) {
                let s = Double(i) * chunkSec
                let e = s + chunkSec
                let excerpt = cues.filter { $0.start >= s && $0.start < e }.map(\.text).joined(separator: " ")
                if excerpt.isEmpty { continue }
                let clipped = String(excerpt.prefix(2400))
                let prompt = "Scene: \(question)\nHint: \(plotLine)\nExcerpt:\n\(clipped)"
                if let out = try? await session.respond(to: prompt, generating: BunoSceneChunkScore.self, options: GenerationOptions(samplingMode: .greedy)) {
                    if out.content.score > bestScore {
                        bestScore = out.content.score
                        bestChunk = i
                    }
                }
            }
            if bestScore > 0 {
                let start = Double(bestChunk) * chunkSec
                return (max(0, start - 60), min(totalSec, start + chunkSec + 60))
            }
        }
        #endif
        return nil
    }

    // MARK: Text helpers

    private static func normLine(_ s: String) -> String {
        s.lowercased().replacingOccurrences(of: #"[^a-z0-9 ]"#, with: "", options: .regularExpression).bunoTrim
    }

    private static func stems(_ s: String) -> Set<String> {
        let cleaned = s.lowercased().replacingOccurrences(of: #"[^a-z0-9\s]"#, with: " ", options: .regularExpression)
        var out = Set<String>()
        for raw in cleaned.split(separator: " ") {
            var w = String(raw)
            if w.count < 3 { continue }
            if w.hasSuffix("ing"), w.count > 5 { w.removeLast(3) }
            else if w.hasSuffix("ed"), w.count > 4 { w.removeLast(2) }
            else if w.hasSuffix("es"), w.count > 4 { w.removeLast(2) }
            else if w.hasSuffix("s"), w.count > 3 { w.removeLast(1) }
            out.insert(w)
        }
        return out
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

@available(iOS 26, *)
@Generable
private struct BunoSceneChunkScore {
    @Guide(description: "0 to 10 likelihood that the requested scene occurs in this dialogue excerpt.")
    var score: Int
}
#endif
