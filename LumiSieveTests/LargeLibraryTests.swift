import XCTest
@testable import LumiSieve

/// Real libraries hold tens of thousands of pictures. Everything a tap or a redraw does must
/// stay quick at that size, or the screen freezes while the user sorts.
@MainActor
final class LargeLibraryTests: XCTestCase {
    private let count = 20_000

    private func makeLargeSession() -> (CleanupSession, CleanupStep) {
        let items = (0..<count).map { MediaItem(testID: "pic-\($0)", bytes: 50_000) }
        var result = ScanResult()
        let half = count / 2
        result.forwardedGroups = [
            ForwardedGroup(source: .whatsApp, items: Array(items[..<half]), bytes: 0),
            ForwardedGroup(source: .savedImage, items: Array(items[half...]), bytes: 0),
        ]
        let session = CleanupSession(result: result, taste: TasteModel(url: nil))
        session.trashFile = { _ in }
        return (session, session.currentStep!)
    }

    /// Milliseconds `work` takes, on average over `runs`.
    private func time(_ runs: Int = 10, _ work: () -> Void) -> Double {
        let start = ContinuousClock.now
        for _ in 0..<runs { work() }
        let elapsed = ContinuousClock.now - start
        return Double(elapsed.components.attoseconds) / 1e15 / Double(runs) + Double(elapsed.components.seconds) * 1000 / Double(runs)
    }

    func testWhatARedrawAsksForStaysQuick() {
        let (session, step) = makeLargeSession()
        for index in stride(from: 0, to: 2000, by: 2) {
            session.moveToPile(step.items[index], in: step)
        }
        // One redraw of the step asks for roughly all of this.
        let redraw = time {
            let left = session.undecided(in: step)
            _ = session.pileItems(in: step).count
            _ = session.keptItems(in: step).count
            _ = session.bytes(of: left)
            for section in step.sections { _ = session.bytes(of: session.undecided(in: section)) }
            _ = session.aiPicks(in: step).count
        }
        print("LargeLibrary: one redraw's questions take \(String(format: "%.1f", redraw)) ms for \(count) pictures")
        // A frame lasts 16 ms; this must leave plenty of it for drawing.
        XCTAssertLessThan(redraw, 40)
    }

    func testATapStaysQuick() {
        let (session, step) = makeLargeSession()
        var index = 0
        let tap = time(50) {
            session.moveToPile(step.items[index], in: step)
            index += 3
        }
        print("LargeLibrary: a tap takes \(String(format: "%.2f", tap)) ms for \(count) pictures")
        XCTAssertLessThan(tap, 5)
        XCTAssertEqual(session.pileItems(in: step).count, 50)
    }
}

/// Each duplicate group can be cleaned on its own.
@MainActor
final class DuplicateGroupDeleteTests: XCTestCase {
    func testDeletingOneGroupLeavesTheOthersAlone() async throws {
        let first = (0..<4).map { MediaItem(testID: "a\($0)", bytes: 1_000) }
        let second = (0..<5).map { MediaItem(testID: "b\($0)", bytes: 2_000) }
        var result = ScanResult()
        result.duplicateGroups = [
            DuplicateGroup(keep: first[0], others: Array(first.dropFirst()), reclaimableBytes: 3_000),
            DuplicateGroup(keep: second[0], others: Array(second.dropFirst()), reclaimableBytes: 8_000),
        ]
        let session = CleanupSession(result: result, taste: TasteModel(url: nil))
        var trashed: [String] = []
        session.trashFile = { trashed.append($0.deletingPathExtension().lastPathComponent) }
        let step = try XCTUnwrap(session.currentStep)
        XCTAssertEqual(step.kind, .duplicates)
        XCTAssertEqual(session.pileItems(in: step).count, 7, "extra copies start marked Delete")

        await session.deleteCopies(in: step.sections[0])

        XCTAssertEqual(Set(trashed), ["a1", "a2", "a3"])
        XCTAssertFalse(session.removed.contains("a0"), "the kept copy stays")
        XCTAssertEqual(session.pileItems(in: step).map(\.id), ["b1", "b2", "b3", "b4"], "the other group is untouched")
        XCTAssertEqual(session.freedSoFar, 3_000)
    }
}
