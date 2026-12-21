import Foundation

/// What BunoFlix has learned from how you use it: titles you opened or
/// dismissed, how often each was shown, and a small logistic model over
/// title features. Saved here and on your Jellyfin profile, in the same
/// shape as the Flutter app, so both apps share one taste.
@MainActor
final class BunoTaste {
    static let shared = BunoTaste()

    var opened: [String: Int] = [:]
    var dismissed: [String: Int] = [:]
    var shown: [String: Int] = [:]
    var ipos: [String: Int] = [:]
    var ineg: [String: Int] = [:]
    var langs: [String: String] = [:]
    var titles: [String: String] = [:]
    var xmap: [String: String] = [:]
    var anime: Set<String> = []
    var seedKeys: [String] = []
    var w: [String: Double] = [:]
    var wn = 0
    var feats: [String: String] = [:]
    var learned: [String] = []
    private var learnedSet: Set<String> = []

    private var loaded = false
    private var lastPull: Date?
    private var pushTask: Task<Void, Never>?
    var jellyfin: BunoJellyfin?

    private init() {}

    private static let localKey = "buno.taste.v1"
    private static let metaKey = "buno.taste.meta.v1"

    func load() {
        guard !loaded else { return }
        loaded = true
        let d = UserDefaults.standard
        if let raw = d.string(forKey: Self.localKey), let j = BunoJSON.object(Data(raw.utf8)) { _ = merge(j) }
        if let raw = d.string(forKey: Self.metaKey), let m = BunoJSON.object(Data(raw.utf8)) {
            for (k, v) in m[obj: "titles"] ?? [:] { titles[k] = "\(v)" }
            anime.formUnion((m[arr: "anime"]).compactMap { $0 as? String })
            for (k, v) in m[obj: "xmap"] ?? [:] { xmap[k] = "\(v)" }
            seedKeys = m[arr: "seeds"].compactMap { $0 as? String }
            for (k, v) in m[obj: "langs"] ?? [:] { langs[k] = "\(v)" }
        }
    }

    static func key(kind: String, tmdb: Int?) -> String? {
        guard let tmdb else { return nil }
        return "\(kind):\(tmdb)"
    }

    func recordOpen(_ key: String) {
        opened[key] = now
        if addLearned("+\(key)") { learn(key, y: 1, rate: 1) }
        changed()
    }

    func recordDismiss(_ key: String) {
        dismissed[key] = now
        if addLearned("-\(key)") { learn(key, y: 0, rate: 2) }
        changed()
    }

    func recordShown(_ keys: [String]) {
        for k in keys { shown[k, default: 0] += 1 }
        if !keys.isEmpty { changed() }
    }

    func observe(_ key: String, _ tokens: [String]) {
        feats[key] = tokens.joined(separator: " ")
        if feats.count > 1200 { feats.remove(at: feats.startIndex) }
    }

    @discardableResult
    func seedLearn(_ key: String, tokens: [String], positive: Bool) -> Bool {
        guard opened[key] == nil, dismissed[key] == nil else { return false }
        guard addLearned(positive ? "i+\(key)" : "i-\(key)") else { return false }
        observe(key, tokens)
        if positive { ipos[key] = now } else { ineg[key] = now }
        learn(key, y: positive ? 1 : 0, rate: positive ? 0.6 : 1.0)
        changed()
        return true
    }

    func isLearned(_ entry: String) -> Bool { learnedSet.contains(entry) }

    private func addLearned(_ e: String) -> Bool {
        guard !learnedSet.contains(e) else { return false }
        learnedSet.insert(e)
        learned.append(e)
        if learned.count > 1500 {
            let drop = learned.removeFirst()
            learnedSet.remove(drop)
        }
        return true
    }

    private func z(_ tokens: [String]) -> Double {
        tokens.reduce(w["_b"] ?? 0) { $0 + (w[$1] ?? 0) }
    }

    func modelBoost(_ tokens: [String]) -> Double {
        guard wn >= 5 else { return 0 }
        let p = 1 / (1 + exp(-z(tokens)))
        return (p - 0.5) * 1.4 * min(1, Double(wn) / 40)
    }

    private func learn(_ key: String, y: Double, rate: Double) {
        guard let s = feats[key], !s.isEmpty else { return }
        let tokens = s.split(separator: " ").map(String.init)
        let p = 1 / (1 + exp(-z(tokens)))
        let g = (y - p) * rate * 0.3
        w["_b"] = (w["_b"] ?? 0) + g * 0.3
        for t in tokens {
            let cur = w[t] ?? 0
            w[t] = max(-3, min(3, cur + g - 0.002 * cur))
        }
        wn += 1
        if w.count > 900 {
            let keep = w.sorted { abs($0.value) > abs($1.value) }.prefix(700)
            w = Dictionary(uniqueKeysWithValues: keep.map { ($0.key, $0.value) })
        }
    }

