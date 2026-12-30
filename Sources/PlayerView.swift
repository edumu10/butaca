import AVKit
import SwiftUI

struct SourcesView: View {
    /// Resultado de un addon; nil mientras no responde.
    private enum Answer { case sources([RankedSource]), failed }

    /// Cambia si la reproducción pasa a otro episodio.
    @State private var target: PlayTarget
    @EnvironmentObject private var addons: AddonStore
    @EnvironmentObject private var library: LibraryStore
    @ObservedObject private var notes = SourceNotes.shared
    @State private var checkTask: Task<Void, Never>?
    @State private var tabs: [Addon] = []
    @State private var answers: [String: Answer] = [:]
    @State private var tab: String?
    @State private var tabChosen = false
    @State private var showOthers = false
    @State private var loading = true
    @State private var playing: Playback?
    @State private var generation = 0
    @State private var loadedKey: String?
    /// Busca y abre la mejor fuente. Al salir del vídeo queda la lista, por si se quiere otra.
    @State private var direct: Bool
    /// Pasado este tiempo no se espera a los addons más lentos.
    private static let patience = 10.0
    @State private var impatient = false

    init(target: PlayTarget, direct: Bool = false) {
        _target = State(initialValue: target)
        _direct = State(initialValue: direct)
    }

    var body: some View {
        ZStack {
            if direct { searching } else { list }
        }
        .task(id: target.key) { if loadedKey != target.key { await load() } }
        .fullScreenCover(item: $playing) { item in
            PlayerScreen(playback: item) { target = $0 }
        }
        .onDisappear { checkTask?.cancel() }
    }

