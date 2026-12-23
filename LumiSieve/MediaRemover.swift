import Foundation
import Photos

/// Removes pictures: Photos items go to Recently Deleted (the system asks the user first),
/// files go to the Trash. Both can be recovered for a while.
struct MediaRemover {
    /// How a file is removed. Moves it to the Trash; tests swap in something harmless.
    var trashFile: (URL) throws -> Void = { url in
        try FileManager.default.trashItem(at: url, resultingItemURL: nil)
    }

    /// Removes `items` and returns the ids of those actually removed. Photos the user
    /// declined to delete, and files that couldn't be moved, aren't in it.
    func remove(_ items: [MediaItem]) async -> Set<String> {
        var done = Set<String>()
        let assets = items.compactMap(\.asset)
        if !assets.isEmpty {
            do {
                try await PHPhotoLibrary.shared().performChanges {
                    PHAssetChangeRequest.deleteAssets(assets as NSArray)
                }
                done.formUnion(items.filter(\.isFromLibrary).map(\.id))
            } catch {
                // Declined or failed: those photos stay.
            }
        }
        for item in items {
            guard let url = item.fileURL else { continue }
            if (try? trashFile(url)) != nil { done.insert(item.id) }
        }
        return done
    }
}
