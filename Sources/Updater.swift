import Foundation

/// Avisa de versiones nuevas en GitHub y pide a atvloadly que las instale.
/// tvOS no deja que una app se actualice sola: hay que firmarla e instalarla desde fuera.
@MainActor
final class Updater: ObservableObject {
    struct Release: Equatable {
        var version: String
        var build: Int

        /// Las etiquetas son `v0.3.0-12`: versión y número de compilación.
        init?(tag: String) {
            let parts = tag.split(separator: "-")
            guard parts.count == 2, parts[0].hasPrefix("v"), let build = Int(parts[1]) else { return nil }
            version = String(parts[0].dropFirst())
            self.build = build
        }
    }

    enum Failure: LocalizedError {
        case message(String)
        var errorDescription: String? {
            switch self { case .message(let text): text }
        }
    }

    static let latestURL = URL(string: "https://api.github.com/repos/edumu10/butaca/releases/latest")!
    /// Servidor atvloadly de casa. Cámbialo aquí si se mueve a otro equipo.
    static let atvloadly = "http://192.168.8.165:5533"

    @Published private(set) var available: Release?
    @Published private(set) var busy = false
    @Published private(set) var message: String?
    /// atvloadly ya está instalando y la app se va a cerrar.
    @Published private(set) var installing = false
    /// Lo indica el reproductor: con un vídeo en marcha no se actualiza sola.
    var playing = false

    let version: String
    let build: Int
    private let quit: () -> Void
    private let defaults: UserDefaults
    private var launched = false
    private var lastCheck: Date?

    init(version: String? = nil, build: Int? = nil, defaults: UserDefaults = .standard, quit: @escaping () -> Void = { exit(0) }) {
        let info = Bundle.main.infoDictionary
        self.version = version ?? info?["CFBundleShortVersionString"] as? String ?? "?"
        self.build = build ?? (info?["CFBundleVersion"] as? String).flatMap(Int.init) ?? 0
        self.defaults = defaults
        self.quit = quit
    }

    /// Al pasar a primer plano: recién abierta se actualiza sola; si solo estaba en segundo plano, avisa.
    func activated() async {
        if launched { return await checkQuietly() }
        launched = true
        await updateAtLaunch()
    }

    func updateAtLaunch() async {
        await checkQuietly()
        guard let available, canRetry(available) else { return }
        await install(automatic: true)
    }

    /// Si una instalación falla, la app no debe cerrarse cada vez que se abre:
    /// tres intentos por versión, separados al menos diez minutos.
    private func canRetry(_ release: Release) -> Bool {
        guard defaults.integer(forKey: "auto-update-build") == release.build else { return true }
        let last = defaults.double(forKey: "auto-update-date")
        return defaults.integer(forKey: "auto-update-count") < 3 && Date().timeIntervalSince1970 - last >= 600
    }

    private func recordAttempt(_ release: Release) {
        let same = defaults.integer(forKey: "auto-update-build") == release.build
        defaults.set(release.build, forKey: "auto-update-build")
        defaults.set(same ? defaults.integer(forKey: "auto-update-count") + 1 : 1, forKey: "auto-update-count")
        defaults.set(Date().timeIntervalSince1970, forKey: "auto-update-date")
    }

    /// GitHub limita las consultas, así que no se repite antes de 15 minutos.
    func checkQuietly() async {
        if let lastCheck, Date().timeIntervalSince(lastCheck) < 900 { return }
        available = (try? await latest()) ?? available
    }

    func check() async {
        guard !busy else { return }
        busy = true
        message = nil
        do {
            available = try await latest()
            if available == nil { message = "Ya tienes la última versión." }
        } catch {
            message = "No se ha podido consultar GitHub."
        }
        busy = false
    }

    private func latest() async throws -> Release? {
        struct Body: Decodable { var tag_name: String }
        var request = URLRequest(url: Self.latestURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        lastCheck = Date()
        guard let release = Release(tag: try JSONDecoder().decode(Body.self, from: data).tag_name) else { return nil }
        return release.build > build ? release : nil
    }

    /// Lanza la instalación y cierra la app, porque atvloadly puede fallar si está abierta.
    func install(automatic: Bool = false) async {
        guard !busy else { return }
        busy = true
        message = "Pidiendo la instalación a atvloadly…"
        do {
            try await requestInstall(automatic: automatic)
            installing = true
            message = "Instalando. Butaca se va a cerrar; ábrela de nuevo en un par de minutos."
            try? await Task.sleep(for: .seconds(4))
            quit()
            installing = false
        } catch let failure as Failure {
            message = failure.errorDescription
        } catch {
            message = "atvloadly no responde en \(Self.atvloadly). Comprueba que está encendido y que su dirección no ha cambiado."
        }
        busy = false
    }

    private struct App: Decodable {
        struct Source: Decodable {
            var kind: String?
            var filter: String?
            var build_id: String?
            var latest_build_id: String?
        }
        var ID: Int
        var bundle_identifier: String?
        var source: Source?
    }

    private struct Reply<T: Decodable>: Decodable {
        var code: Int
        var msg: String?
        var data: T?
    }

    private func requestInstall(automatic: Bool) async throws {
        struct Nothing: Decodable {}
        if let running: [Nothing] = try await call("GET", "/api/apps/installing"), !running.isEmpty {
            throw Failure.message("atvloadly está instalando otra cosa. Prueba en unos minutos.")
        }
        let apps: [App] = try await call("POST", "/api/sources/check") ?? []
        guard let app = apps.first(where: { $0.bundle_identifier == "app.butaca.tv" }) else {
            throw Failure.message("Butaca no aparece en atvloadly.")
        }
        guard let source = app.source, source.kind?.isEmpty == false else {
            throw Failure.message("En atvloadly, vincula Butaca al repositorio edumu10/butaca de GitHub.")
        }
        guard let new = source.latest_build_id, !new.isEmpty, new != source.build_id else {
            throw Failure.message("atvloadly aún no ve la versión nueva. Prueba en unos minutos.")
        }
        if automatic {
            // Las consultas anteriores tardan, y mientras tanto se puede haber puesto un vídeo.
            guard !playing else { throw Failure.message("Se instalará la próxima vez que abras Butaca.") }
            if let available { recordAttempt(available) }
        }
        let _: Nothing? = try await call("POST", "/api/apps/\(app.ID)/source/update",
                                         ["build_id": new, "filter": source.filter ?? ""])
    }

    private func call<T: Decodable>(_ method: String, _ path: String, _ body: [String: String]? = nil) async throws -> T? {
        guard let url = URL(string: Self.atvloadly + path) else { throw URLError(.badURL) }
        // Comprobar todas las apps en GitHub puede tardar.
        var request = URLRequest(url: url, timeoutInterval: 90)
        request.httpMethod = method
        if let body {
            request.httpBody = try JSONEncoder().encode(body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, _) = try await URLSession.shared.data(for: request)
        let reply = try JSONDecoder().decode(Reply<T>.self, from: data)
        guard reply.code == 200 else { throw Failure.message("atvloadly: \(reply.msg ?? "error \(reply.code)")") }
        return reply.data
    }
}
