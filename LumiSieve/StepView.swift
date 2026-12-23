import SwiftUI
#if os(macOS)
import AppKit
#endif

/// Which side an item is on.
enum PaneSide: String, Identifiable { case toSort, pile, kept; var id: String { rawValue } }

/// One step of the guided flow, as a sorting game. The grid holds what's still undecided.
/// Click or tap sends a picture and ones like it to the delete pile; swipe right (or
/// Option-click, or K) keeps it and ones like it. On a Mac or iPad the delete pile is a column on
/// the left and Kept a column on the right; on a phone the grid fills the screen, the left edge
/// glows red and the right edge green, and a tab on each edge pulls out that pile as a drawer.
struct StepView: View {
    let session: CleanupSession
    let step: CleanupStep
    @State private var viewing: Viewing?
    @State private var drawer: PaneSide?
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
    private var toSort: [MediaItem] { session.left(in: step) }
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
            StepHeader(session: session, step: step, remaining: toSort.count, remainingLabel: "left to decide",
                       onHelp: { showCoach = true })
            Divider()
            if isCompact {
                PhoneEdges(session: session, step: step, drawer: $drawer,
                           onDelete: { drawer = nil; confirmingDelete = true }, tile: tile) {
                    sortPane
                }
            } else {
                // Delete on the left, keep on the right: the way the swipes go.
                HStack(spacing: 0) {
                    PilePane(session: session, step: step, compact: false,
                             onDelete: { confirmingDelete = true }, tile: tile)
                        .frame(width: sideWidth)
                        .background(Color.red.opacity(0.04))
                    Divider()
                    sortPane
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
        let items = session.isInPile(item) ? pile : (session.isKept(item) ? keptItems : toSort)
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

    private var sortPane: some View {
        VStack(spacing: 0) {
            sortToolbar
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
            if toSort.isEmpty {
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
                            let items = session.left(in: section)
                            if !items.isEmpty {
                                Section {
                                    LazyVGrid(columns: columns, spacing: columns[0].spacing) {
                                        ForEach(items) { item in
                                            tile(item, side: .toSort)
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

    private var sortToolbar: some View {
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

    private func tile(_ item: MediaItem, side: PaneSide) -> some View {
        MediaTile(
            item: item,
            side: side,
            reason: session.pileReason(for: item),
            keepReason: session.keepReason(for: item),
            isAIPick: side == .toSort && session.isAIPick(item, in: step),
            size: session.size(of: item),
            onTap: {
                withAnimation(.spring(duration: 0.3)) {
                    switch side {
                    case .toSort: session.moveToPile(item, in: step)
                    case .pile: session.returnToLeft(item, in: step)
                    case .kept: session.unkeep(item)
                    }
                }
            },
            onKeep: side == .kept ? nil : { withAnimation(.spring(duration: 0.3)) { _ = session.keep(item, in: step) } },
            onDelete: side == .pile ? nil : { withAnimation(.spring(duration: 0.3)) { _ = session.moveToPile(item, in: step) } },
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


/// The delete pile: a pane on Mac and iPad, a sheet on a phone.
private struct PilePane<Tile: View>: View {
    let session: CleanupSession
    let step: CleanupStep
    let compact: Bool
    let onDelete: () -> Void
    let tile: (MediaItem, PaneSide) -> Tile

    #if os(macOS)
    private let columns = [GridItem(.adaptive(minimum: 100), spacing: 6)]
    #else
    private let columns = [GridItem(.adaptive(minimum: 90), spacing: 4)]
    #endif

    var body: some View {
        let pile = session.pileItems(in: step)
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Label("Delete pile", systemImage: "trash").font(.headline).foregroundStyle(.red)
                    Text("\(pile.count.formatted()) · \(session.bytes(of: pile).byteText)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .contentTransition(.numericText())
                }
                Spacer()
                if !pile.isEmpty {
                    Button("Put All Back") { withAnimation { session.returnAllToLeft(in: step) } }
                        .buttonStyle(.borderless)
                        .font(.caption)
                }
            }
            .padding(.horizontal)
            .padding(.vertical, 10)
            Divider()

            if pile.isEmpty {
                ContentUnavailableView {
                    Label("Nothing here yet", systemImage: "tray")
                } description: {
                    Text(compact
                         ? "Tap or swipe left on pictures to move them here, with ones like them. Tap them here to put them back."
                         : "Click or drag a picture left to move it here, with ones like it. Click it here to put it back.")
                }
                .frame(maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVGrid(columns: columns, spacing: columns[0].spacing) {
                        ForEach(pile) { item in
                            tile(item, .pile)
                        }
                    }
                    .padding(10)
                    .animation(.spring(duration: 0.3), value: session.pileOrder)
                }
                // On a phone the Delete button in the bar sits right under the drawer.
                if !compact {
                Button(action: onDelete) {
                    Group {
                        if session.isDeleting {
                            ProgressView().controlSize(.small)
                        } else {
                            Label("Delete All \(pile.count.formatted()) · \(session.bytes(of: pile).byteText)", systemImage: "trash.fill")
                        }
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .controlSize(.large)
                .disabled(session.isDeleting)
                .padding()
                }
            }
        }
    }
}

/// What's been kept in this step: a pane on the right on Mac and iPad, a sheet on a phone.
private struct KeptPane<Tile: View>: View {
    let session: CleanupSession
    let step: CleanupStep
    let compact: Bool
    let tile: (MediaItem, PaneSide) -> Tile

    #if os(macOS)
    private let columns = [GridItem(.adaptive(minimum: 100), spacing: 6)]
    #else
    private let columns = [GridItem(.adaptive(minimum: 90), spacing: 4)]
    #endif

    var body: some View {
        let kept = session.keptItems(in: step)
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Label("Kept", systemImage: "checkmark.circle.fill").font(.headline).foregroundStyle(.green)
                    Text("\(kept.count.formatted()) · \(compact ? "tap" : "click") one to decide it again")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .contentTransition(.numericText())
                }
                Spacer()
            }
            .padding(.horizontal)
            .padding(.vertical, 10)
            Divider()
            if kept.isEmpty {
                ContentUnavailableView {
                    Label("Nothing kept yet", systemImage: "checkmark.circle")
                } description: {
                    Text(compact
                         ? "Swipe a picture right to keep it and ones like it."
                         : "Drag a picture right, Option-click it or press K to keep it and ones like it.")
                }
                .frame(maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVGrid(columns: columns, spacing: columns[0].spacing) {
                        ForEach(kept) { item in
                            tile(item, .kept)
                        }
                    }
                    .padding(10)
                    .animation(.spring(duration: 0.3), value: session.keptOrder)
                }
            }
        }
    }
}


// MARK: - Duplicates

/// Duplicates don't need sorting: each photo is shown as one card with all its copies side by
/// side. The best copy is marked Keep, the rest Delete. Clicking a copy switches it.
struct DuplicatesStepView: View {
    let session: CleanupSession
    let step: CleanupStep
    var onHelp: (() -> Void)?
    @State private var viewing: StepView.Viewing?
    @State private var confirmingDelete = false
    @State private var confirmingNext = false
    /// A group about to lose every copy, waiting for the user to confirm.
    @State private var confirmingGroup: StepSection?

    #if os(macOS)
    private let columns = [GridItem(.adaptive(minimum: 140), spacing: 8)]
    #else
    private let columns = [GridItem(.adaptive(minimum: 100), spacing: 4)]
    #endif

    private var toDelete: [MediaItem] { session.pileItems(in: step) }

    /// Copies still around in a group; groups down to one copy are done.
    private func remaining(_ section: StepSection) -> [MediaItem] {
        section.items.filter { !session.removed.contains($0.id) }
    }

    var body: some View {
        let groups = step.sections.filter { remaining($0).count > 1 }
        VStack(spacing: 0) {
            StepHeader(session: session, step: step, remaining: toDelete.count,
                       remainingLabel: "copies to delete", showsProgress: false, onHelp: onHelp)
            legend
            Divider()
            if groups.isEmpty {
                ContentUnavailableView("No duplicates left", systemImage: "checkmark.seal.fill",
                                       description: Text("Every photo is down to one copy."))
                    .frame(maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 14) {
                        ForEach(groups) { section in
                            groupCard(section)
                        }
                    }
                    .padding()
                }
            }
            bottomBar
        }
        .sheet(item: $viewing) { viewing in
            MediaViewer(session: session, step: step, items: viewing.items, startID: viewing.start.id)
        }
        .confirmationDialog("Delete \(toDelete.count) copies?", isPresented: $confirmingDelete, titleVisibility: .visible) {
            Button("Delete \(toDelete.count) Copies", role: .destructive) {
                Task { await session.deletePile() }
            }
        } message: {
            let lost = session.groupsLosingEveryCopy(in: step)
            Text("This frees \(session.bytes(of: toDelete).byteText). Photos go to Recently Deleted for 30 days and files go to the Trash."
                 + (lost > 0 ? " \(lost) photo\(lost == 1 ? "" : "s") would lose every copy." : ""))
        }
        .confirmationDialog("Delete every copy of this photo?",
                            isPresented: Binding(get: { confirmingGroup != nil }, set: { if !$0 { confirmingGroup = nil } }),
                            titleVisibility: .visible, presenting: confirmingGroup) { section in
            Button("Delete All \(remaining(section).count) Copies", role: .destructive) {
                Task { await session.deleteCopies(in: section) }
            }
        } message: { _ in
            Text("No copy of this photo would be left. Photos go to Recently Deleted for 30 days and files go to the Trash.")
        }
        .confirmationDialog("Go to the next step?", isPresented: $confirmingNext, titleVisibility: .visible) {
            Button("Next Step, Keep Them") { session.finishStep() }
        } message: {
            Text("\(toDelete.count) copies are marked Delete but haven't been deleted. They'll be kept.")
        }
    }

    private var legend: some View {
        HStack(spacing: 14) {
            Label("Keep", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            Label("Delete", systemImage: "trash.circle.fill").foregroundStyle(.red)
            Text("We picked the best copy of each photo to keep. Click any copy to switch it.")
                .foregroundStyle(.secondary)
            Spacer()
        }
        .font(.callout)
        .padding(.horizontal)
        .padding(.bottom, 10)
    }

    private func groupCard(_ section: StepSection) -> some View {
        let copies = remaining(section)
        let deleting = copies.filter { session.isInPile($0) }
        let keptNone = deleting.count == copies.count
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("\(copies.count) copies of the same photo").font(.headline)
                if keptNone {
                    Label("No copy kept", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.orange)
                }
                Spacer()
                if deleting.isEmpty {
                    Text("Keeping all").font(.caption).foregroundStyle(.secondary)
                } else {
                    // Delete just this group's marked copies, without touching the others.
                    Button {
                        if keptNone {
                            confirmingGroup = section
                        } else {
                            Task { await session.deleteCopies(in: section) }
                        }
                    } label: {
                        Label("Delete \(deleting.count) · \(session.bytes(of: deleting).byteText)", systemImage: "trash")
                            .font(.subheadline.weight(.semibold).monospacedDigit())
                    }
                    .buttonStyle(.bordered)
                    .tint(.red)
                    .controlSize(.small)
                    .disabled(session.isDeleting)
                    .accessibilityLabel("Delete \(deleting.count) copies from this group")
                }
            }
            LazyVGrid(columns: columns, spacing: columns[0].spacing) {
                ForEach(copies) { item in
                    CopyTile(
                        item: item,
                        deleting: session.isInPile(item),
                        isBest: item.id == section.items.first?.id,
                        size: session.size(of: item),
                        onToggle: { withAnimation(.spring(duration: 0.25)) { session.toggle(item, in: step) } },
                        onOpen: { viewing = StepView.Viewing(items: copies, start: item) }
                    )
                }
            }
        }
        .padding(12)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12))
    }

    private var bottomBar: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Copies marked Keep stay.").font(.subheadline)
                Text("\(toDelete.count.formatted()) marked Delete · \(session.bytes(of: toDelete).byteText)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if !toDelete.isEmpty {
                Button {
                    confirmingDelete = true
                } label: {
                    if session.isDeleting {
                        ProgressView().controlSize(.small).padding(.horizontal, 20)
                    } else {
                        Label("Delete \(toDelete.count.formatted()) Copies", systemImage: "trash.fill")
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .controlSize(.large)
                .disabled(session.isDeleting)
            }
            Button {
                if toDelete.isEmpty { session.finishStep() } else { confirmingNext = true }
            } label: {
                Text(session.stepIndex + 1 < session.steps.count ? "Next Step" : "Finish").padding(.horizontal, 8)
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
            .disabled(session.isDeleting)
        }
        .padding()
        .background(.bar)
    }
}

/// One copy in a duplicate group: green when kept, dimmed and red when it will be deleted.
private struct CopyTile: View {
    let item: MediaItem
    let deleting: Bool
    let isBest: Bool
    let size: Int64
    let onToggle: () -> Void
    let onOpen: () -> Void
    @State private var isHovering = false

    var body: some View {
        MediaThumbnail(item: item)
            .overlay { if deleting { Color.black.opacity(0.45) } }
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(deleting ? Color.red : .green, lineWidth: 3)
            }
            .overlay(alignment: .topLeading) {
                Label(deleting ? "Delete" : (isBest ? "Keep · best" : "Keep"),
                      systemImage: deleting ? "trash.fill" : "checkmark")
                    .font(.caption2.weight(.bold))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(deleting ? Color.red : .green, in: Capsule())
                    .foregroundStyle(.white)
                    .padding(6)
            }
            .overlay(alignment: .topTrailing) {
                if isHovering {
                    Button(action: onOpen) {
                        Image(systemName: "eye.fill")
                            .font(.caption.weight(.bold))
                            .frame(width: 24, height: 24)
                            .background(.black.opacity(0.6), in: Circle())
                            .foregroundStyle(.white)
                    }
                    .buttonStyle(.plain)
                    .padding(5)
                }
            }
            .overlay(alignment: .bottom) {
                HStack {
                    Text("\(item.pixelWidth)×\(item.pixelHeight)")
                    Spacer()
                    Text(size.byteText)
                }
                .font(.caption2.weight(.semibold).monospacedDigit())
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(.black.opacity(0.55))
                .foregroundStyle(.white)
                .clipShape(UnevenRoundedRectangle(bottomLeadingRadius: 8, bottomTrailingRadius: 8))
            }
            .contentShape(Rectangle())
            .onTapGesture(perform: onToggle)
            #if os(macOS)
            .onHover { isHovering = $0 }
            #endif
            .contextMenu {
                Button("View", systemImage: "eye", action: onOpen)
                Button(deleting ? "Keep" : "Delete", systemImage: deleting ? "checkmark" : "trash", action: onToggle)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Copy, \(item.pixelWidth) by \(item.pixelHeight)")
            .accessibilityValue(deleting ? "Will be deleted" : "Kept")
            .accessibilityAction(named: deleting ? "Keep" : "Delete", onToggle)
            .accessibilityAction(named: "View", onOpen)
    }
}

// MARK: - Shared header

struct StepHeader: View {
    let session: CleanupSession
    let step: CleanupStep
    let remaining: Int
    let remainingLabel: String
    var showsProgress = true
    var onHelp: (() -> Void)?
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    var body: some View {
        if verticalSizeClass == .compact { shortBody } else { fullBody }
    }

    private var helpButton: some View {
        Button { onHelp?() } label: {
            Image(systemName: "questionmark.circle").font(.title3)
        }
        .buttonStyle(.borderless)
        .help("Show how this step works")
        .accessibilityLabel("Show how this step works")
    }

    /// A phone on its side: one line, so the pictures get the height.
    private var shortBody: some View {
        let total = step.items.count
        return HStack(spacing: 12) {
            Label(step.kind.title, systemImage: step.kind.symbol).font(.headline)
            Text("\(session.stepIndex + 1)/\(session.steps.count)")
                .font(.caption.weight(.semibold).monospacedDigit())
                .foregroundStyle(.secondary)
            if onHelp != nil { helpButton }
            if showsProgress {
                ProgressView(value: Double(total - remaining), total: Double(max(total, 1)))
                    .tint(.green)
                Text("\(remaining.formatted()) \(remainingLabel)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .fixedSize()
            } else {
                Spacer()
            }
            Text("Freed \(session.freedSoFar.byteText)")
                .font(.subheadline.bold().monospacedDigit())
                .contentTransition(.numericText())
                .fixedSize()
        }
        .padding(.horizontal)
        .padding(.vertical, 6)
    }

    private var fullBody: some View {
        let total = step.items.count
        let isCompact = sizeClass == .compact
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Text("STEP \(session.stepIndex + 1) OF \(session.steps.count)")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        ForEach(session.steps.indices, id: \.self) { index in
                            Capsule()
                                .fill(index <= session.stepIndex ? AnyShapeStyle(.tint) : AnyShapeStyle(.quaternary))
                                .frame(width: index == session.stepIndex ? 18 : 8, height: 6)
                        }
                    }
                    HStack(spacing: 8) {
                        Label(step.kind.title, systemImage: step.kind.symbol)
                            .font(isCompact ? .title2.bold() : .title.bold())
                        if let onHelp {
                            Button(action: onHelp) {
                                Image(systemName: "questionmark.circle")
                                    .font(.title3)
                            }
                            .buttonStyle(.borderless)
                            .help("Show how this step works")
                            .accessibilityLabel("Show how this step works")
                        }
                    }
                    if !isCompact {
                        Text(step.kind.subtitle).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 4) {
                    Text("Freed so far").font(.caption).foregroundStyle(.secondary)
                    Text(session.freedSoFar.byteText)
                        .font(.title2.bold().monospacedDigit())
                        .contentTransition(.numericText())
                        .animation(.default, value: session.freedSoFar)
                }
            }
            if showsProgress {
            HStack(spacing: 10) {
                ProgressView(value: Double(total - remaining), total: Double(max(total, 1)))
                    .tint(.green)
                Text("\(remaining.formatted()) \(remainingLabel)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .fixedSize()
            }
            }
        }
        .padding()
    }
}

// MARK: - Tile

struct MediaTile: View {
    let item: MediaItem
    let side: PaneSide
    let reason: PileReason?
    let keepReason: KeepReason?
    let isAIPick: Bool
    let size: Int64
    /// Click or tap: to the pile from the grid, or back to the grid from the pile or shelf.
    let onTap: () -> Void
    /// Swipe right, Option-click or K. Nil where keeping doesn't apply.
    let onKeep: (() -> Void)?
    /// "Move to delete pile" from the menu. Nil where it doesn't apply.
    let onDelete: (() -> Void)?
    let onOpen: () -> Void
    let onHover: (Bool) -> Void
    @State private var isHovering = false
    @State private var dragX: CGFloat = 0

    /// How far a swipe must go, right to keep or left to delete.
    private let keepDistance: CGFloat = 70
    private var swipes: Bool { side == .toSort && onKeep != nil }

    var body: some View {
        MediaThumbnail(item: item)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(isAIPick ? Color.purple : .clear, lineWidth: 2.5)
            }
            .overlay(alignment: .topLeading) { chip }
            .overlay(alignment: .topTrailing) {
                #if os(macOS)
                if isHovering {
                    Button(action: onOpen) {
                        Image(systemName: item.isVideo ? "play.fill" : "eye.fill")
                            .font(.caption.weight(.bold))
                            .frame(width: 24, height: 24)
                            .background(.black.opacity(0.6), in: Circle())
                            .foregroundStyle(.white)
                    }
                    .buttonStyle(.plain)
                    .padding(5)
                    .help(item.isVideo ? "Play" : "View")
                }
                #endif
            }
            .overlay(alignment: .bottomTrailing) {
                Text(size.byteText)
                    .font(.caption2.weight(.semibold).monospacedDigit())
                    .padding(.horizontal, 4)
                    .padding(.vertical, 2)
                    .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 4))
                    .foregroundStyle(.white)
                    .padding(4)
            }
            .overlay(alignment: .bottomLeading) {
                if !item.isFromLibrary && side == .toSort {
                    Text(item.placeLabel)
                        .font(.caption2.weight(.semibold))
                        .lineLimit(1)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 2)
                        .background(.blue.opacity(0.8), in: RoundedRectangle(cornerRadius: 4))
                        .foregroundStyle(.white)
                        .padding(4)
                }
            }
            .overlay {
                // Swipe feedback: green with a check going right (keep), red with a trash going
                // left (delete). The symbol appears fully once letting go will do it.
                if dragX != 0 {
                    let keeping = dragX > 0
                    let amount = abs(dragX)
                    RoundedRectangle(cornerRadius: 8)
                        .fill((keeping ? Color.green : .red).opacity(min(0.65, Double(amount / 140))))
                        .overlay {
                            Image(systemName: keeping ? "checkmark.circle.fill" : "trash.circle.fill")
                                .font(.largeTitle)
                                .foregroundStyle(.white)
                                .scaleEffect(amount >= keepDistance ? 1.1 : 0.8)
                                .opacity(Double(min(1, amount / keepDistance)))
                        }
                }
            }
            .offset(x: dragX)
            .scaleEffect(isHovering ? 1.03 : 1)
            .animation(.spring(duration: 0.2), value: isHovering)
            .contentShape(Rectangle())
            .onTapGesture {
                #if os(macOS)
                if NSEvent.modifierFlags.contains(.option), let onKeep { onKeep(); return }
                #endif
                onTap()
            }
            .modifier(TileSwipe(enabled: swipes, swipe: swipe, onChanged: swipeChanged, onEnded: swipeEnded))
            #if os(macOS)
            .onHover { inside in
                isHovering = inside
                onHover(inside)
            }
            .contextMenu { menu }
            .help(helpText)
            #else
            .contextMenu {
                menu
            } preview: {
                MediaPreview(item: item)
            }
            .sensoryFeedback(.impact(weight: .light), trigger: reason != nil)
            .sensoryFeedback(.success, trigger: abs(dragX) >= keepDistance)
            #endif
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(item.isVideo ? "Video" : "Photo")
            .accessibilityValue(side == .pile ? "In the delete pile" : side == .kept ? "Kept" : "Undecided")
            .accessibilityAction(named: side == .toSort ? "Move to delete pile" : "Put back", onTap)
            .accessibilityAction(named: "Keep, with ones like it") { onKeep?() }
            .accessibilityAction(named: "Open", onOpen)
    }

    /// The SwiftUI drag, used on the Mac.
    private var swipe: some Gesture {
        DragGesture(minimumDistance: 12)
            .onChanged { value in
                // Only a mostly sideways drag; anything else is scrolling.
                let dx = value.translation.width
                guard abs(dx) > abs(value.translation.height) * 1.4 else {
                    if dragX != 0 { withAnimation(.spring(duration: 0.2)) { dragX = 0 } }
                    return
                }
                swipeChanged(dx)
            }
            .onEnded { _ in swipeEnded() }
    }

    private func swipeChanged(_ dx: CGFloat) { dragX = dx }

    private func swipeEnded() {
        if dragX >= keepDistance {
            onKeep?()
            dragX = 0
        } else if dragX <= -keepDistance {
            (onDelete ?? onTap)()
            dragX = 0
        } else {
            withAnimation(.spring(duration: 0.25)) { dragX = 0 }
        }
    }

    private var helpText: String {
        switch side {
        case .toSort: "Click or drag left: delete · Drag right or Option-click: keep"
        case .pile: "Click to put back"
        case .kept: "Click to decide again"
        }
    }

    @ViewBuilder
    private var menu: some View {
        Button(item.isVideo ? "Play" : "View", systemImage: item.isVideo ? "play" : "eye", action: onOpen)
        if let onKeep {
            Button("Keep, with Ones Like It", systemImage: "checkmark.circle", action: onKeep)
        }
        if let onDelete {
            Button(side == .kept ? "Move to Delete Pile" : "Move to Delete Pile", systemImage: "trash", action: onDelete)
        }
        if side != .toSort {
            Button(side == .pile ? "Put Back" : "Decide Again", systemImage: "arrow.uturn.backward", action: onTap)
        }
    }

    @ViewBuilder
    private var chip: some View {
        if let style = chipStyle {
            Label(style.0, systemImage: style.1)
                .font(.caption2.weight(.bold))
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(style.2, in: Capsule())
                .foregroundStyle(.white)
                .padding(5)
        }
    }

    private var chipStyle: (String, String, Color)? {
        switch side {
        case .toSort:
            return isAIPick ? ("Likely junk", "sparkles", .purple) : nil
        case .kept:
            if case .similar = keepReason { return ("Similar", "square.stack", .green) }
            return nil
        case .pile:
            switch reason {
            case .similar: return ("Similar", "square.stack", .orange)
            case .extraCopy: return ("Extra copy", "square.on.square", .blue)
            case .aiPick: return ("AI pick", "sparkles", .purple)
            case .picked, nil: return nil
            }
        }
    }
}

struct MediaThumbnail: View {
    let item: MediaItem
    @State private var image: PlatformImage?

    var body: some View {
        // The square sets the size; the picture fills it and is clipped to it, so wide or
        // tall pictures can't spill over their neighbours.
        Rectangle()
            .fill(.quaternary)
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if let image {
                    Image(platform: image)
                        .resizable()
                        .scaledToFill()
                }
            }
            .overlay {
                if item.isVideo {
                    Image(systemName: "play.circle.fill")
                        .font(.title)
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, .black.opacity(0.35))
                }
            }
            .clipped()
            .task(id: item.id) {
                image = await item.thumbnail()
            }
    }
}

