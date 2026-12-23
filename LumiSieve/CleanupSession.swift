import Photos
import SwiftUI

/// The steps of the guided flow, in the order they're shown.
enum StepKind: String, CaseIterable, Identifiable {
    case forwarded
    case duplicates
    case screenshots

    var id: String { rawValue }

    var title: String {
        switch self {
        case .forwarded: "Forwarded & saved"
        case .duplicates: "Duplicates"
        case .screenshots: "Screenshots"
        }
    }

    var subtitle: String {
        switch self {
        case .forwarded: "Images and videos from chats, downloads and apps, not your camera."
        case .duplicates: "Photos you have several copies of. The best copy of each is kept; the rest are marked Delete."
        case .screenshots: "Screen captures you may no longer need."
        }
    }

    var symbol: String {
        switch self {
        case .forwarded: "arrowshape.turn.up.right.fill"
        case .duplicates: "square.on.square.fill"
        case .screenshots: "camera.viewfinder"
        }
    }
}

struct StepSection: Identifiable {
    let id: String
    let title: String
    let detail: String?
    let items: [MediaItem]
}

struct CleanupStep: Identifiable {
    let kind: StepKind
    let sections: [StepSection]
    var id: StepKind { kind }
    var items: [MediaItem] { sections.flatMap(\.items) }
    /// Moving one item to the delete pile also moves the ones that look like it, and the
    /// step learns from what the user does. Not for duplicates: every copy in a group looks
    /// alike, so one click would take the whole group.
    var movesSimilar: Bool { kind != .duplicates }
}

/// Why an item is in the delete pile.
enum PileReason: Equatable {
    /// The user clicked it.
    case picked
    /// It came along with an item the user clicked.
    case similar(to: String)
    /// An extra copy in a duplicate group, put there at the start of the step.
    case extraCopy
    /// Moved by "AI picks": it looks like what this user deletes.
    case aiPick
}

/// Why an item is on the Kept shelf.
enum KeepReason: Equatable {
    /// The user swiped it right (or Option-clicked, or pressed K).
    case picked
    /// It came along with an item the user kept.
    case similar(to: String)
}

/// What happened in a finished step.
struct StepOutcome: Identifiable {
    let kind: StepKind
    let removedCount: Int
    let freedBytes: Int64
    let keptCount: Int
    let failedCount: Int
    var skipped: Bool { removedCount == 0 }
    var id: StepKind { kind }
}

/// The last move into the pile, so the UI can say "plus 3 similar" and offer Undo.
struct MoveEvent: Equatable {
    let itemID: String
    var similarIDs: [String] = []
    var stillLooking = true
    /// Kept rather than moved to the delete pile.
    var toKept = false
    let stamp = UUID()
}

/// State of one guided cleanup. In each step, items start on the left ("to sort"); the user
/// moves what should go into the delete pile on the right and deletes the pile when sure.
/// Whatever is still on the left when the step ends is kept.
@MainActor
@Observable
final class CleanupSession {
    let steps: [CleanupStep]
    let taste: TasteModel
    private(set) var stepIndex = 0
    private(set) var isFinished = false
    private(set) var outcomes: [StepOutcome] = []

    // The current step.
    private(set) var pile: [String: PileReason] = [:]
    /// Newest first; similar items follow the item that brought them.
    private(set) var pileOrder: [String] = []
    /// What the user decided to keep in this step. Out of the grid, and taught to the classifier.
    private(set) var kept: [String: KeepReason] = [:]
    private(set) var keptOrder: [String] = []
    /// Taps into the pile and keeps in this step, for the "swipe right to keep" reminder.
    private(set) var stepTaps = 0
    private(set) var stepKeeps = 0
    /// Keeping can pull a wider circle than deleting: a wrong match only stays on the device.
    static let keepWidening: Float = 0.08
    private(set) var removed: Set<String> = []
    private(set) var isDeleting = false
    private(set) var lastMove: MoveEvent?
    /// Chance each item on the left is junk, from the classifier.
    private(set) var scores: [String: Float] = [:]
    /// What's been learned so far, for the "learning" line in the UI.
    private(set) var classifier: JunkClassifier?
    /// From this confidence up, an item counts as an AI pick.
    static let aiPickConfidence: Float = 0.85
    /// Order of the left side, most likely junk first. Changes only at calm moments (after a
    /// delete, when studying ends, or when asked) so tiles don't jump while the user clicks.
    private(set) var leftRank: [String: Int] = [:]
    private(set) var studied = 0
    private(set) var studyTotal = 0
    private var stepFreed: Int64 = 0
    private var stepRemoved = 0
    private var stepFailed = 0

