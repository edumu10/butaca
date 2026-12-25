import SwiftUI

struct RemoteImage: View {
    var url: String?
    var symbol = "film"
    var mode: ContentMode = .fill

    var body: some View {
        AsyncImage(url: url.flatMap { URL(string: $0) }) { phase in
            if let image = phase.image {
                image.resizable().aspectRatio(contentMode: mode)
            } else {
                ZStack {
                    Rectangle().fill(.white.opacity(0.08))
                    Image(systemName: symbol).font(.largeTitle).foregroundStyle(.secondary)
                }
            }
        }
    }
}

struct PosterCard: View {
    static let width: CGFloat = 220
    var meta: Meta
    var caption: String?
    @EnvironmentObject private var library: LibraryStore

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            NavigationLink(value: meta) {
                RemoteImage(url: meta.poster)
                    .frame(width: Self.width, height: Self.width * 1.5)
                    .clipped()
                    .overlay(alignment: .topTrailing) {
                        if meta.type == "movie", library.isWatched(meta, meta.id) { WatchedMark() }
                    }
            }
            .buttonStyle(.card)
            .accessibilityLabel(meta.name)
            Text(meta.name)
                .font(.caption)
                .lineLimit(1)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            if let caption { Text(caption).font(.caption2).lineLimit(1).foregroundStyle(.secondary) }
        }
        .frame(width: Self.width)
    }
}

struct WatchedMark: View {
    var body: some View {
        Image(systemName: "checkmark.circle.fill")
            .symbolRenderingMode(.palette)
            .foregroundStyle(.white, .green)
            .font(.title3)
            .shadow(radius: 6)
            .padding(12)
            .accessibilityLabel("Visto")
    }
}

/// Fila horizontal con título; el foco se mantiene dentro al moverse a los lados.
struct Shelf<Content: View>: View {
    var title: String
    var subtitle: String?
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(alignment: .firstTextBaseline, spacing: 16) {
                Text(title).font(.headline)
                if let subtitle { Text(subtitle).font(.caption).foregroundStyle(.secondary) }
            }
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 40) { content }
            }
            .scrollClipDisabled()
        }
        .focusSection()
    }
}

struct PosterGrid<Footer: View>: View {
    var items: [Meta]
    var onNearEnd: () -> Void = {}
    @ViewBuilder var footer: Footer

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: PosterCard.width), spacing: 40)], spacing: 50) {
            ForEach(items, id: \.key) { meta in
                // Se pide más antes de llegar al final, porque el foco no puede bajar a un indicador.
                PosterCard(meta: meta).onAppear {
                    if items.suffix(12).contains(where: { $0.key == meta.key }) { onNearEnd() }
                }
            }
            footer
        }
    }
}

func typeName(_ type: String) -> String {
    switch type {
    case "movie": "Películas"
    case "series": "Series"
    case "channel": "Canales"
    case "tv": "TV en directo"
    default: type.capitalized
    }
}

extension Array {
    /// Los addons a veces repiten elementos, y ForEach necesita ids únicos.
    func unique<Key: Hashable>(by key: KeyPath<Element, Key>) -> [Element] {
        var seen = Set<Key>()
        return filter { seen.insert($0[keyPath: key]).inserted }
    }
}

/// Botón de actualizar, con confirmación porque cierra la app.
struct UpdateButton: View {
    var release: Updater.Release
    @EnvironmentObject private var updater: Updater
    @State private var asking = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Button { asking = true } label: {
                Label("Actualizar a la versión \(release.version)", systemImage: "arrow.down.circle")
            }
            .disabled(updater.busy)
            if let message = updater.message { Text(message).font(.callout) }
        }
        .alert("¿Actualizar Butaca?", isPresented: $asking) {
            Button("Actualizar") { Task { await updater.install() } }
            Button("Ahora no", role: .cancel) {}
        } message: {
            Text("Se cerrará mientras atvloadly instala la versión \(release.version). Tarda un par de minutos.")
        }
    }
}
