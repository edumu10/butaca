import SwiftUI
import TVVLCKit

/// Segundo reproductor, para lo que AVPlayer no abre (MKV, AVI, WebM…).
struct VLCScreen: View {
    var source: MediaSource
    var target: PlayTarget
    var start: Double?
    var ended: () -> Void
    /// Pasa a otra fuente, o nil si no hay más.
    var next: (() -> Void)?
    /// Prueba con el reproductor de Apple, o nil si no abre este formato.
    var tryApple: (() -> Void)?
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var addons: AddonStore
    @StateObject private var subtitles = ExternalSubtitles()
    @Environment(\.dismiss) private var dismiss
    @State private var error: String?

    var body: some View {
        VLCContainer(
            source: source, target: target, start: start, subtitles: subtitles, hasNext: next != nil, hasApple: tryApple != nil,
            save: { library.record(target, position: $0, duration: $1) },
            finish: { result in
                switch result {
                case .ended: ended()
                case .closed: dismiss()
                case .next: next?()
                case .apple: tryApple?()
                case .failed(let message): error = message
                }
            }
        )
        .task { await subtitles.load(source, target: target, addons: addons.addons) }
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
    var target: PlayTarget
    var start: Double?
    var subtitles: ExternalSubtitles
    var hasNext: Bool
    var hasApple: Bool
    var save: (Double, Double) -> Void
    var finish: (VLCController.Result) -> Void

    func makeUIViewController(context: Context) -> VLCController {
        let controller = VLCController(subtitles: subtitles)
        controller.save = save
        controller.finish = finish
        controller.hasNext = hasNext
        controller.hasApple = hasApple
        if let url = source.url.flatMap({ URL(string: $0) }) {
            controller.open(url, source: source, target: target, start: start)
        } else {
            DispatchQueue.main.async { finish(.failed("La fuente no es válida.")) }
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
/// Deslizar el dedo, o mantener izquierda o derecha, mueve la barra a cualquier punto. El vídeo no salta
/// hasta que se pulsa, así que rozar el mando no hace nada; Menu lo cancela.
final class VLCController: UIViewController {
    enum Result: Equatable { case ended, closed, next, apple, failed(String) }

    /// Un vídeo que acaba a falta de más de esto se ha cortado: dos minutos, o menos si es muy corto.
    static func isCut(position: Double, duration: Double) -> Bool {
        let rest = duration - position
        return duration > 0 && rest > 5 && rest > min(120, duration * 0.08)
    }

    var save: ((Double, Double) -> Void)?
    var finish: ((Result) -> Void)?
    var hasNext = false
    var hasApple = false
    var watch = StallWatch()
    private var image = ImageWatch()

    private let subtitles: ExternalSubtitles
    private var isDubbed = false
    private var isLive = false
    private var languagesChosen = false
    /// VLC avisa del tiempo unas pocas veces por segundo; entre avisos se calcula.
    private var lastTick = Date()
    private var subtitleTimer: Timer?

    /// Se cambia por uno nuevo al reintentar: uno congelado puede no volver a arrancar.
    private(set) var player = VLCMediaPlayer()
    private(set) var position = 0.0
    private(set) var duration = 0.0
    /// Punto señalado en la barra, o nil si no se está buscando.
    private(set) var preview: Double?
    private var panned = 0.0
    private var holdTask: Task<Void, Never>?
    private var lastSave = 0.0
    private var closed = false
    private var reported = false
    private var request: (url: URL, source: MediaSource)?
    private var begun = false
    private var discarded = false
    private var userPaused = false
    /// Se está preguntando qué hacer tras un corte.
    private var asking = false
    /// El reproductor actual ha dado señales de tiempo.
    private var gotTime = false
    /// Alguno de los reproductores de esta fuente las ha dado.
    private var everPlayed = false
    /// Pistas en uso, para ponerlas igual al reintentar.
    private var tracksInUse: (audio: Int32, subtitle: Int32)?
    private var watchTimer: Timer?

    private var video = UIView()
    private let overlay = UIStackView()
    private let titleLabel = UILabel()
    private let timeLabel = UILabel()
    private let hint = UILabel()
    private let bar = UIProgressView(progressViewStyle: .default)
    private let spinner = UIActivityIndicatorView(style: .large)
    private var hideTask: Task<Void, Never>?

    init(subtitles: ExternalSubtitles) {
        self.subtitles = subtitles
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("No se usa desde un storyboard") }

    func open(_ url: URL, source: MediaSource, target: PlayTarget, start: Double?) {
        titleLabel.text = target.title
        isDubbed = Spanish.isDubbed(source, title: target.meta.allNames)
        isLive = target.isLive
        request = (url, source)
        position = start ?? 0
        prepare(url, source, start: start)
    }

    private func prepare(_ url: URL, _ source: MediaSource, start: Double?) {
        let headers = source.behaviorHints?.proxyHeaders?.request ?? [:]
        let media = VLCMedia(url: url)
        media.addOption(":audio-language=spa,es,eng,en")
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
        applySize()
    }

    override func loadView() { view = FocusView() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        place(video, above: nil)
        subtitles.view.fill(view)

        titleLabel.font = .preferredFont(forTextStyle: .headline)
        timeLabel.font = .preferredFont(forTextStyle: .caption1)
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
        let pan = UIPanGestureRecognizer(target: self, action: #selector(panned(_:)))
        pan.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirect.rawValue)]
        view.addGestureRecognizer(pan)
        // Con un gesto propio, tvOS da la pulsación por atendida y no cierra la app.
        let menu = UITapGestureRecognizer(target: self, action: #selector(menuPressed))
        menu.allowedPressTypes = [NSNumber(value: UIPress.PressType.menu.rawValue)]
        view.addGestureRecognizer(menu)
        spinner.startAnimating()
        refresh()
    }

    private func place(_ video: UIView, above old: UIView?) {
        video.frame = view.bounds
        video.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        video.isUserInteractionEnabled = false
        if let old, old.superview === view { view.insertSubview(video, aboveSubview: old) } else { view.insertSubview(video, at: 0) }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        // También se llama al cerrar el menú de pistas: ahí no hay que reiniciar nada.
        guard !begun, player.media != nil, !closed else { return }
        begun = true
        NotificationCenter.default.addObserver(
            self, selector: #selector(enteredBackground), name: UIApplication.didEnterBackgroundNotification, object: nil)
        player.drawable = video
        player.play()
        watch.opened()
        watchTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkProgress() }
        }
        subtitleTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let elapsed = self.player.isPlaying ? min(1, Date().timeIntervalSince(self.lastTick)) : 0
                self.subtitles.update(time: self.position + elapsed)
            }
        }
        UIApplication.shared.isIdleTimerDisabled = true
        showOverlay()
    }

    func close() {
        guard !closed else { return }
        closed = true
        persist()
        hideTask?.cancel()
        holdTask?.cancel()
        subtitleTimer?.invalidate()
        watchTimer?.invalidate()
        NotificationCenter.default.removeObserver(self)
        UIApplication.shared.isIdleTimerDisabled = false
        discard()
    }

    private func discard() {
        player.delegate = nil
        guard !discarded, player.drawable != nil else { return }
        discarded = true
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
        guard !userPaused, !asking else { return }
        userPaused = true
        player.pause()
    }

    // MARK: Mando

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        var rest = presses
        for press in presses {
            switch press.type {
            case .select, .playPause: if preview == nil { togglePause() } else { confirmScrub() }
            case .leftArrow: arrow(-1)
            case .rightArrow: arrow(1)
            case .downArrow:
                cancelScrub()
                showTracks()
            case .upArrow: showOverlay()
            case .menu: break // Lo atiende `menuPressed`.
            default: continue
            }
            rest.remove(press)
        }
        if !rest.isEmpty { super.pressesBegan(rest, with: event) }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        holdTask?.cancel()
        let rest = presses.filter { $0.type != .menu }
        if !rest.isEmpty { super.pressesEnded(rest, with: event) }
    }

