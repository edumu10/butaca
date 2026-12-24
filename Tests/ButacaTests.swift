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

/// Reproduce de verdad un MKV corto con dos audios y subtítulos.
@MainActor
final class VLCTests: XCTestCase {
    private func play(start: Double?) async throws -> (VLCController, [Double], String?) {
        let url = try XCTUnwrap(Bundle(for: VLCTests.self).url(forResource: "prueba", withExtension: "mkv"))
        let controller = VLCController()
        var saved: [Double] = []
        var message: String?
        let done = expectation(description: "termina")
        controller.save = { position, _ in saved.append(position) }
        controller.finish = { message = $0; done.fulfill() }
        controller.open(url, title: "Prueba", headers: [:], start: start)

        let window = UIWindow(frame: UIScreen.main.bounds)
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer { window.isHidden = true }

        var sawTracks = false
        let watch = Task { @MainActor in
            while !Task.isCancelled {
                if controller.audioTracks.filter({ $0.index >= 0 }).count == 2,
                   controller.subtitleTracks.contains(where: { $0.index >= 0 }) { sawTracks = true }
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
        await fulfillment(of: [done], timeout: 60)
        watch.cancel()
        XCTAssertTrue(sawTracks, "No se han visto las pistas de audio y subtítulos")
        return (controller, saved, message)
    }

    func testPlaysMKV() async throws {
        let (controller, saved, message) = try await play(start: nil)
        XCTAssertNil(message)
        XCTAssertEqual(controller.duration, 4, accuracy: 0.5)
        XCTAssertGreaterThan(try XCTUnwrap(saved.last), 2)
        controller.close()
    }

    func testResumesMKV() async throws {
        let began = Date()
        let (controller, saved, message) = try await play(start: 2)
        XCTAssertNil(message)
        XCTAssertGreaterThan(try XCTUnwrap(saved.first), 1.5)
        print("Reanudado en 2 s; ha tardado \(Date().timeIntervalSince(began)) s")
        controller.close()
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
