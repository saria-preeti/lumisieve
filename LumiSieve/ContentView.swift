import SwiftUI

struct ContentView: View {
    @State private var library = PhotoLibrary()

    var body: some View {
        Group {
            switch library.access {
            case .notAsked:
                VStack(spacing: 20) {
                    Image(systemName: "sparkles.rectangle.stack.fill")
                        .font(.system(size: 72))
                        .foregroundStyle(.tint)
                        .symbolRenderingMode(.hierarchical)
                    Text("Welcome to LumiSieve")
                        .font(.largeTitle.bold())
                    Text("LumiSieve looks through your photos to find what you can remove. Everything happens on this device: nothing is uploaded.")
                        .font(.title3)
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: 460)
                    Button {
                        Task { await library.requestAccess() }
                    } label: {
                        Text("Allow Photo Access")
                            .font(.title3.weight(.semibold))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 4)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .keyboardShortcut(.defaultAction)
                }
                .padding(32)
            case .denied:
                ContentUnavailableView(
                    "Photo access is off",
                    systemImage: "lock.slash",
                    description: Text("Allow LumiSieve to access Photos in Settings to continue.")
                )
            case .authorized:
                CleanupFlowView(library: library)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        #if os(macOS)
        .frame(minWidth: 720, minHeight: 560)
        #endif
        .tint(.indigo)
        .task { library.refreshStatus() }
    }
}

#Preview {
    ContentView()
}