    /// How a file is removed. Moves it to the Trash; tests swap in something harmless.
    @ObservationIgnored var trashFile: (URL) throws -> Void = { url in
        try FileManager.default.trashItem(at: url, resultingItemURL: nil)
    }

    @ObservationIgnored private var sizes: [String: Int64] = [:]
    /// Every item by id, built once: looking items up must not mean walking the whole step.
    @ObservationIgnored private var itemsByID: [String: MediaItem] = [:]
    /// Each section's items in ranked order, worked out once per ranking rather than on
    /// every redraw. Empty while unranked.
    @ObservationIgnored private var rankedSections: [String: [MediaItem]] = [:]
    /// When the study progress was last shown, so it updates a few times a second, not
    /// after every handful of pictures.
    @ObservationIgnored private var lastStudyUpdate = ContinuousClock.now
    @ObservationIgnored private var traits: [String: ImageTraits] = [:]
    @ObservationIgnored private var studyTask: Task<Void, Never>?
    @ObservationIgnored private var rescoreTask: Task<Void, Never>?
    @ObservationIgnored private let duplicateExtras: Set<String>
    @ObservationIgnored private let keepSamples: [FeatureVector]

    init(result: ScanResult, taste: TasteModel? = nil) {
        var steps: [CleanupStep] = []

        let forwarded = result.forwardedGroups.map {
            StepSection(id: $0.source.id, title: $0.source.rawValue, detail: $0.source.detail, items: $0.items)
        }
        if !forwarded.isEmpty { steps.append(CleanupStep(kind: .forwarded, sections: forwarded)) }

        // Best copy first in each group.
        let duplicates = result.duplicateGroups.map {
            StepSection(id: $0.id.uuidString, title: "\($0.all.count) copies", detail: nil, items: $0.all)
        }
        if !duplicates.isEmpty { steps.append(CleanupStep(kind: .duplicates, sections: duplicates)) }

        if !result.screenshots.isEmpty {
            steps.append(CleanupStep(kind: .screenshots, sections: [
                StepSection(id: "screenshots", title: "All screenshots", detail: nil, items: result.screenshots),
            ]))
        }

        self.steps = steps
        self.taste = taste ?? .onDevice()
        sizes = result.sizes
        for step in steps {
            for item in step.items { itemsByID[item.id] = item }
        }
        duplicateExtras = Set(result.duplicateGroups.flatMap { $0.others.map(\.id) })
        keepSamples = result.keepSamples
        isFinished = steps.isEmpty
        enterStep()
    }

    var currentStep: CleanupStep? {
        isFinished || !steps.indices.contains(stepIndex) ? nil : steps[stepIndex]
    }

    var freedSoFar: Int64 { outcomes.reduce(stepFreed) { $0 + $1.freedBytes } }

    // MARK: What's where

    func size(of item: MediaItem) -> Int64 {
        if let size = sizes[item.id] { return size }
        let size = item.bytes()
        sizes[item.id] = size
        return size
    }

    func bytes(of items: [MediaItem]) -> Int64 { items.reduce(0) { $0 + size(of: $1) } }
    func pileReason(for item: MediaItem) -> PileReason? { pile[item.id] }
    func isInPile(_ item: MediaItem) -> Bool { pile[item.id] != nil }

    /// Items still to sort in a section, most likely junk first once ranked.
    func left(in section: StepSection) -> [MediaItem] {
        (rankedSections[section.id] ?? section.items)
            .filter { pile[$0.id] == nil && kept[$0.id] == nil && !removed.contains($0.id) }
    }

    func left(in step: CleanupStep) -> [MediaItem] { step.sections.flatMap { left(in: $0) } }

    func pileItems(in step: CleanupStep) -> [MediaItem] { pileOrder.compactMap { itemsByID[$0] } }

    func keptItems(in step: CleanupStep) -> [MediaItem] { keptOrder.compactMap { itemsByID[$0] } }