    @objc private func menuPressed() {
        if preview == nil { report(.closed) } else { cancelScrub() }
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        holdTask?.cancel()
        super.pressesCancelled(presses, with: event)
    }

    /// Una pulsación salta; si se mantiene, la barra avanza cada vez más deprisa.
    private func arrow(_ direction: Double) {
        let jump = direction < 0 ? -10.0 : 30.0
        if preview == nil { seek(by: jump) } else { scrub(by: jump) }
        holdTask?.cancel()
        holdTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            var step = 5.0
            while !Task.isCancelled, let self {
                self.scrub(by: direction * step)
                // Hasta el 2 % de la duración por paso: una película entera en unos segundos.
                step = min(step * 1.1, max(5, self.duration * 0.02))
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
    }

    @objc private func panned(_ gesture: UIPanGestureRecognizer) {
        let moved = gesture.translation(in: view)
        switch gesture.state {
        case .began:
            panned = 0
        case .changed:
            // Hace falta un gesto claro hacia un lado para empezar.
            if preview == nil, abs(moved.x) < 150 || abs(moved.x) < abs(moved.y) * 2 { return }
            if preview == nil { panned = moved.x }
            // Despacio se afina y deprisa se recorre todo el vídeo.
            let speed = min(1, abs(gesture.velocity(in: view).x) / 5000)
            scrub(by: (moved.x - panned) / max(1, view.bounds.width) * duration * (0.05 + 0.7 * speed))
            panned = moved.x
        default:
            break
        }
    }

    private var canSeek: Bool { duration > 0 && player.isSeekable && !closed && !reported }

    /// Mueve el punto señalado sin tocar el vídeo.
    func scrub(by seconds: Double) {
        guard canSeek else { return }
        preview = clamp((preview ?? position) + seconds)
        showOverlay()
        refresh()
    }

    func confirmScrub() {
        guard let target = preview else { return }
        preview = nil
        holdTask?.cancel()
        seek(to: target)
        userPaused = false
        if !player.isPlaying { player.play() }
        showOverlay()
    }

    func cancelScrub() {
        guard preview != nil else { return }
        preview = nil
        holdTask?.cancel()
        refresh()
        showOverlay()
    }

    /// Deja un margen al final para que buscar no termine el vídeo.
    private func clamp(_ time: Double) -> Double { min(max(0, time), max(0, duration - min(5, duration * 0.1))) }

    private func togglePause() {
        userPaused.toggle()
        if userPaused { player.pause() } else { player.play() }
        watch.rest()
        showOverlay()
    }

    func seek(by seconds: Double) {
        showOverlay()
        seek(to: position + seconds)
    }

    private func seek(to time: Double) {
        guard canSeek else { return }
        position = clamp(time)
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

    /// Solo español e inglés, más las pistas que no indican idioma y la que esté puesta.
    static func wanted(_ tracks: [Track], current: Int32) -> [Track] {
        tracks.filter { $0.index < 0 || $0.index == current || !$0.name.contains("[") || Language.rank($0.name) > 0 }
    }

    /// Audio en español si lo hay. Si no, subtítulos en español (del vídeo o de un addon) y, si faltan, en inglés.
    private func chooseLanguages() {
        let audio = audioTracks.filter { $0.index >= 0 }
        guard !languagesChosen, !audio.isEmpty else { return }
        languagesChosen = true
        applyDelay()
        if let tracksInUse {
            player.currentAudioTrackIndex = tracksInUse.audio
            player.currentVideoSubTitleIndex = tracksInUse.subtitle
            return
        }
        let playing = player.currentAudioTrackIndex
        var current = audio.first { $0.index == playing }
        if let best = Self.best(audio), Language.rank(best.name) > Language.rank(current?.name) {
            player.currentAudioTrackIndex = best.index
            current = best
        }
        guard !isLive else { return }
        // VLC pone el idioma entre corchetes; si no está, el vídeo no lo indica.
        let known = current?.name.contains("[") == true
        let isSpanish = Spanish.rank(current?.name) > 0 || (!known && isDubbed)
        if isSpanish {
            let forced = Self.best(subtitleTracks, forced: true).flatMap { Spanish.rank($0.name) > 0 ? $0 : nil }
            player.currentVideoSubTitleIndex = forced?.index ?? -1
        } else if let best = Self.best(subtitleTracks), Spanish.rank(best.name) > 0 {
            player.currentVideoSubTitleIndex = best.index
        } else {
            player.currentVideoSubTitleIndex = -1
            if known {
                subtitles.fallback = { [weak self] in
                    guard let self else { return }
                    if let english = Self.best(self.subtitleTracks) {
                        self.player.currentVideoSubTitleIndex = english.index
                    } else {
                        self.subtitles.showBest()
                    }
                }
            }
            subtitles.wantsSpanish = true
        }
    }

    private static func best(_ tracks: [Track], forced: Bool = false) -> Track? {
        let candidates = tracks.filter { track in
            let name = track.name.lowercased()
            return track.index >= 0 && Language.rank(name) > 0 && (name.contains("forced") || name.contains("forzad")) == forced
        }
        return candidates.max { Language.rank($0.name) < Language.rank($1.name) }
    }

    private func showTracks() {
        let menu = UIAlertController(title: "Audio y subtítulos", message: nil, preferredStyle: .actionSheet)
        let audio = audioTracks, own = Self.wanted(subtitleTracks, current: player.currentVideoSubTitleIndex)
        if !audio.isEmpty {
            menu.addAction(UIAlertAction(title: "Audio", style: .default) { [weak self] _ in
                guard let self else { return }
                self.choose("Audio", audio, current: self.player.currentAudioTrackIndex) {
                    self.player.currentAudioTrackIndex = $0
                }
            })
        }
        if own.contains(where: { $0.index >= 0 }) {
            menu.addAction(UIAlertAction(title: "Subtítulos del vídeo", style: .default) { [weak self] _ in
                guard let self else { return }
                self.choose("Subtítulos del vídeo", own, current: self.player.currentVideoSubTitleIndex) {
                    self.player.currentVideoSubTitleIndex = $0
                    self.subtitles.choose(nil)
                }
            })
        }
        if let notice = subtitles.notice {
            menu.message = "\(subtitles.title): \(notice)"
        } else {
            menu.addAction(UIAlertAction(title: subtitles.title, style: .default) { [weak self] _ in
                self?.showExternalSubtitles()
            })
        }
        menu.addAction(UIAlertAction(title: "Ajustar subtítulos", style: .default) { [weak self] _ in self?.showSubtitleSettings() })
        menu.addAction(UIAlertAction(title: "Cancelar", style: .cancel))
        present(menu, animated: true)
    }

    private func applyDelay() { player.currentVideoSubTitleDelay = Int(subtitles.delay * 1_000_000) }

    /// Los subtítulos del vídeo los dibuja VLC, que sin esto usa letras de una décima parte de la pantalla.
    /// VLCKit tiene este método, y la app oficial de VLC lo usa, pero no está en sus cabeceras.
    static let sizeSelector = NSSelectorFromString("setTextRendererFontSize:")

    private func applySize() {
        guard player.responds(to: Self.sizeSelector) else { return }
        player.perform(Self.sizeSelector, with: NSNumber(value: subtitles.style.size.vlcRelative))
    }

    private func showSubtitleSettings() {
        let menu = UIAlertController(title: "Ajustar subtítulos", message: "El color solo cambia los subtítulos de los addons.",
                                     preferredStyle: .actionSheet)
        menu.addAction(UIAlertAction(title: "Retraso: \(SubtitleDelay.text(subtitles.delay))", style: .default) { [weak self] _ in
            self?.showDelay()
        })
        menu.addAction(UIAlertAction(title: "Tamaño: \(subtitles.style.size.rawValue)", style: .default) { [weak self] _ in
            guard let self else { return }
            let sizes = SubtitleStyle.Size.allCases
            self.choose("Tamaño", sizes.map(\.rawValue), current: self.subtitles.style.size.rawValue) {
                self.subtitles.style.size = sizes[$0]
                self.applySize()
            }
        })
        menu.addAction(UIAlertAction(title: "Color: \(subtitles.style.color.rawValue)", style: .default) { [weak self] _ in
            guard let self else { return }
            let colors = SubtitleStyle.Color.allCases
            self.choose("Color", colors.map(\.rawValue), current: self.subtitles.style.color.rawValue) { self.subtitles.style.color = colors[$0] }
        })
        menu.addAction(UIAlertAction(title: "Cerrar", style: .cancel))
        present(menu, animated: true)
    }

    private func choose(_ title: String, _ names: [String], current: String, set: @escaping (Int) -> Void) {
        let options = names.enumerated().map { Track(index: Int32($0.offset), name: $0.element) }
        choose(title, options, current: Int32(names.firstIndex(of: current) ?? -1)) { set(Int($0)) }
    }

    /// Vuelve a abrirse tras cada cambio, para ir ajustando mientras se ve el vídeo.
    private func showDelay() {
        let menu = UIAlertController(title: "Retraso de los subtítulos", message: SubtitleDelay.text(subtitles.delay), preferredStyle: .actionSheet)
        func add(_ title: String, _ change: @escaping () -> Void) {
            menu.addAction(UIAlertAction(title: title, style: .default) { [weak self] _ in
                change()
                self?.applyDelay()
                self?.showDelay()
            })
        }
        let subtitles = subtitles
        add("Más tarde (+0,5 s)") { subtitles.shift(by: SubtitleDelay.step) }
        add("Antes (−0,5 s)") { subtitles.shift(by: -SubtitleDelay.step) }
        if subtitles.delay != 0 { add("Quitar el retraso") { subtitles.setDelay(0) } }
        menu.addAction(UIAlertAction(title: "Listo", style: .cancel))
        present(menu, animated: true)
    }

    private func showExternalSubtitles() {
        let menu = UIAlertController(title: subtitles.title, message: nil, preferredStyle: .actionSheet)
        menu.addAction(UIAlertAction(title: subtitles.selected == nil ? "✓ Desactivados" : "Desactivados", style: .default) { [weak self] _ in
            self?.subtitles.choose(nil)
        })
        for language in subtitles.languages {
            let mark = language.tracks.contains { $0 == subtitles.selected } ? "✓ " : ""
            menu.addAction(UIAlertAction(title: mark + language.name, style: .default) { [weak self] _ in
                guard let self else { return }
                let options = language.tracks.prefix(15).enumerated().map { Track(index: Int32($0.offset), name: "Opción \($0.offset + 1)") }
                let current = language.tracks.firstIndex { $0 == self.subtitles.selected } ?? -1
                self.choose(language.name, options, current: Int32(current)) {
                    self.player.currentVideoSubTitleIndex = -1
                    self.subtitles.choose(language.tracks[Int($0)])
                }
            })
        }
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
        setOverlay(visible: true)
        hideTask?.cancel()
        hideTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(self?.preview == nil ? 4 : 10))
            guard !Task.isCancelled, let self else { return }
            if self.preview != nil { return self.cancelScrub() }
            guard self.player.isPlaying else { return }
            self.setOverlay(visible: false)
        }
    }

