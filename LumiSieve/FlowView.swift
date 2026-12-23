import SwiftUI

/// The guided cleanup: start → scanning → one screen per step → summary.
struct CleanupFlowView: View {
    let library: PhotoLibrary
    @State private var folders = FolderSources()
    @State private var scanner = Scanner()
    @State private var session: CleanupSession?

    var body: some View {
        ZStack {
            if let session {
                if session.isFinished {
                    SummaryView(session: session, onDone: finish)
                        .transition(.opacity)
                } else if let step = session.currentStep {
                    StepView(session: session, step: step)
                        .id(step.kind)
                        .transition(.asymmetric(insertion: .move(edge: .trailing), removal: .move(edge: .leading)))
                }
            } else if case let .scanning(label, done, total) = scanner.phase {
                ScanningView(label: label, done: done, total: total)
                    .transition(.opacity)
            } else {
                StartView(library: library, folders: folders, onStart: start)
                    .transition(.opacity)
            }
        }
        .animation(.smooth(duration: 0.35), value: session?.stepIndex)
        .animation(.smooth(duration: 0.35), value: session?.isFinished)
        .animation(.smooth(duration: 0.35), value: session == nil)
        #if DEBUG
        // Test builds: launched with -autostart, the scan starts by itself, so it can be
        // watched from a Mac without anyone tapping the phone.
        .task {
            guard ProcessInfo.processInfo.arguments.contains("-autostart") else { return }
            for _ in 0..<50 where library.assets.isEmpty { try? await Task.sleep(for: .milliseconds(100)) }
            logMemory("Autostart with \(library.assets.count) library items")
            start()
        }
        #endif
    }

    private func start() {
        Task {
            await scanner.scan(library: library.assets, folders: folders.active.map(\.url))
            if case let .finished(result) = scanner.phase {
                session = CleanupSession(result: result)
            }
        }
    }

    private func finish() {
        session = nil
        scanner.reset()
        library.refreshStatus()
    }
}

// MARK: - Start

struct StartView: View {
    let library: PhotoLibrary
    let folders: FolderSources
    let onStart: () -> Void
    @State private var pickingFolder = false

    var body: some View {
        ScrollView {
            VStack(spacing: 28) {
                VStack(spacing: 12) {
                    Image(systemName: "sparkles.rectangle.stack.fill")
                        .font(.system(size: 64))
                        .foregroundStyle(.tint)
                        .symbolRenderingMode(.hierarchical)
                    Text("Let's free up some space")
                        .font(.largeTitle.bold())
                        .multilineTextAlignment(.center)
                    Text("A few quick steps. You decide what stays. Nothing leaves this device.")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .padding(.top, 40)

                VStack(alignment: .leading, spacing: 0) {
                    Text("WHERE TO LOOK")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.bottom, 10)

                    sourceRow(symbol: "photo.on.rectangle.angled", title: "Photos library",
                              detail: "\(library.photoCount.formatted()) photos · \(library.videoCount.formatted()) videos")

                    ForEach(folders.standard) { folder in
                        Divider()
                        Toggle(isOn: Binding(
                            get: { folders.isEnabled(folder) },
                            set: { folders.setEnabled(folder, $0) }
                        )) {
                            sourceLabel(symbol: "folder.fill", title: folder.name, detail: nil)
                        }
                        .toggleStyle(.switch)
                        .padding(.vertical, 10)
                    }

                    ForEach(folders.picked) { folder in
                        Divider()
                        HStack {
                            sourceLabel(symbol: "folder.fill", title: folder.name, detail: folder.url.path)
                            Spacer()
                            Button("Remove", role: .destructive) { folders.remove(folder) }
                                .buttonStyle(.borderless)
                        }
                        .padding(.vertical, 10)
                    }

                    Divider()
                    Button {
                        pickingFolder = true
                    } label: {
                        Label("Add a folder or drive", systemImage: "plus.circle.fill")
                    }
                    .buttonStyle(.borderless)
                    .padding(.top, 12)
                }
                .padding(20)
                .background(.background.secondary, in: RoundedRectangle(cornerRadius: 16))

                Button(action: onStart) {
                    Text("Start Cleanup")
                        .font(.title3.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .keyboardShortcut(.defaultAction)
            }
            .frame(maxWidth: 520)
            .padding(24)
            .frame(maxWidth: .infinity)
        }
        .fileImporter(isPresented: $pickingFolder, allowedContentTypes: [.folder], allowsMultipleSelection: true) { result in
            if case let .success(urls) = result { urls.forEach(folders.add) }
        }
    }

    private func sourceRow(symbol: String, title: String, detail: String?) -> some View {
        sourceLabel(symbol: symbol, title: title, detail: detail)
            .padding(.vertical, 10)
    }

    private func sourceLabel(symbol: String, title: String, detail: String?) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .foregroundStyle(.tint)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                if let detail {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
        }
    }
}

// MARK: - Scanning

struct ScanningView: View {
    let label: String
    let done: Int
    let total: Int

