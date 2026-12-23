import AVFoundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import LumiSieve

/// Runs the real scanner over a folder of generated sample files and checks each rule:
/// folder walking, forwarded detection, screenshots, duplicate groups and sizes.
/// The Photos library is not touched; these tests cover the folder path only.
@MainActor
final class ScannerTests: XCTestCase {
    private static var cached: (root: URL, result: ScanResult)?

    /// Builds the sample files and scans them once, shared by every test.
    private func scan() async throws -> ScanResult {
        if let cached = Self.cached { return cached.result }
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("LumiSieveTests-\(UUID().uuidString)", isDirectory: true)
        try await Fixtures.make(in: root)
        let downloads = root.appendingPathComponent("Downloads")
        let scanner = Scanner()
        // The trip subfolder is passed too, to check overlapping folders aren't counted twice.
        await scanner.scan(library: [], folders: [downloads, downloads.appendingPathComponent("trip")])
        guard case let .finished(result) = scanner.phase else {
            XCTFail("scan did not finish")
            throw CancellationError()
        }
        Self.cached = (root, result)
        return result
    }

    override class func tearDown() {
        if let root = cached?.root { try? FileManager.default.removeItem(at: root) }
        cached = nil
        super.tearDown()
    }

    private func names(_ items: [MediaItem]) -> Set<String> {
        Set(items.compactMap { $0.fileURL?.lastPathComponent })
    }

    private func forwarded(_ source: ForwardedSource, in result: ScanResult) -> Set<String> {
        names(result.forwardedGroups.first { $0.source == source }?.items ?? [])
    }

    // MARK: Folder walk

    func testFolderWalkFindsEachMediaFileOnce() async throws {
        let result = try await scan()
        XCTAssertEqual(result.fileCount, Fixtures.mediaFileCount)
        XCTAssertEqual(result.libraryCount, 0)
    }

    func testFolderWalkSkipsHiddenPackagesTVAndNonMedia() async throws {
        _ = try await scan()
        let downloads = Self.cached!.root.appendingPathComponent("Downloads")
        let walked = mediaFiles(in: [downloads, downloads.appendingPathComponent("trip")]).map(\.url.lastPathComponent)
        XCTAssertEqual(Set(walked).count, walked.count, "a file was listed twice")
        XCTAssertFalse(walked.contains(".hidden.jpg"))
        XCTAssertFalse(walked.contains("inside.jpg"), "file inside a .photoslibrary package")
        XCTAssertFalse(walked.contains("poster.jpg"), "file in the TV folder")
        XCTAssertFalse(walked.contains("notes.txt"))
    }

    // MARK: Forwarded & saved

    func testMessagingAppFileNames() async throws {
        let result = try await scan()
        XCTAssertEqual(forwarded(.whatsApp, in: result), [
            "IMG-20240101-WA0001.jpg",
            "WhatsApp Image 2024-01-01 at 10.00.00.jpeg",
            "IMG-20240102-WA0002.jpg", // big, with camera info: the name still wins
        ])
        XCTAssertEqual(forwarded(.telegram, in: result), ["photo_2024-01-01_10-00-00.jpg"])
        XCTAssertEqual(forwarded(.signal, in: result), ["signal-2024-01-01-100000.jpg"])
        XCTAssertEqual(forwarded(.facebook, in: result), ["FB_IMG_1234567.jpg"])
    }

    func testSavedImagesWithoutCameraInfo() async throws {
        let result = try await scan()
        XCTAssertEqual(forwarded(.savedImage, in: result), ["meme.jpg", "sticker.png"])
    }

    func testReceivedVideos() async throws {
        let result = try await scan()
        XCTAssertEqual(forwarded(.receivedVideo, in: result), ["small-clip.mov"])
    }

    func testCameraMediaIsNotForwarded() async throws {
        let result = try await scan()
        let all = result.forwardedGroups.flatMap { names($0.items) }
        for name in ["camera.jpg", "gps-no-make.jpg", "big-no-exif.jpg", "hd-clip.mov",
                     "small-clip-with-location.mov", "trip-full.jpg"] {
            XCTAssertFalse(all.contains(name), "\(name) was flagged as forwarded")
        }
    }

    func testForwardedSizeAddsUp() async throws {
        let result = try await scan()
        let expected = result.forwardedGroups.flatMap(\.items).reduce(Int64(0)) { $0 + $1.bytes() }
        XCTAssertGreaterThan(expected, 0)
        XCTAssertEqual(result.forwardedBytes, expected)
    }

