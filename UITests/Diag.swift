import XCTest

final class DiagTests: XCTestCase {
    private static var n = 0
    private func shot(_ name: String) {
        Self.n += 1
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: String(format: "/tmp/shots/%02d-%@.png", Self.n, name)))
    }
    private func press(_ button: XCUIRemote.Button, wait: TimeInterval = 1.5) {
        XCUIRemote.shared.press(button)
        Thread.sleep(forTimeInterval: wait)
    }

    private let app = XCUIApplication()

    private func focused(_ label: String) -> Bool {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@ AND hasFocus == true", label)).firstMatch.exists
    }
    /// Pulsa la dirección hasta que el foco llega al elemento.
    private func go(_ label: String, _ button: XCUIRemote.Button, max: Int = 6) {
        for _ in 0..<max where !focused(label) { press(button, wait: 0.8) }
        if !focused(label) { print("error: sin foco en", label); shot("SINFOCO") }
    }
    private func open(_ name: String) {
        app.launch()
        Thread.sleep(forTimeInterval: 14)
        shot("inicio")
        press(.down)
        for _ in 0..<3 { press(.left, wait: 0.6) }
        go("Shawshank", .down, max: 2)
        go(name, .right, max: 2)
        press(.select, wait: 5)
        shot("ficha")
    }

    /// Hace una petición a la página, como un navegador, y devuelve estado y cuerpo sin esperar.
    private func ask(_ path: String, _ body: Data, done: @escaping (Int, Data) -> Void) {
        var r = URLRequest(url: URL(string: "http://127.0.0.1:8080" + path)!)
        r.httpMethod = "POST"; r.httpBody = body
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        URLSession.shared.dataTask(with: r) { d, x, e in
            print("error: (informativo)", path, (x as? HTTPURLResponse)?.statusCode ?? -1, d?.count ?? 0, e?.localizedDescription ?? "")
            done((x as? HTTPURLResponse)?.statusCode ?? -1, d ?? Data())
        }.resume()
    }

    func test1Visto() {
        open("Serie Prueba")
        go("Mi lista", .right); press(.select)
        go("Marcar temporada", .down, max: 4); shot("temporada")
        press(.select); shot("temporada-vista")
        press(.down, wait: 2); shot("episodios")
        XCUIRemote.shared.press(.select, forDuration: 1.5); Thread.sleep(forTimeInterval: 2); shot("menu-episodio")
        press(.select, wait: 2); shot("desmarcado")
        press(.up); press(.up); go("Temporada 2", .right, max: 2); press(.select); shot("temporada2")
        press(.down); press(.down); press(.right)
        XCUIRemote.shared.press(.select, forDuration: 1.5); Thread.sleep(forTimeInterval: 2)
        press(.down); press(.select, wait: 2); shot("hasta-aqui")
        press(.left); XCUIRemote.shared.press(.select, forDuration: 1.5); Thread.sleep(forTimeInterval: 2); press(.select, wait: 2)
        press(.menu, wait: 3); shot("vuelta")
        for _ in 0..<4 { press(.up, wait: 0.6) }
        press(.down); press(.down); shot("inicio-nuevos")
    }

    func test2Pelicula() {
        open("Shawshank")
        go("Marcar como vista", .right); press(.select); shot("vista")
        press(.menu, wait: 2); shot("inicio-vista")
    }

    func test3Copia() {
        app.launch(); Thread.sleep(forTimeInterval: 14)
        shot("inicio3")
        var copy = Data()
        ask("/api/backup", Data("{}".utf8)) { _, _ in }
        Thread.sleep(forTimeInterval: 3); shot("permiso"); press(.menu, wait: 2); shot("permiso-menu")
        ask("/api/backup", Data("{}".utf8)) { _, _ in }
        Thread.sleep(forTimeInterval: 3)
        press(.select, wait: 3); shot("denegado")
        ask("/api/backup", Data("{}".utf8)) { _, d in copy = d }
        Thread.sleep(forTimeInterval: 3)
        press(.right); shot("foco-permitir"); press(.select, wait: 3); shot("permitido")
        print("error: (informativo) copia", copy.count, String(decoding: copy, as: UTF8.self).contains("9000"))
        ask("/api/restore", copy) { _, _ in }
        Thread.sleep(forTimeInterval: 3); shot("restaurar")
        press(.right); press(.select, wait: 5); shot("restaurado")
    }
}
