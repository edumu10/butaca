import Foundation

extension UserDefaults {
    /// Lee una lista guardada. Si algo no se entiende, conserva el resto y aparta una copia del original,
    /// porque lo siguiente que se guarde lo sustituye.
    func list<T: Decodable>(_ type: T.Type, _ key: String) -> [T]? {
        guard let data = self.data(forKey: key) else { return nil }
        let found = try? JSONDecoder().decode([Lossy<T>].self, from: data)
        if found?.contains(where: { $0.value == nil }) ?? true { set(data, forKey: key + "-rescate") }
        let good = found?.compactMap(\.value)
        // Si no se salva nada, cuenta como ilegible y no como una lista vacía.
        return found?.isEmpty == false && good?.isEmpty == true ? nil : good
    }

    func table<T: Decodable>(_ type: T.Type, _ key: String) -> [String: T]? {
        guard let data = self.data(forKey: key) else { return nil }
        let found = try? JSONDecoder().decode([String: Lossy<T>].self, from: data)
        if found?.values.contains(where: { $0.value == nil }) ?? true { set(data, forKey: key + "-rescate") }
        return found?.compactMapValues(\.value)
    }
}

@MainActor
final class AddonStore: ObservableObject {
    static let cinemeta = "https://v3-cinemeta.strem.io"

    @Published private(set) var addons: [Addon] = []
    @Published private(set) var startupError: String?
    /// Falso en el primer arranque o si lo guardado no se puede leer.
    @Published private(set) var isConfigured = false
    private let defaults: UserDefaults
    private let key = "addons"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let saved = defaults.list(Addon.self, key) {
            addons = saved
            isConfigured = true
        }
    }

    /// Primer arranque: instala Cinemeta, el addon oficial de fichas (no da vídeo).
    func bootstrap() async {
        guard !isConfigured else { return }
        startupError = nil
        do { try await install(Self.cinemeta) } catch { startupError = error.localizedDescription }
    }

    static let openSubtitles = "https://opensubtitles-v3.strem.io"

    /// Añade OpenSubtitles una sola vez si no hay ningún addon de subtítulos. Si se quita, no vuelve.
    func addSubtitlesOnce() async {
        let flag = "subtitles-offered"
        guard isConfigured, !defaults.bool(forKey: flag) else { return }
        if !addons.contains(where: { $0.manifest.resources.contains { $0.name == "subtitles" } }) {
            guard (try? await install(Self.openSubtitles)) != nil else { return }
        }
        defaults.set(true, forKey: flag)
    }

    /// Actualiza los manifiestos guardados; si un addon no responde, conserva el que había.
    func refresh() async {
        var fresh: [String: Addon] = [:]
        for addon in addons {
            if let new = try? await AddonClient.addon(from: addon.base) { fresh[addon.base] = new }
        }
        let updated = addons.map { fresh[$0.base] ?? $0 }
        guard updated != addons else { return }
        addons = updated
        save()
    }

    func install(_ input: String) async throws {
        let addon = try await AddonClient.addon(from: input)
        if let i = addons.firstIndex(where: { $0.base == addon.base }) {
            addons[i] = addon
        } else {
            addons.append(addon)
        }
        save()
    }

    func remove(_ addon: Addon) {
        addons.removeAll { $0.id == addon.id }
        save()
    }

    func replace(with new: [Addon]) {
        addons = new.unique(by: \.base)
        save()
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(addons) else { return }
        defaults.set(data, forKey: key)
        isConfigured = true
    }
}

