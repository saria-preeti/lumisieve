import Foundation

/// What LumiSieve learns while the user sorts. It teaches the taste model (kept between
/// sessions) from deletes, put-backs and keeps; retrains the junk classifier; scores what's
/// still undecided; and decides which pictures are AI picks and in what order to show them.
@MainActor
@Observable
final class StepLearner {
    /// From this confidence up, a picture counts as an AI pick.
    static let aiPickConfidence: Float = 0.85

    let taste: TasteModel
    /// Chance each undecided picture is junk, from the classifier.
    private(set) var scores: [String: Float] = [:]
    /// What's been learned so far, for the "learning" line in the UI.
    private(set) var classifier: JunkClassifier?
    /// Order of the undecided pictures, most likely junk first. Changes only at calm moments
    /// (after a delete, when studying ends, or when asked) so tiles don't jump while the user
    /// taps.
    private(set) var rank: [String: Int] = [:]

    /// Examples of what the user keeps: a spread of their own camera photos.
    @ObservationIgnored private let keepSamples: [FeatureVector]
    /// Each section's pictures in ranked order, worked out once per ranking rather than on
    /// every redraw.
    @ObservationIgnored private var rankedSections: [String: [MediaItem]] = [:]

    init(taste: TasteModel, keepSamples: [FeatureVector]) {
        self.taste = taste
        self.keepSamples = keepSamples
    }

    func isAIPick(_ id: String) -> Bool { (scores[id] ?? 0) >= Self.aiPickConfidence }

    /// A section's pictures, most likely junk first once ranked.
    func ordered(_ section: StepSection) -> [MediaItem] { rankedSections[section.id] ?? section.items }

    /// Forgets the current step's scores and order, at the start of a new step.
    func reset() {
        scores = [:]
        classifier = nil
        setRanking([:], sections: [])
    }

    // MARK: Retraining

    /// What the classifier learns from in the current step, besides the taste model.
    struct Evidence {
        /// In the delete pile because of the user, not because of the AI's own guesses.
        var junk: [ImageTraits]
        /// What the user kept in this step.
        var kept: [ImageTraits]
        /// Undecided pictures to score.
        var candidates: [(id: String, traits: ImageTraits)]
    }

    /// Retrains the classifier on everything known and scores the candidates. With `resort`,
    /// also re-orders them. `isCurrent` says whether the step is still the one shown once
    /// training (in the background) is done.
    func retrain(kind: StepKind, evidence: Evidence, sections: [StepSection], resort: Bool,
                 isCurrent: () -> Bool) async {
        let junk = taste.features(for: kind, junk: true)
            + evidence.junk.map { JunkClassifier.features($0.vector, text: $0.isTextGraphic) }
        // What the user explicitly kept counts more than camera photos they never looked at.
        let keep = taste.features(for: kind, junk: false).map { (features: $0, weight: Float(3)) }
            + evidence.kept.map { (features: JunkClassifier.features($0.vector, text: $0.isTextGraphic), weight: Float(3)) }
            + keepSamples.map { (features: JunkClassifier.features($0, text: false), weight: Float(1)) }
        let candidateTraits = evidence.candidates.map(\.traits)
        let trained = await Task.detached(priority: .userInitiated) { () -> (JunkClassifier, [Float])? in
            guard let model = JunkClassifier.train(junk: junk, keep: keep) else { return nil }
            let rows = candidateTraits.map { JunkClassifier.features($0.vector, text: $0.isTextGraphic) }
            return (model, model.probabilities(rows))
        }.value
        guard isCurrent() else { return }

        guard let (model, probabilities) = trained else {
            classifier = nil
            scores = [:]
            if resort { setRanking([:], sections: sections) }
            return
        }
        classifier = model
        let ids = evidence.candidates.map(\.id)
        scores = Dictionary(uniqueKeysWithValues: zip(ids, probabilities))
        if resort {
            let ranked = ids.sorted { scores[$0]! > scores[$1]! }
            setRanking(Dictionary(uniqueKeysWithValues: ranked.enumerated().map { ($1, $0) }), sections: sections)
        }
    }

    /// Pictures not ranked (not studied yet) keep their place, after the ranked ones.
    private func setRanking(_ ranking: [String: Int], sections: [StepSection]) {
        rank = ranking
        guard !ranking.isEmpty else {
            rankedSections = [:]
            return
        }
        var ordered: [String: [MediaItem]] = [:]
        for section in sections {
            ordered[section.id] = section.items.enumerated()
                .sorted { (ranking[$0.element.id] ?? Int.max, $0.offset) < (ranking[$1.element.id] ?? Int.max, $1.offset) }
                .map(\.element)
        }
        rankedSections = ordered
    }

    // MARK: Teaching the taste model

    /// The user put a picture back from the delete pile. If it had come along with another,
    /// the circle of "similar" was too wide.
    func learnPutBack(_ traits: ImageTraits?, kind: StepKind, cameAlongAsText: Bool?) {
        if let text = cameAlongAsText { taste.similarWasWrong(for: kind, text: text) }
        if let traits {
            taste.record(traits, junk: false, kind: kind)
            taste.save()
        }
    }

    /// The user deleted pictures. What came along and was deleted too means "similar" was
    /// right; the pictures themselves are examples of junk, the user's own picks first.
    func learnDeleted(picked: [ImageTraits], others: [ImageTraits], similarPictures: Int, similarTexts: Int,
                      kind: StepKind) {
        taste.similarWasRight(for: kind, count: similarPictures)
        taste.similarWasRight(for: kind, text: true, count: similarTexts)
        for traits in (picked + others).prefix(300) {
            taste.record(traits, junk: true, kind: kind)
        }
        taste.save()
    }

    /// The step ended: what the user kept teaches "keep" next time, their own picks first.
    func learnKept(_ traits: [ImageTraits], kind: StepKind) {
        guard !traits.isEmpty else { return }
        for found in traits.prefix(300) {
            taste.record(found, junk: false, kind: kind)
        }
        taste.save()
    }
}
