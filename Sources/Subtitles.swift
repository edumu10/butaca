import SwiftUI
import UIKit

/// Preferencia de idioma: castellano, luego español de Latinoamérica.
enum Spanish {
    /// 0 si no es español; cuanto mayor, mejor. Admite códigos (`spa`, `es-419`) y nombres (`Track 1 - [Spanish]`).
    static func rank(_ text: String?) -> Int {
        guard let text = text?.lowercased() else { return 0 }
        let words = Set(text.components(separatedBy: CharacterSet.alphanumerics.inverted))
        let latin = !words.isDisjoint(with: ["419", "mx", "latino", "latam", "latinoamérica", "latinoamericano", "spl", "ea"])
            || (words.contains("latin") && (words.contains("american") || words.contains("spanish")))
        let spanish = !words.isDisjoint(with: ["es", "spa", "esp", "spanish", "español", "espanol", "castellano", "castilian", "spn"])
        if latin { return spanish || !words.isDisjoint(with: ["latino", "latam", "spl", "ea"]) ? 1 : 0 }
        return spanish ? 2 : 0
    }

    /// Muchos vídeos no indican el idioma del audio, pero sí el nombre de la fuente.
    static func isDubbed(_ source: MediaSource, title: String = "") -> Bool { SourceInfo(source, title: title).isSpanish }
}

enum Language {
    static func isEnglish(_ text: String?) -> Bool {
        guard let text = text?.lowercased() else { return false }
        return !Set(text.components(separatedBy: CharacterSet.alphanumerics.inverted))
            .isDisjoint(with: ["en", "eng", "english", "inglés", "ingles"])
    }

    /// Castellano, español latino, inglés y 0 para el resto.
    static func rank(_ text: String?) -> Int {
        let spanish = Spanish.rank(text)
        return spanish > 0 ? spanish + 1 : (isEnglish(text) ? 1 : 0)
    }
}

struct SubtitleTrack: Decodable, Hashable {
    var url: String
    var lang: String
    /// Nombre del addon que lo ofrece.
    var origin: String?

    enum CodingKeys: String, CodingKey { case url, lang }

    init(url: String, lang: String) {
        self.url = url
        self.lang = lang
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        url = try c.decode(String.self, forKey: .url)
        lang = c.text(.lang) ?? "?"
    }

    var language: String {
        switch Spanish.rank(lang) {
        case 2: "Español"
        case 1: "Español latino"
        default: Locale(identifier: "es").localizedString(forLanguageCode: lang)?.capitalized ?? lang
        }
    }
}

struct Cue: Equatable {
    var start: Double
    var end: Double
    var text: String