    // MARK: Screenshots

    func testScreenshotsByNameAndByTag() async throws {
        let result = try await scan()
        XCTAssertEqual(names(result.screenshots), ["Screenshot 2024-01-01 at 10.00.00.png", "capture.png"])
    }

    // MARK: Duplicates

    func testDuplicateGroupKeepsLargestCopy() async throws {
        #if targetEnvironment(simulator)
        throw XCTSkip("Vision image feature prints don't work in the iOS Simulator; run on a Mac or a device.")
        #endif
        let result = try await scan()
        XCTAssertEqual(result.duplicateGroups.count, 1)
        let group = try XCTUnwrap(result.duplicateGroups.first)
        XCTAssertEqual(group.keep.fileURL?.lastPathComponent, "trip-full.jpg")
        XCTAssertEqual(names(group.others), ["trip-copy1.jpg", "trip-copy2.jpg", "trip-copy3.jpg", "trip-copy4.jpg"])
        XCTAssertEqual(group.reclaimableBytes, group.others.reduce(0) { $0 + $1.bytes() })
    }

    func testSmallGroupsAndDifferentPhotosAreNotShown() async throws {
        let result = try await scan()
        let grouped = result.duplicateGroups.flatMap { names($0.all) }
        XCTAssertFalse(grouped.contains("pair-a.jpg"), "a pair has fewer than \(Scanner.minimumExtraCopies) extra copies")
        XCTAssertFalse(grouped.contains { $0.hasPrefix("distinct-") }, "different photos were grouped")
    }

    // MARK: Total

    func testTotalIsSumOfSections() async throws {
        let result = try await scan()
        XCTAssertEqual(result.totalBytes, result.forwardedBytes + result.duplicateBytes + result.screenshotBytes)
    }
}

// MARK: - Sample files

enum Fixtures {
    /// Photos and videos make() writes into Downloads (hidden, package, TV and text files excluded).
    static let mediaFileCount = 29 // 26 images + 3 videos

    static func make(in root: URL) async throws {
        let downloads = root.appendingPathComponent("Downloads")
        func f(_ name: String) -> URL { downloads.appendingPathComponent(name) }

        // Forwarded by file name (no camera info, small)
        try image(f("IMG-20240101-WA0001.jpg"), 1200, 900, pattern: 1)
        try image(f("WhatsApp Image 2024-01-01 at 10.00.00.jpeg"), 1200, 900, pattern: 2)
        try image(f("photo_2024-01-01_10-00-00.jpg"), 1200, 900, pattern: 3)
        try image(f("signal-2024-01-01-100000.jpg"), 1200, 900, pattern: 4)
        try image(f("FB_IMG_1234567.jpg"), 1200, 900, pattern: 5)
        try image(f("IMG-20240102-WA0002.jpg"), 4032, 3024, pattern: 6, make: "Apple")
        // Saved images: no camera info, no location, small
        try image(f("meme.jpg"), 1080, 1080, pattern: 7)
        try image(f("sticker.png"), 512, 512, pattern: 8, type: .png)
        // Not forwarded
        try image(f("camera.jpg"), 1600, 1200, pattern: 9, make: "Canon")
        try image(f("gps-no-make.jpg"), 1600, 1200, pattern: 10, gps: true)
        try image(f("big-no-exif.jpg"), 4000, 3000, pattern: 11)
        // Screenshots: by file name, and by the tag macOS writes
        try image(f("Screenshot 2024-01-01 at 10.00.00.png"), 2880, 1800, pattern: 12, type: .png)
        try image(f("capture.png"), 2880, 1800, pattern: 13, comment: "Screenshot", type: .png)
        // One shot in five copies: a full-size original and four smaller re-saves
        let tripDate = "2024:05:01 12:00:00"
        try image(f("trip/trip-full.jpg"), 3000, 2000, pattern: 20, make: "Apple", date: tripDate)
        for (index, quality) in [0.9, 0.7, 0.5, 0.8].enumerated() {
            try image(f("trip/trip-copy\(index + 1).jpg"), 1500, 1000, pattern: 20, make: "Apple", date: tripDate, quality: quality)
        }
        // A pair: only one extra copy
        try image(f("pair-a.jpg"), 2000, 1500, pattern: 30, make: "Apple", date: "2024:06:01 12:00:00")
        try image(f("pair-b.jpg"), 2000, 1500, pattern: 30, make: "Apple", date: "2024:06:01 12:00:00", quality: 0.6)
        // Different photos a second apart
        for index in 0..<6 {
            try image(f("distinct-\(index).jpg"), 2000, 1500, pattern: 40 + index, make: "Apple", date: "2024:07:01 12:00:0\(index)")
        }
        // Videos
        try await video(f("small-clip.mov"), 640, 360)
        try await video(f("hd-clip.mov"), 1920, 1080)
        try await video(f("small-clip-with-location.mov"), 640, 360, location: true)
        // Things the folder walk must skip
        try image(f(".hidden.jpg"), 800, 600, pattern: 50)
        try image(f("Old.photoslibrary/originals/inside.jpg"), 800, 600, pattern: 51)
        try image(f("TV/poster.jpg"), 800, 600, pattern: 52)
        try "not media".write(to: f("notes.txt"), atomically: true, encoding: .utf8)
    }

