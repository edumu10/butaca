import SwiftUI

struct HomeRow: Identifiable {
    var ref: CatalogRef
    var items: [Meta]
    var id: CatalogRef { ref }
    var title: String {
        let kind = typeName(ref.catalog.type)
        guard let name = ref.catalog.name else { return kind }
        return "\(name) · \(kind)"
    }
}

/// Pide los catálogos de seis en seis y avisa según llegan, en el orden de los addons.
@MainActor
func loadRows(_ refs: [CatalogRef], extra: [(String, String)] = [],
              onUpdate: ([HomeRow], _ failures: Int) -> Void) async {
    var found: [Int: [Meta]] = [:]
    var failures = 0
    var next = 0

    await withTaskGroup(of: (Int, [Meta]?).self) { group in
        func enqueue(_ group: inout TaskGroup<(Int, [Meta]?)>) {
            guard next < refs.count else { return }
            let i = next
            let ref = refs[i]
            next += 1
            group.addTask { (i, try? await AddonClient.catalog(ref.addon, ref.catalog, extra: extra)) }
        }
        for _ in 0..<6 { enqueue(&group) }
        while let (i, items) = await group.next() {
            guard !Task.isCancelled else { return }
            if let items { found[i] = items.unique(by: \.key) } else { failures += 1 }
            onUpdate(refs.indices.compactMap { i in
                guard let items = found[i], !items.isEmpty else { return nil }
                return HomeRow(ref: refs[i], items: items)
            }, failures)
            enqueue(&group)
        }
    }
}

struct HomeView: View {
    @EnvironmentObject private var addons: AddonStore
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var updater: Updater
    @EnvironmentObject private var newEpisodes: NewEpisodesStore
    @State private var rows: [HomeRow] = []
    @State private var loadedKey: LoadKey?
    @State private var failures = 0
    @State private var attempt = 0

    @Environment(\.scenePhase) private var phase

    private struct EpisodesKey: Hashable {
        var addons: [Addon]
        var series: Set<String>
        var active: Bool
    }

    private struct LoadKey: Hashable {
        var addons: [Addon]
        var attempt: Int
    }

    private var loadKey: LoadKey { LoadKey(addons: addons.addons, attempt: attempt) }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 60) {
                if let release = updater.available { UpdateButton(release: release) }
                PlatformShelf()
                if !library.continueWatching.isEmpty { continueShelf }
                let new = newEpisodes.pending(library)
                if !new.isEmpty { NewEpisodesShelf(items: new) }
                ForEach(rows) { row in
                    Shelf(title: row.title, subtitle: row.ref.addon.manifest.name) {
                        ForEach(row.items.prefix(25), id: \.key) { PosterCard(meta: $0) }
                        NavigationLink(value: row.ref) {
                            Label("Ver todo", systemImage: "square.grid.2x2")
                                .frame(width: PosterCard.width, height: PosterCard.width * 1.5)
                        }
                        .buttonStyle(.card)
                    }
                }
                if failures > 0 && !rows.isEmpty {
                    Button("Reintentar \(failures) catálogos que fallaron") { retry() }
                }
            }
            .padding(.vertical, 40)
        }
        .scrollClipDisabled()
        .overlay { if rows.isEmpty && library.continueWatching.isEmpty { placeholder } }
        .task(id: loadKey) { await load() }
        .task(id: EpisodesKey(addons: addons.addons, series: Set(library.followedSeries.map(\.key)), active: phase == .active)) {
            if phase == .active { await newEpisodes.refresh(library, addons: addons.addons) }
        }
    }

    private var continueShelf: some View {
        Shelf(title: "Seguir viendo") {
            ForEach(library.continueWatching.prefix(20), id: \.key) { item in
                VStack(alignment: .leading, spacing: 16) {
                    NavigationLink(value: DirectPlay(target: PlayTarget(meta: item.meta, videoId: item.videoId, title: item.title))) {
                        RemoteImage(url: item.meta.background ?? item.meta.poster)
                            .frame(width: 400, height: 225)
                            .clipped()
                            .overlay(alignment: .bottom) {
                                ProgressView(value: item.fraction).padding(16)
                            }
                    }
                    .buttonStyle(.card)
                    .contextMenu {
                        Button("Quitar de Seguir viendo", role: .destructive) { library.forget(item) }
                    }
                    Text(item.title).font(.caption).lineLimit(1).foregroundStyle(.secondary)
                }
                .frame(width: 400)
            }
        }
    }

    @ViewBuilder private var placeholder: some View {
        if let error = addons.startupError {
            message("No se pudo conectar", error)
        } else if loadedKey != loadKey || !addons.isConfigured {
            ProgressView()
        } else if failures > 0 {
            message("Los addons no responden", "Comprueba la conexión a Internet.")
        } else {
            ContentUnavailableView("No hay catálogos", systemImage: "puzzlepiece.extension",
                                   description: Text("Añade un addon desde la pestaña Addons."))
        }
    }

    private func message(_ title: String, _ detail: String) -> some View {
        ContentUnavailableView {
            Label(title, systemImage: "wifi.exclamationmark")
        } description: {
            Text(detail)
        } actions: {
            Button("Reintentar") { retry() }
        }
    }

    private func retry() {
        Task {
            await addons.bootstrap()
            attempt += 1
        }
    }

    private func load() async {
        // Al volver de una ficha la tarea se repite; no hace falta pedirlo todo otra vez.
        let key = loadKey
        guard loadedKey != key else { return }
        let refs = key.addons.flatMap { a in
            a.manifest.catalogs.filter(\.isBrowsable).map { CatalogRef(addon: a, catalog: $0) }
        }
        failures = 0
        if refs.isEmpty { rows = [] }
        await loadRows(refs) { rows, failures in
            self.rows = rows
            self.failures = failures
        }
        guard !Task.isCancelled else { return }
        loadedKey = key
    }
}

