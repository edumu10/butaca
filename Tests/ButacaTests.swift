import Network
import XCTest
@testable import Butaca

final class ProtocolTests: XCTestCase {
    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try JSONDecoder().decode(type, from: Data(json.utf8))
    }

    func testNormalizeAddress() throws {
        XCTAssertEqual(try AddonClient.normalize(" stremio://a.com/x/manifest.json "), "https://a.com/x")
        XCTAssertEqual(try AddonClient.normalize("a.com/"), "https://a.com")
        XCTAssertEqual(try AddonClient.normalize("http://192.168.1.5:7000/manifest.json"), "http://192.168.1.5:7000")
        XCTAssertEqual(try AddonClient.normalize("https://a.com/x/manifest.json/"), "https://a.com/x")
        let configured = try AddonClient.normalize("https://a.com/x/manifest.json?lang=es")
        XCTAssertEqual(configured, "https://a.com/x?lang=es")
        XCTAssertEqual(try AddonClient.normalize(configured), configured)
        XCTAssertEqual(try AddonClient.url(base: configured, resource: "meta", type: "movie", id: "tt1").absoluteString,
                       "https://a.com/x/meta/movie/tt1.json?lang=es")
        XCTAssertThrowsError(try AddonClient.normalize("ftp://a.com"))
        XCTAssertThrowsError(try AddonClient.normalize(""))
    }

    func testURLEncoding() throws {
        let url = try AddonClient.url(base: "https://a.com", resource: "catalog", type: "movie", id: "top",
                                      extra: [("search", "ñ & b/c"), ("skip", "100")])
        XCTAssertEqual(url.absoluteString, "https://a.com/catalog/movie/top/search=%C3%B1%20%26%20b%2Fc&skip=100.json")
        let stream = try AddonClient.url(base: "https://a.com", resource: "stream", type: "series", id: "tt1:1:2")
        XCTAssertEqual(stream.absoluteString, "https://a.com/stream/series/tt1%3A1%3A2.json")
    }

    func testManifestSurvivesRoundTrip() throws {
        let m = try decode(Manifest.self, """
        {"id":"x","name":"X","version":"1.0.0","types":["movie"],"idPrefixes":["tt"],
         "resources":["catalog",{"name":"stream","types":["series"],"idPrefixes":["kitsu:"]}],
         "catalogs":[{"type":"movie","id":"top","extra":[{"name":"genre","options":["Drama"]},{"name":"skip"}]},
                     {"type":"movie","id":"find","extraRequired":["search"],"extraSupported":["search"]},
                     {"roto":true}]}
        """)
        XCTAssertEqual(m.catalogs.count, 2)
        XCTAssertTrue(m.catalogs[0].isBrowsable)
        XCTAssertEqual(m.catalogs[0].genres, ["Drama"])
        XCTAssertFalse(m.catalogs[1].isBrowsable)
        XCTAssertTrue(m.catalogs[1].isSearchable)
        XCTAssertTrue(m.supports("catalog", type: "movie", id: "tt1"))
        XCTAssertFalse(m.supports("stream", type: "movie", id: "tt1"))
        XCTAssertTrue(m.supports("stream", type: "series", id: "kitsu:1"))
        XCTAssertEqual(try JSONDecoder().decode(Manifest.self, from: JSONEncoder().encode(m)), m)
    }

    func testMetaToleratesOddFields() throws {
        let m = try decode(Meta.self, """
        {"id":"tt1","type":"series","name":"S","releaseInfo":2020,"imdbRating":8.5,
         "videos":[{"id":"b","name":"B","season":1,"number":2},{"id":"a","title":"A","season":"1","episode":1},
                   {"id":"s","title":"Extra","season":0,"episode":1},{"sin":"id"}]}
        """)
        XCTAssertEqual(m.releaseInfo, "2020")
        XCTAssertEqual(m.imdbRating, "8.5")
        XCTAssertEqual(m.seasons, [1, 0])
        XCTAssertEqual(m.episodes(season: 1).map(\.id), ["a", "b"])
        XCTAssertEqual(m.episodes(season: 1)[1].label, "1x02 · B")
    }

    func testSourceSupport() throws {
        func source(_ json: String) throws -> MediaSource { try decode(MediaSource.self, json) }
        for url in ["https://a.com/v.m3u8", "https://a.com/mi vídeo.mp4", "https://a.com/1"] {
            let s = try source(#"{"url":"\#(url)"}"#)
            XCTAssertNil(s.unsupportedReason)
            XCTAssertFalse(s.needsVLC)
        }
        for json in [#"{"url":"https://a.com/v.mkv"}"#, #"{"url":"https://a.com/v.mpd?x=1"}"#,
                     #"{"url":"https://a.com/1","behaviorHints":{"filename":"p.MKV"}}"#] {
            let s = try source(json)
            XCTAssertNil(s.unsupportedReason)
            XCTAssertTrue(s.needsVLC)
        }
        let torrent = try source(#"{"infoHash":"abc","behaviorHints":{"filename":"p.mkv"}}"#)
        XCTAssertNotNil(torrent.unsupportedReason)
        XCTAssertFalse(torrent.needsVLC)
    }
}

/// Reproduce de verdad vídeos cortos con audio en inglés (primero) y en español, y subtítulos en español.
@MainActor
final class PlaybackTests: XCTestCase {
    private let target = PlayTarget(meta: Meta(id: "tt1", type: "movie", name: "Prueba"), videoId: "tt1", title: "Prueba")

    private func fixture(_ name: String, _ ext: String) throws -> (URL, MediaSource) {
        let url = try XCTUnwrap(Bundle(for: PlaybackTests.self).url(forResource: name, withExtension: ext))
        let json = try JSONSerialization.data(withJSONObject: ["url": url.absoluteString])
        return (url, try JSONDecoder().decode(MediaSource.self, from: json))
    }

    private struct Played {
        var controller: VLCController
        var subtitles: ExternalSubtitles
        var saved: [Double]
        var result: VLCController.Result?
        var audio: String?
        var subtitle: Int32?
        var hadImage = false
    }

    private func play(_ name: String, start: Double? = nil) async throws -> Played {
        let (url, source) = try fixture(name, "mkv")
        let subtitles = ExternalSubtitles()
        let controller = VLCController(subtitles: subtitles)
        var played = Played(controller: controller, subtitles: subtitles, saved: [])
        let done = expectation(description: "termina")
        controller.save = { position, _ in played.saved.append(position) }
        controller.finish = { played.result = $0; done.fulfill() }
        controller.open(url, source: source, target: target, start: start)

        let window = UIWindow(frame: UIScreen.main.bounds)
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer { window.isHidden = true }

        let watch = Task { @MainActor in
            while !Task.isCancelled {
                if controller.position > 1 {
                    let index = controller.player.currentAudioTrackIndex
                    if let track = controller.audioTracks.first(where: { $0.index == index }) { played.audio = track.name }
                    played.subtitle = controller.player.currentVideoSubTitleIndex
                    if controller.player.hasVideoOut { played.hadImage = true }
                }
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
        await fulfillment(of: [done], timeout: 60)
        watch.cancel()
        controller.close()
        return played
    }

    func testVLCPicksSpanishAudio() async throws {
        let played = try await play("prueba")
        XCTAssertEqual(played.result, .ended)
        XCTAssertEqual(played.controller.duration, 4, accuracy: 0.5)
        XCTAssertGreaterThan(try XCTUnwrap(played.saved.last), 2)
        XCTAssertGreaterThan(Spanish.rank(played.audio), 0, "Pista elegida: \(played.audio ?? "ninguna")")
        XCTAssertEqual(played.subtitle, -1)
        XCTAssertTrue(played.hadImage, "Con imagen, VLC debe decir que la hay")
        XCTAssertFalse(played.subtitles.wantsSpanish)
    }

    func testVLCAsksForSubtitlesWhenNothingIsInSpanish() async throws {
        let played = try await play("ingles")
        XCTAssertEqual(played.result, .ended)
        XCTAssertTrue(played.subtitles.wantsSpanish)
    }

    func testVLCScrubsOnlyWhenConfirmed() async throws {
        let (url, source) = try fixture("prueba", "mkv")
        let controller = VLCController(subtitles: ExternalSubtitles())
        controller.open(url, source: source, target: target, start: nil)
        let window = UIWindow(frame: UIScreen.main.bounds)
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer {
            controller.close()
            window.isHidden = true
        }
        for _ in 0..<200 where controller.position < 0.3 { try await Task.sleep(for: .milliseconds(50)) }
        controller.scrub(by: 100)
        XCTAssertEqual(try XCTUnwrap(controller.preview), controller.duration * 0.9, accuracy: 0.1)
        XCTAssertLessThan(controller.position, 2.5)
        controller.cancelScrub()
        XCTAssertNil(controller.preview)
        XCTAssertLessThan(controller.position, 2.5)
        controller.scrub(by: 100)
        controller.confirmScrub()
        XCTAssertNil(controller.preview)
        XCTAssertGreaterThan(controller.position, 3)
    }

    func testVLCHidesOtherSubtitleLanguages() {
        let names = ["Desactivado", "Track 1 - [English]", "FORCED - [Italian]", "Track 3 - [Italian]", "Track 4"]
        let tracks = names.enumerated().map { VLCController.Track(index: Int32($0.offset) - 1, name: $0.element) }
        XCTAssertEqual(VLCController.wanted(tracks, current: -1).map(\.name), ["Desactivado", "Track 1 - [English]", "Track 4"])
        XCTAssertEqual(VLCController.wanted(tracks, current: 1).count, 4)
    }

    /// El vídeo se congela dos veces sin que nadie lo pause: la primera se reabre solo y la segunda pregunta.
    func testVLCRetriesOnceAndThenAsks() async throws {
        let (url, source) = try fixture("prueba", "mkv")
        let controller = VLCController(subtitles: ExternalSubtitles())
        controller.watch.limit = 3
        controller.open(url, source: source, target: target, start: nil)
        let window = UIWindow(frame: UIScreen.main.bounds)
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer {
            controller.close()
            window.isHidden = true
        }
        for _ in 0..<400 where controller.position < 1.2 { try await Task.sleep(for: .milliseconds(50)) }
        // Se para el reproductor por debajo, sin pasar por el mando.
        let first = controller.player
        first.pause()
        for _ in 0..<300 where controller.player === first { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertFalse(controller.player === first, "No se ha reintentado")
        XCTAssertNil(controller.presentedViewController, "La primera vez no se pregunta")

        for _ in 0..<200 where controller.watch.position == nil { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertGreaterThan(controller.position, 0.8, "Debe seguir donde estaba")
        controller.player.pause()
        for _ in 0..<300 where controller.presentedViewController == nil { try await Task.sleep(for: .milliseconds(50)) }
        let alert = try XCTUnwrap(controller.presentedViewController as? UIAlertController)
        XCTAssertEqual(alert.title, "La fuente ha dejado de responder")
        XCTAssertEqual(alert.actions.map(\.title), ["Reintentar", "Salir"])
    }

    /// La fuente deja de enviar datos antes de que VLC pueda empezar.
    func testVLCAsksWhenTheSourceNeverStarts() async throws {
        let (file, _) = try fixture("prueba", "mkv")
        let server = try StallingServer(data: try Data(contentsOf: file))
        let port = try await server.start()
        defer { server.stop() }
        let url = try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/prueba.mkv"))
        let source = try JSONDecoder().decode(MediaSource.self, from: Data(#"{"url":"\#(url.absoluteString)"}"#.utf8))
        let controller = VLCController(subtitles: ExternalSubtitles())
        controller.hasNext = true
        controller.watch.openingLimit = 6
        controller.open(url, source: source, target: target, start: nil)
        let window = UIWindow(frame: UIScreen.main.bounds)
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer {
            controller.close()
            window.isHidden = true
        }
        for _ in 0..<300 where controller.presentedViewController == nil { try await Task.sleep(for: .milliseconds(100)) }
        let alert = try XCTUnwrap(controller.presentedViewController as? UIAlertController)
        XCTAssertEqual(alert.title, "VLC no puede abrir esta fuente")
        XCTAssertEqual(alert.actions.map(\.title), ["Reintentar", "Siguiente fuente", "Salir"])
    }

    func testStallWatch() {
        let t = Date()
        var watch = StallWatch()
        watch.opened(now: t)
        XCTAssertFalse(watch.isStalled(now: t + 50))
        XCTAssertTrue(watch.isStalled(now: t + 61))
        watch.moved(to: 1, now: t + 10)
        watch.moved(to: 1.01, now: t + 30)
        XCTAssertTrue(watch.isStalled(now: t + 36), "Repetir la misma posición no es avanzar")
        watch.rest(now: t + 600)
        XCTAssertFalse(watch.isStalled(now: t + 610), "En pausa no cuenta")

        XCTAssertTrue(watch.useRetry())
        XCTAssertFalse(watch.useRetry())
        watch.opened(again: true, now: t + 1000)
        XCTAssertTrue(watch.isStalled(now: t + 1026))
        for i in 0..<130 { watch.moved(to: Double(i), now: t + 1000 + Double(i)) }
        XCTAssertTrue(watch.useRetry(), "Tras dos minutos bien, otro corte se reintenta")
    }

    func testCutNearTheEnd() {
        XCTAssertTrue(VLCController.isCut(position: 6700, duration: 7200), "Faltan más de 8 minutos")
        XCTAssertFalse(VLCController.isCut(position: 7090, duration: 7200), "Ya son los créditos")
        XCTAssertTrue(VLCController.isCut(position: 1000, duration: 1200))
        XCTAssertFalse(VLCController.isCut(position: 3.9, duration: 4))
        XCTAssertFalse(VLCController.isCut(position: 50, duration: 0))
    }

    func testAsksOnceWhenThereIsNoImage() {
        var image = ImageWatch()
        for _ in 0..<9 { XCTAssertFalse(image.isMissing(hasImage: false, advancing: true)) }
        XCTAssertFalse(image.isMissing(hasImage: false, advancing: false), "Parado no cuenta")
        XCTAssertTrue(image.isMissing(hasImage: false, advancing: true))
        image.asked = true
        XCTAssertFalse(image.isMissing(hasImage: false, advancing: true))
        var good = ImageWatch()
        for i in 0..<60 { XCTAssertFalse(good.isMissing(hasImage: i % 8 == 0, advancing: true)) }
    }

    func testCutLogKeepsTheLatest() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "test-cuts"))
        defaults.removePersistentDomain(forName: "test-cuts")
        let log = CutLog(defaults: defaults)
        let cut = PlaybackCut(player: "VLC", state: "x", position: 754, duration: 6600, silence: 26)
        for i in 0..<35 { log.add(cut, title: "Peli \(i)", retried: i == 34) }
        let saved = CutLog(defaults: defaults).entries
        XCTAssertEqual(saved.count, 30)
        XCTAssertEqual(saved.first?.title, "Peli 34")
        XCTAssertEqual(saved.first?.retried, true)
        XCTAssertTrue(try XCTUnwrap(saved.first).detail.contains("26 s sin avanzar"))
        log.clear()
        XCTAssertTrue(CutLog(defaults: defaults).entries.isEmpty)
    }

    func testSubtitleSettings() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "test-style"))
        defaults.removePersistentDomain(forName: "test-style")
        XCTAssertEqual(SubtitleStyle.load(defaults), SubtitleStyle())
        SubtitleStyle(size: .large, color: .yellow).save(defaults)
        XCTAssertEqual(SubtitleStyle.load(defaults), SubtitleStyle(size: .large, color: .yellow))
        XCTAssertEqual(SubtitleDelay.text(-1.5), "1,5 s antes")
        let subtitles = ExternalSubtitles()
        for _ in 0..<200 { subtitles.shift(by: SubtitleDelay.step) }
        XCTAssertEqual(subtitles.delay, SubtitleDelay.limit)
    }

    /// Si una versión de VLCKit quita el método, el tamaño dejaría de aplicarse sin avisar.
    func testVLCSubtitleSize() {
        XCTAssertTrue(VLCController(subtitles: ExternalSubtitles()).player.responds(to: VLCController.sizeSelector))
        XCTAssertEqual(SubtitleStyle.Size.allCases.map(\.vlcRelative), [34, 26, 21, 17, 14])
    }

    func testOtherSources() throws {
        let sources = try ["a", "b", "c"].map {
            try JSONDecoder().decode(MediaSource.self, from: Data(#"{"name":"\#($0)","url":"https://a.com/\#($0)"}"#.utf8))
        }
        XCTAssertEqual(sources[1].others(in: sources).map(\.name), ["c", "a"])
        XCTAssertTrue(sources[0].others(in: [sources[0]]).isEmpty)
    }

    /// Lee las pistas de los vídeos de muestra, no de su nombre.
    func testReadsRealLanguages() async throws {
        for (name, ext, audio, subtitles) in [("prueba", "mkv", SourceNote.Audio.castilian, true), ("ingles", "mkv", .english, false),
                                              ("prueba", "mp4", .castilian, false)] {
            let answer = await TrackProbe.report(try fixture(name, ext).1)
            let report = try XCTUnwrap(answer, "\(name).\(ext)")
            XCTAssertEqual(report.spokenLanguage, audio, "\(name).\(ext)")
            XCTAssertEqual(report.subtitles.contains { Spanish.rank($0.text) > 0 }, subtitles, "\(name).\(ext)")
        }
    }

    func testReadsTracksFromAPartialFile() throws {
        let data = [UInt8](try Data(contentsOf: fixture("prueba", "mkv").0))
        XCTAssertEqual(Matroska.parse(Array(data.prefix(500))), .incomplete)
        guard case .complete(let report) = Matroska.parse(Array(data.prefix(1100))) else { return XCTFail("Las pistas acaban antes") }
        XCTAssertEqual(report.audio.map(\.language), ["eng", "spa"])
        XCTAssertEqual(report.videoCodec, "V_MPEG4/ISO/AVC")
        XCTAssertEqual(Matroska.parse([0, 0, 0, 24]), .invalid)
        // Cualquier corte o dato dañado se descarta sin cerrar la app.
        for length in 0..<1100 { _ = Matroska.parse(Array(data.prefix(length))) }
        for i in 40..<1069 {
            var broken = Array(data.prefix(1100))
            broken[i] = 0xFF
            _ = Matroska.parse(broken)
        }
    }

    func testRemembersWhatWasChecked() async throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "test-notes"))
        defaults.removePersistentDomain(forName: "test-notes")
        let notes = SourceNotes(defaults: defaults)
        let source = try fixture("ingles", "mkv").1, missing = try JSONDecoder().decode(MediaSource.self, from: Data(#"{"url":"http://127.0.0.1:9/a.mkv"}"#.utf8))
        await notes.check([source, missing])
        XCTAssertNil(notes[source], "Solo se comprueban direcciones web")
        XCTAssertTrue(notes.isUnreachable(missing))
        notes.markFailed(source)
        XCTAssertNotNil(SourceNotes(defaults: defaults)[source]?.failed)
        notes.markWorking(source)
        XCTAssertNil(SourceNotes(defaults: defaults)[source]?.failed)
    }

    func testVLCResumes() async throws {
        let played = try await play("prueba", start: 2)
        XCTAssertEqual(played.result, .ended)
        XCTAssertGreaterThan(try XCTUnwrap(played.saved.first), 1.5)
    }

    func testApplePicksSpanishAudio() async throws {
        let (_, source) = try fixture("prueba", "mp4")
        let subtitles = ExternalSubtitles()
        let model = PlayerModel()
        model.open(source, target: target, start: nil, subtitles: subtitles) { _, _ in }
        defer { model.close() }
        for _ in 0..<100 where model.player.rate == 0 { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertNil(model.error)
        let item = try XCTUnwrap(model.player.currentItem)
        XCTAssertNotEqual(item.presentationSize, .zero, "Con imagen, no se debe avisar de que falta")
        XCTAssertTrue(item.textStyleRules?.isEmpty ?? true)
        model.apply(SubtitleStyle(size: .tiny, color: .yellow))
        XCTAssertEqual(item.textStyleRules?.count, 1)
        let loaded = try await item.asset.loadMediaSelectionGroup(for: .audible)
        let group = try XCTUnwrap(loaded)
        XCTAssertEqual(group.options.count, 2)
        let option = try XCTUnwrap(item.currentMediaSelection.selectedMediaOption(in: group))
        XCTAssertGreaterThan(Spanish.rank(option.extendedLanguageTag), 0)
        XCTAssertFalse(subtitles.wantsSpanish)
    }
}

/// Anuncia el archivo entero, envía tres cuartas partes y deja la conexión abierta sin mandar nada más.
private final class StallingServer {
    private let listener: NWListener
    private let data: Data
    private var connections: [NWConnection] = []
    private let queue = DispatchQueue(label: "stalling-server")

    init(data: Data) throws {
        self.data = data
        listener = try NWListener(using: .tcp, on: .any)
    }

    func start() async throws -> UInt16 {
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { return }
            self.connections.append(connection)
            connection.start(queue: self.queue)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { _, _, _, _ in
                let head = "HTTP/1.1 200 OK\r\nContent-Type: video/x-matroska\r\nContent-Length: \(self.data.count)\r\n\r\n"
                connection.send(content: Data(head.utf8) + self.data.prefix(self.data.count * 3 / 4), completion: .idempotent)
            }
        }
        listener.start(queue: queue)
        for _ in 0..<50 {
            if let port = listener.port?.rawValue, port != 0 { return port }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw URLError(.cannotConnectToHost)
    }

    func stop() {
        listener.cancel()
        queue.sync { connections.forEach { $0.cancel() } }
    }
}

final class LanguageTests: XCTestCase {
    private func source(_ title: String) throws -> MediaSource {
        try JSONDecoder().decode(MediaSource.self, from: JSONSerialization.data(withJSONObject: ["title": title, "url": "https://a.com/1"]))
    }

    func testSpanishRank() {
        for text in ["spa", "es", "es-ES", "Track 2 - [Spanish]", "Castellano"] { XCTAssertEqual(Spanish.rank(text), 2, text) }
        for text in ["es-419", "es-MX", "Latino", "Latin American Spanish"] { XCTAssertEqual(Spanish.rank(text), 1, text) }
        for text in ["eng", "Latin", "pt-BR", "Desserts", nil] { XCTAssertEqual(Spanish.rank(text), 0) }
    }

    func testDubbedSources() throws {
        XCTAssertTrue(Spanish.isDubbed(try source("Peli 1080p Castellano")))
        XCTAssertFalse(Spanish.isDubbed(try source("Peli 1080p VOSE Castellano")))
        XCTAssertFalse(Spanish.isDubbed(try source("Movie 1080p English")))
    }

    func testSourceOrder() throws {
        func item(_ name: String, _ extra: String = "") throws -> MediaSource {
            try JSONDecoder().decode(MediaSource.self, from: JSONSerialization.data(withJSONObject: ["name": name, "title": extra, "url": "https://a.com/1"]))
        }
        let sources = try [
            item("sin idioma", "Movie 2160p"), item("italiano", "Movie 2160p 🇮🇹"), item("inglés", "Movie 1080p 🇬🇧"),
            item("español 720", "Peli 720p Castellano"), item("español 4K", "Peli 2160p 💾 20.5 GB 🇬🇧 / 🇪🇸"),
            item("español 4K grande", "Peli 4K 💾 60,1 GB Castellano +Subs"), item("latino", "Peli 2160p Latino"),
            item("subs", "Movie 1080p English subs español")
        ]
        XCTAssertEqual(RankedSource.sort(sources, title: "").map { $0.source.name }, [
            "español 4K grande", "español 4K", "español 720", "latino", "inglés", "subs", "sin idioma", "italiano"])
    }

    func testHDRInVLCGoesAfterNormalColor() throws {
        func item(_ name: String, _ file: String) throws -> MediaSource {
            try JSONDecoder().decode(MediaSource.self, from: JSONSerialization.data(withJSONObject: ["name": name, "url": "https://a.com/\(file)"]))
        }
        let sources = try [item("2160p HDR Castellano", "a.mkv"), item("1080p Castellano", "b.mkv"),
                           item("2160p DV Castellano", "c.mp4"), item("1080p English", "d.mkv")]
        XCTAssertEqual(RankedSource.sort(sources, title: "").map { $0.source.name }, [
            "2160p DV Castellano", "1080p Castellano", "2160p HDR Castellano", "1080p English"])
    }

    func testWarnsAboutProblems() throws {
        func item(_ name: String, _ file: String, _ headers: [String: String] = [:]) throws -> MediaSource {
            try JSONDecoder().decode(MediaSource.self, from: JSONSerialization.data(withJSONObject: [
                "name": name, "url": "https://a.com/\(file)", "behaviorHints": ["proxyHeaders": ["request": headers]]]))
        }
        func count(_ source: MediaSource, _ note: SourceNote? = nil) -> Int { source.warnings(SourceInfo(source).checked(note), note).count }
        XCTAssertEqual(count(try item("Peli 1080p Castellano", "a.mkv", ["User-Agent": "x"])), 0)
        XCTAssertEqual(count(try item("Peli 2160p DV", "a.mkv")), 1)
        XCTAssertEqual(count(try item("Peli 2160p DV", "a.mp4")), 0, "El reproductor de Apple sí admite Dolby Vision")
        XCTAssertEqual(count(try item("Peli 1080p", "a.mkv", ["Cookie": "x"])), 1)
        XCTAssertEqual(count(try item("Peli 1080p AV1 DTS 30 GB", "a.mp4")), 2)
        XCTAssertEqual(count(try item("Peli 2160p DV TrueHD", "a.mp4")), 1, "Con VLC, Dolby Vision se ve mal")
        XCTAssertEqual(count(try item("Peli 1080p", "a.mkv"), SourceNote(range: .hdr, failed: Date())), 2)
    }

    func testOpensWithVLCWhatAppleCannotPlay() throws {
        func usesVLC(_ name: String, _ url: String = "https://a.com/a.mp4") throws -> Bool {
            let source = try JSONDecoder().decode(MediaSource.self, from: JSONSerialization.data(withJSONObject: ["name": name, "url": url]))
            return source.usesVLC(SourceInfo(source))
        }
        for name in ["Peli 1080p DTS-HD MA 5.1", "Peli 2160p TrueHD.7.1.Atmos", "Peli 1080p AV1 Opus"] { XCTAssertTrue(try usesVLC(name), name) }
        for name in ["Peli 1080p AAC", "Peli 2160p DV DDP5.1 Atmos", "Peli 1080p DTS + AC3", "Peli 1080p"] { XCTAssertFalse(try usesVLC(name), name) }
        XCTAssertTrue(try usesVLC("Peli 1080p", "https://a.com/a.mkv"))
        XCTAssertFalse(try usesVLC("Peli DTS", "magnet:?xt=1"))
    }

    /// Lo que hay en el vídeo manda sobre lo que promete el nombre.
    func testCheckedLanguageWins() throws {
        let sources = try ["Peli 2160p Castellano", "Peli 1080p Castellano", "Peli 720p"].map {
            try JSONDecoder().decode(MediaSource.self, from: JSONSerialization.data(withJSONObject: ["name": $0, "url": "https://a.com/1"]))
        }
        let notes = [sources[0]: SourceNote(audio: .english), sources[2]: SourceNote(audio: .castilian)]
        let sorted = RankedSource.sort(sources, title: "") { notes[$0] }
        XCTAssertEqual(sorted.map(\.source), [sources[1], sources[2], sources[0]])
        XCTAssertEqual(sorted[0].info.languageStatus(nil)?.text, "Dice español, sin comprobar")
        XCTAssertEqual(sorted[1].info.languageStatus(sorted[1].note)?.text, "Comprobado: tiene audio en español")
        XCTAssertEqual(sorted[2].info.languageStatus(sorted[2].note)?.text, "Comprobado: sin audio en español")
        XCTAssertEqual(TrackReport(audio: [.init(language: "eng"), .init()]).spokenLanguage, .unlabelled)
        XCTAssertEqual(TrackReport(audio: [.init(language: "es-419")]).spokenLanguage, .latin)
    }

    func testSourceInfo() throws {
        XCTAssertEqual(SourceInfo(try source("The Italian Job 1080p"), title: "The Italian Job").language, .unknown)
        XCTAssertEqual(SourceInfo(try source("Film 1080p ITA")).language, .other)
        XCTAssertEqual(SourceInfo(try source("Film MULTI 1080p FRENCH")).language, .unknown)
        XCTAssertEqual(SourceInfo(try source("Movie HDCAM 1080p")).quality, -1)
        XCTAssertEqual(SourceInfo(try source("Peli 2160p Castellano 700 MB")).summary, "Español · 4K · 0,7 GB")
        XCTAssertEqual(SourceInfo(try source("Movie 2160p DV HDR10")).range, .dolbyVision)
        XCTAssertEqual(SourceInfo(try source("Movie 2160p HDR10+")).summary, "4K · HDR")
    }

    func testParsesSubtitles() {
        let srt = "\u{FEFF}1\r\n00:00:01,500 --> 00:00:03,000\r\n<i>Hola</i>\r\n¿qué tal?\r\n\r\n2\r\n01:00:00,000 --> 01:00:01,000\r\n{\\an8}Adiós &amp; fin\r\n"
        XCTAssertEqual(Cue.parse(Data(srt.utf8)), [
            Cue(start: 1.5, end: 3, text: "Hola\n¿qué tal?"), Cue(start: 3600, end: 3601, text: "Adiós & fin")])
        XCTAssertEqual(Cue.parse(srt.replacingOccurrences(of: "\u{FEFF}", with: "").data(using: .windowsCP1252)!).first?.text, "Hola\n¿qué tal?")
        XCTAssertEqual(Cue.parse(Data("WEBVTT\n\n00:02.000 --> 00:03.500 line:90%\nHola\n".utf8)), [Cue(start: 2, end: 3.5, text: "Hola")])
        XCTAssertTrue(Cue.parse(Data("<html>".utf8)).isEmpty)
    }
}

/// Addon de mentira con subtítulos y dos episodios.
private final class FakeSeries: URLProtocol {
    static let bodies = [
        "/manifest.json": #"{"id":"s","name":"S","version":"1","types":["series"],"resources":["meta","subtitles"],"catalogs":[]}"#,
        "/subtitles/series/tt1:1:1/filename=a.mkv.json": #"{"subtitles":[{"id":"1","url":"https://serie.test/en.srt","lang":"eng"},{"id":"9","url":"https://serie.test/fr.srt","lang":"fre"},{"id":"2","url":"https://serie.test/lat.srt","lang":"es-419"},{"id":"3","url":"https://serie.test/es.srt","lang":"spa"}]}"#,
        "/subtitles/series/tt1:2:1.json": #"{"subtitles":[{"id":"1","url":"https://serie.test/en.srt","lang":"eng"}]}"#,
        "/es.srt": "1\n00:00:01,000 --> 00:00:02,000\nHola\n",
        "/meta/series/tt1.json": #"{"meta":{"id":"tt1","type":"series","name":"Serie","videos":[{"id":"tt1:2:1","title":"Vuelta","season":2,"episode":1},{"id":"tt1:1:1","title":"Uno","season":1,"episode":1},{"id":"tt1:0:1","season":0,"episode":1}]}}"#
    ]
    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "serie.test" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let body = Self.bodies[request.url!.path]
        let response = HTTPURLResponse(url: request.url!, statusCode: body == nil ? 404 : 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data((body ?? "").utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@MainActor
final class SeriesTests: XCTestCase {
    private let target = PlayTarget(meta: Meta(id: "tt1", type: "series", name: "Serie"), videoId: "tt1:1:1", title: "Uno")

    override func setUp() async throws { URLProtocol.registerClass(FakeSeries.self) }
    override func tearDown() async throws { URLProtocol.unregisterClass(FakeSeries.self) }

    private func source(_ json: String) throws -> MediaSource { try JSONDecoder().decode(MediaSource.self, from: Data(json.utf8)) }

    func testExternalSubtitlesInSpanish() async throws {
        let addon = try await AddonClient.addon(from: "https://serie.test")
        let subtitles = ExternalSubtitles()
        await subtitles.load(try source(#"{"url":"https://a.com/1","behaviorHints":{"filename":"a.mkv"}}"#), target: target, addons: [addon])
        XCTAssertEqual(subtitles.languages.map(\.name), ["Español", "Español latino", "Inglés"])
        XCTAssertEqual(subtitles.title, "S")
        XCTAssertNil(subtitles.notice)
        XCTAssertNil(subtitles.selected, "Solo se activan si hacen falta")

        subtitles.wantsSpanish = true
        for _ in 0..<50 where subtitles.view.text == nil {
            try await Task.sleep(for: .milliseconds(50))
            subtitles.update(time: 1.5)
        }
        XCTAssertEqual(subtitles.view.text, "Hola")
        subtitles.update(time: 2.5)
        XCTAssertNil(subtitles.view.text)
    }

    func testSubtitlesFoundWithoutFileDetailsAndEnglishFallback() async throws {
        let addon = try await AddonClient.addon(from: "https://serie.test")
        let subtitles = ExternalSubtitles()
        var fellBack = false
        subtitles.fallback = { fellBack = true }
        subtitles.wantsSpanish = true
        let second = PlayTarget(meta: target.meta, videoId: "tt1:2:1", title: "Vuelta")
        await subtitles.load(try source(#"{"url":"https://a.com/1","behaviorHints":{"filename":"raro.mkv"}}"#), target: second, addons: [addon])
        XCTAssertEqual(subtitles.languages.map(\.name), ["Inglés"])
        XCTAssertTrue(fellBack)

        let nothing = ExternalSubtitles()
        await nothing.load(try source(#"{"url":"https://a.com/1"}"#), target: second, addons: [])
        XCTAssertNotNil(nothing.notice)
    }

    func testNextEpisode() async throws {
        let addon = try await AddonClient.addon(from: "https://serie.test")
        let next = try await NextEpisode.target(after: target, addons: [addon])
        XCTAssertEqual(next?.videoId, "tt1:2:1")
        XCTAssertEqual(next?.title, "Serie 2x01 · Vuelta")
        let last = try await NextEpisode.target(after: try XCTUnwrap(next), addons: [addon])
        XCTAssertNil(last)
        // Que el addon falle no es lo mismo que no haya más.
        let unknown = PlayTarget(meta: Meta(id: "tt9", type: "series", name: "Otra"), videoId: "tt9:1:1", title: "Uno")
        do {
            _ = try await NextEpisode.target(after: unknown, addons: [addon])
            XCTFail("Debe dar error")
        } catch {}
    }

    func testBrokenSubtitlesTryAnotherAndThenSaySo() async throws {
        func load(_ files: [String]) async throws -> ExternalSubtitles {
            let list = files.map { #"{"url":"https://serie.test/\#($0)","lang":"spa"}"# }.joined(separator: ",")
            let subtitles = ExternalSubtitles()
            await subtitles.load(try source(#"{"url":"https://a.com/1","subtitles":[\#(list)]}"#), target: target, addons: [])
            subtitles.choose(subtitles.tracks.first)
            return subtitles
        }
        let good = try await load(["roto.srt", "es.srt"])
        for _ in 0..<60 where good.view.text == nil {
            try await Task.sleep(for: .milliseconds(50))
            good.update(time: 1.5)
        }
        XCTAssertEqual(good.view.text, "Hola")
        XCTAssertEqual(good.selected?.url, "https://serie.test/es.srt")
        XCTAssertNil(good.view.notification)

        let bad = try await load(["roto1.srt", "roto2.srt"])
        for _ in 0..<60 where bad.view.notification == nil { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertNotNil(bad.view.notification)
        XCTAssertNil(bad.selected, "No debe quedar marcado lo que no se ve")
    }

    func testSaysWhichAddonDidNotAnswer() async throws {
        let addon = try await AddonClient.addon(from: "https://serie.test")
        let subtitles = ExternalSubtitles()
        let unknown = PlayTarget(meta: target.meta, videoId: "tt1:9:9", title: "Otro")
        await subtitles.load(try source(#"{"url":"https://a.com/1"}"#), target: unknown, addons: [addon])
        XCTAssertEqual(subtitles.notice, "No ha respondido: S")
    }

    func testSkipsUnreleasedEpisode() throws {
        let meta = try JSONDecoder().decode(Meta.self, from: Data(#"{"id":"x","type":"series","videos":[{"id":"a","episode":1},{"id":"b","episode":2,"released":"2026-01-02T00:00:00.000Z"}]}"#.utf8))
        let release = try XCTUnwrap(meta.videos[1].releaseDate)
        XCTAssertNil(meta.episode(after: "a", now: release.addingTimeInterval(-60)))
        XCTAssertEqual(meta.episode(after: "a", now: release.addingTimeInterval(60))?.id, "b")
    }

    func testEquivalentSource() throws {
        let watched = try source(#"{"name":"HD","url":"https://a.com/1","behaviorHints":{"bingeGroup":"g"}}"#)
        let sameName = try source(#"{"name":"HD","url":"https://a.com/2"}"#)
        let sameGroup = try source(#"{"name":"Otra","url":"https://a.com/3","behaviorHints":{"bingeGroup":"g"}}"#)
        let torrent = try source(#"{"name":"HD","infoHash":"x","behaviorHints":{"bingeGroup":"g"}}"#)
        XCTAssertEqual(watched.equivalent(in: [torrent, sameName, sameGroup]), sameGroup)
        XCTAssertEqual(watched.equivalent(in: [torrent, sameName]), sameName)
        XCTAssertNil(watched.equivalent(in: [torrent]))
    }
}

@MainActor
final class LibraryTests: XCTestCase {
    func testCorruptAddonsAreNotTreatedAsConfigured() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "test-addons"))
        defaults.set(Data("roto".utf8), forKey: "addons")
        XCTAssertFalse(AddonStore(defaults: defaults).isConfigured)
        defaults.set(Data("[]".utf8), forKey: "addons")
        XCTAssertTrue(AddonStore(defaults: defaults).isConfigured)
    }

    func testKeepsWhatCanBeRead() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "test-rescue"))
        defaults.removePersistentDomain(forName: "test-rescue")
        let saved = Data(#"[{"id":"tt1","type":"movie","name":"Peli"},{"roto":1}]"#.utf8)
        defaults.set(saved, forKey: "library")
        XCTAssertEqual(LibraryStore(defaults: defaults).items.map(\.id), ["tt1"])
        XCTAssertEqual(defaults.data(forKey: "library-rescate"), saved)
        XCTAssertNil(defaults.data(forKey: "progress-rescate"))
    }

    func testPlaceEvenWhenWatched() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "test-place"))
        defaults.removePersistentDomain(forName: "test-place")
        let store = LibraryStore(defaults: defaults)
        let target = PlayTarget(meta: Meta(id: "tt1", type: "movie", name: "Peli"), videoId: "tt1", title: "Peli")
        let began = Date()
        store.record(target, position: 95, duration: 100)
        XCTAssertEqual(store.position(target, since: began), 95)
        XCTAssertNil(store.position(target, since: Date().addingTimeInterval(60)), "Lo de otro día no cuenta")
    }

    func testSameIdInDifferentTypes() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "test-types"))
        defaults.removePersistentDomain(forName: "test-types")
        let store = LibraryStore(defaults: defaults)
        store.toggle(Meta(id: "1", type: "movie", name: "Peli"))
        XCTAssertFalse(store.contains(Meta(id: "1", type: "tv", name: "Canal")))
    }

    func testProgressAndPersistence() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "test"))
        defaults.removePersistentDomain(forName: "test")
        let store = LibraryStore(defaults: defaults)
        let meta = Meta(id: "tt1", type: "movie", name: "Peli")
        let target = PlayTarget(meta: meta, videoId: "tt1", title: "Peli")

        store.toggle(meta)
        store.record(target, position: 50, duration: .nan)
        XCTAssertNil(store.resumePosition(target))
        store.record(target, position: 50, duration: 100)
        XCTAssertEqual(store.resumePosition(target), 50)

        let reopened = LibraryStore(defaults: defaults)
        XCTAssertTrue(reopened.contains(meta))
        XCTAssertEqual(reopened.continueWatching.map(\.videoId), ["tt1"])

        reopened.record(target, position: 95, duration: 100)
        XCTAssertNil(reopened.resumePosition(target))
        XCTAssertTrue(reopened.continueWatching.isEmpty)
    }
}

@MainActor
final class WatchedTests: XCTestCase {
    private let day = 86_400.0
    private let now = Date()

    private func series() throws -> Meta {
        let format = ISO8601DateFormatter()
        func date(_ days: Double) -> String { format.string(from: now.addingTimeInterval(days * day)) }
        return try JSONDecoder().decode(Meta.self, from: Data("""
        {"id":"tt1","type":"series","name":"Serie","videos":[
          {"id":"tt1:0:1","season":0,"episode":1,"released":"\(date(-2))"},
          {"id":"tt1:1:1","season":1,"episode":1,"released":"\(date(-400))"},
          {"id":"tt1:1:2","season":1,"episode":2,"released":"\(date(-393))"},
          {"id":"tt1:2:1","season":2,"episode":1,"released":"\(date(-8))"},
          {"id":"tt1:2:2","season":2,"episode":2,"released":"\(date(-1))"},
          {"id":"tt1:2:3","season":2,"episode":3,"released":"\(date(6))"}]}
        """.utf8))
    }

    private func library() throws -> LibraryStore {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "test-watched"))
        defaults.removePersistentDomain(forName: "test-watched")
        return LibraryStore(defaults: defaults)
    }

    func testUpNextFollowsWhatIsWatched() throws {
        let meta = try series(), store = try library()
        XCTAssertEqual(store.upNext(meta)?.id, "tt1:1:1")
        store.setWatched(meta, meta.episodes(upTo: meta.videos[2]).map(\.id), true)
        XCTAssertFalse(store.isWatched(meta, "tt1:0:1"), "Los especiales no se marcan solos")
        XCTAssertEqual(store.upNext(meta)?.id, "tt1:2:1")
        // Terminar un episodio lo marca; dejarlo a medias lo pone el primero.
        store.record(PlayTarget(meta: meta, videoId: "tt1:2:1", title: ""), position: 97, duration: 100)
        XCTAssertTrue(store.isWatched(meta, "tt1:2:1"))
        XCTAssertEqual(store.upNext(meta)?.id, "tt1:2:2")
        store.record(PlayTarget(meta: meta, videoId: "tt1:1:2", title: ""), position: 50, duration: 100)
        XCTAssertEqual(store.upNext(meta)?.id, "tt1:1:2")
        store.setWatched(meta, ["tt1:1:2", "tt1:2:2"], true)
        XCTAssertTrue(store.continueWatching.isEmpty)
        XCTAssertEqual(store.upNext(meta)?.id, "tt1:2:2", "El siguiente no se ha estrenado")
        store.setWatched(meta, ["tt1:2:1"], false)
        XCTAssertFalse(store.isWatched(meta, "tt1:2:1"))
        XCTAssertEqual(store.followedSeries.map(\.key), ["series|tt1"])
    }

    func testRecentEpisodes() throws {
        let recent = NewEpisodes.recent(try series().videos, now: now)
        XCTAssertEqual(recent.map(\.id), ["tt1:2:1", "tt1:2:2"])
        XCTAssertTrue(NewEpisodes(meta: try series(), episodes: recent).caption.hasPrefix("2 episodios · "))
    }
}

/// Responde por un addon que no existe, sin salir a internet.
private final class FakeAddon: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "addon.test" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let ok = request.url!.path == "/clave-secreta/manifest.json"
        let response = HTTPURLResponse(url: request.url!, statusCode: ok ? 200 : 404, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(#"{"id":"f","name":"Falso","version":"1","types":[],"resources":[],"catalogs":[]}"#.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@MainActor
final class AddonServerTests: XCTestCase {
    private struct Reply: Decodable {
        var addons: [[String: String]]?
        var error: String?
    }

    func testManageAddonsFromBrowser() async throws {
        URLProtocol.registerClass(FakeAddon.self)
        defer { URLProtocol.unregisterClass(FakeAddon.self) }
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "test-server"))
        defaults.removePersistentDomain(forName: "test-server")
        let store = AddonStore(defaults: defaults)
        let library = LibraryStore(defaults: defaults)
        let server = AddonServer(store: store, library: library, port: .any)
        server.start()
        defer { server.stop() }
        for _ in 0..<50 where server.port == nil { try await Task.sleep(for: .milliseconds(100)) }
        let port = try XCTUnwrap(server.port)
        let base = "http://127.0.0.1:\(port)"

        var token = ""
        func send(_ path: String, _ body: [String: String]? = nil, headers: [String: String] = [:]) async throws -> (Int, Data) {
            var request = URLRequest(url: try XCTUnwrap(URL(string: base + path)))
            if let body {
                request.httpMethod = "POST"
                request.httpBody = try JSONEncoder().encode(body)
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            }
            request.setValue(token, forHTTPHeaderField: "X-Butaca-Token")
            headers.forEach { request.setValue($1, forHTTPHeaderField: $0) }
            let (data, response) = try await URLSession.shared.data(for: request)
            return (try XCTUnwrap(response as? HTTPURLResponse).statusCode, data)
        }
        func reply(_ data: Data) throws -> Reply { try JSONDecoder().decode(Reply.self, from: data) }

        let page = try await send("/")
        XCTAssertEqual(page.0, 200)
        XCTAssertTrue(String(decoding: page.1, as: UTF8.self).contains("Instalados"))

        // Sin el código no se ve ni se cambia nada.
        let outside = try await send("/api/addons")
        XCTAssertEqual(outside.0, 401)
        let sneaky = try await send("/api/addons", ["url": "https://addon.test/clave-secreta/manifest.json"])
        XCTAssertEqual(sneaky.0, 401)
        XCTAssertTrue(store.addons.isEmpty)
        let mistaken = try await send("/api/login", ["code": "no"])
        XCTAssertEqual(mistaken.0, 403)
        let login = try await send("/api/login", ["code": server.access.spaced])
        XCTAssertEqual(login.0, 200)
        token = try XCTUnwrap(try JSONDecoder().decode([String: String].self, from: login.1)["token"])

        let added = try await send("/api/addons", ["url": "https://addon.test/clave-secreta/manifest.json"])
        XCTAssertEqual(added.0, 200)
        XCTAssertEqual(store.addons.map(\.manifest.name), ["Falso"])
        XCTAssertFalse(String(decoding: added.1, as: UTF8.self).contains("clave-secreta"))
        let id = try XCTUnwrap(try reply(added.1).addons?.first?["id"])

        let bad = try await send("/api/addons", ["url": "https://addon.test/otro"])
        XCTAssertEqual(bad.0, 422)
        XCTAssertNotNil(try reply(bad.1).error)

        // Otra web no puede tocar nada.
        let foreign = try await send("/api/addons/remove", ["id": id], headers: ["Origin": "https://malo.com"])
        XCTAssertEqual(foreign.0, 403)
        let plain = try await send("/api/addons/remove", ["id": id], headers: ["Content-Type": "text/plain"])
        XCTAssertEqual(plain.0, 403)
        XCTAssertEqual(store.addons.count, 1)

        // La copia lleva claves: solo sale si se acepta en la tele.
        func answer(_ accept: Bool) -> Task<Void, Never> {
            Task { @MainActor in
                for _ in 0..<100 where server.approval == nil { try? await Task.sleep(for: .milliseconds(50)) }
                if let approval = server.approval { server.decide(accept, approval.id) }
            }
        }
        let peli = Meta(id: "tt1", type: "movie", name: "Peli")
        library.toggle(peli)
        library.setWatched(peli, ["tt1"], true)
        var waiting = answer(false)
        let denied = try await send("/api/backup", [:])
        await waiting.value
        XCTAssertEqual(denied.0, 403)
        XCTAssertFalse(String(decoding: denied.1, as: UTF8.self).contains("clave-secreta"))
        server.isBusy = { true }
        let busy = try await send("/api/backup", [:])
        XCTAssertEqual(busy.0, 409)
        server.isBusy = { false }
        waiting = answer(true)
        let copy = try await send("/api/backup", [:])
        await waiting.value
        XCTAssertEqual(copy.0, 200)

        let removed = try await send("/api/addons/remove", ["id": id])
        XCTAssertEqual(removed.0, 200)
        XCTAssertTrue(store.addons.isEmpty)
        library.toggle(peli)
        library.setWatched(peli, ["tt1"], false)

        let wrong = try await send("/api/restore", ["app": "otra"])
        XCTAssertEqual(wrong.0, 422)
        XCTAssertNil(server.approval)
        var restore = URLRequest(url: try XCTUnwrap(URL(string: base + "/api/restore")))
        restore.httpMethod = "POST"
        restore.httpBody = copy.1
        restore.setValue("application/json", forHTTPHeaderField: "Content-Type")
        restore.setValue(token, forHTTPHeaderField: "X-Butaca-Token")
        waiting = answer(true)
        let (_, response) = try await URLSession.shared.data(for: restore)
        await waiting.value
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertEqual(store.addons.map(\.base), ["https://addon.test/clave-secreta"])
        XCTAssertTrue(library.contains(peli))
        XCTAssertTrue(LibraryStore(defaults: defaults).isWatched(peli, "tt1"))
    }

    func testPageCodeStopsGuessing() {
        let now = Date()
        var access = PageAccess()
        let first = access.code
        for _ in 1..<PageAccess.maxFailures { XCTAssertEqual(access.enter("x", now: now), .wrong) }
        XCTAssertEqual(access.enter("x", now: now), .blocked)
        XCTAssertEqual(access.enter(access.code, now: now + 30), .blocked, "Ni con el código bueno mientras dura la espera")
        guard case .token(let token) = access.enter(access.code, now: now + 61) else { return XCTFail() }
        XCTAssertTrue(access.allows(token))
        XCTAssertFalse(access.allows(first))
        XCTAssertFalse(access.allows(""))
        XCTAssertFalse(access.allows(nil))
    }

    func testRequestParsing() {
        func parse(_ text: String) -> HTTPRequest.Result { HTTPRequest.parse(Data(text.utf8)) }
        guard case .incomplete = parse("GET / HTTP/1.1\r\nHost: a") else { return XCTFail() }
        guard case .incomplete = parse("POST / HTTP/1.1\r\nContent-Length: 5\r\n\r\nabc") else { return XCTFail() }
        guard case .invalid = parse("POST / HTTP/1.1\r\nContent-Length: -1\r\n\r\n") else { return XCTFail() }
        guard case .complete(let byName) = parse("GET /?a=1 HTTP/1.1\r\nHost: malo.com:8080\r\n\r\n") else { return XCTFail() }
        XCTAssertEqual(byName.path, "/")
        XCTAssertFalse(byName.isLocal)
        guard case .complete(let byIP) = parse("GET / HTTP/1.1\r\nHost: 192.168.8.105:8080\r\n\r\n") else { return XCTFail() }
        XCTAssertTrue(byIP.isLocal)
    }
}

/// GitHub y atvloadly de mentira.
private final class FakeUpdates: URLProtocol {
    static var replies: [String: String] = [:]
    static var requests: [String] = []
    override class func canInit(with request: URLRequest) -> Bool {
        ["api.github.com", "192.168.8.165"].contains(request.url?.host ?? "")
    }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let path = request.url!.path
        Self.requests.append("\(request.httpMethod ?? "") \(path)")
        let body = Self.replies[path]
        let response = HTTPURLResponse(url: request.url!, statusCode: body == nil ? 404 : 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data((body ?? "").utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@MainActor
final class UpdaterTests: XCTestCase {
    private let github = "/repos/edumu10/butaca/releases/latest"
    private let update = "POST /api/apps/7/source/update"

    override func setUp() async throws {
        URLProtocol.registerClass(FakeUpdates.self)
        FakeUpdates.requests = []
        FakeUpdates.replies = [
            github: #"{"tag_name":"v0.4.0-12"}"#,
            "/api/apps/installing": #"{"code":200,"msg":"","data":[]}"#,
            "/api/apps/7/source/update": #"{"code":200,"data":{"status":"installing","version":"0.4.0"}}"#
        ]
    }

    override func tearDown() async throws { URLProtocol.unregisterClass(FakeUpdates.self) }

    private func track(latest: String) {
        FakeUpdates.replies["/api/sources/check"] = #"""
        {"code":200,"data":[{"ID":3,"bundle_identifier":"otra.app","source":{"kind":""}},
         {"ID":7,"bundle_identifier":"app.butaca.tv","source":{"kind":"github","filter":"","build_id":"a","latest_build_id":"\#(latest)"}}]}
        """#
    }

    func testDetectsOnlyNewerBuilds() async {
        let old = Updater(version: "0.3.0", build: 9)
        await old.check()
        XCTAssertEqual(old.available, Updater.Release(tag: "v0.4.0-12"))
        let current = Updater(version: "0.4.0", build: 12)
        await current.check()
        XCTAssertNil(current.available)
        XCTAssertEqual(current.message, "Ya tienes la última versión.")
        XCTAssertNil(Updater.Release(tag: "beta"))
    }

    func testInstallsThroughAtvloadlyAndQuits() async {
        track(latest: "b")
        var quits = 0
        await Updater(version: "0.3.0", build: 9, quit: { quits += 1 }).install()
        XCTAssertTrue(FakeUpdates.requests.contains(update))
        XCTAssertEqual(quits, 1)
    }

    private func launch(_ defaults: UserDefaults, playing: Bool = false) async -> Bool {
        var quit = false
        let updater = Updater(version: "0.3.0", build: 9, defaults: defaults, quit: { quit = true })
        updater.playing = playing
        await updater.activated()
        return quit
    }

    func testUpdatesAtLaunchWithoutLooping() async throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "updates"))
        defaults.removePersistentDomain(forName: "updates")
        defer { defaults.removePersistentDomain(forName: "updates") }
        FakeUpdates.replies["/api/sources/check"] = nil
        let unreachable = await launch(defaults)
        XCTAssertFalse(unreachable, "Sin atvloadly debe abrirse con normalidad")
        track(latest: "b")
        let watching = await launch(defaults, playing: true)
        XCTAssertFalse(watching, "No debe cortar un vídeo")
        XCTAssertFalse(FakeUpdates.requests.contains(update))
        let first = await launch(defaults)
        XCTAssertTrue(first)
        let again = await launch(defaults)
        XCTAssertFalse(again, "La instalación anterior falló: no debe cerrarse otra vez")
    }

    func testStaysOpenWhenThereIsNothingToInstall() async {
        track(latest: "")
        let updater = Updater(version: "0.3.0", build: 9, quit: { XCTFail("No debe cerrarse") })
        await updater.install()
        XCTAssertFalse(FakeUpdates.requests.contains(update))
        XCTAssertNotNil(updater.message)
        XCTAssertFalse(updater.busy)
    }
}

final class SpanishTextsTests: XCTestCase {
    private func meta(_ json: String) throws -> Meta { try JSONDecoder().decode(Meta.self, from: Data(json.utf8)) }

    func testTranslatesOnlyTheTexts() throws {
        let original = try meta(#"""
        {"id":"tt1","type":"series","name":"The Italian Job","description":"Plot","genres":["Crime","Sci-Fi"],"videos":[
          {"id":"tt1:1:1","season":1,"episode":1,"title":"Pilot","released":"2026-01-01T00:00:00.000Z"},
          {"id":"tt1:1:2","season":1,"episode":2,"title":"The End","overview":"Bye"},
          {"id":"tt1:2:1","season":2,"episode":1,"title":"Back","released":"2026-06-01T00:00:00.000Z"}]}
        """#)
        let spanish = try meta(#"""
        {"id":"tmdb:1","type":"series","name":"Trabajo en Italia","description":"Trama","genres":[],"videos":[
          {"id":"x","season":1,"episode":1,"name":"Piloto","released":"2026-01-02T00:00:00.000Z"},
          {"id":"y","season":1,"episode":2,"name":"Episodio 2"},
          {"id":"z","season":2,"episode":1,"name":"Otro","released":"2020-01-01T00:00:00.000Z"}]}
        """#)
        let result = SpanishTexts.apply(spanish, to: original)
        XCTAssertEqual(result.id, "tt1")
        XCTAssertEqual(result.name, "Trabajo en Italia")
        XCTAssertEqual(result.description, "Trama")
        XCTAssertEqual(result.genres, ["Crimen", "Ciencia ficción"])
        XCTAssertEqual(result.videos.map(\.id), ["tt1:1:1", "tt1:1:2", "tt1:2:1"])
        XCTAssertEqual(result.videos.map(\.title), ["Piloto", "The End", "Back"])
        XCTAssertEqual(result.videos[1].overview, "Bye")
        XCTAssertEqual(result.seasons, [1, 2])

        // El título original se guarda: sus palabras no indican el idioma de la fuente.
        let saved = try JSONDecoder().decode(Meta.self, from: JSONEncoder().encode(result.compact))
        XCTAssertEqual(saved.originalName, "The Italian Job")
        let source = try JSONDecoder().decode(MediaSource.self, from: Data(#"{"title":"The Italian Job 1080p","url":"https://a.com/1"}"#.utf8))
        XCTAssertEqual(SourceInfo(source, title: saved.allNames).language, .unknown)
        XCTAssertEqual(SpanishTexts.apply(nil, to: original).name, "The Italian Job")
    }

    func testBestSourceAcrossAddons() throws {
        func addon(_ name: String) throws -> Addon {
            Addon(base: "https://\(name).com", manifest: try JSONDecoder().decode(Manifest.self, from: Data(#"{"id":"\#(name)","name":"\#(name)"}"#.utf8)))
        }
        func ranked(_ titles: [String]) throws -> [RankedSource] {
            RankedSource.sort(try titles.map {
                try JSONDecoder().decode(MediaSource.self, from: JSONSerialization.data(withJSONObject: ["title": $0, "url": "https://a.com/1"]))
            }, title: "Peli")
        }
        let a = try addon("a"), b = try addon("b")
        let best = RankedSource.best(in: [(a, try ranked(["Peli 2160p English", "Peli 720p Castellano"])), (b, try ranked(["Peli 1080p Castellano"]))])
        XCTAssertEqual(best?.addon.id, b.id)
        XCTAssertEqual(best?.source.title, "Peli 1080p Castellano")
        XCTAssertNil(RankedSource.best(in: [(a, try ranked(["Peli 2160p Italian"]))]), "Los demás idiomas no se abren solos")
    }
}

final class PlatformTests: XCTestCase {
    func testReadsNewReleases() throws {
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-24T23:30:00Z"))
        // En Madrid ya es día 25.
        XCTAssertTrue(NewReleases.query([now]).contains(#"date: "2026-12-25""#))
        let json = #"""
        {"data":{"d0":{"edges":[
          {"node":{"__typename":"Season","content":{"seasonNumber":6,"originalReleaseYear":2026,"posterUrl":"/poster/1/{profile}/a.{format}"},
            "show":{"content":{"title":"Emily en París","originalTitle":"Emily in Paris","externalIds":{"imdbId":"tt8962124"}}}}},
          {"node":{"__typename":"Movie","content":{"title":"Vieja","originalReleaseYear":2004,"externalIds":{"imdbId":"tt1"}}}},
          {"node":{"__typename":"Movie","content":{"title":"Sin ficha","originalReleaseYear":2026,"externalIds":{"imdbId":null}}}},
          {"node":{"__typename":"Movie","content":{"title":"Nueva","originalTitle":"Nueva","originalReleaseYear":2026,"externalIds":{"imdbId":"tt2"}}}}]},
         "d1":null}}
        """#
        let found = try NewReleases.parse(Data(json.utf8), days: [now, now.addingTimeInterval(-86_400)])
        XCTAssertEqual(found.map(\.meta.key), ["series|tt8962124", "movie|tt2"])
        XCTAssertEqual(found[0].meta.originalName, "Emily in Paris")
        XCTAssertEqual(found[0].meta.poster, "https://images.justwatch.com/poster/1/s332/a.jpg")
        XCTAssertTrue(found[0].caption.hasPrefix("25 dic"), found[0].caption)
        XCTAssertTrue(found[0].caption.hasSuffix("Temporada 6"))
        XCTAssertNil(found[1].meta.originalName)
    }
}
