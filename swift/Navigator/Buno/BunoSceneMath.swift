import Foundation

/// The part of the scene finder that decides where a scene is. Plain
/// Foundation and no app types, so it can be tested on its own.
///
/// Every moment of the film is scored on all the evidence there is: a quoted
/// line, the words people say, sound captions, what the picture shows, where
/// the plot summary puts it. No single source can send the search to the
/// wrong place by itself, and one that knows nothing about the request (a plot
/// summary that never mentions the storm) adds nothing.
enum BunoSceneMath {
    struct Cue: Sendable, Equatable {
        var start: Double
        var end: Double
        var text: String
    }

    struct Window: Sendable {
        var start: Double
        var end: Double
        var text: String
        var tokens: Set<String>
    }

    /// One idea in the request ("storm"), with the words that also mean it.
    struct Concept: Sendable {
        var word: String
        /// Stem to how closely it means the word, up to 1.
        var terms: [String: Double]
        var weight: Double
    }

    struct Query: Sendable {
        var text: String
        var concepts: [Concept]
        /// Lines the scene probably contains, the request's own quote first.
        var lines: [String]
        /// "opening" or "ending", when the person said so. 0 to 1.
        var placement: Double?
    }

    /// Where a source thinks the scene is, and how far to trust it.
    struct Prior: Sendable {
        var center: Double
        var spread: Double
        var weight: Double
    }

    struct Hit: Sendable, Equatable {
        var start: Double
        var score: Double
        /// How much of the request the film itself confirms, 0 to 1.
        var evidence: Double
        var text: String
    }

    static let stopWords: Set<String> = [
        "the", "a", "an", "and", "or", "to", "of", "in", "on", "at", "is", "it", "its", "where", "when", "which",
        "scene", "part", "that", "this", "with", "from", "play", "for", "he", "she", "they", "his", "her", "their",
        "movie", "film", "show", "episode", "moment", "go", "take", "me", "jump", "skip", "bit", "one", "gets", "get",
        "main", "character", "characters", "guy", "was", "are", "be", "by", "who", "what", "into", "up", "out", "him",
        "them", "some", "then", "there", "have", "has", "had", "does", "did", "how", "about", "after", "before",
        "while", "says", "say", "said", "just", "all", "you", "your", "can", "find", "watch", "put", "start", "please",
        "opening", "beginning", "ending", "end", "final", "finale", "last", "first",
    ]

    /// Words that mean the same thing on screen. Used with the phone's own
    /// word list, which misses some of these.
    private static let families: [[String]] = [
        ["storm", "hurricane", "thunder", "lightning", "tornado", "typhoon", "gale", "rain", "wind", "flood"],
        ["prison", "jail", "cell", "ward", "asylum", "inmate", "prisoner", "warden", "guard", "penitentiary"],
        ["die", "death", "dead", "kill", "murder", "dying", "died", "killed", "shot", "funeral"],
        ["fight", "punch", "battle", "attack", "brawl", "hit"],
        ["kiss", "love", "romance", "romantic"],
        ["explosion", "explode", "bomb", "blast", "blow", "detonate"],
        ["crash", "collision", "wreck", "smash"],
        ["escape", "flee", "breakout", "run", "loose"],
        ["wedding", "marry", "bride", "groom", "vow", "married"],
        ["gun", "shoot", "shot", "pistol", "rifle", "gunfire", "fire"],
        ["chase", "pursue", "pursuit", "follow"],
        ["fire", "burn", "flame", "smoke"],
        ["car", "drive", "truck", "vehicle"],
        ["boat", "ship", "ferry", "sail"],
        ["plane", "airplane", "flight", "pilot", "aircraft"],
        ["cry", "sob", "tear", "weep"],
        ["dance", "dancing", "music", "song", "sing"],
        ["doctor", "hospital", "nurse", "patient", "surgery"],
        ["police", "cop", "officer", "detective", "arrest"],
        ["court", "judge", "trial", "lawyer", "jury"],
        ["dream", "nightmare", "sleep", "wake"],
        ["ghost", "monster", "creature", "demon"],
        ["money", "cash", "rob", "robbery", "heist", "steal"],
        ["power", "electricity", "light", "generator", "blackout"],
        ["lighthouse", "beacon"],
    ]

