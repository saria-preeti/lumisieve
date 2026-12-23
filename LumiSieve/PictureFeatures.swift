import Accelerate
import Foundation
import Vision

// Everything LumiSieve asks Vision about a picture, and how pictures are compared.

/// A picture's feature print as plain numbers. Vision's prints are unit-length vectors and
/// its distance is the ordinary Euclidean one, so these can be stored, and compared in bulk
/// with Accelerate.
typealias FeatureVector = [Float]

/// What LumiSieve looks at to decide whether two pictures are alike.
struct ImageTraits: Equatable, Sendable {
    let vector: FeatureVector
    /// Share of the picture covered by lines of text, 0...1.
    let textCover: Float
    /// How many separate lines of text were found.
    let textLines: Int

    /// A picture that is mostly a message: quotes, greetings, jokes, forwards with bold text.
    /// Vision finds the text lines in any script, even ones it can't read. Studied at a small
    /// size, lines can merge, so one big line counts too.
    var isTextGraphic: Bool { (textLines >= 2 && textCover >= 0.03) || (textLines >= 1 && textCover >= 0.04) }
}

/// A picture's feature print alone, for finding duplicates. Nil where Vision can't run.
func featureVector(for image: CGImage) -> FeatureVector? {
    look(at: image, findingText: false)?.vector
}

/// A picture's feature print and its text, in one pass. Nil where Vision can't run.
func imageTraits(for image: CGImage) -> ImageTraits? {
    guard let (vector, textBoxes) = look(at: image, findingText: true) else { return nil }
    // Only boxes shaped like a line of text: wide and short. Busy patterns can produce one
    // big box that isn't text at all.
    let lines = textBoxes.filter { box in
        let width = box.boundingBox.width * CGFloat(image.width)
        let height = box.boundingBox.height * CGFloat(image.height)
        return height > 0 && width / height >= 2 && box.boundingBox.height < 0.3
    }
    let cover = lines.reduce(Float(0)) { $0 + Float($1.boundingBox.width * $1.boundingBox.height) }
    return ImageTraits(vector: vector, textCover: min(cover, 1), textLines: lines.count)
}

/// Runs Vision once on a picture: always its feature print, and its text boxes if asked.
private func look(at image: CGImage, findingText: Bool) -> (vector: FeatureVector, textBoxes: [VNTextObservation])? {
    let printRequest = VNGenerateImageFeaturePrintRequest()
    let textRequest = VNDetectTextRectanglesRequest()
    let handler = VNImageRequestHandler(cgImage: image, options: [:])
    try? handler.perform(findingText ? [printRequest, textRequest] : [printRequest])
    // Where the model can't run properly (for example the iOS Simulator, which has no
    // Neural Engine) it can return all-zero prints, which would make every photo "match".
    // Treat those as no result.
    guard let print = printRequest.results?.first, print.elementType == .float,
          !print.data.allSatisfy({ $0 == 0 }) else { return nil }
    let vector = print.data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
    return (vector, findingText ? (textRequest.results ?? []) : [])
}

// MARK: - Comparing

func vectorDistance(_ a: FeatureVector, _ b: FeatureVector) -> Float {
    guard a.count == b.count, !a.isEmpty else { return .infinity }
    return vDSP.distanceSquared(a, b).squareRoot()
}

/// For each row of `rows`, the distance to its nearest neighbour in `set`; infinity if `set`
/// is empty. Uses one matrix multiply per chunk: for unit vectors |a−b|² = 2 − 2·a·b.
func nearestDistances(from rows: [FeatureVector], to set: [FeatureVector]) -> [Float] {
    guard let dim = set.first?.count, !rows.isEmpty else {
        return Array(repeating: .infinity, count: rows.count)
    }
    let set = set.filter { $0.count == dim }
    let m = set.count
    // setT is dim × m, so rows(chunk × dim) · setT = dots(chunk × m).
    var setT = [Float](repeating: 0, count: dim * m)
    let flatSet = set.flatMap { $0 }
    vDSP_mtrans(flatSet, 1, &setT, 1, vDSP_Length(dim), vDSP_Length(m))

    var result = [Float](repeating: .infinity, count: rows.count)
    let chunk = 512
    var dots = [Float](repeating: 0, count: chunk * m)
    for start in stride(from: 0, to: rows.count, by: chunk) {
        let end = min(start + chunk, rows.count)
        let indices = (start..<end).filter { rows[$0].count == dim }
        guard !indices.isEmpty else { continue }
        let flatRows = indices.flatMap { rows[$0] }
        vDSP_mmul(flatRows, 1, setT, 1, &dots, 1,
                  vDSP_Length(indices.count), vDSP_Length(m), vDSP_Length(dim))
        for (row, index) in indices.enumerated() {
            var best: Float = 0
            dots.withUnsafeBufferPointer { buffer in
                vDSP_maxv(buffer.baseAddress! + row * m, 1, &best, vDSP_Length(m))
            }
            result[index] = max(0, 2 - 2 * best).squareRoot()
        }
    }
    return result
}

// MARK: - Running Vision safely

/// Vision runs here rather than on Swift's few shared threads, so a picture it gets stuck on
/// ties up one thread of its own, never the rest of the app.
private let visionQueue = DispatchQueue(label: "com.spinningstarlabs.lumisieve.vision",
                                        qos: .userInitiated, attributes: .concurrent)

/// Runs Vision work, giving up after `seconds`.
func onVisionQueue<T: Sendable>(within seconds: Double, _ work: @escaping @Sendable () -> T?) async -> T? {
    let (value, timedOut) = await waitAtMost(seconds, fallback: nil as T?) { done in
        visionQueue.async { done(autoreleasepool { work() }) }
    }
    #if DEBUG
    if timedOut { print("LumiSieve: Vision didn't finish one picture in \(Int(seconds)) s; skipped it") }
    #endif
    return value
}

/// Waits for `body` to hand back a value, but gives up after `seconds` and returns `fallback`.
/// On a real library, Photos or Vision now and then never answer for one picture; without
/// this, one such picture stops the whole scan.
func waitAtMost<T: Sendable>(
    _ seconds: Double,
    fallback: T,
    onTimeout: @escaping @Sendable () -> Void = {},
    _ body: (@escaping @Sendable (T) -> Void) -> Void
) async -> (value: T, timedOut: Bool) {
    let finished = OSAllocatedUnfairLock(initialState: false)
    return await withCheckedContinuation { (continuation: CheckedContinuation<(value: T, timedOut: Bool), Never>) in
        @Sendable func claim() -> Bool {
            finished.withLock { done in
                if done { return false }
                done = true
                return true
            }
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + seconds) {
            guard claim() else { return }
            onTimeout()
            continuation.resume(returning: (fallback, true))
        }
        body { value in
            guard claim() else { return }
            continuation.resume(returning: (value, false))
        }
    }
}
