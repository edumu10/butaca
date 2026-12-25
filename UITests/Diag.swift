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

    func test1Plataformas() {
        app.launch()
        Thread.sleep(forTimeInterval: 12); shot("inicio")
        press(.down, wait: 1.5); go("Netflix", .left); shot("plataformas")
        press(.select, wait: 8); shot("netflix")
        press(.down, wait: 1.5); press(.right, wait: 1.5); shot("netflix2")
        press(.down, wait: 1.5); shot("netflix-series")
        press(.select, wait: 6); shot("ficha")
        press(.menu, wait: 2); press(.menu, wait: 2); shot("vuelta")
        for name in ["Apple TV+", "HBO Max", "Prime Video", "Disney+", "Movistar", "SkyShowtime"] {
            go(name, .right)
            press(.select, wait: 7); shot(name.filter(\.isLetter))
            press(.menu, wait: 2)
        }
        shot("fila-final")
    }
}
