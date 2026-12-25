import SwiftUI

/// Plataformas con suscripción en España. El código es el que usa JustWatch.
struct Platform: Hashable, Identifiable {
    var name: String
    var codes: [String]
    /// Color de fondo y del nombre, en hexadecimal. No se usan los logotipos, que son marcas de cada empresa.
    var background: UInt32
    var text: UInt32
    var id: String { name }

    static let all = [
        Platform(name: "Netflix", codes: ["nfx"], background: 0x141414, text: 0xE50914),
        Platform(name: "Apple TV+", codes: ["atp"], background: 0xF2F2F2, text: 0x111111),
        Platform(name: "HBO Max", codes: ["mxx"], background: 0x3A0CA3, text: 0xFFFFFF),
        Platform(name: "Prime Video", codes: ["prv"], background: 0x0F79AF, text: 0xFFFFFF),
        Platform(name: "Disney+", codes: ["dnp"], background: 0x0B2A6F, text: 0xFFFFFF),
        Platform(name: "Movistar Plus+", codes: ["mp9", "mvs"], background: 0x019DF4, text: 0xFFFFFF),
        Platform(name: "SkyShowtime", codes: ["sst"], background: 0x2B0A4F, text: 0xF5B8FF)
    ]
}

/// Una película o temporada recién llegada a una plataforma.
struct NewRelease: Hashable, Identifiable {
    var meta: Meta
    var season: Int?
    var date: Date
    var id: String { "\(meta.key)|\(season ?? 0)" }

    /// «24 dic · Temporada 6»
    var caption: String {
        let day = date.formatted(Date.FormatStyle(locale: Locale(identifier: "es"), timeZone: NewReleases.zone).day().month(.abbreviated))
        return [day, season.map { "Temporada \($0)" }].compactMap { $0 }.joined(separator: " · ")
    }
}

/// Lo último que ha llegado a cada plataforma en España, según JustWatch.
/// Es la consulta que usa su web: no pide clave, pero tampoco está documentada y puede cambiar.
enum NewReleases {
    static let zone = TimeZone(identifier: "Europe/Madrid") ?? .current
    private static let endpoint = URL(string: "https://apis.justwatch.com/graphql")!
    /// El servicio rechaza las consultas de más de unos veinte días.
    private static let daysPerQuery = 15
    private static let queries = 4

    static func load(_ platform: Platform, now: Date = Date()) async throws -> [NewRelease] {
        let pages = try await withThrowingTaskGroup(of: (Int, [NewRelease]).self) { group in
            for page in 0..<queries {
                let days = (page * daysPerQuery..<(page + 1) * daysPerQuery).map { now.addingTimeInterval(-86_400 * Double($0)) }
                group.addTask { (page, try await fetch(platform, days: days)) }
            }
            var pages: [Int: [NewRelease]] = [:]
            for try await (page, found) in group { pages[page] = found }
            return pages
        }
        return pages.sorted { $0.key < $1.key }.flatMap(\.value).unique(by: \.id)
    }

    private static func fetch(_ platform: Platform, days: [Date]) async throws -> [NewRelease] {
        var request = URLRequest(url: endpoint, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["query": query(days), "variables": ["codes": platform.codes]])
        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, http.statusCode != 200 { throw AddonError.badResponse(http.statusCode) }
        return try parse(data, days: days)
    }

    static func query(_ days: [Date]) -> String {
        let format = Date.ISO8601FormatStyle(timeZone: zone).year().month().day()
        let parts = days.enumerated().map { i, day in
            "d\(i): newTitles(country: ES, date: \"\(day.formatted(format))\", filter: {packages: $codes}, first: 40, priceDrops: false) { ...Titles }"
        }
        return """
        query New($codes: [String!]) { \(parts.joined(separator: "\n")) }
        fragment Titles on NewTitlesConnection { edges { node { __typename
          ... on Movie { content(country: ES, language: es) { title originalTitle originalReleaseYear posterUrl externalIds { imdbId } } }
          ... on Season { content(country: ES, language: es) { seasonNumber originalReleaseYear posterUrl }
            show { content(country: ES, language: es) { title originalTitle posterUrl externalIds { imdbId } } } }
        } } }
        """
    }

