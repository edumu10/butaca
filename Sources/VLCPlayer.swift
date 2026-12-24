import SwiftUI
import TVVLCKit

/// Segundo reproductor, para lo que AVPlayer no abre (MKV, AVI, WebM…).
struct VLCScreen: View {
    var source: MediaSource
    var target: PlayTarget
    var start: Double?
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.dismiss) private var dismiss
    @State private var error: String?

    var body: some View {
        VLCContainer(
            source: source, title: target.title, start: start,
            save: { library.record(target, position: $0, duration: $1) },
            finish: { message in
                if let message { error = message } else { dismiss() }
            }
        )
        .ignoresSafeArea()
        .alert("No se puede reproducir", isPresented: Binding(get: { error != nil }, set: { if !$0 { dismiss() } })) {
            Button("Volver") { dismiss() }
        } message: {
            Text(error ?? "")
        }
    }
}

private struct VLCContainer: UIViewControllerRepresentable {
    var source: MediaSource
    var title: String
    var start: Double?
    var save: (Double, Double) -> Void
    var finish: (String?) -> Void

    func makeUIViewController(context: Context) -> VLCController {
        let controller = VLCController()
        controller.save = save
        controller.finish = finish
        if let url = source.url.flatMap({ URL(string: $0) }) {
            controller.open(url, title: title, headers: source.behaviorHints?.proxyHeaders?.request ?? [:], start: start)
        } else {
            DispatchQueue.main.async { finish("La fuente no es válida.") }
        }
        return controller
    }

    func updateUIViewController(_ controller: VLCController, context: Context) {}

    static func dismantleUIViewController(_ controller: VLCController, coordinator: ()) { controller.close() }
}

/// Recibe el foco para que las pulsaciones del mando lleguen al controlador.
private final class FocusView: UIView {
    override var canBecomeFocused: Bool { true }
}

/// Mando: pulsar o ⏯ pausa, izquierda −10 s, derecha +30 s, abajo audio y subtítulos, Menu sale.
/// Se usan pulsaciones y no gestos para que rozar el mando no salte por el vídeo.
final class VLCController: UIViewController {
    var save: ((Double, Double) -> Void)?
    /// Con mensaje si ha fallado; sin él, si ha terminado o se quiere salir.
    var finish: ((String?) -> Void)?

    let player = VLCMediaPlayer()
    private(set) var position = 0.0
    private(set) var duration = 0.0
    private var lastSave = 0.0
    private var closed = false
    private var reported = false

    private let video = UIView()
    private let overlay = UIStackView()
    private let titleLabel = UILabel()
    private let timeLabel = UILabel()
    private let bar = UIProgressView(progressViewStyle: .default)
    private let spinner = UIActivityIndicatorView(style: .large)
    private var hideTask: Task<Void, Never>?

    func open(_ url: URL, title: String, headers: [String: String], start: Double?) {
        titleLabel.text = title
        let media = VLCMedia(url: url)
        // VLC solo admite estas dos cabeceras.
        for (name, value) in headers {
            switch name.lowercased() {
            case "user-agent": media.addOption(":http-user-agent=\(value)")
            case "referer", "referrer": media.addOption(":http-referrer=\(value)")
            default: break
            }
        }
        if let start { media.addOption(":start-time=\(Int(start))") }
        player.media = media
        player.delegate = self
    }

