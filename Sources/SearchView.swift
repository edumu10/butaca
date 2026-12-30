import SwiftUI

struct SearchView: View {
    @EnvironmentObject private var addons: AddonStore
    @State private var query = ""
    @State private var rows: [HomeRow] = []
    @State private var failures = 0
    @State private var attempt = 0
    @State private var searched: SearchKey?

    private struct SearchKey: Hashable {
        var term: String
        var addons: [Addon]
        var attempt: Int
    }

    private var key: SearchKey { SearchKey(term: term, addons: addons.addons, attempt: attempt) }
    private var term: String { query.trimmingCharacters(in: .whitespaces) }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 60) {
                ForEach(rows) { row in
                    Shelf(title: row.title, subtitle: row.ref.addon.manifest.name) {
                        ForEach(row.items, id: \.key) { PosterCard(meta: $0) }
                    }
                }
                if rows.isEmpty && !term.isEmpty {
                    if searched != key {
                        ProgressView().frame(maxWidth: .infinity)
                    } else if !addons.addons.contains(where: { $0.manifest.catalogs.contains(where: \.isSearchable) }) {
                        Text("Ninguno de tus addons permite buscar.").foregroundStyle(.secondary)
                    } else if failures == 0 {
                        ContentUnavailableView.search(text: term)
                    }
                }
                if searched == key && failures > 0 {
                    Text("Algunos addons no han respondido (\(failures)).").foregroundStyle(.secondary)
                    Button("Reintentar") { attempt += 1 }
                }
            }
            .padding(.vertical, 40)
        }
        .scrollClipDisabled()
        .searchable(text: $query, prompt: "Películas, series…")
        .task(id: key) { await search() }
    }

    private func search() async {
        let wanted = key
        guard !wanted.term.isEmpty else {
            rows = []
            failures = 0
            searched = nil
            return
        }
        guard wanted != searched else { return }
        // Espera a que se deje de escribir; al cambiar el texto la tarea se cancela.
        try? await Task.sleep(for: .milliseconds(450))
        guard !Task.isCancelled else { return }
        let refs = wanted.addons.flatMap { a in
            a.manifest.catalogs.filter(\.isSearchable).map { CatalogRef(addon: a, catalog: $0) }
        }
        rows = []
        failures = 0
        await loadRows(refs, extra: [("search", wanted.term)]) { rows, failures in
            self.rows = rows
            self.failures = failures
        }
        guard !Task.isCancelled else { return }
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
    @EnvironmentObject private var server: AddonServer
    @EnvironmentObject private var updater: Updater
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
                if let web = server.address {
                    Label {
                        Text("O desde el navegador de un ordenador o móvil de casa, donde también está la copia de seguridad: ") + Text(web).bold()
                            + Text(". Código: ") + Text(server.access.spaced).bold()
                    } icon: {
                        Image(systemName: "laptopcomputer")
                    }
                    .font(.callout)
                } else {
                    Text("La página para añadir addons desde el móvil no está disponible. Comprueba la red del Apple TV.")
                        .font(.callout).foregroundStyle(.secondary)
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
                NavigationLink { CutsView() } label: { Label("Cortes de vídeo", systemImage: "exclamationmark.triangle") }
                Text("Butaca \(updater.version) (\(updater.build))").font(.headline).padding(.top, 20)
                if let release = updater.available {
                    UpdateButton(release: release)
                } else {
                    Button("Buscar actualización") { Task { await updater.check() } }.disabled(updater.busy)
                    if let message = updater.message { Text(message).font(.callout) }
                }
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
