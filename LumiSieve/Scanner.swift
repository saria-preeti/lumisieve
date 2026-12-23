import Photos
import Vision
import SwiftUI
import os

/// A set of photos that look the same. One is kept; the rest can be removed.
struct DuplicateGroup: Identifiable {
    let id = UUID()
    let keep: MediaItem
    let others: [MediaItem]
    let reclaimableBytes: Int64

    var all: [MediaItem] { [keep] + others }
}

struct ScanResult {
    var forwardedGroups: [ForwardedGroup] = []
    var duplicateGroups: [DuplicateGroup] = []
    var screenshots: [MediaItem] = []
    var screenshotBytes: Int64 = 0
    var libraryCount = 0
    var fileCount = 0
    /// Feature vectors of a spread of the user's own camera photos: examples of what they
    /// keep, so the junk classifier has something to compare against from the first click.
    var keepSamples: [FeatureVector] = []
    /// Bytes of each item found, measured during the scan so the cleanup screens never
    /// have to ask Photos one picture at a time.
    var sizes: [String: Int64] = [:]

    var forwardedBytes: Int64 { forwardedGroups.reduce(0) { $0 + $1.bytes } }
    var forwardedCount: Int { forwardedGroups.reduce(0) { $0 + $1.items.count } }
    var duplicateBytes: Int64 { duplicateGroups.reduce(0) { $0 + $1.reclaimableBytes } }
    var duplicateCount: Int { duplicateGroups.reduce(0) { $0 + $1.others.count } }
    var totalBytes: Int64 { forwardedBytes + duplicateBytes + screenshotBytes }
}

/// Finds forwarded media, screenshots and near-duplicate photos across the Photos library
/// and the chosen folders, and works out how much space removing them would free.
/// Nothing is deleted here.
@MainActor
@Observable
final class Scanner {
    enum Phase {
        case idle
        case scanning(label: String, done: Int, total: Int)
        case finished(ScanResult)
    }

    private(set) var phase: Phase = .idle

    func reset() { phase = .idle }

    /// Lower means stricter. Vision feature-print distances for near-identical shots are small;
    /// this needs tuning against real libraries.
    static let duplicateThreshold: Float = 0.35
    /// Duplicates are almost always taken or imported close together, so each photo is
    /// compared only with its neighbours in date order. This keeps the scan linear.
    static let neighbourWindow = 8
    /// Groups with fewer extra copies than this free too little to be worth a look.
    static let minimumExtraCopies = 3
    /// How many camera photos to sample as examples of what the user keeps.
    static let keepSampleSize = 400

