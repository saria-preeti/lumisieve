import CoreText
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import LumiSieve

/// The guided flow's rules: step order, the delete pile, moving similar items along,
/// undo, what "Delete All" removes, and learning from the user across sessions.
@MainActor
final class CleanupSessionTests: XCTestCase {
    private static var root: URL?

    override class func tearDown() {
        if let root { try? FileManager.default.removeItem(at: root) }
        root = nil
        super.tearDown()
    }

    /// Sample files, made once for all tests here.
    private func item(_ name: String) async throws -> MediaItem {
        if Self.root == nil {
            let root = FileManager.default.temporaryDirectory
                .appendingPathComponent("LumiSieveSessionTests-\(UUID().uuidString)", isDirectory: true)
            try await Fixtures.make(in: root)
            Self.root = root
        }
        let url = Self.root!.appendingPathComponent("Downloads").appendingPathComponent(name)
        let item = await MediaItem.fromFile(url, folder: "Downloads")
        return try XCTUnwrap(item, name)
    }

    private func items(_ names: [String]) async throws -> [MediaItem] {
        var result: [MediaItem] = []
        for name in names { result.append(try await item(name)) }
        return result
    }

    private let tripNames = ["trip/trip-full.jpg", "trip/trip-copy1.jpg", "trip/trip-copy2.jpg",
                             "trip/trip-copy3.jpg", "trip/trip-copy4.jpg"]

    /// A session with all three steps: forwarded (meme, sticker), one duplicate group
    /// (the trip shots) and screenshots (trip shots mixed with different photos, to test
    /// moving similar items). Learning stays in memory unless a model is passed.
    private func makeSession(taste: TasteModel? = nil, keepSamples: [FeatureVector] = []) async throws -> CleanupSession {
        let trip = try await items(tripNames)
        var result = ScanResult()
        result.forwardedGroups = [
            ForwardedGroup(source: .savedImage, items: try await items(["meme.jpg", "sticker.png"]), bytes: 0),
        ]
        result.duplicateGroups = [
            DuplicateGroup(keep: trip[0], others: Array(trip.dropFirst()), reclaimableBytes: 0),
        ]
        result.screenshots = trip + (try await items(["distinct-0.jpg", "distinct-1.jpg", "distinct-2.jpg"]))
        result.keepSamples = keepSamples
        let session = CleanupSession(result: result, taste: taste ?? TasteModel(url: nil))
        session.trashFile = { _ in }
        return session
    }

    private func name(_ item: MediaItem) -> String { item.fileURL!.lastPathComponent }
    private func names(_ items: [MediaItem]) -> [String] { items.map(name) }

    /// Moves on to the given step, keeping everything in the steps before it.
    private func goTo(_ kind: StepKind, in session: CleanupSession) throws -> CleanupStep {
        while session.currentStep?.kind != kind {
            XCTAssertNotNil(session.currentStep, "never reached \(kind)")
            session.finishStep()
        }
        return try XCTUnwrap(session.currentStep)
    }

    // MARK: Steps

    func testForwardedComesFirstThenDuplicatesThenScreenshots() async throws {
        let session = try await makeSession()
        XCTAssertEqual(session.steps.map(\.kind), [.forwarded, .duplicates, .screenshots])
        XCTAssertEqual(session.currentStep?.kind, .forwarded)
    }

    func testEmptyResultFinishesImmediately() {
        let session = CleanupSession(result: ScanResult(), taste: TasteModel(url: nil))
        XCTAssertTrue(session.steps.isEmpty)
        XCTAssertTrue(session.isFinished)
        XCTAssertNil(session.currentStep)
    }

    func testEverythingStartsOnTheLeftAndThePileIsEmpty() async throws {
        let session = try await makeSession()
        let forwarded = try XCTUnwrap(session.currentStep)
        XCTAssertEqual(session.undecided(in: forwarded).count, 2)
        XCTAssertTrue(session.pileItems(in: forwarded).isEmpty)
    }

