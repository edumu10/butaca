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
        go("Shawshank", .down)
        go(name, .right)
        press(.select, wait: 5)
        shot("ficha")
    }

    func test1Directo() {
        open("Shawshank")
        go("Reproducir", .left, max: 3)
        press(.select, wait: 1.2); shot("buscando")
        Thread.sleep(forTimeInterval: 10); shot("directo")
        press(.select, wait: 1); press(.up, wait: 1); shot("controles")
        press(.select, wait: 1.5); shot("subs-apple")
        press(.down, wait: 1); press(.select, wait: 1.5); shot("subs-apple2")
        press(.down, wait: 1); press(.select, wait: 1.5); shot("subs-apple3")
        for _ in 0..<4 where !focused("MP4") && !focused("Torrentio") && !focused("Selection") { press(.menu, wait: 2) }
        shot("lista")
    }

    func test2Sugar() {
        open("Sugar")
        go("Temporada", .down); shot("temporadas")
        go("Temporada 2", .right)
        press(.select, wait: 2); shot("temporada2")
        press(.down, wait: 2); shot("episodios2")
    }

    func test3Barra() {
        open("Shawshank")
        go("Fuentes", .right)
        press(.select, wait: 4)
        go("MKV", .down)
        press(.select, wait: 10)
        XCUIRemote.shared.press(.right, forDuration: 3); Thread.sleep(forTimeInterval: 0.5); shot("barra")
        press(.left, wait: 0.7); shot("barra-ajuste")
        press(.select, wait: 2); shot("barra-ir")
        XCUIRemote.shared.press(.left, forDuration: 2); Thread.sleep(forTimeInterval: 0.5); shot("barra-atras")
        press(.menu, wait: 1); shot("barra-cancelada")
        print("error: estado tras cancelar", app.state.rawValue)
        press(.menu, wait: 3); shot("vuelta-lista")
        print("error: estado tras salir", app.state.rawValue)
    }
}
