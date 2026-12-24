import Foundation

@MainActor
final class AddonStore: ObservableObject {
    static let cinemeta = "https://v3-cinemeta.strem.io"

    @Published private(set) var addons: [Addon] = []
    @Published private(set) var startupError: String?
    private let defaults: UserDefaults
    private let key = "addons"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: key), let saved = try? JSONDecoder().decode([Addon].self, from: data) {
            addons = saved
        }
    }

    /// Primer arranque: instala Cinemeta, el addon oficial de fichas (no da vídeo).
    func bootstrap() async {
        guard defaults.data(forKey: key) == nil else { return }
        startupError = nil
        do { try await install(Self.cinemeta) } catch { startupError = error.localizedDescription }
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
        if let data = try? JSONEncoder().encode(addons) { defaults.set(data, forKey: key) }
    }
}

@MainActor
final class LibraryStore: ObservableObject {
    @Published private(set) var items: [Meta] = []
    @Published private(set) var progress: [String: WatchProgress] = [:]
    private let defaults: UserDefaults
    private let maxProgress = 200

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
            .filter { !$0.isFinished && seen.insert($0.meta.id).inserted }
    }

    func contains(_ meta: Meta) -> Bool { items.contains { $0.id == meta.id } }

    func toggle(_ meta: Meta) {
        if contains(meta) {
            items.removeAll { $0.id == meta.id }
        } else {
            items.insert(meta.compact, at: 0)
        }
        store(items, "library")
    }

    func record(_ target: PlayTarget, position: Double, duration: Double) {
        guard position.isFinite, duration.isFinite, duration > 0, position > 10 else { return }
        progress[target.videoId] = WatchProgress(
            videoId: target.videoId, meta: target.meta.compact, title: target.title,
            position: position, duration: duration, updated: Date())
        if progress.count > maxProgress, let oldest = progress.values.min(by: { $0.updated < $1.updated }) {
            progress[oldest.videoId] = nil
        }
        store(progress, "progress")
    }

    func forget(_ item: WatchProgress) {
        for (key, value) in progress where value.meta.id == item.meta.id { progress[key] = nil }
        store(progress, "progress")
    }

    func resumePosition(_ videoId: String) -> Double? {
        guard let p = progress[videoId], !p.isFinished else { return nil }
        return p.position
    }

    private func load<T: Decodable>(_ type: T.Type, _ key: String) -> T? {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
    }

    private func store<T: Encodable>(_ value: T, _ key: String) {
        if let data = try? JSONEncoder().encode(value) { defaults.set(data, forKey: key) }
    }
}
