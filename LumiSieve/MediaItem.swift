import AVFoundation
import ImageIO
import Photos
import os
import QuickLookThumbnailing
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// One photo or video, from the Photos library or from a folder on disk.
/// The scanner treats both the same way, so a copy in Downloads can match one in Photos.
struct MediaItem: Identifiable, @unchecked Sendable {
    enum Origin {
        case library(PHAsset)
        case file(URL, folder: String)
    }

    let id: String
    let origin: Origin
    let isVideo: Bool
    let pixelWidth: Int
    let pixelHeight: Int
    let date: Date?
    let hasLocation: Bool
    let isScreenshot: Bool
    let isFavorite: Bool
    /// Read up front for files. For library items these are looked up only when needed.
    private let knownFilename: String?
    private let knownCameraInfo: Bool?
    private let knownBytes: Int64?

    var asset: PHAsset? {
        if case let .library(asset) = origin { return asset }
        return nil
    }

    var fileURL: URL? {
        if case let .file(url, _) = origin { return url }
        return nil
    }

    var isFromLibrary: Bool { asset != nil }
    var longestSide: Int { max(pixelWidth, pixelHeight) }

    /// "Photos" or the folder the file was found in.
    var placeLabel: String {
        switch origin {
        case .library: "Photos"
        case let .file(_, folder): folder
        }
    }

    func filename() -> String? {
        if let knownFilename { return knownFilename }
        guard let asset else { return nil }
        let resources = PHAssetResource.assetResources(for: asset)
        let main = resources.first { $0.type == .photo || $0.type == .video } ?? resources.first
        return main?.originalFilename
    }

    func bytes() -> Int64 {
        if let knownBytes { return knownBytes }
        return asset.map(librarySize(of:)) ?? 0
    }

    /// The type of the original file (public.jpeg, public.png, public.heic…), if known.
    func originalType() -> String? {
        switch origin {
        case let .library(asset):
            let resources = PHAssetResource.assetResources(for: asset)
            let main = resources.first { $0.type == .photo || $0.type == .video } ?? resources.first
            return main?.uniformTypeIdentifier
        case let .file(url, _):
            return UTType(filenameExtension: url.pathExtension)?.identifier
        }
    }

    /// A screenshot that came from someone else rather than from this device. iPhones and
    /// iPads save their own screenshots as PNG or HEIC; messaging apps recompress what they
    /// pass on, almost always to JPEG.
    func isReceivedScreenshot() -> Bool {
        guard isScreenshot, isFromLibrary else { return false }
        return originalType() == UTType.jpeg.identifier
    }

    /// true if the original has a camera make, model or lens; false if none;
    /// nil if we can't tell (for example the photo is only in iCloud).
    func cameraInfo() async -> Bool? {
        if let knownCameraInfo { return knownCameraInfo }
        guard let asset else { return nil }
        let data: Data? = await withCheckedContinuation { continuation in
            let options = PHImageRequestOptions()
            options.version = .original
            options.isNetworkAccessAllowed = false
            PHImageManager.default().requestImageDataAndOrientation(for: asset, options: options) { data, _, _, _ in
                continuation.resume(returning: data)
            }
        }
        // Only the headers are read; the pool frees the image data straight away rather
        // than when the scan ends.
        return autoreleasepool {
            guard let data, let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
            return ImageMetadata(source: source)?.hasCameraInfo
        }
    }

    /// A small image for comparing photos. Never downloads from iCloud, and gives up after a
    /// few seconds: Photos occasionally never answers for one picture.
    func scanImage() async -> CGImage? {
        switch origin {
        case let .library(asset):
            let manager = PHImageManager.default()
            let requestID = OSAllocatedUnfairLock(initialState: PHInvalidImageRequestID)
            let (image, timedOut) = await waitAtMost(8, fallback: nil as CGImage?, onTimeout: {
                manager.cancelImageRequest(requestID.withLock { $0 })
            }) { done in
                let options = PHImageRequestOptions()
                options.deliveryMode = .highQualityFormat
                options.resizeMode = .fast
                options.isNetworkAccessAllowed = false
                let id = manager.requestImage(
                    for: asset,
                    targetSize: CGSize(width: 300, height: 300),
                    contentMode: .aspectFit,
                    options: options
                ) { image, _ in
                    #if os(macOS)
                    done(image?.cgImage(forProposedRect: nil, context: nil, hints: nil))
                    #else
                    done(image?.cgImage)
                    #endif
                }
                requestID.withLock { $0 = id }
            }
            #if DEBUG
            if timedOut { print("LumiSieve: Photos didn't send a preview in 8 s; skipped one picture") }
            #endif
            return image
        case let .file(url, _):
            if isVideo { return await videoFrame(url, maxSide: 300) }
            return downsampledImage(url, maxSide: 300)
        }
    }