    /// Sets the order of the left side and works out each section's ranked list once.
    /// Items not ranked (not studied yet) keep their place, after the ranked ones.
    private func setRanking(_ ranking: [String: Int]) {
        leftRank = ranking
        guard !ranking.isEmpty, let step = currentStep else {
            rankedSections = [:]
            return
        }
        var sections: [String: [MediaItem]] = [:]
        for section in step.sections {
            sections[section.id] = section.items.enumerated()
                .sorted { (ranking[$0.element.id] ?? Int.max, $0.offset) < (ranking[$1.element.id] ?? Int.max, $1.offset) }
                .map(\.element)
        }
        rankedSections = sections
    }

    func keepReason(for item: MediaItem) -> KeepReason? { kept[item.id] }
    func isKept(_ item: MediaItem) -> Bool { kept[item.id] != nil }

    /// Duplicate groups where every copy is in the pile.
    func groupsLosingEveryCopy(in step: CleanupStep) -> Int {
        guard step.kind == .duplicates else { return 0 }
        return step.sections.filter { section in
            section.items.allSatisfy { pile[$0.id] != nil || removed.contains($0.id) }
                && section.items.contains { pile[$0.id] != nil }
        }.count
    }

    // MARK: Moving

    /// Moves an item into the delete pile and, where the step allows, everything that looks
    /// like it. Returns the task looking for similar items, so callers (and tests) can wait.
    @discardableResult
    func moveToPile(_ item: MediaItem, in step: CleanupStep) -> Task<Void, Never>? {
        guard pile[item.id] == nil, !removed.contains(item.id) else { return nil }
        // From the Kept shelf: the user changed their mind about this one only.
        let wasKept = kept.removeValue(forKey: item.id) != nil
        if wasKept { keptOrder.removeAll { $0 == item.id } }
        pile[item.id] = .picked
        pileOrder.insert(item.id, at: 0)
        guard !wasKept else {
            lastMove = nil
            scheduleRescore()
            return nil
        }
        stepTaps += 1
        lastMove = MoveEvent(itemID: item.id, stillLooking: step.movesSimilar)
        guard step.movesSimilar else { return nil }
        return Task { await pullSimilar(to: item, in: step, toKept: false) }
    }

    /// Keeps an item and the ones that look like it (a slightly wider circle than for
    /// deleting). They leave the grid, go on the Kept shelf, and teach the classifier.
    @discardableResult
    func keep(_ item: MediaItem, in step: CleanupStep) -> Task<Void, Never>? {
        guard kept[item.id] == nil, !removed.contains(item.id) else { return nil }
        // From the delete pile: a correction, learned like putting it back.
        let wasInPile = pile[item.id] != nil
        if wasInPile { returnToLeft(item, in: step) }
        kept[item.id] = .picked
        keptOrder.insert(item.id, at: 0)
        guard !wasInPile else {
            lastMove = nil
            return nil
        }
        stepKeeps += 1
        lastMove = MoveEvent(itemID: item.id, stillLooking: step.movesSimilar, toKept: true)
        guard step.movesSimilar else { scheduleRescore(); return nil }
        return Task { await pullSimilar(to: item, in: step, toKept: true) }
    }

    /// Takes an item off the Kept shelf and puts it back in the grid to decide later.
    func unkeep(_ item: MediaItem) {
        guard kept.removeValue(forKey: item.id) != nil else { return }
        keptOrder.removeAll { $0 == item.id }
        if lastMove?.itemID == item.id { lastMove = nil }
        lastMove?.similarIDs.removeAll { $0 == item.id }
        scheduleRescore()
    }

    /// Puts an item from the pile back on the left. Only that item: whatever came along with
    /// it stays. LumiSieve learns from it.
    func returnToLeft(_ item: MediaItem, in step: CleanupStep) {
        guard let reason = pile.removeValue(forKey: item.id) else { return }
        pileOrder.removeAll { $0 == item.id }
        if lastMove?.itemID == item.id { lastMove = nil }
        lastMove?.similarIDs.removeAll { $0 == item.id }
        guard step.movesSimilar else { return }
        if case .similar(let sourceID) = reason {
            taste.similarWasWrong(for: step.kind, text: isTextPair(item.id, sourceID))
        }
        if let traits = traits[item.id] {
            taste.record(traits, junk: false, kind: step.kind)
            taste.save()
        }
        scheduleRescore()
    }