    func testDuplicatesStartWithExtraCopiesInThePile() async throws {
        let session = try await makeSession()
        let duplicates = try goTo(.duplicates, in: session)
        XCTAssertEqual(names(session.undecided(in: duplicates)), ["trip-full.jpg"])
        XCTAssertEqual(Set(names(session.pileItems(in: duplicates))),
                       ["trip-copy1.jpg", "trip-copy2.jpg", "trip-copy3.jpg", "trip-copy4.jpg"])
        XCTAssertEqual(session.pileReason(for: duplicates.items[1]), .extraCopy)
        XCTAssertEqual(session.groupsLosingEveryCopy(in: duplicates), 0)
    }

    // MARK: Moving between the sides

    func testMovingToThePileAndBack() async throws {
        let session = try await makeSession()
        let forwarded = try XCTUnwrap(session.currentStep)
        let meme = forwarded.items[0]

        await session.moveToPile(meme, in: forwarded)?.value
        XCTAssertEqual(session.pileReason(for: meme), .picked)
        XCTAssertEqual(names(session.undecided(in: forwarded)), ["sticker.png"])
        XCTAssertEqual(names(session.pileItems(in: forwarded)), ["meme.jpg"])

        session.putBack(meme, in: forwarded)
        XCTAssertNil(session.pileReason(for: meme))
        XCTAssertEqual(session.undecided(in: forwarded).count, 2)
    }

    func testMovingInDuplicatesTakesOnlyThatCopy() async throws {
        let session = try await makeSession()
        let duplicates = try goTo(.duplicates, in: session)
        let copy = duplicates.items[2]
        session.putBack(copy, in: duplicates)
        XCTAssertNil(session.moveToPile(copy, in: duplicates), "no similar search in duplicates")
        XCTAssertEqual(session.pileItems(in: duplicates).count, 4)
    }

    func testMovingTheBestCopyWarnsThatTheGroupLosesEveryCopy() async throws {
        let session = try await makeSession()
        let duplicates = try goTo(.duplicates, in: session)
        session.moveToPile(duplicates.items[0], in: duplicates)
        XCTAssertEqual(session.groupsLosingEveryCopy(in: duplicates), 1)
    }

    func testMoveAllAndPutAllBack() async throws {
        let session = try await makeSession()
        let forwarded = try XCTUnwrap(session.currentStep)
        session.moveAllToPile(in: forwarded)
        XCTAssertTrue(session.undecided(in: forwarded).isEmpty)
        session.putAllBack(in: forwarded)
        XCTAssertEqual(session.undecided(in: forwarded).count, 2)
    }

    // MARK: Keeping

    func testKeepingTakesItOutOfTheGridOntoTheShelf() async throws {
        let session = try await makeSession()
        let forwarded = try XCTUnwrap(session.currentStep)
        let meme = forwarded.items[0]

        await session.keep(meme, in: forwarded)?.value
        XCTAssertEqual(session.keepReason(for: meme), .picked)
        XCTAssertEqual(names(session.undecided(in: forwarded)), ["sticker.png"])
        XCTAssertEqual(names(session.keptItems(in: forwarded)), ["meme.jpg"])
        XCTAssertEqual(session.lastMove?.toKept, true)
        XCTAssertEqual(session.stepKeeps, 1)

        session.unkeep(meme)
        XCTAssertFalse(session.isKept(meme))
        XCTAssertEqual(session.undecided(in: forwarded).count, 2)
    }

    func testKeepingFromThePileAndDeletingFromTheShelfMoveOnlyThatOne() async throws {
        let session = try await makeSession()
        let forwarded = try XCTUnwrap(session.currentStep)
        let meme = forwarded.items[0]

        await session.moveToPile(meme, in: forwarded)?.value
        XCTAssertNil(session.keep(meme, in: forwarded), "a correction doesn't pull in others")
        XCTAssertTrue(session.isKept(meme))
        XCTAssertFalse(session.isInPile(meme))

        XCTAssertNil(session.moveToPile(meme, in: forwarded))
        XCTAssertTrue(session.isInPile(meme))
        XCTAssertFalse(session.isKept(meme))
        XCTAssertEqual(session.pileItems(in: forwarded).count, 1)
        XCTAssertEqual(session.stepTaps, 1, "only taps from the grid count")
    }

