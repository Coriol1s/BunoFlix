import Foundation

/// The recommendation model, trained on the device: logistic regression over
/// a title's features, as the home server's service did with scikit-learn.
public struct TasteModel: Codable, Hashable, Sendable {
    public struct Example: Hashable, Sendable {
        public var key: String
        public var tokens: [String]
        public var liked: Bool
        public var weight: Double

        public init(key: String, tokens: [String], liked: Bool, weight: Double) {
            self.key = key
            self.tokens = tokens
            self.liked = liked
            self.weight = weight
        }
    }

    public var weights: [String: Double]
    public var bias: Double
    public var samples: Int
    public var trained: Date
    /// Error on titles kept out of training; lower is better. A guess that
    /// ignores the title scores `baseline`.
    public var loss: Double
    public var baseline: Double

    /// How likely this title is one you'd like, 0 to 1.
    public func score(_ tokens: [String]) -> Double {
        Self.sigmoid(Set(tokens).reduce(bias) { $0 + (weights[$1] ?? 0) })
    }

    private static func sigmoid(_ z: Double) -> Double { 1 / (1 + exp(-max(-35, min(35, z)))) }

    /// Fits a model. Nil with too little to learn from: 8 titles, some liked
    /// and some not.
    static func fit(_ examples: [Example], c: Double = 0.7) -> (weights: [String: Double], bias: Double)? {
        let positives = examples.filter(\.liked).count
        guard examples.count >= 8, positives > 0, positives < examples.count else { return nil }
        // sorted, so the same titles always give the same model.
        let names = Set(examples.flatMap(\.tokens)).sorted()
        let index = Dictionary(uniqueKeysWithValues: names.enumerated().map { ($1, $0) })
        let rows = examples.map { example in Set(example.tokens).compactMap { index[$0] }.sorted() }
        // balanced, so a long list of liked titles doesn't drown the few disliked.
        let n = Double(examples.count)
        let w = examples.map { $0.weight * n / (2 * Double($0.liked ? positives : examples.count - positives)) }
        let y = examples.map { $0.liked ? 1.0 : -1.0 }
        var x = [Double](repeating: 0, count: names.count + 1)
        let last = names.count

        // C * sum(w * log(1 + exp(-y z))) + |weights|^2 / 2, minimised by L-BFGS.
        func evaluate(_ x: [Double]) -> (Double, [Double]) {
            var gradient = x
            gradient[last] = 0
            var value = 0.0
            for i in 0..<last { value += x[i] * x[i] / 2 }
            for (i, row) in rows.enumerated() {
                let z = row.reduce(x[last]) { $0 + x[$1] } * y[i]
                value += c * w[i] * (z > 0 ? log1p(exp(-z)) : -z + log1p(exp(z)))
                let g = -c * w[i] * y[i] * (1 - sigmoid(z))
                for j in row { gradient[j] += g }
                gradient[last] += g
            }
            return (value, gradient)
        }
        func dot(_ a: [Double], _ b: [Double]) -> Double { zip(a, b).reduce(0) { $0 + $1.0 * $1.1 } }

        var (value, gradient) = evaluate(x)
        var history: [(s: [Double], y: [Double], rho: Double)] = []
        for _ in 0..<300 {
            if gradient.map(abs).max() ?? 0 < 1e-5 { break }
            var direction = gradient
            var alphas: [Double] = []
            for h in history.reversed() {
                let a = h.rho * dot(h.s, direction)
                alphas.append(a)
                for i in direction.indices { direction[i] -= a * h.y[i] }
            }
            if let h = history.last {
                let scale = dot(h.s, h.y) / dot(h.y, h.y)
                for i in direction.indices { direction[i] *= scale }
            }
            for (h, a) in zip(history, alphas.reversed()) {
                let b = h.rho * dot(h.y, direction)
                for i in direction.indices { direction[i] += (a - b) * h.s[i] }
            }
            let slope = -dot(gradient, direction)
            guard slope < 0 else { break }
            var step = history.isEmpty ? min(1, 1 / max(1e-9, sqrt(dot(gradient, gradient)))) : 1.0
            var moved = false
            for _ in 0..<40 {
                let next = zip(x, direction).map { $0 - step * $1 }
                let (nextValue, nextGradient) = evaluate(next)
                if nextValue <= value + 1e-4 * step * slope {
                    let s = zip(next, x).map(-), dy = zip(nextGradient, gradient).map(-)
                    let sy = dot(s, dy)
                    if sy > 1e-12 {
                        history.append((s, dy, 1 / sy))
                        if history.count > 10 { history.removeFirst() }
                    }
                    (x, value, gradient) = (next, nextValue, nextGradient)
                    moved = true
                    break
                }
                step /= 2
            }
            if !moved { break }
        }
        return (Dictionary(uniqueKeysWithValues: names.enumerated().map { ($1, x[$0]) }), x[last])
    }

    /// Weighted log loss, with liked and disliked counting the same.
    private static func loss(_ rows: [(p: Double, example: Example)]) -> Double {
        let up = rows.reduce(0) { $0 + ($1.example.liked ? $1.example.weight : 0) }
        let down = rows.reduce(0) { $0 + ($1.example.liked ? 0 : $1.example.weight) }
        guard up > 0, down > 0 else { return .infinity }
        return rows.reduce(0) { total, row in
            let p = min(1 - 1e-6, max(1e-6, row.p)), liked = row.example.liked
            return total - row.example.weight / (liked ? up : down) / 2 * log(liked ? p : 1 - p)
        }
    }

    /// Trains on everything, after testing the same recipe on titles it
    /// didn't see: five rounds, each keeping a fifth of them back. Returns
    /// nil when that doesn't clearly beat guessing, or does worse than `old`
    /// on the titles `old` never saw either.
    public static func train(_ examples: [Example], old: TasteModel?, oldKeys: Set<String> = [], now: Date = .now) -> TasteModel? {
        let sorted = examples.sorted { $0.key < $1.key }
        guard let full = fit(sorted) else { return nil }
        let baseline = log(2.0)
        // the same title always lands in the same fifth.
        func fold(_ key: String) -> Int { Int(key.utf8.reduce(UInt64(5381)) { $0 &* 33 &+ UInt64($1) } % 5) }
        var unseen: [String: Double] = [:]
        for round in 0..<5 {
            guard let trial = fit(sorted.filter { fold($0.key) != round }) else { continue }
            for example in sorted where fold(example.key) == round {
                unseen[example.key] = sigmoid(Set(example.tokens).reduce(trial.bias) { $0 + (trial.weights[$1] ?? 0) })
            }
        }
        func measure(_ rows: [Example], _ predict: (Example) -> Double) -> Double {
            loss(rows.map { (predict($0), $0) })
        }
        let tested = sorted.filter { unseen[$0.key] != nil }
        let result = measure(tested) { unseen[$0.key] ?? 0.5 }
        guard result < baseline * 0.97 else { return nil }
        if let old {
            let fresh = tested.filter { !oldKeys.contains($0.key) }
            let before = measure(fresh) { old.score($0.tokens) }, after = measure(fresh) { unseen[$0.key] ?? 0.5 }
            if fresh.count >= 10, before.isFinite, after > before { return nil }
        }
        return TasteModel(weights: full.weights, bias: full.bias, samples: sorted.count, trained: now, loss: result, baseline: baseline)
    }
}
