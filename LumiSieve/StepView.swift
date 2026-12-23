import SwiftUI
#if os(macOS)
import AppKit
#endif

/// Where an item is: still to decide, in the delete pile, or kept.
enum ItemPlace: String, Identifiable { case undecided, deletePile, kept; var id: String { rawValue } }

/// One step of the guided flow, as a sorting game. The grid holds what's still undecided.
/// Click or tap sends a picture and ones like it to the delete pile; swipe right (or
/// Option-click, or K) keeps it and ones like it. On a Mac or iPad the delete pile is a column on
/// the left and Kept a column on the right; on a phone the grid fills the screen, the left edge
/// glows red and the right edge green, and a tab on each edge pulls out that pile as a drawer.
struct StepView: View {
    let session: CleanupSession
    let step: CleanupStep
    @State private var viewing: Viewing?
    @State private var drawer: ItemPlace?
    @State private var confirmingDelete = false
    @State private var confirmingNext = false
    @State private var hovered: MediaItem?
    @State private var showCoach = false
    @State private var nudgeDone = false
    @FocusState private var focused: Bool
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver

    struct Viewing: Identifiable {
        let items: [MediaItem]
        let start: MediaItem
        var id: String { start.id }
    }

    private var isCompact: Bool { sizeClass == .compact }
    /// A phone on its side: little height, so the chrome shrinks.
    private var isShort: Bool { verticalSizeClass == .compact }
    private var undecidedItems: [MediaItem] { session.undecided(in: step) }
    private var pile: [MediaItem] { session.pileItems(in: step) }
    private var keptItems: [MediaItem] { session.keptItems(in: step) }
    private var coachKey: String { "coach.v1.\(step.kind.rawValue)" }

    var body: some View {
        Group {
            if step.kind == .duplicates {
                DuplicatesStepView(session: session, step: step, onHelp: { showCoach = true })
            } else {
                sortingBody
            }
        }
        .overlay {
            if showCoach {
                GestureCoach(kind: step.kind, samples: Array(step.items.prefix(1)), compact: isCompact) {
                    UserDefaults.standard.set(true, forKey: coachKey)
                    withAnimation { showCoach = false }
                }
                .transition(.opacity)
            }
        }
        .onAppear {
            // VoiceOver users get each picture's actions read out instead.
            if !voiceOver && !UserDefaults.standard.bool(forKey: coachKey) { showCoach = true }
        }
    }

    private var sortingBody: some View {
        VStack(spacing: 0) {
            StepHeader(session: session, step: step, remaining: undecidedItems.count, remainingLabel: "left to decide",
                       onHelp: { showCoach = true })
            Divider()
            if isCompact {
                PhoneEdges(session: session, step: step, drawer: $drawer,
                           onDelete: { drawer = nil; confirmingDelete = true }, tile: tile) {
                    undecidedGrid
                }
            } else {
                // Delete on the left, keep on the right: the way the swipes go.
                HStack(spacing: 0) {
                    PilePane(session: session, step: step, compact: false,
                             onDelete: { confirmingDelete = true }, tile: tile)
                        .frame(width: sideWidth)
                        .background(Color.red.opacity(0.04))
                    Divider()
                    undecidedGrid
                        .frame(maxWidth: .infinity)
                    Divider()
                    KeptPane(session: session, step: step, compact: false, tile: tile)
                        .frame(width: sideWidth)
                        .background(Color.green.opacity(0.04))
                }
            }
            bottomBar
        }
        .overlay(alignment: .bottom) { if drawer == nil { moveToast.padding(.bottom, 84) } }
        .sheet(item: $viewing) { viewing in
            MediaViewer(session: session, step: step, items: viewing.items, startID: viewing.start.id)
        }
        .confirmationDialog("Delete \(pile.count) items?", isPresented: $confirmingDelete, titleVisibility: .visible) {
            Button("Delete \(pile.count) Items", role: .destructive) {
                Task { await session.deletePile() }
            }
        } message: {
            Text("This frees \(session.bytes(of: pile).byteText). Photos go to Recently Deleted for 30 days and files go to the Trash, so you can still get them back.")
        }
        .confirmationDialog("Go to the next step?", isPresented: $confirmingNext, titleVisibility: .visible) {
            Button("Next Step, Keep the Pile") { session.finishStep() }
        } message: {
            Text("The \(pile.count) items in the delete pile haven't been deleted. They'll be kept.")
        }
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onAppear { focused = true }
        .onKeyPress(.space) {
            guard let hovered else { return .ignored }
            open(hovered)
            return .handled
        }
        .onKeyPress("k") {
            guard let hovered, !session.isKept(hovered) else { return .ignored }
            withAnimation(.spring(duration: 0.3)) { _ = session.keep(hovered, in: step) }
            return .handled
        }
        .task { session.prepare(step) }
    }