    private var searching: some View {
        VStack(spacing: 40) {
            Text(target.title).font(.title2).multilineTextAlignment(.center)
            HStack(spacing: 20) { ProgressView(); Text("Buscando la mejor fuente…") }
            Button("Elegir fuente") { direct = false }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var list: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 30) {
                Text(target.title).font(.title2)
                if let p = library.resumePosition(target) {
                    Text("Continuará en \(Duration.seconds(p).formatted(.time(pattern: .hourMinuteSecond)))")
                        .foregroundStyle(.secondary)
                }
                if tabs.isEmpty {
                    if !loading {
                        Text("Añade un addon que ofrezca vídeo desde la pestaña Addons.").foregroundStyle(.secondary)
                    }
                } else {
                    tabBar
                    if let addon = tabs.first(where: { $0.id == tab }) { content(addon) }
                }
                if !loading { Button("Volver a buscar") { Task { await load() } } }
            }
            .padding(.vertical, 40)
        }
        .scrollClipDisabled()
    }

    private func playBest() {
        guard direct else { return }
        let lists = tabs.compactMap { addon -> (addon: Addon, sources: [RankedSource])? in
            guard case .sources(let sources) = answers[addon.id] else { return nil }
            return (addon, sources)
        }
        guard let best = RankedSource.best(in: lists) else { return }
        tab = best.addon.id
        tabChosen = true
        play(best.source, best.addon)
        direct = false
    }

    private func play(_ source: MediaSource, _ addon: Addon) {
        // La conexión, para el vídeo.
        checkTask?.cancel()
        var others: [MediaSource] = []
        if case .sources(let list) = answers[addon.id] { others = source.others(in: visible(list).map(\.source)) }
        playing = Playback(addon: addon, source: source, target: target, start: library.resumePosition(target), others: others)
    }

    private var tabBar: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 24) {
                ForEach(tabs) { addon in
                    Button {
                        tab = addon.id
                        tabChosen = true
                        showOthers = false
                    } label: {
                        HStack(spacing: 14) {
                            if addon.id == tab { Image(systemName: "checkmark") }
                            Text(addon.manifest.name)
                            switch answers[addon.id] {
                            case .sources(let list): Text("\(visible(list).count)").foregroundStyle(.secondary)
                            case .failed: Image(systemName: "exclamationmark.triangle")
                            case nil: ProgressView()
                            }
                        }
                    }
                    .accessibilityAddTraits(addon.id == tab ? .isSelected : [])
                }
            }
            .padding(.vertical, 20)
        }
        .scrollClipDisabled()
        .focusSection()
    }

    private func visible(_ list: [RankedSource]) -> [RankedSource] { list.filter { $0.info.checked(notes[$0.source]).language != .other } }

    @ViewBuilder private func content(_ addon: Addon) -> some View {
        switch answers[addon.id] {
        case nil:
            HStack(spacing: 20) { ProgressView(); Text("Buscando fuentes…") }
        case .failed:
            Text("\(addon.manifest.name) no ha respondido.").foregroundStyle(.secondary)
        case .sources(let list):
            let shown = showOthers ? list : visible(list)
            let hidden = list.count - shown.count
            if list.isEmpty { Text("No tiene fuentes para este título.").foregroundStyle(.secondary) }
            checkButton(shown.map(\.source))
            ForEach(Array(shown.enumerated()), id: \.offset) { _, item in row(item, addon) }
            if hidden > 0 {
                Button("Mostrar \(hidden) en otros idiomas") { showOthers = true }
            }
        }
    }

    /// Hay que pedirlo: abre cada enlace, y con algunos servicios eso cuenta como uso.
    @ViewBuilder private func checkButton(_ sources: [MediaSource]) -> some View {
        let waiting = sources.filter { $0.unsupportedReason == nil && notes[$0]?.audio == nil && !notes.isUnreachable($0) }.prefix(10)
        if !notes.checking.isEmpty {
            // Sigue siendo un botón para no perder el foco.
            Button {} label: { HStack(spacing: 20) { ProgressView(); Text("Comprobando el idioma…") } }
        } else if !waiting.isEmpty {
            Button {
                checkTask = Task { await notes.check(Array(waiting)) }
            } label: {
                Label(waiting.count == 1 ? "Comprobar el idioma de 1 fuente" : "Comprobar el idioma de \(waiting.count) fuentes", systemImage: "waveform.badge.magnifyingglass")
            }
        }
    }

    private func row(_ item: RankedSource, _ addon: Addon) -> some View {
        let source = item.source
        let note = notes[source]
        let info = item.info.checked(note)
        return Button {
            play(source, addon)
        } label: {
            HStack(spacing: 30) {
                Image(systemName: source.unsupportedReason == nil ? "play.circle" : "nosign")
                VStack(alignment: .leading) {
                    Text(source.name ?? "Fuente").lineLimit(2)
                    if !info.summary.isEmpty { Text(info.summary).font(.callout).bold() }
                    if source.unsupportedReason == nil {
                        if notes.isUnreachable(source) {
                            Label("No se ha podido comprobar el idioma", systemImage: "questionmark.circle").font(.caption)
                        } else if let status = item.info.languageStatus(note) {
                            Label(status.text, systemImage: status.symbol).font(.caption)
                        }
                        ForEach(source.warnings(info, note), id: \.text) { warning in
                            Label(warning.text, systemImage: "exclamationmark.triangle").font(.caption)
                        }
                    }
                    if let detail = source.title ?? source.description {
                        Text(detail).font(.caption).lineLimit(3).foregroundStyle(.secondary)
                    }
                    if let reason = source.unsupportedReason {
                        Text(reason).font(.caption)
                    } else if source.usesVLC(info) {
                        Text("Se abre con VLC").font(.caption).foregroundStyle(.secondary)
                    }
                }
                // Dentro de un botón, los textos de varias líneas se centran si no se indica.
                .multilineTextAlignment(.leading)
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
        showOthers = false
        answers = [:]
        tabs = addons.addons.filter {
            $0.manifest.supports("stream", type: target.meta.type, id: target.videoId)
        }
        if !tabs.contains(where: { $0.id == tab }) {
            tab = tabs.first?.id
            tabChosen = false
        }
        let candidates = tabs
        impatient = false
        let clock = Task {
            try? await Task.sleep(for: .seconds(Self.patience))
            guard !Task.isCancelled else { return }
            impatient = true
            playBest()
        }
        defer { clock.cancel() }
        await withTaskGroup(of: (Addon, [MediaSource]?).self) { tasks in
            for addon in candidates {
                tasks.addTask {
                    (addon, try? await AddonClient.streams(addon, type: target.meta.type, id: target.videoId))
                }
            }
            // Cada addon se rellena en cuanto responde, sin esperar al más lento.
            for await (addon, sources) in tasks {
                guard current == generation, !Task.isCancelled else { return }
                answers[addon.id] = sources.map { Answer.sources(RankedSource.sort($0, title: target.meta.allNames, note: { notes[$0] })) } ?? .failed
                if impatient { playBest() }
            }
        }
        guard current == generation, !Task.isCancelled else { return }
        loading = false
        loadedKey = target.key
        playBest()
        direct = false
        // Si la primera pestaña no tiene nada, se abre la primera que sí.
        if !tabChosen, !hasSources(tab), let useful = tabs.first(where: { hasSources($0.id) }) { tab = useful.id }
    }

    private func hasSources(_ id: String?) -> Bool {
        guard let id, case .sources(let list) = answers[id] else { return false }
        return !visible(list).isEmpty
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
    @EnvironmentObject private var updater: Updater
    private enum Engine { case apple, vlc }
    /// El que se ha elegido a mano en un aviso.
    @State private var chosen: Engine?
    private enum Following { case searching, known(PlayTarget?), failed }
    @State private var following = Following.searching
    @State private var next: PlayTarget?
    /// Ha terminado sin saber si hay otro episodio.
    @State private var waiting = false
    @State private var counting = false

    var body: some View {
        Group {
            if counting, let next {
                NextEpisodeView(finished: playback, next: next) { source, others in
                    moved(next)
                    playback = Playback(addon: playback.addon, source: source, target: next,
                                        start: library.resumePosition(next), others: others)
                    self.next = nil
                    // VLC se mantiene, pero el siguiente episodio puede venir en un formato que Apple no abre.
                    if chosen == .apple { chosen = nil }
                    counting = false
                } chooseSource: {
                    moved(next)
                    dismiss()
                } cancel: {
                    dismiss()
                }
            } else if waiting {
                FollowingView(failed: lookUpFailed, retry: { Task { await lookUp() } }, close: { dismiss() })
            } else if chosen.map({ $0 == .vlc }) ?? playback.source.usesVLC(SourceInfo(playback.source)) {
                // Si Apple falló a mitad, se sigue desde lo último guardado.
                VLCScreen(source: playback.source, target: playback.target,
                          start: place, ended: { ended() }, next: nextSource,
                          tryApple: playback.source.needsVLC ? nil : { chosen = .apple })
                    .id(playback.id)
            } else {
                AppleScreen(source: playback.source, target: playback.target, start: place, ended: { ended() },
                            next: nextSource) { chosen = .vlc }
                    .id(playback.id)
            }
        }
        .onAppear { updater.playing = true }
        .onDisappear {
            updater.playing = false
            // Ya con la conexión libre, para que la próxima vez se sepa el idioma de verdad.
            let seen = playback
            if !seen.target.isLive { Task { await SourceNotes.shared.check(seen.source) } }
        }
        .task(id: playback.id) {
            waiting = false
            following = .searching
            // Con tres intentos se superan los fallos pasajeros. Al terminar el vídeo se puede volver a probar.
            for pause in [0, 10, 60] {
                try? await Task.sleep(for: .seconds(pause))
                guard !Task.isCancelled else { return }
                await lookUp()
                if case .known = following { return }
            }
        }
    }

    private func lookUp() async {
        let id = playback.id
        following = .searching
        let result: Following
        do { result = .known(try await NextEpisode.target(after: playback.target, addons: addons.addons)) } catch {
            result = .failed
        }
        guard !Task.isCancelled, id == playback.id else { return }
        following = result
        guard case .known(let found) = result else { return }
        next = found
        if waiting {
            waiting = false
            ended()
        }
    }

    private var lookUpFailed: Bool {
        if case .failed = following { return true }
        return false
    }

    /// Por dónde va esta reproducción, aunque ya cuente como vista.
    private var place: Double? { library.position(playback.target, since: playback.began) ?? playback.start }

    /// Abre la siguiente fuente en el mismo punto, o nil si no quedan.
    private var nextSource: (() -> Void)? {
        guard let source = playback.others.first else { return nil }
        return {
            let place = place
            chosen = nil
            playback = Playback(addon: playback.addon, source: source, target: playback.target,
                                start: place,
                                others: Array(playback.others.dropFirst()))
        }
    }

    private func ended() {
        switch following {
        case .known(.none): dismiss()
        case .known: counting = true
        case .searching: waiting = true
        case .failed:
            waiting = true
            Task { await lookUp() }
        }
    }
}

/// Al terminar, mientras se averigua si hay otro episodio.
private struct FollowingView: View {
    var failed: Bool
    var retry: () -> Void
    var close: () -> Void

    var body: some View {
        VStack(spacing: 40) {
            if failed {
                Text("No se ha podido saber si hay otro episodio").font(.title2)
                Text("Los addons no responden. Puede ser algo pasajero.").foregroundStyle(.secondary)
            } else {
                HStack(spacing: 20) { ProgressView(); Text("Buscando el siguiente episodio…") }
            }
            HStack(spacing: 40) {
                if failed { Button("Reintentar", action: retry) }
                Button("Salir", action: close)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.black)
    }
}

private struct AppleScreen: View {
    var source: MediaSource
    var target: PlayTarget
    var start: Double?
    var ended: () -> Void
    var next: (() -> Void)?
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
                Button("Reintentar") { model.retry() }
                if let next {
                    Button("Siguiente fuente") {
                        switching = true
                        next()
                    }
                }
                Button("Probar con VLC") {
                    switching = true
                    tryVLC()
                }
                Button("Volver", role: .cancel) { dismiss() }
            } message: {
                Text(model.error ?? "")
            }
            .alert(ImageWatch.title, isPresented: Binding(get: { model.noImage && model.error == nil && !switching }, set: { if !$0 { model.noImage = false } })) {
                Button("Probar con VLC") {
                    switching = true
                    SourceNotes.shared.markFailed(source)
                    tryVLC()
                }
                if let next {
                    Button("Siguiente fuente") {
                        switching = true
                        SourceNotes.shared.markFailed(source)
                        next()
                    }
                }
                Button("Seguir así", role: .cancel) {}
            } message: {
                Text(ImageWatch.message)
            }
    }

    /// Con el botón Menu el aviso se cierra sin pulsar nada. Se espera un instante porque
    /// SwiftUI puede avisar del cierre antes de ejecutar la acción del botón.
    private func alertClosed() {
        DispatchQueue.main.async { if !switching && model.error != nil { dismiss() } }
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
        controller.transportBarCustomMenuItems = [menu, settings]
        model.apply(subtitles.style)
    }

    /// El tamaño y el color valen también para los subtítulos del vídeo; el retraso, solo para los de los addons.
    private var settings: UIMenu {
        let later = UIAction(title: "Más tarde (+0,5 s)", attributes: .keepsMenuPresented) { _ in subtitles.shift(by: SubtitleDelay.step) }
        let sooner = UIAction(title: "Antes (−0,5 s)", attributes: .keepsMenuPresented) { _ in subtitles.shift(by: -SubtitleDelay.step) }
        let reset = UIAction(title: "Quitar el retraso") { _ in subtitles.setDelay(0) }
        let sizes = SubtitleStyle.Size.allCases.map { size in
            UIAction(title: size.rawValue, state: size == subtitles.style.size ? .on : .off) { _ in subtitles.style.size = size }
        }
        let colors = SubtitleStyle.Color.allCases.map { color in
            UIAction(title: color.rawValue, state: color == subtitles.style.color ? .on : .off) { _ in subtitles.style.color = color }
        }
        return UIMenu(title: "Ajustar subtítulos", image: UIImage(systemName: "textformat.size"), children: [
            UIMenu(title: "Retraso: \(SubtitleDelay.text(subtitles.delay))", children: [
                UIAction(title: "Solo para los subtítulos de los addons", attributes: .disabled) { _ in }, later, sooner, reset
            ]),
            UIMenu(title: "Tamaño", children: sizes),
            UIMenu(title: "Color", children: colors)
        ])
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
        if let notice = subtitles.notice {
            return UIMenu(title: subtitles.title, image: UIImage(systemName: "text.bubble"),
                          children: [UIAction(title: notice, attributes: .disabled) { _ in }])
        }
        var children: [UIMenuElement] = [off]
        for language in languages { children.append(language) }
        return UIMenu(title: subtitles.title, image: UIImage(systemName: "text.bubble"), children: children)
    }
}

@MainActor
final class PlayerModel: ObservableObject {
    let player = AVPlayer()
    @Published private(set) var error: String?
    @Published private(set) var ended = false
    @Published var noImage = false

    private var timers: [Any] = []
    private var subtitles: ExternalSubtitles?
    private var statusObservation: NSKeyValueObservation?
    private var observers: [NSObjectProtocol] = []
    private var started = false
    /// Ya se ha puesto en marcha; antes de eso, AVPlayer figura como pausado.
    private var begun = false
    private var lastPosition: Double?
    private var request: (source: MediaSource, target: PlayTarget, subtitles: ExternalSubtitles)?
    private var watch = StallWatch()
    private var image = ImageWatch()
    /// El vídeo no se puede descodificar, aunque el reproductor lo dé por bueno.
    private var badVideo = false
    /// Pistas en uso, para ponerlas igual al reintentar. Nil si no hay ninguna elegida.
    private var tracksInUse: (audio: Int?, subtitle: Int?)?
    private var groups: (audio: AVMediaSelectionGroup?, subtitles: AVMediaSelectionGroup?) = (nil, nil)
    private var watchTimer: Timer?
    private var save: ((Double, Double) -> Void)?

    func open(_ source: MediaSource, target: PlayTarget, start: Double?, subtitles: ExternalSubtitles,
              save: @escaping (Double, Double) -> Void) {
        guard player.currentItem == nil else { return }
        guard let url = source.url.flatMap({ URL(string: $0) }) else {
            error = "La fuente no es válida."
            return
        }
        self.save = save
        request = (source, target, subtitles)
        lastPosition = start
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
            Task { @MainActor in
                // Tras reintentar puede llegar un aviso del vídeo anterior.
                guard self?.player.currentItem === item else { return }
                self?.statusChanged(status, message: message, start: start, source: source, target: target)
            }
        }
        observers.append(NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.persist()
                SourceNotes.shared.markWorking(source)
                self?.ended = true
            }
        })
        observers.append(NotificationCenter.default.addObserver(
            forName: .AVPlayerItemFailedToPlayToEndTime, object: item, queue: .main
        ) { [weak self] note in
            let cause = note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error
            let message = cause?.localizedDescription
            Task { @MainActor in
                guard self?.player.currentItem === item else { return }
                self?.interrupted(message)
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
        apply(subtitles.style)
        watch.opened()
        watchTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkProgress() }
        }
    }

    // MARK: Cortes

    private func checkProgress() {
        guard error == nil, !ended, player.currentItem != nil else { return }
        if begun {
            if player.timeControlStatus == .paused { return watch.rest() }
            let time = player.currentTime().seconds
            if time.isFinite {
                watch.moved(to: time)
                lastPosition = time
            }
        }
        if watch.isStalled() { return interrupted(nil) }
        guard begun, let item = player.currentItem else { return }
        let advancing = player.timeControlStatus == .playing && watch.silence() < 2
        if image.isMissing(hasImage: item.presentationSize != .zero && !badVideo, advancing: advancing) {
            image.asked = true
            let cut = PlaybackCut(player: "Apple", state: "sin imagen", position: lastPosition ?? 0, duration: item.duration.seconds, silence: 0)
            CutLog.shared.add(cut, title: request?.target.title ?? "", retried: false)
            noImage = true
        }
    }

    /// Los subtítulos del vídeo los dibuja Apple. Con el aspecto de fábrica se respetan los ajustes de tvOS.
    func apply(_ style: SubtitleStyle) {
        guard let item = player.currentItem else { return }
        let rules = Self.rules(style)
        if item.textStyleRules != rules { item.textStyleRules = rules }
    }

    static func rules(_ style: SubtitleStyle) -> [AVTextStyleRule]? {
        let normal = SubtitleStyle()
        var attributes: [String: Any] = [:]
        if style.size != normal.size {
            attributes[kCMTextMarkupAttribute_BaseFontSizePercentageRelativeToVideoHeight as String] = Double(style.size.points) / 1080 * 100
        }
        if style.color != normal.color {
            var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
            style.color.value.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
            attributes[kCMTextMarkupAttribute_ForegroundColorARGB as String] = [alpha, red, green, blue].map { Double($0) }
        }
        guard !attributes.isEmpty else { return nil }
        return AVTextStyleRule(textMarkupAttributes: attributes).map { [$0] }
    }

    /// Reintenta una vez en el mismo punto y, si vuelve a fallar, avisa.
    private func interrupted(_ message: String?) {
        guard error == nil, !ended, let item = player.currentItem else { return }
        let state = switch player.timeControlStatus {
        case .paused: "en pausa"
        case .playing: "reproduciendo"
        default: "esperando datos"
        }
        let cut = PlaybackCut(player: "Apple", state: state, position: lastPosition ?? 0,
                              duration: item.duration.seconds, silence: watch.silence())
        let again = begun && watch.useRetry()
        CutLog.shared.add(cut, title: request?.target.title ?? "", retried: again)
        if again { return retry() }
        if let source = request?.source { SourceNotes.shared.markFailed(source) }
        persist()
        player.pause()
        error = "\(message ?? "La fuente ha dejado de responder.")\n\(cut)"
    }

    /// Abre la misma fuente donde se quedó.
    func retry() {
        guard let request, let save else { return }
        let position = request.target.isLive ? nil : lastPosition
        if begun, let selection = player.currentItem?.currentMediaSelection {
            func index(_ group: AVMediaSelectionGroup?) -> Int? {
                group.flatMap { group in selection.selectedMediaOption(in: group).flatMap { group.options.firstIndex(of: $0) } }
            }
            tracksInUse = (index(groups.audio), index(groups.subtitles))
        }
        close()
        started = false
        begun = false
        error = nil
        open(request.source, target: request.target, start: position, subtitles: request.subtitles, save: save)
    }

    func close() {
        persist()
        player.pause()
        watchTimer?.invalidate()
        watchTimer = nil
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
                if player.currentItem === item {
                    player.play()
                    begun = true
                }
            }
        case .failed:
            interrupted(message ?? "Formato no compatible o fuente caída.")
        default:
            break
        }
    }

    // MARK: Idioma

    /// Audio en español si lo hay. Si no, subtítulos en español (del vídeo o de un addon) y, si faltan, en inglés.
    private func chooseLanguages(source: MediaSource, target: PlayTarget) async {
        guard let item = player.currentItem else { return }
        let asset = item.asset
        badVideo = await Self.isUnplayable(asset)
        groups = (try? await asset.loadMediaSelectionGroup(for: .audible), try? await asset.loadMediaSelectionGroup(for: .legible))
        if let tracksInUse {
            if let group = groups.audio, let i = tracksInUse.audio, group.options.indices.contains(i) { item.select(group.options[i], in: group) }
            if let group = groups.subtitles {
                item.select(tracksInUse.subtitle.flatMap { group.options.indices.contains($0) ? group.options[$0] : nil }, in: group)
            }
            return
        }
        var spoken: [String] = []
        if let group = groups.audio {
            if let best = Self.best(group) { item.select(best, in: group) }
            if let option = item.currentMediaSelection.selectedMediaOption(in: group) { spoken = Self.names(option) }
        } else if let track = try? await asset.loadTracks(withMediaType: .audio).first {
            spoken = [try? await track.load(.extendedLanguageTag), try? await track.load(.languageCode)].compactMap { $0 ?? nil }
        }
        let known = spoken.filter { $0 != "und" }
        let isSpanish = known.isEmpty ? Spanish.isDubbed(source, title: target.meta.allNames) : known.contains { Spanish.rank($0) > 0 }
        guard !target.isLive else { return }
        let legible = groups.subtitles
        if isSpanish {
            if let legible { item.select(nil, in: legible) }
        } else if let legible, let best = Self.best(legible), Self.names(best).contains(where: { Spanish.rank($0) > 0 }) {
            item.select(best, in: legible)
        } else {
            if !known.isEmpty {
                subtitles?.fallback = { [weak self] in
                    if let legible, let english = Self.best(legible) {
                        item.select(english, in: legible)
                    } else {
                        self?.subtitles?.showBest()
                    }
                }
            }
            subtitles?.wantsSpanish = true
        }
    }

    /// Hay vídeo, pero este Apple TV no sabe descodificar ninguna de sus pistas.
    private static func isUnplayable(_ asset: AVAsset) async -> Bool {
        guard let tracks = try? await asset.loadTracks(withMediaType: .video), !tracks.isEmpty else { return false }
        for track in tracks {
            let isDecodable = try? await track.load(.isDecodable)
            if isDecodable != false { return false }
        }
        return true
    }

    private static func names(_ option: AVMediaSelectionOption) -> [String] {
        [option.extendedLanguageTag, option.displayName].compactMap { $0 }
    }

    private static func best(_ group: AVMediaSelectionGroup) -> AVMediaSelectionOption? {
        func rank(_ option: AVMediaSelectionOption) -> Int {
            // Los forzados solo traducen carteles.
            option.hasMediaCharacteristic(.containsOnlyForcedSubtitles) ? 0 : names(option).map(Language.rank).max() ?? 0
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
