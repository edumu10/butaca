import AVKit
import SwiftUI

struct SourcesView: View {
    struct Group: Identifiable {
        var addon: Addon
        var sources: [MediaSource]
        var id: String { addon.id }
    }

    /// Cambia si la reproducción pasa a otro episodio.
    @State private var target: PlayTarget
    @EnvironmentObject private var addons: AddonStore
    @EnvironmentObject private var library: LibraryStore
    @State private var groups: [Group] = []
    @State private var loading = true
    @State private var failed: [String] = []
    @State private var playing: Playback?
    @State private var generation = 0
    @State private var loadedKey: String?

    init(target: PlayTarget) { _target = State(initialValue: target) }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 30) {
                Text(target.title).font(.title2)
                if let p = library.resumePosition(target) {
                    Text("Continuará en \(Duration.seconds(p).formatted(.time(pattern: .hourMinuteSecond)))")
                        .foregroundStyle(.secondary)
                }
                ForEach(groups) { group in
                    Text(group.addon.manifest.name).font(.headline).padding(.top, 20)
                    ForEach(Array(group.sources.enumerated()), id: \.offset) { _, source in row(source, group.addon) }
                }
                if loading {
                    HStack(spacing: 20) { ProgressView(); Text("Buscando fuentes…") }
                } else {
                    if groups.isEmpty {
                        Text("No hay fuentes para este título. Añade un addon que ofrezca vídeo desde la pestaña Addons.")
                            .foregroundStyle(.secondary)
                    }
                    if !failed.isEmpty {
                        Text("Sin respuesta: \(failed.joined(separator: ", "))").foregroundStyle(.secondary)
                    }
                    Button("Volver a buscar") { Task { await load() } }
                }
            }
            .padding(.vertical, 40)
        }
        .scrollClipDisabled()
        .task(id: target.key) { if loadedKey != target.key { await load() } }
        .fullScreenCover(item: $playing) { item in
            PlayerScreen(playback: item) { target = $0 }
        }
    }

    private func row(_ source: MediaSource, _ addon: Addon) -> some View {
        Button {
            playing = Playback(addon: addon, source: source, target: target, start: library.resumePosition(target))
        } label: {
            HStack(spacing: 30) {
                Image(systemName: source.unsupportedReason == nil ? "play.circle" : "nosign")
                VStack(alignment: .leading) {
                    Text(source.name ?? "Fuente").lineLimit(2)
                    if let detail = source.title ?? source.description {
                        Text(detail).font(.caption).lineLimit(3).foregroundStyle(.secondary)
                    }
                    if let reason = source.unsupportedReason {
                        Text(reason).font(.caption)
                    } else if source.needsVLC {
                        Text("Se abre con VLC").font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer()
            }
        }
        .disabled(source.unsupportedReason != nil)
    }

    private func load() async {
        generation += 1
        let current = generation
        let target = target
        loading = true
        failed = []
        groups = []
        let candidates = addons.addons.filter {
            $0.manifest.supports("stream", type: target.meta.type, id: target.videoId)
        }
        await withTaskGroup(of: (Addon, [MediaSource]?).self) { tasks in
            for addon in candidates {
                tasks.addTask {
                    (addon, try? await AddonClient.streams(addon, type: target.meta.type, id: target.videoId))
                }
            }
            let order = candidates.map(\.id)
            // Cada addon aparece en cuanto responde, sin esperar al más lento.
            for await (addon, sources) in tasks {
                guard current == generation, !Task.isCancelled else { return }
                guard let sources else { failed.append(addon.manifest.name); continue }
                if !sources.isEmpty {
                    groups.append(Group(addon: addon, sources: sources))
                    groups.sort { (order.firstIndex(of: $0.id) ?? 0) < (order.firstIndex(of: $1.id) ?? 0) }
                }
            }
        }
        if current == generation, !Task.isCancelled {
            loading = false
            loadedKey = target.key
        }
    }
}

/// Usa el reproductor de Apple siempre que puede y VLC para lo demás. Al terminar pasa al siguiente episodio.
struct PlayerScreen: View {
    @State var playback: Playback
    /// Avisa a la pantalla de fuentes de que ahora se ve otro episodio.
    var moved: (PlayTarget) -> Void
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var addons: AddonStore
    @Environment(\.dismiss) private var dismiss
    @State private var useVLC = false
    @State private var next: PlayTarget?
    @State private var counting = false

    var body: some View {
        Group {
            if counting, let next {
                NextEpisodeView(finished: playback, next: next) { source in
                    moved(next)
                    playback = Playback(addon: playback.addon, source: source, target: next,
                                        start: library.resumePosition(next))
                    self.next = nil
                    counting = false
                } chooseSource: {
                    moved(next)
                    dismiss()
                } cancel: {
                    dismiss()
                }
            } else if useVLC || playback.source.needsVLC {
                // Si Apple falló a mitad, se sigue desde lo último guardado.
                VLCScreen(source: playback.source, target: playback.target,
                          start: library.resumePosition(playback.target) ?? playback.start, ended: { ended() })
                    .id(playback.id)
            } else {
                AppleScreen(source: playback.source, target: playback.target, start: playback.start, ended: { ended() }) { useVLC = true }
                    .id(playback.id)
            }
        }
        .task(id: playback.id) {
            let found = await NextEpisode.target(after: playback.target, addons: addons.addons)
            if !Task.isCancelled { next = found }
        }
    }

    private func ended() {
        if next == nil { dismiss() } else { counting = true }
    }
}

private struct AppleScreen: View {
    var source: MediaSource
    var target: PlayTarget
    var start: Double?
    var ended: () -> Void
    var tryVLC: () -> Void
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var addons: AddonStore
    @StateObject private var subtitles = ExternalSubtitles()
    @Environment(\.dismiss) private var dismiss
    @StateObject private var model = PlayerModel()
    @State private var switching = false

    var body: some View {
        PlayerController(model: model, subtitles: subtitles)
            .ignoresSafeArea()
            .onAppear {
                model.open(source, target: target, start: start, subtitles: subtitles) { position, duration in
                    library.record(target, position: position, duration: duration)
                }
            }
            .task { await subtitles.load(source, target: target, addons: addons.addons) }
            .onDisappear { model.close() }
            .onChange(of: model.ended) { _, done in if done { ended() } }
            .alert("No se puede reproducir", isPresented: Binding(get: { model.error != nil && !switching }, set: { if !$0 { alertClosed() } })) {
                Button("Probar con VLC") {
                    switching = true
                    tryVLC()
                }
                Button("Volver", role: .cancel) { dismiss() }
            } message: {
                Text(model.error ?? "")
            }
    }

    /// Con el botón Menu el aviso se cierra sin pulsar nada. Se espera un instante porque
    /// SwiftUI puede avisar del cierre antes de ejecutar la acción del botón.
    private func alertClosed() {
        DispatchQueue.main.async { if !switching { dismiss() } }
    }
}

private struct PlayerController: UIViewControllerRepresentable {
    var model: PlayerModel
    @ObservedObject var subtitles: ExternalSubtitles

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        controller.player = model.player
        controller.loadViewIfNeeded()
        if let overlay = controller.contentOverlayView { subtitles.view.fill(overlay) }
        return controller
    }

    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {
        controller.transportBarCustomMenuItems = subtitles.tracks.isEmpty ? [] : [menu]
    }

    /// Un submenú por idioma, junto a los controles habituales de Apple.
    private var menu: UIMenu {
        let off = UIAction(title: "Desactivados", state: subtitles.selected == nil ? .on : .off) { _ in subtitles.choose(nil) }
        let languages = subtitles.languages.map { language in
            UIMenu(title: language.name, children: language.tracks.prefix(15).enumerated().map { i, track in
                UIAction(title: "Opción \(i + 1)", state: track == subtitles.selected ? .on : .off) { _ in
                    model.hideOwnSubtitles()
                    subtitles.choose(track)
                }
            })
        }
        var children: [UIMenuElement] = [off]
        for language in languages { children.append(language) }
        return UIMenu(title: "Subtítulos de addons", image: UIImage(systemName: "text.bubble"), children: children)
    }
}

