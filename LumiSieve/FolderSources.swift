import Foundation
import UniformTypeIdentifiers

/// Folders to scan alongside the Photos library.
///
/// On the Mac, Downloads, Pictures and Movies are on by default: the sandbox lets the app
/// into those through its entitlements. Any other folder or drive needs the user to pick
/// it once; the choice is kept as a security-scoped bookmark. On iPhone and iPad only
/// picked folders apply.
@MainActor
@Observable
final class FolderSources {
    struct Folder: Identifiable, Hashable {
        let url: URL
        let isStandard: Bool
        var id: String { url.path }
        var name: String { FileManager.default.displayName(atPath: url.path) }
    }

    private(set) var picked: [Folder] = []
    private var disabled: Set<String>

    private static let bookmarksKey = "pickedFolderBookmarks"
    private static let disabledKey = "disabledStandardFolders"

    init() {
        disabled = Set(UserDefaults.standard.stringArray(forKey: Self.disabledKey) ?? [])
        let bookmarks = UserDefaults.standard.array(forKey: Self.bookmarksKey) as? [Data] ?? []
        picked = bookmarks.compactMap { data in
            var stale = false
            guard let url = try? URL(resolvingBookmarkData: data, options: Self.resolveOptions, bookmarkDataIsStale: &stale)
            else { return nil }
            _ = url.startAccessingSecurityScopedResource()
            return Folder(url: url, isStandard: false)
        }
        if picked.count != bookmarks.count { saveBookmarks() }
    }

    /// Downloads, Pictures and Movies in the user's real home folder (Mac only).
    var standard: [Folder] {
        #if os(macOS)
        guard let home = getpwuid(getuid())?.pointee.pw_dir else { return [] }
        let homeURL = URL(fileURLWithPath: String(cString: home), isDirectory: true)
        return ["Downloads", "Pictures", "Movies"].map {
            Folder(url: homeURL.appendingPathComponent($0, isDirectory: true), isStandard: true)
        }
        #else
        return []
        #endif
    }

    /// Everything the next scan should look in.
    var active: [Folder] {
        standard.filter { !disabled.contains($0.id) } + picked
    }

    func isEnabled(_ folder: Folder) -> Bool { !disabled.contains(folder.id) }

    func setEnabled(_ folder: Folder, _ enabled: Bool) {
        if enabled { disabled.remove(folder.id) } else { disabled.insert(folder.id) }
        UserDefaults.standard.set(Array(disabled), forKey: Self.disabledKey)
    }

    func add(_ url: URL) {
        guard !picked.contains(where: { $0.id == url.path }) else { return }
        _ = url.startAccessingSecurityScopedResource()
        picked.append(Folder(url: url, isStandard: false))
        saveBookmarks()
    }

    func remove(_ folder: Folder) {
        folder.url.stopAccessingSecurityScopedResource()
        picked.removeAll { $0.id == folder.id }
        saveBookmarks()
    }

    private func saveBookmarks() {
        let data = picked.compactMap {
            try? $0.url.bookmarkData(options: Self.createOptions, includingResourceValuesForKeys: nil, relativeTo: nil)
        }
        UserDefaults.standard.set(data, forKey: Self.bookmarksKey)
    }

    #if os(macOS)
    private static let createOptions: URL.BookmarkCreationOptions = .withSecurityScope
    private static let resolveOptions: URL.BookmarkResolutionOptions = .withSecurityScope
    #else
    private static let createOptions: URL.BookmarkCreationOptions = []
    private static let resolveOptions: URL.BookmarkResolutionOptions = []
    #endif
}

/// Every photo and video file under the given folders, each listed once even when
/// folders overlap. Skips hidden files and packages, so the Photos library inside
/// Pictures isn't counted twice, plus the TV and Music app libraries in Movies.
nonisolated func mediaFiles(in folders: [URL]) -> [(url: URL, folder: String)] {
    let keys: Set<URLResourceKey> = [.contentTypeKey, .isRegularFileKey, .isDirectoryKey]
    let skippedFolders: Set<String> = ["TV", "Music"]
    var seen = Set<String>()
    var found: [(URL, String)] = []

    for folder in folders {
        let label = FileManager.default.displayName(atPath: folder.path)
        guard let enumerator = FileManager.default.enumerator(
            at: folder.resolvingSymlinksInPath(),
            includingPropertiesForKeys: Array(keys),
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else { continue }

        while let url = enumerator.nextObject() as? URL {
            guard let values = try? url.resourceValues(forKeys: keys) else { continue }
            if values.isDirectory == true {
                if enumerator.level == 1, skippedFolders.contains(url.lastPathComponent) {
                    enumerator.skipDescendants()
                }
                continue
            }
            guard values.isRegularFile == true,
                  let type = values.contentType,
                  type.conforms(to: .image) || type.conforms(to: .movie),
                  seen.insert(url.standardizedFileURL.path).inserted
            else { continue }
            found.append((url, label))
        }
    }
    return found
}
