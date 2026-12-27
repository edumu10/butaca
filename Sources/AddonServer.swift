import CryptoKit
import Foundation
import Network

/// Página web en la red local para gestionar los addons desde un ordenador o un móvil.
/// Solo funciona con la app abierta: tvOS la suspende al salir.
@MainActor
final class AddonServer: ObservableObject {
    /// Dirección para escribir en el navegador, o nil si no está disponible.
    @Published private(set) var address: String?
    private(set) var port: UInt16?

    /// Lo que alguien pide desde el navegador y hay que aceptar en la tele.
    struct Approval: Identifiable, Equatable {
        enum Kind { case backup, restore }
        let id = UUID()
        var kind: Kind

        var title: String { kind == .backup ? "¿Descargar la copia de seguridad?" : "¿Restaurar la copia de seguridad?" }
        var button: String { kind == .backup ? "Permitir" : "Restaurar" }
        var message: String {
            switch kind {
            case .backup: "Lo han pedido desde un navegador de tu red. El archivo lleva las direcciones de tus addons, que pueden incluir claves personales."
            case .restore: "Lo han pedido desde un navegador de tu red. Se sustituirán tus addons, Mi lista, lo visto y por dónde vas."
            }
        }
    }

    @Published private(set) var access = PageAccess()
    @Published private(set) var approval: Approval?
    private var answer: CheckedContinuation<Bool, Never>?
    var isBusy: () -> Bool = { false }

    private let store: AddonStore
    private let library: LibraryStore
    private let wantedPort: NWEndpoint.Port
    private var listener: NWListener?

    init(store: AddonStore, library: LibraryStore, port: NWEndpoint.Port = 8080) {
        self.store = store
        self.library = library
        wantedPort = port
    }