    /// Los subtítulos suben mientras la barra está a la vista, para que no se tapen.
    private func setOverlay(visible: Bool) {
        overlay.isHidden = !visible
        view.layoutIfNeeded()
        subtitles.view.lift = visible ? overlay.bounds.height : 0
    }

    private func refresh() {
        bar.isHidden = duration <= 0
        let shown = preview ?? position
        bar.progress = duration > 0 ? Float(shown / duration) : 0
        bar.progressTintColor = preview == nil ? .white : .systemYellow
        bar.transform = CGAffineTransform(scaleX: 1, y: preview == nil ? 1 : 2)
        timeLabel.font = .preferredFont(forTextStyle: preview == nil ? .caption1 : .title3)
        hint.text = preview == nil
            ? "◀ 10 s   ▶ 30 s   Desliza o mantén ◀ ▶ para ir a otro punto   ▼ Audio y subtítulos"
            : "Pulsa para ir a este punto   ◀ ▶ para ajustar   Menú para cancelar"
        let format = Duration.TimeFormatStyle(pattern: .hourMinuteSecond)
        let now = Duration.seconds(shown).formatted(format)
        timeLabel.text = duration > 0 ? "\(now) / \(Duration.seconds(duration).formatted(format))" : now
    }

    private func persist() {
        guard duration > 0 else { return }
        save?(position, duration)
        lastSave = position
    }

