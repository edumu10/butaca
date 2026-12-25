import Foundation

// MARK: - Decodificación tolerante
// Los addons son de terceros: un campo raro no debe tirar abajo un catálogo entero.

struct Lossy<T: Decodable>: Decodable {
    let value: T?
    init(from decoder: Decoder) throws { value = try? T(from: decoder) }
}

extension KeyedDecodingContainer {
    func lossyArray<T: Decodable>(_ type: T.Type, _ key: Key) -> [T] {
        (try? decodeIfPresent([Lossy<T>].self, forKey: key))?.compactMap(\.value) ?? []
    }

    func text(_ key: Key) -> String? {
        if let s = try? decode(String.self, forKey: key) { return s.isEmpty ? nil : s }
        if let i = try? decode(Int.self, forKey: key) { return String(i) }
        if let d = try? decode(Double.self, forKey: key) { return String(d) }
        return nil
    }

    func integer(_ key: Key) -> Int? {
        if let i = try? decode(Int.self, forKey: key) { return i }
        if let s = try? decode(String.self, forKey: key) { return Int(s) }
        return nil
    }
}

// MARK: - Manifiesto

struct Manifest: Codable, Hashable {
    var id: String
    var name: String
    var version: String
    var description: String?
    var logo: String?
    var types: [String]
    var idPrefixes: [String]?
    var resources: [AddonResource]
    var catalogs: [Catalog]

    enum CodingKeys: String, CodingKey {
        case id, name, version, description, logo, types, idPrefixes, resources, catalogs
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        version = c.text(.version) ?? "?"
        description = c.text(.description)
        logo = c.text(.logo)
        types = c.lossyArray(String.self, .types)
        idPrefixes = try? c.decode([String].self, forKey: .idPrefixes)
        resources = c.lossyArray(AddonResource.self, .resources)
        catalogs = c.lossyArray(Catalog.self, .catalogs)
    }

    func supports(_ resource: String, type: String, id: String) -> Bool {
        resources.contains { r in
            guard r.name == resource, (r.types ?? types).contains(type) else { return false }
            guard let prefixes = r.idPrefixes ?? idPrefixes, !prefixes.isEmpty else { return true }
            return prefixes.contains { id.hasPrefix($0) }
        }
    }
}

/// En el protocolo un recurso puede ser `"stream"` o `{name, types, idPrefixes}`.
struct AddonResource: Codable, Hashable {
    var name: String
    var types: [String]?
    var idPrefixes: [String]?

    enum CodingKeys: String, CodingKey { case name, types, idPrefixes }

    init(from decoder: Decoder) throws {
        if let s = try? decoder.singleValueContainer().decode(String.self) {
            name = s
            return
        }
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        types = try? c.decode([String].self, forKey: .types)
        idPrefixes = try? c.decode([String].self, forKey: .idPrefixes)
    }
}

struct Catalog: Codable, Hashable {
    struct Extra: Codable, Hashable {
        var name: String
        var isRequired: Bool?
        var options: [String]?
    }

    var type: String
    var id: String
    var name: String?
    var extra: [Extra]

    enum CodingKeys: String, CodingKey { case type, id, name, extra }
    enum LegacyKeys: String, CodingKey { case extraSupported, extraRequired }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        type = try c.decode(String.self, forKey: .type)
        id = try c.decode(String.self, forKey: .id)
        name = c.text(.name)
        extra = c.lossyArray(Extra.self, .extra)
        if extra.isEmpty {
            let old = try decoder.container(keyedBy: LegacyKeys.self)
            let required = old.lossyArray(String.self, .extraRequired)
            let supported = old.lossyArray(String.self, .extraSupported)
            extra = Set(required + supported).sorted().map {
                Extra(name: $0, isRequired: required.contains($0), options: nil)
            }
        }
    }

    func supports(_ name: String) -> Bool { extra.contains { $0.name == name } }
    var genres: [String] { extra.first { $0.name == "genre" }?.options ?? [] }
    /// Se puede pedir sin parámetros, así que sirve para la portada.
    var isBrowsable: Bool { !extra.contains { $0.isRequired == true } }
    var isSearchable: Bool {
        supports("search") && !extra.contains { $0.isRequired == true && $0.name != "search" }
    }
}

// MARK: - Contenido

struct Meta: Codable, Hashable, Identifiable {
    static let untitled = "Sin título"

    var id: String
    var type: String
    var name: String
    /// El título sin traducir, que es el que suelen llevar las fuentes.
    var originalName: String?
    var poster: String?
    var background: String?
    var logo: String?
    var description: String?
    var releaseInfo: String?
    var imdbRating: String?
    var runtime: String?
    var genres: [String] = []
    var cast: [String] = []
    var videos: [Video] = []

    enum CodingKeys: String, CodingKey {
        case id, type, name, poster, background, logo, description
        case releaseInfo, imdbRating, runtime, genres, cast, videos, originalName
    }

    init(id: String, type: String, name: String) {
        self.id = id
        self.type = type
        self.name = name
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        type = try c.decode(String.self, forKey: .type)
        name = c.text(.name) ?? Self.untitled
        originalName = c.text(.originalName)
        poster = c.text(.poster)
        background = c.text(.background)
        logo = c.text(.logo)
        description = c.text(.description)
        releaseInfo = c.text(.releaseInfo)
        imdbRating = c.text(.imdbRating)
        runtime = c.text(.runtime)
        genres = c.lossyArray(String.self, .genres)
        cast = c.lossyArray(String.self, .cast)
        videos = c.lossyArray(Video.self, .videos)
    }

    /// Versión mínima para guardar: tvOS limita mucho el almacenamiento persistente.
    var compact: Meta {
        var m = Meta(id: id, type: type, name: name)
        m.poster = poster
        m.background = background
        m.releaseInfo = releaseInfo
        m.originalName = originalName
        return m
    }