    func start() {
        guard listener == nil else { return }
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        guard let listener = try? NWListener(using: parameters, on: wantedPort) else { return }
        self.listener = listener
        listener.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated { self?.stateChanged(state) }
        }
        listener.newConnectionHandler = { [weak self] connection in
            MainActor.assumeIsolated { self?.accept(connection) }
        }
        listener.start(queue: .main)
    }

    func stop() {
        if let approval { decide(false, approval.id) }
        listener?.cancel()
        listener = nil
        port = nil
        address = nil
    }

    private func stateChanged(_ state: NWListener.State) {
        switch state {
        case .ready:
            port = listener?.port?.rawValue
            address = Self.localIP().flatMap { ip in port.map { "http://\(ip):\($0)" } }
        case .failed:
            stop()
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(3))
                self?.start()
            }
        default:
            break
        }
    }

    /// IPv4 de la red de casa (cable o wifi).
    private static func localIP() -> String? {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return nil }
        defer { freeifaddrs(list) }
        var found: [String: String] = [:]
        var next = list
        while let item = next?.pointee {
            next = item.ifa_next
            guard let addr = item.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET) else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            found[String(cString: item.ifa_name)] = String(cString: host)
        }
        return found.filter { $0.key.hasPrefix("en") && !$0.value.hasPrefix("169.254.") }
            .min { $0.key < $1.key }?.value
    }

    // MARK: Conexiones

    private func accept(_ connection: NWConnection) {
        connection.start(queue: .main)
        receive(connection, Data())
        // Una conexión que no termina su petición no se queda abierta.
        Task {
            try? await Task.sleep(for: .seconds(60))
            connection.cancel()
        }
    }

    private func receive(_ connection: NWConnection, _ buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, done, error in
            MainActor.assumeIsolated {
                guard let self else { return connection.cancel() }
                let buffer = buffer + (data ?? Data())
                switch HTTPRequest.parse(buffer) {
                case .complete(let request):
                    Task {
                        let response = await self.respond(to: request)
                        connection.send(content: response.data, completion: .contentProcessed { _ in connection.cancel() })
                    }
                case .incomplete where !done && error == nil:
                    self.receive(connection, buffer)
                default:
                    connection.cancel()
                }
            }
        }
    }

    // MARK: Rutas

    func respond(to request: HTTPRequest) async -> HTTPResponse {
        // Impide que una web cualquiera abierta en el navegador llegue hasta aquí.
        guard request.isLocal else { return .error(403, "Entra con la dirección IP del Apple TV.") }
        switch (request.method, request.path) {
        case ("GET", "/"):
            return HTTPResponse(status: 200, type: "text/html; charset=utf-8", body: Data(AddonPage.html.utf8))
        case ("POST", "/api/login"):
            switch access.enter(request.json?["code"] ?? "") {
            case .token(let token): return .json(200, ["token": token])
            case .wrong: return .error(403, "El código no es correcto. Míralo en la pestaña Addons del Apple TV.")
            case .blocked: return .error(429, "Demasiados intentos. Espera un minuto y usa el código nuevo del Apple TV.")
            }
        default:
            // Todo lo demás exige haber escrito el código.
            guard access.allows(request.headers["x-butaca-token"]) else {
                return .error(401, "Escribe el código que aparece en el Apple TV.")
            }
            return await respondToMember(request)
        }
    }

    private func respondToMember(_ request: HTTPRequest) async -> HTTPResponse {
        switch (request.method, request.path) {
        case ("GET", "/api/addons"):
            return list()
        case ("POST", "/api/addons"):
            guard let url = request.json?["url"], !url.isEmpty else { return .error(400, "Falta la dirección.") }
            do { try await store.install(url) } catch { return .error(422, error.localizedDescription) }
            return list()
        case ("POST", "/api/addons/remove"):
            guard let addon = store.addons.first(where: { Self.token($0) == request.json?["id"] }) else {
                return .error(404, "Ese addon ya no está instalado.")
            }
            store.remove(addon)
            return list()
        case ("POST", "/api/backup"):
            if let refusal = await askPermission(.backup) { return refusal }
            guard let data = try? JSONEncoder().encode(Backup(addons: store, library: library)) else { return .error(500, "No se ha podido crear la copia.") }
            return HTTPResponse(status: 200, type: "application/json; charset=utf-8", body: data)
        case ("POST", "/api/restore"):
            let backup: Backup
            do { backup = try Backup.read(request.body) } catch { return .error(422, error.localizedDescription) }
            if let refusal = await askPermission(.restore) { return refusal }
            backup.restore(addons: store, library: library)
            return list()
        default:
            return .error(404, "No existe.")
        }
    }

    // MARK: Permiso

    /// Pregunta en la tele. Devuelve la respuesta de error, o nil si se acepta.
    private func askPermission(_ kind: Approval.Kind) async -> HTTPResponse? {
        guard !isBusy() else { return .error(409, "Hay un vídeo en marcha. Sal de él en el Apple TV y vuelve a intentarlo.") }
        guard answer == nil else { return .error(409, "Ya hay una petición esperando en el Apple TV.") }
        let approval = Approval(kind: kind)
        // Menos que lo que dura la conexión, para poder contestar.
        let timeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(45))
            if !Task.isCancelled { self?.decide(false, approval.id) }
        }
        defer { timeout.cancel() }
        let accepted = await withCheckedContinuation { continuation in
            answer = continuation
            self.approval = approval
        }
        return accepted ? nil : .error(403, "No se ha aceptado en el Apple TV.")
    }

    func decide(_ accepted: Bool, _ id: UUID) {
        guard approval?.id == id, let answer else { return }
        self.answer = nil
        approval = nil
        answer.resume(returning: accepted)
    }

    /// No incluye la dirección completa: puede llevar claves de otros servicios.
    private func list() -> HTTPResponse {
        .json(200, ["addons": store.addons.map { addon in
            ["id": Self.token(addon), "name": addon.manifest.name, "version": addon.manifest.version,
             "description": addon.manifest.description ?? "", "host": URL(string: addon.base)?.host ?? ""]
        }])
    }

    private static func token(_ addon: Addon) -> String {
        SHA256.hash(data: Data(addon.base.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
    }
}

struct HTTPRequest {
    enum Result { case complete(HTTPRequest), incomplete, invalid }

    var method: String
    var path: String
    var headers: [String: String]
    var body: Data

    static func parse(_ data: Data) -> Result {
        let limit = 65536, bodyLimit = 4 << 20
        guard let end = data.range(of: Data("\r\n\r\n".utf8)) else { return data.count > limit ? .invalid : .incomplete }
        guard let head = String(data: data[..<end.lowerBound], encoding: .utf8) else { return .invalid }
        var lines = head.components(separatedBy: "\r\n")
        let first = lines.removeFirst().split(separator: " ")
        guard first.count == 3 else { return .invalid }
        var headers: [String: String] = [:]
        for line in lines {
            let parts = line.split(separator: ":", maxSplits: 1)
            guard parts.count == 2 else { continue }
            headers[parts[0].lowercased()] = parts[1].trimmingCharacters(in: .whitespaces)
        }
        let length = headers["content-length"].map { Int($0) ?? -1 } ?? 0
        guard (0...bodyLimit).contains(length) else { return .invalid }
        let body = data[end.upperBound...]
        guard body.count >= length else { return .incomplete }
        let path = first[1].split(separator: "?", maxSplits: 1).first.map(String.init) ?? "/"
        return .complete(HTTPRequest(method: String(first[0]), path: path, headers: headers, body: Data(body.prefix(length))))
    }

    /// El navegador debe haber entrado por IP, no por un nombre que otra web pueda apuntar aquí,
    /// y los cambios solo valen si salen de nuestra propia página.
    var isLocal: Bool {
        guard let host = headers["host"], let name = host.split(separator: ":").first,
              IPv4Address(String(name)) != nil else { return false }
        if let origin = headers["origin"], origin != "http://\(host)" { return false }
        return method == "GET" || headers["content-type"]?.lowercased().hasPrefix("application/json") == true
    }

    var json: [String: String]? { try? JSONDecoder().decode([String: String].self, from: body) }
}

struct HTTPResponse {
    var status: Int
    var type: String
    var body: Data

    static func json(_ status: Int, _ value: Any) -> HTTPResponse {
        HTTPResponse(status: status, type: "application/json; charset=utf-8",
                     body: (try? JSONSerialization.data(withJSONObject: value)) ?? Data("{}".utf8))
    }

    static func error(_ status: Int, _ message: String) -> HTTPResponse { json(status, ["error": message]) }

    var data: Data {
        let head = """
        HTTP/1.1 \(status) \(status == 200 ? "OK" : "Error")
        Content-Type: \(type)
        Content-Length: \(body.count)
        Cache-Control: no-store
        X-Content-Type-Options: nosniff
        X-Frame-Options: DENY
        Content-Security-Policy: default-src 'none'; style-src 'unsafe-inline'; script-src 'unsafe-inline'; connect-src 'self'
        Connection: close


        """
        return Data(head.replacingOccurrences(of: "\n", with: "\r\n").utf8) + body
    }
}