    private func report(_ result: Result) {
        guard !reported, !closed else { return }
        reported = true
        persist()
        if result == .ended, let source = request?.source { SourceNotes.shared.markWorking(source) }
        finish?(result)
    }

    private func timeChanged() {
        guard !closed, !reported, !asking else { return }
        let time = Double(player.time.intValue) / 1000
        // Al reabrir a mitad, VLC puede avisar primero del segundo cero.
        if !gotTime, everPlayed, time < 1, position > 10 { return }
        gotTime = true
        everPlayed = true
        position = time
        watch.moved(to: time)
        let length = Double(player.media?.length.intValue ?? 0) / 1000
        if length > 0 { duration = length }
        lastTick = Date()
        spinner.stopAnimating()
        refresh()
        chooseLanguages()
        if languagesChosen { tracksInUse = (player.currentAudioTrackIndex, player.currentVideoSubTitleIndex) }
        if abs(position - lastSave) >= 15 { persist() }
    }

    private func stateChanged(_ state: VLCMediaPlayerState) {
        guard !closed, !reported, !asking else { return }
        switch state {
        case .playing:
            spinner.stopAnimating()
            showOverlay()
        case .paused:
            showOverlay()
        case .error:
            interrupted()
        case .ended, .stopped:
            // Un reproductor recién creado también está en `stopped`.
            if state == .stopped, !gotTime { return }
            // VLC también termina así si se corta la conexión a mitad.
            if Self.isCut(position: position, duration: duration) || isLive || !everPlayed { interrupted() } else { report(.ended) }
        default:
            break
        }
    }
}