    /// A random arrangement of coloured shapes; the same pattern number draws the same picture.
    static func image(
        _ url: URL, _ width: Int, _ height: Int, pattern: Int,
        make: String? = nil, gps: Bool = false, comment: String? = nil, date: String? = nil,
        type: UTType = .jpeg, quality: Double = 0.9
    ) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        var rng = SeededRandom(seed: UInt64(pattern) &* 2_654_435_761 &+ 1)
        func colour() -> CGColor {
            CGColor(red: .random(in: 0...1, using: &rng), green: .random(in: 0...1, using: &rng),
                    blue: .random(in: 0...1, using: &rng), alpha: 1)
        }
        context.setFillColor(colour())
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let w = Double(width), h = Double(height)
        for _ in 0..<25 {
            context.setFillColor(colour())
            let rect = CGRect(x: .random(in: 0...w, using: &rng), y: .random(in: 0...h, using: &rng),
                              width: .random(in: w * 0.05...w * 0.4, using: &rng),
                              height: .random(in: h * 0.05...h * 0.4, using: &rng))
            if Bool.random(using: &rng) { context.fillEllipse(in: rect) } else { context.fill(rect) }
        }

        var properties: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: quality]
        if let make {
            properties[kCGImagePropertyTIFFDictionary] = [kCGImagePropertyTIFFMake: make, kCGImagePropertyTIFFModel: "Test"]
        }
        var exif: [CFString: Any] = [:]
        if let comment { exif[kCGImagePropertyExifUserComment] = comment }
        if let date { exif[kCGImagePropertyExifDateTimeOriginal] = date }
        if !exif.isEmpty { properties[kCGImagePropertyExifDictionary] = exif }
        if gps {
            properties[kCGImagePropertyGPSDictionary] = [
                kCGImagePropertyGPSLatitude: 37.33, kCGImagePropertyGPSLatitudeRef: "N",
                kCGImagePropertyGPSLongitude: 122.03, kCGImagePropertyGPSLongitudeRef: "W",
            ]
        }
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, context.makeImage()!, properties as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination), "could not write \(url.lastPathComponent)")
    }

    /// A one-second grey clip. With `location`, it carries the QuickTime location tag the
    /// iPhone Camera app writes.
    static func video(_ url: URL, _ width: Int, _ height: Int, location: Bool = false) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
        ])
        writer.add(input)
        if location {
            let item = AVMutableMetadataItem()
            item.identifier = .quickTimeMetadataLocationISO6709
            item.value = "+37.3300-122.0300+010.000/" as NSString
            writer.metadata = [item]
        }
        XCTAssertTrue(writer.startWriting(), "\(String(describing: writer.error))")
        writer.startSession(atSourceTime: .zero)

        for frame in 0..<10 {
            while !input.isReadyForMoreMediaData { try await Task.sleep(nanoseconds: 1_000_000) }
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, try XCTUnwrap(adaptor.pixelBufferPool), &buffer)
            let pixels = try XCTUnwrap(buffer)
            CVPixelBufferLockBaseAddress(pixels, [])
            memset(CVPixelBufferGetBaseAddress(pixels), 128, CVPixelBufferGetDataSize(pixels))
            CVPixelBufferUnlockBaseAddress(pixels, [])
            adaptor.append(pixels, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 10))
        }
        input.markAsFinished()
        await writer.finishWriting()
        XCTAssertEqual(writer.status, .completed, "\(String(describing: writer.error))")
    }
}

struct SeededRandom: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
