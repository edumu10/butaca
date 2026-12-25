import Foundation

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
        if let data = defaults.data(forKey: key), let saved = try? JSONDecoder().decode([Addon].self, from: data) {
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
    private let defaults: UserDefaults
    private let maxProgress = 200
    /// tvOS cierra las apps que guardan demasiado en UserDefaults.
    private let maxItems = 400

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        items = load([Meta].self, "library") ?? []
        progress = load([String: WatchProgress].self, "progress") ?? [:]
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
    }

    func forget(_ item: WatchProgress) {
        for (key, value) in progress where value.meta.key == item.meta.key { progress[key] = nil }
        store(progress, "progress")
    }

    func resumePosition(_ target: PlayTarget) -> Double? {
        guard let p = progress[target.key], !p.isFinished else { return nil }
        return p.position
    }

    private func load<T: Decodable>(_ type: T.Type, _ key: String) -> T? {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
    }

    private func store<T: Encodable>(_ value: T, _ key: String) {
        if let data = try? JSONEncoder().encode(value) { defaults.set(data, forKey: key) }
    }
}
