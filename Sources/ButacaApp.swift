import AVFoundation
import SwiftUI

@main
struct ButacaApp: App {
    @StateObject private var addons: AddonStore
    @StateObject private var library = LibraryStore()
    @StateObject private var server: AddonServer
    @StateObject private var updater = Updater()
    @Environment(\.scenePhase) private var phase

    init() {
        let store = AddonStore()
        _addons = StateObject(wrappedValue: store)
        _server = StateObject(wrappedValue: AddonServer(store: store))
        URLCache.shared = URLCache(memoryCapacity: 64 << 20, diskCapacity: 256 << 20)
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(addons)
                .environmentObject(library)
                .environmentObject(server)
                .environmentObject(updater)
                .onChange(of: phase, initial: true) { _, phase in
                    // tvOS corta la conexión al suspender la app, así que se abre de nuevo al volver.
                    if phase == .active {
                        server.start()
                        if !isTesting { Task { await updater.activated() } }
                    } else if phase == .background { server.stop() }
                }
                .overlay { if updater.installing { InstallingView(message: updater.message) } }
                .preferredColorScheme(.dark)
                .task {
                    await addons.bootstrap()
                    await addons.addSubtitlesOnce()
                    await addons.refresh()
                }
        }
    }
}

/// Las pruebas se ejecutan dentro de la app, que no debe intentar actualizarse mientras tanto.
private let isTesting = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil

private struct InstallingView: View {
    var message: String?

    var body: some View {
        VStack(spacing: 40) {
            ProgressView()
            Text(message ?? "").font(.title3).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.black)
        .ignoresSafeArea()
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
                .navigationDestination(for: DirectPlay.self) { SourcesView(target: $0.target, direct: true) }
                .navigationDestination(for: Platform.self) { PlatformView(platform: $0) }
                .navigationDestination(for: CatalogRef.self) { CatalogGridView(ref: $0) }
        }
    }
}
