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

/// Pide varios catálogos a la vez y conserva el orden de los addons.
func loadRows(_ refs: [CatalogRef], extra: [(String, String)] = []) async -> (rows: [HomeRow], failures: Int) {
    await withTaskGroup(of: (Int, [Meta]?).self) { group in
        for (i, ref) in refs.enumerated() {
            group.addTask { (i, try? await AddonClient.catalog(ref.addon, ref.catalog, extra: extra)) }
        }
        var found: [Int: [Meta]] = [:]
        var failures = 0
        for await (i, items) in group {
            if let items { found[i] = items.unique() } else { failures += 1 }
        }
        let rows = refs.indices.compactMap { i -> HomeRow? in
            guard let items = found[i], !items.isEmpty else { return nil }
            return HomeRow(ref: refs[i], items: items)
        }
        return (rows, failures)
    }
}

struct HomeView: View {
    @EnvironmentObject private var addons: AddonStore
    @EnvironmentObject private var library: LibraryStore
    @State private var rows: [HomeRow] = []
    @State private var loadedFor: [Addon]?
    @State private var failures = 0
    @State private var attempt = 0

    private struct LoadKey: Hashable {
        var addons: [Addon]
        var attempt: Int
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 60) {
                if !library.continueWatching.isEmpty { continueShelf }
                ForEach(rows) { row in
                    Shelf(title: row.title, subtitle: row.ref.addon.manifest.name) {
                        ForEach(row.items.prefix(25)) { PosterCard(meta: $0) }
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
        .task(id: LoadKey(addons: addons.addons, attempt: attempt)) { await load() }
    }

    private var continueShelf: some View {
        Shelf(title: "Seguir viendo") {
            ForEach(library.continueWatching.prefix(20), id: \.videoId) { item in
                VStack(alignment: .leading, spacing: 16) {
                    NavigationLink(value: PlayTarget(meta: item.meta, videoId: item.videoId, title: item.title)) {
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
        } else if loadedFor != addons.addons || (addons.addons.isEmpty && !hasSavedAddons) {
            ProgressView()
        } else if failures > 0 {
            message("Los addons no responden", "Comprueba la conexión a Internet.")
        } else {
            ContentUnavailableView("No hay catálogos", systemImage: "puzzlepiece.extension",
                                   description: Text("Añade un addon desde la pestaña Addons."))
        }
    }

    private var hasSavedAddons: Bool { UserDefaults.standard.data(forKey: "addons") != nil }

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
        let current = addons.addons
        let refs = current.flatMap { a in
            a.manifest.catalogs.filter(\.isBrowsable).map { CatalogRef(addon: a, catalog: $0) }
        }
        let result = await loadRows(refs)
        guard !Task.isCancelled else { return }
        rows = result.rows
        failures = result.failures
        loadedFor = current
    }
}

struct CatalogGridView: View {
    var ref: CatalogRef
    @State private var items: [Meta] = []
    @State private var genre: String?
    @State private var loadedGenre: String?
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
                PosterGrid(items: items) {
                    if !finished && !items.isEmpty && error == nil {
                        ProgressView().onAppear { Task { await loadMore() } }.id(items.count)
                    }
                }
                if let error {
                    Text(error).foregroundStyle(.secondary)
                    Button("Reintentar") { Task { await loadMore() } }
                }
            }
        }
        .scrollClipDisabled()
        .overlay { if loading && items.isEmpty { ProgressView() } }
        .task(id: genre) {
            // Al volver de una ficha la tarea se repite: conserva la lista y el foco.
            let key = genre ?? ""
            if loadedGenre == key && !items.isEmpty {
                loading = false
                return
            }
            loadedGenre = key
            items = []
            finished = false
            loading = false
            await loadMore()
        }
    }

    private func loadMore() async {
        guard !loading, !finished else { return }
        loading = true
        error = nil
        let requested = genre
        var extra: [(String, String)] = []
        if let requested { extra.append(("genre", requested)) }
        if !items.isEmpty { extra.append(("skip", String(items.count))) }
        do {
            let page = try await AddonClient.catalog(ref.addon, ref.catalog, extra: extra)
            // Si el género cambió mientras tanto, esta respuesta ya no sirve.
            guard requested == genre, !Task.isCancelled else { return }
            let merged = (items + page).unique()
            finished = merged.count == items.count || !ref.catalog.supports("skip")
            items = merged
        } catch {
            guard requested == genre, !Task.isCancelled else { return }
            self.error = error.localizedDescription
        }
        loading = false
    }
}