/// The long-press preview on iPhone and iPad: the whole picture, not cropped.
private struct MediaPreview: View {
    let item: MediaItem
    @State private var image: PlatformImage?

    var body: some View {
        Group {
            if let image {
                Image(platform: image).resizable().scaledToFit()
            } else {
                ProgressView().frame(width: 240, height: 240)
            }
        }
        .task { image = await item.fullImage(maxSide: 1200) }
    }
}

/// Phone: the grid fills the screen. The left edge glows red and the right edge green, the way
/// the swipes go, and each has a tab with a count. Tap a tab or drag it inward to slide out that
/// pile as a drawer; drag the drawer back or tap outside it to close. Only the tabs open
/// drawers, so swiping a picture near an edge still keeps or deletes it.
private struct PhoneEdges<Content: View, Tile: View>: View {
    let session: CleanupSession
    let step: CleanupStep
    @Binding var drawer: PaneSide?
    let onDelete: () -> Void
    let tile: (MediaItem, PaneSide) -> Tile
    @ViewBuilder let content: () -> Content

    @State private var drag: CGFloat = 0
    @State private var flashPile = false
    @State private var flashKept = false

    private var pileCount: Int { session.pileItems(in: step).count }
    private var keptCount: Int { session.keptItems(in: step).count }

    var body: some View {
        GeometryReader { geo in
            let width = min(geo.size.width * 0.86, 440)
            ZStack {
                content()
                    .padding(.horizontal, 4)

                edgeGlow(.red, leading: true, flash: flashPile)
                edgeGlow(.green, leading: false, flash: flashKept)

                tabButton(.pile, count: pileCount, width: width)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                tabButton(.kept, count: keptCount, width: width)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)

                if drawer != nil || drag != 0 {
                    Color.black.opacity(0.35 * openness(width))
                        .ignoresSafeArea()
                        .onTapGesture { close() }
                        .transition(.opacity)
                }
                drawerPanel(.pile, width: width)
                drawerPanel(.kept, width: width)
            }
        }
        .clipped()
        // A picture landing in a pile makes its edge flash.
        .onChange(of: pileCount) { old, new in
            guard new > old else { return }
            flashPile = true
            Task { try? await Task.sleep(for: .milliseconds(380)); flashPile = false }
        }
        .onChange(of: keptCount) { old, new in
            guard new > old else { return }
            flashKept = true
            Task { try? await Task.sleep(for: .milliseconds(380)); flashKept = false }
        }
        .sensoryFeedback(.impact(weight: .light), trigger: drawer)
    }

    // MARK: Edges and tabs

    private func edgeGlow(_ color: Color, leading: Bool, flash: Bool) -> some View {
        HStack(spacing: 0) {
            if !leading { Spacer() }
            ZStack(alignment: leading ? .leading : .trailing) {
                LinearGradient(colors: [color.opacity(flash ? 0.55 : 0.22), color.opacity(0)],
                               startPoint: leading ? .leading : .trailing,
                               endPoint: leading ? .trailing : .leading)
                    .frame(width: flash ? 46 : 18)
                Rectangle().fill(color.opacity(flash ? 1 : 0.8)).frame(width: 3)
            }
            if leading { Spacer() }
        }
        .ignoresSafeArea(edges: .bottom)
        .allowsHitTesting(false)
        .animation(.easeOut(duration: 0.35), value: flash)
    }

    private func tabButton(_ side: PaneSide, count: Int, width: CGFloat) -> some View {
        let leading = side == .pile
        let color: Color = leading ? .red : .green
        return VStack(spacing: 4) {
            Image(systemName: leading ? "trash.fill" : "checkmark")
                .font(.subheadline.bold())
            Text(count.formatted())
                .font(.caption.bold().monospacedDigit())
                .contentTransition(.numericText())
                .minimumScaleFactor(0.6)
        }
        .foregroundStyle(.white)
        .frame(width: 36, height: 78)
        .background(color, in: UnevenRoundedRectangle(
            topLeadingRadius: leading ? 0 : 12, bottomLeadingRadius: leading ? 0 : 12,
            bottomTrailingRadius: leading ? 12 : 0, topTrailingRadius: leading ? 12 : 0))
        .shadow(color: .black.opacity(0.2), radius: 4, x: leading ? 2 : -2)
        .scaleEffect((leading ? flashPile : flashKept) ? 1.15 : 1, anchor: leading ? .leading : .trailing)
        .animation(.spring(duration: 0.3), value: count)
        .contentShape(Rectangle())
        .onTapGesture { open(side) }
        .gesture(
            DragGesture(minimumDistance: 6)
                .onChanged { value in
                    guard drawer == nil else { return }
                    let inward = leading ? value.translation.width : -value.translation.width
                    drag = (leading ? 1 : -1) * min(width, max(0, inward))
                }
                .onEnded { value in
                    let inward = leading ? value.predictedEndTranslation.width : -value.predictedEndTranslation.width
                    if inward > width * 0.3 { open(side) } else { withAnimation(.spring(duration: 0.3)) { drag = 0 } }
                }
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(leading ? "Delete pile, \(count) pictures" : "Kept, \(count) pictures")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { open(side) }
    }

    // MARK: Drawers

    /// How open the drawer is, 0 to 1, while dragging or open.
    private func openness(_ width: CGFloat) -> Double {
        if drawer != nil { return Double(1 - min(1, abs(drag) / width)) }
        return Double(min(1, abs(drag) / width))
    }

    private func drawerPanel(_ side: PaneSide, width: CGFloat) -> some View {
        let leading = side == .pile
        // Where the panel sits: fully hidden past its edge, or open, following a drag.
        let shown: CGFloat = {
            if drawer == side { return width - abs(drag) }
            if drawer == nil, (drag > 0) == leading, drag != 0 { return abs(drag) }
            return 0
        }()
        return HStack(spacing: 0) {
            if !leading { Spacer(minLength: 0) }
            Group {
                if leading {
                    PilePane(session: session, step: step, compact: true, onDelete: onDelete, tile: tile)
                } else {
                    KeptPane(session: session, step: step, compact: true, tile: tile)
                }
            }
            .frame(width: width)
            .frame(maxHeight: .infinity)
            .background(.background)
            .overlay(alignment: leading ? .trailing : .leading) {
                Rectangle().fill(leading ? Color.red : .green).frame(width: 3)
            }
            .shadow(color: .black.opacity(shown > 0 ? 0.25 : 0), radius: 12)
            .offset(x: leading ? shown - width : width - shown)
            .gesture(
                DragGesture(minimumDistance: 20)
                    .onChanged { value in
                        guard drawer == side else { return }
                        let back = leading ? -value.translation.width : value.translation.width
                        // Only a mostly sideways drag toward the edge closes; vertical scrolls the pile.
                        guard abs(value.translation.width) > abs(value.translation.height) else { return }
                        drag = max(0, back)
                    }
                    .onEnded { value in
                        guard drawer == side else { return }
                        let back = leading ? -value.predictedEndTranslation.width : value.predictedEndTranslation.width
                        if back > width * 0.35 { close() } else { withAnimation(.spring(duration: 0.3)) { drag = 0 } }
                    }
            )
            if leading { Spacer(minLength: 0) }
        }
        .allowsHitTesting(drawer == side)
        .accessibilityHidden(drawer != side)
    }

    private func open(_ side: PaneSide) {
        withAnimation(.spring(duration: 0.35, bounce: 0.15)) {
            drawer = side
            drag = 0
        }
    }

    private func close() {
        withAnimation(.spring(duration: 0.3)) {
            drawer = nil
            drag = 0
        }
    }
}

