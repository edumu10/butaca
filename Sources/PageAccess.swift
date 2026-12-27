import Foundation

/// Código que se ve en la tele y que hay que escribir en el navegador. Cambia cada vez que se abre la app.
struct PageAccess {
    enum Outcome: Equatable { case token(String), wrong, blocked }

    private(set) var code = PageAccess.newCode()
    private var tokens: Set<String> = []
    private var failures = 0
    private var blockedUntil = Date.distantPast

    static let maxFailures = 5
    static let pause = 60.0

    /// Tras cinco fallos cambia el código y no admite más intentos durante un minuto.
    mutating func enter(_ attempt: String, now: Date = Date()) -> Outcome {
        guard now >= blockedUntil else { return .blocked }
        guard attempt.filter(\.isNumber) == code else {
            failures += 1
            guard failures >= Self.maxFailures else { return .wrong }
            failures = 0
            code = Self.newCode()
            blockedUntil = now + Self.pause
            return .blocked
        }
        failures = 0
        let token = (0..<32).map { _ in String(format: "%02x", UInt8.random(in: .min ... .max)) }.joined()
        tokens.insert(token)
        return .token(token)
    }

    func allows(_ token: String?) -> Bool { token.map(tokens.contains) ?? false }

    /// Con un espacio en medio, para leerlo mejor desde el sofá.
    var spaced: String { "\(code.prefix(3)) \(code.suffix(3))" }

    private static func newCode() -> String { String(format: "%06d", Int.random(in: 0..<1_000_000)) }
}
