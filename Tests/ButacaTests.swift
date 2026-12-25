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
        let server = AddonServer(store: store, port: .any)
        server.start()
        defer { server.stop() }
        for _ in 0..<50 where server.port == nil { try await Task.sleep(for: .milliseconds(100)) }
        let port = try XCTUnwrap(server.port)
        let base = "http://127.0.0.1:\(port)"

        func send(_ path: String, _ body: [String: String]? = nil, headers: [String: String] = [:]) async throws -> (Int, Data) {
            var request = URLRequest(url: try XCTUnwrap(URL(string: base + path)))
            if let body {
                request.httpMethod = "POST"
                request.httpBody = try JSONEncoder().encode(body)
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            }
            headers.forEach { request.setValue($1, forHTTPHeaderField: $0) }
            let (data, response) = try await URLSession.shared.data(for: request)
            return (try XCTUnwrap(response as? HTTPURLResponse).statusCode, data)
        }
        func reply(_ data: Data) throws -> Reply { try JSONDecoder().decode(Reply.self, from: data) }

        let page = try await send("/")
        XCTAssertEqual(page.0, 200)
        XCTAssertTrue(String(decoding: page.1, as: UTF8.self).contains("Instalados"))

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

        let removed = try await send("/api/addons/remove", ["id": id])
        XCTAssertEqual(removed.0, 200)
        XCTAssertTrue(store.addons.isEmpty)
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

    func testStaysOpenWhenThereIsNothingToInstall() async {
        track(latest: "")
        let updater = Updater(version: "0.3.0", build: 9, quit: { XCTFail("No debe cerrarse") })
        await updater.install()
        XCTAssertFalse(FakeUpdates.requests.contains(update))
        XCTAssertNotNil(updater.message)
        XCTAssertFalse(updater.busy)
    }
}