// MARK: - Swiping a tile without blocking scrolling

/// Lets a tile be swiped left or right. On iPhone and iPad a SwiftUI drag
/// on every tile fights the grid's own scrolling and can make it stick, so there it's iOS's
/// pan recogniser, which only starts when the finger moves mostly sideways and leaves every
/// other drag to the scroll view.
private struct TileSwipe<G: Gesture>: ViewModifier {
    let enabled: Bool
    let swipe: G
    let onChanged: (CGFloat) -> Void
    let onEnded: () -> Void

    func body(content: Content) -> some View {
        #if os(iOS)
        if enabled {
            content.gesture(SidewaysPan(onChanged: onChanged, onEnded: onEnded))
        } else {
            content
        }
        #else
        content.simultaneousGesture(enabled ? swipe : nil)
        #endif
    }
}

#if os(iOS)
private struct SidewaysPan: UIGestureRecognizerRepresentable {
    let onChanged: (CGFloat) -> Void
    let onEnded: () -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.delegate = context.coordinator
        return pan
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
        switch recognizer.state {
        case .began, .changed:
            onChanged(recognizer.translation(in: recognizer.view).x)
        case .ended:
            onEnded()
        case .cancelled, .failed:
            onChanged(0)
            onEnded()
        default:
            break
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        /// Start only for a mostly sideways movement; up and down belongs to scrolling.
        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard let pan = recognizer as? UIPanGestureRecognizer else { return false }
            let velocity = pan.velocity(in: pan.view)
            return abs(velocity.x) > abs(velocity.y) * 1.4
        }
    }
}
#endif
