import Foundation

enum AddonError: LocalizedError {
    case badURL, badResponse(Int), notAnAddon

    var errorDescription: String? {
        switch self {
        case .badURL: "La dirección no es válida."
        case .badResponse(let code): "El addon respondió con el error \(code)."
        case .notAnAddon: "Esa dirección no contiene un addon de Stremio."
        }
    }
}

struct Addon: Codable, Hashable, Identifiable {
    /// Dirección base, sin `/manifest.json`. Conserva la configuración `?…` si la tiene.
    var base: String
    var manifest: Manifest
    var id: String { base }
}

enum AddonClient {
    private struct Metas: Decodable {
        var metas: [Meta]
        enum CodingKeys: String, CodingKey { case metas }
        init(from decoder: Decoder) throws {
            metas = try decoder.container(keyedBy: CodingKeys.self)
                .decode([Lossy<Meta>].self, forKey: .metas).compactMap(\.value)
        }
    }
    private struct MetaResponse: Decodable { var meta: Meta }
    private struct Streams: Decodable {
        var streams: [MediaSource]
        enum CodingKeys: String, CodingKey { case streams }
        init(from decoder: Decoder) throws {
            streams = try decoder.container(keyedBy: CodingKeys.self)
                .decode([Lossy<MediaSource>].self, forKey: .streams).compactMap(\.value)
        }
    }

    private struct Subtitles: Decodable {
        var subtitles: [SubtitleTrack]
        enum CodingKeys: String, CodingKey { case subtitles }
        init(from decoder: Decoder) throws {
            subtitles = try decoder.container(keyedBy: CodingKeys.self).lossyArray(SubtitleTrack.self, .subtitles)
        }
    }

    // MARK: URLs

    /// Acepta `stremio://…`, direcciones sin esquema y con o sin `/manifest.json`.
    static func normalize(_ input: String) throws -> String {
        var s = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.lowercased().hasPrefix("stremio://") { s = "https://" + s.dropFirst("stremio://".count) }
        if !s.contains("://") { s = "https://" + s }
        let parts = s.split(separator: "?", maxSplits: 1).map(String.init)
        s = parts.first ?? ""
        while s.hasSuffix("/") { s.removeLast() }
        if s.hasSuffix("/manifest.json") { s.removeLast("/manifest.json".count) }
        while s.hasSuffix("/") { s.removeLast() }
        guard let url = URL(string: s), let host = url.host, !host.isEmpty,
              ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { throw AddonError.badURL }
        return parts.count > 1 ? "\(s)?\(parts[1])" : s
    }

    /// Inserta la ruta antes de la configuración `?…` de la dirección base.
    private static func join(_ base: String, _ path: String) throws -> URL {
        let parts = base.split(separator: "?", maxSplits: 1)
        let query = parts.count > 1 ? "?\(parts[1])" : ""
        guard let url = URL(string: "\(parts.first ?? "")/\(path)\(query)") else { throw AddonError.badURL }
        return url
    }

    static func encode(_ s: String) -> String {
        let allowed = CharacterSet(charactersIn:
            "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.!~*'()")
        return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
    }

    static func url(base: String, resource: String, type: String, id: String,
                    extra: [(String, String)] = []) throws -> URL {
        var path = "\(resource)/\(encode(type))/\(encode(id))"
        if !extra.isEmpty {
            path += "/" + extra.map { "\(encode($0.0))=\(encode($0.1))" }.joined(separator: "&")
        }
        return try join(base, path + ".json")
    }

    // MARK: Peticiones

    private static func get<T: Decodable>(_ url: URL, as type: T.Type, timeout: TimeInterval = 20) async throws -> T {
        var request = URLRequest(url: url)
        request.timeoutInterval = timeout
        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw AddonError.badResponse(http.statusCode)
        }
        return try JSONDecoder().decode(T.self, from: data)
    }

    static func addon(from input: String) async throws -> Addon {
        let base = try normalize(input)
        let url = try join(base, "manifest.json")
        do {
            return Addon(base: base, manifest: try await get(url, as: Manifest.self))
        } catch is DecodingError {
            throw AddonError.notAnAddon
        }
    }

    static func catalog(_ addon: Addon, _ catalog: Catalog, extra: [(String, String)] = []) async throws -> [Meta] {
        let url = try Self.url(base: addon.base, resource: "catalog", type: catalog.type, id: catalog.id, extra: extra)
        return try await get(url, as: Metas.self).metas
    }

    static func meta(_ addon: Addon, type: String, id: String) async throws -> Meta {
        try await meta(base: addon.base, type: type, id: id)
    }

    static func meta(base: String, type: String, id: String, timeout: TimeInterval = 20) async throws -> Meta {
        try await get(url(base: base, resource: "meta", type: type, id: id), as: MetaResponse.self, timeout: timeout).meta
    }

    static func subtitles(_ addon: Addon, type: String, id: String, extra: [(String, String)]) async throws -> [SubtitleTrack] {
        try await get(Self.url(base: addon.base, resource: "subtitles", type: type, id: id, extra: extra), as: Subtitles.self).subtitles
    }

    static func streams(_ addon: Addon, type: String, id: String) async throws -> [MediaSource] {
        try await get(Self.url(base: addon.base, resource: "stream", type: type, id: id), as: Streams.self).streams
    }
}