    func testKeptItemsAreNotDeletedAndAreKeptAtTheEnd() async throws {
        let session = try await makeSession()
        var trashed: [String] = []
        session.trashFile = { trashed.append($0.lastPathComponent) }
        let forwarded = try XCTUnwrap(session.currentStep)
        await session.keep(forwarded.items[0], in: forwarded)?.value
        session.moveAllToPile(in: forwarded)
        await session.deletePile()
        XCTAssertEqual(trashed, ["sticker.png"])
        session.finishStep()
        XCTAssertEqual(session.outcomes.first?.keptCount, 1)
    }

    // MARK: Similar items and learning (needs Vision)

    private func skipOnSimulator() throws {
        #if targetEnvironment(simulator)
        throw XCTSkip("Vision image feature prints don't work in the iOS Simulator; run on a Mac or a device.")
        #endif
    }

    func testMovingOneAlsoMovesSimilarOnes() async throws {
        try skipOnSimulator()
        let session = try await makeSession()
        let screenshots = try goTo(.screenshots, in: session)
        session.prepare(screenshots)
        await session.studyCompletion?.value
        let full = screenshots.items[0]

        await session.moveToPile(full, in: screenshots)?.value

        let similar = screenshots.items.filter { session.pileReason(for: $0) == .similar(to: full.id) }
        XCTAssertEqual(Set(names(similar)), ["trip-copy1.jpg", "trip-copy2.jpg", "trip-copy3.jpg", "trip-copy4.jpg"])
        XCTAssertEqual(Set(names(session.undecided(in: screenshots))), ["distinct-0.jpg", "distinct-1.jpg", "distinct-2.jpg"])
        XCTAssertEqual(names(session.pileItems(in: screenshots)).first, "trip-full.jpg", "the clicked item leads its group")
        XCTAssertEqual(session.lastMove?.similarIDs.count, 4)
        XCTAssertEqual(session.lastMove?.stillLooking, false)
    }

    func testSimilarOnesAreFoundEvenBeforeStudyingFinishes() async throws {
        try skipOnSimulator()
        let session = try await makeSession()
        let screenshots = try goTo(.screenshots, in: session)
        // No prepare(): only the clicked item gets a vector, so nothing else can match yet.
        await session.moveToPile(screenshots.items[0], in: screenshots)?.value
        XCTAssertEqual(session.pileItems(in: screenshots).count, 1)
    }

    func testPuttingBackASimilarOneOnlyReturnsThatOneAndNarrowsSimilar() async throws {
        try skipOnSimulator()
        let taste = TasteModel(url: nil)
        let session = try await makeSession(taste: taste)
        let screenshots = try goTo(.screenshots, in: session)
        session.prepare(screenshots)
        await session.studyCompletion?.value
        await session.moveToPile(screenshots.items[0], in: screenshots)?.value

        let copy = try XCTUnwrap(screenshots.items.first { session.pileReason(for: $0) == .similar(to: screenshots.items[0].id) })
        session.putBack(copy, in: screenshots)

        XCTAssertFalse(session.isInPile(copy))
        XCTAssertEqual(session.pileItems(in: screenshots).count, 4)
        XCTAssertLessThan(taste.similarThreshold(for: .screenshots), TasteModel.defaultThreshold)
        XCTAssertEqual(taste.count(for: .screenshots, junk: false), 1, "putting back teaches 'keep'")
    }

    func testUndoTakesBackTheMoveAndItsSimilarOnes() async throws {
        try skipOnSimulator()
        let session = try await makeSession()
        let screenshots = try goTo(.screenshots, in: session)
        session.prepare(screenshots)
        await session.studyCompletion?.value
        await session.moveToPile(screenshots.items[0], in: screenshots)?.value

        session.undoLastMove()
        XCTAssertTrue(session.pileItems(in: screenshots).isEmpty)
        XCTAssertNil(session.lastMove)
    }

    /// The sample "different" photos are only ~0.51 from the trip shots (real unrelated photos
    /// are 0.9+), so narrow "like it" enough that keeping's wider circle leaves them out.
    private func narrowedTaste() -> TasteModel {
        let taste = TasteModel(url: nil)
        for _ in 0..<5 { taste.similarWasWrong(for: .screenshots) }
        return taste
    }

