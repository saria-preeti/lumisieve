import Photos
import SwiftUI

struct ContentView: View {
    @State private var library = PhotoLibrary()

    var body: some View {
        Group {
            switch library.access {
            case .notAsked:
                VStack(spacing: 16) {
                    Image(systemName: "photo.stack")
                        .font(.system(size: 56))
                        .foregroundStyle(.tint)
                    Text("LumiSieve")
                        .font(.largeTitle.bold())
                    Text("LumiSieve needs to see your photos to find what you can remove. Nothing leaves your device.")
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.secondary)
                    Button("Allow Photo Access") {
                        Task { await library.requestAccess() }
                    }
                    .buttonStyle(.borderedProminent)
                }
                .padding()
            case .denied:
                ContentUnavailableView(
                    "Photo access is off",
                    systemImage: "lock.slash",
                    description: Text("Allow LumiSieve to access Photos in Settings to continue.")
                )
            case .authorized:
                PhotoGridView(library: library)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task { library.refreshStatus() }
    }
}

struct PhotoGridView: View {
    let library: PhotoLibrary
    private let columns = [GridItem(.adaptive(minimum: 96), spacing: 4)]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("\(library.photoCount) photos · \(library.videoCount) videos")
                .font(.headline)
            ScrollView {
                LazyVGrid(columns: columns, spacing: 4) {
                    ForEach(library.assets, id: \.localIdentifier) { asset in
                        ThumbnailView(asset: asset)
                    }
                }
            }
        }
        .padding()
    }
}

struct ThumbnailView: View {
    let asset: PHAsset
    @State private var image: PlatformImage?

    var body: some View {
        ZStack {
            Rectangle().fill(.quaternary)
            if let image {
                Image(platform: image)
                    .resizable()
                    .scaledToFill()
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .clipped()
        .task(id: asset.localIdentifier) {
            image = await loadThumbnail(for: asset)
        }
    }
}

#Preview {
    ContentView()
}
