import Foundation
import NuvioKit

/// What BunoFlix has learned from how you use it: titles you opened or
/// dismissed, how often each was shown, and a small logistic model over
/// title features. Saved here, on your Jellyfin profile in the same shape as
/// the Flutter app, and in your private GitHub repository when you add one.
/// BunoFlix and Nuvio mode share it.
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
    /// When the log was last cleared, so an older copy doesn't bring it back.
    private var cleared = 0
    private(set) var gitStatus = ""

    // The ranking model, trained here from the log.
    private var trained = Trained()
    private var training = false

    private struct Trained: Codable {
        var model: TasteModel?
        var keys: Set<String> = []
        var tried = Date.distantPast
        /// What the last training learned from, to tell when there is more.
        var lessons = 0
    }

    private init() {}

    private static let localKey = "buno.taste.v1"
    private static let metaKey = "buno.taste.meta.v1"
    private static let modelKey = "buno.taste.model.v1"
    private static let gitFile = "taste.json"

    func load() {
        guard !loaded else { return }
        loaded = true
        let d = UserDefaults.standard
        if let raw = d.string(forKey: Self.localKey), let j = BunoJSON.object(Data(raw.utf8)) {
            cleared = BunoJSON.int(j["cleared"]) ?? 0
            _ = merge(j)
        }
        if let raw = d.string(forKey: Self.metaKey), let m = BunoJSON.object(Data(raw.utf8)) {
            for (k, v) in m[obj: "titles"] ?? [:] { titles[k] = "\(v)" }
            anime.formUnion((m[arr: "anime"]).compactMap { $0 as? String })
            for (k, v) in m[obj: "xmap"] ?? [:] { xmap[k] = "\(v)" }
            seedKeys = m[arr: "seeds"].compactMap { $0 as? String }
            for (k, v) in m[obj: "langs"] ?? [:] { langs[k] = "\(v)" }
        }
        if let data = d.data(forKey: Self.modelKey), let saved = try? JSONDecoder().decode(Trained.self, from: data) { trained = saved }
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
         "w": w, "wn": wn, "feats": feats, "learned": learned, "cleared": cleared]
    }

    /// `minding` reads the time of the last clear, which only this app's
    /// own copies have: a newer one empties this log first, and an older
    /// copy is left alone.
    private func merge(_ j: JSONObject, minding clears: Bool = true) -> Bool {
        if clears {
            let theirs = BunoJSON.int(j["cleared"]) ?? 0
            if theirs < cleared { return false }
            if theirs > cleared {
                empty()
                cleared = theirs
            }
        }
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
            m = Dictionary(uniqueKeysWithValues: m.sorted { ($0.value, $0.key) > ($1.value, $1.key) }.prefix(500).map { ($0.key, $0.value) })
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
           let j = BunoJSON.object(Data(raw.utf8)), merge(j, minding: false) {
            saveLocal()
        }
    }

    func push() async {
        async let git: Void = syncGit(force: true)
        if let jf = jellyfin {
            await pull(force: true)
            await jf.saveCustomPref("bunoflix-taste", key: "taste", value: BunoJSON.encode(toJSON()))
        }
        await git
    }

    func clear() async {
        empty()
        cleared = now
        saveLocal()
        await jellyfin?.saveCustomPref("bunoflix-taste", key: "taste", value: BunoJSON.encode(toJSON()))
        await syncGit(force: true)
    }

    private func empty() {
        opened = [:]; dismissed = [:]; shown = [:]; ipos = [:]; ineg = [:]
        w = [:]; wn = 0; feats = [:]; learned = []; learnedSet = []
        trained = Trained()
        UserDefaults.standard.removeObject(forKey: Self.modelKey)
    }

    // MARK: GitHub

    private var gitTask: Task<Void, Never>?
    private var lastGit: Date?
    private var gitText: String?

    private var repository: TasteRepository {
        TasteRepository(repository: BunoConfig.shared.tasteRepo, token: BunoConfig.shared.tasteToken)
    }

    /// Reads the repository's copy, joins it with this one, and saves the
    /// result back when it differs.
    func syncGit(force: Bool = false) async {
        guard repository.isSetUp else { return }
        if !force, let lastGit, Date().timeIntervalSince(lastGit) < 600 { return }
        // one at a time: a later call waits, then runs with what is newest.
        let before = gitTask
        let task = Task {
            await before?.value
            await joinGit()
        }
        gitTask = task
        await task.value
    }

    private func joinGit() async {
        lastGit = Date()
        let repository = repository
        do {
            for attempt in 0..<4 {
                let copy = try await repository.read(Self.gitFile)
                if let copy, let theirs = BunoJSON.object(Data(copy.text.utf8)), merge(theirs) { saveLocal() }
                let mine = toJSON()
                if let copy, let theirs = BunoJSON.object(Data(copy.text.utf8)), Self.gist(theirs) == Self.gist(mine) { break }
                if copy == nil { try await repository.check() }
                do {
                    try await repository.write(Self.gitFile, BunoJSON.encode(mine), over: copy?.version)
                    break
                } catch TasteRepository.Failure.conflict where attempt < 3 {
                    try await Task.sleep(for: .milliseconds(Int.random(in: 300...1200)))
                }
            }
            gitStatus = "Synced at \(Date().formatted(date: .omitted, time: .shortened))."
        } catch {
            gitStatus = error.localizedDescription
        }
    }

    /// What makes two copies the same: the rest follows from it, or is only
    /// in another order.
    private static func gist(_ j: JSONObject) -> String {
        var gist: JSONObject = ["learned": j[arr: "learned"].compactMap { $0 as? String }.sorted(), "cleared": BunoJSON.int(j["cleared"]) ?? 0]
        for name in ["opened", "dismissed", "shown", "ipos", "ineg"] { gist[name] = j[obj: name] ?? [:] }
        return BunoJSON.encode(gist)
    }

    /// Checks the repository and token, then syncs. For the Test button.
    func testGit() async -> String {
        do { try await repository.check() } catch {
            gitStatus = error.localizedDescription
            return gitStatus
        }
        await syncGit(force: true)
        return gitStatus
    }

    // MARK: Ranking model

    /// Each title as a lesson. What was said outright counts most.
    private func lessons() -> [TasteModel.Example] {
        var out: [String: TasteModel.Example] = [:]
        func add(_ key: String, _ liked: Bool, _ weight: Double) {
            guard out[key] == nil, let tokens = feats[key], !tokens.isEmpty else { return }
            out[key] = .init(key: key, tokens: tokens.split(separator: " ").map(String.init), liked: liked, weight: weight)
        }
        for k in dismissed.keys { add(k, false, 3) }
        for k in ineg.keys { add(k, false, 2) }
        for k in opened.keys { add(k, true, 1) }
        for k in ipos.keys { add(k, true, 0.7) }
        for (k, n) in shown where n >= 3 { add(k, false, 0.5) }
        return out.values.sorted { $0.key < $1.key }
    }

    /// Trains again when there is something new to learn, at most once a day.
    func trainIfDue(force: Bool = false) async {
        guard !training, force || Date().timeIntervalSince(trained.tried) > 86_400 else { return }
        let examples = lessons()
        guard force || examples.count != trained.lessons else { return }
        training = true
        defer { training = false }
        let old = trained
        let wasCleared = cleared
        let model = await Task.detached(priority: .utility) { TasteModel.train(examples, old: old.model, oldKeys: old.keys) }.value
        guard cleared == wasCleared else { return }
        trained.tried = Date()
        trained.lessons = examples.count
        if let model {
            trained.model = model
            trained.keys = Set(examples.map(\.key))
        }
        if let data = try? JSONEncoder().encode(trained) { UserDefaults.standard.set(data, forKey: Self.modelKey) }
    }

    /// How likely the trained model thinks you'd pick this, or nil before
    /// there is one.
    func chance(_ tokens: [String]) -> Double? { trained.model?.score(tokens) }

    var modelSummary: String {
        if let model = trained.model {
            return "Trained on this device from \(model.samples) titles on \(model.trained.formatted(date: .abbreviated, time: .omitted))."
        }
        let count = lessons().count
        return "Not in use yet: it starts once it predicts your picks better than guessing. \(count) title\(count == 1 ? "" : "s") to learn from so far."
    }
}
