import AVFoundation
import SwiftUI

@main
struct ButacaApp: App {
    @StateObject private var addons = AddonStore()
    @StateObject private var library = LibraryStore()

    init() {
        URLCache.shared = URLCache(memoryCapacity: 64 << 20, diskCapacity: 256 << 20)
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(addons)
                .environmentObject(library)
                .preferredColorScheme(.dark)
                .task {
                    await addons.bootstrap()
                    await addons.refresh()
                }
        }
    }
}

struct RootView: View {
    var body: some View {
        TabView {
            Screen { HomeView() }.tabItem { Label("Inicio", systemImage: "house") }
            Screen { SearchView() }.tabItem { Label("Buscar", systemImage: "magnifyingglass") }
            Screen { LibraryView() }.tabItem { Label("Mi lista", systemImage: "bookmark") }
            Screen { AddonsView() }.tabItem { Label("Addons", systemImage: "puzzlepiece.extension") }
        }
    }
}

struct CatalogRef: Hashable {
    var addon: Addon
    var catalog: Catalog
}

/// Cada pestaña tiene su propia pila de navegación con los mismos destinos.
struct Screen<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        NavigationStack {
            content
                .navigationDestination(for: Meta.self) { DetailView(preview: $0) }
                .navigationDestination(for: PlayTarget.self) { SourcesView(target: $0) }
                .navigationDestination(for: CatalogRef.self) { CatalogGridView(ref: $0) }
        }
    }
}
