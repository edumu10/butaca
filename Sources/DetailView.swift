import SwiftUI

struct DetailView: View {
    var preview: Meta
    @EnvironmentObject private var addons: AddonStore
    @EnvironmentObject private var library: LibraryStore
    @State private var full: Meta?
    @State private var loading = true
    @State private var loaded = false
    /// Addons de fichas que no han respondido.
    @State private var silent: [String] = []
    /// Oculta un momento los textos para que no se vean primero en inglés.
    @State private var translating = true
    @State private var season: Int?
    @State private var readingAll = false
    @FocusState private var playFocused: Bool

    private var meta: Meta { full ?? preview }
    private var isEpisodic: Bool { meta.type == "series" || (meta.type != "movie" && !meta.videos.isEmpty) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 50) {
                header
                if isEpisodic { episodes }
            }
            // Sin esto, con poco texto la ficha y su fondo se quedan estrechos.
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 60)
        }
        .scrollClipDisabled()
        .background { backdrop }
        .task { await load() }
        .task {
            try? await Task.sleep(for: .seconds(3))
            translating = false
        }
        .fullScreenCover(isPresented: $readingAll) {
            VStack(spacing: 50) {
                Text(meta.description ?? "").frame(maxWidth: 1300)
                Button("Cerrar") { readingAll = false }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(.black)
        }
    }

    private var backdrop: some View {
        ZStack {
            Color.black
            if let background = meta.background {
                GeometryReader { g in
                    RemoteImage(url: background).frame(width: g.size.width, height: g.size.height).clipped()
                }
            }
            LinearGradient(colors: [.black.opacity(0.95), .black.opacity(0.35)], startPoint: .leading, endPoint: .trailing)
            LinearGradient(colors: [.clear, .black.opacity(0.9)], startPoint: .center, endPoint: .bottom)
        }
        .ignoresSafeArea()
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 26) {
            Group {
                Text(meta.name).font(.title).bold()
                HStack(spacing: 28) {
                    if let year = meta.releaseInfo { Text(year) }
                    if let runtime = meta.runtime { Text(runtime) }
                    if let rating = meta.imdbRating { Label(rating, systemImage: "star.fill") }
                }
                .font(.callout)
                if !meta.genres.isEmpty {
                    Text(meta.genres.prefix(4).joined(separator: " · ")).font(.callout).foregroundStyle(.secondary)
                }
                if let text = meta.description { Text(text).font(.body).lineLimit(6) }
                if !meta.cast.isEmpty {
                    Text("Reparto: " + meta.cast.prefix(5).joined(separator: ", ")).font(.caption).foregroundStyle(.secondary)
                }
            }
            .opacity(translating ? 0 : 1)
            HStack(spacing: 30) {
                if let target = mainTarget {
                    NavigationLink(value: DirectPlay(target: target)) {
                        let verb = library.resumePosition(target) == nil ? "Reproducir" : "Continuar"
                        Label([verb, isEpisodic ? upNext?.number : nil].compactMap { $0 }.joined(separator: " "), systemImage: "play.fill")
                    }
                    .focused($playFocused)
                    NavigationLink(value: target) { Label("Fuentes", systemImage: "list.bullet") }
                }
                Button { library.toggle(meta) } label: {
                    Label(library.contains(meta) ? "En mi lista" : "Mi lista",
                          systemImage: library.contains(meta) ? "checkmark" : "plus")
                }
                .disabled(library.isFull && !library.contains(meta))
                if meta.type == "movie" {
                    let isWatched = library.isWatched(meta, meta.id)
                    Button { library.setWatched(meta, [meta.id], !isWatched) } label: {
                        Label(isWatched ? "Vista" : "Marcar como vista", systemImage: isWatched ? "checkmark.circle.fill" : "checkmark.circle")
                    }
                }
                if (meta.description?.count ?? 0) > 350 {
                    Button("Leer todo") { readingAll = true }
                }
            }
            .fixedSize()
            .padding(.top, 10)
        }
        .frame(maxWidth: 1050, alignment: .leading)
        .focusSection()
    }

    @ViewBuilder private var episodes: some View {
        if meta.videos.isEmpty {
            if loading {
                ProgressView()
            } else if silent.isEmpty {
                Text("Ningún addon tiene los episodios.").foregroundStyle(.secondary)
            } else {
                Text("No ha respondido: \(silent.joined(separator: ", "))").foregroundStyle(.secondary)
                Button("Reintentar") {
                    loaded = false
                    Task { await load() }
                }
            }
        } else {
            let selected = season ?? initialSeason
            if meta.seasons.count > 1 {
                seasonBar(selected)
            }
            seasonActions(selected)
            Shelf(title: seasonName(selected)) {
                ForEach(meta.episodes(season: selected).unique(by: \.id)) { episodeCard($0) }
            }
            .id(selected)
        }
    }

    private func episodeCard(_ video: Video) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            NavigationLink(value: DirectPlay(target: target(video))) {
                RemoteImage(url: video.thumbnail ?? meta.background, symbol: "tv")
                    .frame(width: 400, height: 225)
                    .clipped()
                    .overlay(alignment: .bottom) {
                        if let p = library.progress["\(meta.type)|\(video.id)"], !p.isFinished { ProgressView(value: p.fraction).padding(16) }
                    }
                    .overlay(alignment: .topTrailing) { if library.isWatched(meta, video.id) { WatchedMark() } }
            }
            .buttonStyle(.card)
            .contextMenu {
                let isWatched = library.isWatched(meta, video.id)
                Button(isWatched ? "Marcar como no visto" : "Marcar como visto") { mark(video.season, [video.id], !isWatched) }
                if !isWatched {
                    Button("Marcar como vistos hasta aquí") { mark(video.season, meta.episodes(upTo: video).map(\.id), true) }
                }
            }
            .accessibilityLabel(video.label)
            Text(video.label).font(.caption).lineLimit(1)
            if let text = video.overview {
                Text(text).font(.caption2).lineLimit(3).foregroundStyle(.secondary)
            }
        }
        .frame(width: 400)
    }

    /// Todas las temporadas a la vista: dentro de un menú parecía que solo había una.
    private func seasonBar(_ selected: Int) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 24) {
                ForEach(meta.seasons, id: \.self) { s in
                    Button { season = s } label: {
                        HStack(spacing: 14) {
                            if s == selected { Image(systemName: "checkmark") }
                            Text(seasonName(s))
                        }
                    }
                    .accessibilityAddTraits(s == selected ? .isSelected : [])
                }
            }
            .padding(.vertical, 20)
        }
        .scrollClipDisabled()
        .focusSection()
    }

    /// Al marcar cambia lo siguiente que toca ver, pero la temporada en pantalla se queda.
    private func mark(_ shown: Int?, _ ids: [String], _ isWatched: Bool) {
        season = shown ?? season
        library.setWatched(meta, ids, isWatched)
    }

    private func seasonActions(_ season: Int) -> some View {
        let ids = meta.episodes(season: season).filter { $0.isReleased() }.map(\.id)
        let isWatched = !ids.isEmpty && ids.allSatisfy { library.isWatched(meta, $0) }
        return HStack(spacing: 30) {
            Button { mark(season, ids, !isWatched) } label: {
                Label(isWatched ? "Temporada vista" : "Marcar temporada como vista", systemImage: isWatched ? "checkmark.circle.fill" : "checkmark.circle")
            }
            .disabled(ids.isEmpty)
            Text("Mantén pulsado un episodio para marcar solo ese.").font(.caption).foregroundStyle(.secondary)
        }
        .focusSection()
    }

    private func target(_ video: Video) -> PlayTarget {
        PlayTarget(meta: meta.compact, videoId: video.id, title: "\(meta.name) \(video.label)")
    }

    /// Lo que abre el botón principal: la película o el episodio que toca.
    private var mainTarget: PlayTarget? {
        isEpisodic ? upNext.map(target) : PlayTarget(meta: meta.compact, videoId: meta.id, title: meta.name)
    }

    private var upNext: Video? { library.upNext(meta) }

    private var initialSeason: Int { upNext?.season ?? meta.seasons.first ?? 1 }

    private func seasonName(_ n: Int) -> String { n == 0 ? "Especiales" : "Temporada \(n)" }

    private func load() async {
        guard !loaded else { return }
        loading = true
        async let spanish = SpanishTexts.shared.texts(type: preview.type, id: preview.id)
        var result: Meta?
        var failed: [String] = []
        for addon in addons.addons where addon.manifest.supports("meta", type: preview.type, id: preview.id) {
            if var found = try? await AddonClient.meta(addon, type: preview.type, id: preview.id) {
                let known = result ?? preview
                found.poster = found.poster ?? known.poster
                found.background = found.background ?? known.background
                if var merged = result {
                    // La primera ficha manda; de las demás solo se toman los episodios.
                    merged.videos = found.videos
                    result = merged
                } else {
                    result = found
                }
                full = result
                if preview.type == "movie" || !found.videos.isEmpty { break }
            } else {
                failed.append(addon.manifest.name)
            }
        }
        guard !Task.isCancelled else { return }
        silent = failed
        loading = false
        // En las series el botón de reproducir aparece ahora, cuando ya se conocen los episodios.
        if isEpisodic, result != nil { playFocused = true }
        let texts = await spanish
        guard !Task.isCancelled else { return }
        full = SpanishTexts.apply(texts, to: result ?? preview)
        translating = false
        loaded = true
    }
}