    override func loadView() { view = FocusView() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        video.frame = view.bounds
        video.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        video.isUserInteractionEnabled = false
        view.addSubview(video)

        titleLabel.font = .preferredFont(forTextStyle: .headline)
        timeLabel.font = .preferredFont(forTextStyle: .caption1)
        let hint = UILabel()
        hint.text = "◀ 10 s   ▶ 30 s   ▼ Audio y subtítulos"
        hint.font = .preferredFont(forTextStyle: .caption2)
        for label in [titleLabel, timeLabel, hint] { label.textColor = .white }
        hint.alpha = 0.7
        overlay.axis = .vertical
        overlay.spacing = 16
        overlay.backgroundColor = UIColor.black.withAlphaComponent(0.65)
        overlay.layer.cornerRadius = 24
        overlay.isLayoutMarginsRelativeArrangement = true
        overlay.layoutMargins = UIEdgeInsets(top: 30, left: 40, bottom: 30, right: 40)
        [titleLabel, bar, timeLabel, hint].forEach(overlay.addArrangedSubview)
        overlay.translatesAutoresizingMaskIntoConstraints = false
        spinner.translatesAutoresizingMaskIntoConstraints = false
        spinner.color = .white
        view.addSubview(overlay)
        view.addSubview(spinner)
        NSLayoutConstraint.activate([
            overlay.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 80),
            overlay.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -80),
            overlay.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -60),
            spinner.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: view.centerYAnchor)
        ])
        spinner.startAnimating()
        refresh()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        // También se llama al cerrar el menú de pistas: ahí no hay que reiniciar nada.
        guard player.drawable == nil, player.media != nil, !closed else { return }
        NotificationCenter.default.addObserver(
            self, selector: #selector(enteredBackground), name: UIApplication.didEnterBackgroundNotification, object: nil)
        player.drawable = video
        player.play()
        UIApplication.shared.isIdleTimerDisabled = true
        showOverlay()
    }

    func close() {
        guard !closed else { return }
        closed = true
        persist()
        hideTask?.cancel()
        NotificationCenter.default.removeObserver(self)
        UIApplication.shared.isIdleTimerDisabled = false
        player.delegate = nil
        guard player.drawable != nil else { return }
        // Parar es asíncrono, y VLCKit exige que el reproductor y su vista sigan vivos hasta entonces.
        let player = player, video = video
        player.stop()
        Task { @MainActor in
            for _ in 0..<300 where player.state != .stopped {
                try? await Task.sleep(for: .milliseconds(100))
            }
            player.drawable = nil
            video.removeFromSuperview()
        }
    }

    @objc private func enteredBackground() {
        persist()
        if player.isPlaying { player.pause() }
    }

    // MARK: Mando

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        var rest = presses
        for press in presses {
            switch press.type {
            case .select, .playPause: togglePause()
            case .leftArrow: seek(by: -10)
            case .rightArrow: seek(by: 30)
            case .downArrow: showTracks()
            case .upArrow: showOverlay()
            case .menu: break // Se atiende al soltar, para que no lo reciba también la pantalla de debajo.
            default: continue
            }
            rest.remove(press)
        }
        if !rest.isEmpty { super.pressesBegan(rest, with: event) }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if presses.contains(where: { $0.type == .menu }) {
            report(nil)
        } else {
            super.pressesEnded(presses, with: event)
        }
    }

    private func togglePause() {
        if player.isPlaying { player.pause() } else { player.play() }
        showOverlay()
    }

    func seek(by seconds: Double) {
        showOverlay()
        guard duration > 0, player.isSeekable else { return }
        position = min(max(0, position + seconds), max(0, duration - 5))
        player.time = VLCTime(int: Int32(position * 1000))
        refresh()
    }

    // MARK: Pistas

    struct Track {
        var index: Int32
        var name: String
    }

    var audioTracks: [Track] { Self.tracks(player.audioTrackNames, player.audioTrackIndexes) }
    var subtitleTracks: [Track] { Self.tracks(player.videoSubTitlesNames, player.videoSubTitlesIndexes) }

    private static func tracks(_ names: [Any], _ indexes: [Any]) -> [Track] {
        zip(names, indexes).compactMap { name, index in
            guard let index = (index as? NSNumber)?.int32Value else { return nil }
            return Track(index: index, name: index < 0 ? "Desactivado" : (name as? String ?? "Pista \(index)"))
        }
    }

    private func showTracks() {
        let menu = UIAlertController(title: "Audio y subtítulos", message: nil, preferredStyle: .actionSheet)
        let audio = audioTracks, subtitles = subtitleTracks
        if !audio.isEmpty {
            menu.addAction(UIAlertAction(title: "Audio", style: .default) { [weak self] _ in
                guard let self else { return }
                self.choose("Audio", audio, current: self.player.currentAudioTrackIndex) {
                    self.player.currentAudioTrackIndex = $0
                }
            })
        }
        if !subtitles.isEmpty {
            menu.addAction(UIAlertAction(title: "Subtítulos", style: .default) { [weak self] _ in
                guard let self else { return }
                self.choose("Subtítulos", subtitles, current: self.player.currentVideoSubTitleIndex) {
                    self.player.currentVideoSubTitleIndex = $0
                }
            })
        }
        if menu.actions.isEmpty { menu.message = "Este vídeo no tiene pistas para elegir." }
        menu.addAction(UIAlertAction(title: "Cancelar", style: .cancel))
        present(menu, animated: true)
    }

    private func choose(_ title: String, _ tracks: [Track], current: Int32, set: @escaping (Int32) -> Void) {
        let menu = UIAlertController(title: title, message: nil, preferredStyle: .actionSheet)
        for track in tracks {
            let mark = track.index == current ? "✓ " : ""
            menu.addAction(UIAlertAction(title: mark + track.name, style: .default) { _ in set(track.index) })
        }
        menu.addAction(UIAlertAction(title: "Cancelar", style: .cancel))
        present(menu, animated: true)
    }

    // MARK: Estado

    private func showOverlay() {
        overlay.isHidden = false
        hideTask?.cancel()
        hideTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled, let self, self.player.isPlaying else { return }
            self.overlay.isHidden = true
        }
    }

    private func refresh() {
        bar.isHidden = duration <= 0
        bar.progress = duration > 0 ? Float(position / duration) : 0
        let format = Duration.TimeFormatStyle(pattern: .hourMinuteSecond)
        let now = Duration.seconds(position).formatted(format)
        timeLabel.text = duration > 0 ? "\(now) / \(Duration.seconds(duration).formatted(format))" : now
    }

    private func persist() {
        guard duration > 0 else { return }
        save?(position, duration)
        lastSave = position
    }

    private func report(_ message: String?) {
        guard !reported, !closed else { return }
        reported = true
        persist()
        finish?(message)
    }

    private func timeChanged() {
        guard !closed, !reported else { return }
        position = Double(player.time.intValue) / 1000
        duration = Double(player.media?.length.intValue ?? 0) / 1000
        spinner.stopAnimating()
        refresh()
        if abs(position - lastSave) >= 15 { persist() }
    }

    private func stateChanged(_ state: VLCMediaPlayerState) {
        guard !closed else { return }
        switch state {
        case .playing:
            spinner.stopAnimating()
            UIApplication.shared.isIdleTimerDisabled = true
            showOverlay()
        case .paused:
            UIApplication.shared.isIdleTimerDisabled = false
            showOverlay()
        case .error:
            report("VLC no puede abrir esta fuente. Prueba con otra.")
        case .ended:
            // VLC también dice "ended" si se corta la conexión a mitad.
            if duration > 0, position < duration * 0.92, duration - position > 5 {
                report("La fuente ha dejado de responder. Prueba con otra.")
            } else {
                report(nil)
            }
        default:
            break
        }
    }
}

extension VLCController: VLCMediaPlayerDelegate {
    nonisolated func mediaPlayerStateChanged(_ aNotification: Notification) {
        Task { @MainActor in self.stateChanged(self.player.state) }
    }

    nonisolated func mediaPlayerTimeChanged(_ aNotification: Notification) {
        Task { @MainActor in self.timeChanged() }
    }
}
