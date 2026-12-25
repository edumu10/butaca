import SwiftUI

/// Episodios recién estrenados de una serie que se sigue.
struct NewEpisodes: Identifiable, Equatable {
    var meta: Meta
    /// Del más antiguo al más reciente.
    var episodes: [Video]
    var id: String { meta.key }
    var latest: Date { episodes.compactMap(\.releaseDate).max() ?? .distantPast }

    /// «2x05 · 24 dic» o «3 episodios · 24 dic»
    var caption: String {
        let what = episodes.count == 1 ? episodes[0].number ?? "1 episodio" : "\(episodes.count) episodios"
        return "\(what) · \(latest.formatted(.dateTime.day().month(.abbreviated).locale(Locale(identifier: "es"))))"
    }

    /// Estrenados en los últimos días. Los especiales no cuentan.
    static func recent(_ videos: [Video], now: Date, days: Double = 30) -> [Video] {
        videos.filter { video in
            guard let date = video.releaseDate, (video.season ?? 1) > 0 else { return false }
            return date <= now && now.timeIntervalSince(date) <= days * 86_400
        }
        .sorted { ($0.season ?? 1, $0.episode ?? 0) < ($1.season ?? 1, $1.episode ?? 0) }
    }
}

/// Consulta las series de Mi lista y las empezadas para saber si tienen episodios nuevos.
@MainActor
final class NewEpisodesStore: ObservableObject {
    @Published private var recent: [NewEpisodes] = []
    private var checked: Set<String> = []
    private var lastCheck: Date?
    private let maxSeries = 60

    /// Solo lo que falta por ver. Lo que está a medias ya sale en «Seguir viendo».
    func pending(_ library: LibraryStore) -> [NewEpisodes] {
        let followed = Set(library.followedSeries.map(\.key))
        return recent.filter { followed.contains($0.meta.key) }.compactMap { item in
            var item = item
            item.episodes.removeAll { library.isWatched(item.meta, $0.id) || library.progress["\(item.meta.type)|\($0.id)"] != nil }
            return item.episodes.isEmpty ? nil : item
        }
        .sorted { $0.latest > $1.latest }
    }

    /// Cada tres horas, o antes si se sigue una serie nueva.
    func refresh(_ library: LibraryStore, addons: [Addon], now: Date = Date()) async {
        let series = Array(library.followedSeries.prefix(maxSeries))
        let keys = Set(series.map(\.key))
        let isFresh = lastCheck.map { now.timeIntervalSince($0) < 3 * 3600 } ?? false
        guard !addons.isEmpty, !isFresh || !keys.isSubset(of: checked) else { return }
        var found: [NewEpisodes] = []
        var answered: Set<String> = []
        await withTaskGroup(of: (Meta, [Video]?).self) { group in
            var waiting = series[...]
            func enqueue(_ group: inout TaskGroup<(Meta, [Video]?)>) {
                guard let meta = waiting.popFirst() else { return }
                group.addTask { (meta, await Self.videos(meta, addons: addons)) }
            }
            for _ in 0..<6 { enqueue(&group) }
            while let (meta, videos) = await group.next() {
                if let videos {
                    answered.insert(meta.key)
                    let new = NewEpisodes.recent(videos, now: now)
                    if !new.isEmpty { found.append(NewEpisodes(meta: meta, episodes: new)) }
                }
                enqueue(&group)
            }
        }
        // Sin conexión no se da nada por comprobado, y se conserva lo que había.
        guard !Task.isCancelled, !answered.isEmpty || series.isEmpty else { return }
        recent = found
        checked = keys
        lastCheck = now
    }

    private nonisolated static func videos(_ meta: Meta, addons: [Addon]) async -> [Video]? {
        for addon in addons where addon.manifest.supports("meta", type: meta.type, id: meta.id) {
            if let found = try? await AddonClient.meta(addon, type: meta.type, id: meta.id), !found.videos.isEmpty { return found.videos }
        }
        return nil
    }
}

struct NewEpisodesShelf: View {
    var items: [NewEpisodes]

    var body: some View {
        Shelf(title: "Episodios nuevos") {
            ForEach(items) { item in
                VStack(alignment: .leading, spacing: 16) {
                    NavigationLink(value: item.meta) {
                        RemoteImage(url: item.meta.background ?? item.meta.poster, symbol: "tv")
                            .frame(width: 400, height: 225)
                            .clipped()
                    }
                    .buttonStyle(.card)
                    .accessibilityLabel("\(item.meta.name), \(item.caption)")
                    Text(item.meta.name).font(.caption).lineLimit(1).foregroundStyle(.secondary)
                    Text(item.caption).font(.caption2).lineLimit(1).foregroundStyle(.secondary)
                }
                .frame(width: 400)
            }
        }
    }
}
