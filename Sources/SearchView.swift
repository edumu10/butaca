import SwiftUI

struct SearchView: View {
    @EnvironmentObject private var addons: AddonStore
    @State private var query = ""
    @State private var rows: [HomeRow] = []
    @State private var searched = ""

    private var term: String { query.trimmingCharacters(in: .whitespaces) }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 60) {
                ForEach(rows) { row in
                    Shelf(title: row.title, subtitle: row.ref.addon.manifest.name) {
                        ForEach(row.items) { PosterCard(meta: $0) }
                    }
                }
                if rows.isEmpty && !term.isEmpty {
                    if searched == term {
                        ContentUnavailableView.search(text: term)
                    } else {
                        ProgressView().frame(maxWidth: .infinity)
                    }
                }
            }
            .padding(.vertical, 40)
        }
        .scrollClipDisabled()
        .searchable(text: $query, prompt: "Películas, series…")
        .task(id: term) { await search() }
    }

    private func search() async {
        let wanted = term
        guard !wanted.isEmpty else {
            rows = []
            searched = ""
            return
        }
        guard wanted != searched else { return }
        // Espera a que se deje de escribir; al cambiar el texto la tarea se cancela.
        try? await Task.sleep(for: .milliseconds(450))
        guard !Task.isCancelled else { return }
        let refs = addons.addons.flatMap { a in
            a.manifest.catalogs.filter(\.isSearchable).map { CatalogRef(addon: a, catalog: $0) }
        }
        let result = await loadRows(refs, extra: [("search", wanted)])
        guard !Task.isCancelled else { return }
        rows = result.rows
        searched = wanted
    }
}

struct LibraryView: View {
    @EnvironmentObject private var library: LibraryStore

    var body: some View {
        if library.items.isEmpty {
            ContentUnavailableView("Tu lista está vacía", systemImage: "bookmark",
                                   description: Text("Guarda títulos desde su ficha para encontrarlos aquí."))
        } else {
            ScrollView {
                PosterGrid(items: library.items) { EmptyView() }.padding(.vertical, 40)
            }
            .scrollClipDisabled()
        }
    }
}

struct AddonsView: View {
    @EnvironmentObject private var store: AddonStore
    @State private var address = ""
    @State private var busy = false
    @State private var error: String?
    @State private var removing: Addon?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 40) {
                Text("Añadir addon").font(.headline)
                HStack(spacing: 30) {
                    TextField("https://…/manifest.json", text: $address)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .onSubmit(install)
                    Button("Instalar", action: install).disabled(busy || address.isEmpty)
                }
                if busy { ProgressView() }
                if let error { Text(error).foregroundStyle(.red) }
                Text("Instalados").font(.headline)
                if store.addons.isEmpty { Text("Ninguno").foregroundStyle(.secondary) }
                ForEach(store.addons) { addon in
                    Button { removing = addon } label: { row(addon) }
                }
                Text("Pulsa un addon para quitarlo. Butaca no aloja ni incluye vídeos: el contenido depende de los addons que añadas.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding(.vertical, 40)
        }
        .scrollClipDisabled()
        .alert("¿Quitar \(removing?.manifest.name ?? "")?",
               isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
               presenting: removing) { addon in
            Button("Quitar", role: .destructive) { store.remove(addon) }
            Button("Cancelar", role: .cancel) {}
        }
    }

    private func row(_ addon: Addon) -> some View {
        HStack(spacing: 30) {
            RemoteImage(url: addon.manifest.logo, symbol: "puzzlepiece.extension", mode: .fit)
                .frame(width: 90, height: 90)
            VStack(alignment: .leading) {
                Text("\(addon.manifest.name) \(addon.manifest.version)")
                if let d = addon.manifest.description {
                    Text(d).font(.caption).lineLimit(2).foregroundStyle(.secondary)
                }
            }
            Spacer()
        }
    }

    private func install() {
        guard !busy, !address.isEmpty else { return }
        busy = true
        error = nil
        Task {
            do {
                try await store.install(address)
                address = ""
            } catch {
                self.error = error.localizedDescription
            }
            busy = false
        }
    }
}