    #if os(macOS)
    private let sideWidth: CGFloat = 340
    #else
    private let sideWidth: CGFloat = 260
    #endif

    private func open(_ item: MediaItem) {
        let items = session.isInPile(item) ? pile : (session.isKept(item) ? keptItems : undecidedItems)
        viewing = Viewing(items: items.isEmpty ? [item] : items, start: item)
    }

    // MARK: The grid of undecided pictures

    #if os(macOS)
    private let columns = [GridItem(.adaptive(minimum: 130), spacing: 8)]
    private let hint = "Click or drag left: delete · Drag right, Option-click or K: keep · Space: view"
    private let nudgeText = "Tip: drag a picture right (or Option-click it) to keep it and ones like it."
    #else
    private let columns = [GridItem(.adaptive(minimum: 100), spacing: 4)]
    private let hint = "Tap or swipe left: delete · Swipe right: keep · Hold: look"
    private let nudgeText = "Tip: swipe a picture right to keep it and ones like it."
    #endif

    private var showNudge: Bool { !nudgeDone && session.stepTaps >= 20 && session.stepKeeps == 0 }

    private var undecidedGrid: some View {
        VStack(spacing: 0) {
            undecidedToolbar
            Divider()
            if showNudge {
                Label(nudgeText, systemImage: "hand.point.right.fill")
                    .font(.callout.weight(.medium))
                    .foregroundStyle(.green)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(.green.opacity(0.12), in: Capsule())
                    .padding(.top, 8)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .task {
                        try? await Task.sleep(for: .seconds(8))
                        withAnimation { nudgeDone = true }
                    }
            }
            if undecidedItems.isEmpty {
                ContentUnavailableView {
                    Label("All decided", systemImage: "checkmark.seal.fill")
                } description: {
                    Text(pile.isEmpty ? "Nothing left here. On to the next step." : "Delete the pile, then go to the next step.")
                }
                .frame(maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 16, pinnedViews: [.sectionHeaders]) {
                        ForEach(step.sections) { section in
                            let items = session.undecided(in: section)
                            if !items.isEmpty {
                                Section {
                                    LazyVGrid(columns: columns, spacing: columns[0].spacing) {
                                        ForEach(items) { item in
                                            tile(item, side: .undecided)
                                        }
                                    }
                                    .padding(.horizontal)
                                } header: {
                                    sectionHeader(section, count: items.count, bytes: session.bytes(of: items))
                                }
                            }
                        }
                    }
                    .padding(.bottom, 24)
                    .animation(.spring(duration: 0.3), value: session.pileOrder)
                    .animation(.spring(duration: 0.3), value: session.keptOrder)
                }
            }
        }
        .animation(.default, value: showNudge)
    }

    private var undecidedToolbar: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("To decide").font(.headline)
                if !isShort {
                    Text(hint).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                if let model = session.classifier {
                    Label("Learned from \(model.positives.formatted()) you'd delete", systemImage: "brain")
                        .font(.caption)
                        .foregroundStyle(.purple)
                        .contentTransition(.numericText())
                }
            }
            Spacer()
            if step.movesSimilar {
                if session.studyTotal > 0 && session.studied < session.studyTotal {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("Studying \(session.studied.formatted()) of \(session.studyTotal.formatted())")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                let picks = session.aiPicks(in: step)
                if !picks.isEmpty {
                    Button {
                        withAnimation(.spring(duration: 0.35)) { session.moveAIPicks(in: step) }
                    } label: {
                        Label(isCompact ? "\(picks.count)" : "Move AI picks (\(picks.count))", systemImage: "sparkles")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.purple)
                    .help("Things that look like what you delete and unlike what you keep")
                }
            }
            Menu {
                if step.movesSimilar {
                    Button("Sort by Likely Junk", systemImage: "sparkles") { session.sortByLikelyJunk() }
                }
                Button("Move All to Delete Pile", systemImage: "trash") {
                    withAnimation { session.moveAllToPile(in: step) }
                }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuIndicator(.hidden)
            .fixedSize()
        }
        .padding(.horizontal)
        .padding(.vertical, 10)
    }

    private func sectionHeader(_ section: StepSection, count: Int, bytes: Int64) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(section.title).font(.subheadline.weight(.semibold))
            if let detail = section.detail, !isCompact {
                Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            Text("\(count.formatted()) · \(bytes.byteText)")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal)
        .padding(.vertical, 6)
        .background(.bar)
    }

    // MARK: Tiles

    private func tile(_ item: MediaItem, side: ItemPlace) -> some View {
        MediaTile(
            item: item,
            side: side,
            reason: session.pileReason(for: item),
            keepReason: session.keepReason(for: item),
            isAIPick: side == .undecided && session.isAIPick(item, in: step),
            size: session.size(of: item),
            onTap: {
                withAnimation(.spring(duration: 0.3)) {
                    switch side {
                    case .undecided: session.moveToPile(item, in: step)
                    case .deletePile: session.putBack(item, in: step)
                    case .kept: session.unkeep(item)
                    }
                }
            },
            onKeep: side == .kept ? nil : { withAnimation(.spring(duration: 0.3)) { _ = session.keep(item, in: step) } },
            onDelete: side == .deletePile ? nil : { withAnimation(.spring(duration: 0.3)) { _ = session.moveToPile(item, in: step) } },
            onOpen: { open(item) },
            onHover: { inside in
                if inside { hovered = item } else if hovered?.id == item.id { hovered = nil }
            }
        )
        .transition(.scale(scale: 0.6).combined(with: .opacity))
    }

    // MARK: Bottom bar

    private var bottomBar: some View {
        HStack(spacing: 12) {
            if isCompact && !pile.isEmpty {
                Button {
                    confirmingDelete = true
                } label: {
                    Label("Delete \(pile.count.formatted())", systemImage: "trash.fill").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .controlSize(.large)
                .disabled(session.isDeleting)
            } else if isShort {
                Text("Whatever is left undecided is kept.").font(.caption).foregroundStyle(.secondary)
                Spacer()
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Whatever is left undecided is kept.")
                        .font(.subheadline)
                    Text("Delete what you're sure of. Skip the rest.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            Button {
                if pile.isEmpty { session.finishStep() } else { confirmingNext = true }
            } label: {
                Text(session.stepIndex + 1 < session.steps.count ? "Next Step" : "Finish")
                    .padding(.horizontal, 8)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(isShort ? .regular : .large)
            .keyboardShortcut(.defaultAction)
            .disabled(session.isDeleting)
        }
        .padding(.horizontal)
        .padding(.vertical, isShort ? 6 : 16)
        .background(.bar)
    }

    // MARK: Toast

    @ViewBuilder
    private var moveToast: some View {
        if let event = session.lastMove {
            HStack(spacing: 10) {
                Image(systemName: event.toKept ? "checkmark.circle.fill" : "trash.circle.fill")
                    .foregroundStyle(event.toKept ? .green : .red)
                let verb = event.toKept ? "Kept" : "Moved"
                if event.stillLooking {
                    Text("\(verb). Looking for ones like it…")
                    ProgressView().controlSize(.small)
                } else if event.similarIDs.isEmpty {
                    Text(event.toKept ? "Kept" : "Moved to the delete pile")
                } else {
                    Text("\(verb), plus \(event.similarIDs.count) like it")
                }
                Button("Undo") { withAnimation { session.undoLastMove() } }
                    .buttonStyle(.borderless)
                    .fontWeight(.semibold)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 10)
            .background(.regularMaterial, in: Capsule())
            .shadow(color: .black.opacity(0.15), radius: 12, y: 4)
            .transition(.move(edge: .bottom).combined(with: .opacity))
            .task(id: event.stillLooking) {
                guard !event.stillLooking else { return }
                try? await Task.sleep(for: .seconds(4))
                withAnimation { session.dismissMoveEvent(event.stamp) }
            }
        }
    }
}
