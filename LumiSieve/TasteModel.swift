import Accelerate
import Foundation

/// What LumiSieve has learned about what this user deletes and keeps, saved on this device
/// only. It holds feature vectors (numbers describing a picture, not the picture), plus how
/// wide "similar" should be for each step.
@MainActor
final class TasteModel {
    /// How close two ordinary pictures must be to count as "like it".
    static let defaultThreshold: Float = 0.45
    static let thresholdRange: ClosedRange<Float> = 0.25...0.60
    /// Text graphics vary a lot in colour and layout but are still the same kind of thing, and
    /// they sit far from real photos (0.9 and up), so between two of them it can be much wider.
    static let defaultTextThreshold: Float = 0.78
    static let textThresholdRange: ClosedRange<Float> = 0.50...0.90
    /// Most examples kept for each step and kind (deleted or kept). Oldest go first.
    static let cap = 1500

    private struct Example: Codable {
        let kind: String
        let junk: Bool
        let vector: Data
        /// Nil in models saved before text graphics were told apart.
        var text: Bool?
    }

    private struct Stored: Codable {
        var examples: [Example] = []
        var thresholds: [String: Float] = [:]
    }

    private var stored = Stored()
    private let url: URL?

    /// - Parameter url: where to save; nil keeps everything in memory (tests).
    init(url: URL?) {
        self.url = url
        if let url, let data = try? Data(contentsOf: url),
           let stored = try? PropertyListDecoder().decode(Stored.self, from: data) {
            self.stored = stored
        }
    }

    /// The model saved in the app's Application Support folder.
    static func onDevice() -> TasteModel {
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("LumiSieve", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return TasteModel(url: folder.appendingPathComponent("taste.plist"))
    }

    // MARK: Examples

    func record(_ traits: ImageTraits, junk: Bool, kind: StepKind) {
        record(traits.vector, junk: junk, kind: kind, text: traits.isTextGraphic)
    }

    func record(_ vector: FeatureVector, junk: Bool, kind: StepKind, text: Bool = false) {
        let data = vector.withUnsafeBufferPointer { Data(buffer: $0) }
        stored.examples.append(Example(kind: kind.rawValue, junk: junk, vector: data, text: text))
        let same = stored.examples.indices.filter {
            stored.examples[$0].kind == kind.rawValue && stored.examples[$0].junk == junk
        }
        if same.count > Self.cap {
            let drop = Set(same.prefix(same.count - Self.cap))
            stored.examples = stored.examples.enumerated().filter { !drop.contains($0.offset) }.map(\.element)
        }
    }

    /// The most recent examples, newest last. With `textOnly`, only text graphics.
    func vectors(for kind: StepKind, junk: Bool, textOnly: Bool = false, limit: Int = 500) -> [FeatureVector] {
        stored.examples
            .filter { $0.kind == kind.rawValue && $0.junk == junk && (!textOnly || $0.text == true) }
            .suffix(limit)
            .map { data in data.vector.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) } }
    }

    /// Recent examples as classifier features.
    func features(for kind: StepKind, junk: Bool, limit: Int = 800) -> [[Float]] {
        stored.examples
            .filter { $0.kind == kind.rawValue && $0.junk == junk }
            .suffix(limit)
            .map { example in
                let vector = example.vector.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
                return JunkClassifier.features(vector, text: example.text == true)
            }
    }

    func count(for kind: StepKind, junk: Bool) -> Int {
        stored.examples.filter { $0.kind == kind.rawValue && $0.junk == junk }.count
    }

    // MARK: How wide "similar" is

    /// How close counts as "like it". `text` is for two text graphics.
    func similarThreshold(for kind: StepKind, text: Bool = false) -> Float {
        stored.thresholds[key(kind, text)] ?? (text ? Self.defaultTextThreshold : Self.defaultThreshold)
    }

    /// Threshold for a pair of pictures.
    func similarThreshold(for kind: StepKind, between a: ImageTraits, and b: ImageTraits) -> Float {
        similarThreshold(for: kind, text: a.isTextGraphic && b.isTextGraphic)
    }

    /// The user put back something that came along as "like it": narrow it a little.
    func similarWasWrong(for kind: StepKind, text: Bool = false) {
        adjust(kind, text: text, by: -0.01)
    }

    /// Items that came along as "like it" were deleted: widen it slightly.
    func similarWasRight(for kind: StepKind, text: Bool = false, count: Int) {
        guard count > 0 else { return }
        adjust(kind, text: text, by: min(0.01, 0.002 * Float(count)))
    }

    private func key(_ kind: StepKind, _ text: Bool) -> String { text ? kind.rawValue + ".text" : kind.rawValue }

    private func adjust(_ kind: StepKind, text: Bool, by delta: Float) {
        let range = text ? Self.textThresholdRange : Self.thresholdRange
        let value = similarThreshold(for: kind, text: text) + delta
        stored.thresholds[key(kind, text)] = min(max(value, range.lowerBound), range.upperBound)
    }

    // MARK: Saving

    /// Writes to disk in the background. Returns the task so tests can wait for it.
    @discardableResult
    func save() -> Task<Void, Never>? {
        guard let url else { return nil }
        let snapshot = stored
        return Task.detached(priority: .utility) {
            let encoder = PropertyListEncoder()
            encoder.outputFormat = .binary
            if let data = try? encoder.encode(snapshot) {
                try? data.write(to: url, options: .atomic)
            }
        }
    }

    /// Forgets everything learned.
    func reset() {
        stored = Stored()
        if let url { try? FileManager.default.removeItem(at: url) }
    }
}

