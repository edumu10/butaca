import Foundation
import os

/// Detecta que un vídeo se ha quedado parado sin que nadie lo haya pausado.
struct StallWatch {
    /// Segundos sin avanzar antes de actuar.
    var limit = 25.0
    /// Abrir una fuente por primera vez puede tardar más.
    var openingLimit = 60.0

    private(set) var position: Double?
    private var lastMove = Date()
    private var steadySince = Date()
    private var retryAvailable = true
    private var reopened = false

    mutating func opened(again: Bool = false, now: Date = Date()) {
        position = nil
        reopened = again
        lastMove = now
        steadySince = now
    }

    mutating func moved(to new: Double, now: Date = Date()) {
        if let position, abs(new - position) < 0.05 { return }
        if silence(now) > 5 { steadySince = now }
        position = new
        lastMove = now
        // Tras dos minutos seguidos sin problemas, otro corte merece otro intento automático.
        if now.timeIntervalSince(steadySince) > 120 { retryAvailable = true }
    }

    /// En pausa no cuenta el tiempo.
    mutating func rest(now: Date = Date()) { lastMove = now }

    func silence(_ now: Date = Date()) -> Double { now.timeIntervalSince(lastMove) }

    func isStalled(now: Date = Date()) -> Bool {
        silence(now) > (position == nil && !reopened ? openingLimit : limit)
    }

    /// Solo hay un intento automático por corte; después se pregunta.
    mutating func useRetry() -> Bool {
        defer { retryAvailable = false }
        return retryAvailable
    }
}

/// Detecta que el tiempo avanza sin que haya imagen. Se consulta una vez por segundo.
struct ImageWatch {
    static let title = "No se ve la imagen"
    static let message = "El vídeo avanza, pero parece que no hay imagen. Si la ves, elige «Seguir así»."

    /// Segundos seguidos sin imagen antes de preguntar.
    var limit = 10
    /// Solo se pregunta una vez por fuente.
    var asked = false
    private var seconds = 0

    mutating func isMissing(hasImage: Bool, advancing: Bool) -> Bool {
        if hasImage { seconds = 0 } else if advancing { seconds += 1 }
        return !asked && seconds >= limit
    }
}

/// Datos de un corte. No incluye la dirección de la fuente, que puede llevar claves.
struct PlaybackCut: CustomStringConvertible {
    var player: String
    var state: String
    var position: Double
    var duration: Double
    var silence: Double

    var description: String {
        let format = Duration.TimeFormatStyle(pattern: .hourMinuteSecond)
        let place = Duration.seconds(max(0, position)).formatted(format)
        let total = duration.isFinite && duration > 0 ? Duration.seconds(duration).formatted(format) : "?"
        return "\(player): \(state) · \(place) de \(total) · \(Int(silence)) s sin avanzar"
    }

    private static let logger = Logger(subsystem: "app.butaca.tv", category: "cortes")

    func log(retrying: Bool) {
        Self.logger.error("\(description, privacy: .public) · \(retrying ? "se reintenta" : "se avisa", privacy: .public)")
    }
}

extension MediaSource {
    /// Las demás fuentes que se pueden probar: primero las que van detrás en la lista.
    func others(in sources: [MediaSource]) -> [MediaSource] {
        guard let i = sources.firstIndex(of: self) else { return sources.filter { $0.unsupportedReason == nil } }
        return (sources[(i + 1)...] + sources[..<i]).filter { $0.unsupportedReason == nil && $0 != self }
    }
}
