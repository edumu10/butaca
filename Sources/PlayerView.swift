import AVKit
import SwiftUI

struct SourcesView: View {
    struct Group: Identifiable {
        var addon: Addon
        var sources: [MediaSource]
        var id: String { addon.id }
    }
    struct Playing: Identifiable {
        let id = UUID()
        var source: MediaSource
    }

    var target: PlayTarget
    @EnvironmentObject private var addons: AddonStore
    @EnvironmentObject private var library: LibraryStore
    @State private var groups: [Group] = []
    @State private var loading = true
    @State private var failed: [String] = []
    @State private var playing: Playing?
    @State private var generation = 0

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
                    ForEach(Array(group.sources.enumerated()), id: \.offset) { _, source in row(source) }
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
        .task { if loading { await load() } }
        .fullScreenCover(item: $playing) { item in
            PlayerScreen(source: item.source, target: target, start: library.resumePosition(target))
        }
    }

    private func row(_ source: MediaSource) -> some View {
        Button { playing = Playing(source: source) } label: {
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
        if current == generation { loading = false }
    }
}

/// Usa el reproductor de Apple siempre que puede y VLC para lo demás.
struct PlayerScreen: View {
    var source: MediaSource
    var target: PlayTarget
    var start: Double?
    @EnvironmentObject private var library: LibraryStore
    @State private var useVLC = false

    var body: some View {
        if useVLC || source.needsVLC {
            // Si Apple falló a mitad, se sigue desde lo último guardado.
            VLCScreen(source: source, target: target, start: library.resumePosition(target) ?? start)
        } else {
            AppleScreen(source: source, target: target, start: start) { useVLC = true }
        }
    }
}

private struct AppleScreen: View {
    var source: MediaSource
    var target: PlayTarget
    var start: Double?
    var tryVLC: () -> Void
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.dismiss) private var dismiss
    @StateObject private var model = PlayerModel()
    @State private var switching = false

    var body: some View {
        PlayerController(player: model.player)
            .ignoresSafeArea()
            .onAppear {
                model.open(source, target: target, start: start) { position, duration in
                    library.record(target, position: position, duration: duration)
                }
            }
            .onDisappear { model.close() }
            .onChange(of: model.ended) { _, ended in if ended { dismiss() } }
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
    var player: AVPlayer

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        controller.player = player
        return controller
    }

    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {}
}

@MainActor
final class PlayerModel: ObservableObject {
    let player = AVPlayer()
    @Published private(set) var error: String?
    @Published private(set) var ended = false

    private var timer: Any?
    private var statusObservation: NSKeyValueObservation?
    private var observers: [NSObjectProtocol] = []
    private var started = false
    private var save: ((Double, Double) -> Void)?

    func open(_ source: MediaSource, target: PlayTarget, start: Double?, save: @escaping (Double, Double) -> Void) {
        guard player.currentItem == nil else { return }
        guard let url = source.url.flatMap({ URL(string: $0) }) else {
            error = "La fuente no es válida."
            return
        }
        self.save = save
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
            Task { @MainActor in self?.statusChanged(status, message: message, start: start) }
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
        timer = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 15, preferredTimescale: 1), queue: .main) { [weak self] _ in
            Task { @MainActor in self?.persist() }
        }
        player.replaceCurrentItem(with: item)
    }

    func close() {
        persist()
        player.pause()
        if let timer { player.removeTimeObserver(timer) }
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        timer = nil
        observers = []
        statusObservation = nil
        save = nil
        player.replaceCurrentItem(with: nil)
    }

    private func statusChanged(_ status: AVPlayerItem.Status, message: String?, start: Double?) {
        switch status {
        case .readyToPlay:
            guard !started else { return }
            started = true
            if let start {
                player.seek(to: CMTime(seconds: start, preferredTimescale: 600)) { [weak self] _ in
                    Task { @MainActor in self?.player.play() }
                }
            } else {
                player.play()
            }
        case .failed:
            error = message ?? "Formato no compatible o fuente caída. Prueba con otra."
        default:
            break
        }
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
