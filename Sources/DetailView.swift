import SwiftUI

struct DetailView: View {
    var preview: Meta
    @EnvironmentObject private var addons: AddonStore
    @EnvironmentObject private var library: LibraryStore
    @State private var full: Meta?
    @State private var loading = true
    @State private var season: Int?

    private var meta: Meta { full ?? preview }
    private var isEpisodic: Bool { meta.type == "series" || (meta.type != "movie" && !meta.videos.isEmpty) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 50) {
                header
                if isEpisodic { episodes }
            }
            .padding(.vertical, 60)
        }
        .scrollClipDisabled()
        .background { backdrop }
        .task { await load() }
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
            HStack(spacing: 30) {
                if !isEpisodic {
                    NavigationLink(value: PlayTarget(meta: meta.compact, videoId: meta.id, title: meta.name)) {
                        Label(library.resumePosition(meta.id) == nil ? "Reproducir" : "Continuar", systemImage: "play.fill")
                    }
                }
                Button { library.toggle(meta) } label: {
                    Label(library.contains(meta) ? "En mi lista" : "Mi lista",
                          systemImage: library.contains(meta) ? "checkmark" : "plus")
                }
            }
            .padding(.top, 10)
        }
        .frame(maxWidth: 1050, alignment: .leading)
        .focusSection()
    }

    @ViewBuilder private var episodes: some View {
        if meta.videos.isEmpty {
            if loading { ProgressView() } else { Text("Ningún addon tiene los episodios.").foregroundStyle(.secondary) }
        } else {
            let selected = season ?? initialSeason
            if meta.seasons.count > 1 {
                Menu(seasonName(selected)) {
                    ForEach(meta.seasons, id: \.self) { s in Button(seasonName(s)) { season = s } }
                }
            }
            Shelf(title: seasonName(selected)) {
                ForEach(meta.episodes(season: selected).unique()) { episodeCard($0) }
            }
            .id(selected)
        }
    }

    private func episodeCard(_ video: Video) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            NavigationLink(value: PlayTarget(meta: meta.compact, videoId: video.id, title: "\(meta.name) \(video.label)")) {
                RemoteImage(url: video.thumbnail ?? meta.background, symbol: "tv")
                    .frame(width: 400, height: 225)
                    .clipped()
                    .overlay(alignment: .bottom) {
                        if let p = library.progress[video.id] { ProgressView(value: p.fraction).padding(16) }
                    }
            }
            .buttonStyle(.card)
            .accessibilityLabel(video.label)
            Text(video.label).font(.caption).lineLimit(1)
            if let text = video.overview {
                Text(text).font(.caption2).lineLimit(3).foregroundStyle(.secondary)
            }
        }
        .frame(width: 400)
    }

    /// La temporada del último episodio visto, o la primera.
    private var initialSeason: Int {
        let last = library.progress.values.filter { $0.meta.id == meta.id }.max { $0.updated < $1.updated }
        if let last, let video = meta.videos.first(where: { $0.id == last.videoId }) { return video.season ?? 1 }
        return meta.seasons.first ?? 1
    }

    private func seasonName(_ n: Int) -> String { n == 0 ? "Especiales" : "Temporada \(n)" }

    private func load() async {
        guard full == nil else { return }
        loading = true
        for addon in addons.addons where addon.manifest.supports("meta", type: preview.type, id: preview.id) {
            if var found = try? await AddonClient.meta(addon, type: preview.type, id: preview.id) {
                found.poster = found.poster ?? preview.poster
                found.background = found.background ?? preview.background
                full = found
                break
            }
        }
        loading = false
    }
}