    // MARK: Words

    static func stem(_ raw: String) -> String {
        var w = raw
        if w.hasSuffix("ying"), w.count > 5 { return w }
        if w.hasSuffix("ing"), w.count > 5 { w.removeLast(3) }
        else if w.hasSuffix("ed"), w.count > 4 { w.removeLast(2) }
        else if w.hasSuffix("es"), w.count > 4 { w.removeLast(2) }
        else if w.hasSuffix("s"), !w.hasSuffix("ss"), w.count > 3 { w.removeLast() }
        if w.hasSuffix("e"), w.count > 3 { w.removeLast() }
        // "slipped" and "slip" meet at "slip".
        if w.count > 4, let last = w.last, w.dropLast().last == last, !"lsz".contains(last) { w.removeLast() }
        return w
    }

    static func words(_ text: String) -> [String] {
        var out: [String] = []
        var current = ""
        for ch in text.lowercased() {
            if ch.isLetter || ch.isNumber { current.append(ch) }
            else if ch == "'" || ch == "\u{2019}" { continue }
            else if !current.isEmpty { out.append(current); current = "" }
        }
        if !current.isEmpty { out.append(current) }
        return out
    }

    static func stems(_ text: String) -> Set<String> {
        Set(words(text).filter { $0.count >= 3 && !stopWords.contains($0) }.map(stem))
    }

    /// `related` gives the phone's near words for a word, each up to 1.
    static func query(_ text: String, keywords: [String], lines: [String],
                      related: (String) -> [(String, Double)] = { _ in [] }) -> Query {
        var concepts: [Concept] = []
        var seen = Set<String>()
        func add(_ word: String, weight: Double) {
            let key = stem(word)
            guard word.count >= 3, !stopWords.contains(word), seen.insert(key).inserted else { return }
            var terms = [key: 1.0]
            for family in families where family.contains(where: { stem($0) == key }) {
                for other in family { terms[stem(other)] = max(terms[stem(other)] ?? 0, 0.7) }
            }
            for (other, closeness) in related(word) where other.count >= 3 && !stopWords.contains(other) {
                terms[stem(other)] = max(terms[stem(other)] ?? 0, min(0.6, closeness))
            }
            concepts.append(Concept(word: word, terms: terms, weight: weight))
        }
        for word in words(text) { add(word, weight: 1) }
        // the model's guesses fill in, but can never outvote what was asked.
        for word in keywords.flatMap(words).prefix(8) { add(word, weight: 0.3) }
        return Query(text: text, concepts: concepts, lines: ([quoted(text)].compactMap { $0 } + lines), placement: placement(text))
    }

    /// The words inside quotation marks, or after "says".
    static func quoted(_ text: String) -> String? {
        let marks = CharacterSet(charactersIn: "\"\u{201C}\u{201D}")
        let parts = text.components(separatedBy: marks)
        if parts.count >= 3, words(parts[1]).count >= 2 { return parts[1] }
        let lower = text.lowercased()
        for cue in [" says ", " say ", " yells ", " shouts ", " screams ", " whispers "] {
            if let range = lower.range(of: cue) {
                let rest = String(lower[range.upperBound...])
                if words(rest).count >= 2 { return rest }
            }
        }
        return nil
    }

    static func placement(_ text: String) -> Double? {
        let all = Set(words(text))
        if !all.isDisjoint(with: ["opening", "beginning", "intro"]) { return 0.03 }
        if !all.isDisjoint(with: ["ending", "finale", "climax", "epilogue"]) { return 0.93 }
        let joined = words(text).joined(separator: " ")
        for phrase in ["final scene", "last scene", "at the end", "the very end", "final fight", "final battle"] where joined.contains(phrase) {
            return 0.92
        }
        for phrase in ["first scene", "at the start"] where joined.contains(phrase) { return 0.03 }
        return nil
    }

    // MARK: Windows

    static func windows(_ cues: [Cue], total: Double, length: Double = 45, step: Double = 15) -> [Window] {
        guard total > 0 else { return [] }
        let sorted = cues.sorted { $0.start < $1.start }
        var out: [Window] = []
        var first = 0
        var start = 0.0
        while start < total {
            let end = min(total, start + length)
            while first < sorted.count, sorted[first].start < start { first += 1 }
            var texts: [String] = []
            var index = first
            while index < sorted.count, sorted[index].start < end { texts.append(sorted[index].text); index += 1 }
            let text = texts.joined(separator: " ")
            out.append(Window(start: start, end: end, text: text, tokens: stems(text)))
            start += step
        }
        return out
    }

