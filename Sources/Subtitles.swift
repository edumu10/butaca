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
    static func isDubbed(_ source: MediaSource) -> Bool {
        let text = [source.name, source.title, source.description, source.behaviorHints?.filename]
            .compactMap { $0 }.joined(separator: " ").lowercased()
        let words = Set(text.components(separatedBy: CharacterSet.alphanumerics.inverted))
        // «VOSE» o «sub español» hablan de los subtítulos, no del audio.
        guard words.isDisjoint(with: ["vose", "sub", "subs", "subtitulado", "subtítulos", "subtitulos"]) else { return false }
        return text.contains("🇪🇸") || !words.isDisjoint(with: ["castellano", "español", "espanol", "spanish", "latino"])
    }
}

struct SubtitleTrack: Decodable, Hashable {
    var url: String
    var lang: String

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
    struct Language {
        var name: String
        var tracks: [SubtitleTrack]
    }

    @Published private(set) var tracks: [SubtitleTrack] = []
    @Published private(set) var selected: SubtitleTrack?
    let view = SubtitleView()

    private var cues: [Cue] = []
    private var chosenByHand = false
    /// Lo activa el reproductor si ni el audio ni los subtítulos del vídeo están en español.
    var wantsSpanish = false { didSet { selectAutomatically() } }

    /// Español primero; dentro de cada idioma, el orden que da el addon.
    var languages: [Language] {
        var names: [String] = []
        for track in tracks where !names.contains(track.language) { names.append(track.language) }
        return names.map { name in Language(name: name, tracks: tracks.filter { $0.language == name }) }
    }

    func load(_ source: MediaSource, target: PlayTarget, addons: [Addon]) async {
        guard !target.isLive else { return }
        var found = source.subtitles
        let hints = source.behaviorHints
        var extra: [(String, String)] = []
        if let hash = hints?.videoHash { extra.append(("videoHash", hash)) }
        if let size = hints?.videoSize { extra.append(("videoSize", String(size))) }
        if let name = hints?.filename { extra.append(("filename", name)) }
        add(found)
        let able = addons.filter { $0.manifest.supports("subtitles", type: target.meta.type, id: target.videoId) }
        await withTaskGroup(of: [SubtitleTrack].self) { [extra] group in
            for addon in able {
                group.addTask {
                    (try? await AddonClient.subtitles(addon, type: target.meta.type, id: target.videoId, extra: extra)) ?? []
                }
            }
            for await more in group { found += more }
        }
        guard !Task.isCancelled else { return }
        add(found)
    }

    private func add(_ found: [SubtitleTrack]) {
        tracks = found.unique(by: \.url).enumerated()
            .sorted { (-Spanish.rank($0.element.lang), $0.offset) < (-Spanish.rank($1.element.lang), $1.offset) }
            .map(\.element)
        selectAutomatically()
    }

    private func selectAutomatically() {
        guard wantsSpanish, !chosenByHand, selected == nil,
              let best = tracks.first, Spanish.rank(best.lang) > 0 else { return }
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

    func update(time: Double) {
        guard !cues.isEmpty else { return }
        let now = cues.filter { $0.start <= time && time < $0.end }.map(\.text)
        view.text = now.isEmpty ? nil : now.joined(separator: "\n")
    }
}

final class SubtitleView: UIView {
    private let label = UILabel()

    var text: String? {
        didSet {
            guard text != oldValue else { return }
            label.attributedText = text.map {
                NSAttributedString(string: $0, attributes: [
                    .font: UIFont.systemFont(ofSize: 52, weight: .semibold),
                    .foregroundColor: UIColor.white, .strokeColor: UIColor.black, .strokeWidth: -3
                ])
            }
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