    func scan(library assets: [PHAsset], folders: [URL]) async {
        var result = ScanResult()

        // 0. Gather everything into one list.
        phase = .scanning(label: "Looking through folders", done: 0, total: 1)
        let files = await Task.detached { mediaFiles(in: folders) }.value
        guard let fileItems = await inBatches(files, label: "Reading files", work: { file in
            await MediaItem.fromFile(file.url, folder: file.folder)
        }) else { phase = .idle; return }
        let items = assets.map(MediaItem.init(asset:)) + fileItems.compactMap { $0 }
        result.libraryCount = assets.count
        result.fileCount = items.count - assets.count

        // 1. Forwarded and saved media come first: usually the biggest pile of clutter.
        guard let forwarded = await inBatches(items, label: "Finding forwarded media", work: { item in
            guard let source = await classifyForwarded(item) else { return nil as (ForwardedSource, Int64)? }
            return (source, item.bytes())
        }) else { phase = .idle; return }

        var bySource: [ForwardedSource: (items: [MediaItem], bytes: Int64)] = [:]
        var forwardedIDs = Set<String>()
        for (item, match) in zip(items, forwarded) {
            guard let match else { continue }
            result.sizes[item.id] = match.1
            bySource[match.0, default: ([], 0)].items.append(item)
            bySource[match.0, default: ([], 0)].bytes += match.1
            forwardedIDs.insert(item.id)
        }
        result.forwardedGroups = ForwardedSource.allCases.compactMap { source in
            bySource[source].map { ForwardedGroup(source: source, items: $0.items, bytes: $0.bytes) }
        }

        let photos = items
            .filter { !$0.isVideo && !forwardedIDs.contains($0.id) }
            .sorted { ($0.date ?? .distantPast) < ($1.date ?? .distantPast) }

        // 2. Screenshots.
        let screenshots = photos.filter(\.isScreenshot)
        #if DEBUG
        logScreenshotMix(all: items.filter(\.isScreenshot), kept: screenshots)
        #endif

        // 3. Duplicates among the rest, across Photos and folders: compare Vision
        //    feature prints of small thumbnails.
        let candidates = photos.filter { !$0.isScreenshot }
        //    Keep only the 768 numbers of each print, not Vision's whole observation object:
        //    on a phone with tens of thousands of photos that difference adds up.
        guard let prints = await inBatches(candidates, label: "Comparing photos", work: { item in
            #if DEBUG
            let n = traceCounter.withLock { $0 += 1; return $0 }
            let clock = ContinuousClock.now
            if n <= 12 { print("LumiSieve trace \(n): asking Photos for preview") }
            #endif
            guard let image = await item.scanImage() else {
                #if DEBUG
                if n <= 12 { print("LumiSieve trace \(n): no preview after \(ContinuousClock.now - clock)") }
                #endif
                return nil as FeatureVector?
            }
            #if DEBUG
            if n <= 12 { print("LumiSieve trace \(n): preview \(image.width)x\(image.height) after \(ContinuousClock.now - clock), running Vision") }
            #endif
            let vector = await onVisionQueue(within: 10) { featureVector(for: image) }
            #if DEBUG
            if n <= 12 { print("LumiSieve trace \(n): Vision \(vector == nil ? "gave nothing" : "done") after \(ContinuousClock.now - clock)") }
            #endif
            return vector
        }) else { phase = .idle; return }

        let vectors = prints.compactMap { $0 }
        let step = max(1, vectors.count / Self.keepSampleSize)
        result.keepSamples = stride(from: 0, to: vectors.count, by: step).prefix(Self.keepSampleSize).map { vectors[$0] }

        phase = .scanning(label: "Grouping matches", done: candidates.count, total: candidates.count)
        let clusters = groupDuplicates(prints: prints)

        phase = .scanning(label: "Measuring sizes", done: 0, total: 1)
        result.screenshots = screenshots.reversed()
        for shot in screenshots { result.sizes[shot.id] = shot.bytes() }
        result.screenshotBytes = screenshots.reduce(0) { $0 + (result.sizes[$1.id] ?? 0) }

        var groups: [DuplicateGroup] = []
        for indices in clusters where indices.count - 1 >= Self.minimumExtraCopies {
            let members = indices.map { candidates[$0] }
            let sizes = Dictionary(uniqueKeysWithValues: members.map { ($0.id, $0.bytes()) })
            result.sizes.merge(sizes) { a, _ in a }
            let keep = members.max { better($1, than: $0, sizes: sizes) }!
            let others = members.filter { $0.id != keep.id }
            let bytes = others.reduce(0) { $0 + (sizes[$1.id] ?? 0) }
            groups.append(DuplicateGroup(keep: keep, others: others, reclaimableBytes: bytes))
        }
        result.duplicateGroups = groups.sorted { $0.reclaimableBytes > $1.reclaimableBytes }

        #if DEBUG
        logMemory("Scan finished")
        #endif
        phase = .finished(result)
    }

    /// Runs `work` on every item, eight at a time, updating progress. Returns results in
    /// the same order as `items`, or nil if the scan was cancelled.
    private func inBatches<Item: Sendable, T: Sendable>(
        _ items: [Item],
        label: String,
        work: @escaping @Sendable (Item) async -> T?
    ) async -> [T?]? {
        var results = [T?](repeating: nil, count: items.count)
        let batchSize = 8
        for start in stride(from: 0, to: items.count, by: batchSize) {
            if Task.isCancelled { return nil }
            phase = .scanning(label: label, done: start, total: items.count)
            #if DEBUG
            if start % 200 == 0 { logMemory("\(label) \(start)/\(items.count)") }
            #endif
            let end = min(start + batchSize, items.count)
            await withTaskGroup(of: (Int, T?).self) { group in
                for index in start..<end {
                    let item = items[index]
                    group.addTask { (index, await work(item)) }
                }
                for await (index, value) in group {
                    results[index] = value
                }
            }
        }
        return results
    }

    /// Union-find over neighbouring photos whose feature prints are close.
    private func groupDuplicates(prints: [FeatureVector?]) -> [[Int]] {
        var parent = Array(prints.indices)
        func root(_ i: Int) -> Int {
            var i = i
            while parent[i] != i {
                parent[i] = parent[parent[i]]
                i = parent[i]
            }
            return i
        }

        for i in prints.indices {
            guard let a = prints[i] else { continue }
            let upper = min(i + Self.neighbourWindow, prints.count - 1)
            guard i < upper else { continue }
            for j in (i + 1)...upper {
                guard let b = prints[j] else { continue }
                if vectorDistance(a, b) < Self.duplicateThreshold {
                    parent[root(j)] = root(i)
                }
            }
        }

        var clusters: [Int: [Int]] = [:]
        for i in prints.indices where prints[i] != nil {
            clusters[root(i), default: []].append(i)
        }
        return clusters.values.filter { $0.count > 1 }
    }

    /// Which copy to keep: a favourite first, then the most pixels, then the copy in
    /// Photos over a loose file, then the larger file.
    private func better(_ a: MediaItem, than b: MediaItem, sizes: [String: Int64]) -> Bool {
        if a.isFavorite != b.isFavorite { return a.isFavorite }
        let pa = a.pixelWidth * a.pixelHeight
        let pb = b.pixelWidth * b.pixelHeight
        if pa != pb { return pa > pb }
        if a.isFromLibrary != b.isFromLibrary { return a.isFromLibrary }
        return (sizes[a.id] ?? 0) > (sizes[b.id] ?? 0)
    }
}