    func testKeepingAlsoKeepsOnesLikeItAndUndoTakesThemBack() async throws {
        try skipOnSimulator()
        let session = try await makeSession(taste: narrowedTaste())
        let screenshots = try goTo(.screenshots, in: session)
        session.prepare(screenshots)
        await session.studyCompletion?.value
        let full = screenshots.items[0]

        await session.keep(full, in: screenshots)?.value
        let similar = screenshots.items.filter { session.keepReason(for: $0) == .similar(to: full.id) }
        XCTAssertEqual(Set(names(similar)), ["trip-copy1.jpg", "trip-copy2.jpg", "trip-copy3.jpg", "trip-copy4.jpg"])
        XCTAssertEqual(Set(names(session.undecided(in: screenshots))), ["distinct-0.jpg", "distinct-1.jpg", "distinct-2.jpg"])

        // Tapping something like a kept item doesn't pull kept items into the pile.
        await session.moveToPile(screenshots.items[5], in: screenshots)?.value
        XCTAssertTrue(screenshots.items.prefix(5).allSatisfy { session.isKept($0) })

        session.undoLastMove()  // the tap
        session.lastMove.map { _ in XCTFail("undo clears the event") }
        await session.keep(screenshots.items[6], in: screenshots)?.value
        session.undoLastMove()
        XCTAssertFalse(session.isKept(screenshots.items[6]))
    }

    func testWhatWasKeptTeachesKeepForNextTime() async throws {
        try skipOnSimulator()
        let taste = narrowedTaste()
        let session = try await makeSession(taste: taste)
        let screenshots = try goTo(.screenshots, in: session)
        session.prepare(screenshots)
        await session.studyCompletion?.value
        await session.keep(screenshots.items[0], in: screenshots)?.value
        XCTAssertEqual(taste.count(for: .screenshots, junk: false), 0, "learned when the step ends")
        session.finishStep()
        XCTAssertEqual(taste.count(for: .screenshots, junk: false), 5)
    }

    func testWhatWasDeletedBecomesAnAIPickNextTime() async throws {
        try skipOnSimulator()
        let taste = TasteModel(url: nil)

        // First session: delete the trip shots from screenshots.
        let first = try await makeSession(taste: taste)
        let screenshots = try goTo(.screenshots, in: first)
        first.prepare(screenshots)
        await first.studyCompletion?.value
        await first.moveToPile(screenshots.items[0], in: screenshots)?.value
        await first.deletePile()
        XCTAssertEqual(taste.count(for: .screenshots, junk: true), 5)

        // Second session, same files: those are now suggested; the different photos aren't.
        // The camera photos the scan samples are the "keep" side.
        let camera = try await vectors(["distinct-0.jpg", "distinct-1.jpg", "distinct-2.jpg"])
        let second = try await makeSession(taste: taste, keepSamples: camera)
        let again = try goTo(.screenshots, in: second)
        second.prepare(again)
        await second.studyCompletion?.value
        let picks = Set(names(second.aiPicks(in: again)))
        XCTAssertEqual(picks, ["trip-full.jpg", "trip-copy1.jpg", "trip-copy2.jpg", "trip-copy3.jpg", "trip-copy4.jpg"])
        XCTAssertEqual(names(second.undecided(in: again)).prefix(5).allSatisfy { $0.hasPrefix("trip-") }, true,
                       "likely junk is sorted first")

        second.moveAIPicks(in: again)
        XCTAssertEqual(second.pileItems(in: again).count, 5)
        XCTAssertEqual(second.pileReason(for: again.items[0]), .aiPick)
    }

    func testTasteIsSavedAndLoaded() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("taste-\(UUID().uuidString).plist")
        defer { try? FileManager.default.removeItem(at: url) }
        let taste = TasteModel(url: url)
        taste.record([1, 0, 0], junk: true, kind: .forwarded)
        taste.record([0, 1, 0], junk: false, kind: .forwarded)
        taste.similarWasWrong(for: .forwarded)
        await taste.save()?.value

