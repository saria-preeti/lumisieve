import SwiftUI

/// Shown over the whole step the first time it opens (and from the ? button). Each gesture
/// is drawn so it looks different, without needing to read anything:
/// - tap or click to delete: red ripples, then the picture arcs left into a big trash target;
/// - swipe left to delete: a long red streak sweeping left into the trash;
/// - swipe right to keep: a long green streak sweeping right into Kept;
/// - hold (or Space on a Mac) to look: a ring fills around the finger, then the picture grows.
/// Captions are two words. With Reduce Motion it's a still list.
struct GestureCoach: View {
    let kind: StepKind
    let samples: [MediaItem]
    /// Phone layout: the delete pile is the left edge and Kept the right edge.
    let compact: Bool
    let onDone: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var demo: Demo = .tap
    @State private var size: CGSize = .zero

    // Animation state.
    @State private var finger: CGPoint = .zero
    @State private var fingerShown = false
    @State private var pressed = false
    @State private var ripple: CGFloat = 0
    @State private var swoosh: CGFloat = 0
    @State private var flight: CGFloat = 0
    @State private var streak: CGFloat = 0
    @State private var hold: CGFloat = 0
    @State private var tileScale: CGFloat = 1
    @State private var tileOpacity: Double = 1
    @State private var tileShift: CGFloat = 0
    @State private var tileGreen: Double = 0
    @State private var targetPulse = false
    @State private var copyDeleting = true

    enum Demo { case tap, swipeLeft, keep, look, toggle }

