import Foundation

/// Lo que se deduce del texto de una fuente. Los addons no tienen un campo para el idioma ni la calidad.
struct SourceInfo {
    enum Language: Int { case castilian, latin, english, unknown, other }

    /// Color del vídeo. Dolby Vision puede verse mal donde no se admite.
    enum Range: String, Codable { case standard, hdr, dolbyVision }

    var language = Language.unknown
    var range = Range.standard
    /// Líneas verticales; 0 si no se sabe y -1 si está grabada en un cine.
    var quality = 0
    var gigabytes = 0.0
    var isAV1 = false
    /// Solo anuncia DTS o TrueHD, que el reproductor de Apple no admite.
    var needsOtherAudio = false

    /// `title` es el de la película: «The Italian Job» no está en italiano.
    init(_ source: MediaSource, title: String = "") {
        var text = [source.name, source.title, source.description, source.behaviorHints?.filename]
            .compactMap { $0 }.joined(separator: "\n").lowercased()
        gigabytes = Self.size(source.behaviorHints?.videoSize, text)

        // «Subs español» habla de los subtítulos, no del audio.
        for pattern in [#"\bsub(s|t[ií]tulos)?[\s.:_-]*(en\s+)?(esp(añol|anol)?|castellano|spa(nish)?|latino|ingl[eé]s|eng(lish)?)\b"#,
                        #"\b(spanish|esp|spa|english|eng)[\s._-]+subs?\b"#] {
            text = text.replacingOccurrences(of: pattern, with: " ", options: .regularExpression)
        }
        let words = Self.words(text)
        quality = Self.quality(words)
        isAV1 = words.contains("av1")
        needsOtherAudio = !words.isDisjoint(with: ["dts", "dtshd", "dtsx", "truehd"])
            && !words.contains { word in word == "dd" || ["ddp", "dd2", "dd5", "dd7", "eac3", "ac3", "aac"].contains { word.hasPrefix($0) } }
        if !words.isDisjoint(with: ["dv", "dovi"]) || words.isSuperset(of: ["dolby", "vision"]) {
            range = .dolbyVision
        } else if !words.isDisjoint(with: ["hdr", "hdr10", "hdr10plus"]) {
            range = .hdr
        }
        language = Self.language(words.subtracting(Self.words(title.lowercased())), flags: Self.flags(text))
    }

    var isSpanish: Bool { language == .castilian || language == .latin }

    var summary: String {
        var parts: [String] = []
        switch language {
        case .castilian: parts.append("Español")
        case .latin: parts.append("Español latino")
        case .english: parts.append("Inglés")
        case .unknown, .other: break
        }
        switch quality {
        case 2160...: parts.append("4K")
        case 1...: parts.append("\(quality)p")
        case ..<0: parts.append("Grabada en cine")
        default: break
        }
        switch range {
        case .standard: break
        case .hdr: parts.append("HDR")
        case .dolbyVision: parts.append("Dolby Vision")
        }
        if gigabytes > 0 { parts.append("\(gigabytes.formatted(.number.precision(.fractionLength(1)).locale(Locale(identifier: "es")))) GB") }
        return parts.joined(separator: " · ")
    }

    private static func words(_ text: String) -> Set<String> {
        Set(text.components(separatedBy: CharacterSet.alphanumerics.inverted))
    }

    private static func quality(_ words: Set<String>) -> Int {
        if !words.isDisjoint(with: ["cam", "camrip", "hdcam", "telesync", "hdts", "telecine", "screener", "scr"]) { return -1 }
        if !words.isDisjoint(with: ["2160p", "4k", "uhd"]) { return 2160 }
        return [1440, 1080, 720, 576, 480, 360].first { words.contains("\($0)p") || words.contains("\($0)i") } ?? 0
    }