    func toggle(_ item: MediaItem, in step: CleanupStep) {
        if isInPile(item) { returnToLeft(item, in: step) } else { moveToPile(item, in: step) }
    }

    func undoLastMove() {
        guard let event = lastMove else { return }
        if event.toKept {
            if kept[event.itemID] == .picked { kept[event.itemID] = nil; stepKeeps -= 1 }
            for id in event.similarIDs where kept[id] == .similar(to: event.itemID) { kept[id] = nil }
            keptOrder.removeAll { kept[$0] == nil }
        } else {
            if pile[event.itemID] == .picked { pile[event.itemID] = nil }
            for id in event.similarIDs where pile[id] == .similar(to: event.itemID) { pile[id] = nil }
            pileOrder.removeAll { pile[$0] == nil }
        }
        lastMove = nil
        scheduleRescore()
    }

    func dismissMoveEvent(_ stamp: UUID) {
        if lastMove?.stamp == stamp { lastMove = nil }
    }

    func moveAllToPile(in step: CleanupStep) {
        for item in left(in: step) {
            pile[item.id] = .picked
            pileOrder.append(item.id)
        }
        lastMove = nil
    }

    func returnAllToLeft(in step: CleanupStep) {
        pile = [:]
        pileOrder = []
        lastMove = nil
        scheduleRescore()
    }

    // MARK: Similar items and AI picks

    private func pullSimilar(to item: MediaItem, in step: CleanupStep, toKept: Bool) async {
        defer { if lastMove?.itemID == item.id { lastMove?.stillLooking = false } }
        guard let source = await traits(for: item) else { return }
        if toKept { guard kept[item.id] == .picked else { return } } else { guard pile[item.id] == .picked else { return } }

        var added: [String] = []
        for other in step.items where pile[other.id] == nil && kept[other.id] == nil && !removed.contains(other.id) {
            guard let candidate = traits[other.id] else { continue }
            var threshold = taste.similarThreshold(for: step.kind, between: source, and: candidate)
            if toKept { threshold += Self.keepWidening }
            if vectorDistance(source.vector, candidate.vector) < threshold {
                if toKept { kept[other.id] = .similar(to: item.id) } else { pile[other.id] = .similar(to: item.id) }
                added.append(other.id)
            }
        }
        func insert(into order: inout [String]) {
            if let at = order.firstIndex(of: item.id) {
                order.insert(contentsOf: added, at: at + 1)
            } else {
                order.insert(contentsOf: added, at: 0)
            }
        }
        if toKept { insert(into: &keptOrder) } else { insert(into: &pileOrder) }
        if lastMove?.itemID == item.id { lastMove?.similarIDs = added }
        scheduleRescore()
    }

    private func traits(for item: MediaItem) async -> ImageTraits? {
        if let known = traits[item.id] { return known }
        guard let image = await item.scanImage(), let found = imageTraits(for: image) else { return nil }
        traits[item.id] = found
        return found
    }

    private func isTextPair(_ a: String, _ b: String) -> Bool {
        traits[a]?.isTextGraphic == true && traits[b]?.isTextGraphic == true
    }

    /// Whether an item looks like a text graphic, once studied.
    func isTextGraphic(_ item: MediaItem) -> Bool { traits[item.id]?.isTextGraphic == true }

    /// Items on the left that look like what this user deletes and unlike what they keep.
    func aiPicks(in step: CleanupStep) -> [MediaItem] {
        guard step.movesSimilar else { return [] }
        return left(in: step).filter { isAIPick($0, in: step) }
    }

    func isAIPick(_ item: MediaItem, in step: CleanupStep) -> Bool {
        guard step.movesSimilar, let score = scores[item.id] else { return false }
        return score >= Self.aiPickConfidence
    }

    func moveAIPicks(in step: CleanupStep) {
        let picks = aiPicks(in: step)
        for item in picks {
            pile[item.id] = .aiPick
        }
        pileOrder.insert(contentsOf: picks.map(\.id), at: 0)
        lastMove = nil
        scheduleRescore()
    }