    private var demos: [Demo] { kind == .duplicates ? [.toggle, .look] : [.tap, .swipeLeft, .keep, .look] }

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                Color.black.opacity(0.86)
                if reduceMotion {
                    staticList
                } else {
                    stage
                }
                VStack {
                    Spacer()
                    Button(action: onDone) {
                        Text("Got it").font(.title3.bold()).frame(minWidth: 180)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.extraLarge)
                    .keyboardShortcut(.defaultAction)
                    .padding(.bottom, compact ? 24 : 36)
                }
            }
            .onAppear { size = proxy.size }
            .onChange(of: proxy.size) { _, new in size = new }
        }
        .ignoresSafeArea()
        .contentShape(Rectangle())
        .onTapGesture(perform: onDone)
        .task {
            guard !reduceMotion else { return }
            try? await Task.sleep(for: .milliseconds(100))  // let the size settle
            await loop()
        }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
    }

    // MARK: Layout

    private var tileSide: CGFloat { compact ? 130 : 190 }
    private var tileHome: CGPoint {
        compact ? CGPoint(x: size.width * 0.5, y: size.height * 0.40)
                : CGPoint(x: size.width * 0.5, y: size.height * 0.45)
    }
    /// The delete pile: the left column, or the red left edge on a phone.
    private var trashPoint: CGPoint {
        compact ? CGPoint(x: 52, y: size.height * 0.62)
                : CGPoint(x: 170, y: size.height * 0.45)
    }
    /// Kept: the right column, or the green right edge on a phone.
    private var keptPoint: CGPoint {
        compact ? CGPoint(x: size.width - 52, y: size.height * 0.62)
                : CGPoint(x: size.width - 170, y: size.height * 0.45)
    }
    private var swooshControl: CGPoint {
        CGPoint(x: (tileHome.x + trashPoint.x) / 2, y: min(tileHome.y, trashPoint.y) - (compact ? 160 : 220))
    }
    private var streakLength: CGFloat { compact ? 150 : 300 }
    /// Which way the streak runs: left for deleting, right for keeping.
    private var streakDirection: CGFloat { demo == .swipeLeft ? -1 : 1 }

    // MARK: Stage

    @ViewBuilder
    private var stage: some View {
        ZStack {
            if kind != .duplicates {
                if compact { edgeBand(.red, leading: true) ; edgeBand(.green, leading: false) }
                target(symbol: "trash.fill", color: .red, label: "Delete pile")
                    .scaleEffect(targetPulse && (demo == .tap || demo == .swipeLeft) ? 1.25 : 1)
                    .position(trashPoint)
                target(symbol: "checkmark", color: .green, label: "Kept")
                    .scaleEffect(targetPulse && demo == .keep ? 1.25 : 1)
                    .position(keptPoint)
            }

            // The red arc for "tap to delete".
            if demo == .tap {
                Path { path in
                    path.move(to: tileHome)
                    path.addQuadCurve(to: trashPoint, control: swooshControl)
                }
                .trim(from: 0, to: swoosh)
                .stroke(Color.red.opacity(0.85), style: StrokeStyle(lineWidth: compact ? 12 : 18, lineCap: .round, dash: [1, compact ? 22 : 30]))
            }

            // The streak for a swipe: red going left to delete, green going right to keep.
            if demo == .keep || demo == .swipeLeft {
                Capsule()
                    .fill((demo == .keep ? Color.green : .red).opacity(0.8))
                    .frame(width: max(0, streak * streakLength), height: compact ? 30 : 42)
                    .overlay {
                        HStack(spacing: compact ? 6 : 10) {
                            ForEach(0..<4, id: \.self) { _ in
                                Image(systemName: demo == .keep ? "chevron.right" : "chevron.left")
                            }
                        }
                        .font((compact ? Font.title3 : .title).bold())
                        .foregroundStyle(.white)
                        .opacity(streak > 0.4 ? 1 : 0)
                    }
                    .position(x: tileHome.x + streakDirection * streak * streakLength / 2, y: tileHome.y + tileSide / 2 + 40)
            }

            // Ripples for a tap.
            if demo == .tap || demo == .toggle {
                ForEach(0..<2, id: \.self) { ring in
                    Circle()
                        .stroke(demo == .tap ? Color.red : .white, lineWidth: 5)
                        .frame(width: 60, height: 60)
                        .scaleEffect(0.4 + ripple * (2.2 + CGFloat(ring)))
                        .opacity(ripple > 0 && ripple < 1 ? Double(1 - ripple) : 0)
                        .position(finger)
                }
            }

            tile
                .modifier(AlongCurve(t: flight, start: tileHome, control: swooshControl,
                                     end: demo == .keep ? keptPoint : trashPoint, curved: demo == .tap))
                .offset(x: tileShift)

            // The filling ring for "hold to look".
            if demo == .look {
                Circle()
                    .trim(from: 0, to: hold)
                    .stroke(Color.white, style: StrokeStyle(lineWidth: 7, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .frame(width: 90, height: 90)
                    .position(finger)
            }

            if fingerShown { pointer.position(finger) }

            caption
                .position(x: size.width / 2, y: compact ? 90 : 110)
        }
        .accessibilityHidden(true)
    }

    /// On a phone the piles are the screen's edges, so the walkthrough lights them up too.
    private func edgeBand(_ color: Color, leading: Bool) -> some View {
        LinearGradient(colors: [color.opacity(0.7), color.opacity(0)],
                       startPoint: leading ? .leading : .trailing, endPoint: leading ? .trailing : .leading)
            .frame(width: 34)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: leading ? .leading : .trailing)
            .ignoresSafeArea()
    }

    private func target(symbol: String, color: Color, label: String) -> some View {
        VStack(spacing: 6) {
            Image(systemName: symbol)
                .font(.system(size: compact ? 30 : 40, weight: .bold))
                .frame(width: compact ? 72 : 96, height: compact ? 72 : 96)
                .background(color.opacity(0.25), in: Circle())
                .overlay(Circle().strokeBorder(color, lineWidth: 3))
                .foregroundStyle(color)
            Text(label).font(.headline).foregroundStyle(color)
        }
        .animation(.spring(duration: 0.3), value: targetPulse)
    }

    @ViewBuilder
    private var tile: some View {
        let picture = Group {
            if let item = samples.first {
                MediaThumbnail(item: item)
            } else {
                Rectangle().fill(.gray)
            }
        }
        .frame(width: tileSide, height: tileSide)
        .clipShape(RoundedRectangle(cornerRadius: 14))

        Group {
            if kind == .duplicates {
                picture
                    .overlay { if copyDeleting { Color.black.opacity(0.45).clipShape(RoundedRectangle(cornerRadius: 14)) } }
                    .overlay {
                        RoundedRectangle(cornerRadius: 14)
                            .strokeBorder(copyDeleting ? Color.red : .green, lineWidth: 6)
                    }
                    .overlay {
                        Image(systemName: copyDeleting ? "trash.fill" : "checkmark")
                            .font(.system(size: 44, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(16)
                            .background(copyDeleting ? Color.red : .green, in: Circle())
                    }
            } else {
                picture
                    .overlay {
                        RoundedRectangle(cornerRadius: 14)
                            .fill((demo == .swipeLeft ? Color.red : .green).opacity(tileGreen))
                            .overlay {
                                Image(systemName: demo == .swipeLeft ? "trash.circle.fill" : "checkmark.circle.fill")
                                    .font(.system(size: 60, weight: .bold))
                                    .foregroundStyle(.white)
                                    .opacity(tileGreen > 0.3 ? 1 : 0)
                            }
                    }
            }
        }
        .shadow(color: .black.opacity(0.5), radius: 16, y: 6)
        .scaleEffect(tileScale)
        .opacity(tileOpacity)
    }

    private var pointer: some View {
        #if os(macOS)
        Image(systemName: pressed ? "cursorarrow.click" : "cursorarrow")
            .font(.system(size: 54))
            .foregroundStyle(.white)
            .shadow(color: .black, radius: 3)
            .offset(x: 14, y: 22)
        #else
        Image(systemName: "hand.point.up.left.fill")
            .font(.system(size: compact ? 58 : 70))
            .foregroundStyle(.white)
            .shadow(color: .black.opacity(0.6), radius: 4)
            .scaleEffect(pressed ? 0.85 : 1)
            .offset(x: 22, y: 32)
        #endif
    }

    // MARK: Captions: a gesture word, an arrow, a result.

    private var caption: some View {
        let (gesture, result, color, symbol) = words(for: demo)
        return HStack(spacing: 14) {
            Text(gesture)
            Image(systemName: "arrow.right")
            Label(result, systemImage: symbol)
                .foregroundStyle(color)
        }
        .font(.system(size: compact ? 28 : 44, weight: .heavy, design: .rounded))
        .foregroundStyle(.white)
        .shadow(color: .black.opacity(0.5), radius: 6)
        .id(demo)
        .transition(.opacity.combined(with: .scale(scale: 0.9)))
    }

    private func words(for demo: Demo) -> (String, String, Color, String) {
        #if os(macOS)
        switch demo {
        case .tap: ("Click", "Delete", .red, "trash.fill")
        case .swipeLeft: ("Drag left", "Delete", .red, "trash.fill")
        case .keep: ("Drag right", "Keep", .green, "checkmark")
        case .look: ("Space", "Look", .white, "eye.fill")
        case .toggle: ("Click", "Keep or delete", .white, "arrow.left.arrow.right")
        }
        #else
        switch demo {
        case .tap: ("Tap", "Delete", .red, "trash.fill")
        case .swipeLeft: ("Swipe left", "Delete", .red, "trash.fill")
        case .keep: ("Swipe right", "Keep", .green, "checkmark")
        case .look: ("Hold", "Look", .white, "eye.fill")
        case .toggle: ("Tap", "Keep or delete", .white, "arrow.left.arrow.right")
        }
        #endif
    }

    private var staticList: some View {
        VStack(alignment: .leading, spacing: 22) {
            ForEach(demos, id: \.self) { demo in
                let (gesture, result, color, symbol) = words(for: demo)
                HStack(spacing: 14) {
                    Text(gesture)
                    Image(systemName: "arrow.right")
                    Label(result, systemImage: symbol).foregroundStyle(color)
                }
            }
        }
        .font(.system(size: 30, weight: .heavy, design: .rounded))
        .foregroundStyle(.white)
    }

    // MARK: Animation

    private func loop() async {
        while !Task.isCancelled {
            for next in demos {
                reset(for: next)
                withAnimation(.easeOut(duration: 0.3)) { demo = next }
                await wait(0.4)
                await play(next)
                await wait(1.0)
                if Task.isCancelled { return }
            }
        }
    }

    private func reset(for next: Demo) {
        ripple = 0
        swoosh = 0
        flight = 0
        streak = 0
        hold = 0
        tileScale = 1
        tileOpacity = 1
        tileShift = 0
        tileGreen = 0
        pressed = false
        targetPulse = false
        copyDeleting = true
        fingerShown = true
        finger = CGPoint(x: tileHome.x + tileSide, y: tileHome.y + tileSide * 1.4)
    }

    private func moveFinger(to point: CGPoint, duration: Double = 0.5) async {
        withAnimation(.easeInOut(duration: duration)) { finger = point }
        await wait(duration)
    }

    private func tapRipple() async {
        withAnimation(.easeIn(duration: 0.1)) { pressed = true }
        withAnimation(.easeOut(duration: 0.7)) { ripple = 1 }
        await wait(0.15)
        withAnimation(.easeOut(duration: 0.1)) { pressed = false }
        await wait(0.3)
    }

    private func play(_ demo: Demo) async {
        switch demo {
        case .tap:
            await moveFinger(to: tileHome)
            await tapRipple()
            withAnimation(.easeOut(duration: 0.2)) { fingerShown = false }
            withAnimation(.easeInOut(duration: 0.8)) {
                swoosh = 1
                flight = 1
                tileScale = 0.3
            }
            await wait(0.75)
            withAnimation(.easeIn(duration: 0.15)) { tileOpacity = 0 }
            targetPulse = true
            await wait(0.3)
            targetPulse = false

        case .keep, .swipeLeft:
            let direction: CGFloat = demo == .keep ? 1 : -1
            let start = CGPoint(x: tileHome.x - direction * tileSide * 0.25, y: tileHome.y)
            await moveFinger(to: start)
            withAnimation(.easeIn(duration: 0.1)) { pressed = true }
            withAnimation(.easeInOut(duration: 0.9)) {
                streak = 1
                finger = CGPoint(x: start.x + direction * streakLength, y: start.y)
                tileShift = direction * streakLength * 0.55
                tileGreen = 0.6
            }
            await wait(0.9)
            withAnimation(.easeOut(duration: 0.1)) { pressed = false }
            withAnimation(.easeOut(duration: 0.2)) { fingerShown = false }
            await wait(0.25)
            withAnimation(.easeIn(duration: 0.6)) {
                flight = 1
                tileShift = 0
                tileScale = 0.3
                streak = 0
            }
            await wait(0.55)
            withAnimation(.easeIn(duration: 0.15)) { tileOpacity = 0 }
            targetPulse = true
            await wait(0.3)
            targetPulse = false

        case .look:
            await moveFinger(to: tileHome)
            withAnimation(.easeIn(duration: 0.1)) { pressed = true }
            withAnimation(.linear(duration: 0.8)) { hold = 1 }
            await wait(0.85)
            withAnimation(.easeOut(duration: 0.2)) {
                fingerShown = false
                hold = 0
                pressed = false
            }
            withAnimation(.spring(duration: 0.5)) { tileScale = compact ? 2 : 1.9 }
            await wait(1.4)
            withAnimation(.spring(duration: 0.4)) { tileScale = 1 }

        case .toggle:
            await moveFinger(to: tileHome)
            await tapRipple()
            withAnimation(.spring(duration: 0.35)) { copyDeleting = false }
            await wait(0.9)
            await tapRipple()
            withAnimation(.spring(duration: 0.35)) { copyDeleting = true }
            await wait(0.6)
        }
    }

    private func wait(_ seconds: Double) async {
        try? await Task.sleep(for: .seconds(seconds))
    }
}

/// Moves a view from `start` to `end` as `t` goes from 0 to 1: along a curve through
/// `control`, or in a straight line.
private struct AlongCurve: ViewModifier, Animatable {
    var t: CGFloat
    let start: CGPoint
    let control: CGPoint
    let end: CGPoint
    let curved: Bool

    var animatableData: CGFloat {
        get { t }
        set { t = newValue }
    }

    func body(content: Content) -> some View {
        content.position(point)
    }

    private var point: CGPoint {
        guard curved else {
            return CGPoint(x: start.x + (end.x - start.x) * t, y: start.y + (end.y - start.y) * t)
        }
        let u = 1 - t
        return CGPoint(
            x: u * u * start.x + 2 * u * t * control.x + t * t * end.x,
            y: u * u * start.y + 2 * u * t * control.y + t * t * end.y
        )
    }
}
