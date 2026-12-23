import SwiftUI
#if os(macOS)
import AppKit
#endif

// MARK: - Tile

struct MediaTile: View {
    let item: MediaItem
    let side: ItemPlace
    let reason: PileReason?
    let keepReason: KeepReason?
    let isAIPick: Bool
    let size: Int64
    /// Click or tap: to the pile from the grid, or back to the grid from the delete pile or Kept.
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
    private var swipes: Bool { side == .undecided && onKeep != nil }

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
                if !item.isFromLibrary && side == .undecided {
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
            .accessibilityValue(side == .deletePile ? "In the delete pile" : side == .kept ? "Kept" : "Undecided")
            .accessibilityAction(named: side == .undecided ? "Move to delete pile" : "Put back", onTap)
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
        case .undecided: "Click or drag left: delete · Drag right or Option-click: keep"
        case .deletePile: "Click to put back"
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
        if side != .undecided {
            Button(side == .deletePile ? "Put Back" : "Decide Again", systemImage: "arrow.uturn.backward", action: onTap)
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
        case .undecided:
            return isAIPick ? ("Likely junk", "sparkles", .purple) : nil
        case .kept:
            if case .similar = keepReason { return ("Similar", "square.stack", .green) }
            return nil
        case .deletePile:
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