// MARK: - Cortes

extension VLCController {
    /// Una vez por segundo. VLC puede congelarse sin avisar de ningún error.
    private func checkProgress() {
        guard !closed, !reported else { return }
        // Al cambiar de vídeo, el anterior puede volver a permitir el reposo cuando este ya está abierto.
        UIApplication.shared.isIdleTimerDisabled = true
        guard !asking else { return }
        if userPaused { return watch.rest() }
        if watch.silence() > 3 { spinner.startAnimating() }
        if watch.isStalled() { return interrupted() }
        if gotTime, image.isMissing(hasImage: player.hasVideoOut, advancing: player.isPlaying && watch.silence() < 2),
           presentedViewController == nil { askAboutImage() }
    }

    private static func name(_ state: VLCMediaPlayerState) -> String {
        switch state {
        case .stopped: "detenido"
        case .opening: "abriendo"
        case .buffering: "cargando"
        case .ended: "terminado"
        case .error: "error"
        case .playing: "reproduciendo"
        case .paused: "en pausa"
        default: "estado \(state.rawValue)"
        }
    }

    /// Reintenta una vez en el mismo punto y, si vuelve a fallar, pregunta.
    private func interrupted() {
        let cut = PlaybackCut(player: "VLC", state: Self.name(player.state), position: position,
                              duration: duration, silence: watch.silence())
        persist()
        let retry = everPlayed && watch.useRetry()
        CutLog.shared.add(cut, title: titleLabel.text ?? "", retried: retry)
        if retry { return reopen() }
        if let source = request?.source { SourceNotes.shared.markFailed(source) }
        ask(cut)
    }