    /// A large image for the viewer. May download from iCloud, since the user asked to see it.
    func fullImage(maxSide: CGFloat = 2400) async -> PlatformImage? {
        switch origin {
        case let .library(asset):
            return await withCheckedContinuation { continuation in
                let options = PHImageRequestOptions()
                options.deliveryMode = .highQualityFormat
                options.isNetworkAccessAllowed = true
                PHImageManager.default().requestImage(
                    for: asset,
                    targetSize: CGSize(width: maxSide, height: maxSide),
                    contentMode: .aspectFit,
                    options: options
                ) { image, _ in
                    continuation.resume(returning: image)
                }
            }
        case let .file(url, _):
            guard let cgImage = isVideo ? await videoFrame(url, maxSide: maxSide) : downsampledImage(url, maxSide: maxSide)
            else { return nil }
            #if os(macOS)
            return NSImage(cgImage: cgImage, size: .zero)
            #else
            return UIImage(cgImage: cgImage)
            #endif
        }
    }

    /// Something to play, for videos.
    func playerItem() async -> AVPlayerItem? {
        switch origin {
        case let .library(asset):
            return await withCheckedContinuation { continuation in
                let options = PHVideoRequestOptions()
                options.isNetworkAccessAllowed = true
                options.deliveryMode = .automatic
                PHImageManager.default().requestPlayerItem(forVideo: asset, options: options) { item, _ in
                    continuation.resume(returning: item)
                }
            }
        case let .file(url, _):
            return AVPlayerItem(url: url)
        }
    }

    /// A thumbnail for display.
    func thumbnail(side: CGFloat = 200) async -> PlatformImage? {
        switch origin {
        case let .library(asset):
            return await loadThumbnail(for: asset, side: side)
        case let .file(url, _):
            let request = QLThumbnailGenerator.Request(
                fileAt: url,
                size: CGSize(width: side, height: side),
                scale: 2,
                representationTypes: .thumbnail
            )
            guard let cgImage = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request).cgImage
            else { return nil }
            #if os(macOS)
            return NSImage(cgImage: cgImage, size: .zero)
            #else
            return UIImage(cgImage: cgImage)
            #endif
        }
    }
}

extension MediaItem {
    /// For tests: a picture with known details and no file behind it.
    init(testID: String, bytes: Int64) {
        self.init(
            id: testID,
            origin: .file(URL(fileURLWithPath: "/nonexistent/\(testID).jpg"), folder: "Test"),
            isVideo: false,
            pixelWidth: 1080,
            pixelHeight: 1080,
            date: nil,
            hasLocation: false,
            isScreenshot: false,
            isFavorite: false,
            knownFilename: "\(testID).jpg",
            knownCameraInfo: false,
            knownBytes: bytes
        )
    }

    init(asset: PHAsset) {
        self.init(
            id: asset.localIdentifier,
            origin: .library(asset),
            isVideo: asset.mediaType == .video,
            pixelWidth: asset.pixelWidth,
            pixelHeight: asset.pixelHeight,
            date: asset.creationDate,
            hasLocation: asset.location != nil,
            isScreenshot: asset.mediaSubtypes.contains(.photoScreenshot),
            isFavorite: asset.isFavorite,
            knownFilename: nil,
            knownCameraInfo: nil,
            knownBytes: nil
        )
    }