    /// Re-orders the left side, most likely junk first.
    func sortByLikelyJunk() {
        Task { await rescore(resort: true) }
    }

    /// Studies every item in the step in the background: works out feature vectors so that
    /// clicks find similar items at once and the left side can be ranked.
    func prepare(_ step: CleanupStep) {
        guard step.movesSimilar, studyTask == nil else { return }
        let items = step.items
        studyTotal = items.count
        studied = items.filter { traits[$0.id] != nil }.count
        studyTask = Task {
            let pending = items.filter { traits[$0.id] == nil }
            var studiedSoFar = studied
            for start in stride(from: 0, to: pending.count, by: 8) {
                if Task.isCancelled { return }
                let batch = pending[start..<min(start + 8, pending.count)]
                await withTaskGroup(of: (String, ImageTraits?).self) { group in
                    for item in batch {
                        group.addTask {
                            guard let image = await item.scanImage() else { return (item.id, nil) }
                            return (item.id, await onVisionQueue(within: 10) { imageTraits(for: image) })
                        }
                    }
                    for await (id, found) in group {
                        if let found { traits[id] = found }
                    }
                }
                studiedSoFar = min(studyTotal, studiedSoFar + batch.count)
                // Redraw the progress a few times a second, not after every 8 pictures:
                // each update redraws the step, which is slow with thousands of pictures.
                if ContinuousClock.now - lastStudyUpdate > .milliseconds(500) || studiedSoFar == studyTotal {
                    studied = studiedSoFar
                    lastStudyUpdate = .now
                }
                #if DEBUG
                if studiedSoFar % 400 < 8 { logMemory("Studying \(studiedSoFar)/\(studyTotal)") }
                #endif
            }
            studied = studiedSoFar
            await rescore(resort: true)
        }
    }

    /// The study task, so tests can wait for it.
    var studyCompletion: Task<Void, Never>? { studyTask }

    private func scheduleRescore() {
        rescoreTask?.cancel()
        rescoreTask = Task {
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            await rescore(resort: false)
        }
    }

    /// Retrains the junk classifier on everything known (what was deleted before, what's in
    /// the pile now, what was put back, and a spread of the user's camera photos) and scores
    /// every item on the left.
    func rescore(resort: Bool) async {
        guard let step = currentStep, step.movesSimilar else { return }
        let kind = step.kind
        let inPile = pileOrder.filter { id in
            if case .aiPick = pile[id] { return false }  // don't learn from its own guesses
            return true
        }.prefix(1500).compactMap { traits[$0] }

        let junk = taste.features(for: kind, junk: true)
            + inPile.map { JunkClassifier.features($0.vector, text: $0.isTextGraphic) }
        // What the user explicitly kept counts more than camera photos they never looked at.
        let keptNow = keptOrder.prefix(1500).compactMap { traits[$0] }
            .map { (features: JunkClassifier.features($0.vector, text: $0.isTextGraphic), weight: Float(3)) }
        let keep = taste.features(for: kind, junk: false).map { (features: $0, weight: Float(3)) } + keptNow
            + keepSamples.map { (features: JunkClassifier.features($0, text: false), weight: Float(1)) }

        let candidates = left(in: step).compactMap { item in traits[item.id].map { (item.id, $0) } }
        let candidateTraits = candidates.map(\.1)
        let trained = await Task.detached(priority: .userInitiated) { () -> (JunkClassifier, [Float])? in
            guard let model = JunkClassifier.train(junk: junk, keep: keep) else { return nil }
            let rows = candidateTraits.map { JunkClassifier.features($0.vector, text: $0.isTextGraphic) }
            return (model, model.probabilities(rows))
        }.value
        guard currentStep?.kind == kind else { return }

        guard let (model, probabilities) = trained else {
            classifier = nil
            scores = [:]
            if resort { setRanking([:]) }
            return
        }
        classifier = model
        scores = Dictionary(uniqueKeysWithValues: zip(candidates.map(\.0), probabilities))
        if resort {
            let ranked = candidates.map(\.0).sorted { scores[$0]! > scores[$1]! }
            setRanking(Dictionary(uniqueKeysWithValues: ranked.enumerated().map { ($1, $0) }))
        }
    }

    // MARK: Deleting and moving on

