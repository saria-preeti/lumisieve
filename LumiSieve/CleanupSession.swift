import Foundation

/// State of one guided cleanup: which step is shown, and in it, what's still undecided, what's
/// in the delete pile and what's kept. Whatever is still undecided when a step ends is kept.
///
/// The other jobs live in their own types: `PictureStudy` works out what pictures look like,
/// `StepLearner` learns from what the user does and ranks, and `MediaRemover` deletes.
@MainActor
@Observable
final class CleanupSession {
    let steps: [CleanupStep]
    private(set) var stepIndex = 0
    private(set) var isFinished = false
    private(set) var outcomes: [StepOutcome] = []

    // The current step.
    private(set) var pile: [String: PileReason] = [:]
    /// Newest first; similar items follow the item that brought them.
    private(set) var pileOrder: [String] = []
    /// What the user decided to keep in this step. Out of the grid, and taught to the learner.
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
    private var stepFreed: Int64 = 0
    private var stepRemoved = 0
    private var stepFailed = 0

    let study = PictureStudy()
    let learner: StepLearner

    @ObservationIgnored private var remover = MediaRemover()
    @ObservationIgnored private var sizes: [String: Int64] = [:]
    /// Every item by id, built once: looking items up must not mean walking the whole step.
    @ObservationIgnored private var itemsByID: [String: MediaItem] = [:]
    @ObservationIgnored private var rescoreTask: Task<Void, Never>?
    @ObservationIgnored private let duplicateExtras: Set<String>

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
        learner = StepLearner(taste: taste ?? .onDevice(), keepSamples: result.keepSamples)
        sizes = result.sizes
        for step in steps {
            for item in step.items { itemsByID[item.id] = item }
        }
        duplicateExtras = Set(result.duplicateGroups.flatMap { $0.others.map(\.id) })
        isFinished = steps.isEmpty
        enterStep()
    }

    var currentStep: CleanupStep? {
        isFinished || !steps.indices.contains(stepIndex) ? nil : steps[stepIndex]
    }

    var freedSoFar: Int64 { outcomes.reduce(stepFreed) { $0 + $1.freedBytes } }

    /// How a file is removed; tests swap in something harmless.
    var trashFile: (URL) throws -> Void {
        get { remover.trashFile }
        set { remover.trashFile = newValue }
    }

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
    func keepReason(for item: MediaItem) -> KeepReason? { kept[item.id] }
    func isKept(_ item: MediaItem) -> Bool { kept[item.id] != nil }

    private func isUndecided(_ id: String) -> Bool {
        pile[id] == nil && kept[id] == nil && !removed.contains(id)
    }

    /// Items still to decide in a section, most likely junk first once ranked.
    func undecided(in section: StepSection) -> [MediaItem] {
        learner.ordered(section).filter { isUndecided($0.id) }
    }

    func undecided(in step: CleanupStep) -> [MediaItem] { step.sections.flatMap { undecided(in: $0) } }

    func pileItems(in step: CleanupStep) -> [MediaItem] { pileOrder.compactMap { itemsByID[$0] } }

    func keptItems(in step: CleanupStep) -> [MediaItem] { keptOrder.compactMap { itemsByID[$0] } }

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
        // From the Kept pile: the user changed their mind about this one only.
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
    /// deleting). They leave the grid, go into the Kept pile, and teach the learner.
    @discardableResult
    func keep(_ item: MediaItem, in step: CleanupStep) -> Task<Void, Never>? {
        guard kept[item.id] == nil, !removed.contains(item.id) else { return nil }
        // From the delete pile: a correction, learned like putting it back.
        let wasInPile = pile[item.id] != nil
        if wasInPile { putBack(item, in: step) }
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

    /// Takes an item out of the Kept pile and puts it back in the grid to decide later.
    func unkeep(_ item: MediaItem) {
        guard kept.removeValue(forKey: item.id) != nil else { return }
        keptOrder.removeAll { $0 == item.id }
        if lastMove?.itemID == item.id { lastMove = nil }
        lastMove?.similarIDs.removeAll { $0 == item.id }
        scheduleRescore()
    }

    /// Puts an item from the pile back among the undecided. Only that item: whatever came
    /// along with it stays. LumiSieve learns from it.
    func putBack(_ item: MediaItem, in step: CleanupStep) {
        guard let reason = pile.removeValue(forKey: item.id) else { return }
        pileOrder.removeAll { $0 == item.id }
        if lastMove?.itemID == item.id { lastMove = nil }
        lastMove?.similarIDs.removeAll { $0 == item.id }
        guard step.movesSimilar else { return }
        var cameAlongAsText: Bool?
        if case .similar(let sourceID) = reason { cameAlongAsText = study.isTextPair(item.id, sourceID) }
        learner.learnPutBack(study[item.id], kind: step.kind, cameAlongAsText: cameAlongAsText)
        scheduleRescore()
    }

    func toggle(_ item: MediaItem, in step: CleanupStep) {
        if isInPile(item) { putBack(item, in: step) } else { moveToPile(item, in: step) }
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
        for item in undecided(in: step) {
            pile[item.id] = .picked
            pileOrder.append(item.id)
        }
        lastMove = nil
    }

    func putAllBack(in step: CleanupStep) {
        pile = [:]
        pileOrder = []
        lastMove = nil
        scheduleRescore()
    }

    // MARK: Similar items and AI picks

    private func pullSimilar(to item: MediaItem, in step: CleanupStep, toKept: Bool) async {
        defer { if lastMove?.itemID == item.id { lastMove?.stillLooking = false } }
        guard let source = await study.traits(for: item) else { return }
        if toKept { guard kept[item.id] == .picked else { return } } else { guard pile[item.id] == .picked else { return } }

        var added: [String] = []
        for other in step.items where isUndecided(other.id) {
            guard let candidate = study[other.id] else { continue }
            var threshold = learner.taste.similarThreshold(for: step.kind, between: source, and: candidate)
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

    /// Whether an item looks like a text graphic, once studied.
    func isTextGraphic(_ item: MediaItem) -> Bool { study.isTextGraphic(item.id) }

    /// Items still undecided that look like what this user deletes and unlike what they keep.
    func aiPicks(in step: CleanupStep) -> [MediaItem] {
        guard step.movesSimilar else { return [] }
        return undecided(in: step).filter { learner.isAIPick($0.id) }
    }

    func isAIPick(_ item: MediaItem, in step: CleanupStep) -> Bool {
        step.movesSimilar && learner.isAIPick(item.id)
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

    // MARK: Studying and learning

    var studied: Int { study.studied }
    var studyTotal: Int { study.total }
    /// The study task, so tests can wait for it.
    var studyCompletion: Task<Void, Never>? { study.task }
    var classifier: JunkClassifier? { learner.classifier }

    /// Studies every item in the step in the background, so taps find similar items at once,
    /// then ranks the undecided ones.
    func prepare(_ step: CleanupStep) {
        guard step.movesSimilar else { return }
        study.start(step.items) { [weak self] in await self?.rescore(resort: true) }
    }

    /// Re-orders the undecided items, most likely junk first.
    func sortByLikelyJunk() {
        Task { await rescore(resort: true) }
    }

    private func scheduleRescore() {
        rescoreTask?.cancel()
        rescoreTask = Task {
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            await rescore(resort: false)
        }
    }

    private func rescore(resort: Bool) async {
        guard let step = currentStep, step.movesSimilar else { return }
        let evidence = StepLearner.Evidence(
            // Not what "AI picks" put there: it mustn't learn from its own guesses.
            junk: pileOrder.filter { pile[$0] != .aiPick }.prefix(1500).compactMap { study[$0] },
            kept: keptOrder.prefix(1500).compactMap { study[$0] },
            candidates: undecided(in: step).compactMap { item in study[item.id].map { (item.id, $0) } }
        )
        let kind = step.kind
        await learner.retrain(kind: kind, evidence: evidence, sections: step.sections, resort: resort) {
            currentStep?.kind == kind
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

        let done = await remover.remove(targets)
        let deleted = targets.filter { done.contains($0.id) }
        stepFreed += bytes(of: deleted)
        stepRemoved += deleted.count
        stepFailed = targets.count - deleted.count

        if step.movesSimilar { learn(fromDeleted: deleted, kind: step.kind) }
        for item in deleted {
            removed.insert(item.id)
            pile[item.id] = nil
        }
        pileOrder.removeAll { pile[$0] == nil }
        lastMove = nil
        await rescore(resort: true)
    }

    private func learn(fromDeleted deleted: [MediaItem], kind: StepKind) {
        var similar = (pictures: 0, texts: 0)
        for item in deleted {
            guard case .similar(let sourceID) = pile[item.id] else { continue }
            if study.isTextPair(item.id, sourceID) { similar.texts += 1 } else { similar.pictures += 1 }
        }
        learner.learnDeleted(
            picked: deleted.filter { pile[$0.id] == .picked }.compactMap { study[$0.id] },
            others: deleted.filter { pile[$0.id] != .picked }.compactMap { study[$0.id] },
            similarPictures: similar.pictures, similarTexts: similar.texts, kind: kind
        )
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
        if step.movesSimilar {
            let ordered = keptOrder.filter { kept[$0] == .picked } + keptOrder.filter { kept[$0] != .picked }
            learner.learnKept(ordered.compactMap { study[$0] }, kind: step.kind)
        }
        study.stop()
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
        learner.reset()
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