    private static func size(_ bytes: Int?, _ text: String) -> Double {
        if let bytes, bytes > 0 { return Double(bytes) / 1_073_741_824 }
        guard let range = text.range(of: #"\d+([.,]\d+)?\s*[gm]i?b\b"#, options: .regularExpression) else { return 0 }
        let found = text[range]
        let number = Double(found.prefix { $0.isNumber || $0 == "." || $0 == "," }.replacingOccurrences(of: ",", with: ".")) ?? 0
        return found.contains("g") ? number : number / 1024
    }

    private static func flags(_ text: String) -> Set<String> {
        Set(text.filter { character in
            character.unicodeScalars.count == 2 && character.unicodeScalars.allSatisfy { (0x1F1E6...0x1F1FF).contains($0.value) }
        }.map { String($0) })
    }

    private static func language(_ words: Set<String>, flags: Set<String>) -> Language {
        // VOSE: versión original con subtítulos en español.
        let original = !words.isDisjoint(with: ["vose", "vos", "vosi", "subtitulado", "subtitulada"])
        if !original {
            if flags.contains("🇪🇸") || !words.isDisjoint(with: ["castellano", "castilian"]) { return .castilian }
            if flags.contains("🇲🇽") || !words.isDisjoint(with: ["latino", "latam"]) { return .latin }
            if !words.isDisjoint(with: ["español", "espanol", "spanish", "esp", "spa"]) { return .castilian }
        }
        if !flags.isDisjoint(with: ["🇬🇧", "🇺🇸"]) || !words.isDisjoint(with: ["english", "inglés", "ingles", "eng"]) { return .english }
        // Con varios idiomas puede estar el español o el inglés.
        if original || !words.isDisjoint(with: ["multi", "dual"]) { return .unknown }
        let others: Set = ["italian", "italiano", "ita", "french", "truefrench", "vff", "vostfr", "german", "deutsch", "hindi", "tamil",
                           "telugu", "malayalam", "russian", "rus", "ukrainian", "ukr", "portuguese", "dublado", "polish", "turkish",
                           "korean", "japanese", "chinese", "arabic", "dutch", "czech", "hungarian", "greek"]
        return flags.isEmpty && words.isDisjoint(with: others) ? .unknown : .other
    }
}

struct RankedSource {
    var source: MediaSource
    /// Lo que dice el nombre.
    var info: SourceInfo
    /// Lo que se sabía de ella al ordenar.
    var note: SourceNote?

    /// Castellano, latino, inglés y sin idioma indicado; en cada grupo, de más a menos calidad.
    /// Lo que no se puede reproducir va al final. En cada idioma, lo que puede dar problemas va detrás, como
    /// el HDR que abre VLC: sale con el rojo en rosa, porque VLC 3 para tvOS no lo convierte al color normal.
    static func sort(_ sources: [MediaSource], title: String, note: (MediaSource) -> SourceNote? = { _ in nil }) -> [RankedSource] {
        sources.map { RankedSource(source: $0, info: SourceInfo($0, title: title), note: note($0)) }.enumerated()
            .sorted { a, b in
                let first = a.element.key + [Double(a.offset)], second = b.element.key + [Double(b.offset)]
                return first.lexicographicallyPrecedes(second)
            }
            .map(\.element)
    }

    /// La primera fuente que se puede ver entre todos los addons, con el mismo orden que la lista.
    static func best(in lists: [(addon: Addon, sources: [RankedSource])]) -> (addon: Addon, source: MediaSource)? {
        lists.compactMap { list in
            list.sources.first { $0.source.unsupportedReason == nil && $0.info.checked($0.note).language != .other }.map { (list.addon, $0) }
        }
        .min { $0.1.key.lexicographicallyPrecedes($1.1.key) }
        .map { ($0.0, $0.1.source) }
    }

    private var key: [Double] {
        let info = info.checked(note)
        return [source.unsupportedReason == nil ? 0 : 1, Double(info.language.rawValue),
                source.warnings(info, note).contains(where: \.isSerious) ? 1 : 0, -Double(info.quality), -info.gigabytes]
    }
}