    func maintain() {
        var any = false
        for (k, n) in shown where n >= 3 && opened[k] == nil && dismissed[k] == nil && feats[k] != nil {
            if addLearned("n\(k)") { learn(k, y: 0, rate: 0.4); any = true }
        }
        if any { changed() }
    }

    func recentlyOpened(_ n: Int) -> [String] {
        opened.sorted { $0.value > $1.value }.prefix(n).map(\.key)
    }

    func ignoredPenalty(_ key: String) -> Double {
        guard opened[key] == nil else { return 0 }
        let n = shown[key] ?? 0
        guard n >= 3 else { return 0 }
        return -0.12 * Double(min(max(n - 2, 1), 5))
    }

    var summary: String {
        "\(opened.count) opened, \(dismissed.count) not interested, \(shown.count) shown, \(ipos.count) liked and \(ineg.count) disliked from history. Model: \(wn) lessons."
    }

    private var now: Int { Int(Date().timeIntervalSince1970 * 1000) }

    // MARK: Storage and sync

    private func toJSON() -> JSONObject {
        ["v": 1, "opened": opened, "dismissed": dismissed, "shown": shown, "ipos": ipos, "ineg": ineg,
         "w": w, "wn": wn, "feats": feats, "learned": learned]
    }

    private func merge(_ j: JSONObject) -> Bool {
        var changedAny = false
        func fold(_ field: String, _ into: inout [String: Int]) {
            for (k, v) in j[obj: field] ?? [:] {
                guard let n = BunoJSON.int(v) else { continue }
                if (into[k] ?? Int.min) < n { into[k] = n; changedAny = true }
            }
        }
        let before = learned.count
        for (k, v) in j[obj: "feats"] ?? [:] where feats[k] == nil { feats[k] = "\(v)" }
        for case let e as String in j[arr: "learned"] { _ = addLearned(e) }
        if learned.count != before {
            replay()
            changedAny = true
        } else if let rwn = BunoJSON.int(j["wn"]), rwn > wn, let rw = j[obj: "w"] {
            w = rw.compactMapValues { BunoJSON.double($0) }
            wn = rwn
            changedAny = true
        }
        fold("opened", &opened); fold("dismissed", &dismissed); fold("shown", &shown)
        fold("ipos", &ipos); fold("ineg", &ineg)
        for name in ["opened", "dismissed", "shown", "ipos", "ineg"] { trim(name) }
        return changedAny
    }

    private func trim(_ name: String) {
        func cut(_ m: inout [String: Int]) {
            guard m.count > 500 else { return }
            m = Dictionary(uniqueKeysWithValues: m.sorted { $0.value > $1.value }.prefix(500).map { ($0.key, $0.value) })
        }
        switch name {
        case "opened": cut(&opened)
        case "dismissed": cut(&dismissed)
        case "shown": cut(&shown)
        case "ipos": cut(&ipos)
        default: cut(&ineg)
        }
    }

    private func replay() {
        w = [:]
        wn = 0
        for e in learned.sorted() {
            if e.hasPrefix("i+") { learn(String(e.dropFirst(2)), y: 1, rate: 0.6) }
            else if e.hasPrefix("i-") { learn(String(e.dropFirst(2)), y: 0, rate: 1) }
            else if e.hasPrefix("+") { learn(String(e.dropFirst()), y: 1, rate: 1) }
            else if e.hasPrefix("-") { learn(String(e.dropFirst()), y: 0, rate: 2) }
            else if e.hasPrefix("n") { learn(String(e.dropFirst()), y: 0, rate: 0.4) }
        }
    }

    private func changed() {
        saveLocal()
        pushTask?.cancel()
        pushTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(20))
            guard !Task.isCancelled else { return }
            await self?.push()
        }
    }

    private func saveLocal() {
        UserDefaults.standard.set(BunoJSON.encode(toJSON()), forKey: Self.localKey)
    }

    func saveMeta() {
        UserDefaults.standard.set(BunoJSON.encode([
            "titles": titles, "anime": Array(anime), "seeds": seedKeys, "xmap": xmap, "langs": langs,
        ]), forKey: Self.metaKey)
    }

    func pull(force: Bool = false) async {
        guard let jf = jellyfin else { return }
        if !force, let lastPull, Date().timeIntervalSince(lastPull) < 600 { return }
        lastPull = Date()
        if let raw = await jf.customPref("bunoflix-taste", key: "taste"),
           let j = BunoJSON.object(Data(raw.utf8)), merge(j) {
            saveLocal()
        }
    }

    func push() async {
        guard let jf = jellyfin else { return }
        await pull(force: true)
        await jf.saveCustomPref("bunoflix-taste", key: "taste", value: BunoJSON.encode(toJSON()))
    }

    func clear() async {
        opened = [:]; dismissed = [:]; shown = [:]; ipos = [:]; ineg = [:]
        w = [:]; wn = 0; feats = [:]; learned = []; learnedSet = []
        saveLocal()
        await jellyfin?.saveCustomPref("bunoflix-taste", key: "taste", value: BunoJSON.encode(toJSON()))
    }
}
