import AVFoundation
import Foundation

/// Lo que dice el propio vídeo de sus pistas, sin reproducirlo.
struct TrackReport: Equatable {
    struct Track: Equatable {
        /// Código de idioma, o nil si el vídeo no lo indica.
        var language: String?
        var name: String?
        var text: String { [language, name].compactMap { $0 }.joined(separator: " ") }
    }

    var audio: [Track] = []
    var subtitles: [Track] = []
    var videoCodec: String?
    /// Nil si el vídeo no lo indica.
    var range: SourceInfo.Range?

    var spokenLanguage: SourceNote.Audio {
        switch audio.map({ Spanish.rank($0.text) }).max() ?? 0 {
        case 2: return .castilian
        case 1: return .latin
        default: break
        }
        // Si una sola pista no dice su idioma, podría ser la española.
        if audio.isEmpty || audio.contains(where: { $0.language == nil }) { return .unlabelled }
        return audio.contains { Language.isEnglish($0.text) } ? .english : .other
    }
}

/// Lee las pistas de un vídeo de Internet descargando solo el principio.
enum TrackProbe {
    /// Las pistas de un MKV van casi siempre en los primeros kilobytes.
    private static let limit = 4 << 20

    /// Nil si no responde o no se puede saber.
    static func report(_ source: MediaSource) async -> TrackReport? {
        guard let url = source.url.flatMap({ URL(string: $0) }) else { return nil }
        let headers = source.behaviorHints?.proxyHeaders?.request ?? [:]
        switch await matroska(url, headers) {
        case .tracks(let report): return report
        case .failed: return nil
        case .otherFormat: return source.needsVLC ? nil : await apple(url, headers)
        }
    }

    // MARK: MKV y WebM

    private enum Answer { case tracks(TrackReport), otherFormat, failed }

    private static func matroska(_ url: URL, _ headers: [String: String]) async -> Answer {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        request.setValue("bytes=0-\(limit - 1)", forHTTPHeaderField: "Range")
        guard let (bytes, response) = try? await URLSession.shared.bytes(for: request) else { return .failed }
        // Aunque el servidor quiera mandar el vídeo entero, se corta al salir.
        defer { bytes.task.cancel() }
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) { return .failed }
        var data: [UInt8] = []
        var next = 4
        do {
            for try await byte in bytes {
                data.append(byte)
                guard data.count == next else { continue }
                if next == 4 {
                    guard Matroska.isMatroska(data) else { return .otherFormat }
                    next = 16384
                    continue
                }
                switch Matroska.parse(data) {
                case .complete(let report): return .tracks(report)
                case .invalid: return .failed
                case .incomplete: next *= 2
                }
                if data.count >= limit { return .failed }
            }
        } catch {
            return .failed
        }
        guard Matroska.isMatroska(data) else { return data.isEmpty ? .failed : .otherFormat }
        if case .complete(let report) = Matroska.parse(data) { return .tracks(report) }
        return .failed
    }

    // MARK: MP4 y HLS

    private static func apple(_ url: URL, _ headers: [String: String]) async -> TrackReport? {
        let asset = AVURLAsset(url: url, options: headers.isEmpty ? nil : ["AVURLAssetHTTPHeaderFieldsKey": headers])
        let clock = Task {
            try? await Task.sleep(for: .seconds(15))
            if !Task.isCancelled { asset.cancelLoading() }
        }
        defer { clock.cancel() }
        return await withTaskCancellationHandler {
            guard (try? await asset.load(.isPlayable)) == true else { return nil }
            var report = TrackReport()
            report.audio = await tracks(asset, .audible, .audio)
            report.subtitles = await tracks(asset, .legible, .subtitle)
            return report
        } onCancel: {
            asset.cancelLoading()
        }
    }

    private static func tracks(_ asset: AVURLAsset, _ kind: AVMediaCharacteristic, _ type: AVMediaType) async -> [TrackReport.Track] {
        if let group = try? await asset.loadMediaSelectionGroup(for: kind), !group.options.isEmpty {
            return group.options.map { .init(language: known($0.extendedLanguageTag), name: $0.displayName) }
        }
        var found: [TrackReport.Track] = []
        for track in (try? await asset.loadTracks(withMediaType: type)) ?? [] {
            let tag = (try? await track.load(.extendedLanguageTag)) ?? nil
            let code = (try? await track.load(.languageCode)) ?? nil
            found.append(.init(language: known(tag ?? code), name: nil))
        }
        return found
    }

    static func known(_ language: String?) -> String? {
        guard let language, !language.isEmpty, !["und", "mis", "mul", "zxx"].contains(language.lowercased()) else { return nil }
        return language
    }
}