@MainActor
final class PlayerModel: ObservableObject {
    let player = AVPlayer()
    @Published private(set) var error: String?
    @Published private(set) var ended = false

    private var timers: [Any] = []
    private var subtitles: ExternalSubtitles?
    private var statusObservation: NSKeyValueObservation?
    private var observers: [NSObjectProtocol] = []
    private var started = false
    private var save: ((Double, Double) -> Void)?

    func open(_ source: MediaSource, target: PlayTarget, start: Double?, subtitles: ExternalSubtitles,
              save: @escaping (Double, Double) -> Void) {
        guard player.currentItem == nil else { return }
        guard let url = source.url.flatMap({ URL(string: $0) }) else {
            error = "La fuente no es válida."
            return
        }
        self.save = save
        self.subtitles = subtitles
        try? AVAudioSession.sharedInstance().setActive(true)

        var options: [String: Any] = [:]
        if let headers = source.behaviorHints?.proxyHeaders?.request, !headers.isEmpty {
            // Clave sin documentar, pero es la única forma de enviar cabeceras con AVPlayer.
            options["AVURLAssetHTTPHeaderFieldsKey"] = headers
        }
        let item = AVPlayerItem(asset: AVURLAsset(url: url, options: options))
        item.externalMetadata = [Self.metadata(.commonIdentifierTitle, target.title)]

        statusObservation = item.observe(\.status) { [weak self] item, _ in
            let status = item.status
            let message = item.error?.localizedDescription
            Task { @MainActor in self?.statusChanged(status, message: message, start: start, source: source, target: target) }
        }
        observers.append(NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.persist()
                self?.ended = true
            }
        })
        observers.append(NotificationCenter.default.addObserver(
            forName: .AVPlayerItemFailedToPlayToEndTime, object: item, queue: .main
        ) { [weak self] note in
            let cause = note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error
            let message = cause?.localizedDescription
            Task { @MainActor in
                self?.persist()
                self?.error = message ?? "La fuente ha dejado de responder. Prueba con otra."
            }
        })
        // Si se eligen los subtítulos del propio vídeo, se quitan los del addon.
        observers.append(NotificationCenter.default.addObserver(
            forName: AVPlayerItem.mediaSelectionDidChangeNotification, object: item, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in await self?.selectionChanged() }
        })
        timers.append(player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 15, preferredTimescale: 1), queue: .main) { [weak self] _ in
            Task { @MainActor in self?.persist() }
        })
        timers.append(player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 10), queue: .main) { time in
            MainActor.assumeIsolated { subtitles.update(time: time.seconds) }
        })
        player.replaceCurrentItem(with: item)
    }

    func close() {
        persist()
        player.pause()
        timers.forEach(player.removeTimeObserver)
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        timers = []
        observers = []
        statusObservation = nil
        save = nil
        player.replaceCurrentItem(with: nil)
    }

    private func statusChanged(_ status: AVPlayerItem.Status, message: String?, start: Double?,
                               source: MediaSource, target: PlayTarget) {
        switch status {
        case .readyToPlay:
            guard !started else { return }
            started = true
            let item = player.currentItem
            Task {
                await chooseLanguages(source: source, target: target)
                if let start { await player.seek(to: CMTime(seconds: start, preferredTimescale: 600)) }
                if player.currentItem === item { player.play() }
            }
        case .failed:
            error = message ?? "Formato no compatible o fuente caída. Prueba con otra."
        default:
            break
        }
    }

    // MARK: Idioma

    /// Audio en español si lo hay. Si no, subtítulos en español: los del vídeo o, si faltan, los de un addon.
    private func chooseLanguages(source: MediaSource, target: PlayTarget) async {
        guard let item = player.currentItem else { return }
        let asset = item.asset
        var spoken: [String] = []
        if let group = try? await asset.loadMediaSelectionGroup(for: .audible) {
            if let best = Self.best(group) { item.select(best, in: group) }
            if let option = item.currentMediaSelection.selectedMediaOption(in: group) { spoken = Self.names(option) }
        } else if let track = try? await asset.loadTracks(withMediaType: .audio).first {
            spoken = [try? await track.load(.extendedLanguageTag), try? await track.load(.languageCode)].compactMap { $0 ?? nil }
        }
        let known = spoken.filter { $0 != "und" }
        let isSpanish = known.isEmpty ? Spanish.isDubbed(source) : known.contains { Spanish.rank($0) > 0 }
        guard !target.isLive else { return }
        let legible = try? await asset.loadMediaSelectionGroup(for: .legible)
        if isSpanish {
            if let legible { item.select(nil, in: legible) }
        } else if let legible, let best = Self.best(legible) {
            item.select(best, in: legible)
        } else {
            subtitles?.wantsSpanish = true
        }
    }

    private static func names(_ option: AVMediaSelectionOption) -> [String] {
        [option.extendedLanguageTag, option.displayName].compactMap { $0 }
    }

    private static func best(_ group: AVMediaSelectionGroup) -> AVMediaSelectionOption? {
        func rank(_ option: AVMediaSelectionOption) -> Int {
            // Los forzados solo traducen carteles.
            option.hasMediaCharacteristic(.containsOnlyForcedSubtitles) ? 0 : names(option).map(Spanish.rank).max() ?? 0
        }
        return group.options.max { rank($0) < rank($1) }.flatMap { rank($0) > 0 ? $0 : nil }
    }

    func hideOwnSubtitles() {
        guard let item = player.currentItem else { return }
        Task {
            if let group = try? await item.asset.loadMediaSelectionGroup(for: .legible) { item.select(nil, in: group) }
        }
    }

    private func selectionChanged() async {
        guard let item = player.currentItem, subtitles?.selected != nil,
              let group = try? await item.asset.loadMediaSelectionGroup(for: .legible),
              item.currentMediaSelection.selectedMediaOption(in: group) != nil else { return }
        subtitles?.choose(nil)
    }

    /// El directo no tiene duración finita, y `LibraryStore` lo descarta.
    private func persist() {
        guard let item = player.currentItem, item.status == .readyToPlay else { return }
        save?(player.currentTime().seconds, item.duration.seconds)
    }

    private static func metadata(_ id: AVMetadataIdentifier, _ value: String) -> AVMetadataItem {
        let item = AVMutableMetadataItem()
        item.identifier = id
        item.value = value as NSString
        item.extendedLanguageTag = "und"
        return item
    }
}
