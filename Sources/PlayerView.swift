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

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 30) {
                Text(target.title).font(.title2)
                if let p = library.resumePosition(target.videoId) {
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
        .task { if groups.isEmpty { await load() } }
        .fullScreenCover(item: $playing) { item in
            PlayerScreen(source: item.source, target: target, start: library.resumePosition(target.videoId))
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
                    if let reason = source.unsupportedReason { Text(reason).font(.caption) }
                }
                Spacer()
            }
        }
        .disabled(source.unsupportedReason != nil)
    }

    private func load() async {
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
            // Cada addon aparece en cuanto responde, sin esperar al más lento.
            for await (addon, sources) in tasks {
                guard let sources else { failed.append(addon.manifest.name); continue }
                if !sources.isEmpty { groups.append(Group(addon: addon, sources: sources)) }
            }
        }
        loading = false
    }
}

struct PlayerScreen: View {
    var source: MediaSource
    var target: PlayTarget
    var start: Double?
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.dismiss) private var dismiss
    @StateObject private var model = PlayerModel()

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
            .alert("No se puede reproducir", isPresented: Binding(get: { model.error != nil }, set: { _ in })) {
                Button("Volver") { dismiss() }
            } message: {
                Text(model.error ?? "")
            }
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
    private var endObserver: NSObjectProtocol?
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
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.persist()
                self?.ended = true
            }
        }
        timer = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 15, preferredTimescale: 1), queue: .main) { [weak self] _ in
            Task { @MainActor in self?.persist() }
        }
        player.replaceCurrentItem(with: item)
    }

    func close() {
        persist()
        player.pause()
        if let timer { player.removeTimeObserver(timer) }
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        timer = nil
        endObserver = nil
        statusObservation = nil
        save = nil
        player.replaceCurrentItem(with: nil)
    }

    private func statusChanged(_ status: AVPlayerItem.Status, message: String?, start: Double?) {
        switch status {
        case .readyToPlay:
            guard player.timeControlStatus == .paused, player.currentTime().seconds < 1 else { return }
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