    /// El tiempo avanza pero no hay imagen. Puede ser una radio, así que se pregunta sin parar nada.
    private func askAboutImage() {
        image.asked = true
        let cut = PlaybackCut(player: "VLC", state: "sin imagen", position: position, duration: duration, silence: 0)
        CutLog.shared.add(cut, title: titleLabel.text ?? "", retried: false)
        func leave(_ result: Result) -> (UIAlertAction) -> Void {
            { [weak self] _ in
                if let source = self?.request?.source { SourceNotes.shared.markFailed(source) }
                self?.report(result)
            }
        }
        let alert = UIAlertController(title: ImageWatch.title, message: ImageWatch.message, preferredStyle: .alert)
        if hasApple { alert.addAction(UIAlertAction(title: "Probar con el reproductor de Apple", style: .default, handler: leave(.apple))) }
        if hasNext { alert.addAction(UIAlertAction(title: "Siguiente fuente", style: .default, handler: leave(.next))) }
        alert.addAction(UIAlertAction(title: "Seguir así", style: .cancel))
        present(alert, animated: true)
    }

    private func reopen() {
        guard let request, !closed, !reported else { return }
        cancelScrub()
        discard()
        let old = video
        video = UIView()
        player = VLCMediaPlayer()
        discarded = false
        languagesChosen = false
        gotTime = false
        userPaused = false
        asking = false
        prepare(request.url, request.source, start: isLive || position < 1 ? nil : position)
        place(video, above: old)
        player.drawable = video
        player.play()
        watch.opened(again: everPlayed)
        spinner.startAnimating()
        showOverlay()
    }

    private func ask(_ cut: PlaybackCut) {
        asking = true
        cancelScrub()
        discard()
        spinner.stopAnimating()
        let title = everPlayed ? "La fuente ha dejado de responder" : "VLC no puede abrir esta fuente"
        let alert = UIAlertController(title: title, message: cut.description, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Reintentar", style: .default) { [weak self] _ in self?.reopen() })
        if hasNext {
            alert.addAction(UIAlertAction(title: "Siguiente fuente", style: .default) { [weak self] _ in self?.report(.next) })
        }
        alert.addAction(UIAlertAction(title: "Salir", style: .cancel) { [weak self] _ in self?.report(.closed) })
        // Puede estar abierto el menú de audio y subtítulos.
        if presentedViewController != nil {
            dismiss(animated: false) { [weak self] in self?.present(alert, animated: true) }
        } else {
            present(alert, animated: true)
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