    private struct Reply: Decodable {
        struct Day: Decodable { var edges: [Lossy<Edge>] }
        struct Edge: Decodable { var node: Node }
        struct Node: Decodable {
            struct Show: Decodable { var content: Content }
            var content: Content
            var show: Show?
        }
        struct Content: Decodable {
            struct Ids: Decodable { var imdbId: String? }
            var title: String?
            var originalTitle: String?
            var seasonNumber: Int?
            var originalReleaseYear: Int?
            var posterUrl: String?
            var externalIds: Ids?
        }
        var data: [String: Day?]
    }

    /// Las plataformas también recuperan títulos antiguos: solo interesan los del último año o el anterior.
    static func parse(_ data: Data, days: [Date]) throws -> [NewRelease] {
        let reply = try JSONDecoder().decode(Reply.self, from: data)
        return days.enumerated().flatMap { i, day -> [NewRelease] in
            let year = Calendar(identifier: .gregorian).component(.year, from: day)
            return (reply.data["d\(i)"] ?? nil)?.edges.compactMap(\.value).compactMap { edge -> NewRelease? in
                let content = edge.node.content, title = edge.node.show?.content ?? content
                guard let id = title.externalIds?.imdbId, id.hasPrefix("tt"), let name = title.title,
                      let released = content.originalReleaseYear, released >= year - 1 else { return nil }
                var meta = Meta(id: id, type: edge.node.show == nil ? "movie" : "series", name: name)
                if title.originalTitle != name { meta.originalName = title.originalTitle }
                meta.poster = poster(content.posterUrl ?? title.posterUrl)
                meta.releaseInfo = String(released)
                return NewRelease(meta: meta, season: content.seasonNumber, date: day)
            } ?? []
        }
    }

    /// `/poster/123/{profile}/nombre.{format}`
    private static func poster(_ path: String?) -> String? {
        path.map { "https://images.justwatch.com" + $0.replacingOccurrences(of: "{profile}", with: "s332").replacingOccurrences(of: "{format}", with: "jpg") }
    }
}

struct PlatformShelf: View {
    var body: some View {
        Shelf(title: "Plataformas") {
            ForEach(Platform.all) { platform in
                NavigationLink(value: platform) {
                    Text(platform.name)
                        .font(.headline).bold()
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .foregroundStyle(Color(hex: platform.text))
                        .padding(.horizontal, 24)
                        .frame(width: 280, height: 150)
                        .background(Color(hex: platform.background))
                }
                .buttonStyle(.card)
            }
        }
    }
}

struct PlatformView: View {
    var platform: Platform
    @State private var releases: [NewRelease] = []
    @State private var loading = true
    @State private var error: String?

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 60) {
                VStack(alignment: .leading, spacing: 10) {
                    Text(platform.name).font(.title2)
                    Text("Lo último en España · Datos de JustWatch").font(.caption).foregroundStyle(.secondary)
                }
                row("Películas", "movie")
                row("Series", "series")
            }
            .padding(.vertical, 40)
        }
        .scrollClipDisabled()
        .overlay {
            if loading {
                ProgressView()
            } else if releases.isEmpty {
                ContentUnavailableView {
                    Label("No hay estrenos que mostrar", systemImage: "sparkles.tv")
                } description: {
                    Text(error ?? "\(platform.name) no ha añadido títulos nuevos en los últimos dos meses.")
                } actions: {
                    Button("Reintentar") { Task { await load() } }
                }
            }
        }
        .task { if releases.isEmpty { await load() } }
    }

    @ViewBuilder private func row(_ title: String, _ type: String) -> some View {
        let items = releases.filter { $0.meta.type == type }
        if !items.isEmpty {
            Shelf(title: title) {
                ForEach(items) { PosterCard(meta: $0.meta, caption: $0.caption) }
            }
        }
    }

    private func load() async {
        loading = true
        error = nil
        do {
            releases = try await NewReleases.load(platform)
        } catch {
            guard !Task.isCancelled else { return }
            self.error = "JustWatch no responde. Prueba más tarde."
        }
        loading = false
    }
}

private extension Color {
    init(hex: UInt32) {
        self.init(red: Double(hex >> 16 & 0xFF) / 255, green: Double(hex >> 8 & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }
}