        let loaded = TasteModel(url: url)
        XCTAssertEqual(loaded.vectors(for: .forwarded, junk: true), [[1, 0, 0]])
        XCTAssertEqual(loaded.vectors(for: .forwarded, junk: false), [[0, 1, 0]])
        XCTAssertEqual(loaded.similarThreshold(for: .forwarded), TasteModel.defaultThreshold - 0.01, accuracy: 0.0001)
        XCTAssertEqual(loaded.similarThreshold(for: .forwarded, text: true), TasteModel.defaultTextThreshold, "text graphics adjust separately")
        XCTAssertEqual(loaded.count(for: .screenshots, junk: true), 0, "steps learn separately")
    }

    func testTasteKeepsOnlyTheNewestExamplesAndBoundsSimilar() {
        let taste = TasteModel(url: nil)
        for index in 0..<(TasteModel.cap + 10) {
            taste.record([Float(index)], junk: true, kind: .screenshots)
        }
        XCTAssertEqual(taste.count(for: .screenshots, junk: true), TasteModel.cap)
        XCTAssertEqual(taste.vectors(for: .screenshots, junk: true, limit: 1), [[Float(TasteModel.cap + 9)]])

        for _ in 0..<100 { taste.similarWasWrong(for: .screenshots) }
        XCTAssertEqual(taste.similarThreshold(for: .screenshots), TasteModel.thresholdRange.lowerBound)
    }

    func testNearestDistancesMatchesOneByOne() {
        var random = SeededRandom(seed: 7)
        func unit(_ dim: Int) -> FeatureVector {
            let raw = (0..<dim).map { _ in Float(random.next() % 1000) / 500 - 1 }
            let length = raw.map { $0 * $0 }.reduce(0, +).squareRoot()
            return raw.map { $0 / length }
        }
        let rows = (0..<700).map { _ in unit(64) }  // more than one chunk
        let set = (0..<30).map { _ in unit(64) }
        let fast = nearestDistances(from: rows, to: set)
        for (index, row) in rows.enumerated() {
            let slow = set.map { vectorDistance(row, $0) }.min()!
            XCTAssertEqual(fast[index], slow, accuracy: 0.001)
        }
        XCTAssertTrue(nearestDistances(from: rows, to: []).allSatisfy { $0 == .infinity })
    }

    private func vectors(_ names: [String]) async throws -> [FeatureVector] {
        var result: [FeatureVector] = []
        for item in try await items(names) {
            let image = await item.scanImage()
            result.append(try XCTUnwrap(image.flatMap(featureVector(for:))))
        }
        return result
    }

    func testClassifierSeparatesTwoKindsAndGeneralises() {
        // Two made-up kinds of picture: vectors around two different directions.
        var random = SeededRandom(seed: 11)
        func noisy(around centre: [Float]) -> FeatureVector {
            let raw = centre.map { $0 + Float(random.next() % 1000) / 1000 - 0.5 }
            let length = raw.map { $0 * $0 }.reduce(0, +).squareRoot()
            return raw.map { $0 / length }
        }
        let junkCentre = (0..<64).map { Float($0 % 2) }
        let keepCentre = (0..<64).map { Float(($0 + 1) % 2) }
        let junk = (0..<5).map { _ in JunkClassifier.features(noisy(around: junkCentre), text: true) }
        let keep = (0..<40).map { _ in (features: JunkClassifier.features(noisy(around: keepCentre), text: false), weight: Float(1)) }

        let model = try! XCTUnwrap(JunkClassifier.train(junk: junk, keep: keep))
        let unseenJunk = (0..<20).map { _ in JunkClassifier.features(noisy(around: junkCentre), text: true) }
        let unseenKeep = (0..<20).map { _ in JunkClassifier.features(noisy(around: keepCentre), text: false) }
        XCTAssertTrue(model.probabilities(unseenJunk).allSatisfy { $0 > StepLearner.aiPickConfidence })
        XCTAssertTrue(model.probabilities(unseenKeep).allSatisfy { $0 < 0.5 })
        XCTAssertNil(JunkClassifier.train(junk: Array(junk.prefix(1)), keep: keep), "needs a couple of examples")
    }

    // MARK: Text graphics (needs Vision)

    func testAQuoteItHasNeverSeenIsPickedAfterDeletingOthers() async throws {
        try skipOnSimulator()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("LumiSieveQuotes-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        var quotes: [ImageTraits] = []
        for url in try Self.makeTextGraphics(in: folder) {
            let item = await MediaItem.fromFile(url, folder: "Downloads")
            let image = await item?.scanImage()
            quotes.append(try XCTUnwrap(image.flatMap(imageTraits(for:))))
        }
        let camera = try await vectors(["trip/trip-full.jpg", "distinct-0.jpg", "distinct-1.jpg"])
        let heldOutPhoto = try await vectors(["distinct-2.jpg"])[0]

        let model = try XCTUnwrap(JunkClassifier.train(
            junk: quotes.prefix(3).map { JunkClassifier.features($0.vector, text: $0.isTextGraphic) },
            keep: camera.map { (features: JunkClassifier.features($0, text: false), weight: 1) }
        ))
        let p = model.probabilities([
            JunkClassifier.features(quotes[3].vector, text: quotes[3].isTextGraphic),
            JunkClassifier.features(heldOutPhoto, text: false),
        ])
        XCTAssertGreaterThan(p[0], StepLearner.aiPickConfidence, "the unseen quote")
        XCTAssertLessThan(p[1], 0.5, "the unseen photo")
    }


    /// Forwarded "good morning" style pictures: bold Hindi lines on different backgrounds.
    private static func makeTextGraphics(in folder: URL) throws -> [URL] {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let designs: [(name: String, lines: [String], background: [CGFloat], second: [CGFloat], ink: [CGFloat])] = [
            ("quote-black.jpg", ["समय दिखाई नहीं देता", "पर बहुत कुछ दिखा", "जाता है"], [0, 0, 0], [0, 0, 0], [1, 1, 1]),
            ("quote-orange.jpg", ["रिश्ता बहुत गहरा हो", "या न हो पर", "भरोसा होना चाहिए"], [1, 0.55, 0], [1, 0.9, 0.2], [0.8, 0, 0]),
            ("quote-white.jpg", ["मां बाप हमें शहजादों", "की तरह पालते हैं", "हम उन्हें बादशाहों", "की तरह रखें"], [1, 1, 1], [1, 1, 1], [0, 0, 0]),
            ("quote-green.jpg", ["गुज़ारिश है आप से", "इस रिश्ते को यूं ही", "बनाये रखना", "धन्यवाद"], [0.1, 0.6, 0.2], [0.45, 0.3, 0.1], [1, 1, 1]),
        ]
        return try designs.map { design in
            let side = 800
            let space = CGColorSpaceCreateDeviceRGB()
            let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                                    space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            let colors = [CGColor(colorSpace: space, components: design.background + [1])!,
                          CGColor(colorSpace: space, components: design.second + [1])!]
            let gradient = CGGradient(colorsSpace: space, colors: colors as CFArray, locations: nil)!
            context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 0, y: side), options: [])
            let font = CTFontCreateWithName("Helvetica-Bold" as CFString, 56, nil)
            let ink = CGColor(colorSpace: space, components: design.ink + [1])!
            for (index, text) in design.lines.enumerated() {
                let attributed = NSAttributedString(string: text, attributes: [
                    NSAttributedString.Key(kCTFontAttributeName as String): font,
                    NSAttributedString.Key(kCTForegroundColorAttributeName as String): ink,
                ])
                let line = CTLineCreateWithAttributedString(attributed)
                let width = CTLineGetTypographicBounds(line, nil, nil, nil)
                context.textPosition = CGPoint(x: (Double(side) - width) / 2, y: Double(side) * 0.8 - Double(index) * 90)
                CTLineDraw(line, context)
            }
            let url = folder.appendingPathComponent(design.name)
            let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
            CGImageDestinationAddImage(destination, context.makeImage()!, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
            XCTAssertTrue(CGImageDestinationFinalize(destination))
            return url
        }
    }

    func testMovingATextGraphicAlsoMovesOtherTextGraphicsButNotPhotos() async throws {
        try skipOnSimulator()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("LumiSieveQuotes-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        var quotes: [MediaItem] = []
        for url in try Self.makeTextGraphics(in: folder) {
            let quote = await MediaItem.fromFile(url, folder: "Downloads")
            quotes.append(try XCTUnwrap(quote))
        }
        let photos = try await items(["trip/trip-full.jpg", "distinct-0.jpg", "distinct-1.jpg", "distinct-2.jpg"])

        var result = ScanResult()
        result.forwardedGroups = [ForwardedGroup(source: .savedImage, items: quotes + photos, bytes: 0)]
        // Narrow "like it" for ordinary pictures, so only the text-graphic rule can pull the
        // quotes together.
        let taste = TasteModel(url: nil)
        for _ in 0..<10 { taste.similarWasWrong(for: .forwarded) }
        let session = CleanupSession(result: result, taste: taste)
        let step = try XCTUnwrap(session.currentStep)
        session.prepare(step)
        await session.studyCompletion?.value
        XCTAssertTrue(quotes.allSatisfy { session.isTextGraphic($0) }, "Vision should find the Hindi text lines")
        XCTAssertFalse(photos.contains { session.isTextGraphic($0) })

        await session.moveToPile(quotes[0], in: step)?.value

        XCTAssertEqual(Set(names(session.pileItems(in: step))), Set(names(quotes)))
        XCTAssertEqual(Set(names(session.undecided(in: step))), Set(names(photos)))
    }

    // MARK: Deleting and moving on

    func testDeleteAllRemovesOnlyThePileAndTheStepCarriesOn() async throws {
        let session = try await makeSession()
        var trashed: [String] = []
        session.trashFile = { trashed.append($0.lastPathComponent) }

        let forwarded = try XCTUnwrap(session.currentStep)
        let sticker = forwarded.items[1]
        await session.moveToPile(sticker, in: forwarded)?.value
        await session.deletePile()

        XCTAssertEqual(trashed, ["sticker.png"])
        XCTAssertEqual(session.freedSoFar, session.size(of: sticker))
        XCTAssertEqual(session.currentStep?.kind, .forwarded, "deleting doesn't end the step")
        XCTAssertTrue(session.pileItems(in: forwarded).isEmpty)
        XCTAssertEqual(names(session.undecided(in: forwarded)), ["meme.jpg"])

        session.finishStep()
        let outcome = try XCTUnwrap(session.outcomes.first)
        XCTAssertEqual(outcome.kind, .forwarded)
        XCTAssertEqual(outcome.removedCount, 1)
        XCTAssertEqual(outcome.keptCount, 1)
        XCTAssertEqual(outcome.freedBytes, session.size(of: sticker))
        XCTAssertEqual(session.freedSoFar, session.size(of: sticker))
        XCTAssertEqual(session.currentStep?.kind, .duplicates)
    }

    func testFailedDeleteIsNotCountedAndStaysInThePile() async throws {
        let session = try await makeSession()
        session.trashFile = { _ in throw CocoaError(.fileWriteNoPermission) }
        let forwarded = try XCTUnwrap(session.currentStep)
        session.moveAllToPile(in: forwarded)
        await session.deletePile()

        XCTAssertEqual(session.freedSoFar, 0)
        XCTAssertEqual(session.pileItems(in: forwarded).count, 2)
        session.finishStep()
        XCTAssertEqual(session.outcomes.first?.failedCount, 2)
        XCTAssertEqual(session.outcomes.first?.removedCount, 0)
    }

    func testNextStepKeepsWhatIsLeftIncludingAnUndeletedPile() async throws {
        let session = try await makeSession()
        var trashed = 0
        session.trashFile = { _ in trashed += 1 }

        session.finishStep()  // forwarded
        session.finishStep()  // duplicates: extra copies were in the pile but not deleted
        session.finishStep()  // screenshots

        XCTAssertEqual(trashed, 0)
        XCTAssertTrue(session.isFinished)
        XCTAssertEqual(session.outcomes.map(\.skipped), [true, true, true])
        XCTAssertEqual(session.freedSoFar, 0)
    }
}
