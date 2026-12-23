import SwiftUI
#if os(macOS)
import AppKit
#endif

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