    /// Deletes everything in the pile: files go to the Trash, Photos items to Recently
    /// Deleted. Both can be recovered for a while. The step carries on.
    func deletePile() async {
        guard let step = currentStep else { return }
        await delete(pileItems(in: step), in: step)
    }

    /// Deletes the copies marked Delete in one duplicate group, leaving the other groups as
    /// they are.
    func deleteCopies(in section: StepSection) async {
        guard let step = currentStep else { return }
        await delete(section.items.filter { pile[$0.id] != nil && !removed.contains($0.id) }, in: step)
    }

    private func delete(_ targets: [MediaItem], in step: CleanupStep) async {
        guard !targets.isEmpty, !isDeleting else { return }
        isDeleting = true
        defer { isDeleting = false }

        var done = Set<String>()
        let assets = targets.compactMap(\.asset)
        if !assets.isEmpty {
            do {
                // The system asks the user to confirm deleting from Photos.
                try await PHPhotoLibrary.shared().performChanges {
                    PHAssetChangeRequest.deleteAssets(assets as NSArray)
                }
                done.formUnion(targets.filter(\.isFromLibrary).map(\.id))
            } catch {
                // Declined or failed: those photos stay in the pile.
            }
        }
        for item in targets {
            guard let url = item.fileURL else { continue }
            if (try? trashFile(url)) != nil { done.insert(item.id) }
        }

        let deleted = targets.filter { done.contains($0.id) }
        stepFreed += bytes(of: deleted)
        stepRemoved += deleted.count
        stepFailed = targets.count - deleted.count

        if step.movesSimilar {
            learn(fromDeleted: deleted, kind: step.kind)
        }
        for item in deleted {
            removed.insert(item.id)
            pile[item.id] = nil
        }
        pileOrder.removeAll { pile[$0] == nil }
        lastMove = nil
        await rescore(resort: true)
    }

    private func learn(fromDeleted deleted: [MediaItem], kind: StepKind) {
        var similar = (picture: 0, text: 0)
        for item in deleted {
            guard case .similar(let sourceID) = pile[item.id] else { continue }
            if isTextPair(item.id, sourceID) { similar.text += 1 } else { similar.picture += 1 }
        }
        taste.similarWasRight(for: kind, count: similar.picture)
        taste.similarWasRight(for: kind, text: true, count: similar.text)
        // What the user clicked teaches the most; then what came along with it.
        let ordered = deleted.filter { pile[$0.id] == .picked } + deleted.filter { pile[$0.id] != .picked }
        for item in ordered.prefix(300) {
            if let found = traits[item.id] { taste.record(found, junk: true, kind: kind) }
        }
        taste.save()
    }

    /// Ends the step. Everything not deleted is kept, including anything left in the pile.
    func finishStep() {
        guard let step = currentStep else { return }
        outcomes.append(StepOutcome(
            kind: step.kind,
            removedCount: stepRemoved,
            freedBytes: stepFreed,
            keptCount: step.items.count - stepRemoved,
            failedCount: stepFailed
        ))
        if step.movesSimilar && !keptOrder.isEmpty {
            // What the user kept teaches "keep" next time: their own picks first.
            let ordered = keptOrder.filter { kept[$0] == .picked } + keptOrder.filter { kept[$0] != .picked }
            for id in ordered.prefix(300) {
                if let found = traits[id] { taste.record(found, junk: false, kind: step.kind) }
            }
            taste.save()
        }
        studyTask?.cancel()
        studyTask = nil
        rescoreTask?.cancel()
        if stepIndex + 1 < steps.count {
            stepIndex += 1
            enterStep()
        } else {
            isFinished = true
        }
    }

    private func enterStep() {
        pile = [:]
        pileOrder = []
        kept = [:]
        keptOrder = []
        stepTaps = 0
        stepKeeps = 0
        lastMove = nil
        scores = [:]
        classifier = nil
        setRanking([:])
        studied = 0
        studyTotal = 0
        stepFreed = 0
        stepRemoved = 0
        stepFailed = 0
        guard let step = currentStep else { return }
        if step.kind == .duplicates {
            for item in step.items where duplicateExtras.contains(item.id) {
                pile[item.id] = .extraCopy
                pileOrder.append(item.id)
            }
        }
    }
}