    private static let stages: [(title: String, labels: [String])] = [
        ("Looking through your folders", ["Looking through folders", "Reading files"]),
        ("Finding forwarded media", ["Finding forwarded media"]),
        ("Comparing photos", ["Comparing photos", "Grouping matches"]),
        ("Adding up sizes", ["Measuring sizes"]),
    ]

    private var stageIndex: Int {
        Self.stages.firstIndex { $0.labels.contains(label) } ?? 0
    }

    private var progress: Double {
        let within = total > 0 ? Double(done) / Double(total) : 0
        return (Double(stageIndex) + within) / Double(Self.stages.count)
    }

    var body: some View {
        VStack(spacing: 32) {
            ZStack {
                Circle().stroke(.quaternary, lineWidth: 10)
                Circle()
                    .trim(from: 0, to: progress)
                    .stroke(.tint, style: StrokeStyle(lineWidth: 10, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(.smooth, value: progress)
                Text(progress, format: .percent.precision(.fractionLength(0)))
                    .font(.title.bold().monospacedDigit())
            }
            .frame(width: 140, height: 140)

            VStack(alignment: .leading, spacing: 14) {
                ForEach(Array(Self.stages.enumerated()), id: \.offset) { index, stage in
                    HStack(spacing: 12) {
                        Group {
                            if index < stageIndex {
                                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                            } else if index == stageIndex {
                                ProgressView().controlSize(.small)
                            } else {
                                Image(systemName: "circle").foregroundStyle(.tertiary)
                            }
                        }
                        .frame(width: 22)
                        Text(stage.title)
                            .foregroundStyle(index > stageIndex ? .secondary : .primary)
                        if index == stageIndex, total > 1 {
                            Text("\(done.formatted()) of \(total.formatted())")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Summary

struct SummaryView: View {
    let session: CleanupSession
    let onDone: () -> Void

    var body: some View {
        ScrollView {
            VStack(spacing: 28) {
                if session.steps.isEmpty {
                    header(symbol: "checkmark.seal.fill", title: "Nothing to clean up",
                           detail: "No forwarded media, duplicates or screenshots were found.")
                } else {
                    header(symbol: "checkmark.circle.fill",
                           title: session.freedSoFar > 0 ? "You freed \(session.freedSoFar.byteText)" : "All done",
                           detail: session.freedSoFar > 0
                               ? "Photos are in Recently Deleted for 30 days, and files are in the Trash, if you change your mind."
                               : "Nothing was removed.")

                    VStack(spacing: 0) {
                        ForEach(session.outcomes) { outcome in
                            HStack(spacing: 12) {
                                Image(systemName: outcome.kind.symbol)
                                    .foregroundStyle(.tint)
                                    .frame(width: 24)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(outcome.kind.title)
                                    Text(caption(for: outcome))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text(outcome.skipped ? "Skipped" : outcome.freedBytes.byteText)
                                    .font(.headline.monospacedDigit())
                                    .foregroundStyle(outcome.skipped ? .secondary : .primary)
                            }
                            .padding(.vertical, 12)
                            if outcome.id != session.outcomes.last?.id { Divider() }
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 8)
                    .background(.background.secondary, in: RoundedRectangle(cornerRadius: 16))
                }

                Button(action: onDone) {
                    Text("Done")
                        .font(.title3.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .keyboardShortcut(.defaultAction)
            }
            .frame(maxWidth: 520)
            .padding(24)
            .frame(maxWidth: .infinity)
        }
    }

    private func header(symbol: String, title: String, detail: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 64))
                .foregroundStyle(.green)
                .symbolEffect(.bounce, value: session.isFinished)
            Text(title)
                .font(.largeTitle.bold())
                .multilineTextAlignment(.center)
            Text(detail)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(.top, 40)
    }

    private func caption(for outcome: StepOutcome) -> String {
        if outcome.skipped { return "Kept everything" }
        var parts = ["\(outcome.removedCount) removed", "\(outcome.keptCount) kept"]
        if outcome.failedCount > 0 { parts.append("\(outcome.failedCount) couldn't be removed") }
        return parts.joined(separator: " · ")
    }
}
