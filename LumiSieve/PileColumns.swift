import SwiftUI
#if os(macOS)
import AppKit
#endif

/// The delete pile: the left column on Mac and iPad, a drawer from the left edge on a phone.
struct PilePane<Tile: View>: View {
    let session: CleanupSession
    let step: CleanupStep
    let compact: Bool
    let onDelete: () -> Void
    let tile: (MediaItem, ItemPlace) -> Tile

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
                    Button("Put All Back") { withAnimation { session.putAllBack(in: step) } }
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
                            tile(item, .deletePile)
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

/// What's been kept in this step: the right column on Mac and iPad, a drawer from the right edge on a phone.
struct KeptPane<Tile: View>: View {
    let session: CleanupSession
    let step: CleanupStep
    let compact: Bool
    let tile: (MediaItem, ItemPlace) -> Tile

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
