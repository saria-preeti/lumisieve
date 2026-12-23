import SwiftUI
#if os(macOS)
import AppKit
#endif

struct PhoneEdges<Content: View, Tile: View>: View {
    let session: CleanupSession
    let step: CleanupStep
    @Binding var drawer: ItemPlace?
    let onDelete: () -> Void
    let tile: (MediaItem, ItemPlace) -> Tile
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

                tabButton(.deletePile, count: pileCount, width: width)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                tabButton(.kept, count: keptCount, width: width)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)

                if drawer != nil || drag != 0 {
                    Color.black.opacity(0.35 * openness(width))
                        .ignoresSafeArea()
                        .onTapGesture { close() }
                        .transition(.opacity)
                }
                drawerPanel(.deletePile, width: width)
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

    private func tabButton(_ side: ItemPlace, count: Int, width: CGFloat) -> some View {
        let leading = side == .deletePile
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

    private func drawerPanel(_ side: ItemPlace, width: CGFloat) -> some View {
        let leading = side == .deletePile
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

    private func open(_ side: ItemPlace) {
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
