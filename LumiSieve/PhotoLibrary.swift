import Photos
import SwiftUI

#if os(macOS)
import AppKit
typealias PlatformImage = NSImage
#else
import UIKit
typealias PlatformImage = UIImage
#endif

extension Image {
    init(platform image: PlatformImage) {
        #if os(macOS)
        self.init(nsImage: image)
        #else
        self.init(uiImage: image)
        #endif
    }
}

/// Reads the user's photo library through PhotoKit: asks for access and lists the photos and videos.
@MainActor
@Observable
final class PhotoLibrary {
    enum Access {
        case notAsked
        case denied
        case authorized
    }

    private(set) var access: Access = .notAsked
    private(set) var assets: [PHAsset] = []
    private(set) var photoCount = 0
    private(set) var videoCount = 0

    /// Reads the current permission without showing a prompt.
    func refreshStatus() {
        switch PHPhotoLibrary.authorizationStatus(for: .readWrite) {
        case .authorized, .limited:
            access = .authorized
            loadAssets()
        case .denied, .restricted:
            access = .denied
        default:
            access = .notAsked
        }
    }

    /// Shows the system permission prompt, then updates the state.
    func requestAccess() async {
        _ = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        refreshStatus()
    }

    private func loadAssets() {
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        let result = PHAsset.fetchAssets(with: options)

        var list: [PHAsset] = []
        list.reserveCapacity(result.count)
        var photos = 0
        var videos = 0
        result.enumerateObjects { asset, _, _ in
            list.append(asset)
            if asset.mediaType == .video {
                videos += 1
            } else {
                photos += 1
            }
        }
        assets = list
        photoCount = photos
        videoCount = videos
    }
}

/// Loads a square thumbnail for one asset, including iCloud photos when needed.
func loadThumbnail(for asset: PHAsset, side: CGFloat = 200) async -> PlatformImage? {
    await withCheckedContinuation { continuation in
        let options = PHImageRequestOptions()
        options.deliveryMode = .highQualityFormat
        options.isNetworkAccessAllowed = true
        PHImageManager.default().requestImage(
            for: asset,
            targetSize: CGSize(width: side, height: side),
            contentMode: .aspectFill,
            options: options
        ) { image, _ in
            continuation.resume(returning: image)
        }
    }
}