/// Lo justo del formato Matroska para llegar a la lista de pistas, que va antes que el vídeo.
enum Matroska {
    enum Result: Equatable { case complete(TrackReport), incomplete, invalid }

    private struct Element {
        var id: Int
        var content: Range<Int>
        /// El contenido sigue más allá de lo que se ha descargado.
        var isCut: Bool
    }

    static func isMatroska(_ data: [UInt8]) -> Bool { data.starts(with: [0x1A, 0x45, 0xDF, 0xA3]) }

    static func parse(_ data: [UInt8]) -> Result {
        guard isMatroska(data) else { return .invalid }
        guard let head = element(data, 0, data.count), !head.isCut else { return .incomplete }
        guard let segment = element(data, head.content.upperBound, data.count) else { return .incomplete }
        guard segment.id == 0x18538067 else { return .invalid }
        var place = segment.content.lowerBound
        while let item = element(data, place, data.count) {
            if item.id == 0x1F43B675 { return .invalid } // Empieza el vídeo y no han salido las pistas.
            if item.isCut { return .incomplete }
            if item.id == 0x1654AE6B { return .complete(report(data, item.content)) }
            place = item.content.upperBound
        }
        return .incomplete
    }

    private static func report(_ data: [UInt8], _ range: Range<Int>) -> TrackReport {
        var report = TrackReport()
        for entry in children(data, range) where entry.id == 0xAE {
            var type = 0, codec: String?, language: String?, modern: String?, name: String?
            var color: SourceInfo.Range?, isDolbyVision = false
            for field in children(data, entry.content) {
                switch field.id {
                case 0x83: type = integer(data, field.content)
                case 0x86: codec = text(data, field.content)
                case 0x22B59C: language = text(data, field.content)
                case 0x22B59D: modern = text(data, field.content)
                case 0x536E: name = text(data, field.content)
                case 0xE0:
                    for colour in children(data, field.content) where colour.id == 0x55B0 {
                        for item in children(data, colour.content) where item.id == 0x55BA {
                            switch integer(data, item.content) {
                            case 16, 18: color = .hdr // PQ y HLG.
                            case 1, 6, 14, 15: color = .standard
                            default: break
                            }
                        }
                    }
                case 0x41E4:
                    for item in children(data, field.content) where item.id == 0x41E7 {
                        // `dvcC` y `dvvC`: la configuración de Dolby Vision.
                        if [0x64766343, 0x64767643].contains(integer(data, item.content)) { isDolbyVision = true }
                    }
                default: break
                }
            }
            let track = TrackReport.Track(language: TrackProbe.known(modern) ?? TrackProbe.known(language), name: name)
            switch type {
            case 1 where report.videoCodec == nil:
                report.videoCodec = codec
                report.range = isDolbyVision ? .dolbyVision : color
            case 2: report.audio.append(track)
            case 17: report.subtitles.append(track)
            default: break
            }
        }
        return report
    }

    private static func children(_ data: [UInt8], _ range: Range<Int>) -> [Element] {
        var found: [Element] = []
        var place = range.lowerBound
        while let item = element(data, place, range.upperBound), !item.isCut {
            found.append(item)
            place = item.content.upperBound
        }
        return found
    }

    /// Cada elemento lleva su identificador, su tamaño y su contenido.
    private static func element(_ data: [UInt8], _ start: Int, _ end: Int) -> Element? {
        guard start < end else { return nil }
        let idLength = data[start].leadingZeroBitCount + 1
        guard idLength <= 4, start + idLength < end else { return nil }
        let id = integer(data, start..<(start + idLength))
        let sizeStart = start + idLength
        let sizeLength = data[sizeStart].leadingZeroBitCount + 1
        guard sizeLength <= 8, sizeStart + sizeLength <= end else { return nil }
        let mask = (1 << (7 * sizeLength)) - 1
        let size = integer(data, sizeStart..<(sizeStart + sizeLength)) & mask
        let content = sizeStart + sizeLength
        // Con todos los bits a uno, el tamaño no se conoce.
        guard size != mask, size <= end - content else { return Element(id: id, content: content..<end, isCut: true) }
        return Element(id: id, content: content..<(content + size), isCut: false)
    }

    private static func integer(_ data: [UInt8], _ range: Range<Int>) -> Int {
        data[range].suffix(8).reduce(0) { ($0 << 8) | Int($1) }
    }

    private static func text(_ data: [UInt8], _ range: Range<Int>) -> String {
        String(decoding: data[range].prefix { $0 != 0 }, as: UTF8.self)
    }
}
