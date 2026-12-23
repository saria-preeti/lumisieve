import AVKit
import SwiftUI

/// Full view of one item, with a button to move it to the delete pile or put it back, and
/// previous/next. Videos play. On the Mac: ← → to move, Space to move it across, Esc to close.
struct MediaViewer: View {
    let session: CleanupSession
    let step: CleanupStep
    let items: [MediaItem]
    @State private var index: Int
    @Environment(\.dismiss) private var dismiss

    init(session: CleanupSession, step: CleanupStep, items: [MediaItem], startID: String) {
        self.session = session
        self.step = step
        self.items = items
        _index = State(initialValue: items.firstIndex { $0.id == startID } ?? 0)
    }

    private var item: MediaItem { items[index] }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.filename() ?? (item.isVideo ? "Video" : "Photo"))
                        .font(.headline)
                        .lineLimit(1)
                    Text("\(item.placeLabel) · \(session.size(of: item).byteText) · \(item.pixelWidth)×\(item.pixelHeight)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text("\(index + 1) of \(items.count)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                Button("Done") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding()

            MediaStage(item: item)
                .id(item.id)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(.black)

            HStack(spacing: 16) {
                Button {
                    move(-1)
                } label: {
                    Image(systemName: "chevron.left")
                }
                .disabled(index == 0)

                keepButton
                    .frame(maxWidth: 360)

                Button {
                    move(1)
                } label: {
                    Image(systemName: "chevron.right")
                }
                .disabled(index == items.count - 1)
            }
            .controlSize(.large)
            .padding()
        }
        #if os(macOS)
        .frame(minWidth: 760, idealWidth: 960, minHeight: 600, idealHeight: 760)
        #endif
        .focusable()
        .focusEffectDisabled()
        .onKeyPress(.leftArrow) { move(-1); return .handled }
        .onKeyPress(.rightArrow) { move(1); return .handled }
        .onKeyPress(.space) { session.toggle(item, in: step); return .handled }
    }

    @ViewBuilder
    private var keepButton: some View {
        if session.isInPile(item) {
            Button {
                session.returnToLeft(item, in: step)
            } label: {
                Label("In the delete pile · Put Back", systemImage: "arrow.uturn.backward")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
        } else if session.isKept(item) {
            Button {
                session.unkeep(item)
            } label: {
                Label("Kept · Decide Again", systemImage: "arrow.uturn.backward")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .tint(.green)
        } else {
            HStack {
                Button {
                    session.moveToPile(item, in: step)
                } label: {
                    Label("Delete Pile", systemImage: "trash").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                if step.movesSimilar {
                    Button {
                        session.keep(item, in: step)
                    } label: {
                        Label("Keep", systemImage: "checkmark").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.green)
                    .keyboardShortcut("k", modifiers: [])
                }
            }
        }
    }

    private func move(_ delta: Int) {
        index = min(max(index + delta, 0), items.count - 1)
    }
}

/// Shows a large photo, or plays a video.
private struct MediaStage: View {
    let item: MediaItem
    @State private var image: PlatformImage?
    @State private var player: AVPlayer?

    var body: some View {
        ZStack {
            if item.isVideo {
                if let player {
                    VideoPlayer(player: player)
                        .onAppear { player.play() }
                        .onDisappear { player.pause() }
                } else {
                    ProgressView().tint(.white)
                }
            } else if let image {
                Image(platform: image)
                    .resizable()
                    .scaledToFit()
            } else {
                ProgressView().tint(.white)
            }
        }
        .task {
            if item.isVideo {
                if let playerItem = await item.playerItem() { player = AVPlayer(playerItem: playerItem) }
            } else {
                image = await item.fullImage()
            }
        }
    }
}