    /// How telling each stem is: rare ones near 1, ones said all film near 0.
    static func rarity(_ sets: [Set<String>]) -> [String: Double] {
        var counts: [String: Int] = [:]
        for set in sets { for word in set { counts[word, default: 0] += 1 } }
        let n = Double(max(2, sets.count))
        return counts.mapValues { min(1, max(0.05, log(n / Double($0)) / log(n) * 1.25)) }
    }

    /// How much of the request these words cover, 0 to 1.
    static func coverage(_ tokens: Set<String>, _ query: Query, rarity: [String: Double]) -> Double {
        var got = 0.0
        var possible = 0.0
        for concept in query.concepts {
            possible += concept.weight
            var best = 0.0
            for (term, closeness) in concept.terms where tokens.contains(term) {
                best = max(best, closeness * (rarity[term] ?? 1))
            }
            got += best * concept.weight
        }
        return possible > 0 ? min(1, got / possible) : 0
    }

    /// How well a spoken line matches, in order and word for word, 0 to 1.
    static func lineMatch(_ line: [String], in spoken: [String]) -> Double {
        guard line.count >= 2, !spoken.isEmpty else { return 0 }
        // longest common subsequence, over how much was asked for and how spread out it is.
        var previous = [Int](repeating: 0, count: spoken.count + 1)
        for a in line {
            var current = [Int](repeating: 0, count: spoken.count + 1)
            for (j, b) in spoken.enumerated() {
                current[j + 1] = a == b ? previous[j] + 1 : max(previous[j + 1], current[j])
            }
            previous = current
        }
        let common = Double(previous[spoken.count])
        let recall = common / Double(line.count)
        let density = common / Double(min(spoken.count, line.count * 3))
        return recall * min(1, 0.55 + density)
    }

    // MARK: Plot

    /// The plot sentence that tells of the scene, or nil when the summary
    /// does not mention it. `suggested` is the model's pick and `similarity`
    /// how alike each sentence reads (0 to 1); they break ties, and are
    /// trusted only next to a real match.
    static func plotSentence(_ plot: [String], query: Query, suggested: Int?, similarity: [Double]) -> (index: Int, trust: Double)? {
        guard !plot.isEmpty else { return nil }
        let sets = plot.map(stems)
        let rare = rarity(sets)
        var asked = query
        asked.concepts = query.concepts.filter { $0.weight >= 1 }
        var best: (index: Int, trust: Double)?
        for index in plot.indices {
            let covered = coverage(sets[index], asked, rarity: rare)
            let alike = similarity.indices.contains(index) ? similarity[index] : 0
            let agreed = suggested == index ? 0.18 : 0
            let trust = covered + 0.35 * alike + agreed
            // one shared word is not a match unless it is all that was asked.
            guard covered >= 0.3 || (alike >= 0.75 && suggested == index) else { continue }
            if trust > (best?.trust ?? 0) { best = (index, trust) }
        }
        return best.map { ($0.index, min(1, $0.trust)) }
    }

