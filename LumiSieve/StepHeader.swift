import SwiftUI
#if os(macOS)
import AppKit
#endif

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
