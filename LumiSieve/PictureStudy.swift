import Foundation

/// Works out what each picture looks like (its feature vector, and whether it's mostly text)
/// in the background, and remembers it for the rest of the cleanup, so a tap can find
/// similar pictures at once and the learner has something to learn from.
@MainActor
@Observable
final class PictureStudy {
    /// Progress of the current study, for the "Studying…" line.
    private(set) var studied = 0
    private(set) var total = 0

    @ObservationIgnored private var known: [String: ImageTraits] = [:]
    @ObservationIgnored private(set) var task: Task<Void, Never>?
    /// When the progress was last shown, so it updates a few times a second, not after
    /// every handful of pictures: each update redraws the step.
    @ObservationIgnored private var lastProgressUpdate = ContinuousClock.now

    /// What's known about a picture, if it has been studied.
    subscript(id: String) -> ImageTraits? { known[id] }

    /// What a picture looks like, studying it now if it hasn't been yet.
    func traits(for item: MediaItem) async -> ImageTraits? {
        if let found = known[item.id] { return found }
        guard let found = await Self.study(item) else { return nil }
        known[item.id] = found
        return found
    }

    func isTextGraphic(_ id: String) -> Bool { known[id]?.isTextGraphic == true }

    /// Both pictures are mostly text: such pairs are compared with their own threshold.
    func isTextPair(_ a: String, _ b: String) -> Bool { isTextGraphic(a) && isTextGraphic(b) }

    /// Studies `items` that aren't known yet, eight at a time, then runs `whenDone`. Does
    /// nothing if a study is already running.
    func start(_ items: [MediaItem], whenDone: @escaping @MainActor () async -> Void) {
        guard task == nil else { return }
        total = items.count
        studied = items.filter { known[$0.id] != nil }.count
        task = Task {
            let pending = items.filter { known[$0.id] == nil }
            var done = studied
            for start in stride(from: 0, to: pending.count, by: 8) {
                if Task.isCancelled { return }
                let batch = pending[start..<min(start + 8, pending.count)]
                await withTaskGroup(of: (String, ImageTraits?).self) { group in
                    for item in batch {
                        group.addTask { (item.id, await Self.study(item)) }
                    }
                    for await (id, found) in group {
                        if let found { known[id] = found }
                    }
                }
                done = min(total, done + batch.count)
                if ContinuousClock.now - lastProgressUpdate > .milliseconds(500) || done == total {
                    studied = done
                    lastProgressUpdate = .now
                }
                #if DEBUG
                if done % 400 < 8 { logMemory("Studying \(done)/\(total)") }
                #endif
            }
            studied = done
            await whenDone()
        }
    }

    /// Stops the current study. What's been learned about each picture is kept.
    func stop() {
        task?.cancel()
        task = nil
        studied = 0
        total = 0
    }

    private nonisolated static func study(_ item: MediaItem) async -> ImageTraits? {
        guard let image = await item.scanImage() else { return nil }
        return await onVisionQueue(within: 10) { imageTraits(for: image) }
    }
}
