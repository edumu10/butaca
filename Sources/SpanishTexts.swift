import Foundation

/// Título, sinopsis, géneros y episodios en español. Cinemeta solo los tiene en inglés.
/// Salen de TMDB a través de dos copias públicas de su addon de Stremio, que no piden clave.
/// Si ninguna responde, la ficha se queda como estaba.
actor SpanishTexts {
    static let shared = SpanishTexts()

    /// La configuración `{"language":"es-ES"}` va en la dirección.
    private static let bases = ["https://tmdb.elfhosted.com", "https://tmdb-stable.creepso.com"]
        .map { $0 + "/%7B%22language%22%3A%22es-ES%22%7D" }
    private var cache: [String: Meta] = [:]

    func texts(type: String, id: String) async -> Meta? {
        guard ["movie", "series"].contains(type), id.hasPrefix("tt") else { return nil }
        let key = "\(type)|\(id)"
        if let known = cache[key] { return known }
        for base in Self.bases {
            guard !Task.isCancelled else { return nil }
            if let found = try? await AddonClient.meta(base: base, type: type, id: id, timeout: 6) {
                cache[key] = found
                return found
            }
        }
        return nil
    }

    func translate(_ meta: Meta) async -> Meta { Self.apply(await texts(type: meta.type, id: meta.id), to: meta) }

    /// Cambia solo los textos: los ids, las imágenes y la lista de episodios son los del original.
    static func apply(_ spanish: Meta?, to original: Meta) -> Meta {
        var meta = original
        if let spanish {
            if spanish.name != original.name, spanish.name != Meta.untitled {
                meta.originalName = original.originalName ?? original.name
                meta.name = spanish.name
            }
            meta.description = spanish.description ?? original.description
            if !spanish.genres.isEmpty { meta.genres = spanish.genres }
            let episodes = Dictionary(spanish.videos.map { ("\($0.season ?? 1)x\($0.episode ?? 0)", $0) }) { first, _ in first }
            meta.videos = original.videos.map { video in
                guard let episode = video.episode, let other = episodes["\(video.season ?? 1)x\(episode)"],
                      sameDate(video, other) else { return video }
                var video = video
                if let title = other.title, !isGeneric(title) || video.title.map(isGeneric) ?? true { video.title = title }
                video.overview = other.overview ?? video.overview
                return video
            }
        }
        meta.genres = meta.genres.map { genres[$0] ?? $0 }.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
        return meta
    }

    /// Algunas series se numeran distinto en cada sitio: si las fechas no cuadran, no es el mismo episodio.
    private static func sameDate(_ a: Video, _ b: Video) -> Bool {
        guard let first = a.releaseDate, let second = b.releaseDate else { return true }
        return abs(first.timeIntervalSince(second)) < 3 * 86_400
    }

    /// «Episodio 3» es lo que pone TMDB cuando falta la traducción.
    private static func isGeneric(_ title: String) -> Bool {
        title.range(of: #"^(episod(e|io)|cap[ií]tulo)\s*\d+$"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    private static let genres = [
        "Action": "Acción", "Adventure": "Aventura", "Animation": "Animación", "Biography": "Biografía", "Comedy": "Comedia",
        "Crime": "Crimen", "Documentary": "Documental", "Family": "Familia", "Fantasy": "Fantasía", "History": "Historia",
        "Horror": "Terror", "Music": "Música", "Mystery": "Misterio", "News": "Noticias", "Sci-Fi": "Ciencia ficción",
        "Science Fiction": "Ciencia ficción", "Short": "Corto", "Sport": "Deporte", "War": "Guerra", "Kids": "Infantil",
        "Action & Adventure": "Acción y aventura", "Sci-Fi & Fantasy": "Ciencia ficción y fantasía", "War & Politics": "Bélica y política"
    ]
}