func featurePrint(for image: CGImage) -> VNFeaturePrintObservation? {
    let request = VNGenerateImageFeaturePrintRequest()
    let handler = VNImageRequestHandler(cgImage: image, options: [:])
    try? handler.perform([request])
    guard let print = request.results?.first else { return nil }
    // Where the model can't run properly (for example the iOS Simulator, which has no
    // Neural Engine) it can return all-zero prints, which would make every photo
    // "match". Treat those as no result.
    let isBlank = print.data.allSatisfy { $0 == 0 }
    return isBlank ? nil : print
}

extension Int64 {
    var byteText: String { formatted(.byteCount(style: .file)) }
}

// MARK: - Never waiting forever

/// Waits for `body` to hand back a value, but gives up after `seconds` and returns `fallback`.
/// On a real library, Photos or Vision now and then never answer for one picture; without
/// this, one such picture stops the whole scan.
func waitAtMost<T: Sendable>(
    _ seconds: Double,
    fallback: T,
    onTimeout: @escaping @Sendable () -> Void = {},
    _ body: (@escaping @Sendable (T) -> Void) -> Void
) async -> (value: T, timedOut: Bool) {
    let finished = OSAllocatedUnfairLock(initialState: false)
    return await withCheckedContinuation { (continuation: CheckedContinuation<(value: T, timedOut: Bool), Never>) in
        @Sendable func claim() -> Bool {
            finished.withLock { done in
                if done { return false }
                done = true
                return true
            }
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + seconds) {
            guard claim() else { return }
            onTimeout()
            continuation.resume(returning: (fallback, true))
        }
        body { value in
            guard claim() else { return }
            continuation.resume(returning: (value, false))
        }
    }
}

/// Vision runs here rather than on Swift's few shared threads, so a picture it gets stuck on
/// ties up one thread of its own, never the rest of the app.
private let visionQueue = DispatchQueue(label: "com.spinningstarlabs.lumisieve.vision",
                                        qos: .userInitiated, attributes: .concurrent)

/// Runs Vision work, giving up after `seconds`.
func onVisionQueue<T: Sendable>(within seconds: Double, _ work: @escaping @Sendable () -> T?) async -> T? {
    let (value, timedOut) = await waitAtMost(seconds, fallback: nil as T?) { done in
        visionQueue.async { done(autoreleasepool { work() }) }
    }
    #if DEBUG
    if timedOut { print("LumiSieve: Vision didn't finish one picture in \(Int(seconds)) s; skipped it") }
    #endif
    return value
}

#if DEBUG
/// Debug builds only: what the items marked as screenshots are made of, as counts.
private func logScreenshotMix(all: [MediaItem], kept: [MediaItem]) {
    var types: [String: Int] = [:]
    var names: [String: Int] = [:]
    for item in all.prefix(5000) {
        types[item.originalType() ?? "unknown", default: 0] += 1
        let name = item.filename() ?? ""
        let pattern = name.range(of: #"^IMG_\d{4}\."#, options: .regularExpression) != nil ? "IMG_1234"
            : name.range(of: #"^[0-9A-F]{8}-"#, options: [.regularExpression, .caseInsensitive]) != nil ? "UUID"
            : name.lowercased().contains("screenshot") ? "Screenshot…" : "other"
        names[pattern, default: 0] += 1
    }
    print("LumiSieve screenshots: \(all.count) marked by Photos, \(kept.count) left for the Screenshots step")
    print("LumiSieve screenshots by type: \(types.sorted { $0.value > $1.value })")
    print("LumiSieve screenshots by name: \(names.sorted { $0.value > $1.value })")
}

private let traceCounter = OSAllocatedUnfairLock(initialState: 0)

private let memoryLog = Logger(subsystem: "com.spinningstarlabs.lumisieve", category: "memory")

/// Debug builds only: prints how much memory the app is using, the figure iOS judges it by,
/// so if the system ends the app, the last line in Xcode's console says where and how big.
func logMemory(_ label: String) {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
    let result = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
            task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
        }
    }
    guard result == KERN_SUCCESS else { return }
    let used = Int64(info.phys_footprint).formatted(.byteCount(style: .memory))
    #if os(iOS)
    let left = Int64(os_proc_available_memory()).formatted(.byteCount(style: .memory))
    memoryLog.notice("LumiSieve memory: \(used, privacy: .public) used, \(left, privacy: .public) left · \(label, privacy: .public)")
    print("LumiSieve memory: \(used) used, \(left) left · \(label)")
    #else
    memoryLog.notice("LumiSieve memory: \(used, privacy: .public) used · \(label, privacy: .public)")
    print("LumiSieve memory: \(used) used · \(label)")
    #endif
}
#endif
