import Foundation

/// Todo lo que guarda Butaca, en un archivo. Lleva las direcciones completas de los addons, que pueden incluir claves.
struct Backup: Codable {
    enum Failure: LocalizedError {
        case notABackup, newer
        var errorDescription: String? {
            switch self {
            case .notABackup: "Ese archivo no es una copia de Butaca."
            case .newer: "Esa copia es de una versión más nueva de Butaca. Actualiza la app antes."
            }
        }
    }

    static let currentFormat = 1
    var app = "butaca"
    var format = Backup.currentFormat
    var date = Date()
    var addons: [Addon]
    var library: [Meta]
    var progress: [String: WatchProgress]
    var watched: [String: WatchedTitle]

    @MainActor
    init(addons: AddonStore, library: LibraryStore) {
        self.addons = addons.addons
        self.library = library.items
        progress = library.progress
        watched = library.watched
    }

    static func read(_ data: Data) throws -> Backup {
        struct Header: Decodable { var app: String; var format: Int }
        guard let header = try? JSONDecoder().decode(Header.self, from: data), header.app == "butaca" else { throw Failure.notABackup }
        guard header.format <= currentFormat else { throw Failure.newer }
        do { return try JSONDecoder().decode(Backup.self, from: data) } catch { throw Failure.notABackup }
    }

    /// Sustituye lo que haya.
    @MainActor
    func restore(addons store: AddonStore, library: LibraryStore) {
        store.replace(with: addons)
        library.replace(items: self.library, progress: progress, watched: watched)
    }
}