/// Learns, on the device, what this user treats as junk: a logistic regression over a
/// picture's feature vector plus whether it's a text graphic. Unlike "looks like the one I
/// clicked", it finds the direction that separates what the user deletes from what they keep,
/// so it generalises to pictures it has never seen a near-copy of.
struct JunkClassifier: Sendable {
    /// One weight per feature, then the bias.
    let weights: [Float]
    let positives: Int
    let negatives: Int

    /// Feature vectors are unit length spread over 768 numbers; scaling them up keeps the
    /// numbers in a range where training settles quickly.
    static let scale: Float = 20

    static func features(_ vector: FeatureVector, text: Bool) -> [Float] {
        vDSP.multiply(scale, vector) + [text ? 1 : 0, 1]
    }

    /// - Parameters:
    ///   - junk: features of things deleted or put in the pile.
    ///   - keep: features of things kept, with a weight each (things the user put back count
    ///     more than camera photos they never looked at).
    static func train(junk: [[Float]], keep: [(features: [Float], weight: Float)],
                      iterations: Int = 300) -> JunkClassifier? {
        guard junk.count >= 2, keep.count >= 2, let d = junk.first?.count else { return nil }
        let rows = junk + keep.map(\.features)
        guard rows.allSatisfy({ $0.count == d }) else { return nil }
        let n = rows.count
        let labels = [Float](repeating: 1, count: junk.count) + [Float](repeating: 0, count: keep.count)
        // Each side gets half the total weight, so a few clicks matter against hundreds of
        // camera photos.
        let keepTotal = keep.reduce(0) { $0 + $1.weight }
        let sampleWeights = [Float](repeating: 0.5 / Float(junk.count), count: junk.count)
            + keep.map { 0.5 * $0.weight / keepTotal }

        let x = rows.flatMap { $0 }
        var xT = [Float](repeating: 0, count: n * d)
        vDSP_mtrans(x, 1, &xT, 1, vDSP_Length(d), vDSP_Length(n))

        var w = [Float](repeating: 0, count: d)
        var z = [Float](repeating: 0, count: n)
        var gradient = [Float](repeating: 0, count: d)
        let rate: Float = 2
        let lambda: Float = 0.002
        for _ in 0..<iterations {
            vDSP_mmul(x, 1, w, 1, &z, 1, vDSP_Length(n), 1, vDSP_Length(d))
            let p = sigmoid(z)
            let residual = vDSP.multiply(vDSP.subtract(p, labels), sampleWeights)
            vDSP_mmul(xT, 1, residual, 1, &gradient, 1, vDSP_Length(d), 1, vDSP_Length(n))
            var penalty = vDSP.multiply(lambda, w)
            penalty[d - 1] = 0  // no penalty on the bias
            w = vDSP.subtract(w, vDSP.multiply(rate, vDSP.add(gradient, penalty)))
        }
        return JunkClassifier(weights: w, positives: junk.count, negatives: keep.count)
    }

    /// Chance each row is junk, 0...1. Works in chunks so large libraries don't need one
    /// huge matrix.
    func probabilities(_ rows: [[Float]]) -> [Float] {
        let d = weights.count
        var result = [Float](repeating: 0, count: rows.count)
        let chunk = 4096
        for start in stride(from: 0, to: rows.count, by: chunk) {
            let end = min(start + chunk, rows.count)
            let indices = (start..<end).filter { rows[$0].count == d }
            guard !indices.isEmpty else { continue }
            var z = [Float](repeating: 0, count: indices.count)
            vDSP_mmul(indices.flatMap { rows[$0] }, 1, weights, 1, &z, 1,
                      vDSP_Length(indices.count), 1, vDSP_Length(d))
            for (offset, p) in Self.sigmoid(z).enumerated() { result[indices[offset]] = p }
        }
        return result
    }

    private static func sigmoid(_ z: [Float]) -> [Float] {
        z.map { 1 / (1 + exp(-max(min($0, 30), -30))) }
    }

}