    /// Reads a file's metadata (headers only, not the whole image). nil if it isn't
    /// a photo or video, or can't be read.
    static func fromFile(_ url: URL, folder: String) async -> MediaItem? {
        let values = try? url.resourceValues(forKeys: [.contentTypeKey, .totalFileAllocatedSizeKey, .fileSizeKey, .creationDateKey])
        guard let type = values?.contentType else { return nil }
        let bytes = Int64(values?.totalFileAllocatedSize ?? values?.fileSize ?? 0)
        let name = url.lastPathComponent
        let lower = name.lowercased()

        if type.conforms(to: .image) {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let meta = ImageMetadata(source: source)
            else { return nil }
            return MediaItem(
                id: url.path,
                origin: .file(url, folder: folder),
                isVideo: false,
                pixelWidth: meta.width,
                pixelHeight: meta.height,
                date: meta.dateTaken ?? values?.creationDate,
                hasLocation: meta.hasLocation,
                isScreenshot: lower.hasPrefix("screenshot") || lower.hasPrefix("screen shot") || meta.isScreenshot,
                isFavorite: false,
                knownFilename: name,
                knownCameraInfo: meta.hasCameraInfo,
                knownBytes: bytes
            )
        }

        if type.conforms(to: .movie) {
            let asset = AVURLAsset(url: url)
            var size = CGSize.zero
            if let track = try? await asset.loadTracks(withMediaType: .video).first,
               let natural = try? await track.load(.naturalSize) {
                size = natural
            }
            // iPhones write the QuickTime ISO 6709 tags; Android and other cameras often
            // write the 3GPP "loci" tag instead. Any of them means the clip was filmed somewhere.
            let metadata = (try? await asset.load(.metadata)) ?? []
            let locationTags: Set<AVMetadataIdentifier> = [
                .quickTimeMetadataLocationISO6709,
                .quickTimeUserDataLocationISO6709,
                .commonIdentifierLocation,
                AVMetadataIdentifier(rawValue: "udta/loci"),
            ]
            let hasLocation = metadata.contains { item in
                item.commonKey == .commonKeyLocation || item.identifier.map(locationTags.contains) == true
            }
            let created = try? await asset.load(.creationDate)?.load(.dateValue)
            return MediaItem(
                id: url.path,
                origin: .file(url, folder: folder),
                isVideo: true,
                pixelWidth: Int(abs(size.width)),
                pixelHeight: Int(abs(size.height)),
                date: created ?? values?.creationDate,
                hasLocation: hasLocation,
                isScreenshot: false,
                isFavorite: false,
                knownFilename: name,
                knownCameraInfo: nil,
                knownBytes: bytes
            )
        }
        return nil
    }
}

private func downsampledImage(_ url: URL, maxSide: CGFloat) -> CGImage? {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
    let options: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceThumbnailMaxPixelSize: maxSide,
    ]
    return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
}

private func videoFrame(_ url: URL, maxSide: CGFloat) async -> CGImage? {
    let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
    generator.appliesPreferredTrackTransform = true
    generator.maximumSize = CGSize(width: maxSide, height: maxSide)
    return try? await generator.image(at: CMTime(seconds: 0.5, preferredTimescale: 600)).image
}

/// The parts of an image's metadata the scanner uses.
struct ImageMetadata {
    let width: Int
    let height: Int
    let hasCameraInfo: Bool
    let hasLocation: Bool
    let isScreenshot: Bool
    let dateTaken: Date?

    init?(source: CGImageSource) {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else { return nil }
        let tiff = properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
        let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        width = properties[kCGImagePropertyPixelWidth] as? Int ?? 0
        height = properties[kCGImagePropertyPixelHeight] as? Int ?? 0
        hasCameraInfo = tiff[kCGImagePropertyTIFFMake] != nil
            || tiff[kCGImagePropertyTIFFModel] != nil
            || exif[kCGImagePropertyExifLensMake] != nil
            || exif[kCGImagePropertyExifLensModel] != nil
        hasLocation = properties[kCGImagePropertyGPSDictionary] != nil
        // macOS writes "Screenshot" into the user comment of screen captures.
        isScreenshot = (exif[kCGImagePropertyExifUserComment] as? String) == "Screenshot"
        dateTaken = (exif[kCGImagePropertyExifDateTimeOriginal] as? String).flatMap {
            Self.exifDate.date(from: $0)
        }
    }

    private static let exifDate: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy:MM:dd HH:mm:ss"
        return formatter
    }()
}

/// Bytes a library asset takes on disk, across all its resources (original, edits,
/// Live Photo video). PhotoKit has no public size API; `fileSize` on PHAssetResource
/// is the common approach.
func librarySize(of asset: PHAsset) -> Int64 {
    PHAssetResource.assetResources(for: asset).reduce(0) { total, resource in
        total + ((resource.value(forKey: "fileSize") as? NSNumber)?.int64Value ?? 0)
    }
}