    /// Para no confundir una palabra del título con el idioma de una fuente.
    var allNames: String { [name, originalName].compactMap { $0 }.joined(separator: " ") }

    /// El mismo id puede existir en dos tipos distintos.
    var key: String { "\(type)|\(id)" }

    var seasons: [Int] {
        // Los especiales (temporada 0) van al final.
        Set(videos.map { $0.season ?? 1 }).sorted { ($0 == 0 ? Int.max : $0) < ($1 == 0 ? Int.max : $1) }
    }

    func episodes(season: Int) -> [Video] {
        videos.filter { ($0.season ?? 1) == season }.sorted { ($0.episode ?? 0) < ($1.episode ?? 0) }
    }
}

struct Video: Codable, Hashable, Identifiable {
    var id: String
    var title: String?
    var season: Int?
    var episode: Int?
    var thumbnail: String?
    var overview: String?
    var released: String?

    enum CodingKeys: String, CodingKey { case id, title, season, episode, thumbnail, overview, released }
    enum AltKeys: String, CodingKey { case name, number, description }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let alt = try decoder.container(keyedBy: AltKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = c.text(.title) ?? alt.text(.name)
        season = c.integer(.season)
        episode = c.integer(.episode) ?? alt.integer(.number)
        thumbnail = c.text(.thumbnail)
        overview = c.text(.overview) ?? alt.text(.description)
        released = c.text(.released)
    }

    var releaseDate: Date? {
        guard let released else { return nil }
        let format = ISO8601DateFormatter()
        if let date = format.date(from: released) { return date }
        format.formatOptions.insert(.withFractionalSeconds)
        return format.date(from: released)
    }

    /// Si el addon no da la fecha, se supone que ya está.
    func isReleased(_ now: Date = Date()) -> Bool { releaseDate.map { $0 <= now } ?? true }

    /// «1x03», o nil si el addon no numera los episodios.
    var number: String? { episode.map { "\(season ?? 1)x\(String(format: "%02d", $0))" } }

    var label: String { [number, title ?? "Episodio"].compactMap { $0 }.joined(separator: " · ") }
}

struct MediaSource: Decodable, Hashable {
    struct Hints: Decodable, Hashable {
        struct Proxy: Decodable, Hashable { var request: [String: String]? }
        var proxyHeaders: Proxy?
        var filename: String?
        var bingeGroup: String?
        var videoHash: String?
        var videoSize: Int?

        enum CodingKeys: String, CodingKey { case proxyHeaders, filename, bingeGroup, videoHash, videoSize }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            proxyHeaders = try? c.decode(Proxy.self, forKey: .proxyHeaders)
            filename = c.text(.filename)
            bingeGroup = c.text(.bingeGroup)
            videoHash = c.text(.videoHash)
            videoSize = c.integer(.videoSize)
        }
    }

    var name: String?
    var title: String?
    var description: String?
    var url: String?
    var infoHash: String?
    var ytId: String?
    var externalUrl: String?
    var behaviorHints: Hints?
    var subtitles: [SubtitleTrack]

    enum CodingKeys: String, CodingKey {
        case name, title, description, url, infoHash, ytId, externalUrl, behaviorHints, subtitles
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = c.text(.name)
        title = c.text(.title)
        description = c.text(.description)
        url = c.text(.url)
        infoHash = c.text(.infoHash)
        ytId = c.text(.ytId)
        externalUrl = c.text(.externalUrl)
        behaviorHints = try? c.decode(Hints.self, forKey: .behaviorHints)
        subtitles = c.lossyArray(SubtitleTrack.self, .subtitles)
    }

    /// Motivo por el que no se puede abrir con ningún reproductor, o nil si se puede intentar.
    var unsupportedReason: String? {
        guard webURL != nil else {
            if infoHash != nil { return "Torrent: no compatible" }
            if ytId != nil { return "YouTube: no compatible" }
            if externalUrl != nil { return "Enlace externo: no compatible" }
            return "Fuente no válida"
        }
        return nil
    }

    /// AVPlayer no abre estos formatos. Si el enlace no indica cuál es, se prueba antes con AVPlayer.
    var needsVLC: Bool {
        guard let webURL else { return false }
        let formats = ["mkv", "avi", "webm", "wmv", "flv", "mpd", "ts", "m2ts", "mpg", "mpeg"]
        let file = (behaviorHints?.filename as NSString?)?.pathExtension.lowercased() ?? ""
        return formats.contains(webURL.pathExtension.lowercased()) || formats.contains(file)
    }

    private var webURL: URL? {
        guard let url, let parsed = URL(string: url),
              ["http", "https"].contains(parsed.scheme?.lowercased() ?? "") else { return nil }
        return parsed
    }
}

struct WatchProgress: Codable, Hashable {
    var videoId: String
    var meta: Meta
    var title: String
    var position: Double
    var duration: Double
    var updated: Date

    var key: String { "\(meta.type)|\(videoId)" }
    var fraction: Double { duration > 0 ? min(1, position / duration) : 0 }
    var isFinished: Bool { fraction > 0.92 }
}

/// Lo que se ha visto de una película o una serie.
struct WatchedTitle: Codable, Hashable {
    var meta: Meta
    var ids: Set<String>
}

/// Lo que se va a reproducir: una película, un canal o un episodio.
struct PlayTarget: Hashable {
    var meta: Meta
    var videoId: String
    var title: String

    var key: String { "\(meta.type)|\(videoId)" }
    var isLive: Bool { meta.type == "tv" }
}

/// Lo mismo, pero abriendo la mejor fuente sin pasar por la lista.
struct DirectPlay: Hashable { var target: PlayTarget }
