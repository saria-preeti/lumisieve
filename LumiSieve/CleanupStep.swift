import Foundation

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