    /// When in the film each plot sentence happens. Sentences keep their
    /// order, shared words pull them to the dialogue, and a steady pull
    /// towards an even spread stops one stray word dragging the rest away.
    static func alignPlot(_ plot: [String], cues: [Cue], total: Double) -> [Double] {
        let m = plot.count
        guard m > 0, total > 0 else { return [] }
        let binLength = 60.0
        let n = max(1, Int((total / binLength).rounded(.up)))
        var bins = [Set<String>](repeating: [], count: n)
        for cue in cues { bins[min(n - 1, max(0, Int(cue.start / binLength)))].formUnion(stems(cue.text)) }
        let rare = rarity(bins)
        let sets = plot.map(stems)
        func score(_ i: Int, _ j: Int) -> Double {
            let shared = sets[i].intersection(bins[j]).reduce(0.0) { $0 + (rare[$1] ?? 0) }
            // credits take the last few minutes.
            let expected = (Double(i) + 0.5) / Double(m) * 0.95
            let off = ((Double(j) + 0.5) / Double(n) - expected) / 0.12
            return shared / Double(max(3, sets[i].count)).squareRoot() - 0.45 * off * off
        }
        var best = (0..<n).map { score(0, $0) }
        var back = [[Int]](repeating: [Int](repeating: 0, count: n), count: m)
        for i in 1..<max(1, m) where i < m {
            var next = [Double](repeating: 0, count: n)
            var top = -Double.infinity
            var topIndex = 0
            for j in 0..<n {
                if best[j] >= top { top = best[j]; topIndex = j }
                next[j] = top + score(i, j)
                back[i][j] = topIndex
            }
            best = next
        }
        var at = best.indices.max { best[$0] < best[$1] } ?? 0
        var out = [Double](repeating: 0, count: m)
        for i in stride(from: m - 1, through: 0, by: -1) {
            out[i] = (Double(at) + 0.5) * binLength
            at = back[i][at]
        }
        return out
    }

    // MARK: Script

    static func clock(_ seconds: Double) -> String {
        let t = max(0, Int(seconds))
        func two(_ n: Int) -> String { n < 10 ? "0\(n)" : "\(n)" }
        return "\(t / 3600):\(two(t % 3600 / 60)):\(two(t % 60))"
    }

    /// Reads "1:02:03", "62:03" or "3723".
    static func seconds(_ clock: String) -> Double? {
        let raw = clock.split(separator: ":", omittingEmptySubsequences: false)
        let parts = raw.compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
        guard !parts.isEmpty, parts.count == raw.count, parts.count <= 3 else { return nil }
        return parts.reduce(0) { $0 * 60 + $1 }
    }

    /// The subtitles as timed text for a language model: lines close together
    /// share one time, and long silences are marked, since that is where
    /// things happen without words.
    static func script(_ cues: [Cue], total: Double) -> String {
        var out: [String] = []
        var line = ""
        var lineStart = 0.0
        var spokenUntil = 0.0
        func close() {
            if !line.isEmpty { out.append("\(clock(lineStart)) \(line)") }
            line = ""
        }
        func gap(to time: Double) {
            let quiet = Int(time - spokenUntil)
            if quiet >= 20 { out.append("\(clock(spokenUntil)) (no dialogue for \(quiet) seconds)") }
        }
        for cue in cues.sorted(by: { $0.start < $1.start }) {
            if cue.start - spokenUntil >= 20 {
                close()
                gap(to: cue.start)
            } else if cue.start - lineStart > 12 || line.count > 220 {
                close()
            }
            if line.isEmpty { lineStart = cue.start } else { line += " " }
            line += cue.text
            spokenUntil = max(spokenUntil, min(cue.end, cue.start + 15))
        }
        close()
        if !out.isEmpty { gap(to: total) }
        return out.joined(separator: "\n")
    }

    /// Checks a time a model gave against the line it quoted. A model copies
    /// words better than numbers, so when the line is really spoken well away
    /// from the time, the line wins.
    static func settle(_ time: Double, quote: String, cues: [Cue]) -> Double {
        let wanted = words(quote)
        guard wanted.count >= 4 else { return time }
        let sorted = cues.sorted { $0.start < $1.start }
        var best: (time: Double, match: Double)?
        for i in sorted.indices {
            var spoken = words(sorted[i].text)
            var match = lineMatch(wanted, in: spoken)
            for next in (i + 1)..<(i + 5) where next < sorted.count && sorted[next].start - sorted[i].start < 20 {
                spoken += words(sorted[next].text)
                match = max(match, lineMatch(wanted, in: spoken))
            }
            guard match >= 0.8 else { continue }
            // among equal matches, the one nearest the time given.
            if let found = best, match < found.match + 0.05,
               match < found.match - 0.05 || abs(sorted[i].start - time) >= abs(found.time - time) { continue }
            best = (sorted[i].start, match)
        }
        guard let best, abs(best.time - time) > 90 else { return time }
        return max(0, best.time - 4)
    }

    // MARK: Search

