import CryptoKit
import Foundation

/// Lo que se sabe de una fuente por haberla mirado o reproducido, no por su nombre.
struct SourceNote: Codable, Equatable {
    enum Audio: String, Codable { case castilian, latin, english, other, unlabelled }

    /// Nil si no se ha comprobado.
    var audio: Audio?
    var spanishSubtitles = false
    var isAV1 = false
    var range: SourceInfo.Range?
    /// Última vez que se cortó sin remedio o que no se vio la imagen.
    var failed: Date?
    var updated = Date()
}

/// Guarda las comprobaciones en el Apple TV. No incluye la dirección de la fuente, que puede llevar claves.
@MainActor
final class SourceNotes: ObservableObject {
    static let shared = SourceNotes()

    @Published private(set) var notes: [String: SourceNote] = [:]
    /// Se han intentado comprobar y no se ha podido. No se guarda.
    @Published private(set) var unreachable: Set<String> = []
    @Published private(set) var checking: Set<String> = []
    private let defaults: UserDefaults
    private let key = "source-notes"
    private let limit = 300

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        notes = defaults.data(forKey: key).flatMap { try? JSONDecoder().decode([String: SourceNote].self, from: $0) } ?? [:]
    }

    subscript(_ source: MediaSource) -> SourceNote? { notes[Self.id(source)] }

    func isChecking(_ source: MediaSource) -> Bool { checking.contains(Self.id(source)) }
    func isUnreachable(_ source: MediaSource) -> Bool { unreachable.contains(Self.id(source)) }

    /// El nombre del archivo identifica mejor que la dirección, que en muchos addons cambia cada vez.
    static func id(_ source: MediaSource) -> String {
        let hints = source.behaviorHints
        let text = hints?.filename.map { "\($0)|\(hints?.videoSize ?? 0)" } ?? source.url ?? ""
        return SHA256.hash(data: Data(text.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    /// Mira las pistas del vídeo, si no se han mirado ya.
    func check(_ source: MediaSource) async {
        let id = Self.id(source)
        guard notes[id]?.audio == nil, !checking.contains(id), source.unsupportedReason == nil else { return }
        checking.insert(id)
        let report = await TrackProbe.report(source)
        checking.remove(id)
        guard let report else {
            if !Task.isCancelled { unreachable.insert(id) }
            return
        }
        unreachable.remove(id)
        change(id) { note in
            note.audio = report.spokenLanguage
            note.spanishSubtitles = report.subtitles.contains { Spanish.rank($0.text) > 0 }
            note.isAV1 = report.videoCodec == "V_AV1"
            note.range = report.range
        }
    }

    /// De tres en tres, para no saturar al servidor.
    func check(_ sources: [MediaSource]) async {
        await withTaskGroup(of: Void.self) { group in
            var waiting = sources[...]
            for _ in 0..<3 {
                guard let source = waiting.popFirst() else { break }
                group.addTask { await self.check(source) }
            }
            while await group.next() != nil {
                guard !Task.isCancelled, let source = waiting.popFirst() else { continue }
                group.addTask { await self.check(source) }
            }
        }
    }

    func markFailed(_ source: MediaSource, date: Date = Date()) { change(Self.id(source)) { $0.failed = date } }

    /// Se ha visto hasta el final: el fallo anterior fue pasajero.
    func markWorking(_ source: MediaSource) {
        guard self[source]?.failed != nil else { return }
        change(Self.id(source)) { $0.failed = nil }
    }

    private func change(_ id: String, _ edit: (inout SourceNote) -> Void) {
        var note = notes[id] ?? SourceNote()
        edit(&note)
        note.updated = Date()
        notes[id] = note
        if notes.count > limit, let oldest = notes.min(by: { $0.value.updated < $1.value.updated }) { notes[oldest.key] = nil }
        if let data = try? JSONEncoder().encode(notes) { defaults.set(data, forKey: key) }
    }
}

/// Motivo por el que una fuente puede verse mal.
struct SourceWarning: Equatable {
    var text: String
    /// Se nota casi seguro, así que la fuente va detrás de las demás de su idioma.
    var isSerious = true
}

extension MediaSource {
    /// Lo que el reproductor de Apple no abre, o abriría sin sonido o sin imagen.
    func usesVLC(_ info: SourceInfo) -> Bool {
        needsVLC || (unsupportedReason == nil && (info.needsOtherAudio || info.isAV1))
    }

    /// `info` ya debe tener en cuenta lo comprobado.
    func warnings(_ info: SourceInfo, _ note: SourceNote?) -> [SourceWarning] {
        var found: [SourceWarning] = []
        if let failed = note?.failed {
            let day = failed.formatted(.dateTime.day().month().locale(Locale(identifier: "es")))
            found.append(SourceWarning(text: "Dio problemas la última vez (\(day))"))
        }
        if usesVLC(info) {
            switch info.range {
            case .dolbyVision: found.append(SourceWarning(text: "Dolby Vision con VLC: colores mal y puede pixelarse"))
            case .hdr: found.append(SourceWarning(text: "HDR con VLC: los colores pueden verse mal"))
            case .standard: break
            }
            // VLC solo sabe enviar estas dos cabeceras.
            let sent = ["user-agent", "referer", "referrer"]
            if behaviorHints?.proxyHeaders?.request?.keys.contains(where: { !sent.contains($0.lowercased()) }) == true {
                found.append(SourceWarning(text: "Pide datos de acceso que VLC no puede enviar: quizá no se abra"))
            }
        }
        if info.isAV1 || note?.isAV1 == true {
            // El Apple TV no tiene un chip para AV1: lo hace el procesador, y con 4K le cuesta.
            found.append(SourceWarning(text: "Vídeo AV1: puede ir a tirones", isSerious: info.quality >= 2160))
        }
        if info.gigabytes >= 25 {
            found.append(SourceWarning(text: "Pesa mucho: necesita una conexión muy rápida", isSerious: false))
        }
        return found
    }
}

extension SourceInfo {
    /// Lo comprobado en el vídeo manda sobre lo que dice el nombre.
    func checked(_ note: SourceNote?) -> SourceInfo {
        var info = self
        // El nombre puede indicar Dolby Vision aunque el archivo solo declare HDR.
        if let range = note?.range, !(range == .hdr && info.range == .dolbyVision) { info.range = range }
        switch note?.audio {
        // `spa` no distingue: si el nombre dice que es latino, se queda en latino.
        case .castilian: if info.language != .latin { info.language = .castilian }
        case .latin: info.language = .latin
        case .english: info.language = .english
        case .other: info.language = .unknown
        case .unlabelled, nil: break
        }
        return info
    }

    /// Qué se sabe del idioma y cómo de seguro es. `self` es lo que dice el nombre.
    func languageStatus(_ note: SourceNote?) -> (text: String, symbol: String)? {
        switch note?.audio {
        case .castilian:
            return (language == .latin ? "Comprobado: tiene audio en español (latino, según el nombre)" : "Comprobado: tiene audio en español", "checkmark.seal.fill")
        case .latin: return ("Comprobado: tiene audio en español latino", "checkmark.seal.fill")
        case .english, .other:
            return ("Comprobado: sin audio en español" + (note?.spanishSubtitles == true ? ", pero con subtítulos en español" : ""), "xmark.seal")
        case .unlabelled:
            return (isSpanish ? "Dice español, pero el vídeo no indica su idioma" : "El vídeo no indica su idioma", "questionmark.circle")
        case nil:
            return isSpanish ? ("Dice español, sin comprobar", "questionmark.circle") : nil
        }
    }
}
