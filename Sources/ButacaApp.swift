import AVFoundation
import SwiftUI

@main
struct ButacaApp: App {
    @StateObject private var addons: AddonStore
    @StateObject private var library: LibraryStore
    @StateObject private var server: AddonServer
    @StateObject private var updater: Updater
    @StateObject private var newEpisodes = NewEpisodesStore()
    @Environment(\.scenePhase) private var phase

    init() {
        let store = AddonStore()
        _addons = StateObject(wrappedValue: store)
        let library = LibraryStore()
        _library = StateObject(wrappedValue: library)
        let updater = Updater()
        _updater = StateObject(wrappedValue: updater)
        let server = AddonServer(store: store, library: library)
        // El permiso no se puede mostrar encima de un vídeo.
        server.isBusy = { updater.playing }
        _server = StateObject(wrappedValue: server)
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
                .environmentObject(newEpisodes)
                .modifier(ApprovalPrompt(server: server))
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

/// La página del navegador no pide contraseña: la copia, que lleva claves, se autoriza desde el sofá.
/// No es una alerta porque tvOS pone el foco en aceptar, y una pulsación perdida no debe hacerlo.
private struct ApprovalPrompt: ViewModifier {
    @ObservedObject var server: AddonServer
    @FocusState private var refuse: Bool

    func body(content: Content) -> some View {
        content.fullScreenCover(item: Binding(get: { server.approval }, set: { new in
            if new == nil, let approval = server.approval { server.decide(false, approval.id) }
        })) { approval in
            VStack(spacing: 40) {
                Text(approval.title).font(.title2).bold()
                Text(approval.message).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 1000)
                HStack(spacing: 40) {
                    Button("No") { server.decide(false, approval.id) }.focused($refuse)
                    Button(approval.button) { server.decide(true, approval.id) }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .presentationBackground(.regularMaterial)
            .defaultFocus($refuse, true)
        }
    }
}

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