struct CatalogGridView: View {
    var ref: CatalogRef
    @State private var items: [Meta] = []
    @State private var genre: String?
    @State private var loadedGenre: String?
    /// Elementos recibidos, repetidos incluidos: es lo que cuenta el addon para `skip`.
    @State private var received = 0
    /// Cambia al elegir otro género; descarta las respuestas anteriores.
    @State private var generation = 0
    @State private var loading = false
    @State private var finished = false
    @State private var error: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 40) {
                HStack {
                    Text(ref.catalog.name ?? typeName(ref.catalog.type)).font(.title2)
                    Spacer()
                    if !ref.catalog.genres.isEmpty {
                        Menu(genre ?? "Todos los géneros") {
                            Button("Todos los géneros") { genre = nil }
                            ForEach(ref.catalog.genres, id: \.self) { g in Button(g) { genre = g } }
                        }
                    }
                }
                .focusSection()
                PosterGrid(items: items, onNearEnd: { if error == nil { loadMore() } }) {
                    if loading && !items.isEmpty { ProgressView() }
                }
                if let error {
                    Text(error).foregroundStyle(.secondary)
                    Button("Reintentar") { loadMore() }
                } else if finished && items.isEmpty {
                    Text("No hay títulos.").foregroundStyle(.secondary)
                }
            }
        }
        .scrollClipDisabled()
        .overlay { if loading && items.isEmpty { ProgressView() } }
        .onAppear { start() }
        .onChange(of: genre) { start() }
    }

    /// Al volver de una ficha se llama otra vez: conserva la lista y el foco.
    private func start() {
        let key = genre ?? ""
        guard loadedGenre != key else { return }
        loadedGenre = key
        generation += 1
        items = []
        received = 0
        finished = false
        loading = false
        loadMore()
    }

    private func loadMore() {
        guard !loading, !finished else { return }
        loading = true
        error = nil
        let current = generation
        var extra: [(String, String)] = []
        if let genre { extra.append(("genre", genre)) }
        if received > 0 { extra.append(("skip", String(received))) }
        Task {
            do {
                let page = try await AddonClient.catalog(ref.addon, ref.catalog, extra: extra)
                guard current == generation else { return }
                let merged = (items + page).unique(by: \.key)
                finished = merged.count == items.count || !ref.catalog.supports("skip")
                received += page.count
                items = merged
            } catch {
                guard current == generation else { return }
                self.error = error.localizedDescription
            }
            loading = false
        }
    }
}