    /// The best moments, best first, at least a minute apart.
    /// `similarity` (per window) and `picture` (time, strength) run 0 to 1.
    static func search(cues: [Cue], total: Double, query: Query, priors: [Prior] = [],
                       similarity: [Double] = [], picture: [(time: Double, strength: Double)] = [],
                       limit: Int = 6) -> [Hit] {
        let sorted = cues.sorted { $0.start < $1.start }
        let all = windows(sorted, total: total)
        guard !all.isEmpty else { return [] }
        let rare = rarity(all.map(\.tokens))
        let spoken = sorted.map { words($0.text) }
        let quote = quoted(query.text) != nil
        // the best line match for each cue, read together with the next two.
        var lineScores = [Double](repeating: 0, count: sorted.count)
        for (lineIndex, line) in query.lines.enumerated() {
            let target = words(line)
            guard target.count >= 2 else { continue }
            // a line the model made up counts for less than one the person quoted.
            let trust = quote && lineIndex == 0 ? 1.0 : 0.35
            for i in sorted.indices {
                var run = spoken[i]
                var matched = lineMatch(target, in: run)
                for next in (i + 1)..<(i + 3) where next < sorted.count && sorted[next].start - sorted[i].start < 12 {
                    run += spoken[next]
                    matched = max(matched, lineMatch(target, in: run))
                }
                if matched >= 0.6 { lineScores[i] = max(lineScores[i], matched * trust) }
            }
        }
        let pictureTop = max(0.001, picture.map(\.strength).max() ?? 0)

        var hits: [Hit] = []
        var cueStart = 0
        for (index, window) in all.enumerated() {
            while cueStart < sorted.count, sorted[cueStart].start < window.start { cueStart += 1 }
            var lineBest = 0.0
            var lineTime: Double?
            var wordTime: Double?
            var i = cueStart
            while i < sorted.count, sorted[i].start < window.end {
                if lineScores[i] > lineBest { lineBest = lineScores[i]; lineTime = sorted[i].start }
                if wordTime == nil, coverage(stems(sorted[i].text), query, rarity: rare) > 0 { wordTime = sorted[i].start }
                i += 1
            }
            let covered = coverage(window.tokens, query, rarity: rare)
            let frames = picture.filter { $0.time >= window.start && $0.time < window.end }
            // two frames, so one odd still does not count as a storm.
            let strongest = frames.map(\.strength).sorted(by: >).prefix(2)
            let seen = frames.isEmpty ? 0 : strongest.reduce(0, +) / 2 / pictureTop
            let alike = similarity.indices.contains(index) ? similarity[index] : 0
            let middle = (window.start + window.end) / 2

            var score = 3.4 * lineBest + 2.2 * covered + 0.5 * alike + 1.1 * seen * min(1, pictureTop * 2)
            for prior in priors {
                let off = (middle - prior.center) / max(30, prior.spread)
                score += prior.weight * exp(-0.5 * off * off)
            }
            if let place = query.placement {
                let off = (middle / total - place) / 0.08
                score += 1.2 * exp(-0.5 * off * off)
            } else if middle > total * 0.95 {
                // credits.
                score -= 0.8
            }
            let start: Double
            if let lineTime { start = lineTime - 4 }
            else if seen > 0.5, let frame = frames.max(by: { $0.strength < $1.strength }) { start = min(wordTime ?? frame.time, frame.time) - 6 }
            else { start = (wordTime ?? window.start) - 8 }
            hits.append(Hit(start: max(0, start), score: score,
                            evidence: min(1, max(lineBest, covered * 1.3, seen * min(1, pictureTop * 2) * 0.8)),
                            text: window.text))
        }
        var picked: [Hit] = []
        for hit in hits.sorted(by: { $0.score > $1.score }) {
            guard picked.count < limit else { break }
            if picked.allSatisfy({ abs($0.start - hit.start) >= 60 }) { picked.append(hit) }
        }
        return picked
    }

    /// Relative scores (0 to 1) for raw similarities, so only sentences that
    /// stand out from the rest count.
    static func standOut(_ raw: [Double]) -> [Double] {
        guard raw.count >= 3 else { return raw.map { _ in 0 } }
        let mean = raw.reduce(0, +) / Double(raw.count)
        let spread = (raw.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(raw.count)).squareRoot()
        guard spread > 0.0001 else { return raw.map { _ in 0 } }
        return raw.map { min(1, max(0, (($0 - mean) / spread - 0.5) / 2.5)) }
    }
}