@MainActor
final class LibraryStore: ObservableObject {
    @Published private(set) var items: [Meta] = []
    @Published private(set) var progress: [String: WatchProgress] = [:]
    @Published private(set) var watched: [String: WatchedTitle] = [:]
    private let defaults: UserDefaults
    private let maxProgress = 200
    /// tvOS cierra las apps que guardan demasiado en UserDefaults.
    private let maxItems = 400

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        items = defaults.list(Meta.self, "library") ?? []
        progress = defaults.table(WatchProgress.self, "progress") ?? [:]
        if let saved = defaults.table(WatchedTitle.self, "watched") {
            watched = saved
        } else {
            // Antes de la 0.9.0 lo terminado solo constaba en el progreso.
            for item in progress.values where item.isFinished { insertWatched(item.meta, [item.videoId]) }
            store(watched, "watched")
        }
    }

    // MARK: Visto

    func isWatched(_ meta: Meta, _ videoId: String) -> Bool { watched[meta.key]?.ids.contains(videoId) == true }

    /// Al marcar o desmarcar a mano se olvida por dónde iba.
    func setWatched(_ meta: Meta, _ ids: [String], _ isWatched: Bool) {
        if isWatched {
            insertWatched(meta, ids)
        } else if var title = watched[meta.key] {
            title.ids.subtract(ids)
            watched[meta.key] = title.ids.isEmpty ? nil : title
        }
        for id in ids { progress["\(meta.type)|\(id)"] = nil }
        store(watched, "watched")
        store(progress, "progress")
    }

    private func insertWatched(_ meta: Meta, _ ids: [String]) {
        var title = watched[meta.key] ?? WatchedTitle(meta: meta.compact, ids: [])
        title.ids.formUnion(ids)
        watched[meta.key] = title
    }

    /// Las series de Mi lista y las que se han empezado, sin repetir.
    var followedSeries: [Meta] {
        let started = progress.values.sorted { $0.updated > $1.updated }.map(\.meta)
        let seen = watched.values.map(\.meta).sorted { $0.key < $1.key }
        return (items + started + seen).filter { $0.type == "series" }.unique(by: \.key)
    }

    /// Lo que toca ver de una serie: lo que está a medias, lo primero sin ver tras lo último visto, o el principio.
    func upNext(_ meta: Meta, now: Date = Date()) -> Video? {
        let last = progress.values.filter { $0.meta.key == meta.key }.max { $0.updated < $1.updated }
        if let last, !last.isFinished, let video = meta.videos.first(where: { $0.id == last.videoId }) { return video }
        let regular = meta.seasons.filter { $0 > 0 }.flatMap { meta.episodes(season: $0) }
        let released = regular.filter { $0.isReleased(now) }
        guard let i = released.lastIndex(where: { isWatched(meta, $0.id) }) else {
            return released.first ?? regular.first ?? meta.seasons.first.flatMap { meta.episodes(season: $0).first }
        }
        return released[i...].first { !isWatched(meta, $0.id) } ?? released[i]
    }

    func replace(items: [Meta], progress: [String: WatchProgress], watched: [String: WatchedTitle]) {
        self.items = Array(items.unique(by: \.key).prefix(maxItems))
        let recent = progress.sorted { $0.value.updated > $1.value.updated }.prefix(maxProgress)
        self.progress = Dictionary(uniqueKeysWithValues: recent.map { ($0.key, $0.value) })
        self.watched = watched
        store(self.items, "library")
        store(self.progress, "progress")
        store(self.watched, "watched")
    }

    /// Lo último a medias de cada título, de más reciente a más antiguo.
    var continueWatching: [WatchProgress] {
        var seen = Set<String>()
        return progress.values
            .sorted { $0.updated > $1.updated }
            .filter { !$0.isFinished && seen.insert($0.meta.key).inserted }
    }

    func contains(_ meta: Meta) -> Bool { items.contains { $0.key == meta.key } }
    var isFull: Bool { items.count >= maxItems }

    func toggle(_ meta: Meta) {
        if contains(meta) {
            items.removeAll { $0.key == meta.key }
        } else if !isFull {
            items.insert(meta.compact, at: 0)
        }
        store(items, "library")
    }

    func record(_ target: PlayTarget, position: Double, duration: Double) {
        guard position.isFinite, duration.isFinite, duration > 0, position > 10 else { return }
        progress[target.key] = WatchProgress(
            videoId: target.videoId, meta: target.meta.compact, title: target.title,
            position: position, duration: duration, updated: Date())
        if progress.count > maxProgress, let oldest = progress.values.min(by: { $0.updated < $1.updated }) {
            progress[oldest.key] = nil
        }
        store(progress, "progress")
        if progress[target.key]?.isFinished == true, !isWatched(target.meta, target.videoId) {
            insertWatched(target.meta, [target.videoId])
            store(watched, "watched")
        }
    }

    func forget(_ item: WatchProgress) {
        for (key, value) in progress where value.meta.key == item.meta.key { progress[key] = nil }
        store(progress, "progress")
    }

    func resumePosition(_ target: PlayTarget) -> Double? {
        guard let p = progress[target.key], !p.isFinished else { return nil }
        return p.position
    }

    /// Por dónde va una reproducción empezada en `date`, aunque ya cuente como vista.
    func position(_ target: PlayTarget, since date: Date) -> Double? {
        progress[target.key].flatMap { $0.updated >= date ? $0.position : nil }
    }

    private func store<T: Encodable>(_ value: T, _ key: String) {
        if let data = try? JSONEncoder().encode(value) { defaults.set(data, forKey: key) }
    }
}