    /// Lee SRT y WebVTT.
    static func parse(_ data: Data) -> [Cue] {
        let text = String(data: data, encoding: .utf8)
            ?? (data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) ? String(data: data, encoding: .utf16) : nil)
            ?? String(data: data, encoding: .windowsCP1252) ?? String(decoding: data, as: UTF8.self)
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
        var cues: [Cue] = []
        var i = 0
        while i < lines.count {
            let times = lines[i].components(separatedBy: "-->")
            i += 1
            guard times.count == 2, let start = seconds(times[0]), let end = seconds(times[1]) else { continue }
            var body: [String] = []
            while i < lines.count, !lines[i].trimmingCharacters(in: .whitespaces).isEmpty {
                body.append(lines[i])
                i += 1
            }
            let clean = plain(body.joined(separator: "\n"))
            if !clean.isEmpty { cues.append(Cue(start: start, end: end, text: clean)) }
        }
        return cues.sorted { $0.start < $1.start }
    }

    /// `01:02:03,450` o `02:03.450`, con posibles ajustes de posición detrás.
    private static func seconds(_ text: String) -> Double? {
        guard let stamp = text.split(whereSeparator: \.isWhitespace).first else { return nil }
        let parts = stamp.replacingOccurrences(of: ",", with: ".").split(separator: ":").map { Double($0) }
        guard (2...3).contains(parts.count), !parts.contains(nil) else { return nil }
        return parts.compactMap { $0 }.reduce(0) { $0 * 60 + $1 }
    }

    private static func plain(_ text: String) -> String {
        var s = text.replacingOccurrences(of: #"<[^>]+>|\{\\[^}]*\}"#, with: "", options: .regularExpression)
        for (entity, value) in [("&nbsp;", " "), ("&lt;", "<"), ("&gt;", ">"), ("&amp;", "&")] {
            s = s.replacingOccurrences(of: entity, with: value)
        }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Subtítulos de los addons. Se dibujan encima del vídeo, igual con AVPlayer que con VLC.
@MainActor
final class ExternalSubtitles: ObservableObject {
    struct LanguageGroup {
        var name: String
        var tracks: [SubtitleTrack]
    }

    @Published private(set) var tracks: [SubtitleTrack] = []
    @Published private(set) var selected: SubtitleTrack?
    /// Por qué no hay nada que elegir, o nil si lo hay.
    @Published private(set) var notice: String? = "Buscando…"
    let view = SubtitleView()
    @Published var style = SubtitleStyle.load() {
        didSet {
            style.save()
            view.style = style
        }
    }
    /// Solo vale para este vídeo. También se aplica a los subtítulos propios si se ve con VLC.
    @Published private(set) var delay = 0.0

    private var cues: [Cue] = []
    private var lastTime = 0.0
    private var chosenByHand = false
    /// Addons consultados: dan nombre al menú aunque no encuentren nada.
    private var asked: [String] = []
    private var finished = false
    /// Qué hacer si no hay ninguno en español. Lo pone el reproductor cuando sabe el idioma del audio.
    var fallback: (() -> Void)?
    /// Lo activa el reproductor si ni el audio ni los subtítulos del vídeo están en español.
    var wantsSpanish = false { didSet { selectAutomatically() } }

    var title: String {
        let origins = (tracks.isEmpty ? asked : tracks.compactMap(\.origin)).reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        return origins.isEmpty ? "Subtítulos externos" : origins.joined(separator: ", ")
    }

    /// Español primero y luego inglés; dentro de cada idioma, el orden que da el addon.
    var languages: [LanguageGroup] {
        var names: [String] = []
        for track in tracks where !names.contains(track.language) { names.append(track.language) }
        return names.map { name in LanguageGroup(name: name, tracks: tracks.filter { $0.language == name }) }
    }

    func load(_ source: MediaSource, target: PlayTarget, addons: [Addon]) async {
        guard !target.isLive else {
            notice = "No hay subtítulos para canales en directo"
            return
        }
        var found = source.subtitles
        let hints = source.behaviorHints
        var extra: [(String, String)] = []
        if let hash = hints?.videoHash { extra.append(("videoHash", hash)) }
        if let size = hints?.videoSize { extra.append(("videoSize", String(size))) }
        if let name = hints?.filename { extra.append(("filename", name)) }
        add(found)
        let able = addons.filter { $0.manifest.supports("subtitles", type: target.meta.type, id: target.videoId) }
        asked = able.map(\.manifest.name)
        await withTaskGroup(of: [SubtitleTrack].self) { [extra] group in
            for addon in able {
                group.addTask {
                    var tracks = (try? await AddonClient.subtitles(addon, type: target.meta.type, id: target.videoId, extra: extra)) ?? []
                    if tracks.isEmpty, !extra.isEmpty {
                        // Algunos addons no encuentran nada con los datos del archivo, pero sí con el título.
                        tracks = (try? await AddonClient.subtitles(addon, type: target.meta.type, id: target.videoId, extra: [])) ?? []
                    }
                    return tracks.map { track in
                        var track = track
                        track.origin = addon.manifest.name
                        return track
                    }
                }
            }
            for await more in group { found += more }
        }
        guard !Task.isCancelled else { return }
        finished = true
        add(found)
        if tracks.isEmpty {
            notice = able.isEmpty ? "Instala un addon de subtítulos, como OpenSubtitles" : "No hay subtítulos en español ni en inglés"
        }
    }

    private func add(_ found: [SubtitleTrack]) {
        tracks = found.unique(by: \.url).filter { Language.rank($0.lang) > 0 }.enumerated()
            .sorted { (-Language.rank($0.element.lang), $0.offset) < (-Language.rank($1.element.lang), $1.offset) }
            .map(\.element)
        if !tracks.isEmpty { notice = nil }
        selectAutomatically()
    }

    private func selectAutomatically() {
        guard wantsSpanish, !chosenByHand, selected == nil else { return }
        if let best = tracks.first, Spanish.rank(best.lang) > 0 {
            Task { await show(best) }
        } else if finished, let fallback {
            self.fallback = nil
            fallback()
        }
    }

    /// El mejor que haya, aunque esté en inglés.
    func showBest() {
        guard !chosenByHand, let best = tracks.first else { return }
        Task { await show(best) }
    }

    /// Elección de la persona: manda sobre la automática.
    func choose(_ track: SubtitleTrack?) {
        chosenByHand = true
        Task { await show(track) }
    }

    private func show(_ track: SubtitleTrack?) async {
        selected = track
        cues = []
        view.text = nil
        guard let track, let url = URL(string: track.url),
              let (data, _) = try? await URLSession.shared.data(from: url), selected == track else { return }
        cues = Cue.parse(data)
    }

    func shift(by seconds: Double) { setDelay(delay + seconds) }

    func setDelay(_ seconds: Double) {
        delay = min(max(seconds, -SubtitleDelay.limit), SubtitleDelay.limit)
        update(time: lastTime)
    }

    func update(time: Double) {
        lastTime = time
        guard !cues.isEmpty else { return }
        let time = time - delay
        let now = cues.filter { $0.start <= time && time < $0.end }.map(\.text)
        view.text = now.isEmpty ? nil : now.joined(separator: "\n")
    }
}

final class SubtitleView: UIView {
    private let label = UILabel()

    var text: String? {
        didSet {
            guard text != oldValue else { return }
            draw()
        }
    }

    var style = SubtitleStyle.load() { didSet { draw() } }

    private func draw() {
        label.attributedText = text.map {
            NSAttributedString(string: $0, attributes: [
                .font: UIFont.systemFont(ofSize: style.size.points, weight: .semibold),
                .foregroundColor: style.color.value, .strokeColor: UIColor.black, .strokeWidth: -3
            ])
        }
    }

    init() {
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        label.numberOfLines = 0
        label.textAlignment = .center
        label.layer.shadowColor = UIColor.black.cgColor
        label.layer.shadowOpacity = 0.9
        label.layer.shadowRadius = 5
        label.layer.shadowOffset = .zero
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: centerXAnchor),
            label.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, multiplier: 0.8),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -70)
        ])
    }

    required init?(coder: NSCoder) { fatalError("No se usa desde un storyboard") }

    func fill(_ parent: UIView) {
        frame = parent.bounds
        autoresizingMask = [.flexibleWidth, .flexibleHeight]
        parent.addSubview(self)
    }
}
