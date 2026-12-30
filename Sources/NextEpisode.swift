import SwiftUI

/// Una reproducción concreta. Cambia de `id` al pasar al siguiente episodio.
struct Playback: Identifiable {
    let id = UUID()
    var addon: Addon
    var source: MediaSource
    var target: PlayTarget
    var start: Double?
    /// Otras fuentes del mismo addon, por si esta falla.
    var others: [MediaSource] = []
    var began = Date()
}

extension Meta {
    /// El episodio y todos los anteriores, sin especiales ni lo que aún no se ha estrenado.
    func episodes(upTo video: Video, now: Date = Date()) -> [Video] {
        let place = (video.season ?? 1, video.episode ?? 0)
        let before = videos.filter { ($0.season ?? 1) > 0 && ($0.season ?? 1, $0.episode ?? 0) < place && $0.isReleased(now) }
        return before + [video]
    }

    /// El episodio que sigue, también en la temporada siguiente. No incluye especiales ni lo que aún no se ha estrenado.
    func episode(after videoId: String, now: Date = Date()) -> Video? {
        let ordered = videos.filter { ($0.season ?? 1) > 0 }
            .sorted { ($0.season ?? 1, $0.episode ?? 0) < ($1.season ?? 1, $1.episode ?? 0) }
        guard let i = ordered.firstIndex(where: { $0.id == videoId }), i + 1 < ordered.count else { return nil }
        let next = ordered[i + 1]
        return next.releaseDate.map { $0 > now } == true ? nil : next
    }
}

extension MediaSource {
    /// La fuente equivalente para otro episodio: el mismo grupo o, si el addon no lo indica, el mismo nombre.
    func equivalent(in sources: [MediaSource]) -> MediaSource? {
        let usable = sources.filter { $0.unsupportedReason == nil }
        if let group = behaviorHints?.bingeGroup,
           let same = usable.first(where: { $0.behaviorHints?.bingeGroup == group }) { return same }
        return name.flatMap { name in usable.first { $0.name == name } }
    }
}

enum NextEpisode {
    /// Nil si no hay más. Da error si no se ha podido saber.
    static func target(after target: PlayTarget, addons: [Addon]) async throws -> PlayTarget? {
        var failure: Error?
        guard !target.isLive, target.meta.type != "movie", target.videoId != target.meta.id else { return nil }
        for addon in addons where addon.manifest.supports("meta", type: target.meta.type, id: target.meta.id) {
            let meta: Meta
            do { meta = try await AddonClient.meta(addon, type: target.meta.type, id: target.meta.id) } catch {
                failure = error
                continue
            }
            guard meta.videos.contains(where: { $0.id == target.videoId }) else { continue }
            return await SpanishTexts.shared.translate(meta).episode(after: target.videoId).map {
                PlayTarget(meta: target.meta, videoId: $0.id, title: "\(target.meta.name) \($0.label)")
            }
        }
        if let failure { throw failure }
        return nil
    }
}

/// Cuenta atrás al terminar un episodio. Mientras, busca la misma fuente para el siguiente.
struct NextEpisodeView: View {
    var finished: Playback
    var next: PlayTarget
    var play: (MediaSource, _ others: [MediaSource]) -> Void
    var chooseSource: () -> Void
    var cancel: () -> Void

    private enum Search { case searching, found(MediaSource), missing, failed }
    @State private var seconds = 10
    @State private var search = Search.searching
    @State private var sources: [MediaSource] = []
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 40) {
            Text("Siguiente episodio").font(.headline).foregroundStyle(.secondary)
            Text(next.title).font(.title2).multilineTextAlignment(.center)
            switch search {
            case .missing:
                Text("No he encontrado la misma fuente para este episodio.").foregroundStyle(.secondary)
            case .failed:
                Text("\(finished.addon.manifest.name) no ha respondido.").foregroundStyle(.secondary)
            case .searching where seconds == 0:
                HStack(spacing: 20) { ProgressView(); Text("Buscando la fuente…") }
            default:
                Text("Empieza en \(seconds) s").monospacedDigit()
            }
            HStack(spacing: 40) {
                switch search {
                case .found(let source): Button("Ver ahora") { play(source, source.others(in: sources)) }.focused($focused)
                default: Button("Elegir fuente", action: chooseSource).focused($focused)
                }
                Button("Cancelar", action: cancel)
            }
        }
        .frame(maxWidth: 1400, maxHeight: .infinity)
        .frame(maxWidth: .infinity)
        .background(.black)
        .onAppear { focused = true }
        .task {
            let streams = try? await AddonClient.streams(finished.addon, type: next.meta.type, id: next.videoId)
            guard !Task.isCancelled else { return }
            let ranked = RankedSource.sort(streams ?? [], title: next.meta.allNames, note: { SourceNotes.shared[$0] }).map(\.source)
            sources = ranked
            search = finished.source.equivalent(in: ranked).map(Search.found) ?? (streams == nil ? .failed : .missing)
            if seconds == 0 { playIfFound() }
        }
        .task {
            while seconds > 0 {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { return }
                seconds -= 1
            }
            playIfFound()
        }
    }

    private func playIfFound() {
        if case .found(let source) = search { play(source, source.others(in: sources)) }
    }
}
